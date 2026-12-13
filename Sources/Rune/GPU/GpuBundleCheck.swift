// crates/rune-gpu/src/bundle_check.rs

public enum GpuIndexFormat: UInt32, Equatable, Sendable {
    case uint16 = 2
    case uint32 = 4

    public var stride: UInt64 { UInt64(rawValue) }
}

public extension GpuTextureFormat {
    /// WebGPU's color-target budget is per sample. Normalized four-channel
    /// formats and packed RGB formats cost eight bytes in this table.
    var targetPixelByteCost: UInt32? {
        switch self {
        case .rgba8Unorm, .rgba8Snorm, .rgba8UnormSrgb, .bgra8Unorm, .bgra8UnormSrgb,
             .rgb10a2Unorm, .rgb10a2Uint, .rg11b10Ufloat: return 8
        case .r64Uint: return 8
        default: return targetComponentAlignment == nil ? nil : blockCopySize()
        }
    }

    var targetComponentAlignment: UInt32? {
        switch self {
        case .r8Unorm, .r8Snorm, .r8Uint, .r8Sint,
             .rg8Unorm, .rg8Snorm, .rg8Uint, .rg8Sint,
             .rgba8Unorm, .rgba8Snorm, .rgba8UnormSrgb, .rgba8Uint, .rgba8Sint,
             .bgra8Unorm, .bgra8UnormSrgb: return 1
        case .r16Uint, .r16Sint, .r16Unorm, .r16Snorm, .r16Float,
             .rg16Uint, .rg16Sint, .rg16Unorm, .rg16Snorm, .rg16Float,
             .rgba16Uint, .rgba16Sint, .rgba16Unorm, .rgba16Snorm, .rgba16Float: return 2
        case .r32Uint, .r32Sint, .r32Float, .r64Uint, .rg32Uint, .rg32Sint, .rg32Float,
             .rgba32Uint, .rgba32Sint, .rgba32Float, .rgb10a2Uint, .rgb10a2Unorm, .rg11b10Ufloat: return 4
        default: return nil
        }
    }
}

/// Target slots include unused locations. Pipeline, bundle and pass must
/// agree on the locations, sample count, multiview and depth-stencil format.
public struct GpuPassContext: Sendable, Hashable {
    public let colorFormats: [GpuTextureFormat?]
    public let depthStencil: GpuTextureFormat?
    public let sampleCount: UInt32
    public let multiview: UInt32?
    public let depthReadOnly: Bool
    public let stencilReadOnly: Bool

    public init(
        colorFormats: [GpuTextureFormat?], depthStencil: GpuTextureFormat? = nil,
        sampleCount: UInt32 = 1, multiview: UInt32? = nil,
        depthReadOnly: Bool = false, stencilReadOnly: Bool = false
    ) {
        self.colorFormats = colorFormats
        self.depthStencil = depthStencil
        self.sampleCount = sampleCount
        self.multiview = multiview
        self.depthReadOnly = depthReadOnly || depthStencil?.hasDepthAspect != true
        self.stencilReadOnly = stencilReadOnly || depthStencil?.hasStencilAspect != true
    }

    public func validateBundle(
        limits: GpuDeviceLimits = .defaults,
        features: GpuRequiredFeatures, samples: MetalSampleCounts
    ) throws {
        if let multiview, multiview == 0 || !features.contains(.multiview) {
            throw GpuValidationError("Render bundle multiview requires enabled multiview and a nonzero count")
        }
        guard [1, 2, 4, 8].contains(sampleCount) else {
            throw GpuValidationError(reporting: "Unsupported render bundle sample count \(sampleCount)")
        }
        let limit = Int(min(8, limits.maxColorAttachments))
        guard colorFormats.count <= limit else {
            throw GpuValidationError(reporting: "Render bundle exceeds the device limit of \(limit) color attachments")
        }
        func check(_ format: GpuTextureFormat) throws {
            let info = format.features(adapter: features, samples: samples)
            guard info.allowedUsages.contains(.renderAttachment) else {
                throw GpuValidationError(reporting: "Format \(format) is not renderable on this device")
            }
            guard info.flags.sampleCountSupported(sampleCount) else {
                throw GpuValidationError(reporting: "Format \(format) does not support sample count \(sampleCount)")
            }
        }
        var bytes: UInt32 = 0
        for (i, slot) in colorFormats.enumerated() {
            guard let format = slot else { continue }
            guard !format.isDepthStencil else {
                throw GpuValidationError(reporting: "Color attachment \(i) is a depth or stencil format")
            }
            try check(format)
            guard let align = format.targetComponentAlignment, let cost = format.targetPixelByteCost else {
                throw GpuValidationError(reporting: "Missing color attachment byte cost for \(format)")
            }
            // At most eight attachments of sixteen bytes each.
            bytes = ((bytes + align - 1) / align) * align + cost
        }
        guard bytes <= limits.maxColorAttachmentBytesPerSample else {
            throw GpuValidationError(reporting: "Color attachments use \(bytes) bytes per sample, exceeding \(limits.maxColorAttachmentBytesPerSample)")
        }
        if let depthStencil {
            guard depthStencil.isDepthStencil else {
                throw GpuValidationError("Depth or stencil attachment must have a depth or stencil aspect")
            }
            try check(depthStencil)
        } else if bytes == 0 {
            throw GpuValidationError("Render bundle requires at least one color or depth-stencil attachment")
        }
    }

    public func checkPipeline(_ pipeline: Self, writesDepth: Bool, writesStencil: Bool) throws {
        try checkTargets(pipeline)
        if writesDepth && depthReadOnly { throw GpuValidationError("Pipeline writes a read-only depth attachment") }
        if writesStencil && stencilReadOnly { throw GpuValidationError("Pipeline writes a read-only stencil attachment") }
    }

    public func checkBundle(_ bundle: Self) throws {
        try checkTargets(bundle)
        if depthReadOnly && !bundle.depthReadOnly { throw GpuValidationError("Bundle writes a read-only depth attachment") }
        if stencilReadOnly && !bundle.stencilReadOnly { throw GpuValidationError("Bundle writes a read-only stencil attachment") }
    }

    private func checkTargets(_ actual: Self) throws {
        guard actual.colorFormats == colorFormats else { throw GpuValidationError("Mismatched color formats") }
        guard actual.depthStencil == depthStencil else { throw GpuValidationError("Mismatched depth-stencil format") }
        guard actual.sampleCount == sampleCount else { throw GpuValidationError("Mismatched sample count") }
        guard actual.multiview == multiview else { throw GpuValidationError("Mismatched multiview mode") }
    }
}

public enum GpuBundleCheck {
    @discardableResult
    public static func indexBuffer(
        usage: GpuBufferUsage, format: GpuIndexFormat, offset: UInt64, size: UInt64? = nil, bufferSize: UInt64
    ) throws -> UInt64 {
        guard usage.contains(.index) else { throw GpuValidationError("Index buffer requires index usage") }
        return try range(offset, size, in: bufferSize, alignment: format.stride) / format.stride
    }

    public static func indexedDrawRange(_ indices: Range<UInt32>, limit: UInt64) throws {
        let last = indices.isEmpty ? indices.lowerBound : indices.upperBound
        guard UInt64(last) <= limit else {
            throw GpuValidationError(reporting: "Indexed draw \(indices) exceeds bound index count \(limit)")
        }
    }

    public static func vertexBuffer(
        usage: GpuBufferUsage, offset: UInt64, size: UInt64? = nil, bufferSize: UInt64
    ) throws {
        guard usage.contains(.vertex) else { throw GpuValidationError("Vertex buffer requires vertex usage") }
        _ = try range(offset, size, in: bufferSize, alignment: 4)
    }

    private static func range(_ offset: UInt64, _ size: UInt64?, in length: UInt64, alignment: UInt64) throws -> UInt64 {
        guard offset.isMultiple(of: alignment), Int(exactly: offset) != nil else {
            throw GpuValidationError(reporting: "Buffer offset exceeds platform width or is not a multiple of \(alignment)")
        }
        guard offset <= length, size != 0, size ?? 0 <= length - offset else {
            throw GpuValidationError("Buffer range is empty or exceeds the allocation")
        }
        return size ?? (length - offset)
    }

    public static func immediates(offset: UInt32, length: Int, layoutSize: UInt32, maximum: UInt32) throws {
        guard let bytes = UInt32(exactly: length), offset.isMultiple(of: 4), bytes.isMultiple(of: 4) else {
            throw GpuValidationError("Immediate offset and length must be 32-bit multiples of four")
        }
        let cap = min(layoutSize, maximum)
        guard offset <= cap, bytes <= cap - offset else {
            throw GpuValidationError(reporting: "Immediate data exceeds pipeline limit of \(cap) bytes")
        }
    }
}
