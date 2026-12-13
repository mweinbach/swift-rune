/// A resource address is local to a shader module, not to any Metal stage.
public struct MetalResourceBinding: Sendable, Hashable {
    public let group: UInt32
    public let binding: UInt32

    public init(group: UInt32, binding: UInt32) {
        self.group = group
        self.binding = binding
    }
}

public struct MetalStorageBinding: Sendable, Hashable {
    public let resource: MetalResourceBinding
    public let arrayIndex: UInt32

    public init(group: UInt32, binding: UInt32, arrayIndex: UInt32 = 0) {
        resource = .init(group: group, binding: binding)
        self.arrayIndex = arrayIndex
    }
}

public extension MetalShaderStage {
    var visibility: GpuShaderStages {
        switch self {
        case .vertex: .vertex
        case .fragment: .fragment
        case .compute: .compute
        }
    }
}

public extension GpuRequiredFeatures {
    /// Kept separate from BUFFER_BINDING_ARRAY, which allows uniform indexing.
    static let uniformBufferBindingArrays = Self(rawValue: 1 << 40)
}

/// Metal takes vertex buffers from the high end of its binding table.
/// A stage that writes over a vertex slot must restore it before drawing.
public enum MetalVertexBindings {
    public static let bufferCount = 31
    public static let slotCount = 8

    public static func slot(for index: Int) -> Int? {
        (0..<bufferCount).contains(index) ? bufferCount - 1 - index : nil
    }

    public static func clobberMask(at slot: Int) -> UInt8 {
        guard (bufferCount - slotCount..<bufferCount).contains(slot) else { return 0 }
        return 1 << (bufferCount - 1 - slot)
    }
}

/// The binding map is calculated once, in increasing binding order, and
/// shared by shader generation and command encoders. Sparse groups retain
/// their ordinal positions. Resource numbers are independent for each stage.
public struct MetalBindingLayout: Sendable, Equatable {
    public static let groupCountLimit = 8

    public struct Counts: Sendable, Hashable {
        public fileprivate(set) var buffers: UInt8 = 0
        public fileprivate(set) var textures: UInt8 = 0
        public fileprivate(set) var samplers: UInt8 = 0

        private mutating func take(_ path: WritableKeyPath<Self, UInt8>, _ name: String) throws -> UInt8 {
            let current = self[keyPath: path]
            guard current < UInt8.max else {
                throw GpuValidationError("Stage \(name) binding slots exceed maximum (255)")
            }
            self[keyPath: path] += 1
            return current
        }

        fileprivate mutating func allocate(_ entry: GpuBindGroupLayoutEntry) throws -> Target {
            if entry.count != nil { return .argumentBuffer(try take(\.buffers, "buffer")) }
            switch entry.type {
            case .buffer(let type, _, _):
                return .buffer(try take(\.buffers, "buffer"), mutable: type == .storage(readOnly: false))
            case .texture:
                return .texture(try take(\.textures, "texture"), mutable: false)
            case .storageTexture(let access, _, _):
                return .texture(try take(\.textures, "texture"), mutable: access != .readOnly)
            case .sampler:
                return .sampler(try take(\.samplers, "sampler"))
            case .accelerationStructure:
                return .accelerationStructure(try take(\.buffers, "buffer"))
            case .externalTexture:
                guard let slots = GpuExternalTexture.Slots(textures: textures, buffers: buffers) else {
                    throw GpuValidationError("Stage external texture binding slots exceed maximum (255)")
                }
                textures = slots.nextTextures
                buffers = slots.nextBuffers
                return .externalTexture(planes: slots.planes, parameters: slots.parameters)
            }
        }
    }

    public enum Target: Sendable, Hashable {
        case buffer(UInt8, mutable: Bool)
        case texture(UInt8, mutable: Bool)
        case sampler(UInt8)
        case argumentBuffer(UInt8)
        case accelerationStructure(UInt8)
        case externalTexture(planes: SIMD3<UInt8>, parameters: UInt8)
    }

    public struct Stage: Sendable, Equatable {
        public fileprivate(set) var targets: [MetalResourceBinding: Target] = [:]
        public fileprivate(set) var bases: [Counts] = []
        public fileprivate(set) var immediatesBuffer: UInt8?
        public fileprivate(set) var sizesBuffer: UInt8?
        public fileprivate(set) var counts = Counts()

        public func target(group: UInt32, binding: UInt32) -> Target? {
            targets[.init(group: group, binding: binding)]
        }
    }

    public let groups: [[GpuBindGroupLayoutEntry]]
    public let features: GpuRequiredFeatures
    public let immediateSize: UInt32
    public let hasBindingArrays: Bool
    public let storageArrayLengths: [MetalResourceBinding: UInt32]
    public let vertex: Stage
    public let fragment: Stage
    public let compute: Stage

    public init(groups: [[GpuBindGroupLayoutEntry]], features: GpuRequiredFeatures,
                limits: GpuBindingArrayLimits = .init(), maxAccelerationStructuresPerStage: UInt32 = 29,
                immediateSize: UInt32 = 0, label: String = "pipeline layout") throws {
        guard groups.count <= Self.groupCountLimit else {
            throw GpuValidationError("\(label): more than \(Self.groupCountLimit) bind groups")
        }
        guard immediateSize <= MetalComputePassState.maxImmediateSize else {
            throw GpuValidationError("\(label): immediates exceed the 4096-byte limit")
        }
        var arrayLengths: [MetalResourceBinding: UInt32] = [:]
        var hasArrays = false
        var sorted: [[GpuBindGroupLayoutEntry]] = []
        for (index, entries) in groups.enumerated() {
            let group = entries.sorted { $0.binding < $1.binding }
            for entry in group {
                try GpuExternalTexture.validateLayoutEntry(entry, features: features, label: label)
                if case let .accelerationStructure(vertexReturn) = entry.type {
                    try GpuRayQuery.requireFeatures(features, vertexReturn: vertexReturn)
                }
                if let count = entry.count {
                    hasArrays = true
                    if case .buffer(.storage, _, _) = entry.type {
                        arrayLengths[.init(group: UInt32(index), binding: entry.binding)] = count
                    }
                }
            }
            try GpuBindingArrays.validateLayoutEntries(group, features: features, limits: limits, label: label)
            sorted.append(group)
        }
        try GpuBindingArrays.validatePipelineLayoutEntries(sorted, limits: limits, label: label)

        func stage(_ stage: MetalShaderStage) throws -> Stage {
            var result = Stage()
            if immediateSize > 0 {
                result.immediatesBuffer = 0
                result.counts.buffers = 1
            }
            var hasStorage = false
            var accelerationStructures: UInt32 = 0
            for (index, entries) in sorted.enumerated() {
                result.bases.append(result.counts)
                for entry in entries where entry.visibility.contains(stage.visibility) {
                    if case .buffer(.storage, _, _) = entry.type { hasStorage = true }
                    if case .accelerationStructure = entry.type {
                        accelerationStructures += 1
                        if accelerationStructures > maxAccelerationStructuresPerStage {
                            throw GpuValidationError("\(label): \(stage) acceleration structures exceed \(maxAccelerationStructuresPerStage)")
                        }
                    }
                    let key = MetalResourceBinding(group: UInt32(index), binding: entry.binding)
                    result.targets[key] = try result.counts.allocate(entry)
                }
            }
            if hasStorage { result.sizesBuffer = result.counts.buffers }
            return result
        }

        self.groups = sorted
        self.features = features
        self.immediateSize = immediateSize
        hasBindingArrays = hasArrays
        storageArrayLengths = arrayLengths
        vertex = try stage(.vertex)
        fragment = try stage(.fragment)
        compute = try stage(.compute)
    }

    public init(groups: [[GpuBindGroupLayoutEntry]], features: GpuRequiredFeatures,
                deviceLimits: GpuDeviceLimits, immediateSize: UInt32 = 0, label: String = "pipeline layout") throws {
        try self.init(groups: groups, features: features, limits: .init(deviceLimits),
                      maxAccelerationStructuresPerStage: deviceLimits.maxAccelerationStructuresPerShaderStage,
                      immediateSize: immediateSize, label: label)
    }

    public subscript(_ stage: MetalShaderStage) -> Stage {
        switch stage {
        case .vertex: vertex
        case .fragment: fragment
        case .compute: compute
        }
    }

    public func entry(group: UInt32, binding: UInt32) -> GpuBindGroupLayoutEntry? {
        guard let index = Int(exactly: group), groups.indices.contains(index) else { return nil }
        let entries = groups[index]
        var low = 0, high = entries.count
        while low < high {
            let middle = low + (high - low) / 2
            if entries[middle].binding < binding { low = middle + 1 } else { high = middle }
        }
        guard low < entries.count && entries[low].binding == binding else { return nil }
        return entries[low]
    }

    /// A nil value describes a non-acceleration resource. Validate both the
    /// shader's active type and the vertex-return qualifier against the layout.
    public func validateRayBinding(_ key: MetalResourceBinding, stage: MetalShaderStage,
                                   vertexReturn: Bool?) throws {
        try validateShaderBinding(key, stage: stage, isArray: false)
        if let vertexReturn { try GpuRayQuery.requireFeatures(features, vertexReturn: vertexReturn) }
        let required: Bool?
        if case let .accelerationStructure(flag)? = entry(group: key.group, binding: key.binding)?.type {
            required = flag
        } else {
            required = nil
        }
        guard vertexReturn == required else {
            throw GpuValidationError("Acceleration structure binding does not match the pipeline layout")
        }
    }

    /// Apply this check to the shader's active resource list. Unused bindings
    /// in another entry point do not require a layout slot in this stage.
    public func validateShaderBinding(_ key: MetalResourceBinding, stage: MetalShaderStage,
                                      isArray: Bool, nonUniformIndex: Bool = false) throws {
        let name = "\(stage): @group(\(key.group)) @binding(\(key.binding))"
        guard let entry = entry(group: key.group, binding: key.binding), entry.visibility.contains(stage.visibility) else {
            throw GpuValidationError("\(name) is absent from the visible pipeline layout")
        }
        guard isArray == (entry.count != nil) else {
            throw GpuValidationError("\(name) shader binding_array (\(isArray)) does not match pipeline layout count")
        }
        guard nonUniformIndex && isArray else { return }
        let required: GpuRequiredFeatures
        switch entry.type {
        case .texture, .sampler, .buffer(.storage, _, _):
            required = .sampledTextureAndStorageBufferArrayNonUniformIndexing
        case .storageTexture:
            required = .storageTextureArrayNonUniformIndexing
        case .buffer(.uniform, _, _):
            required = .uniformBufferBindingArrays
        case .accelerationStructure:
            required = .accelerationStructureBindingArray
        case .externalTexture:
            throw GpuValidationError("\(name) external texture arrays are unsupported")
        }
        guard features.contains(required) else {
            throw GpuValidationError("\(name) does not support non-uniform array indexing on this device")
        }
    }
}

/// Dynamic offsets and runtime storage lengths usually fit inline. Keep the
/// heap allocation available when a large bind group recurs within a pass.
struct MetalBindingWords: Sendable {
    static let inlineCount = 16
    private var inline = SIMD16<UInt32>()
    private var spilled: [UInt32] = []
    private(set) var count = 0

    mutating func removeAll() {
        count = 0
        if !spilled.isEmpty { spilled.removeAll(keepingCapacity: true) }
    }

    mutating func append(_ word: UInt32) {
        if count < Self.inlineCount {
            inline[count] = word
        } else {
            if count == Self.inlineCount {
                spilled.reserveCapacity(Self.inlineCount * 2)
                for i in 0..<Self.inlineCount { spilled.append(inline[i]) }
            }
            spilled.append(word)
        }
        count += 1
    }

    mutating func replace(with words: [UInt32]) {
        removeAll()
        if words.count > Self.inlineCount {
            spilled.append(contentsOf: words)
            count = words.count
        } else {
            for word in words { append(word) }
        }
    }

    subscript(_ index: Int) -> UInt32 {
        precondition(index >= 0 && index < count)
        return count > Self.inlineCount ? spilled[index] : inline[index]
    }

    func matches(_ other: [UInt32]) -> Bool {
        guard other.count == count else { return false }
        for i in other.indices where other[i] != self[i] { return false }
        return true
    }

    func withBytes<T>(_ body: (UnsafeRawBufferPointer) throws -> T) rethrows -> T {
        if count > Self.inlineCount { return try spilled.withUnsafeBytes(body) }
        return try withUnsafeBytes(of: inline) { bytes in
            try body(UnsafeRawBufferPointer(rebasing: bytes.prefix(count * MemoryLayout<UInt32>.stride)))
        }
    }
}
