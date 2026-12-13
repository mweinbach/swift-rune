/// Bounds checks performed before assigning Metal's pass-local scissor and
/// viewport. All coordinates refer to the selected mip, in physical pixels.
public struct MetalPassExtent: Sendable, Equatable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) throws {
        guard width > 0, height > 0 else { throw GpuValidationError("Empty render target") }
        self.width = width
        self.height = height
    }

    public func validateScissor(x: Int, y: Int, width: Int, height: Int) throws {
        guard x >= 0, y >= 0, width >= 0, height >= 0,
              x <= self.width, y <= self.height, width <= self.width - x, height <= self.height - y else {
            throw GpuValidationError("Scissor rectangle is outside the render target")
        }
    }

    public func validateViewport(x: Double, y: Double, width: Double, height: Double,
                                 minDepth: Double = 0, maxDepth: Double = 1) throws {
        guard x >= 0, y >= 0, width >= 0, height >= 0,
              x + width <= Double(self.width), y + height <= Double(self.height),
              minDepth >= 0, maxDepth <= 1, minDepth <= maxDepth else {
            throw GpuValidationError("Invalid render viewport or depth range")
        }
    }
}

#if canImport(Metal)
@preconcurrency import Metal

private extension GpuPassContext {
    func renderExtent(_ descriptor: MTLRenderPassDescriptor, on device: MTLDevice,
                      compact: inout CompactColorTargets) throws -> MetalPassExtent {
        var extent: MetalPassExtent?
        func check(_ texture: MTLTexture?, mip: Int, as format: GpuTextureFormat?, resolve: Bool = false) throws {
            guard let format else {
                if texture != nil { throw GpuValidationError("Unexpected render attachment") }
                return
            }
            guard let texture, texture.device === device, texture.pixelFormat.matchesStorage(format),
                  mip >= 0 && mip < texture.mipmapLevelCount,
                  texture.sampleCount == (resolve ? 1 : Int(sampleCount)),
                  !resolve || sampleCount > 1 else {
                throw GpuValidationError("Render attachment does not match its device, format, mip or sample count")
            }
            let value = try MetalPassExtent(width: max(1, texture.width >> mip), height: max(1, texture.height >> mip))
            if let extent, extent != value { throw GpuValidationError("Render attachment dimensions differ") }
            extent = value
        }
        for i in 0..<8 {
            guard let slot = descriptor.colorAttachments[i] else { continue }
            let format = colorFormats.indices.contains(i) ? colorFormats[i] : nil
            try check(slot.texture, mip: slot.level, as: format)
            if let texture = slot.texture {
                compact[i] = textureCompactWideColor(texture)
            }
            if let resolve = slot.resolveTexture {
                try check(resolve, mip: slot.resolveLevel, as: format, resolve: true)
                guard slot.texture?.pixelFormat == resolve.pixelFormat else {
                    throw GpuValidationError("MSAA resolve must use the same physical Metal color format")
                }
            }
        }
        try compact.validate(colors: colorFormats, samples: sampleCount)
        try check(descriptor.depthAttachment.texture, mip: descriptor.depthAttachment.level,
                  as: depthStencil?.hasDepthAspect == true ? depthStencil : nil)
        try check(descriptor.stencilAttachment.texture, mip: descriptor.stencilAttachment.level,
                  as: depthStencil?.hasStencilAspect == true ? depthStencil : nil)
        guard let extent else { throw GpuValidationError("Render pass has no attachments") }
        return extent
    }
}

/// Keep wrappers alive as well as Metal's raw textures. Their initialization
/// trackers and imported backing allocations can outlive the source views.
private final class MetalPassAttachments: @unchecked Sendable {
    private var owners: [ObjectIdentifier: MetalTextureResource] = [:]
    private let encodedUses = MetalSubmissionKeep()
    private var writes: [(LazyTextureInit.Tracker, LazyTextureInit.Subresource, Bool)] = []
    private var sharedWrites: [(MetalTextureResource, LazyTextureInit.Subresource, Bool)] = []

    init(_ resources: [MetalTextureResource], descriptor: MTLRenderPassDescriptor,
         actions: MetalSharedActions) throws {
        for texture in resources {
            let key = ObjectIdentifier(texture.texture)
            guard texture.plan.usage.contains(.renderAttachment), owners[key] == nil else {
                throw GpuValidationError("Invalid or duplicated tracked render attachment")
            }
            owners[key] = texture
            if let uses = texture.uses { encodedUses.use(uses) }
        }

        var used = Set<ObjectIdentifier>()
        func initialize(_ texture: MTLTexture?, _ level: Int, _ slice: Int,
                        load: LazyTextureInit.LoadKind, stored: Bool) throws -> Bool {
            guard let texture, let resource = owners[ObjectIdentifier(texture)] else { return false }
            used.insert(ObjectIdentifier(texture))
            guard let tracker = resource.initialization else { return false }
            guard slice >= 0, slice < Int(resource.plan.layers) else {
                throw GpuValidationError("Invalid render attachment layer")
            }
            let sub = LazyTextureInit.Subresource(mip: UInt32(level), layer: UInt32(slice))
            if resource.plan.shared {
                sharedWrites.append((resource, sub, stored))
                return actions.prepareAttachment(resource, sub, load: load, uninitialized: tracker.isUninit(sub))
            }
            writes.append((tracker, sub, stored))
            return tracker.isUninit(sub)
        }
        func loaded(_ slot: MTLRenderPassAttachmentDescriptor) throws -> Bool {
            let stored = slot.storeAction == .store || slot.storeAction == .storeAndMultisampleResolve
            let load: LazyTextureInit.LoadKind = slot.loadAction == .load ? .load
                : (slot.loadAction == .clear ? .clear : .dontCare)
            let needsClear = try initialize(slot.texture, slot.level, slot.slice, load: load, stored: stored)
            if slot.resolveTexture != nil {
                _ = try initialize(slot.resolveTexture, slot.resolveLevel, slot.resolveSlice, load: .clear, stored: true)
            }
            guard needsClear && slot.loadAction != .clear else { return false }
            slot.loadAction = .clear
            return true
        }

        // Plan all aspects before recording a write. Depth and stencil can
        // refer to the same subresource and both may require a zero clear.
        for i in 0..<8 {
            if let slot = descriptor.colorAttachments[i], try loaded(slot) {
                slot.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            }
        }
        if try loaded(descriptor.depthAttachment) { descriptor.depthAttachment.clearDepth = 0 }
        if try loaded(descriptor.stencilAttachment) { descriptor.stencilAttachment.clearStencil = 0 }
        guard used.count == owners.count else {
            throw GpuValidationError("Tracked texture is not attached to this pass")
        }
    }

    func encoded(on commands: MTLCommandBuffer, actions: MetalSharedActions) {
        actions.encodedUses.append(contentsOf: encodedUses)
        for (resource, cell, stored) in sharedWrites {
            if stored {
                actions.initialize(resource, .single(mip: cell.mip, layer: cell.layer))
            } else {
                actions.discard(resource, cell)
            }
        }
        sharedWrites.removeAll()
        // A combined depth/stencil target may have one stored aspect and
        // one discarded aspect. Retain valid data in the stored plane.
        for (tracker, sub, stored) in writes where !stored { tracker.markDiscarded(sub) }
        for (tracker, sub, stored) in writes where stored {
            _ = tracker.step(.writeFull(.single(mip: sub.mip, layer: sub.layer)))
        }
        writes.removeAll()
        commands.addCompletedHandler { [self] _ in release() }
    }

    private func release() {
        encodedUses.clearForReuse()
        owners.removeAll()
    }

    deinit { release() }
}

/// Owner-thread view of an open pass. The draw validator and vertex/bind
/// group restoration are shared with immutable render bundle replay.
public final class MetalRenderPass {
    public let extent: MetalPassExtent
    public let context: GpuPassContext
    private let stream: MetalRenderBundleEncoder
    private var encoder: MTLRenderCommandEncoder?
    private var occlusion: GpuOcclusionTracker?
    private var pipelineBound = false
    private var emptyScissor = false
    private var emptyViewport = false

    fileprivate init(encoder: MTLRenderCommandEncoder, commands: MTLCommandBuffer,
                     stream: MetalRenderBundleEncoder, extent: MetalPassExtent,
                     occlusion: GpuOcclusionTracker?, compact: CompactColorTargets, actions: MetalSharedActions) {
        self.encoder = encoder
        self.stream = stream
        self.extent = extent
        self.occlusion = occlusion
        context = stream.context
        stream.beginLive(encoder, commands: commands, compact: compact, actions: actions)
    }

    private func active() throws -> MTLRenderCommandEncoder {
        guard let encoder else { throw GpuValidationError("Metal render pass is closed") }
        return encoder
    }

    fileprivate func close() -> UInt32? {
        guard let encoder else { return nil }
        self.encoder = nil
        let unfinished = occlusion?.finish(on: encoder)
        stream.closeLive()
        encoder.endEncoding()
        return unfinished
    }

    /// Passing nil unbinds a pipeline whose creation failed inside a
    /// captured error scope. Draws resume after binding a valid pipeline.
    public func setPipeline(_ pipeline: MetalBundlePipeline?) throws {
        _ = try active()
        pipelineBound = false
        guard let pipeline else {
            try stream.replay([])
            return
        }
        try stream.setPipeline(pipeline)
        pipelineBound = true
    }

    public func setBindGroup(_ group: MetalBindGroup?, index: Int, offsets: [UInt32] = []) throws {
        try stream.setBindGroup(group, index: index, offsets: offsets)
    }

    public func setVertexBuffer(_ store: MetalBufferStore?, slot: Int,
                                offset: UInt64 = 0, size: UInt64? = nil) throws {
        try stream.setVertexBuffer(store, slot: slot, offset: offset, size: size)
    }

    public func setIndexBuffer(_ store: MetalBufferStore, format: GpuIndexFormat,
                               offset: UInt64 = 0, size: UInt64? = nil) throws {
        try stream.setIndexBuffer(store, format: format, offset: offset, size: size)
    }

    public func setImmediates(offset: UInt32 = 0, bytes: [UInt8]) throws {
        try stream.setImmediates(offset: offset, bytes: bytes)
    }

    public func setBlendConstant(_ rgba: SIMD4<Float>) throws {
        try active().setBlendColor(red: rgba.x, green: rgba.y, blue: rgba.z, alpha: rgba.w)
    }

    public func setStencilReference(_ value: UInt32) throws {
        try active().setStencilReferenceValue(value)
    }

    public func setScissorRect(x: Int, y: Int, width: Int, height: Int) throws {
        let encoder = try active()
        try extent.validateScissor(x: x, y: y, width: width, height: height)
        emptyScissor = width == 0 || height == 0
        if !emptyScissor { encoder.setScissorRect(MTLScissorRect(x: x, y: y, width: width, height: height)) }
    }

    public func setViewport(x: Double, y: Double, width: Double, height: Double,
                            minDepth: Double = 0, maxDepth: Double = 1) throws {
        let encoder = try active()
        try extent.validateViewport(x: x, y: y, width: width, height: height,
                                    minDepth: minDepth, maxDepth: maxDepth)
        emptyViewport = width == 0 || height == 0
        if !emptyViewport {
            encoder.setViewport(MTLViewport(originX: x, originY: y, width: width, height: height,
                                            znear: minDepth, zfar: maxDepth))
        }
    }

    private var canDraw: Bool { pipelineBound && !emptyViewport && !emptyScissor }

    public func draw(vertices: Range<UInt32>, instances: Range<UInt32> = 0..<1) throws {
        _ = try active()
        if canDraw { try stream.draw(vertices: vertices, instances: instances) }
    }

    public func drawIndexed(indices: Range<UInt32>, baseVertex: Int32 = 0,
                            instances: Range<UInt32> = 0..<1) throws {
        _ = try active()
        if canDraw { try stream.drawIndexed(indices: indices, baseVertex: baseVertex, instances: instances) }
    }

    public func drawIndirect(_ store: MetalBufferStore, offset: UInt64 = 0, count: UInt32 = 1,
                             kind: IndirectDrawKind = .draw) throws {
        _ = try active()
        if canDraw { try stream.drawIndirect(store, offset: offset, count: count, kind: kind) }
    }

    public func executeBundles(_ bundles: [MetalRenderBundle]) throws {
        _ = try active()
        pipelineBound = false
        try stream.replay(emptyViewport || emptyScissor ? [] : bundles)
    }

    public func beginOcclusionQuery(_ index: UInt32) throws {
        let encoder = try active()
        guard occlusion != nil else { throw GpuValidationError("Render pass lacks an occlusion query set") }
        try occlusion?.begin(index, on: encoder)
    }

    public func endOcclusionQuery() throws {
        let encoder = try active()
        guard occlusion != nil else { throw GpuValidationError("Render pass lacks an occlusion query set") }
        try occlusion?.end(on: encoder)
    }

    public func writeTimestamp(_ index: UInt32, in set: MetalQuerySet) throws {
        try set.writeTimestamp(index, on: active())
    }
}

public extension MetalRecordedCommands {
    /// Initialize any sampled lazy textures before Metal starts the render
    /// encoder. Bound resources live through GPU completion in the pass.
    func withRenderPass<R>(
        _ source: MTLRenderPassDescriptor, context: GpuPassContext,
        label: String? = nil, features: GpuRequiredFeatures? = nil,
        targets: [MetalTextureResource] = [], reading groups: [MetalBindGroup] = [],
        bundles: [MetalRenderBundle] = [],
        occlusion: MetalQuerySet? = nil, timestamps: MetalQuerySet? = nil,
        beginning: UInt32? = nil, end: UInt32? = nil,
        _ body: (MetalRenderPass) throws -> R
    ) throws -> R {
        try withExclusivePass {
            let device = commandBuffer.device
            let stream = try MetalRenderBundleEncoder(device: device, context: context, features: features)
            guard let descriptor = source.copy() as? MTLRenderPassDescriptor else {
                throw GpuCapturedError.outOfMemory("Cannot copy the render pass descriptor")
            }
            var compact = CompactColorTargets()
            let extent = try context.renderExtent(descriptor, on: device, compact: &compact)
            let attachments = try targets.isEmpty ? nil : MetalPassAttachments(targets, descriptor: descriptor, actions: textureActions)
            if let occlusion, occlusion.device !== device { throw GpuValidationError("Foreign occlusion query set") }
            let tracker = try occlusion?.attachOcclusion(to: descriptor)
            if let timestamps {
                guard timestamps.device === device else { throw GpuValidationError("Foreign timestamp query set") }
                try timestamps.attachTimestamps(to: descriptor, beginning: beginning, end: end)
            } else if beginning != nil || end != nil {
                throw GpuValidationError("Missing query set for render pass timestamps")
            }
            if !groups.isEmpty {
                let clear = MetalTextureClearEncoder(device: device)
                for group in groups {
                    guard group.device === device else { throw GpuValidationError("Foreign render bind group") }
                    try group.prepareForRead(on: commandBuffer, clear: clear, actions: textureActions)
                }
            }
            for bundle in bundles {
                try context.checkBundle(bundle.context)
                try bundle.prepareForRead(on: commandBuffer, actions: textureActions)
            }
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                throw GpuCapturedError.outOfMemory("Metal could not open the render pass")
            }
            encoder.label = label
            attachments?.encoded(on: commandBuffer, actions: textureActions)
            let pass = MetalRenderPass(encoder: encoder, commands: commandBuffer, stream: stream,
                                       extent: extent, occlusion: tracker, compact: compact, actions: textureActions)
            defer { _ = pass.close() }
            let result = try body(pass)
            if let index = pass.close() {
                throw GpuValidationError(reporting: "Render pass ended with an active occlusion query at index \(index)")
            }
            return result
        }
    }
}
#endif
