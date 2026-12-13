#if canImport(Metal)
@preconcurrency import Metal
#endif

public extension GpuRequiredFeatures {
    static let textureInt64Atomic = Self(rawValue: 1 << 37)
    static let textureFormatNV12 = Self(rawValue: 1 << 38)
    static let textureFormatP010 = Self(rawValue: 1 << 39)
}

public extension GpuTextureUsage {
    static let storageAtomic = Self(rawValue: 1 << 16)
    static let sampleAndCopy: Self = [.copySrc, .copyDst, .textureBinding]
}

public struct MetalSampleCounts: Sendable, Equatable {
    public var x2: Bool
    public var x4: Bool
    public var x8: Bool

    public init(x2: Bool = false, x4: Bool = false, x8: Bool = false) {
        self.x2 = x2
        self.x4 = x4
        self.x8 = x8
    }

    #if canImport(Metal)
    public init(device: MTLDevice) {
        self.init(x2: device.supportsTextureSampleCount(2),
                  x4: device.supportsTextureSampleCount(4),
                  x8: device.supportsTextureSampleCount(8))
    }
    #endif

    public var flags: GpuTextureFormatFlags {
        var flags = GpuTextureFormatFlags()
        if x2 { flags.insert(.multisampleX2) }
        if x4 { flags.insert(.multisampleX4) }
        if x8 { flags.insert(.multisampleX8) }
        return flags
    }
}

public struct GpuTextureFormatFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let filterable = Self(rawValue: 1 << 0)
    public static let multisampleX2 = Self(rawValue: 1 << 1)
    public static let multisampleX4 = Self(rawValue: 1 << 2)
    public static let multisampleX8 = Self(rawValue: 1 << 3)
    public static let multisampleX16 = Self(rawValue: 1 << 4)
    public static let multisampleResolve = Self(rawValue: 1 << 5)
    public static let storageReadOnly = Self(rawValue: 1 << 6)
    public static let storageWriteOnly = Self(rawValue: 1 << 7)
    public static let storageReadWrite = Self(rawValue: 1 << 8)
    public static let storageAtomic = Self(rawValue: 1 << 9)
    public static let blendable = Self(rawValue: 1 << 10)

    public func sampleCountSupported(_ count: UInt32) -> Bool {
        switch count {
        case 1: true
        case 2: contains(.multisampleX2)
        case 4: contains(.multisampleX4)
        case 8: contains(.multisampleX8)
        case 16: contains(.multisampleX16)
        default: false
        }
    }
}

public struct GpuTextureFormatFeatures: Sendable, Hashable {
    public let allowedUsages: GpuTextureUsage
    public let flags: GpuTextureFormatFlags

    public init(allowedUsages: GpuTextureUsage = [], flags: GpuTextureFormatFlags = []) {
        self.allowedUsages = allowedUsages
        self.flags = flags
    }
}

public extension GpuTextureFormat {
    var requiredFeatures: GpuRequiredFeatures {
        switch compression {
        case .bc: return .textureCompressionBC
        case .etc2: return .textureCompressionETC2
        case .astc(_, .hdr): return .textureCompressionASTCHdr
        case .astc: return .textureCompressionASTC
        case nil: break
        }
        switch self {
        case .depth32FloatStencil8: return .depth32FloatStencil8
        case .nv12: return .textureFormatNV12
        case .p010: return .textureFormatP010
        case .r64Uint: return .textureInt64Atomic
        case .r16Unorm, .r16Snorm, .rg16Unorm, .rg16Snorm, .rgba16Unorm, .rgba16Snorm:
            return .textureFormat16bitNorm
        default: return []
        }
    }

    func isSupported(by adapter: GpuRequiredFeatures) -> Bool {
        isMapped && adapter.intersection(.metal).isSuperset(of: requiredFeatures)
    }

    func features(adapter: GpuRequiredFeatures, samples: MetalSampleCounts = .init()) -> GpuTextureFormatFeatures {
        guard isSupported(by: adapter) else { return .init() }
        let msaa = samples.flags
        let attachment = GpuTextureUsage.sampleAndCopy.union([.renderAttachment, .transientAttachment])
        let storage = attachment.union(.storageBinding)
        let readOrWrite: GpuTextureFormatFlags = [.storageReadOnly, .storageWriteOnly]
        let allReadWrite = readOrWrite.union(.storageReadWrite)
        let blend: GpuTextureFormatFlags = [.filterable, .blendable, .multisampleResolve]
        let f32: GpuTextureFormatFlags = adapter.contains(.float32Filterable) ? .filterable : []
        switch formatClass {
        case .sampleCopyFilter:
            return .init(allowedUsages: .sampleAndCopy, flags: .filterable)
        case .depthStencil, .rgb10a2Uint:
            return .init(allowedUsages: attachment, flags: msaa)
        case .colorSrgb, .rgb10a2Unorm:
            return .init(allowedUsages: attachment, flags: [blend, msaa])
        case .rg11b10Ufloat where !adapter.contains(.rg11b10UfloatRenderable):
            return .init(allowedUsages: .sampleAndCopy, flags: .filterable)
        case .rg11b10Ufloat, .colorLinearFull:
            return .init(allowedUsages: storage, flags: [blend, readOrWrite, msaa])
        case .float32Single:
            return .init(allowedUsages: storage, flags: [f32, allReadWrite, msaa])
        case .float32Multi:
            return .init(allowedUsages: storage, flags: [f32, readOrWrite, msaa])
        case .int32Single:
            return .init(allowedUsages: storage, flags: [allReadWrite, msaa])
        case .intColor:
            return .init(allowedUsages: storage, flags: [readOrWrite, msaa])
        case .norm16Unorm, .norm16Snorm, .unmappedOther:
            return .init()
        }
    }

    #if canImport(Metal)
    func features(on device: MTLDevice) -> GpuTextureFormatFeatures {
        features(adapter: MetalCapabilities(device: device, includeCounters: false).features,
                 samples: MetalSampleCounts(device: device))
    }
    #endif
}
