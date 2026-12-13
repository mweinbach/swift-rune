// crates/rune/src/runtime/paint/blend.rs
import RuneRef

/// Only the first quad can replace the pass clear. Preserve its clip and full
/// rectangle so a resized target can check both extreme pixel centers again.
/// Never retain a frame or borrow its instance buffer across a mutation.
struct PaintedGround {
    let rect: SIMD4<Float>
    let clip: SIMD4<Float>
    let fill: SIMD4<Float>
    let srgb: Bool

    init?(_ first: RenderInstance?, srgb: Bool) {
        guard let first, groundOf(first, viewport: [1, 1], srgbBlend: srgb) != nil else { return nil }
        self.rect = first.rect
        self.clip = first.clip
        self.fill = first.fill
        self.srgb = srgb
    }

    init?(_ first: Primitive?, srgb: Bool) {
        guard let first, first.params.y == 0, first.turn == 0, first.fade == .zero else { return nil }
        let bounds = first.clip
        self.init(RenderInstance(rect: first.rect, radii: first.radii, fill: first.fill,
                                 params: first.params, uv: first.uv,
                                 clip: [bounds.x, bounds.y, bounds.x + bounds.z, bounds.y + bounds.w]),
                  srgb: srgb)
    }

    func color(target: SIMD2<Float>, srgb: Bool) -> SIMD4<Float>? {
        let w = target.x.rounded(), h = target.y.rounded()
        guard srgb == self.srgb, w >= 1, h >= 1, w <= 1e6, h <= 1e6 else { return nil }
        let first = RenderInstance(rect: rect, fill: fill, clip: clip)
        return groundOf(first, viewport: [UInt32(w), UInt32(h)], srgbBlend: srgb)?.fill
    }
}

extension Runtime {
    /// Swift's authored clear is a straight, linear Color. Draw passes use the
    /// original instance lanes, avoiding a lossy round trip through sRGB.
    var windowClear: Color {
        let base = authoredClear
        guard base.allowGround,
              let fill = idlePaint.ground?.color(target: [viewport.x * pixelScale, viewport.y * pixelScale],
                                                 srgb: srgbBlend) else { return base.color }
        return srgbBlend
            ? Color(r: Color.extendedSrgbDecode(fill.x), g: Color.extendedSrgbDecode(fill.y),
                    b: Color.extendedSrgbDecode(fill.z), a: 1)
            : Color(r: fill.x, g: fill.y, b: fill.z, a: 1)
    }

    /// Explicit render target dimensions in device pixels. The component
    /// representation here is premultiplied in the currently selected space.
    func clearColorFor(_ target: SIMD2<Float>) -> SIMD4<Float> {
        clearForPass(target: target, ground: idlePaint.ground, straight: false)
    }

    private func clearForPass(target: SIMD2<Float>, ground: PaintedGround?, straight: Bool) -> SIMD4<Float> {
        let base = authoredClear
        if base.allowGround, let fill = ground?.color(target: target, srgb: srgbBlend) { return fill }
        let c = base.color.simd4(srgb: srgbBlend)
        return straight ? c : [c.x * c.w, c.y * c.w, c.z * c.w, c.w]
    }

    func nativeClear(_ first: RenderInstance?, width: Int, height: Int, publishing: Bool) -> SIMD4<Float> {
        let ground = PaintedGround(first, srgb: srgbBlend)
        if publishing { idlePaint.ground = ground }
        return clearForPass(target: [Float(width), Float(height)], ground: ground, straight: false)
    }

    func referenceClear(_ first: Primitive?, width: Int, height: Int) -> SIMD4<Float> {
        let ground = PaintedGround(first, srgb: srgbBlend)
        idlePaint.ground = ground
        return clearForPass(target: [Float(width), Float(height)], ground: ground, straight: true)
    }

    /// A compositor or embedding client may attach a drawable whose backing
    /// dimensions changed independently of the last measured viewport.
    func frameForTarget(_ frame: RenderFrame, width: Int, height: Int) -> RenderFrame {
        guard width != frame.width || height != frame.height, frame.srgbBlend == srgbBlend,
              authoredClear.allowGround,
              let ground = PaintedGround(frame.instances.first, srgb: srgbBlend),
              frame.clearColor == clearForPass(target: [Float(frame.width), Float(frame.height)],
                                               ground: ground, straight: false) else { return frame }
        var output = frame
        output.clearColor = clearForPass(target: [Float(width), Float(height)], ground: ground, straight: false)
        return output
    }
}
