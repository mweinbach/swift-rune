import Foundation
import RuneMotion

/// Plain leaf boxes can be turned in device space without rotating a texture.
/// This also lets the software renderer paint them when turned layers are unavailable.
enum RotatedBoxPaint {
    typealias Point = SIMD2<Float>
    typealias Rect = SIMD4<Float>
    typealias Turn = (angle: Float, pivot: Point)

    static func push(
        rect: Rect, radii: Rect, fill: Rect, border: Rect, width: Float, opacity: Float,
        turn: Turn, clip: Rect, fade: SIMD4<UInt32>,
        instances: inout [RenderInstance], marks: inout [UInt32]
    ) {
        let (w, h) = (rect.z, rect.w)
        guard w > 0, h > 0, rect.x.isFinite, rect.y.isFinite, w.isFinite, h.isFinite else { return }
        let drawsFill = fill.w > 0.0005
        let drawsBorder = width > 0 && border.w > 0.0005
        guard drawsFill || drawsBorder else { return }
        let sin = sinf(turn.angle), cos = cosf(turn.angle)
        func at(_ p: Vec2) -> Point {
            ShapeGradientPaint.rotPx(Point(rect.x + p.x, rect.y + p.y), turn.pivot, sin, cos)
        }
        // Tessellate locally. Translating before triangulation can collapse
        // a short corner arc once scrolling has moved it far from zero.
        let local = Rect(0, 0, w, h)
        let maxRadius = min(w, h) * 0.5
        var corners = Rect.zero
        for i in 0..<4 where radii[i].isFinite {
            corners[i] = min(max(radii[i], 0), maxRadius)
        }
        func inset(_ d: Float) -> (Rect, Rect) {
            BorderPaint.insetBox(local, corners, by: Rect(repeating: d))
        }
        func polygon(_ r: Rect, _ rs: Rect) -> [Vec2] {
            Shape.roundedRectPoints([r.x, r.y, r.z, r.w], radii: [rs.x, rs.y, rs.z, rs.w])
        }
        func draw(_ r: Rect, _ rs: Rect, _ color: Rect, mesh: Bool) {
            guard r.z > 0, r.w > 0 else { return }
            if !mesh, let instance = segment(r, rs, color, at: at, clip: clip, fade: fade) {
                instances.append(instance)
                marks.append(0)
                return
            }
            let points = polygon(r, rs)
            ShapeSolidPaint.push(points, Shape.triangulate(points), at: at,
                                 fill: color, clip: clip, fade: fade, instances: &instances, marks: &marks)
        }

        let opaque = drawsBorder && border.w / max(0.000001, min(1, opacity)) > 0.999
        let (inner, innerRadii) = drawsBorder ? inset(width) : (.zero, .zero)
        let hasHole = drawsBorder && inner.z > 0 && inner.w > 0
        if drawsFill && (!opaque || hasHole) {
            // An opaque ring hides the inset half of the fill. Moving the
            // fill edge inward prevents a light rim behind its outer AA.
            let (r, rs) = opaque ? inset(width * 0.5) : (local, corners)
            draw(r, rs, fill, mesh: drawsBorder && (!opaque || width < 1))
        }
        guard drawsBorder else { return }
        if hasHole {
            let (vertices, triangles) = Shape.triangulateCompound(
                [polygon(local, corners), polygon(inner, innerRadii)], rule: .evenOdd)
            ShapeSolidPaint.push(vertices, triangles, at: at, fill: border, clip: clip, fade: fade,
                                 instances: &instances, marks: &marks)
        } else {
            draw(local, corners, border, mesh: false)
        }
    }

    /// The segment SDF exactly describes a pill and a square-ended bar.
    /// Below one pixel its stroke width clamp changes the coverage.
    private static func segment(
        _ r: Rect, _ radii: Rect, _ color: Rect, at: (Vec2) -> Point,
        clip: Rect, fade: SIMD4<UInt32>
    ) -> RenderInstance? {
        let (x, y, w, h) = (r.x, r.y, r.z, r.w)
        let half = min(w, h) * 0.5
        guard half >= 0.5 else { return nil }
        let pill = min(min(radii.x, radii.y), min(radii.z, radii.w)) >= half - 0.0001
        guard pill || radii == .zero else { return nil }
        let a: Point, b: Point
        let start = pill ? half : Float(0)
        if w >= h {
            a = at(Vec2(x + start, y + half))
            b = at(Vec2(x + w - start, y + half))
        } else {
            a = at(Vec2(x + half, y + start))
            b = at(Vec2(x + half, y + h - start))
        }
        let bounds: Rect
        if pill {
            let pad = half + 1
            let left = min(a.x, b.x) - pad, top = min(a.y, b.y) - pad
            bounds = Rect(left, top, max(a.x, b.x) + pad - left, max(a.y, b.y) + pad - top)
        } else {
            let tl = at(Vec2(x, y)), tr = at(Vec2(x + w, y))
            let br = at(Vec2(x + w, y + h)), bl = at(Vec2(x, y + h))
            let left = min(min(tl.x, tr.x), min(br.x, bl.x)) - 1
            let top = min(min(tl.y, tr.y), min(br.y, bl.y)) - 1
            let right = max(max(tl.x, tr.x), max(br.x, bl.x)) + 1
            let bottom = max(max(tl.y, tr.y), max(br.y, bl.y)) + 1
            bounds = Rect(left, top, right - left, bottom - top)
        }
        return RenderInstance(rect: bounds, radii: Rect(a.x, a.y, b.x, b.y), fill: color,
                              params: Rect(half, KIND_SEGMENT, pill ? 1 : 0, 1), clip: clip, fade: fade)
    }
}

/// Leaves eligible for direct rotation. A border and a fill share an opacity
/// group when their antialiased pixels could otherwise composite twice.
enum DirectLeafTurn {
    case shape
    case box(overlap: Bool)

    var overlap: Bool {
        if case let .box(value) = self { return value }
        return false
    }

    static func resolve<S>(
        _ el: El<S>, node: NodeId, store: AnimationStore, background: Color, border: Color,
        radii: SIMD4<Float>, hairlineAlpha: Float, inheritedRound: Bool, needsOtherLayer: Bool
    ) -> Self? {
        let cold = el._cold
        guard el.shadows.isEmpty, el.gradient == nil, el.elOutline == nil, el.backdropBlur == 0,
              el.iconPayload == nil, el.imagePayload == nil, el.pixelsPayload == nil, el.surfacePayload == nil,
              el.terminalGridPayload == nil, el.dotCycleSpec == nil, cold?.webImageUrl == nil,
              cold?.systemMaterialParams == nil, cold?.nativeView == nil,
              el.plainText == nil, el.richSpans == nil, el.liveText == nil,
              el.role != .textInput, !el.hasEditLens, el.flightId == nil, el.foldGlideSpec == nil,
              el.mask == nil, el.motionBlur == nil, el.paintGrowthCard == nil,
              el.clipRadius == nil, el.clipCorners == nil, el.clipFade == nil,
              !el.explicitlyFocusable, el.focusRingColor == nil, cold?.focusRingFor == nil,
              cold?.focusWithinRing == nil, cold?.focusHighlightColor == nil,
              cold?.focusFillColor == nil, cold?.focusBorderColor == nil,
              el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool != true else { return nil }
        let fillMoving = store.isAnimating(node, Props.FILL)
        let borderMoving = store.isAnimating(node, Props.BORDER)
        if !el.shapes.isEmpty || cold?.shapeBuilder != nil {
            guard !inheritedRound, !needsOtherLayer, !fillMoving, !borderMoving,
                  background.a == 0, el.hoverBg == nil, el.pressBg == nil, el.pressColor == nil,
                  cold?.groupFill == nil, cold?.hoverFill == nil, cold?.pressFill == nil,
                  el.borderWidth == 0, cold?.groupBorder == nil,
                  cold?.hoverBorder == nil, cold?.pressBorder == nil else { return nil }
            return .shape
        }
        guard el.slant == 0, el.dashedBorder == nil, el.borderSides == nil,
              radii.x >= 0, radii.y >= 0, radii.z >= 0, radii.w >= 0 else { return nil }
        let continuous = el.runtimeExtra(RenderExtrasKey.continuousCorners) as? Bool == true
        if continuous && (radii != .zero || (cold?.hoverRadius ?? 0) > 0 || (cold?.groupRadius ?? 0) > 0) { return nil }
        if store.has(node, Props.BORDER_BOTTOM) && (store.isAnimating(node, Props.BORDER_BOTTOM) || borderMoving) {
            return nil
        }
        let mayFill = fillMoving || background.a > 0 || (el.hoverBg?.a ?? 0) > 0 || (el.pressBg?.a ?? 0) > 0
            || (cold?.groupFill?.a ?? 0) > 0 || (cold?.hoverFill?.a ?? 0) > 0 || (cold?.pressFill?.a ?? 0) > 0
        let mayBorder = el.borderWidth > 0 && (border.a > 0 || borderMoving ||
            (cold?.groupBorder?.a ?? 0) > 0 || (cold?.hoverBorder?.a ?? 0) > 0 || (cold?.pressBorder?.a ?? 0) > 0)
        let overlap = mayFill && mayBorder
        guard !overlap || (el.elPaintAlpha >= 0.999 && hairlineAlpha >= 0.999) else { return nil }
        return .box(overlap: overlap)
    }
}
