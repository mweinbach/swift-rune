/// The render and compute stages that can see a binding.
public struct GpuShaderStages: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let vertex = Self(rawValue: 1)
    public static let fragment = Self(rawValue: 2)
    public static let compute = Self(rawValue: 4)
    public static let vertexFragment: Self = [.vertex, .fragment]
}

public enum GpuTextureViewDimension: Sendable, Hashable {
    case d1, d2, d2Array, cube, cubeArray, d3
}

public enum GpuTextureSampleType: Sendable, Hashable {
    case float(filterable: Bool), depth, sint, uint
}

public enum GpuStorageTextureAccess: Sendable, Hashable {
    case readOnly, writeOnly, readWrite, atomic
}

public enum GpuSamplerBindingType: Sendable, Hashable {
    case filtering, nonFiltering, comparison
}

public enum GpuBufferBindingType: Sendable, Hashable {
    case uniform, storage(readOnly: Bool)
}

public enum GpuBindingType: Sendable, Hashable {
    case texture(sampleType: GpuTextureSampleType = .float(filterable: true),
                 viewDimension: GpuTextureViewDimension = .d2, multisampled: Bool = false)
    case storageTexture(access: GpuStorageTextureAccess, format: GpuTextureFormat,
                        viewDimension: GpuTextureViewDimension = .d2)
    case sampler(GpuSamplerBindingType = .filtering)
    case buffer(type: GpuBufferBindingType, hasDynamicOffset: Bool = false, minBindingSize: UInt64? = nil)
    case externalTexture
    case accelerationStructure(vertexReturn: Bool = false)
}

public struct GpuBindGroupLayoutEntry: Sendable, Hashable {
    public var binding: UInt32
    public var visibility: GpuShaderStages
    public var type: GpuBindingType
    /// Nil means an ordinary resource, distinct from an array of one.
    public var count: UInt32?

    public init(binding: UInt32, visibility: GpuShaderStages, type: GpuBindingType, count: UInt32? = nil) {
        self.binding = binding
        self.visibility = visibility
        self.type = type
        self.count = count
    }
}

public struct GpuBindingArrayLimits: Sendable, Equatable {
    public var maxElementsPerShaderStage: UInt32
    public var maxSamplerElementsPerShaderStage: UInt32

    public init(maxElementsPerShaderStage: UInt32 = 0, maxSamplerElementsPerShaderStage: UInt32 = 0) {
        self.maxElementsPerShaderStage = maxElementsPerShaderStage
        self.maxSamplerElementsPerShaderStage = maxSamplerElementsPerShaderStage
    }

    public init(_ device: GpuDeviceLimits) {
        self.init(maxElementsPerShaderStage: device.maxBindingArrayElementsPerShaderStage,
                  maxSamplerElementsPerShaderStage: device.maxBindingArraySamplerElementsPerShaderStage)
    }

    public init(_ capabilities: MetalCapabilities) {
        self.init(maxElementsPerShaderStage: capabilities.maxBindingArrayElementsPerShaderStage,
                  maxSamplerElementsPerShaderStage: capabilities.maxBindingArraySamplerElementsPerShaderStage)
    }
}

public struct GpuTextureArrayElement: Sendable, Hashable {
    public let format: GpuTextureFormat
    public let aspect: GpuTextureAspect
    public let dimension: GpuTextureViewDimension
    public let sampleCount: UInt32
    public let usage: GpuTextureUsage

    public init(format: GpuTextureFormat, aspect: GpuTextureAspect = .all,
                dimension: GpuTextureViewDimension = .d2, sampleCount: UInt32 = 1, usage: GpuTextureUsage) {
        self.format = format
        self.aspect = aspect
        self.dimension = dimension
        self.sampleCount = sampleCount
        self.usage = usage
    }
}

/// Shared argument-buffer layout and resource validation. A sampler counts
/// against both the per-stage resource budget and the separate sampler budget.
public enum GpuBindingArrays {
    public static let argumentEntryBytes = 8
    public static let minimumTextureMSL = MetalShaderVersion(3, 0)
    public static let minimumBufferMSL = MetalShaderVersion(2, 0)
    public static let metalFeatures: GpuRequiredFeatures = [
        .textureBindingArray, .bufferBindingArray, .storageResourceBindingArray,
        .sampledTextureAndStorageBufferArrayNonUniformIndexing, .storageTextureArrayNonUniformIndexing,
        .partiallyBoundBindingArray,
    ]

    public static func requiredFeatures(
        for type: GpuBindingType, binding: UInt32, label: String = "bind group layout"
    ) throws -> GpuRequiredFeatures {
        switch type {
        case .texture, .sampler:
            return .textureBindingArray
        case .storageTexture:
            return [.textureBindingArray, .storageResourceBindingArray]
        case .buffer(_, true, _):
            throw GpuValidationError(reporting: "\(label): binding \(binding) arrays of buffers do not support dynamic offsets")
        case .buffer(.uniform, false, _):
            return .bufferBindingArray
        case .buffer(.storage, false, _):
            return [.bufferBindingArray, .storageResourceBindingArray]
        case .externalTexture:
            throw GpuValidationError(reporting: "\(label): binding \(binding) arrays of external textures are unsupported")
        case .accelerationStructure:
            throw GpuValidationError(reporting: "\(label): binding \(binding) arrays of acceleration structures are unsupported")
        }
    }

    public static func argumentBufferByteLength(_ count: Int) -> Int? {
        guard count > 0, count <= Int.max / argumentEntryBytes else { return nil }
        return count * argumentEntryBytes
    }

    /// A runtime-sized shader binding still needs at least one Metal slot.
    public static func shaderArrayCount(fromShader: UInt32, fromLayout: UInt32) -> UInt32 {
        max(fromShader, fromLayout, 1)
    }

    public static func validateLayoutEntries(
        _ entries: [GpuBindGroupLayoutEntry], features: GpuRequiredFeatures, limits: GpuBindingArrayLimits,
        label: String = "bind group layout"
    ) throws {
        var seen = Set<UInt32>()
        for entry in entries where !seen.insert(entry.binding).inserted {
            throw GpuValidationError(reporting: "\(label): duplicate bind group layout entry for binding \(entry.binding)")
        }
        for entry in entries {
            guard let count = entry.count else { continue }
            let name = "\(label): binding \(entry.binding)"
            let required = try requiredFeatures(for: entry.type, binding: entry.binding, label: label)
            let missing = required.subtracting(features)
            guard missing.isEmpty else {
                let flags: [(GpuRequiredFeatures, String)] = [
                    (.textureBindingArray, "TEXTURE_BINDING_ARRAY"),
                    (.bufferBindingArray, "BUFFER_BINDING_ARRAY"),
                    (.storageResourceBindingArray, "STORAGE_RESOURCE_BINDING_ARRAY"),
                ]
                let names = flags.compactMap { missing.contains($0.0) ? $0.1 : nil }.joined(separator: " | ")
                throw GpuValidationError(reporting: "\(name) with count \(count) requires \(names)")
            }
            if case .storageTexture(_, _, let dimension) = entry.type, dimension == .cube || dimension == .cubeArray {
                throw GpuValidationError(reporting: "\(name) storage texture binding array cannot use \(dimension) views")
            }
            guard let length = Int(exactly: count), argumentBufferByteLength(length) != nil else {
                throw GpuValidationError(reporting: "\(name) invalid argument buffer element count \(count)")
            }
        }
        try validatePipelineLayoutEntries([entries], limits: limits, label: label)
    }

    public static func validatePipelineLayoutEntries(
        _ groups: [[GpuBindGroupLayoutEntry]], limits: GpuBindingArrayLimits, label: String = "pipeline layout"
    ) throws {
        let stages: [(GpuShaderStages, String)] = [(.vertex, "vertex"), (.fragment, "fragment"), (.compute, "compute")]
        for (stage, name) in stages {
            var elements: UInt64 = 0
            var samplers: UInt64 = 0
            for group in groups {
                for entry in group where entry.visibility.contains(stage) {
                    guard let count = entry.count else { continue }
                    elements += UInt64(count)
                    if case .sampler = entry.type { samplers += UInt64(count) }
                    // Bound the counters before adding another u32 count.
                    if elements > UInt64(limits.maxElementsPerShaderStage) {
                        throw GpuValidationError(reporting: "\(label): \(name) stage binding array elements (\(elements)) exceed max_binding_array_elements_per_shader_stage (\(limits.maxElementsPerShaderStage))")
                    }
                    if samplers > UInt64(limits.maxSamplerElementsPerShaderStage) {
                        throw GpuValidationError(reporting: "\(label): \(name) stage sampler binding array elements (\(samplers)) exceed max_binding_array_sampler_elements_per_shader_stage (\(limits.maxSamplerElementsPerShaderStage))")
                    }
                }
            }
        }
    }

    public static func validateArrayBindingLength(
        _ actual: Int, entry: GpuBindGroupLayoutEntry, features: GpuRequiredFeatures, label: String = "bind group"
    ) throws {
        let name = "\(label): binding \(entry.binding)"
        guard let count = entry.count else {
            throw GpuValidationError(reporting: "\(name) expects a single resource, got an array of length \(actual)")
        }
        guard actual <= count else {
            throw GpuValidationError(reporting: "\(name) array has \(actual) elements, exceeding layout count \(count)")
        }
        guard actual == count || features.contains(.partiallyBoundBindingArray) else {
            throw GpuValidationError(reporting: "\(name) array has \(actual) elements, expected \(count) (enable PARTIALLY_BOUND_BINDING_ARRAY)")
        }
        guard actual > 0 else { throw GpuValidationError(reporting: "\(name) array must contain at least one element") }
    }

    public static func validateSingleBindingExpected(
        _ entry: GpuBindGroupLayoutEntry, label: String = "bind group"
    ) throws {
        guard let count = entry.count else { return }
        throw GpuValidationError(reporting: "\(label): binding \(entry.binding) expects an array of length \(count), got a single resource")
    }

    public static func validateTextureArrayElement(
        _ info: GpuTextureArrayElement, entry: GpuBindGroupLayoutEntry, index: Int, label: String = "bind group"
    ) throws {
        let name = "\(label): binding \(entry.binding)[\(index)]"
        func require(_ dimension: GpuTextureViewDimension) throws {
            if info.dimension != dimension {
                throw GpuValidationError(reporting: "\(name) view dimension \(info.dimension) does not match layout \(dimension)")
            }
        }
        switch entry.type {
        case .texture(_, let dimension, let multisampled):
            guard info.usage.contains(.textureBinding) else {
                throw GpuValidationError(reporting: "\(name) texture lacks TEXTURE_BINDING usage")
            }
            guard !info.format.isCombinedDepthStencil || info.aspect == .depthOnly || info.aspect == .stencilOnly else {
                throw GpuValidationError(reporting: "\(name) combined depth-stencil view must select depth or stencil")
            }
            try require(dimension)
            guard (info.sampleCount > 1) == multisampled else {
                throw GpuValidationError(reporting: "\(name) sample count \(info.sampleCount) does not match layout multisampled=\(multisampled)")
            }
        case .storageTexture(_, let format, let dimension):
            guard info.usage.contains(.storageBinding) else {
                throw GpuValidationError(reporting: "\(name) texture lacks STORAGE_BINDING usage")
            }
            try require(dimension)
            guard info.format == format else {
                throw GpuValidationError(reporting: "\(name) format \(info.format) does not match layout storage format \(format)")
            }
            guard info.sampleCount == 1 else {
                throw GpuValidationError(reporting: "\(name) storage texture cannot be multisampled")
            }
        default:
            throw GpuValidationError(reporting: "\(name) layout does not accept texture arrays")
        }
    }

    @discardableResult
    public static func validateBufferArrayElement(
        _ buffer: MetalWriteCheck.BufferSide, offset: UInt64, size: UInt64? = nil,
        entry: GpuBindGroupLayoutEntry, index: Int, label: String = "bind group"
    ) throws -> UInt64 {
        let name = "\(label): binding \(entry.binding)[\(index)]"
        guard case let .buffer(type, _, minimum) = entry.type else {
            throw GpuValidationError(reporting: "\(name) layout does not accept buffer arrays")
        }
        let required: GpuBufferUsage = type == .uniform ? .uniform : .storage
        guard buffer.usage.contains(required) else {
            throw GpuValidationError(reporting: "\(name) buffer lacks \(type == .uniform ? "UNIFORM" : "STORAGE") usage")
        }
        guard offset <= buffer.size else {
            throw GpuValidationError(reporting: "\(name) offset \(offset) exceeds buffer size \(buffer.size)")
        }
        let length = size ?? (buffer.size - offset)
        guard length > 0 else { throw GpuValidationError(reporting: "\(name) buffer binding size must be non-zero") }
        let (end, overflow) = offset.addingReportingOverflow(length)
        guard !overflow else {
            throw GpuValidationError(reporting: "\(name) offset \(offset) + size \(length) overflows u64")
        }
        guard end <= buffer.size else {
            throw GpuValidationError(reporting: "\(name) range \(offset)..\(end) exceeds buffer size \(buffer.size)")
        }
        if let minimum, length < minimum {
            throw GpuValidationError(reporting: "\(name) buffer binding size \(length) is smaller than min_binding_size \(minimum)")
        }
        return length
    }
}
