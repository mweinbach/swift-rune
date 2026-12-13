import Foundation

/// Box geometry shared by the reference and device painters. Corner radii
/// are signed for continuous corners. Widths are top, right, bottom, left.
enum BorderPaint {
    typealias V = SIMD4<Float>
    typealias Box = (rect: V, radii: V)

    @inline(__always)
    static func insetBox(_ rect: V, _ radii: V, by widths: V) -> Box {
        let (t, r, b, l) = (widths.x, widths.y, widths.z, widths.w)
        let cut = V(max(t, l), max(t, r), max(b, r), max(b, l))
        var inner = radii
        for i in 0..<4 {
            inner[i] = Float(signOf: radii[i], magnitudeOf: max(0, abs(radii[i]) - cut[i]))
        }
        return (V(rect.x + l, rect.y + t, max(0, rect.z - l - r), max(0, rect.w - t - b)), inner)
    }

    /// Match the shader's bleed reduction when the border draws separately.
    /// The horizontal inset of a leaning edge accounts for its slope as well
    /// as the shift of the top and bottom edges.
    static func backgroundBox(
        _ rect: V, _ radii: V, width: Float, slant: Float, shrink: Bool
    ) -> Box {
        guard shrink, slant != 0 || radii != .zero else { return (rect, radii) }
        let half = width * 0.5
        var horizontal = half
        if slant != 0 && rect.w > 0 {
            let t = min(abs(slant), rect.z / rect.w)
            horizontal = half * ((1 + t * t).squareRoot() + t)
        }
        return insetBox(rect, radii, by: V(half, horizontal, half, horizontal))
    }

    static func fillUnder(_ box: RenderInstance, shrink: Bool) -> RenderInstance {
        let gradient = box.params.y == KIND_GRADIENT
        let slanted = box.params.y == KIND_RECT && box.uv.z == 0 && box.uv.w < 0
        let uniform = gradient || box.uv == .zero || slanted
        let opacity = min(max(box.params.w, 1e-6), 1)
        let opaque = box.border.w / opacity > 0.999 && (!gradient || box.uv.w / opacity > 0.999)
        let under = backgroundBox(box.rect, box.radii, width: box.params.x,
                                  slant: slanted ? box.uv.x : 0, shrink: shrink && uniform && opaque)
        return RenderInstance(
            rect: under.rect, radii: under.radii, fill: box.fill,
            params: V(0, KIND_RECT, box.params.z, box.params.w),
            uv: slanted ? box.uv : .zero, clip: box.clip, fade: box.fade
        )
    }

    static func insetShadow(
        _ shadow: Shadow, fill: V, inner: Box, scale: Float, clip: V, fade: SIMD4<UInt32>
    ) -> RenderInstance {
        let sigma = shadow.blur > 0 ? max(0.5, shadow.blur * scale * 0.5) : 0
        return RenderInstance(
            rect: inner.rect, radii: inner.radii, fill: fill,
            params: V(shadow.spread * scale, KIND_INSET, sigma, 1),
            uv: V(shadow.x * scale, shadow.y * scale, 0, 0), clip: clip, fade: fade
        )
    }
}
