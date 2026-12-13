import Foundation

/// CSS/SVG affine color filter in straight sRGB. Four rows of five values
/// specify the contribution of red, green, blue, alpha and a constant offset.
/// Storage is column-major so a renderer can upload the matrix as five float4s.
public struct ColorMatrix: Hashable, Sendable {
    public let red, green, blue, alpha, offset: SIMD4<Float>

    public init(red: SIMD4<Float>, green: SIMD4<Float>, blue: SIMD4<Float>,
                alpha: SIMD4<Float>, offset: SIMD4<Float> = .zero) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
        self.offset = offset
    }

    public init(_ values: [Float]) {
        precondition(values.count == 20, "A color matrix must have four rows of five elements")
        func column(_ i: Int) -> SIMD4<Float> {
            SIMD4(values[i], values[i + 5], values[i + 10], values[i + 15])
        }
        self.init(red: column(0), green: column(1), blue: column(2), alpha: column(3), offset: column(4))
    }

    public init(rows: [[Float]]) {
        precondition(rows.count == 4 && rows.allSatisfy { $0.count == 5 })
        self.init(rows.flatMap { $0 })
    }

    public init() { self = .identity }

    public static let identity = ColorMatrix(red: SIMD4(1, 0, 0, 0), green: SIMD4(0, 1, 0, 0),
                                             blue: SIMD4(0, 0, 1, 0), alpha: SIMD4(0, 0, 0, 1))
    public var isIdentity: Bool { self == .identity }
    public var isFinite: Bool {
        for i in 0..<4 where !red[i].isFinite || !green[i].isFinite || !blue[i].isFinite ||
                              !alpha[i].isFinite || !offset[i].isFinite { return false }
        return true
    }

    public func toRows() -> [[Float]] { (0..<4).map { [red[$0], green[$0], blue[$0], alpha[$0], offset[$0]] } }
    public func toArray() -> [Float] { toRows().flatMap { $0 } }
    public func toColumns4x4AndOffset() -> ([SIMD4<Float>], SIMD4<Float>) { ([red, green, blue, alpha], offset) }
    public func canonicalized() -> Self {
        func positiveZero(_ v: SIMD4<Float>) -> SIMD4<Float> {
            v.replacing(with: SIMD4<Float>.zero, where: v .== SIMD4<Float>.zero)
        }
        return Self(red: positiveZero(red), green: positiveZero(green), blue: positiveZero(blue),
                    alpha: positiveZero(alpha), offset: positiveZero(offset))
    }

    private static func unit(_ v: Float) -> Float { v.isNaN ? 0 : min(1, max(0, v)) }
    private static func rgb(_ scale: Float, _ bias: Float = 0) -> Self {
        Self(red: SIMD4(scale, 0, 0, 0), green: SIMD4(0, scale, 0, 0),
             blue: SIMD4(0, 0, scale, 0), alpha: identity.alpha, offset: SIMD4(bias, bias, bias, 0))
    }

    public static func brightness(_ amount: Float) -> Self {
        amount.isFinite ? rgb(max(0, amount)) : .identity
    }
    public static func contrast(_ amount: Float) -> Self {
        guard amount.isFinite else { return .identity }
        let c = max(0, amount)
        return rgb(c, 0.5 * (1 - c))
    }

    public static func saturate(_ amount: Float) -> Self {
        guard amount.isFinite, amount != 1 else { return .identity }
        let s = max(0, amount)
        let r = 0.2126 * (1 - s), g = 0.7152 * (1 - s), b = 0.0722 * (1 - s)
        return Self(red: SIMD4(r + s, r, r, 0), green: SIMD4(g, g + s, g, 0),
                    blue: SIMD4(b, b, b + s, 0), alpha: identity.alpha)
    }
    public static func grayscale(_ amount: Float) -> Self {
        amount.isFinite ? saturate(1 - unit(amount)) : .identity
    }
    public static func sepia(_ amount: Float) -> Self {
        guard amount.isFinite, amount > 0 else { return .identity }
        let t = unit(amount), inv = 1 - t
        return Self(red: SIMD4(0.393 + 0.607 * inv, 0.349 * t, 0.272 * t, 0),
                    green: SIMD4(0.769 * t, 0.686 + 0.314 * inv, 0.534 * t, 0),
                    blue: SIMD4(0.189 * t, 0.168 * t, 0.131 + 0.869 * inv, 0),
                    alpha: identity.alpha)
    }
    public static func invert(_ amount: Float) -> Self {
        guard amount.isFinite else { return .identity }
        let t = unit(amount)
        return rgb(1 - 2 * t, t)
    }
    public static func hueRotate(_ radians: Float) -> Self {
        guard radians.isFinite, radians != 0 else { return .identity }
        let s = sinf(radians), c = cosf(radians)
        return Self(red: SIMD4(0.213 + c * 0.787 - s * 0.213, 0.213 - c * 0.213 + s * 0.143,
                               0.213 - c * 0.213 - s * 0.787, 0),
                    green: SIMD4(0.715 - c * 0.715 - s * 0.715, 0.715 + c * 0.285 + s * 0.140,
                                 0.715 - c * 0.715 + s * 0.715, 0),
                    blue: SIMD4(0.072 - c * 0.072 + s * 0.928, 0.072 - c * 0.072 - s * 0.283,
                                0.072 + c * 0.928 + s * 0.072, 0),
                    alpha: identity.alpha).canonicalized()
    }
    public static func hueRotateDeg(_ degrees: Float) -> Self { hueRotate(degrees * (.pi / 180)) }
    public static func opacity(_ amount: Float) -> Self {
        guard amount.isFinite else { return .identity }
        return Self(red: identity.red, green: identity.green, blue: identity.blue, alpha: SIMD4(0, 0, 0, unit(amount)))
    }
    public static func luminanceToAlpha() -> Self {
        Self(red: SIMD4(0, 0, 0, 0.2126), green: SIMD4(0, 0, 0, 0.7152),
             blue: SIMD4(0, 0, 0, 0.0722), alpha: .zero)
    }

    private func linearPart(_ v: SIMD4<Float>) -> SIMD4<Float> {
        let rg = red * v.x + green * v.y
        return (rg + blue * v.z) + alpha * v.w
    }

    /// Compose left to right, applying channel clamping only after both filters.
    public func then(_ next: Self) -> Self {
        if isIdentity { return next }
        if next.isIdentity { return self }
        return Self(red: next.linearPart(red), green: next.linearPart(green), blue: next.linearPart(blue),
                    alpha: next.linearPart(alpha), offset: next.applySRGBUnclamped(offset)).canonicalized()
    }
    public func mix(_ other: Self, t: Float) -> Self {
        guard t.isFinite && t != 0 else { return self }
        if t == 1 { return other }
        func mix(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> { a + (b - a) * t }
        return Self(red: mix(red, other.red), green: mix(green, other.green), blue: mix(blue, other.blue),
                    alpha: mix(alpha, other.alpha), offset: mix(offset, other.offset)).canonicalized()
    }

    public func applySRGBUnclamped(_ rgba: SIMD4<Float>) -> SIMD4<Float> { linearPart(rgba) + offset }
    public func applySRGB(_ rgba: SIMD4<Float>) -> SIMD4<Float> {
        let out = isIdentity ? rgba : applySRGBUnclamped(rgba)
        return SIMD4(Self.unit(out.x), Self.unit(out.y), Self.unit(out.z), Self.unit(out.w))
    }

    private static func encode(_ linear: Float) -> Float {
        let x = abs(linear)
        let value = x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1.0 / 2.4) - 0.055
        return linear < 0 ? -value : value
    }

    /// Convert linear-light RGB to straight sRGB for the matrix. Wide-gamut
    /// channels are preserved until after filtering.
    public func applyLinear(_ rgba: SIMD4<Float>) -> SIMD4<Float> {
        if isIdentity { return rgba }
        let out = applySRGB(SIMD4(Self.encode(rgba.x), Self.encode(rgba.y), Self.encode(rgba.z), Self.unit(rgba.w)))
        return SIMD4(RefShader.srgbToLinear(out.x), RefShader.srgbToLinear(out.y), RefShader.srgbToLinear(out.z), out.w)
    }

    public func applyPremul(_ c: SIMD4<Float>, srgb: Bool) -> SIMD4<Float> {
        if isIdentity { return c }
        var straight = SIMD4<Float>.zero
        if c.w > 1e-6 {
            straight = c * (1 / c.w)
            straight.w = Self.unit(c.w)
        } else if !(offset.w > 0) {
            return .zero
        }
        let result = srgb ? applySRGB(straight) : applyLinear(straight)
        return SIMD4(result.x * result.w, result.y * result.w, result.z * result.w, result.w)
    }

    private func applyBytes(_ pixels: inout [UInt8], bgra: Bool) {
        guard !isIdentity else { return }
        let r = bgra ? 2 : 0, b = bgra ? 0 : 2
        for i in stride(from: 0, to: pixels.count - 3, by: 4) {
            let rgba = SIMD4(Float(pixels[i + r]), Float(pixels[i + 1]), Float(pixels[i + b]), Float(pixels[i + 3])) * (1 / 255)
            let out = bgra ? applyPremul(rgba, srgb: true) : applySRGB(rgba)
            pixels[i + r] = UInt8((out.x * 255).rounded())
            pixels[i + 1] = UInt8((out.y * 255).rounded())
            pixels[i + b] = UInt8((out.z * 255).rounded())
            pixels[i + 3] = UInt8((out.w * 255).rounded())
        }
    }

    public func applyRGBA8(_ pixels: inout [UInt8]) { applyBytes(&pixels, bgra: false) }
    public func applyBGRAPremul8(_ pixels: inout [UInt8]) { applyBytes(&pixels, bgra: true) }
    public func applyPremulF32(_ pixels: inout [SIMD4<Float>], srgb: Bool) {
        guard !isIdentity else { return }
        for index in pixels.indices { pixels[index] = applyPremul(pixels[index], srgb: srgb) }
    }
}
