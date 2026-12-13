import RuneMotion

// rune/src/runtime/paint/content/text/mod.rs
// A glyph run starts on its resting raster grid. Translation travels independently of
// rasterization so that an outline can follow the parent at full pixel precision.
internal struct TextPaintGlide {
    let offset: SIMD2<Float>
    let phase: Vec2
    let movingOutline: Bool

    init(left: Float, top: Float, translating: Bool, rigid: PixelSnap.RigidAxes = .init(),
         scaling: Bool, rotated: Bool,
         covered: Bool, gradient: Bool, directGlides: Bool, outlineGliding: Bool) {
        if !covered && (translating || rigid.any) && !scaling && !rotated {
            // A rigid pan on one axis must not change the glyph mask or
            // image origin on the stationary axis.
            offset = SIMD2(translating || rigid.x ? left - left.rounded() : 0,
                           translating || rigid.y ? top - top.rounded() : 0)
            let epsilon: Float = directGlides && !gradient ? 1 / 256 : 1 / 64
            phase = Vec2(abs(offset.x) < epsilon ? 0 : offset.x,
                         abs(offset.y) < epsilon ? 0 : offset.y)
        } else {
            offset = .zero
            phase = .zero
        }
        movingOutline = !covered && !gradient && (scaling || rotated || (outlineGliding && phase != .zero))
    }
}
