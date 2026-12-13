// crates/rune/src/runtime/paint/build/scaled.rs
import Foundation
import RuneMotion

/// A window crop in the scaled scene's pixel coordinates. The larger cull
/// rectangle only keeps potential blur contributors alive during the walk.
struct ScaledRegion {
    let origin: SIMD2<Float>
    let size: SIMD2<UInt32>
    let cullPad: SIMD4<UInt32>

    private static let maxSigma: Float = 156.2

    var bounds: SIMD4<Float> {
        SIMD4(origin.x - Float(cullPad.x), origin.y - Float(cullPad.y),
              origin.x + Float(size.x + cullPad.z), origin.y + Float(size.y + cullPad.w))
    }

    /// A nonwrapping row or hanging indent can extend past the text box.
    /// Keep layout in the mounted view's points and return device pixels.
    static func textOutset<State>(_ element: borrowing El<State>, width: Float, scale: Float,
                                  measured: @autoclosure () -> RetainedLayoutCoordinator.TextLayoutRecord?) -> Vec2? {
        guard element.textStyle.hasNowrapLine || element.textStyle.hasOutdent else { return .zero }
        guard scale > 0, let measured = measured() else { return nil }
        let pad = element.layout.padding
        let extra = measured.box.lineOutset(width: width / scale, left: pad.left, right: pad.right,
                                            input: measured.isInput)
        return Vec2(extra.x * scale, extra.y * scale)
    }

    /// Inherited clips may be disjoint from the crop even when a large child
    /// straddles both. Test all three pairs before touching the private atlas.
    static func misses<State>(_ crop: SIMD4<Float>, node: MotionRect, clip: SIMD4<Float>,
                              scale: Float, transform: Vec2, strokeScale: Float,
                              element: borrowing El<State>, shadows: [Shadow],
                              measured: @autoclosure () -> RetainedLayoutCoordinator.TextLayoutRecord?) -> Bool {
        let shadowScale = abs(transform.x) * scale
        var shadowBleed: Float = 0
        for shadow in shadows where !shadow.inset {
            // Match the shadow quad's quantized offset, spread and three-sigma blur.
            let offset = max(abs(shadow.x), abs(shadow.y)) + max(0, shadow.spread)
            let reach = offset * shadowScale + 3 * max(0.5, shadow.blur * shadowScale * 0.5)
            shadowBleed = max(shadowBleed, reach.rounded(.up))
        }
        var margin = 2 + shadowBleed + element.textPaintBleedPt * max(abs(transform.x), abs(transform.y)) * scale
        if let outline = element.elOutline, outline.width > 0 {
            let width = snapBorderWidthPx(outline.width, scale: scale)
            let offset = snapBorderWidthPx(max(0, outline.offset), scale: scale)
            margin += (width + offset) * strokeScale
        }
        func disjoint(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
            a.z < b.x - margin || a.x > b.z + margin || a.w < b.y - margin || a.y > b.w + margin
        }
        if disjoint(clip, crop) { return true }
        var edges = SIMD4(node.left, node.top, node.right, node.bottom) * scale
        guard let extra = textOutset(element, width: node.width * scale, scale: transform.x * scale,
                                     measured: measured()) else { return false }
        edges.x -= extra.x
        edges.z += extra.y
        return disjoint(edges, crop) || disjoint(edges, clip)
    }

    static func validate(_ rect: SIMD4<Float>, scale: Float, zoom: Float)
        throws(SubtreeCaptureError) -> (origin: SIMD2<Float>, size: SIMD2<UInt32>) {
        guard rect.x.isFinite, rect.y.isFinite, rect.z.isFinite, rect.w.isFinite else {
            throw .init("scaled rect must have finite coordinates, got \(rect)")
        }
        guard rect.z > 0, rect.w > 0 else {
            throw .init("scaled rect must have positive width and height, got \(rect)")
        }
        let k = zoom.isFinite && zoom > 0 ? zoom : 1
        let w = (rect.z / k * scale).rounded(), h = (rect.w / k * scale).rounded()
        guard w.isFinite, h.isFinite, w >= 1, h >= 1 else {
            throw .init("scaled rect target has zero or nonfinite pixel size (\(w)x\(h))")
        }
        guard w <= Float(MAX_SUBTREE_CAPTURE_DIM), h <= Float(MAX_SUBTREE_CAPTURE_DIM) else {
            throw .init("scaled rect target exceeds max capture dimension \(MAX_SUBTREE_CAPTURE_DIM)")
        }
        guard UInt64(w) * UInt64(h) * 4 <= MAX_SUBTREE_CAPTURE_BYTES else {
            throw .init("scaled rect target (\(w)x\(h)) exceeds capture size limit")
        }
        let x = rect.x == 0 ? 0 : rect.x / k * scale
        let y = rect.y == 0 ? 0 : rect.y / k * scale
        guard x.isFinite, y.isFinite, (x + w).isFinite, (y + h).isFinite else {
            throw .init("scaled rect \(rect) at scale \(scale) exceeds finite pixel bounds")
        }
        return (SIMD2(x, y), SIMD2(UInt32(w), UInt32(h)))
    }

    /// At the dimension cap, split spare space evenly. If the pixel budget
    /// is tighter, find the largest common limit on all four edges.
    static func clampedPad(_ pad: SIMD4<UInt32>, size: SIMD2<UInt32>) -> SIMD4<UInt32> {
        func capped(_ a: UInt32, _ b: UInt32, _ n: UInt32) -> (UInt32, UInt32) {
            let spare = MAX_SUBTREE_CAPTURE_DIM - min(n, MAX_SUBTREE_CAPTURE_DIM)
            guard UInt64(a) + UInt64(b) > spare else { return (a, b) }
            let left = min(a, spare / 2)
            return (left, min(b, spare - left))
        }
        let (l, r) = capped(pad.x, pad.z, size.x)
        let (t, b) = capped(pad.y, pad.w, size.y)
        func fits(_ limit: UInt32) -> Bool {
            let w = UInt64(size.x) + UInt64(min(l, limit) + min(r, limit))
            let h = UInt64(size.y) + UInt64(min(t, limit) + min(b, limit))
            return w > 0 && h <= MAX_SUBTREE_CAPTURE_BYTES / 4 / w
        }
        var lo: UInt32 = 0, hi = max(l, t, r, b)
        if fits(hi) { return SIMD4(l, t, r, b) }
        while lo < hi {
            let mid = lo + (hi - lo + 1) / 2
            if fits(mid) { lo = mid } else { hi = mid - 1 }
        }
        return SIMD4(min(l, lo), min(t, lo), min(r, lo), min(b, lo))
    }

    init(origin: SIMD2<Float>, size: SIMD2<UInt32>, viewport: Vec2, scale: Float,
         maxBlur: Float) {
        self.origin = origin
        self.size = size
        guard maxBlur > 0 else { cullPad = .zero; return }
        let reach = ceil(min(maxBlur * scale, Self.maxSigma) * 3 + 2)
        func edge(_ value: Float) -> UInt32 { UInt32(min(reach, max(0, value))) }
        let right = viewport.x * scale - (origin.x + Float(size.x))
        let bottom = viewport.y * scale - (origin.y + Float(size.y))
        let pad = SIMD4(edge(floor(origin.x)), edge(floor(origin.y)), edge(ceil(right)), edge(ceil(bottom)))
        cullPad = Self.clampedPad(pad, size: size)
    }

    /// Limit the actual render target to the support of blur records which
    /// touch the output after clipping and translation to local coordinates.
    func backdropPad(_ instances: [RenderInstance]) -> SIMD4<UInt32> {
        guard cullPad != .zero else { return .zero }
        let w = Float(size.x), h = Float(size.y)
        var pad = SIMD4<UInt32>.zero
        for inst in instances where inst.params.y == KIND_BACKDROP_BLUR {
            let r = inst.rect, c = inst.clip
            let x0 = max(r.x, c.x), y0 = max(r.y, c.y)
            let x1 = min(r.x + r.z, c.z), y1 = min(r.y + r.w, c.w)
            guard x1 > x0, y1 > y0, x1 > 0, y1 > 0, x0 < w, y0 < h else { continue }
            let reach = min(Self.maxSigma, max(0, inst.params.x)) * 3 + 2
            let need = SIMD4(reach - r.x, reach - r.y, r.x + r.z + reach - w, r.y + r.w + reach - h)
            for i in 0..<4 where need[i] > 0 {
                pad[i] = max(pad[i], UInt32(min(Float(cullPad[i]), ceil(need[i]))))
            }
        }
        return pad
    }
}
