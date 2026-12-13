#if canImport(Metal)
import Foundation
@preconcurrency import Metal

public struct MetalBufferBinding {
    private enum Source {
        case direct(MTLBuffer)
        case store(MetalBufferStore)
    }
    private let source: Source
    public var buffer: MTLBuffer {
        switch source {
        case let .direct(buffer): return buffer
        case let .store(store):
            // The store initializer below accepts Metal allocations only.
            guard let buffer = store.metalBuffer else { preconditionFailure("Expected a Metal allocation") }
            return buffer
        }
    }
    var store: MetalBufferStore? {
        if case let .store(store) = source { return store }
        return nil
    }
    public let usage: GpuBufferUsage
    public let offset: UInt64
    public let size: UInt64?
    public let uses: MetalResourceUseCounter?

    public init(_ buffer: MTLBuffer, usage: GpuBufferUsage, offset: UInt64 = 0, size: UInt64? = nil,
                uses: MetalResourceUseCounter? = nil) {
        source = .direct(buffer)
        self.usage = usage
        self.offset = offset
        self.size = size
        self.uses = uses
    }

    public init(_ store: MetalBufferStore, offset: UInt64 = 0, size: UInt64? = nil) throws {
        guard store.metalBuffer != nil else {
            throw GpuValidationError("A portable buffer must be uploaded to Metal before binding")
        }
        source = .store(store)
        usage = store.usage
        uses = nil
        self.offset = offset
        self.size = size
    }

    func length(entry: GpuBindGroupLayoutEntry, index: Int, label: String,
                dynamicOffset: UInt32 = 0) throws -> UInt64 {
        let (start, overflow) = offset.addingReportingOverflow(UInt64(dynamicOffset))
        guard !overflow else { throw GpuValidationError(reporting: "\(label): dynamic offset overflow at binding \(entry.binding)") }
        return try GpuBindingArrays.validateBufferArrayElement(
            .init(size: UInt64(buffer.length), usage: usage), offset: start, size: size,
            entry: entry, index: index, label: label
        )
    }
}

public struct MetalSamplerBinding {
    public let sampler: MTLSamplerState
    public let supportsArgumentBuffers: Bool

    public init(_ sampler: MTLSamplerState, supportsArgumentBuffers: Bool = false) {
        self.sampler = sampler
        self.supportsArgumentBuffers = supportsArgumentBuffers
    }

    public init(device: MTLDevice, descriptor: MTLSamplerDescriptor, features: GpuRequiredFeatures) throws {
        guard let copy = descriptor.copy() as? MTLSamplerDescriptor else {
            throw GpuValidationError("Metal sampler descriptor could not be copied")
        }
        if features.contains(.textureBindingArray) { copy.supportArgumentBuffers = true }
        guard let sampler = device.makeSamplerState(descriptor: copy) else {
            throw GpuValidationError("Metal sampler creation failed")
        }
        self.init(sampler, supportsArgumentBuffers: copy.supportArgumentBuffers)
    }
}

public enum MetalBindingResource {
    case buffer(MetalBufferBinding)
    case texture(MetalTextureBinding)
    case sampler(MetalSamplerBinding)
    case externalTexture(MetalExternalTexture)
    case accelerationStructure(MTLAccelerationStructure, referenced: [MTLAccelerationStructure] = [])
    case tlas(MetalTlas, useResidencySets: Bool = true)
    case buffers([MetalBufferBinding])
    case textures([MetalTextureBinding])
    case samplers([MetalSamplerBinding])
}

/// Immutable snapshots of a validated group. Array arguments contain 64-bit
/// device addresses or resource identifiers. Metal does not retain resources
/// through these identifiers, so their owners travel with the group.
public final class MetalBindGroup {
    enum Bound {
        case buffer(MetalBufferBinding, dynamic: Int?)
        case texture(MetalTextureBinding)
        case sampler(MTLSamplerState)
        case external(MetalExternalTexture.Snapshot)
        case argument(MTLBuffer)
        case accelerationStructure(MTLAccelerationStructure)
        case tlas(MetalTlas, Bool)
    }

    struct Indirect {
        let resource: MTLResource
        var usage: MTLResourceUsage
        var stages: MTLRenderStages
        var compute: Bool
    }

    public let device: MTLDevice
    public let layoutEntries: [GpuBindGroupLayoutEntry]
    public let dynamicCount: Int
    let label: String
    let bindings: [(UInt32, Bound)]
    let indirect: [Indirect]
    let uses: [MetalResourceUseCounter]
    private let samplers: [MTLSamplerState]
    private let stores: [MetalBufferStore]

    /// Each allocation change invalidates an encoder's previous direct binding.
    private let accelerationStructures: [MetalTlas]
    var storageGeneration: UInt64 {
        let buffers = stores.reduce(0) { $0 &+ $1.generation }
        return accelerationStructures.reduce(buffers) { $0 &+ $1.generation }
    }
    private let textureOwners: [AnyObject]
    private let lazyViews: [MetalTextureBinding]
    private let sizes: [UInt32: [UInt32]]

    public var indirectResourceCount: Int { indirect.count }
    public var indirectSamplerCount: Int { samplers.count }

    public init(device: MTLDevice, layout: MetalBindingLayout, group: Int,
                resources: [UInt32: MetalBindingResource], label: String = "bind group") throws {
        guard layout.groups.indices.contains(group) else {
            throw GpuValidationError(reporting: "\(label): no bind group \(group) in pipeline layout")
        }
        let entries = layout.groups[group]
        self.device = device
        self.label = label
        self.layoutEntries = entries
        var dynamicCount = 0
        var accelerationStructures: [MetalTlas] = []
        var stores: [ObjectIdentifier: MetalBufferStore] = [:]
        var bindings: [(UInt32, Bound)] = []
        var indirect: [Indirect] = []
        var indirectIndices: [ObjectIdentifier: Int] = [:]
        var samplers: [ObjectIdentifier: MTLSamplerState] = [:]
        var uses: [ObjectIdentifier: MetalResourceUseCounter] = [:]
        var owners: [ObjectIdentifier: AnyObject] = [:]
        var lazyViews: [ObjectIdentifier: MetalTextureBinding] = [:]
        var sizes: [UInt32: [UInt32]] = [:]

        func track(_ counter: MetalResourceUseCounter?) {
            if let counter { uses[ObjectIdentifier(counter)] = counter }
        }
        func track(_ view: MetalTextureBinding) {
            track(view.uses)
            // Fully written sampled-only textures can never be discarded. A
            // render target can become uninitialized after this group is made.
            if let tracker = view.initialization,
               tracker.hasUninit || (view.owner as? MetalTextureResource)?.plan.usage.contains(.renderAttachment) != false {
                lazyViews[ObjectIdentifier(view.texture)] = view
            }
            if let owner = view.owner { owners[ObjectIdentifier(owner)] = owner }
        }
        func addIndirect(_ resource: MTLResource, usage: MTLResourceUsage, visibility: GpuShaderStages) {
            guard !visibility.isEmpty else { return }
            let key = ObjectIdentifier(resource)
            var stages = MTLRenderStages()
            if visibility.contains(.vertex) { stages.insert(.vertex) }
            if visibility.contains(.fragment) { stages.insert(.fragment) }
            let compute = visibility.contains(.compute)
            if let index = indirectIndices[key] {
                indirect[index].usage.formUnion(usage)
                indirect[index].stages.formUnion(stages)
                if compute { indirect[index].compute = true }
            } else {
                indirectIndices[key] = indirect.count
                indirect.append(.init(resource: resource, usage: usage, stages: stages, compute: compute))
            }
        }

        func argumentBuffer<T>(_ values: [T], entry: GpuBindGroupLayoutEntry) throws {
            guard !entry.visibility.isEmpty else { return }
            guard MemoryLayout<T>.stride == GpuBindingArrays.argumentEntryBytes,
                  let length = GpuBindingArrays.argumentBufferByteLength(values.count),
                  length <= device.maxBufferLength,
                  let buffer = device.makeBuffer(length: length, options: [.storageModeShared, .hazardTrackingModeUntracked])
            else {
                throw GpuCapturedError.outOfMemory("\(label): binding \(entry.binding) could not allocate Metal argument buffer")
            }
            buffer.label = "\(label) binding \(entry.binding)"
            values.withUnsafeBytes { bytes in
                if let source = bytes.baseAddress { buffer.contents().copyMemory(from: source, byteCount: length) }
            }
            bindings.append((entry.binding, .argument(buffer)))
        }

        for entry in entries {
            let binding = entry.binding
            let context = "\(label): binding \(binding)"
            guard let resource = resources[binding] else {
                throw GpuValidationError(reporting: "\(label): missing bind group entry for binding \(binding)")
            }
            func checkDevice(_ other: MTLDevice, index: Int) throws {
                guard other === device else {
                    throw GpuValidationError(reporting: "\(context)[\(index)] belongs to a different Metal device")
                }
            }
            func checkArray(_ count: Int) throws {
                try GpuBindingArrays.validateArrayBindingLength(count, entry: entry, features: layout.features, label: label)
                guard device.argumentBuffersSupport == .tier2 else {
                    throw GpuValidationError(reporting: "\(context) requires tier 2 argument buffers")
                }
            }
            switch resource {
            case let .buffers(buffers):
                try checkArray(buffers.count)
                guard case .buffer(let type, _, _) = entry.type else {
                    throw GpuValidationError(reporting: "\(context) layout does not accept an array of buffers")
                }
                let usage: MTLResourceUsage = type == .storage(readOnly: false) ? [.read, .write] : .read
                var addresses: [UInt64] = []
                var lengths: [UInt32] = []
                addresses.reserveCapacity(buffers.count)
                for (index, value) in buffers.enumerated() {
                    try checkDevice(value.buffer.device, index: index)
                    let length = try value.length(entry: entry, index: index, label: label)
                    if let store = value.store {
                        // A serialized GPU address must remain stable for the
                        // entire lifetime of this argument buffer.
                        store.pinForGPUWrite()
                        stores[ObjectIdentifier(store)] = store
                        track(store.snapshot().uses)
                    }
                    let (address, overflow) = value.buffer.gpuAddress.addingReportingOverflow(value.offset)
                    guard !overflow else { throw GpuValidationError(reporting: "\(context)[\(index)] GPU address overflow") }
                    addresses.append(address)
                    if case .storage = type { lengths.append(UInt32(clamping: length)) }
                    track(value.uses)
                    addIndirect(value.buffer, usage: usage, visibility: entry.visibility)
                }
                if !lengths.isEmpty { sizes[binding] = lengths }
                try argumentBuffer(addresses, entry: entry)
            case let .textures(views):
                try checkArray(views.count)
                let usage: MTLResourceUsage
                switch entry.type {
                case .texture, .storageTexture(.readOnly, _, _): usage = .read
                case .storageTexture(.writeOnly, _, _): usage = .write
                case .storageTexture: usage = [.read, .write]
                default: throw GpuValidationError(reporting: "\(context) layout does not accept an array of textures")
                }
                var ids: [MTLResourceID] = []
                ids.reserveCapacity(views.count)
                for (index, view) in views.enumerated() {
                    try view.validate(for: device, entry: entry, index: index, label: label)
                    ids.append(view.texture.gpuResourceID)
                    track(view)
                    addIndirect(view.texture, usage: usage, visibility: entry.visibility)
                }
                try argumentBuffer(ids, entry: entry)
            case let .samplers(values):
                try checkArray(values.count)
                guard case .sampler = entry.type else {
                    throw GpuValidationError(reporting: "\(context) layout does not accept an array of samplers")
                }
                var ids: [MTLResourceID] = []
                ids.reserveCapacity(values.count)
                for (index, value) in values.enumerated() {
                    try checkDevice(value.sampler.device, index: index)
                    guard value.supportsArgumentBuffers else {
                        throw GpuValidationError(reporting: "\(context)[\(index)] sampler lacks argument buffer support")
                    }
                    ids.append(value.sampler.gpuResourceID)
                    if !entry.visibility.isEmpty { samplers[ObjectIdentifier(value.sampler)] = value.sampler }
                }
                try argumentBuffer(ids, entry: entry)
            case let .buffer(value):
                try GpuBindingArrays.validateSingleBindingExpected(entry, label: label)
                try checkDevice(value.buffer.device, index: 0)
                let length = try value.length(entry: entry, index: 0, label: label)
                var dynamic: Int?
                if case .buffer(_, true, _) = entry.type {
                    dynamic = dynamicCount
                    dynamicCount += 1
                }
                if case .buffer(.storage, _, _) = entry.type { sizes[binding] = [UInt32(clamping: length)] }
                if let store = value.store {
                    stores[ObjectIdentifier(store)] = store
                    if case .buffer(.storage(readOnly: false), _, _) = entry.type { store.pinForGPUWrite() }
                }
                track(value.uses)
                bindings.append((binding, .buffer(value, dynamic: dynamic)))
            case let .texture(view):
                try GpuBindingArrays.validateSingleBindingExpected(entry, label: label)
                if entry.type == .externalTexture {
                    let external = try MetalExternalTexture.Snapshot(device: device, view: view, binding: binding, label: label)
                    bindings.append((binding, .external(external)))
                } else {
                    try view.validate(for: device, entry: entry, index: 0, label: label)
                    bindings.append((binding, .texture(view)))
                }
                track(view)
            case let .sampler(value):
                try GpuBindingArrays.validateSingleBindingExpected(entry, label: label)
                guard case .sampler = entry.type else { throw GpuValidationError(reporting: "\(context) does not accept a sampler") }
                try checkDevice(value.sampler.device, index: 0)
                bindings.append((binding, .sampler(value.sampler)))
            case let .externalTexture(value):
                guard entry.type == .externalTexture else {
                    throw GpuValidationError(reporting: "\(context) does not accept an external texture")
                }
                let external = try value.snapshot(for: device, binding: binding, label: label)
                for view in external.views { track(view) }
                bindings.append((binding, .external(external)))
            case let .tlas(tlas, residency):
                guard case let .accelerationStructure(vertexReturn) = entry.type else {
                    throw GpuValidationError("TLAS binding requires an acceleration structure in the layout")
                }
                if vertexReturn && !tlas.flags.contains(.allowRayHitVertexReturn) {
                    throw GpuValidationError("TLAS binding requires ray hit vertex return")
                }
                try checkDevice(tlas.structure.device, index: 0)
                accelerationStructures.append(tlas)
                bindings.append((binding, .tlas(tlas, residency)))
            case let .accelerationStructure(value, referenced):
                guard case .accelerationStructure = entry.type else {
                    throw GpuValidationError(reporting: "\(context) does not accept an acceleration structure")
                }
                try checkDevice(value.device, index: 0)
                for (index, dependency) in referenced.enumerated() {
                    try checkDevice(dependency.device, index: index)
                    addIndirect(dependency, usage: .read, visibility: entry.visibility)
                }
                bindings.append((binding, .accelerationStructure(value)))
            }
        }
        self.dynamicCount = dynamicCount
        self.accelerationStructures = accelerationStructures
        self.stores = Array(stores.values)
        self.bindings = bindings
        self.indirect = indirect
        self.uses = Array(uses.values)
        self.samplers = Array(samplers.values)
        self.textureOwners = Array(owners.values)
        self.lazyViews = Array(lazyViews.values)
        self.sizes = sizes
    }

    var needsTextureInitialization: Bool { needsTextureInitialization(in: nil) }

    func needsTextureInitialization(in actions: MetalSharedActions?) -> Bool {
        lazyViews.contains { view in
            guard let tracker = view.initialization else { return false }
            if let actions, let owner = view.owner as? MetalTextureResource, owner.plan.shared {
                if actions.initialized(owner, in: tracker.trackedRange) { return false }
                if actions.discarded(owner, in: tracker.trackedRange) { return true }
            }
            return tracker.hasUninit
        }
    }

    /// Zero newly allocated or discarded subresources without touching
    /// neighboring levels that already contain valid data. MetalTextureResource
    /// views address the same backing state through view-local coordinates.
    public func prepareForRead(on commands: MTLCommandBuffer, clear: MetalTextureClearEncoder) throws {
        try prepareForRead(on: commands, clear: clear, actions: nil)
    }

    func prepareForRead(on commands: MTLCommandBuffer, clear: MetalTextureClearEncoder,
                        actions: MetalSharedActions?) throws {
        for view in lazyViews {
            guard let tracker = view.initialization else { continue }
            if let actions, let owner = view.owner as? MetalTextureResource, owner.plan.shared {
                // A render target can be discarded by another submitted recording.
                // Check it in queue order even when the current contents are valid.
                if owner.plan.needsRenderTarget || tracker.hasUninit {
                    try actions.read(owner, tracker.trackedRange) { cell in
                        try owner.clearShared(cell, on: commands, with: clear)
                    }
                }
                continue
            }
            guard tracker.hasUninit else { continue }
            let format = view.plane.info.format
            guard let target = MetalWriteCheck.Target(texture: view.texture, format: format) else {
                throw GpuValidationError(reporting: "\(label): incompatible initialization tracker view")
            }
            let layers = target.dimension == .d3 ? 1 : target.size.depthOrArrayLayers
            for layer in 0..<layers {
                for mip in 0..<target.mips where tracker.isUninit(.init(mip: mip, layer: layer)) {
                    let range = GpuImageSubresourceRange(baseMipLevel: mip, mipLevelCount: 1,
                                                         baseArrayLayer: layer, arrayLayerCount: 1)
                    try clear.clear(commands, texture: view.texture, format: format, range: range, initialization: tracker)
                }
            }
        }
    }

    public func storageLength(binding: UInt32, arrayIndex: UInt32 = 0) -> UInt32 {
        guard let lengths = sizes[binding], let index = Int(exactly: arrayIndex), lengths.indices.contains(index)
        else { return 0 }
        return lengths[index]
    }

    func validateOffsets(_ offsets: [UInt32]) throws {
        guard offsets.count == dynamicCount else {
            throw GpuValidationError(reporting: "\(label): expected \(dynamicCount) dynamic offsets, got \(offsets.count)")
        }
        guard dynamicCount > 0 else { return }
        for (binding, resource) in bindings {
            if case let .buffer(value, index?) = resource,
               let entry = layoutEntries.first(where: { $0.binding == binding }) {
                _ = try value.length(entry: entry, index: 0, label: label, dynamicOffset: offsets[index])
            }
        }
    }
}
#endif
