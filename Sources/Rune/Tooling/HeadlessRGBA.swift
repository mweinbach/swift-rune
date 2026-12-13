import Foundation
import RuneMotion
import RuneRef

/// The target's blend space and native readback format.
public enum HeadlessPixelFormat: Sendable, Equatable {
    case srgbRGBA8
    case linearBlendSrgbRGBA8
    case linearRGBA16F

    public var textureFormat: GpuTextureFormat {
        switch self {
        case .srgbRGBA8: OFFSCREEN_FORMAT
        case .linearBlendSrgbRGBA8: OFFSCREEN_FORMAT_LINEAR
        case .linearRGBA16F: OFFSCREEN_FORMAT_WIDE_COLOR
        }
    }

    public var srgbBlend: Bool { self == .srgbRGBA8 }
}

/// The logical size defaults to the app's size. Virtual time starts at zero.
public struct HeadlessStepperConfig: Sendable, Equatable {
    public var size: Vec2?
    public var scale: Float
    public var fps: Double
    public var dark: Bool
    public var scene: String?
    public var transparent: Bool
    public var pixelFormat: HeadlessPixelFormat
    public var settlePasses: Int
    public var settleTimeoutSeconds: Double
    public var runOnReady: Bool
    /// Record device-side execution time for both UI and custom compositor
    /// passes where supported. Unsupported or invalid samples leave gpuMs nil.
    public var gpuTimestamps: Bool
    public var shutter: Shutter?

    public init(
        size: Vec2? = nil, scale: Float = 1, fps: Double = 60, dark: Bool = true,
        scene: String? = nil, transparent: Bool = false, pixelFormat: HeadlessPixelFormat = .srgbRGBA8,
        settlePasses: Int = HeadlessRunner.settlePasses, settleTimeoutSeconds: Double = 2,
        runOnReady: Bool = false, gpuTimestamps: Bool = true, shutter: Shutter? = nil
    ) {
        self.size = size
        self.scale = scale
        self.fps = fps
        self.dark = dark
        self.scene = scene
        self.transparent = transparent
        self.pixelFormat = pixelFormat
        self.settlePasses = settlePasses
        self.settleTimeoutSeconds = settleTimeoutSeconds
        self.runOnReady = runOnReady
        self.gpuTimestamps = gpuTimestamps
        self.shutter = shutter
    }

    public func validate() throws {
        try shutter?.validate()
        guard fps.isFinite, fps > 0, (1 / fps).isFinite, Float(fps).isFinite else {
            throw ToolingError.invalidArgument("A positive, finite headless frame rate is required")
        }
        guard scale > 0, scale.isFinite else {
            throw ToolingError.invalidArgument("A positive, finite device scale is required")
        }
        guard settlePasses >= 0, HeadlessRunner.boundedDurationSeconds(settleTimeoutSeconds) != nil else {
            throw ToolingError.invalidArgument("Invalid headless settling bounds")
        }
        if let size { try Self.checkSize(size, scale: scale) }
    }

    static func checkSize(_ size: Vec2, scale: Float) throws {
        let deviceScale = max(0.5, scale) // Runtime and setViewport share this lower bound.
        guard size.x > 0, size.y > 0, scale > 0, scale.isFinite, size.x.isFinite, size.y.isFinite,
              (size.x * deviceScale).rounded() <= 16_384, (size.y * deviceScale).rounded() <= 16_384 else {
            throw ToolingError.invalidArgument("A positive, finite viewport up to 16384 pixels per side is required")
        }
    }
}

/// Tightly packed, top-left first, straight-alpha sRGB8 pixels.
public struct RGBAFrame: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let bytes: [UInt8]
    public var size: (Int, Int) { (width, height) }

    public init(width: Int, height: Int, bytes: [UInt8]) {
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    public var expectedByteLen: Int {
        guard width > 0, height > 0 else { return 0 }
        guard width <= Int.max / 4 / height else { return .max }
        return width * height * 4
    }

    public func row(_ y: Int) -> ArraySlice<UInt8>? {
        guard y >= 0, y < height, width > 0, y < bytes.count / 4 / width else { return nil }
        let start = y * width * 4
        return bytes[start..<(start + width * 4)]
    }

    public func pixel(x: Int, y: Int) -> SIMD4<UInt8>? {
        guard x >= 0, x < width, y >= 0, y < height, y <= bytes.count / 4 / width else { return nil }
        let index = y * width + x
        guard index < bytes.count / 4 else { return nil }
        let i = index * 4
        return SIMD4(bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3])
    }

    public func writeRaw(to writer: FileHandle) throws {
        try writer.write(contentsOf: Data(bytes))
    }

    public func toLinearF32() -> [Float] {
        var channels = [Float]()
        channels.reserveCapacity(bytes.count)
        for i in stride(from: 0, to: bytes.count - 3, by: 4) {
            for c in i..<(i + 3) {
                channels.append(RefShader.srgbToLinear(Float(bytes[c]) / 255))
            }
            channels.append(Float(bytes[i + 3]) / 255)
        }
        return channels
    }
}

/// Linear-light straight RGBA channels, plus the corresponding tightly packed bytes.
/// Half-float targets retain out-of-gamut colors in little-endian IEEE binary16.
public struct LinearRGBAFrame: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let rgba: [Float]
    public let rawBytes: [UInt8]
    public let format: GpuTextureFormat
    public var size: (Int, Int) { (width, height) }

    public func pixel(x: Int, y: Int) -> SIMD4<Float>? {
        guard x >= 0, x < width, y >= 0, y < height else { return nil }
        let i = (y * width + x) * 4
        return SIMD4(rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3])
    }

    public func writeRaw(to writer: FileHandle) throws {
        try writer.write(contentsOf: Data(rawBytes))
    }

    static func highDepth(width: Int, height: Int, raw: [UInt8], format: GpuTextureFormat) -> Self {
        if format == .rgb10a2Unorm {
            var bytes = raw
            var channels = [Float]()
            channels.reserveCapacity(raw.count)
            for offset in stride(from: 0, to: raw.count - 3, by: 4) {
                let pixel = CapturePixels.unpack10(CapturePixels.read32(raw, offset))
                var straight = pixel
                if pixel.w != 1 {
                    // Keep the public straight-alpha linear channels and
                    // their packed representation consistent for RGB10A2.
                    var packed = UInt32((pixel.w * 3).rounded()) << 30
                    if pixel.w > 0 {
                        for c in 0..<3 {
                            let value = CapturePixels.unit(pixel[c] / pixel.w)
                            packed |= UInt32((value * 1_023).rounded()) << (10 * c)
                        }
                    }
                    for j in 0..<4 { bytes[offset + j] = UInt8(truncatingIfNeeded: packed >> (8 * j)) }
                    straight = CapturePixels.unpack10(packed)
                }
                channels.append(straight.x)
                channels.append(straight.y)
                channels.append(straight.z)
                channels.append(straight.w)
            }
            return Self(width: width, height: height, rgba: channels, rawBytes: bytes, format: format)
        }
        var samples = [SIMD4<Float>]()
        samples.reserveCapacity(raw.count / 8)
        for offset in stride(from: 0, to: raw.count - 7, by: 8) {
            samples.append(CapturePixels.unpackHalf(raw, offset))
        }
        return halfFloat(width: width, height: height, premultiplied: samples)
    }

    static func halfFloat(
        width: Int, height: Int, premultiplied: [SIMD4<Float>]
    ) -> Self {
        var bytes = [UInt8]()
        var channels = [Float]()
        bytes.reserveCapacity(premultiplied.count * 8)
        channels.reserveCapacity(premultiplied.count * 4)
        for p in premultiplied {
            let alpha = min(1, max(0, p.w))
            let straight = alpha > 0 ? p / alpha : .zero
            for c in 0..<4 {
                let bits = f32ToF16Bits(c == 3 ? alpha : straight[c])
                bytes.append(UInt8(truncatingIfNeeded: bits))
                bytes.append(UInt8(bits >> 8))
                channels.append(f16BitsToF32(bits))
            }
        }
        return Self(width: width, height: height, rgba: channels, rawBytes: bytes, format: .rgba16Float)
    }
}
