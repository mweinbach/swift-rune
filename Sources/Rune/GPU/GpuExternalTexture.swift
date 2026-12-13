/// Component and sampling metadata shared by native external texture imports
/// and the argument-buffer validator.
public extension GpuTextureFormat {
    var components: Int {
        switch self {
        case .r8Unorm, .r8Snorm, .r8Uint, .r8Sint, .r16Unorm, .r16Snorm, .r16Uint, .r16Sint,
             .r16Float, .r32Uint, .r32Sint, .r32Float, .r64Uint, .stencil8, .depth16Unorm,
             .depth24Plus, .depth32Float, .bc4RUnorm, .bc4RSnorm, .eacR11Unorm, .eacR11Snorm:
            1
        case .rg8Unorm, .rg8Snorm, .rg8Uint, .rg8Sint, .rg16Unorm, .rg16Snorm, .rg16Uint, .rg16Sint,
             .rg16Float, .rg32Uint, .rg32Sint, .rg32Float, .depth24PlusStencil8, .depth32FloatStencil8,
             .bc5RgUnorm, .bc5RgSnorm, .eacRg11Unorm, .eacRg11Snorm:
            2
        case .rgb9e5Ufloat, .rg11b10Ufloat, .bc6hRgbUfloat, .bc6hRgbFloat, .etc2Rgb8Unorm,
             .etc2Rgb8UnormSrgb, .nv12, .p010:
            3
        default:
            4
        }
    }

    func sampleType(aspect: GpuTextureAspect = .all, features: GpuRequiredFeatures = []) -> GpuTextureSampleType? {
        guard hasAspect(aspect) else { return nil }
        if isDepthStencil {
            if aspect == .stencilOnly || self == .stencil8 { return .uint }
            if aspect == .depthOnly || !isCombinedDepthStencil { return .depth }
            return nil
        }
        switch self {
        case .nv12, .p010: return aspect == .all ? nil : .float(filterable: false)
        case .r8Sint, .r16Sint, .r32Sint, .rg8Sint, .rg16Sint, .rg32Sint, .rgba8Sint, .rgba16Sint,
             .rgba32Sint:
            return .sint
        case .r8Uint, .r16Uint, .r32Uint, .r64Uint, .rg8Uint, .rg16Uint, .rg32Uint, .rgba8Uint,
             .rgba16Uint, .rgba32Uint, .rgb10a2Uint:
            return .uint
        case .r32Float, .rg32Float, .rgba32Float:
            return .float(filterable: features.contains(.float32Filterable))
        default:
            return .float(filterable: true)
        }
    }
}

public extension ExternalTextureFormat {
    var numPlanes: Int {
        switch self {
        case .rgba: 1
        case .nv12: 2
        case .yu12: 3
        }
    }

    func expectedComponents(plane: Int) -> Int? {
        guard plane >= 0 && plane < numPlanes else { return nil }
        switch self {
        case .rgba: return 4
        case .nv12: return plane == 0 ? 1 : 2
        case .yu12: return 1
        }
    }
}

public extension ExternalTextureDescriptor {
    /// Low-level callers can supply raw plane transforms, including the
    /// zero-size sentinel meaning that the shader reads the texture extent.
    init(width: UInt32, height: UInt32, format: ExternalTextureFormat, label: String? = nil,
         yuvConversionMatrix: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
         gamutConversionMatrix: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1],
         srcTransferFunction: ExternalTextureTransferFunction = .linear,
         dstTransferFunction: ExternalTextureTransferFunction = .linear,
         sampleTransform: [Float] = [1, 0, 0, 1, 0, 0],
         loadTransform: [Float] = [1, 0, 0, 1, 0, 0]) throws {
        guard yuvConversionMatrix.count == 16 && gamutConversionMatrix.count == 9 &&
              sampleTransform.count == 6 && loadTransform.count == 6 else {
            throw GpuValidationError("External texture expects a 4×4 YUV matrix, a 3×3 gamut matrix and two 3×2 transforms")
        }
        self.width = width
        self.height = height
        self.format = format
        self.label = label
        self.yuvConversionMatrix = yuvConversionMatrix
        self.gamutConversionMatrix = gamutConversionMatrix
        self.srcTransferFunction = srcTransferFunction
        self.dstTransferFunction = dstTransferFunction
        self.sampleTransform = sampleTransform
        self.loadTransform = loadTransform
    }

    var numPlanes: Int { format.numPlanes }

    /// External texture uniform ABI. The columns of the 3×3 gamut matrix
    /// occupy 16 bytes each. The following 3×2 matrices are tightly packed.
    func gpuParameterBytes() -> [UInt8] {
        var words = [UInt32]()
        words.reserveCapacity(GpuExternalTexture.parameterBytes / 4)
        func append(_ value: Float) { words.append(value.bitPattern.littleEndian) }
        for value in yuvConversionMatrix { append(value) }
        for i in 0..<3 {
            for j in 0..<3 { append(gamutConversionMatrix[i * 3 + j]) }
            append(0)
        }
        for transfer in [srcTransferFunction, dstTransferFunction] {
            append(transfer.a)
            append(transfer.b)
            append(transfer.g)
            append(transfer.k)
        }
        for value in sampleTransform { append(value) }
        for value in loadTransform { append(value) }
        words.append(width.littleEndian)
        words.append(height.littleEndian)
        words.append(UInt32(numPlanes).littleEndian)
        words.append(0)
        return words.withUnsafeBytes { Array($0) }
    }
}

public enum GpuExternalTexture {
    public static let parameterBytes = 208

    public struct Plane: Sendable, Hashable {
        public let info: GpuTextureArrayElement
        public let mipLevelCount: UInt32

        public init(_ info: GpuTextureArrayElement, mipLevelCount: UInt32 = 1) {
            self.info = info
            self.mipLevelCount = mipLevelCount
        }

        public init(format: GpuTextureFormat, aspect: GpuTextureAspect = .all, dimension: GpuTextureViewDimension = .d2,
                    sampleCount: UInt32 = 1, mipLevelCount: UInt32 = 1, usage: GpuTextureUsage = .textureBinding) {
            self.init(.init(format: format, aspect: aspect, dimension: dimension,
                            sampleCount: sampleCount, usage: usage), mipLevelCount: mipLevelCount)
        }
    }

    public static func expandedPlaneIndices(_ planeCount: Int) -> SIMD3<Int>? {
        switch planeCount {
        case 1: .init(0, 0, 0)
        case 2: .init(0, 1, 0)
        case 3: .init(0, 1, 2)
        default: nil
        }
    }

    public struct Slots: Sendable, Equatable {
        public let planes: SIMD3<UInt8>
        public let parameters: UInt8
        public let nextTextures: UInt8
        public let nextBuffers: UInt8

        public init?(textures: UInt8, buffers: UInt8) {
            guard textures <= .max - 3, buffers < .max else { return nil }
            planes = .init(textures, textures + 1, textures + 2)
            parameters = buffers
            nextTextures = textures + 3
            nextBuffers = buffers + 1
        }
    }

    public static func requireFeature(_ features: GpuRequiredFeatures, context: String) throws {
        guard features.contains(.externalTexture) else {
            throw GpuValidationError(reporting: "\(context): external textures require EXTERNAL_TEXTURE enabled on the device")
        }
    }

    public static func validateLayoutEntry(
        _ entry: GpuBindGroupLayoutEntry, features: GpuRequiredFeatures, label: String = "bind group layout"
    ) throws {
        guard entry.type == .externalTexture else { return }
        try requireFeature(features, context: "\(label) (binding \(entry.binding))")
        guard entry.count == nil else {
            throw GpuValidationError(reporting: "\(label): binding \(entry.binding) arrays of external textures are unsupported")
        }
    }

    public static func validate(
        _ descriptor: ExternalTextureDescriptor, planes: [Plane], features: GpuRequiredFeatures
    ) throws {
        let label = descriptor.label ?? "external texture"
        try requireFeature(features, context: label)
        guard planes.count == descriptor.numPlanes else {
            throw GpuValidationError(reporting: "\(label): format \(descriptor.format) expects \(descriptor.numPlanes) planes, got \(planes.count)")
        }
        for (index, plane) in planes.enumerated() {
            let info = plane.info
            let context = "\(label): external texture plane \(index)"
            guard info.sampleCount == 1 else { throw GpuValidationError(reporting: "\(context) cannot be multisampled") }
            guard let type = info.format.sampleType(aspect: info.aspect, features: features) else {
                throw GpuValidationError(reporting: "\(context) format \(info.format) has no valid sample type for \(info.aspect)")
            }
            guard type == .float(filterable: true) else {
                throw GpuValidationError(reporting: "\(context) expects a filterable float sample type, got \(info.format)")
            }
            guard info.dimension == .d2 else { throw GpuValidationError(reporting: "\(context) expects a 2D view dimension") }
            guard let count = descriptor.format.expectedComponents(plane: index) else {
                throw GpuValidationError(reporting: "\(context) is out of range for \(descriptor.format)")
            }
            guard info.format.components == count else {
                throw GpuValidationError(reporting: "\(context) expects \(count) components, got \(info.format.components)")
            }
            guard info.usage.contains(.textureBinding) else {
                throw GpuValidationError(reporting: "\(context) is missing TEXTURE_BINDING")
            }
        }
    }

    public static func validateTextureView(
        _ view: Plane, binding: UInt32, label: String = "bind group"
    ) throws {
        let context = "\(label): binding \(binding) external texture"
        guard view.info.dimension == .d2 else { throw GpuValidationError(reporting: "\(context) expects a 2D texture view") }
        guard view.mipLevelCount == 1 else { throw GpuValidationError(reporting: "\(context) expects a view with 1 mip level") }
        switch view.info.format {
        case .rgba8Unorm, .bgra8Unorm, .rgba16Float:
            break
        default:
            throw GpuValidationError(reporting: "\(context) accepts RGBA8Unorm, BGRA8Unorm or RGBA16Float texture views")
        }
        guard view.info.sampleCount == 1 else { throw GpuValidationError(reporting: "\(context) cannot bind multisampled views") }
        guard view.info.usage.contains(.textureBinding) else {
            throw GpuValidationError(reporting: "\(context) is missing TEXTURE_BINDING")
        }
    }
}
