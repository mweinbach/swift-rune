import RuneMotion

struct EffectFallback: Sendable, Equatable {
    var fill: Color = .transparent
    var borderWidth: Float = 0
    var borderColor: Color = .transparent
}

public extension El {
    /// Show a solid fill when a CPU host cannot invoke the effect compositor.
    func effectFallback(_ fill: Color) -> Self {
        var copy = self
        var slot = copy.runtimeExtras[RenderExtrasKey.effectSpec] as? RenderEffectSpec ?? .init()
        var fallback = slot.fallback ?? .init()
        fallback.fill = fill
        slot.fallback = fallback
        copy.runtimeExtras[RenderExtrasKey.effectSpec] = slot
        return copy
    }

    /// Stroke the fallback slot. Width is in points, snapped like a box border.
    func effectFallbackBorder(_ width: Float, _ color: Color) -> Self {
        var copy = self
        var slot = copy.runtimeExtras[RenderExtrasKey.effectSpec] as? RenderEffectSpec ?? .init()
        var fallback = slot.fallback ?? .init()
        fallback.borderWidth = width.isFinite ? max(0, width) : 0
        fallback.borderColor = color
        slot.fallback = fallback
        copy.runtimeExtras[RenderExtrasKey.effectSpec] = slot
        return copy
    }
}

public extension RenderInstance {
    /// Exact 24-bit integer floats leave the effect payload and mark untouched.
    static func packEffectFallback(fill: Color, borderWidthPx: Float,
                                   borderColor: Color) -> (packed: SIMD3<Float>, width: Float) {
        func byte(_ v: Float, encode: Bool = false) -> UInt32 {
            guard v.isFinite else { return 0 }
            let x = max(0, min(1, v))
            return UInt32(((encode ? MotionColor.srgbEncode(x) : x) * 255).rounded())
        }
        func rgb(_ c: Color) -> Float {
            let red = byte(c.r, encode: true)
            let green = byte(c.g, encode: true)
            let blue = byte(c.b, encode: true)
            return Float(red | (green << 8) | (blue << 16))
        }
        let borderVisible = borderWidthPx.isFinite && borderWidthPx > 0
        let fa = byte(fill.a)
        let ba = borderVisible ? byte(borderColor.a) : 0
        if fa == 0 && ba == 0 { return (.zero, 0) }
        let alphas = UInt32(0x00a5_0000) | fa | (ba << 8)
        return (SIMD3(rgb(fill), borderVisible ? rgb(borderColor) : 0, Float(alphas)), ba > 0 ? borderWidthPx : 0)
    }

    internal mutating func applyEffectFallback(_ fallback: EffectFallback?, scale: Float, transformScale: Float) {
        guard let fallback else { return }
        let width = PixelSnap.lineWidth(fallback.borderWidth * scale) * transformScale
        let (rgb, bw) = Self.packEffectFallback(fill: fallback.fill, borderWidthPx: width, borderColor: fallback.borderColor)
        fill = SIMD4(rgb, fill.w)
        border.w = bw
    }

    /// Recover a premultiplied fallback rect. Swift's linear CPU path decodes
    /// the 8-bit sRGB payload before blending into a linear-light target.
    func effectFallbackRect(srgb: Bool = true) -> Self? {
        guard params.y == KIND_EFFECT, rect.z > 0, rect.w > 0,
              let alphas = UInt32(exactly: fill.z), (alphas & 0xffff_0000) == 0x00a5_0000 else { return nil }
        let opacity = min(1, max(0, fill.w))
        let fa = alphas & 255, ba = (alphas >> 8) & 255
        let width: Float = border.w.isFinite && border.w > 0 && ba > 0 ? border.w : 0
        guard opacity > 0, fa > 0 || width > 0 else { return nil }
        func decode(_ rgb: Float, _ alpha: UInt32) -> SIMD4<Float> {
            guard alpha > 0, rgb.isFinite, rgb >= 0 else { return .zero }
            let value = UInt32(exactly: rgb.rounded(.towardZero)) ?? .max
            let a = (Float(alpha) / 255) * opacity
            func lane(_ shift: Int) -> Float {
                let v = Float((value >> shift) & 255) / 255
                return (srgb ? v : MotionColor.srgbDecode(v)) * a
            }
            return SIMD4(lane(0), lane(8), lane(16), a)
        }
        return Self(rect: rect, radii: radii, fill: decode(fill.x, fa),
                    border: width > 0 ? decode(fill.y, ba) : .zero,
                    params: SIMD4(width, KIND_RECT, 0, opacity), clip: clip, fade: fade).slant(border.z)
    }
}
