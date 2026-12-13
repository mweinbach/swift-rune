import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef
#if canImport(simd)
import simd
#endif

/// Values captured at the canvas emission point. Keeping these as plain
/// values allows a later shape-only update to run the identical emit path
/// without retaining the element, a tree borrow or a draw callback.
struct ShapePaintContext {
    let drawFrac: Float
    let shapeTrim: Vec2?
    let scale: Float
    let sc: Vec2
    let nonScalingStrokes: Bool
    let shapeStill: Bool
    let canSnap: Bool
    let exactEdgesPx: SIMD4<Float>
    let rigidPx: SIMD2<Float>
    let rectPx: SIMD4<Float>
    let effRect: MotionRect
    let directTurn: (angle: Float, pivot: SIMD2<Float>)?
    let localOpacity: Float
    let activeClip: SIMD4<Float>
    let activeFade: SIMD4<UInt32>
    let pressTint: (color: Color?, frac: Float)
    var shapeSnapShift: SIMD2<Float> = .zero

    var size: Vec2 { Vec2(effRect.width, effRect.height) }

    var snappedOrigin: SIMD2<Float> {
        SIMD2(PixelSnap.onGridQuantized(exactEdgesPx.x, rigid: rigidPx.x, shift: shapeSnapShift.x),
              PixelSnap.onGridQuantized(exactEdgesPx.y, rigid: rigidPx.y, shift: shapeSnapShift.y))
    }
}

/// Geometry constraints used when retaining this span between draws.
struct ShapeEmitFlags: Equatable, Sendable {
    var usedOutlines = false
    var unquantizedTri = false
    var unshiftable = false
}

extension Runtime {
    @inline(never)
    @discardableResult
    func emitShape(_ shape: Shape, context: ShapePaintContext, instances: inout [RenderInstance],
                   marks: inout [UInt32], allowDiagramOutlines: Bool = true) -> ShapeEmitFlags {
        var usedOutlines = false
        let drawFrac = context.drawFrac
        let shapeTrim = context.shapeTrim
        let scale = context.scale
        let sc = context.sc
        let canSnap = context.canSnap
        let exactEdgesPx = context.exactEdgesPx
        let rigidPx = context.rigidPx
        let rectPx = context.rectPx
        let effRect = context.effRect
        let localOpacity = context.localOpacity
        let activeClip = context.activeClip
        let activeFade = context.activeFade
        let pressTint = context.pressTint
        let effective: Shape
        if let t = shapeTrim {
            effective = shape.trimmed(start: t.x, end: t.x + (t.y - t.x) * drawFrac)
        } else if drawFrac < 1.0 {
            effective = shape.drawn(drawFrac)
        } else {
            effective = shape
        }
        let swScale = scale * sc.x
        let strokeScale = context.nonScalingStrokes ? scale : swScale
        let shapeStill = context.shapeStill
        let shapeSnaps = canSnap && shapeStill
        let sx: Float
        let sy: Float
        let ox: Float
        let oy: Float
        let atX: Float
        let atY: Float
        if shapeSnaps {
            let origin = context.snappedOrigin
            (atX, atY) = (origin.x, origin.y)
        } else {
            atX = rectPx.x + (rectPx.z - (exactEdgesPx.z - exactEdgesPx.x)) * 0.5
            atY = rectPx.y + (rectPx.w - (exactEdgesPx.w - exactEdgesPx.y)) * 0.5
        }
        if let vb = effective.viewBox {
            (sx, sy) = (rectPx.z / vb.x, rectPx.w / vb.y)
            (ox, oy) = (rectPx.x, rectPx.y)
        } else {
            (sx, sy) = (swScale, scale * sc.y)
            (ox, oy) = (atX, atY)
        }
        let directTurn = context.directTurn
        let quantize = shapeSnaps && directTurn == nil
        var unshiftable = directTurn != nil
        var unquantized = false

        // A translated cache entry must reproduce the exact local positions a fresh
        // draw would have used. Beyond 2^17 the subpixel grid no longer fits in a Float.
        @inline(__always)
        func localOnGrid(_ value: Float) -> Bool {
            value.isFinite && abs(value) < 131_072 && PixelSnap.quantizePx(value) == value
        }

        @inline(__always)
        func pointOnGrid(_ point: Vec2) -> Bool {
            let x = point.x * sx
            let y = point.y * sy
            if quantize { return x.isFinite && y.isFinite && abs(x) < 131_072 && abs(y) < 131_072 }
            return localOnGrid(x) && localOnGrid(y)
        }

        @inline(__always)
        func padOnGrid(_ pad: Float) -> Bool {
            (quantize && pad < 131_072) || localOnGrid(pad)
        }

        func canShiftRect(_ r: [Float]) -> Bool {
            if shapeSnaps && effective.viewBox == nil { return false }
            return localOnGrid(r[0] * sx) && localOnGrid(r[1] * sy)
                && localOnGrid((r[0] + r[2]) * sx) && localOnGrid((r[1] + r[3]) * sy)
        }

        @inline(__always)
        func shapeAtUpright(_ p: Vec2) -> SIMD2<Float> {
            if quantize {
                return SIMD2<Float>(
                    ox + PixelSnap.quantizePx(p.x * sx),
                    oy + PixelSnap.quantizePx(p.y * sy)
                )
            }
            return SIMD2<Float>(ox + p.x * sx, oy + p.y * sy)
        }
        // A pure shape leaf turns its geometry directly about its pivot (`8fd139591`).
        let turnSC = directTurn.map { (sinf($0.angle), cosf($0.angle), $0.pivot) }
        @inline(__always)
        func shapeAt(_ p: Vec2) -> SIMD2<Float> {
            let q = shapeAtUpright(p)
            guard let (sin, cos, pivot) = turnSC else { return q }
            return ShapeGradientPaint.rotPx(q, pivot, sin, cos)
        }
        /// Resolves an upright shape rect `[x, y, w, h]` to device px with rect snapping (`resolve_rect_edges`).
        func rectEdgesPx(_ r: [Float]) -> SIMD4<Float>? {
            if shapeSnaps {
                let edgePx: SIMD4<Float>
                let snapRigid: SIMD2<Float>
                if effective.viewBox == nil {
                    edgePx = SIMD4<Float>(
                        PixelSnap.snapPx(effRect.left + r[0], scale: scale),
                        PixelSnap.snapPx(effRect.top + r[1], scale: scale),
                        PixelSnap.snapPx(effRect.left + r[0] + r[2], scale: scale),
                        PixelSnap.snapPx(effRect.top + r[1] + r[3], scale: scale)
                    )
                    snapRigid = rigidPx
                } else {
                    edgePx = SIMD4<Float>(
                        ox + r[0] * sx,
                        oy + r[1] * sy,
                        ox + (r[0] + r[2]) * sx,
                        oy + (r[1] + r[3]) * sy
                    )
                    snapRigid = context.shapeSnapShift
                }
                let shift = context.shapeSnapShift
                let snapped = PixelSnap.snapWithShift(
                    edgePx, motion: .zero, rigid: snapRigid, shift: shift, parent: nil
                ) { _, c in c }.0
                let bw = snapped.z - snapped.x
                let bh = snapped.w - snapped.y
                guard bw > 0, bh > 0 else { return nil }
                return SIMD4<Float>(snapped.x, snapped.y, bw, bh)
            }
            let roX = effective.viewBox != nil ? rectPx.x : (shapeStill ? exactEdgesPx.x : atX)
            let roY = effective.viewBox != nil ? rectPx.y : (shapeStill ? exactEdgesPx.y : atY)
            let bw = r[2] * sx
            let bh = r[3] * sy
            guard bw > 0, bh > 0 else { return nil }
            return SIMD4<Float>(roX + r[0] * sx, roY + r[1] * sy, bw, bh)
        }

        @inline(__always)
        func hidden() -> RenderInstance {
            RenderInstance(rect: SIMD4(ox, oy, 0, 0), radii: .zero, fill: .zero, border: .zero,
                           params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: .zero, fade: .zero)
        }
        @inline(__always)
        func segment(_ a: SIMD2<Float>, _ b: SIMD2<Float>, halfWidth: Float, pad: Float,
                     round: Bool, fill: SIMD4<Float>) -> RenderInstance {
            let minX = min(a.x, b.x) - pad
            let minY = min(a.y, b.y) - pad
            return RenderInstance(
                rect: SIMD4(minX, minY, max(a.x, b.x) + pad - minX, max(a.y, b.y) + pad - minY),
                radii: SIMD4(a.x, a.y, b.x, b.y), fill: fill, border: .zero,
                params: SIMD4(halfWidth, KIND_SEGMENT, round ? 1.0 : 0.0, 1.0),
                uv: .zero, clip: activeClip, fade: activeFade)
        }
        for original in effective.ops {
            // A run of live bars may collapse to zero coverage after snapping. Keep its
            // position in the instance stream so a later sample can overwrite that slot.
            let before = instances.count
            var opUnquantized = false
            defer {
                if instances.count > before && (opUnquantized || !quantize) { unquantized = true }
                if effective.fixedArity && instances.count == before {
                    instances.append(hidden())
                    marks.append(0)
                }
            }
            let op: Shape.Op
            if case let .segment(a, b, width, .square, color) = original {
                // Square ends need the bevel-joined expanded stroke. The common butt
                // and round paths below never allocate a two-point array.
                op = .stroke(points: [a, b], closed: false, width: width, cap: .square, color: color)
            } else {
                op = original
            }
            if ShapeGradientPaint.pushProduction(
                op, at: shapeAt, atUpright: shapeAtUpright, directTurn: directTurn, rectEdgesPx: rectEdgesPx,
                origin: SIMD2<Float>(ox, oy), k: SIMD2<Float>(sx, sy), kPx: swScale, opacity: localOpacity,
                srgb: srgbBlend, clip: activeClip, fade: activeFade, instances: &instances,
                marks: &marks, emittedMesh: &opUnquantized
            ) {
                if opUnquantized {
                    unshiftable = true
                } else if case let .rectGradient(r, _, _) = op, instances.count > before, !canShiftRect(r) {
                    unshiftable = true
                }
                continue
            }
            switch op {
            case .hidden:
                instances.append(hidden())
                marks.append(0)
            case let .segment(a, b, width, cap, color):
                let hw = width * strokeScale * 0.5
                guard hw.isFinite, hw > 0, ox.isFinite, oy.isFinite else { continue }
                let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac),
                                      opacity: localOpacity, srgb: srgbBlend)
                guard col.w > 0.0005 else { continue }
                let rawPad = max(0.5, hw) + 1.0
                let pad = (quantize && rawPad < 131_072.0) ? (ceil(rawPad * 64.0) / 64.0) : rawPad
                if !padOnGrid(rawPad) || !pointOnGrid(a) || !pointOnGrid(b) { unshiftable = true }
                instances.append(segment(shapeAt(a), shapeAt(b), halfWidth: hw, pad: pad,
                                         round: cap == .round, fill: col))
                marks.append(0)
            case let .stroke(points, closed, strokeWidth, _, color),
                 let .strokeStyled(points, closed, strokeWidth, _, color):
                guard points.count >= 2 else { continue }
                let hw = strokeWidth * strokeScale * 0.5
                guard hw.isFinite, hw > 0 else { continue }
                let rawPad = max(0.5, hw) + 1.0
                let pad = (quantize && rawPad < 131_072.0) ? (ceil(rawPad * 64.0) / 64.0) : rawPad
                let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                guard col.w > 0.0005, ox.isFinite, oy.isFinite else { continue }
                func window(_ p: SIMD2<Float>) -> SIMD2<Float> {
                    let q = SIMD2(ox + p.x, oy + p.y)
                    guard let (sin, cos, pivot) = turnSC else { return q }
                    return ShapeGradientPaint.rotPx(q, pivot, sin, cos)
                }
                func vertex(_ p: Vec2) -> SIMD2<Float> { window(SIMD2(p.x, p.y)) }
                if localOpacity >= 1, col.w >= 1, activeFade == .zero,
                   let shiftable = op.opaqueDashes(scale: strokeScale, k: SIMD2(sx, sy), quantize: quantize,
                       segment: { a, b, _, round in
                           instances.append(segment(window(a), window(b), halfWidth: hw, pad: pad, round: round, fill: col))
                           marks.append(0)
                       }, corner: { mesh in
                           ShapeSolidPaint.push(mesh.vertices, mesh.triangles, at: vertex, fill: col,
                                                clip: activeClip, fade: activeFade, instances: &instances, marks: &marks)
                       }) {
                    if !shiftable {
                        unshiftable = true
                        opUnquantized = true
                    }
                    continue
                }
                if let (mesh, ink) = op.strokeMesh(scale: strokeScale, color: col, k: SIMD2(sx, sy),
                                                  quantize: quantize, cache: strokeMeshCache) {
                    unshiftable = true
                    opUnquantized = true
                    ShapeSolidPaint.push(mesh.vertices, mesh.triangles, at: vertex, fill: ink,
                                         clip: activeClip, fade: activeFade, instances: &instances, marks: &marks)
                    continue
                }
                guard let cap = op.strokeCap else { continue }
                if !unshiftable, !padOnGrid(rawPad) || !points.allSatisfy(pointOnGrid) { unshiftable = true }
                let segCount = closed ? points.count : (points.count - 1)
                let first = shapeAt(points[0])
                var previous = first
                for end in 1...segCount {
                    let va = previous
                    let vb = end == points.count ? first : shapeAt(points[end])
                    previous = vb
                    instances.append(segment(va, vb, halfWidth: hw, pad: pad, round: cap == .round, fill: col))
                    marks.append(0)
                }
            case let .fill(points, color):
                let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                guard col.w > 0.0005 else { continue }
                if !unshiftable, !points.allSatisfy(pointOnGrid) { unshiftable = true }
                ShapeSolidPaint.push(points, Shape.triangulate(points), at: shapeAt, fill: col,
                                     clip: activeClip, fade: activeFade, instances: &instances, marks: &marks)
            case let .fillCompound(contours, rule, color):
                let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                guard col.w > 0.0005 else { continue }
                let (verts, tris) = Shape.triangulateCompound(contours, rule: rule)
                if !unshiftable, !verts.allSatisfy(pointOnGrid) { unshiftable = true }
                ShapeSolidPaint.push(verts, tris, at: shapeAt, fill: col,
                                     clip: activeClip, fade: activeFade, instances: &instances, marks: &marks)
            case .fillArea, .fillDiagram:
                if case let .fillDiagram(spec, offset, ink, limit) = op {
                    guard offset.x.isFinite, offset.y.isFinite, ox.isFinite, oy.isFinite,
                          sx.isFinite, sy.isFinite else { continue }
                    let color = applyPressColor(pressTint.color, to: ink, frac: pressTint.frac)
                    let fill = premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend)
                    guard fill.w > 0.0005 else { continue }
                    let transform = DiagramPathTransform.fromScaleAndTurn(Vec2(sx, sy), rotated: directTurn != nil)
                    if allowDiagramOutlines, textSystem.outlineRendererSupport?(false).outlines != false {
                        let resolution = textSystem.glyphAtlas.withOutlineStore {
                            $0.resolveDiagramPath(spec, transform: transform, budget: limit ?? .default)
                        }
                        if case .analytic(let resolved) = resolution {
                            let pen = Vec2(ox + offset.x * resolved.scale, oy + offset.y * resolved.scale)
                            let (outline, rect) = resolved.outlineAndRect(origin: pen)
                            guard pen.x.isFinite, pen.y.isFinite, rect.x.isFinite, rect.y.isFinite,
                                  rect.z.isFinite, rect.w.isFinite else { continue }
                            instances.append(RenderInstance(
                                rect: rect, radii: SIMD4(pen.x, pen.y, outline.scale, outline.zoom),
                                fill: fill, border: SIMD4(Float(outline.record), 0, 0, 0),
                                params: SIMD4(0, KIND_GLYPH, 0, 1), uv: .zero, clip: activeClip, fade: activeFade
                            ))
                            marks.append(0)
                            usedOutlines = true
                            unshiftable = true
                            continue
                        }
                    }
                }
                guard let (verts, tris, color) = op.triangulatedArea() else { continue }
                if !unshiftable, !verts.allSatisfy(pointOnGrid) { unshiftable = true }
                let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                guard col.w > 0.0005 else { continue }
                ShapeSolidPaint.push(verts, tris, at: shapeAt, fill: col,
                                     clip: activeClip, fade: activeFade, instances: &instances, marks: &marks)
            case let .rect(r, radii, color):
                guard r.count >= 4, r[2] > 0, r[3] > 0 else { continue }
                let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                guard col.w > 0.0005 else { continue }
                if !canShiftRect(r) { unshiftable = true }
                let r4 = SIMD4<Float>(
                    (radii.count > 0 ? radii[0] : 0) * swScale,
                    (radii.count > 1 ? radii[1] : 0) * swScale,
                    (radii.count > 2 ? radii[2] : 0) * swScale,
                    (radii.count > 3 ? radii[3] : 0) * swScale
                )
                if directTurn != nil {
                    // A turned rect flattens to its rounded polygon (`push_shape` `Op::Rect` arm).
                    let pts = Shape.roundedRectPoints(r, radii: radii)
                    ShapeSolidPaint.push(pts, Shape.triangulate(pts), at: shapeAt, fill: col,
                                         clip: activeClip, fade: activeFade, instances: &instances, marks: &marks)
                    continue
                }
                guard let emittedRect = rectEdgesPx(r) else { continue }
                instances.append(RenderInstance(
                    rect: emittedRect,
                    radii: r4,
                    fill: col,
                    border: .zero,
                    params: SIMD4<Float>(0, KIND_RECT, 0, 1.0),
                    uv: .zero,
                    clip: activeClip,
                    fade: activeFade
                ))
                marks.append(0)
            case .fillGradient, .fillCompoundGradient, .fillAreaGradient, .rectGradient:
                continue // painted by `ShapeGradientPaint.pushProduction` above
            case let .tris(points, colors):
                if !unshiftable, !points.allSatisfy(pointOnGrid) { unshiftable = true }
                let palette = colors.map {
                    premulSIMD4(applyPressColor(pressTint.color, to: $0, frac: pressTint.frac),
                                opacity: localOpacity, srgb: srgbBlend)
                }
                ShapeSolidPaint.ready(points, palette: palette, at: shapeAt) { a, b, c, mask, color in
                    instances.append(ShapeGradientPaint.triangleInstance(
                        a, b, c, aa: mask, fill: color, clip: activeClip, fade: activeFade))
                    marks.append(0)
                }
            }
        }
        return ShapeEmitFlags(usedOutlines: usedOutlines, unquantizedTri: unquantized, unshiftable: unshiftable)
    }
}
