import Foundation

public enum ExternalTextureColorSpace: Sendable, Hashable {
    case linearSRGB, srgb, linearDisplayP3, displayP3, sourceEncoded
    public static var linearSrgb: Self { .linearSRGB }
}

public struct ExternalTextureOptions: Sendable, Hashable {
    public var colorSpace: ExternalTextureColorSpace
    public var applyOrient: Bool

    public init(colorSpace: ExternalTextureColorSpace = .linearSRGB, applyOrient: Bool = true) {
        self.colorSpace = colorSpace
        self.applyOrient = applyOrient
    }

    public func withColorSpace(_ value: ExternalTextureColorSpace) -> Self {
        Self(colorSpace: value, applyOrient: applyOrient)
    }

    public func withApplyOrient(_ value: Bool) -> Self {
        Self(colorSpace: colorSpace, applyOrient: value)
    }
}

public enum ExternalTextureFormat: Sendable, Hashable {
    case rgba, nv12, yu12
}

/// Piecewise transfer coefficients for external-texture shaders.
public struct ExternalTextureTransferFunction: Sendable, Hashable {
    public let a, b, g, k: Float

    public init(a: Float, b: Float, g: Float, k: Float) {
        self.a = a
        self.b = b
        self.g = g
        self.k = k
    }

    public static let linear = Self(a: 1, b: 1, g: 1, k: 1)
    public static let srgb = Self(a: 1.055, b: 0.003_130_8, g: 2.4, k: 12.92)
    public static let bt709 = Self(a: 1.099, b: 0.018, g: 1 / 0.45, k: 4.5)

    fileprivate func decode(_ x: Float) -> Float {
        x < k * b ? x / k : powf((x + a - 1) / a, g)
    }

    fileprivate func encode(_ x: Float) -> Float {
        x < b ? k * x : a * powf(x, 1 / g) - (a - 1)
    }
}

/// Column-major YUV (4×4), gamut (3×3) and sample/load (3×2) matrices.
/// Sample coordinates are normalized. Load coordinates are integer texels.
public struct ExternalTextureDescriptor: Sendable, Equatable {
    public let label: String?
    public let width, height: UInt32
    public let format: ExternalTextureFormat
    public let yuvConversionMatrix: [Float]
    public let gamutConversionMatrix: [Float]
    public let srcTransferFunction: ExternalTextureTransferFunction
    public let dstTransferFunction: ExternalTextureTransferFunction
    public let sampleTransform: [Float]
    public let loadTransform: [Float]

    public init(size: (UInt32, UInt32), format: SurfacePixelFormat, color: SurfaceColorInfo,
                orient: Orient = .up, mirrored: Bool = false, options: ExternalTextureOptions = .init(),
                label: String? = nil) throws {
        guard size.0 != 0 && size.1 != 0 else { throw NativeSurfaceError.zeroDimensions }
        guard orient.isValid else { throw FrameError.invalidOrient }
        if format.isBiplanar && (size.0 | size.1) & 1 != 0 {
            if format.isP010 { throw NativeSurfaceError.oddP010Dimensions(width: size.0, height: size.1) }
            throw NativeSurfaceError.oddNv12Dimensions(width: size.0, height: size.1)
        }
        if options.colorSpace == .sourceEncoded {
            srcTransferFunction = .linear
        } else {
            switch color.transfer {
            case .srgb: srcTransferFunction = .srgb
            case .bt709: srcTransferFunction = .bt709
            case .linear: srcTransferFunction = .linear
            case .pq, .hlg:
                throw NativeSurfaceError.importFailed("\(color.transfer) external texture requires .sourceEncoded or raw planes")
            }
        }
        self.label = label
        self.format = format.isBiplanar ? .nv12 : .rgba
        dstTransferFunction = [.srgb, .displayP3].contains(options.colorSpace) ? .srgb : .linear
        yuvConversionMatrix = Self.yuvMatrix(format: format, matrix: color.matrix)
        gamutConversionMatrix = Self.gamutMatrix(source: color.gamut, target: options.colorSpace)
        let effective = options.applyOrient ? orient : .up
        (width, height) = effective.upright(width: size.0, height: size.1)
        let flip: Float = options.applyOrient && mirrored ? -1 : 1
        let a = flip * effective.m00, b = effective.m01, c = flip * effective.m10, d = effective.m11
        let x: Float = a + b < 0 ? 1 : 0
        let y: Float = c + d < 0 ? 1 : 0
        sampleTransform = [a, c, b, d, x, y]
        loadTransform = [a, c, b, d, x * Float(size.0 - 1), y * Float(size.1 - 1)]
    }

    private static func yuvMatrix(format: SurfacePixelFormat, matrix: SurfaceMatrix) -> [Float] {
        let yOff, yScale, cOff, cScale: Double
        switch format {
        case .bgra, .rgba, .rgba16Float:
            return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        case .nv12Video: (yOff, yScale, cOff, cScale) = (16 / 255, 255 / 219, 128 / 255, 255 / 224)
        case .nv12Full: (yOff, yScale, cOff, cScale) = (0, 1, 128 / 255, 1)
        case .p010Video: (yOff, yScale, cOff, cScale) = (4096 / 65535, 65535 / 56064, 32768 / 65535, 65535 / 57344)
        case .p010Full: (yOff, yScale, cOff, cScale) = (0, 65535 / 65472, 32768 / 65535, 65535 / 65472)
        }
        let (kr, kb): (Double, Double) = switch matrix {
        case .bt601: (0.299, 0.114)
        case .bt709: (0.2126, 0.0722)
        case .bt2020: (0.2627, 0.0593)
        }
        let kg = 1 - kr - kb
        let rv = 2 * (1 - kr), bu = 2 * (1 - kb)
        let gu = -kb * bu / kg, gv = -kr * rv / kg
        let bias = -yOff * yScale
        let m: [Double] = [
            yScale, yScale, yScale, 0,
            0, gu * cScale, bu * cScale, 0,
            rv * cScale, gv * cScale, 0, 0,
            bias - rv * cOff * cScale, bias - (gu + gv) * cOff * cScale, bias - bu * cOff * cScale, 1
        ]
        return m.map(Float.init)
    }

    private static func gamutMatrix(source: ColorGamut, target: ExternalTextureColorSpace) -> [Float] {
        let identity: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        guard target != .sourceEncoded else { return identity }
        let toP3 = target == .linearDisplayP3 || target == .displayP3
        if (toP3 && source == .displayP3) || (!toP3 && source == .srgb) { return identity }
        func basis(_ transform: (SIMD3<Float>) -> SIMD3<Float>) -> [Float] {
            let r = transform([1, 0, 0]), g = transform([0, 1, 0]), b = transform([0, 0, 1])
            return [r.x, r.y, r.z, g.x, g.y, g.z, b.x, b.y, b.z]
        }
        let input = basis(source.linearToSRGB)
        if !toP3 { return input }
        let output = basis(linearSrgbToP3)
        if source == .srgb { return output }
        var product = identity
        for column in 0..<3 {
            for row in 0..<3 {
                var sum: Double = 0
                for k in 0..<3 { sum += Double(output[k * 3 + row]) * Double(input[column * 3 + k]) }
                product[column * 3 + row] = Float(sum)
            }
        }
        return product
    }

    public func sampleCoordinates(_ uv: SIMD2<Float>) -> SIMD2<Float> {
        transform(sampleTransform, uv)
    }

    public func loadCoordinates(_ pixel: SIMD2<Float>) -> SIMD2<Float> {
        transform(loadTransform, pixel)
    }

    private func transform(_ m: [Float], _ v: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(m[0] * v.x + m[2] * v.y + m[4], m[1] * v.x + m[3] * v.y + m[5])
    }

    /// Reference implementation of the external sampler's two-plane
    /// conversion. Inputs are normalized NV12 bytes or 16-bit P010 words.
    public func convertYCbCr(_ sample: SIMD3<Float>) -> SIMD3<Float> {
        let m = yuvConversionMatrix
        func decode(_ row: Int) -> Float {
            let value = m[row] * sample.x + m[4 + row] * sample.y + m[8 + row] * sample.z + m[12 + row]
            return srcTransferFunction.decode(value)
        }
        let r = decode(0), g = decode(1), b = decode(2)
        let p = gamutConversionMatrix
        func encode(_ row: Int) -> Float {
            dstTransferFunction.encode(p[row] * r + p[row + 3] * g + p[row + 6] * b)
        }
        return SIMD3(encode(0), encode(1), encode(2))
    }
}

public func externalTextureDescriptor(size: (UInt32, UInt32), format: SurfacePixelFormat,
                                      color: SurfaceColorInfo, orient: Orient = .up,
                                      mirrored: Bool = false, options: ExternalTextureOptions = .init(),
                                      label: String? = nil) throws -> ExternalTextureDescriptor {
    try ExternalTextureDescriptor(size: size, format: format, color: color, orient: orient,
                                  mirrored: mirrored, options: options, label: label)
}

public extension ImportedSurface {
    func externalTextureDescriptor(options: ExternalTextureOptions = .init(),
                                   label: String? = nil) throws -> ExternalTextureDescriptor {
        try ExternalTextureDescriptor(size: size, format: format, color: color, orient: orient,
                                      mirrored: mirrored, options: options, label: label)
    }
}

internal func formatMatchesTargetColorSpace(_ format: SurfacePixelFormat, _ color: SurfaceColorInfo,
                                           _ target: ExternalTextureColorSpace) -> Bool {
    if format.isBiplanar { return true }
    switch target {
    case .sourceEncoded: return true
    case .linearSRGB: return color.transfer == .linear && color.gamut == .srgb
    case .srgb: return color.transfer == .srgb && color.gamut == .srgb
    case .linearDisplayP3: return color.transfer == .linear && color.gamut == .displayP3
    case .displayP3: return color.transfer == .srgb && color.gamut == .displayP3
    }
}

/// An immutable import of one source revision with explicit resource lifetime.
/// GPU callers can bind its backing planes and descriptor directly. The CPU
/// sampling entry points also work on sources which allow plane readback.
public final class ExternalTexture: @unchecked Sendable {
    public let descriptor: ExternalTextureDescriptor
    private let lock = NSLock()
    private var resource: ImportedSurface?
    private var cachedSampler: SurfacePlaneSampler?

    internal init(_ imported: ImportedSurface, descriptor: ExternalTextureDescriptor) {
        resource = imported
        self.descriptor = descriptor
    }

    public var bindingResource: ImportedSurface? { lock.withLock { resource } }

    public func destroy() {
        let old = lock.withLock {
            let old = (resource, cachedSampler)
            resource = nil
            cachedSampler = nil
            return old
        }
        withExtendedLifetime(old) {}
    }

    private func sampler() throws -> SurfacePlaneSampler {
        let (existing, frame) = lock.withLock { (cachedSampler, resource?.capturedFrame) }
        if let existing { return existing }
        guard let frame else { throw NativeSurfaceError.importFailed("external texture cannot be read") }
        let sampler = try SurfacePlaneSampler(frame: frame, srgbBlend: false)
        lock.withLock { if resource != nil { cachedSampler = sampler } }
        return sampler
    }

    public func load(x: UInt32, y: UInt32) throws -> SIMD4<Float> {
        guard x < descriptor.width, y < descriptor.height else { return .zero }
        let pixel = descriptor.loadCoordinates(SIMD2(Float(x), Float(y)))
        guard let size = bindingResource?.size else {
            throw NativeSurfaceError.importFailed("destroyed external texture")
        }
        let uv = (pixel + SIMD2(repeating: 0.5)) / SIMD2(Float(size.0), Float(size.1))
        return try sampler().sampleExternal(uv, linear: false, descriptor: descriptor)
    }

    public func sample(_ uv: SIMD2<Float>, filter: ImageFilter = .linear) throws -> SIMD4<Float> {
        guard uv.x.isFinite, uv.y.isFinite else { return .zero }
        return try sampler().sampleExternal(descriptor.sampleCoordinates(uv), linear: filter == .linear,
                                            descriptor: descriptor)
    }
}

public struct ExternalSurface: Sendable {
    public let externalTexture: ExternalTexture
    public let imported: ImportedSurface
    public let options: ExternalTextureOptions
    public var bindingResource: ImportedSurface? { externalTexture.bindingResource }
    public var descriptor: ExternalTextureDescriptor { externalTexture.descriptor }
    public var dimensions: (UInt32, UInt32) { (descriptor.width, descriptor.height) }
    public var size: (UInt32, UInt32) { imported.size }
    public var uprightSize: (UInt32, UInt32) { imported.uprightSize }
    public var format: SurfacePixelFormat { imported.format }
    public var externalFormat: ExternalTextureFormat { descriptor.format }
    public var color: SurfaceColorInfo { imported.color }
    public var colorSpace: ExternalTextureColorSpace { options.colorSpace }
    public var orient: Orient { imported.orient }
    public var mirrored: Bool { imported.mirrored }
    public var orientApplied: Bool { options.applyOrient }
    public var colorConvertedInShader: Bool { externalFormat != .rgba }
    public var matchesTargetColorSpace: Bool { formatMatchesTargetColorSpace(format, color, colorSpace) }
    public var frameId: UInt64 { imported.frameId }
    public var revision: UInt64 { imported.revision }
    public func intoExternalTexture() -> ExternalTexture { externalTexture }
    public func destroy() { externalTexture.destroy() }
}

public extension ImportedSurface {
    func externalTexture(options: ExternalTextureOptions = .init()) throws -> ExternalSurface {
        let descriptor = try externalTextureDescriptor(options: options, label: "native surface external texture")
        let expected = format.isBiplanar ? 2 : 1
        #if canImport(CRuneGL) && !canImport(Metal)
        let count = glTextures?.names.count ?? planes.count
        #else
        let count = planes.count
        #endif
        guard count == expected else {
            throw NativeSurfaceError.wrongPlaneCount(expected: expected, got: count)
        }
        return ExternalSurface(externalTexture: ExternalTexture(self, descriptor: descriptor),
                               imported: self, options: options)
    }
}
