/// Fixed-function blend modes for compositing a premultiplied layer onto its parent.
/// These equations also define the portable CPU fallback and the render ABI codes.
public enum BlendMode: UInt8, CaseIterable, Sendable, Hashable {
    case normal, plusLighter, multiply, screen, darken, lighten, dstOver, srcAtop, dstOut, xor, srcIn, dstIn

    public static let srcOver = Self.normal
    public static let add = Self.plusLighter

    public var isNormal: Bool { self == .normal }
    public var preservesTransparentSource: Bool { self != .darken && self != .srcIn && self != .dstIn }

    public var name: String {
        switch self {
        case .normal: "normal"
        case .plusLighter: "plus-lighter"
        case .multiply: "multiply"
        case .screen: "screen"
        case .darken: "darken"
        case .lighten: "lighten"
        case .dstOver: "dst-over"
        case .srcAtop: "src-atop"
        case .dstOut: "dst-out"
        case .xor: "xor"
        case .srcIn: "src-in"
        case .dstIn: "dst-in"
        }
    }

    /// Blend in the destination color space without clamping extended-range channels.
    public func blendPremulF32(src s: SIMD4<Float>, dst d: SIMD4<Float>) -> SIMD4<Float> {
        let invS = 1 - s.w, invD = 1 - d.w
        switch self {
        case .normal: return s + d * invS
        case .plusLighter: return s + d
        case .multiply:
            var out = s * d + d * invS
            out.w = s.w + d.w * invS
            return out
        case .screen: return s + d * (1 - s)
        case .darken: return SIMD4(min(s.x, d.x), min(s.y, d.y), min(s.z, d.z), s.w + d.w * invS)
        case .lighten: return SIMD4(max(s.x, d.x), max(s.y, d.y), max(s.z, d.z), s.w + d.w * invS)
        case .dstOver: return s * invD + d
        case .srcAtop:
            var out = s * d.w + d * invS
            out.w = d.w
            return out
        case .dstOut: return d * invS
        case .xor: return s * invD + d * invS
        case .srcIn: return s * d.w
        case .dstIn: return d * s.w
        }
    }

    public func blendPremulUnorm(src: SIMD4<Float>, dst: SIMD4<Float>) -> SIMD4<Float> {
        func unit(_ x: Float) -> Float { x.isFinite ? min(1, max(0, x)) : 0 }
        func clamp(_ c: SIMD4<Float>) -> SIMD4<Float> {
            SIMD4(unit(c.x), unit(c.y), unit(c.z), unit(c.w))
        }
        return clamp(blendPremulF32(src: clamp(src), dst: clamp(dst)))
    }

    /// Quantize both inputs before blending to match an 8-bit framebuffer. At
    /// half-integer boundaries, round to even as GPU UNORM stores do.
    public func blendBGRA8(dst: inout SIMD4<UInt8>, srcRGBA: SIMD4<Float>) {
        func step(_ v: Float) -> Float {
            v.isFinite ? min(255, max(0, v)).rounded(.toNearestOrEven) : 0
        }
        let s = SIMD4(step(srcRGBA.z * 255), step(srcRGBA.y * 255), step(srcRGBA.x * 255), step(srcRGBA.w * 255))
        let d = SIMD4<Float>(dst)
        let da = d.w / 255
        let invS = 1 - s.w / 255, invD = 1 - da
        for c in 0..<4 {
            let out: Float
            switch self {
            case .normal: out = s[c] + d[c] * invS
            case .plusLighter: out = s[c] + d[c]
            case .multiply: out = (c == 3 ? s[c] : s[c] * (d[c] / 255)) + d[c] * invS
            case .screen: out = s[c] + d[c] * (1 - s[c] / 255)
            case .darken: out = c == 3 ? s[c] + d[c] * invS : min(s[c], d[c])
            case .lighten: out = c == 3 ? s[c] + d[c] * invS : max(s[c], d[c])
            case .dstOver: out = s[c] * invD + d[c]
            case .srcAtop: out = c == 3 ? d[c] : s[c] * da + d[c] * invS
            case .dstOut: out = d[c] * invS
            case .xor: out = s[c] * invD + d[c] * invS
            case .srcIn: out = s[c] * da
            case .dstIn: out = d[c] * (s.w / 255)
            }
            dst[c] = UInt8(step(out))
        }
    }
}
