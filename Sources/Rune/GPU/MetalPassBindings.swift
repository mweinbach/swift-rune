#if canImport(Metal)
import Foundation
@preconcurrency import Metal

/// Keep argument resources, including samplers, alive through completion even
/// when the command buffer uses unretained references. This object does not
/// hold the command buffer, so dropping an unsubmitted buffer releases it too.
private final class MetalPassResources: @unchecked Sendable {
    private let lock = NSLock()
    private var groups: [ObjectIdentifier: MetalBindGroup] = [:]
    private var temporary: [MTLBuffer] = []
    private var snapshots: [ObjectIdentifier: MetalBufferStore.Snapshot] = [:]
    private struct Resolved {
        let store: MetalBufferStore
        let generation: UInt64
        let buffer: MTLBuffer
    }
    private var recent: [Resolved] = []
    private var next = 0
    private var completed = false
    private let directUses = MetalSubmissionKeep()

    func retain(_ group: MetalBindGroup, recording: MetalSharedActions?) throws {
        try lock.withLock {
            guard !completed else { throw GpuValidationError("This Metal pass has already completed") }
            let key = ObjectIdentifier(group)
            if groups[key] != nil { return }
            let uses = recording?.encodedUses ?? directUses
            for counter in group.uses { uses.use(counter) }
            groups[key] = group
        }
    }

    func retain(_ buffer: MTLBuffer) throws {
        try lock.withLock {
            guard !completed else { throw GpuValidationError("This Metal pass has already completed") }
            temporary.append(buffer)
        }
    }

    func snapshot(_ store: MetalBufferStore) throws -> MTLBuffer {
        let generation = store.generation
        return try lock.withLock {
            guard !completed else { throw GpuValidationError("This Metal pass has already completed") }
            if let cached = recent.first(where: { $0.store === store && $0.generation == generation }) {
                return cached.buffer
            }
            let value = store.snapshot()
            guard let buffer = value.metalBuffer else { throw GpuValidationError("Missing Metal allocation") }
            snapshots[ObjectIdentifier(buffer)] = value
            let resolved = Resolved(store: store, generation: value.generation, buffer: buffer)
            if recent.count < 8 {
                recent.append(resolved)
            } else {
                recent[next] = resolved
                next = (next + 1) & 7
            }
            return buffer
        }
    }

    func release() {
        let keep = lock.withLock {
            let old = (groups, temporary, snapshots, recent)
            recent = []
            snapshots = [:]
            groups = [:]
            temporary = []
            completed = true
            directUses.clearForReuse()
            return old
        }
        withExtendedLifetime(keep) {}
    }

    deinit { release() }
}

/// Per-command-buffer dynamic bindings. Create one per pass, bind groups by
/// pipeline index, and apply before each dispatch or draw. The same group may
/// be reused in multiple compatible layouts without repacking its resources.
public final class MetalPassBindings {
    private struct BoundGroup {
        var group: MetalBindGroup?
        var offsets = MetalBindingWords()
        var dirty = GpuShaderStages()
        var generation: UInt64 = 0
    }

    private enum Encoder {
        case vertex(MTLRenderCommandEncoder)
        case fragment(MTLRenderCommandEncoder)
        case compute(MTLComputeCommandEncoder)

        var stage: MetalShaderStage {
            switch self {
            case .vertex: .vertex
            case .fragment: .fragment
            case .compute: .compute
            }
        }

        func setBuffer(_ buffer: MTLBuffer, offset: Int, slot: Int) {
            switch self {
            case .vertex(let enc): enc.setVertexBuffer(buffer, offset: offset, index: slot)
            case .fragment(let enc): enc.setFragmentBuffer(buffer, offset: offset, index: slot)
            case .compute(let enc): enc.setBuffer(buffer, offset: offset, index: slot)
            }
        }

        func setBytes(_ bytes: UnsafeRawBufferPointer, slot: Int) {
            guard let data = bytes.baseAddress, !bytes.isEmpty else { return }
            switch self {
            case .vertex(let enc): enc.setVertexBytes(data, length: bytes.count, index: slot)
            case .fragment(let enc): enc.setFragmentBytes(data, length: bytes.count, index: slot)
            case .compute(let enc): enc.setBytes(data, length: bytes.count, index: slot)
            }
        }

        func setTexture(_ texture: MTLTexture, slot: Int) {
            switch self {
            case .vertex(let enc): enc.setVertexTexture(texture, index: slot)
            case .fragment(let enc): enc.setFragmentTexture(texture, index: slot)
            case .compute(let enc): enc.setTexture(texture, index: slot)
            }
        }

        func setSampler(_ sampler: MTLSamplerState, slot: Int) {
            switch self {
            case .vertex(let enc): enc.setVertexSamplerState(sampler, index: slot)
            case .fragment(let enc): enc.setFragmentSamplerState(sampler, index: slot)
            case .compute(let enc): enc.setSamplerState(sampler, index: slot)
            }
        }

        func useRayDependency(_ resource: MTLResource) {
            switch self {
            case .vertex(let enc): enc.useResource(resource, usage: .read, stages: .vertex)
            case .fragment(let enc): enc.useResource(resource, usage: .read, stages: .fragment)
            case .compute(let enc): enc.useResource(resource, usage: .read)
            }
        }

        func setAccelerationStructure(_ value: MTLAccelerationStructure, slot: Int) {
            switch self {
            case .vertex(let enc): enc.setVertexAccelerationStructure(value, bufferIndex: slot)
            case .fragment(let enc): enc.setFragmentAccelerationStructure(value, bufferIndex: slot)
            case .compute(let enc): enc.setAccelerationStructure(value, bufferIndex: slot)
            }
        }
    }

    private let device: MTLDevice
    private let commands: MTLCommandBuffer
    private let clears: MetalTextureClearEncoder
    var textureActions: MetalSharedActions?
    private let keep = MetalPassResources()
    private var bound: [BoundGroup]
    private var sizes = MetalBindingWords()
    private var vertex = MetalStageSlots()
    private var fragment = MetalStageSlots()
    private var compute = MetalStageSlots()
    private subscript(stage: MetalShaderStage) -> MetalStageSlots {
        get {
            switch stage {
            case .vertex: vertex
            case .fragment: fragment
            case .compute: compute
            }
        }
        _modify {
            switch stage {
            case .vertex: yield &vertex
            case .fragment: yield &fragment
            case .compute: yield &compute
            }
        }
    }

    // Layout changes invalidate logical bindings, not the encoder's hardware
    // slots. An explicit encoder override or a new pass always clears both.
    func inheritHardware(from previous: MetalPassBindings?) {
        guard let previous else { return }
        vertex = previous.vertex
        fragment = previous.fragment
        compute = previous.compute
        lastEncoder = previous.lastEncoder
    }

    func invalidateVertexBuffer(_ slot: Int) { vertex.invalidateBuffer(slot) }

    private var uploadedSizes: [MetalShaderStage: [MetalStorageBinding]] = [:]
    private var immediates: [UInt8]
    private var immediateDirty: GpuShaderStages = [.vertexFragment, .compute]
    private weak var lastEncoder: AnyObject?
    public let layout: MetalBindingLayout
    public private(set) var vertexClobbered: UInt8 = 0

    public init(commandBuffer: MTLCommandBuffer, layout: MetalBindingLayout) throws {
        for stage: MetalShaderStage in [.vertex, .fragment, .compute] {
            let map = layout[stage]
            let buffers = Int(map.counts.buffers) + (map.sizesBuffer == nil ? 0 : 1)
            guard buffers <= MetalVertexBindings.bufferCount, map.counts.textures <= 128, map.counts.samplers <= 16 else {
                throw GpuValidationError(reporting: "Too many direct Metal bindings for the \(stage) stage")
            }
        }
        self.device = commandBuffer.device
        commands = commandBuffer
        clears = .init(device: commandBuffer.device)
        self.layout = layout
        bound = Array(repeating: BoundGroup(), count: layout.groups.count)
        immediates = Array(repeating: 0, count: Int(layout.immediateSize))
        commandBuffer.addCompletedHandler { [keep] _ in keep.release() }
    }

    /// Returns true when the pass binding or its dynamic offsets changed.
    /// Bind newly allocated textures before opening the encoder. An existing
    /// group can also be prepared explicitly with prepareForRead(on:clear:).
    @discardableResult
    public func setBindGroup(_ group: MetalBindGroup?, index: Int, offsets: [UInt32] = []) throws -> Bool {
        guard bound.indices.contains(index) else { throw GpuValidationError(reporting: "Invalid bind group index \(index)") }
        if bound[index].group === group && bound[index].offsets.matches(offsets) { return false }
        if let group {
            guard group.device === device, group.layoutEntries == layout.groups[index] else {
                throw GpuValidationError(reporting: "Bind group \(index) has a different layout or device")
            }
            try group.validateOffsets(offsets)
            try group.prepareForRead(on: commands, clear: clears, actions: textureActions)
            try keep.retain(group, recording: textureActions)
        } else if !offsets.isEmpty {
            throw GpuValidationError("Dynamic offsets supplied for an unbound group")
        }
        bound[index].group = group
        bound[index].generation = group?.storageGeneration ?? 0
        bound[index].offsets.replace(with: offsets)
        bound[index].dirty = [.vertexFragment, .compute]
        uploadedSizes.removeAll(keepingCapacity: true)
        return true
    }

    public func setImmediates(offset: Int = 0, bytes: [UInt8]) throws {
        guard offset >= 0 && offset <= immediates.count && bytes.count <= immediates.count - offset else {
            throw GpuValidationError("Immediate data exceeds the pipeline layout")
        }
        immediates.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        immediateDirty = [.vertexFragment, .compute]
    }

    /// Replay resolves a buffer store when the draw is encoded. Retain the
    /// chosen generation until the same command buffer finishes on the GPU.
    func snapshot(_ store: MetalBufferStore) throws -> MTLBuffer {
        try keep.snapshot(store)
    }

    public func takeClobberedVertexSlots() -> UInt8 {
        defer { vertexClobbered = 0 }
        return vertexClobbered
    }

    /// Call after overriding bindings directly on the current encoder.
    public func invalidate() {
        vertex.reset()
        fragment.reset()
        compute.reset()
        uploadedSizes.removeAll(keepingCapacity: true)
        for index in bound.indices { bound[index].dirty = [.vertexFragment, .compute] }
        immediateDirty = [.vertexFragment, .compute]
    }

    private func prepare(_ encoder: MTLCommandEncoder) throws {
        guard encoder.device === device else { throw GpuValidationError("Command encoder belongs to a different Metal device") }
        if lastEncoder !== encoder {
            invalidate()
            lastEncoder = encoder
        }
        for index in bound.indices {
            guard let group = bound[index].group else { continue }
            let generation = group.storageGeneration
            if generation != bound[index].generation {
                bound[index].generation = generation
                bound[index].dirty = [.vertexFragment, .compute]
            }
        }
    }

    public func apply(to encoder: MTLComputeCommandEncoder, sizes: [MetalStorageBinding] = []) throws {
        try prepare(encoder)
        for index in bound.indices where bound[index].dirty.contains(.compute) {
            guard let group = bound[index].group else { continue }
            try bind(group, at: index, to: .compute(encoder))
            for use in group.indirect where use.compute {
                encoder.useResource(use.resource, usage: use.usage)
            }
            bound[index].dirty.remove(.compute)
        }
        try uploadExtras(.compute(encoder), storage: sizes)
    }

    public func apply(to encoder: MTLRenderCommandEncoder, vertexSizes: [MetalStorageBinding] = [],
                      fragmentSizes: [MetalStorageBinding] = []) throws {
        try prepare(encoder)
        for index in bound.indices where !bound[index].dirty.intersection(.vertexFragment).isEmpty {
            guard let group = bound[index].group else { continue }
            try bind(group, at: index, to: .vertex(encoder))
            try bind(group, at: index, to: .fragment(encoder))
            for use in group.indirect where !use.stages.isEmpty {
                encoder.useResource(use.resource, usage: use.usage, stages: use.stages)
            }
            bound[index].dirty.subtract(.vertexFragment)
        }
        try uploadExtras(.vertex(encoder), storage: vertexSizes)
        try uploadExtras(.fragment(encoder), storage: fragmentSizes)
    }

    private func bind(_ group: MetalBindGroup, at index: Int, to encoder: Encoder) throws {
        let stage = layout[encoder.stage]
        func bufferSlot(_ slot: UInt8) -> Int {
            if encoder.stage == .vertex { vertexClobbered |= MetalVertexBindings.clobberMask(at: Int(slot)) }
            return Int(slot)
        }
        func setBuffer(_ buffer: MTLBuffer, offset: Int, slot: UInt8) {
            let address = UInt(bitPattern: ObjectIdentifier(buffer))
            if self[encoder.stage].bindBuffer(Int(slot), address, offset) {
                encoder.setBuffer(buffer, offset: offset, slot: bufferSlot(slot))
            }
        }
        func setTexture(_ texture: MTLTexture, slot: Int) {
            let address = UInt(bitPattern: ObjectIdentifier(texture))
            if self[encoder.stage].bindTexture(slot, address) {
                encoder.setTexture(texture, slot: slot)
            }
        }
        for (number, resource) in group.bindings {
            guard let target = stage.target(group: UInt32(index), binding: number) else { continue }
            switch (target, resource) {
            case let (.argumentBuffer(slot), .argument(buffer)):
                setBuffer(buffer, offset: 0, slot: slot)
            case let (.buffer(slot, _), .buffer(value, dynamic)):
                let extra = dynamic.map { bound[index].offsets[$0] } ?? 0
                let buffer = try value.store.map { try keep.snapshot($0) } ?? value.buffer
                setBuffer(buffer, offset: Int(value.offset + UInt64(extra)), slot: slot)
            case let (.texture(slot, _), .texture(view)):
                setTexture(view.texture, slot: Int(slot))
            case let (.sampler(slot), .sampler(sampler)):
                let address = UInt(bitPattern: ObjectIdentifier(sampler))
                if self[encoder.stage].bindSampler(Int(slot), address) {
                    encoder.setSampler(sampler, slot: Int(slot))
                }
            case let (.externalTexture(planes, parameters), .external(external)):
                for slot in 0..<3 {
                    setTexture(external.planes[slot], slot: Int(planes[slot]))
                }
                setBuffer(external.parameters, offset: 0, slot: parameters)
            case let (.accelerationStructure(slot), .accelerationStructure(value)):
                self[encoder.stage].invalidateBuffer(Int(slot))
                encoder.setAccelerationStructure(value, slot: bufferSlot(slot))
            case let (.accelerationStructure(slot), .tlas(tlas, residency)):
                let dependencies = try tlas.snapshotDependencies()
                let resources = MetalRayResources()
                resources.register(dependencies, on: commands, residency: residency, use: encoder.useRayDependency)
                resources.retainUntilComplete(commands)
                self[encoder.stage].invalidateBuffer(Int(slot))
                encoder.setAccelerationStructure(tlas.structure, slot: bufferSlot(slot))
            default:
                throw GpuValidationError(reporting: "\(group.label): incompatible Metal target for binding \(number)")
            }
        }
    }

    private func uploadExtras(_ encoder: Encoder, storage: [MetalStorageBinding]) throws {
        let stage = layout[encoder.stage]
        let visibility = encoder.stage.visibility
        if let slot = stage.immediatesBuffer, immediateDirty.contains(visibility) {
            self[encoder.stage].invalidateBuffer(Int(slot))
            immediates.withUnsafeBytes { encoder.setBytes($0, slot: Int(slot)) }
            immediateDirty.remove(visibility)
        }
        guard !storage.isEmpty, uploadedSizes[encoder.stage] != storage else { return }
        guard let slot = stage.sizesBuffer else {
            throw GpuValidationError("Shader storage lengths requested without a sizes buffer slot")
        }
        sizes.removeAll()
        for key in storage {
            let group = Int(key.resource.group)
            let size = bound.indices.contains(group)
                ? bound[group].group?.storageLength(binding: key.resource.binding, arrayIndex: key.arrayIndex)
                : nil
            sizes.append(size ?? 0)
        }
        self[encoder.stage].invalidateBuffer(Int(slot))
        try sizes.withBytes { bytes in
            if bytes.count <= MetalComputePassState.maxImmediateSize {
                encoder.setBytes(bytes, slot: Int(slot))
            } else {
                guard let base = bytes.baseAddress, bytes.count <= device.maxBufferLength,
                      let buffer = device.makeBuffer(length: bytes.count, options: .storageModeShared) else {
                    throw GpuCapturedError.outOfMemory("Metal could not allocate \(bytes.count)-byte storage sizes buffer")
                }
                buffer.contents().copyMemory(from: base, byteCount: bytes.count)
                buffer.label = "Rune storage sizes"
                try keep.retain(buffer)
                encoder.setBuffer(buffer, offset: 0, slot: Int(slot))
            }
        }
        uploadedSizes[encoder.stage] = storage
        if encoder.stage == .vertex { vertexClobbered |= MetalVertexBindings.clobberMask(at: Int(slot)) }
    }
}
#endif
