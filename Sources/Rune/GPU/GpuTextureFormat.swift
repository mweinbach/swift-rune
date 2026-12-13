#if canImport(Metal)
@preconcurrency import Metal
#endif

public enum GpuASTCBlock: String, Sendable, Hashable, CaseIterable, Codable {
    case b4x4, b5x4, b5x5, b6x5, b6x6, b8x5, b8x6, b8x8
    case b10x5, b10x6, b10x8, b10x10, b12x10, b12x12

    public var dimensions: (width: UInt32, height: UInt32) {
        switch self {
        case .b4x4: (4, 4)
        case .b5x4: (5, 4)
        case .b5x5: (5, 5)
        case .b6x5: (6, 5)
        case .b6x6: (6, 6)
        case .b8x5: (8, 5)
        case .b8x6: (8, 6)
        case .b8x8: (8, 8)
        case .b10x5: (10, 5)
        case .b10x6: (10, 6)
        case .b10x8: (10, 8)
        case .b10x10: (10, 10)
        case .b12x10: (12, 10)
        case .b12x12: (12, 12)
        }
    }
}

public enum GpuASTCChannel: String, Sendable, Hashable, CaseIterable, Codable {
    case unorm, unormSrgb, hdr
}

public enum GpuTextureCompression: Sendable, Hashable {
    case bc, etc2, astc(GpuASTCBlock, GpuASTCChannel)
}

public enum GpuTextureFormatClass: Sendable, Hashable {
    case colorLinearFull, rgb10a2Unorm, colorSrgb, rg11b10Ufloat
    case float32Single, float32Multi, int32Single, intColor, rgb10a2Uint
    case depthStencil, sampleCopyFilter, norm16Unorm, norm16Snorm, unmappedOther
}

/// Portable texture metadata shared by storage validation, native views and mip generation.
/// The raw strings are stable for callers that persist render descriptions.
public enum GpuTextureFormat: String, Sendable, Hashable, CaseIterable, Codable {
    // Keep the original Swift case order for existing binary clients.
    case r8Unorm, rg8Unorm, rgba8Unorm, rgba8UnormSrgb, bgra8Unorm, bgra8UnormSrgb
    case rgba16Float, rgba32Float, depth24Plus, depth24PlusStencil8, depth32Float
    case depth32FloatStencil8, stencil8, bc1RgbaUnorm, bc1RgbaUnormSrgb
    case bc7RgbaUnorm, bc7RgbaUnormSrgb, rgb10a2Unorm

    case r8Snorm, r8Uint, r8Sint
    case r16Unorm, r16Snorm, r16Uint, r16Sint, r16Float
    case rg8Snorm, rg8Uint, rg8Sint
    case r32Uint, r32Sint, r32Float
    case rg16Unorm, rg16Snorm, rg16Uint, rg16Sint, rg16Float
    case rgba8Snorm, rgba8Uint, rgba8Sint
    case rgb9e5Ufloat, rgb10a2Uint, rg11b10Ufloat
    case rg32Uint, rg32Sint, rg32Float
    case rgba16Unorm, rgba16Snorm, rgba16Uint, rgba16Sint
    case rgba32Uint, rgba32Sint
    case r64Uint, nv12, p010
    case depth16Unorm
    case bc2RgbaUnorm, bc2RgbaUnormSrgb
    case bc3RgbaUnorm, bc3RgbaUnormSrgb, bc4RUnorm, bc4RSnorm
    case bc5RgUnorm, bc5RgSnorm, bc6hRgbUfloat, bc6hRgbFloat
    case etc2Rgb8Unorm, etc2Rgb8UnormSrgb, etc2Rgb8A1Unorm, etc2Rgb8A1UnormSrgb
    case etc2Rgba8Unorm, etc2Rgba8UnormSrgb, eacR11Unorm, eacR11Snorm, eacRg11Unorm, eacRg11Snorm
    case astc4x4Unorm, astc4x4UnormSrgb, astc4x4Hdr
    case astc5x4Unorm, astc5x4UnormSrgb, astc5x4Hdr
    case astc5x5Unorm, astc5x5UnormSrgb, astc5x5Hdr
    case astc6x5Unorm, astc6x5UnormSrgb, astc6x5Hdr
    case astc6x6Unorm, astc6x6UnormSrgb, astc6x6Hdr
    case astc8x5Unorm, astc8x5UnormSrgb, astc8x5Hdr
    case astc8x6Unorm, astc8x6UnormSrgb, astc8x6Hdr
    case astc8x8Unorm, astc8x8UnormSrgb, astc8x8Hdr
    case astc10x5Unorm, astc10x5UnormSrgb, astc10x5Hdr
    case astc10x6Unorm, astc10x6UnormSrgb, astc10x6Hdr
    case astc10x8Unorm, astc10x8UnormSrgb, astc10x8Hdr
    case astc10x10Unorm, astc10x10UnormSrgb, astc10x10Hdr
    case astc12x10Unorm, astc12x10UnormSrgb, astc12x10Hdr
    case astc12x12Unorm, astc12x12UnormSrgb, astc12x12Hdr

    public static func astc(block: GpuASTCBlock, channel: GpuASTCChannel) -> Self {
        switch (block, channel) {
        case (.b4x4, .unorm): .astc4x4Unorm
        case (.b4x4, .unormSrgb): .astc4x4UnormSrgb
        case (.b4x4, .hdr): .astc4x4Hdr
        case (.b5x4, .unorm): .astc5x4Unorm
        case (.b5x4, .unormSrgb): .astc5x4UnormSrgb
        case (.b5x4, .hdr): .astc5x4Hdr
        case (.b5x5, .unorm): .astc5x5Unorm
        case (.b5x5, .unormSrgb): .astc5x5UnormSrgb
        case (.b5x5, .hdr): .astc5x5Hdr
        case (.b6x5, .unorm): .astc6x5Unorm
        case (.b6x5, .unormSrgb): .astc6x5UnormSrgb
        case (.b6x5, .hdr): .astc6x5Hdr
        case (.b6x6, .unorm): .astc6x6Unorm
        case (.b6x6, .unormSrgb): .astc6x6UnormSrgb
        case (.b6x6, .hdr): .astc6x6Hdr
        case (.b8x5, .unorm): .astc8x5Unorm
        case (.b8x5, .unormSrgb): .astc8x5UnormSrgb
        case (.b8x5, .hdr): .astc8x5Hdr
        case (.b8x6, .unorm): .astc8x6Unorm
        case (.b8x6, .unormSrgb): .astc8x6UnormSrgb
        case (.b8x6, .hdr): .astc8x6Hdr
        case (.b8x8, .unorm): .astc8x8Unorm
        case (.b8x8, .unormSrgb): .astc8x8UnormSrgb
        case (.b8x8, .hdr): .astc8x8Hdr
        case (.b10x5, .unorm): .astc10x5Unorm
        case (.b10x5, .unormSrgb): .astc10x5UnormSrgb
        case (.b10x5, .hdr): .astc10x5Hdr
        case (.b10x6, .unorm): .astc10x6Unorm
        case (.b10x6, .unormSrgb): .astc10x6UnormSrgb
        case (.b10x6, .hdr): .astc10x6Hdr
        case (.b10x8, .unorm): .astc10x8Unorm
        case (.b10x8, .unormSrgb): .astc10x8UnormSrgb
        case (.b10x8, .hdr): .astc10x8Hdr
        case (.b10x10, .unorm): .astc10x10Unorm
        case (.b10x10, .unormSrgb): .astc10x10UnormSrgb
        case (.b10x10, .hdr): .astc10x10Hdr
        case (.b12x10, .unorm): .astc12x10Unorm
        case (.b12x10, .unormSrgb): .astc12x10UnormSrgb
        case (.b12x10, .hdr): .astc12x10Hdr
        case (.b12x12, .unorm): .astc12x12Unorm
        case (.b12x12, .unormSrgb): .astc12x12UnormSrgb
        case (.b12x12, .hdr): .astc12x12Hdr
        }
    }

    /// MTLPixelFormat values are part of the Metal ABI. Keeping the number here
    /// lets non-Apple hosts check the same metadata without importing Metal or
    /// referencing enum members unavailable to a particular Apple deployment.
    private struct Info {
        let pixel: UInt?
        let block: UInt32?
        let kind: GpuTextureFormatClass
        let compression: GpuTextureCompression?
        let linear: GpuTextureFormat?

        init(_ pixel: UInt?, _ block: UInt32?, _ kind: GpuTextureFormatClass,
             _ compression: GpuTextureCompression? = nil, linear: GpuTextureFormat? = nil) {
            self.pixel = pixel
            self.block = block
            self.kind = kind
            self.compression = compression
            self.linear = linear
        }
    }

    private var info: Info {
        switch self {
        case .r8Unorm: Info(10, 1, .colorLinearFull)
        case .r8Snorm: Info(12, 1, .colorLinearFull)
        case .r8Uint: Info(13, 1, .intColor)
        case .r8Sint: Info(14, 1, .intColor)
        case .r16Unorm: Info(20, 2, .norm16Unorm)
        case .r16Snorm: Info(nil, 2, .norm16Snorm)
        case .r16Uint: Info(23, 2, .intColor)
        case .r16Sint: Info(24, 2, .intColor)
        case .r16Float: Info(25, 2, .colorLinearFull)
        case .rg8Unorm: Info(30, 2, .colorLinearFull)
        case .rg8Snorm: Info(32, 2, .colorLinearFull)
        case .rg8Uint: Info(33, 2, .intColor)
        case .rg8Sint: Info(34, 2, .intColor)
        case .r32Uint: Info(53, 4, .int32Single)
        case .r32Sint: Info(54, 4, .int32Single)
        case .r32Float: Info(55, 4, .float32Single)
        case .rg16Unorm: Info(60, 4, .norm16Unorm)
        case .rg16Snorm: Info(nil, 4, .norm16Snorm)
        case .rg16Uint: Info(63, 4, .intColor)
        case .rg16Sint: Info(64, 4, .intColor)
        case .rg16Float: Info(65, 4, .colorLinearFull)
        case .rgba8Unorm: Info(70, 4, .colorLinearFull)
        case .rgba8Snorm: Info(72, 4, .colorLinearFull)
        case .bgra8Unorm: Info(80, 4, .colorLinearFull)
        case .rgba8UnormSrgb: Info(71, 4, .colorSrgb, linear: .rgba8Unorm)
        case .bgra8UnormSrgb: Info(81, 4, .colorSrgb, linear: .bgra8Unorm)
        case .rgba8Uint: Info(73, 4, .intColor)
        case .rgba8Sint: Info(74, 4, .intColor)
        case .rgb10a2Unorm: Info(90, 4, .rgb10a2Unorm)
        case .rgb10a2Uint: Info(91, 4, .rgb10a2Uint)
        case .rg11b10Ufloat: Info(92, 4, .rg11b10Ufloat)
        case .rgb9e5Ufloat: Info(93, 4, .sampleCopyFilter)
        case .rg32Uint: Info(103, 8, .intColor)
        case .rg32Sint: Info(104, 8, .intColor)
        case .rg32Float: Info(105, 8, .float32Multi)
        case .rgba16Unorm: Info(110, 8, .norm16Unorm)
        case .rgba16Snorm: Info(nil, 8, .norm16Snorm)
        case .rgba16Uint: Info(112, 8, .intColor)
        case .rgba16Sint: Info(113, 8, .intColor)
        case .rgba16Float: Info(115, 8, .colorLinearFull)
        case .rgba32Uint: Info(123, 16, .intColor)
        case .rgba32Sint: Info(124, 16, .intColor)
        case .rgba32Float: Info(125, 16, .float32Multi)
        case .r64Uint: Info(nil, 8, .unmappedOther)
        case .nv12: Info(nil, nil, .unmappedOther)
        case .p010: Info(nil, nil, .unmappedOther)
        case .stencil8: Info(253, 1, .depthStencil)
        case .depth16Unorm: Info(250, 2, .depthStencil)
        case .depth24Plus: Info(252, nil, .depthStencil)
        case .depth24PlusStencil8: Info(260, nil, .depthStencil)
        case .depth32Float: Info(252, 4, .depthStencil)
        case .depth32FloatStencil8: Info(260, nil, .depthStencil)
        case .bc1RgbaUnorm: Info(130, 8, .sampleCopyFilter, .bc)
        case .bc1RgbaUnormSrgb: Info(131, 8, .sampleCopyFilter, .bc, linear: .bc1RgbaUnorm)
        case .bc2RgbaUnorm: Info(132, 16, .sampleCopyFilter, .bc)
        case .bc2RgbaUnormSrgb: Info(133, 16, .sampleCopyFilter, .bc, linear: .bc2RgbaUnorm)
        case .bc3RgbaUnorm: Info(134, 16, .sampleCopyFilter, .bc)
        case .bc3RgbaUnormSrgb: Info(135, 16, .sampleCopyFilter, .bc, linear: .bc3RgbaUnorm)
        case .bc4RUnorm: Info(140, 8, .sampleCopyFilter, .bc)
        case .bc4RSnorm: Info(141, 8, .sampleCopyFilter, .bc)
        case .bc5RgUnorm: Info(142, 16, .sampleCopyFilter, .bc)
        case .bc5RgSnorm: Info(143, 16, .sampleCopyFilter, .bc)
        case .bc6hRgbUfloat: Info(151, 16, .sampleCopyFilter, .bc)
        case .bc6hRgbFloat: Info(150, 16, .sampleCopyFilter, .bc)
        case .bc7RgbaUnorm: Info(152, 16, .sampleCopyFilter, .bc)
        case .bc7RgbaUnormSrgb: Info(153, 16, .sampleCopyFilter, .bc, linear: .bc7RgbaUnorm)
        case .etc2Rgb8Unorm: Info(180, 8, .sampleCopyFilter, .etc2)
        case .etc2Rgb8UnormSrgb: Info(181, 8, .sampleCopyFilter, .etc2, linear: .etc2Rgb8Unorm)
        case .etc2Rgb8A1Unorm: Info(182, 8, .sampleCopyFilter, .etc2)
        case .etc2Rgb8A1UnormSrgb: Info(183, 8, .sampleCopyFilter, .etc2, linear: .etc2Rgb8A1Unorm)
        case .etc2Rgba8Unorm: Info(178, 16, .sampleCopyFilter, .etc2)
        case .etc2Rgba8UnormSrgb: Info(179, 16, .sampleCopyFilter, .etc2, linear: .etc2Rgba8Unorm)
        case .eacR11Unorm: Info(170, 8, .sampleCopyFilter, .etc2)
        case .eacR11Snorm: Info(172, 8, .sampleCopyFilter, .etc2)
        case .eacRg11Unorm: Info(174, 16, .sampleCopyFilter, .etc2)
        case .eacRg11Snorm: Info(176, 16, .sampleCopyFilter, .etc2)
        case .astc4x4Unorm: Info(204, 16, .sampleCopyFilter, .astc(.b4x4, .unorm))
        case .astc4x4UnormSrgb: Info(186, 16, .sampleCopyFilter, .astc(.b4x4, .unormSrgb), linear: .astc4x4Unorm)
        case .astc4x4Hdr: Info(222, 16, .sampleCopyFilter, .astc(.b4x4, .hdr))
        case .astc5x4Unorm: Info(205, 16, .sampleCopyFilter, .astc(.b5x4, .unorm))
        case .astc5x4UnormSrgb: Info(187, 16, .sampleCopyFilter, .astc(.b5x4, .unormSrgb), linear: .astc5x4Unorm)
        case .astc5x4Hdr: Info(223, 16, .sampleCopyFilter, .astc(.b5x4, .hdr))
        case .astc5x5Unorm: Info(206, 16, .sampleCopyFilter, .astc(.b5x5, .unorm))
        case .astc5x5UnormSrgb: Info(188, 16, .sampleCopyFilter, .astc(.b5x5, .unormSrgb), linear: .astc5x5Unorm)
        case .astc5x5Hdr: Info(224, 16, .sampleCopyFilter, .astc(.b5x5, .hdr))
        case .astc6x5Unorm: Info(207, 16, .sampleCopyFilter, .astc(.b6x5, .unorm))
        case .astc6x5UnormSrgb: Info(189, 16, .sampleCopyFilter, .astc(.b6x5, .unormSrgb), linear: .astc6x5Unorm)
        case .astc6x5Hdr: Info(225, 16, .sampleCopyFilter, .astc(.b6x5, .hdr))
        case .astc6x6Unorm: Info(208, 16, .sampleCopyFilter, .astc(.b6x6, .unorm))
        case .astc6x6UnormSrgb: Info(190, 16, .sampleCopyFilter, .astc(.b6x6, .unormSrgb), linear: .astc6x6Unorm)
        case .astc6x6Hdr: Info(226, 16, .sampleCopyFilter, .astc(.b6x6, .hdr))
        case .astc8x5Unorm: Info(210, 16, .sampleCopyFilter, .astc(.b8x5, .unorm))
        case .astc8x5UnormSrgb: Info(192, 16, .sampleCopyFilter, .astc(.b8x5, .unormSrgb), linear: .astc8x5Unorm)
        case .astc8x5Hdr: Info(228, 16, .sampleCopyFilter, .astc(.b8x5, .hdr))
        case .astc8x6Unorm: Info(211, 16, .sampleCopyFilter, .astc(.b8x6, .unorm))
        case .astc8x6UnormSrgb: Info(193, 16, .sampleCopyFilter, .astc(.b8x6, .unormSrgb), linear: .astc8x6Unorm)
        case .astc8x6Hdr: Info(229, 16, .sampleCopyFilter, .astc(.b8x6, .hdr))
        case .astc8x8Unorm: Info(212, 16, .sampleCopyFilter, .astc(.b8x8, .unorm))
        case .astc8x8UnormSrgb: Info(194, 16, .sampleCopyFilter, .astc(.b8x8, .unormSrgb), linear: .astc8x8Unorm)
        case .astc8x8Hdr: Info(230, 16, .sampleCopyFilter, .astc(.b8x8, .hdr))
        case .astc10x5Unorm: Info(213, 16, .sampleCopyFilter, .astc(.b10x5, .unorm))
        case .astc10x5UnormSrgb: Info(195, 16, .sampleCopyFilter, .astc(.b10x5, .unormSrgb), linear: .astc10x5Unorm)
        case .astc10x5Hdr: Info(231, 16, .sampleCopyFilter, .astc(.b10x5, .hdr))
        case .astc10x6Unorm: Info(214, 16, .sampleCopyFilter, .astc(.b10x6, .unorm))
        case .astc10x6UnormSrgb: Info(196, 16, .sampleCopyFilter, .astc(.b10x6, .unormSrgb), linear: .astc10x6Unorm)
        case .astc10x6Hdr: Info(232, 16, .sampleCopyFilter, .astc(.b10x6, .hdr))
        case .astc10x8Unorm: Info(215, 16, .sampleCopyFilter, .astc(.b10x8, .unorm))
        case .astc10x8UnormSrgb: Info(197, 16, .sampleCopyFilter, .astc(.b10x8, .unormSrgb), linear: .astc10x8Unorm)
        case .astc10x8Hdr: Info(233, 16, .sampleCopyFilter, .astc(.b10x8, .hdr))
        case .astc10x10Unorm: Info(216, 16, .sampleCopyFilter, .astc(.b10x10, .unorm))
        case .astc10x10UnormSrgb: Info(198, 16, .sampleCopyFilter, .astc(.b10x10, .unormSrgb), linear: .astc10x10Unorm)
        case .astc10x10Hdr: Info(234, 16, .sampleCopyFilter, .astc(.b10x10, .hdr))
        case .astc12x10Unorm: Info(217, 16, .sampleCopyFilter, .astc(.b12x10, .unorm))
        case .astc12x10UnormSrgb: Info(199, 16, .sampleCopyFilter, .astc(.b12x10, .unormSrgb), linear: .astc12x10Unorm)
        case .astc12x10Hdr: Info(235, 16, .sampleCopyFilter, .astc(.b12x10, .hdr))
        case .astc12x12Unorm: Info(218, 16, .sampleCopyFilter, .astc(.b12x12, .unorm))
        case .astc12x12UnormSrgb: Info(200, 16, .sampleCopyFilter, .astc(.b12x12, .unormSrgb), linear: .astc12x12Unorm)
        case .astc12x12Hdr: Info(236, 16, .sampleCopyFilter, .astc(.b12x12, .hdr))
        }
    }

    public var metalPixelFormatValue: UInt? { info.pixel }
    public var isMapped: Bool { info.pixel != nil }
    public var formatClass: GpuTextureFormatClass { info.kind }
    public var compression: GpuTextureCompression? { info.compression }
    public var isCompressed: Bool { compression != nil }
    public var isSRGB: Bool { info.linear != nil }

    public var blockDimensions: (width: UInt32, height: UInt32) {
        switch compression {
        case .bc, .etc2: (4, 4)
        case .astc(let block, _): block.dimensions
        case nil: (1, 1)
        }
    }

    public var hasDepthAspect: Bool { isDepthStencil && self != .stencil8 }
    public var hasStencilAspect: Bool {
        self == .depth24PlusStencil8 || self == .depth32FloatStencil8 || self == .stencil8
    }
    public var isDepthStencil: Bool { formatClass == .depthStencil }
    public var isCombinedDepthStencil: Bool { hasDepthAspect && hasStencilAspect }
    public func removingSrgbSuffix() -> Self { info.linear ?? self }

    public func hasAspect(_ aspect: GpuTextureAspect) -> Bool {
        switch aspect {
        case .all: true
        case .depthOnly: hasDepthAspect
        case .stencilOnly: hasStencilAspect
        case .plane0, .plane1: self == .nv12 || self == .p010
        case .plane2: false
        }
    }

    public func blockCopySize(aspect: GpuTextureAspect = .all) -> UInt32? {
        guard hasAspect(aspect) else { return nil }
        switch aspect {
        case .all: return info.block
        case .depthOnly: return self == .depth32FloatStencil8 ? 4 : info.block
        case .stencilOnly: return 1
        case .plane0: return self == .nv12 ? 1 : 2
        case .plane1: return self == .nv12 ? 2 : 4
        case .plane2: return nil
        }
    }

    public func metalViewFormatValue(_ view: Self? = nil, aspect: GpuTextureAspect = .all) -> UInt? {
        if isCombinedDepthStencil {
            switch aspect {
            case .stencilOnly: return 261 // MTLPixelFormatX32_Stencil8
            case .depthOnly, .all: return metalPixelFormatValue
            default: return nil
            }
        }
        return (view ?? self).metalPixelFormatValue
    }

    #if canImport(Metal)
    public var metalPixelFormat: MTLPixelFormat? {
        metalPixelFormatValue.flatMap { MTLPixelFormat(rawValue: $0) }
    }

    public func metalViewFormat(_ view: Self? = nil, aspect: GpuTextureAspect = .all) -> MTLPixelFormat? {
        metalViewFormatValue(view, aspect: aspect).flatMap { MTLPixelFormat(rawValue: $0) }
    }
    #endif
}
