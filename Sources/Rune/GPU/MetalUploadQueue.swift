#if canImport(Metal)
import Foundation
@preconcurrency import Metal

/// Owns an open recording. Pending writes can be inserted before the
/// recording at submit without retargeting buffers already in its encoders.
public final class MetalRecordedCommands {
    public let commandBuffer: MTLCommandBuffer
    fileprivate let owner: MetalResourceUseCounter
    let textureActions = MetalSharedActions()
    public private(set) var submitted = false
    private(set) var passOpen = false

    func withExclusivePass<R>(_ body: () throws -> R) throws -> R {
        guard !submitted && !passOpen && commandBuffer.status == .notEnqueued else {
            throw GpuValidationError("A Metal pass needs an idle recording")
        }
        passOpen = true
        defer { passOpen = false }
        return try body()
    }

    /// Set when an encoded event wait depends on an external producer. A
    /// synchronous texture write may not wait for that producer to advance.
    public var hasExternalWait = false

    private final class Events: @unchecked Sendable {
        var waits: [MTLEvent] = []
        var signals: [(MTLEvent, UInt64)] = []
    }
    private var events: Events?

    /// Wait before commands recorded after this call. Invoke between passes.
    public func waitForEvent(_ event: MTLEvent, value: UInt64) throws {
        guard !submitted && !passOpen && commandBuffer.status == .notEnqueued else {
            throw GpuValidationError("A Metal event wait needs an open command buffer")
        }
        if events == nil { events = Events() }
        events?.waits.append(event)
        commandBuffer.encodeWaitForEvent(event, value: value)
        hasExternalWait = true
    }

    /// Signal after the entire recording, including work encoded later.
    public func signalOnFinish(_ event: MTLEvent, value: UInt64) throws {
        guard !submitted && !passOpen && commandBuffer.status == .notEnqueued else {
            throw GpuValidationError("A Metal event signal needs an open command buffer")
        }
        if events == nil { events = Events() }
        events?.signals.append((event, value))
    }

    fileprivate init(_ commands: MTLCommandBuffer, owner: MetalResourceUseCounter) {
        self.commandBuffer = commands
        self.owner = owner
        owner.increment()
    }

    fileprivate func markSubmitted() {
        guard !submitted else { return }
        if let events {
            for (event, value) in events.signals {
                commandBuffer.encodeSignalEvent(event, value: value)
            }
            commandBuffer.addCompletedHandler { [events] _ in withExtendedLifetime(events) {} }
            self.events = nil
        }
        submitted = true
        owner.decrement()
    }

    deinit { if !submitted { owner.decrement() } }
}

/// Ordered, owner-thread uploads. Idle shared resources are updated in place.
/// A busy read-only buffer may change allocations if no recording is open.
/// All other writes use blits committed before the next recorded submission.
public final class MetalUploadQueue {
    public enum Write: Equatable, Sendable {
        case empty, inPlace, renamed, staged
    }

    private final class Lifetime: @unchecked Sendable {
        private(set) var counters: [ObjectIdentifier: MetalResourceUseCounter] = [:]
        var buffers: [MetalBufferStore.Snapshot] = []
        var textures: [MetalTextureBinding] = []

        func retain(_ view: MetalTextureBinding) {
            textures.append(view)
            guard let uses = view.uses else { return }
            let key = ObjectIdentifier(uses)
            if counters[key] == nil {
                counters[key] = uses
                uses.increment()
            }
        }

        func releaseUses() {
            for counter in counters.values { counter.decrement() }
            counters = [:]
        }

        deinit { releaseUses() }
    }

    private final class Pending {
        let commands: MTLCommandBuffer
        let lifetime = Lifetime()
        var blit: MTLBlitCommandEncoder?

        init(_ commands: MTLCommandBuffer) { self.commands = commands }

        func encoder() throws -> MTLBlitCommandEncoder {
            if let blit { return blit }
            guard let blit = commands.makeRuneBlitCommandEncoder() else {
                throw GpuCapturedError.outOfMemory("Metal could not create an upload blit encoder")
            }
            blit.label = "Rune queue uploads"
            self.blit = blit
            return blit
        }

        func endBlit() {
            blit?.endEncoding()
            blit = nil
        }

        deinit { endBlit() }
    }

    public let queue: MTLCommandQueue
    public var device: MTLDevice { queue.device }
    public var recordingCount: Int { recording.activeCount }
    public var hasPendingUploads: Bool { pending != nil }
    public let retirement = MetalCommandRetirementQueue()
    public let errorScopes: GpuErrorScopeStack
    private let recording = MetalResourceUseCounter()
    private let clear: MetalTextureClearEncoder
    private var pending: Pending?
    private var lastSubmission: MTLCommandBuffer?
    private var lastSerial: UInt64 = 0

    public convenience init(_ queue: MTLCommandQueue) {
        self.init(queue, scopes: GpuErrorScopeStack())
    }

    public init(_ queue: MTLCommandQueue, scopes: GpuErrorScopeStack) {
        self.queue = queue
        self.errorScopes = scopes
        self.clear = MetalTextureClearEncoder(device: queue.device)
    }

    /// Scope a single allocation, recording or submission. Unscoped calls
    /// keep their ordinary throwing semantics.
    public func checked<Value>(_ label: String, _ operation: (MetalUploadQueue) throws -> Value) throws -> Value? {
        try errorScopes.checked(label) {
            try checkDevice()
            return try operation(self)
        }
    }

    /// Discard unsubmitted writes, fail outstanding map requests and prevent
    /// new encoders. In-flight commands keep their resources through rotation.
    public func destroy() {
        pending = nil
        retirement.destroy()
    }

    private func checkDevice() throws {
        if let reason = retirement.lostReason { throw GpuCapturedError.internal(reason) }
    }

    private func commandBuffer() throws -> MTLCommandBuffer {
        try checkDevice()
        guard let commands = queue.makeCommandBuffer() else {
            throw GpuCapturedError.outOfMemory("Metal could not allocate a command buffer")
        }
        return commands
    }

    public func makeRecording() throws -> MetalRecordedCommands {
        try MetalRecordedCommands(commandBuffer(), owner: recording)
    }

    func ownsOpen(_ recording: MetalRecordedCommands) -> Bool {
        recording.owner === self.recording && !recording.submitted && !recording.passOpen
            && recording.commandBuffer.status == .notEnqueued
    }

    private func uploads() throws -> Pending {
        if let pending { return pending }
        let pending = try Pending(commandBuffer())
        pending.commands.label = "Rune uploads"
        self.pending = pending
        return pending
    }

    private func staging(_ bytes: UnsafeRawBufferPointer) throws -> MTLBuffer {
        guard let address = bytes.baseAddress, !bytes.isEmpty, bytes.count <= device.maxBufferLength,
              let buffer = device.makeBuffer(length: bytes.count, options: .storageModeShared) else {
            throw GpuCapturedError.outOfMemory("Metal could not allocate a \(bytes.count)-byte upload")
        }
        buffer.label = "Rune upload staging"
        buffer.contents().copyMemory(from: address, byteCount: bytes.count)
        return buffer
    }

    @discardableResult
    public func writeBuffer(_ target: MetalBufferStore, offset: UInt64 = 0, data: [UInt8]) throws -> Write {
        try data.withUnsafeBytes { try writeBuffer(target, offset: offset, data: $0) }
    }

    @discardableResult
    public func writeBuffer(_ target: MetalBufferStore, offset: UInt64 = 0, data: UnsafeRawBufferPointer) throws -> Write {
        try checkDevice()
        guard target.metalBuffer?.device === device else {
            throw GpuValidationError("Metal upload buffer belongs to a different device")
        }
        let generation = target.generation
        let success = try target.writeAhead(offset: offset, bytes: data, retiring: retirement, maySwap: recordingCount == 0)
        if data.isEmpty { return .empty }
        if success { return target.generation == generation ? .inPlace : .renamed }
        let source = try staging(data)
        let pending = try uploads()
        let blit = try pending.encoder()
        target.pinForGPUWrite()
        let storage = target.snapshot()
        guard let buffer = storage.metalBuffer else { throw MetalWriteCheck.WriteError.usage }
        pending.lifetime.buffers.append(storage)
        blit.copy(from: source, sourceOffset: 0, to: buffer, destinationOffset: Int(offset), size: data.count)
        return .staged
    }

    /// Allocate an initialized resource. Private sampled data is zeroed on
    /// the same queue as later uploads. Render-target clears can wait until
    /// the first access to each subresource.
    public func makeTexture(
        _ target: MetalWriteCheck.Target, usage: GpuTextureUsage, features: GpuRequiredFeatures? = nil,
        limits: GpuDeviceLimits? = nil, viewFormats: [GpuTextureFormat] = [], label: String = "Rune texture",
        compact: CompactWideColorFormat? = nil
    ) throws -> MetalTextureResource {
        try checkDevice()
        guard target.compactXr == (compact != nil),
              compact == nil || (supportsBgr10Xr(device) && compact?.pixelFormat != nil) else {
            throw GpuValidationError("Invalid Metal compact wide color format or device")
        }
        let hardware = MetalCapabilities(device: device, includeCounters: false).features
        let supported = features.map { $0.intersection(hardware) } ?? hardware
        var effective = GpuDeviceLimits.metal(device)
        if let limits {
            effective.maxTextureDimension1D = min(limits.maxTextureDimension1D, effective.maxTextureDimension1D)
            effective.maxTextureDimension2D = min(limits.maxTextureDimension2D, effective.maxTextureDimension2D)
            effective.maxTextureDimension3D = min(limits.maxTextureDimension3D, effective.maxTextureDimension3D)
            effective.maxTextureArrayLayers = min(limits.maxTextureArrayLayers, effective.maxTextureArrayLayers)
        }
        let plan = try GpuTexturePlan(target, usage: usage, features: supported, limits: effective,
                                      samples: .init(device: device),
                                      sharedTextures: MetalSharedTexturePolicy.sharedTextures(on: device),
                                      viewFormats: viewFormats, label: label)
        let resource = try MetalTextureResource(device: device, plan: plan, label: label, compact: compact)
        if !plan.shared && !plan.lazyClear {
            let pending = try uploads()
            pending.endBlit()
            pending.lifetime.retain(try resource.makeView())
            try clear.clear(pending.commands, texture: resource.texture, format: target.format)
        }
        return resource
    }

    @discardableResult
    public func writeTexture(
        _ view: MetalTextureBinding, mip: UInt32 = 0, origin: GpuOrigin3D = .zero, size: GpuExtent3D,
        layout: GpuTexelCopyLayout, data: [UInt8]
    ) throws -> Write {
        try checkDevice()
        let texture = view.texture
        let info = view.plane.info
        guard texture.device === device else {
            throw GpuValidationError("Metal upload texture belongs to a different device")
        }
        guard let target = MetalWriteCheck.Target(texture: texture, format: info.format) else {
            throw MetalWriteCheck.WriteError.format
        }
        let place = MetalWriteCheck.Place(target: target, usage: info.usage, mip: mip,
                                          aspect: info.aspect, origin: origin)
        guard let write = try MetalWriteCheck.prepareWrite(place: place, size: size, layout: layout, data: data)
        else { return .empty }

        let volume = target.dimension == .d3
        let range = LazyTextureInit.SubresourceRange(
            baseMip: mip, mips: 1, baseLayer: volume ? 0 : origin.z,
            layers: volume ? 1 : size.depthOrArrayLayers
        )
        let volumeDepth = mip < 32 ? max(1, target.size.depthOrArrayLayers >> mip) : 1
        let full = write.fullMip && (!volume || (origin.z == 0 && size.depthOrArrayLayers == volumeDepth))
            && (!info.format.isCombinedDepthStencil || info.aspect == .all)
        var toClear: [UInt32] = []
        if !full, let tracker = view.initialization, tracker.hasUninit {
            for layer in range.baseLayer..<(range.baseLayer + range.layers)
                where tracker.isUninit(.init(mip: mip, layer: layer)) {
                toClear.append(layer)
            }
        }
        let accessible: Bool
        #if os(macOS) && !targetEnvironment(macCatalyst)
        accessible = texture.storageMode == .shared || texture.storageMode == .managed
        #else
        accessible = texture.storageMode == .shared
        #endif
        // Texture bindings without a counter may be sampled by independent
        // encoders. Stage those writes to keep ordering on this queue.
        if info.aspect == .all && accessible && recordingCount == 0,
           let uses = view.uses, uses.isIdle(reaping: retirement) {
            func replace() throws {
                try MetalDeviceCapabilities.writeTexture(texture, format: info.format, usage: info.usage,
                                                         mip: mip, origin: origin, size: size, layout: layout, data: data)
            }
            if let resource = view.owner as? MetalTextureResource, resource.plan.shared,
               let tracker = resource.initialization, let absolute = view.initialization?.rootRange(range) {
                try tracker.stepWith(full ? .writeFull(absolute) : .writePartial(absolute)) { effects in
                    for case .clearSubresource(let cell) in effects { try resource.zeroShared(cell) }
                    try replace()
                }
                return .inPlace
            }
            if toClear.isEmpty {
                try replace()
                _ = view.initialization?.step(.writeFull(range))
                return .inPlace
            }
        }

        let buffer = try write.data.withUnsafeBytes {
            try staging(.init(rebasing: $0[write.span.bytes]))
        }
        let pending = try uploads()
        pending.lifetime.retain(view)
        if !toClear.isEmpty {
            pending.endBlit()
            for layer in toClear {
                try clear.clear(pending.commands, texture: texture, format: info.format,
                                range: .init(baseMipLevel: mip, mipLevelCount: 1,
                                             baseArrayLayer: layer, arrayLayerCount: 1),
                                initialization: view.initialization)
            }
        }
        let blit = try pending.encoder()
        let count = Int(write.size.depthOrArrayLayers)
        let extent = MTLSize(width: Int(write.size.width), height: Int(write.size.height), depth: volume ? count : 1)
        let at = MTLOrigin(x: Int(origin.x), y: Int(origin.y), z: volume ? Int(origin.z) : 0)
        var options: MTLBlitOption = []
        if info.format.isCombinedDepthStencil {
            switch info.aspect {
            case .depthOnly: options = .depthFromDepthStencil
            case .stencilOnly: options = .stencilFromDepthStencil
            default: break
            }
        }
        for index in 0..<(volume ? 1 : count) {
            blit.copy(from: buffer, sourceOffset: index * write.span.image,
                      sourceBytesPerRow: target.dimension == .d1 ? 0 : write.span.row,
                      sourceBytesPerImage: extent.depth > 1 ? write.span.image : 0,
                      sourceSize: extent, to: texture, destinationSlice: volume ? 0 : Int(origin.z) + index,
                      destinationLevel: Int(mip), destinationOrigin: at, options: options)
        }
        _ = view.initialization?.step(.writeFull(range))
        return .staged
    }

    private func commit(
        _ buffer: MTLCommandBuffer, keeping lifetime: Lifetime? = nil,
        surfaceID: UInt64? = nil, externalWait: Bool = false, uses recordingUses: [MetalResourceUseCounter] = []
    ) {
        let uses = lifetime.map { Array($0.counters.values) } ?? recordingUses
        let serial = retirement.recordSubmission(keep: uses, retaining: lifetime,
                                                 surfaceID: surfaceID, externalWait: externalWait)
        lifetime?.releaseUses()
        buffer.addCompletedHandler { [retirement] completed in
            let reason = completed.status == .error
                ? completed.error?.localizedDescription ?? "Metal command buffer failed"
                : nil
            retirement.markCompleted(serial, error: reason)
        }
        lastSubmission = buffer
        lastSerial = serial
        buffer.commit()
    }

    /// Submit all pending uploads before application commands. Validation is
    /// atomic, so a foreign or repeated recording cannot consume earlier work.
    /// A command buffer recorded earlier may be submitted later or discarded.
    /// Recheck first reads in submission order before publishing this buffer's
    /// full writes and discards. Do not wait on an external producer fence.
    private func prepareShared(_ actions: MetalSharedActions) throws -> [MetalResourceUseCounter] {
        guard !actions.isEmpty else { return [] }
        var uses: [MetalResourceUseCounter] = []
        actions.forEachResource { resource in
            if let counter = resource.uses, !uses.suffix(8).contains(where: { $0 === counter }) {
                uses.append(counter)
            }
        }
        try actions.submit { resource, block in
            guard let tracker = resource.initialization else { return }
            let needed = tracker.uninitialized(in: block)
            guard !needed.isEmpty else { return }
            if let counter = resource.uses, !retirement.waitForCommittedUses(counter) {
                // This buffer follows a GPU-side wait. Enqueue the clears at
                // that same position in the stream, ahead of the actual read.
                let zero = try self.commandBuffer()
                for cell in needed { try resource.clearShared(cell, on: zero, with: clear) }
                commit(zero, uses: [counter])
                _ = tracker.step(.writeFull(block))
            } else {
                try tracker.stepWith(.read(block)) { effects in
                    for case .clearSubresource(let cell) in effects { try resource.zeroShared(cell) }
                }
            }
        } mark: { resource, block in
            _ = resource.initialization?.step(.writeFull(block))
        } invalidate: { resource, cell in
            resource.initialization?.markDiscarded(cell)
        }
        return uses
    }

    @discardableResult
    public func submit(_ recordings: [MetalRecordedCommands] = [], surfaceID: UInt64? = nil) throws -> UInt64 {
        try checkDevice()
        var seen = Set<ObjectIdentifier>()
        for item in recordings {
            guard ownsOpen(item), seen.insert(ObjectIdentifier(item)).inserted else {
                throw GpuValidationError("Invalid, already submitted or foreign Metal recording")
            }
        }
        if let pending {
            self.pending = nil
            pending.endBlit()
            commit(pending.commands, keeping: pending.lifetime, surfaceID: recordings.isEmpty ? surfaceID : nil)
        }
        for item in recordings {
            let uses = try prepareShared(item.textureActions)
            item.markSubmitted()
            commit(item.commandBuffer, surfaceID: item === recordings.last ? surfaceID : nil,
                   externalWait: item.hasExternalWait, uses: uses)
        }
        let serial = lastSerial
        _ = retirement.retire()
        _ = retirement.trimIdleSpareStores()
        return serial
    }

    /// Block on one frame only when the selected surface exhausts its cap.
    public func pace(surfaceID: UInt64? = nil, maxInFlight: Int = 2) {
        retirement.pace(surfaceID: surfaceID, maxInFlight: maxInFlight)
    }

    /// A non-nil result is the serial to arm, with the ticket captured now.
    @discardableResult
    public func tryPace(surfaceID: UInt64, maxInFlight: Int = 2, wake: GpuPaceWake? = nil) -> UInt64? {
        guard let target = retirement.tryPace(surfaceID: surfaceID, maxInFlight: maxInFlight) else { return nil }
        retirement.armPaceWake(surfaceID: surfaceID, target: target, wake: wake)
        return target
    }

    public func cancelPaceWake(surfaceID: UInt64) { retirement.cancelPaceWake(surfaceID: surfaceID) }

    public func onSubmittedWorkDone(_ callback: @escaping @Sendable () -> Void) {
        retirement.onSubmittedWorkDone(callback)
    }

    @discardableResult
    public func poll(wait: Bool = false) -> UInt64 {
        if wait { lastSubmission?.waitUntilCompleted() }
        let done = retirement.poll()
        if done >= lastSerial { lastSubmission = nil }
        _ = retirement.trimIdleSpareStores(force: wait)
        return done
    }

    deinit {
        // Pending queue writes must reach the device even if the caller
        // releases the queue before opening the next recording.
        if let pending, retirement.lostReason == nil {
            pending.endBlit()
            commit(pending.commands, keeping: pending.lifetime)
        }
    }
}
#endif
