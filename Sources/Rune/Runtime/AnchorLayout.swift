import Foundation
import RuneMotion

/// One edge-fade clip scope (`clipFade`, `clipFadeLinear`, or `scrollEdgeFade`).
/// Positive `widths` use smoothstep (`partial`); negative `widths` use linear (`partialLinear`).
struct EdgeFadeSpec: Equatable {
    var rect: MotionRect
    var widths: SIMD4<Float>
    var strengths: SIMD4<Float>
    /// Precomputed `(offsetLeft, offsetTop, offsetRight, offsetBottom)` from `ScrollEdgeMath.edgeRamp`.
    /// When set, `widths` holds the signed effective ramp widths directly.
    var packedOffsets: SIMD4<Float>? = nil
    /// Enclosing scroll path if emitted by `.scrollFade` (used to interact with `sticky*` / `belowSticky`).
    var scrollPath: String? = nil
    var belowSticky: Bool = false
    var growthRow: NodeId? = nil
    var authoredFade: SIMD4<Float>? = nil
    var movementOwner: NodeId? = nil
}

/// Re-solves `LayoutEngine` once when any `.anchoredFit(...)` overlay fits on neither side
/// of its anchor and must be bounded to the larger side's available room (`anchor.rs:120-148`),
/// and provides zoomed anchor attachment + multi-edge scroll fade helpers.
enum AnchorLayoutHelper {
    struct PlacedAnchor {
        var key: String
        var indexPath: [Int]
        var zoomedTarget: MotionRect
        var scale: Float
    }

    struct AncestorScaleStep {
        var rect: MotionRect
        var scale: Float
        var origin: Vec2
        var resetsAncestors: Bool
    }

    /// Computes where a layout rect `t` draws after composing ancestor `.scale` pivots (`anchor.rs:186-212`).
    static func zoomedRect(_ t: MotionRect, chain: [AncestorScaleStep]) -> MotionRect {
        var k: Float = 1.0
        var from = Vec2.zero
        var to = Vec2.zero
        for step in chain {
            if step.resetsAncestors {
                k = 1.0
                from = .zero
                to = .zero
            }
            if abs(step.scale - 1.0) <= 1e-5 { continue }
            let pivot = Vec2(
                step.rect.x + step.origin.x * step.rect.width,
                step.rect.y + step.origin.y * step.rect.height
            )
            to = Vec2(to.x + (pivot.x - from.x) * k, to.y + (pivot.y - from.y) * k)
            from = pivot
            k *= step.scale
        }
        return MotionRect(
            left: to.x + (t.left - from.x) * k,
            top: to.y + (t.top - from.y) * k,
            right: to.x + (t.right - from.x) * k,
            bottom: to.y + (t.bottom - from.y) * k
        )
    }

    /// The point on drawn box `d = [x0, y0, x1, y1]` facing its anchor `t` (`anchor.rs:219-233`).
    static func attachPoint(_ anchor: Anchor, trigger t: [Float], box d: [Float]) -> Vec2 {
        func along(_ lo: Float, _ hi: Float) -> Float {
            switch anchor.align {
            case .start: return lo
            case .center: return (lo + hi) * 0.5
            case .end: return hi
            }
        }
        func facing(_ lo: Float, _ hi: Float, _ tLo: Float, _ tHi: Float) -> Float {
            (lo + hi > tLo + tHi) ? lo : hi
        }
        switch anchor.side {
        case .top, .bottom:
            return Vec2(along(d[0], d[2]), facing(d[1], d[3], t[1], t[3]))
        case .left, .right:
            return Vec2(facing(d[0], d[2], t[0], t[2]), along(d[1], d[3]))
        }
    }

    /// Intersects boundary rect `[x0, y0, x1, y1]` with the window viewport (`anchor.rs::intersect_window`).
    static func intersectWindow(_ b: [Float], viewport: Vec2) -> [Float] {
        let x0 = b[0].clamped(to: 0...max(0, viewport.x))
        let y0 = b[1].clamped(to: 0...max(0, viewport.y))
        let x1 = b[2].clamped(to: x0...max(x0, viewport.x))
        let y1 = b[3].clamped(to: y0...max(y0, viewport.y))
        return [x0, y0, x1, y1]
    }

    /// Places an anchored overlay of `size` next to `trigger = [x0, y0, x1, y1]` inside `bounds = [x0, y0, x1, y1]`,
    /// returning `(x, y, resolvedSide, resolvedAlign)` (`crates/rune/src/runtime/anchor.rs::anchor_position`).
    static func anchorPositionInBounds(
        _ a: Anchor,
        trigger t: [Float],
        size: (Float, Float),
        bounds: [Float]
    ) -> (x: Float, y: Float, side: Side, align: Align) {
        if a.backdrop { return (bounds[0], bounds[1], a.side, a.align) }
        let (w, h) = size
        let margin = a.effectiveMargin
        let mx = min(margin, max(0, bounds[2] - bounds[0]) * 0.5)
        let my = min(margin, max(0, bounds[3] - bounds[1]) * 0.5)
        let leftMin = bounds[0] + mx
        let topMin = bounds[1] + my
        let rightMax = bounds[2] - mx
        let bottomMax = bounds[3] - my
        func along(_ lo: Float, _ hi: Float, _ len: Float) -> Float {
            switch a.align {
            case .start: return lo
            case .center: return (lo + hi - len) * 0.5
            case .end: return hi - len
            }
        }
        var side = a.side
        var align = a.align
        var x: Float
        var y: Float
        switch a.side {
        case .top:
            x = along(t[0], t[2], w)
            y = t[1] - h - a.gap
        case .bottom:
            x = along(t[0], t[2], w)
            y = t[3] + a.gap
        case .left:
            x = t[0] - w - a.gap
            y = along(t[1], t[3], h)
        case .right:
            x = t[2] + a.gap
            y = along(t[1], t[3], h)
        }
        // Flip side when the other side fits.
        switch a.side {
        case .bottom where y + h > bottomMax && t[1] - h - a.gap >= topMin:
            y = t[1] - h - a.gap
            side = .top
        case .top where y < topMin && t[3] + a.gap + h <= bottomMax:
            y = t[3] + a.gap
            side = .bottom
        case .right where x + w > rightMax && t[0] - w - a.gap >= leftMin:
            x = t[0] - w - a.gap
            side = .left
        case .left where x < leftMin && t[2] + a.gap + w <= rightMax:
            x = t[2] + a.gap
            side = .right
        default:
            break
        }
        // Flip alignment when it overflows and the other end fits, then clamp along cross axis.
        let vertical = (a.side == .top || a.side == .bottom)
        if vertical {
            switch a.align {
            case .end where x < leftMin && t[0] + w <= rightMax:
                x = t[0]
                align = .start
            case .start where x + w > rightMax && t[2] - w >= leftMin:
                x = t[2] - w
                align = .end
            default:
                break
            }
            let maxX = max(leftMin, rightMax - w)
            x = x.clamped(to: leftMin...maxX)
            y = max(y, topMin)
        } else {
            switch a.align {
            case .end where y < topMin && t[1] + h <= bottomMax:
                y = t[1]
                align = .start
            case .start where y + h > bottomMax && t[3] - h >= topMin:
                y = t[3] - h
                align = .end
            default:
                break
            }
            let maxY = max(topMin, bottomMax - h)
            y = y.clamped(to: topMin...maxY)
            x = max(x, leftMin)
        }
        if a.round {
            return (floorf(x + 0.5), floorf(y + 0.5), side, align)
        }
        return (x, y, side, align)
    }

    /// Main-axis fit bound for `.anchoredFit` inside `bounds` (`anchor.rs::fit_bound`).
    static func fitBoundInBounds(_ a: Anchor, trigger t: [Float], length len: Float, bounds: [Float]) -> Float? {
        let margin = a.effectiveMargin
        let before: Float
        let after: Float
        switch a.side {
        case .top, .bottom:
            before = t[1] - a.gap - (bounds[1] + margin)
            after = bounds[3] - margin - (t[3] + a.gap)
        case .left, .right:
            before = t[0] - a.gap - (bounds[0] + margin)
            after = bounds[2] - margin - (t[2] + a.gap)
        }
        let (own, other) = (a.side == .top || a.side == .left) ? (before, after) : (after, before)
        if len <= own || len <= other { return nil }
        return max(0, floorf(max(own, other) - 0.5))
    }

    /// Cross-axis fit bound for `.anchoredFit` submenus inside `bounds` (`00af793d2`).
    static func crossFitBoundInBounds(_ a: Anchor, length len: Float, bounds: [Float]) -> Float? {
        let margin = a.effectiveMargin
        let room: Float
        switch a.side {
        case .top, .bottom:
            room = (bounds[2] - bounds[0]) - 2 * margin
        case .left, .right:
            room = (bounds[3] - bounds[1]) - 2 * margin
        }
        guard len > max(0, room) else { return nil }
        return max(0, floorf(room))
    }

    /// Computes unscaled layout origin `(unx, uny)`, zoomed target size/position `(ax, ay)`,
    /// scale factor `zoom`, normalized attach pivot, and resolved `(side, align)` (`anchor.rs:240-273`).
    static func zoomedPlacement(
        anchor: Anchor,
        triggerZoomed: MotionRect,
        anchorScale: Float,
        localSize: Vec2,
        overlayOwnScale: Vec2,
        hasScaleTrack: Bool = false,
        viewport: Vec2,
        windowBounds: SIMD4<Float>? = nil,
        boundaryRect: MotionRect? = nil
    ) -> (unscaledOrigin: Vec2, zoom: Float, attachNorm: Vec2, side: Side, align: Align) {
        let zoom = (!anchor.unscaled && !hasScaleTrack && overlayOwnScale == Vec2(1, 1)) ? max(0.001, anchorScale) : 1.0
        var zoomedAnchor = anchor
        zoomedAnchor.gap = anchor.gap * zoom
        let w = localSize.x * zoom
        let h = localSize.y * zoom
        let trigger = [triggerZoomed.left, triggerZoomed.top, triggerZoomed.right, triggerZoomed.bottom]
        let bounds = overlayBounds(anchor, viewport: viewport, windowBounds: windowBounds, boundary: boundaryRect)
        let placed = anchorPositionInBounds(zoomedAnchor, trigger: trigger, size: (w, h), bounds: bounds)
        let ax = placed.x
        let ay = placed.y
        if abs(zoom - 1.0) <= 1e-5 {
            return (Vec2(ax, ay), 1.0, Vec2(0.5, 0.5), placed.side, placed.align)
        }
        let pivot = attachPoint(zoomedAnchor, trigger: trigger, box: [ax, ay, ax + w, ay + h])
        let unx = pivot.x + (ax - pivot.x) / zoom
        let uny = pivot.y + (ay - pivot.y) / zoom
        let normX = w > 1e-4 ? (pivot.x - ax) / w : 0.5
        let normY = h > 1e-4 ? (pivot.y - ay) / h : 0.5
        return (Vec2(unx, uny), zoom, Vec2(normX, normY), placed.side, placed.align)
    }

    static func collectFitBounds<State>(
        rootEl: El<State>,
        solved: LayoutEngine.ResultNode,
        viewport: Vec2,
        windowBounds: SIMD4<Float>? = nil
    ) -> [([Int], Bool, Float)] {
        var boundsToApply: [([Int], Bool, Float)] = [] // (indexPath, vertical, bound)
        var earlier: [PlacedAnchor] = []
        var missing: Set<String> = []
        var forward: [String: [PlacedAnchor]] = [:]

        func placed(_ key: String, for owner: [Int]) -> PlacedAnchor? {
            if let node = earlier.first(where: { matchesAuthoredKey($0.key, key) }) { return node }
            // A previously scanned descendant can share the label, but
            // cannot constrain its own overlay during the fit pass.
            missing.insert(key)
            return forward[key]?.first {
                !$0.indexPath.starts(with: owner) && matchesAuthoredKey($0.key, key)
            }
        }

        func scan(
            el: El<State>,
            solvedNode: LayoutEngine.ResultNode,
            parentOrigin: Vec2,
            parentScale: Float,
            scaleChain: [AncestorScaleStep],
            indexPath: [Int]
        ) {
            guard !el.layout.displayNone else { return }
            let local = solvedNode.layout.localRect
            var worldX = parentOrigin.x + local.x
            var worldY = parentOrigin.y + local.y
            var anchorScale: Float = 1.0

            if let a = el.anchor,
               let anchorNode = placed(a.key, for: indexPath) {
                let boundaryRect: MotionRect? = a.boundaryKey.flatMap { bKey in
                    placed(bKey, for: indexPath)?.zoomedTarget
                }
                let placement = zoomedPlacement(
                    anchor: a,
                    triggerZoomed: anchorNode.zoomedTarget,
                    anchorScale: anchorNode.scale,
                    localSize: Vec2(local.width, local.height),
                    overlayOwnScale: el.scale,
                    viewport: viewport,
                    windowBounds: windowBounds,
                    boundaryRect: boundaryRect
                )
                worldX = placement.unscaledOrigin.x
                worldY = placement.unscaledOrigin.y
                anchorScale = placement.zoom
                if a.fit {
                    let zoom = placement.zoom
                    var zoomedAnchor = a
                    zoomedAnchor.gap = a.gap * zoom
                    let zt = anchorNode.zoomedTarget
                    let trigger = [zt.left, zt.top, zt.right, zt.bottom]
                    let bounds = overlayBounds(a, viewport: viewport, windowBounds: windowBounds, boundary: boundaryRect)
                    let vertical = (a.side == .top || a.side == .bottom)
                    let len = vertical ? local.height : local.width
                    if let bound = fitBoundInBounds(zoomedAnchor, trigger: trigger, length: len * zoom, bounds: bounds) {
                        boundsToApply.append((indexPath, vertical, bound / zoom))
                    }
                    let crossLen = vertical ? local.width : local.height
                    if let crossBound = crossFitBoundInBounds(zoomedAnchor, length: crossLen * zoom, bounds: bounds) {
                        boundsToApply.append((indexPath, !vertical, crossBound / zoom))
                    }
                }
            }

            let ownZoom = (el.anchor == nil ? parentScale : anchorScale) * el.scale.x
            let rect = MotionRect.fromXYWH(worldX, worldY, local.width, local.height)
            if let key = el.keyId {
                earlier.append(PlacedAnchor(key: key, indexPath: indexPath,
                    zoomedTarget: zoomedRect(rect, chain: scaleChain), scale: ownZoom))
            }

            let step = AncestorScaleStep(
                rect: rect,
                scale: (el.anchor != nil) ? ownZoom : el.scale.x,
                origin: (el.anchor != nil) ? .zero : el.origin,
                resetsAncestors: el.anchor != nil
            )
            let nextChain = scaleChain + [step]
            let count = min(el.children.count, solvedNode.children.count)
            for i in 0..<count {
                scan(
                    el: el.children[i],
                    solvedNode: solvedNode.children[i],
                    parentOrigin: Vec2(worldX, worldY),
                    parentScale: ownZoom,
                    scaleChain: nextChain,
                    indexPath: indexPath + [i]
                )
            }
        }

        scan(el: rootEl, solvedNode: solved, parentOrigin: .zero, parentScale: 1.0, scaleChain: [], indexPath: [])
        if !missing.isEmpty {
            for item in earlier where missing.contains(item.key) {
                forward[item.key, default: []].append(item)
            }
            earlier.removeAll(keepingCapacity: true)
            boundsToApply.removeAll(keepingCapacity: true)
            scan(el: rootEl, solvedNode: solved, parentOrigin: .zero, parentScale: 1.0, scaleChain: [], indexPath: [])
        }
        return boundsToApply
    }

    static func fitIfNeeded<State>(
        rootEl: El<State>,
        rootInput: inout LayoutInputNode,
        solved: inout LayoutEngine.ResultNode,
        viewport: Vec2
    ) {
        let boundsToApply = collectFitBounds(rootEl: rootEl, solved: solved, viewport: viewport)
        guard !boundsToApply.isEmpty else { return }

        func mutateInput(_ node: inout LayoutInputNode, path: ArraySlice<Int>, vertical: Bool, maxLen: Float) {
            if let first = path.first {
                guard first < node.children.count else { return }
                mutateInput(&node.children[first], path: path.dropFirst(), vertical: vertical, maxLen: maxLen)
            } else {
                if vertical {
                    node.style.maxHeight = .points(maxLen)
                    if case .points(let minimum) = node.style.minHeight, minimum > maxLen {
                        node.style.minHeight = .points(maxLen)
                    }
                } else {
                    node.style.maxWidth = .points(maxLen)
                    if case .points(let minimum) = node.style.minWidth, minimum > maxLen {
                        node.style.minWidth = .points(maxLen)
                    }
                }
            }
        }

        for (idxPath, vertical, bound) in boundsToApply {
            mutateInput(&rootInput, path: idxPath[...], vertical: vertical, maxLen: bound)
        }
        solved = LayoutEngine.compute(root: rootInput, viewport: viewport)
    }

    /// Computes paint-time inherited transform for an anchored overlay from its anchor's currently drawn rect
    /// and ancestor zoom (`src/runtime/anchor.rs:240-269`).
    static func anchoredPaintTransform(
        anchor: Anchor,
        baseRect: MotionRect,
        ownElScale: Vec2,
        hasScaleTrack: Bool = false,
        anchorDrawnRect: MotionRect,
        anchorInheritedZoom: Float,
        viewport: Vec2,
        windowBounds: SIMD4<Float>? = nil,
        boundaryRect: MotionRect? = nil
    ) -> PresentedTransform {
        let k = (!anchor.unscaled && !hasScaleTrack && ownElScale == Vec2(1, 1)) ? max(0.001, anchorInheritedZoom) : 1.0
        let zoomedAnchor: Anchor
        if abs(k - 1.0) <= 1e-5 {
            zoomedAnchor = anchor
        } else {
            var za = anchor
            za.gap = anchor.gap * k
            zoomedAnchor = za
        }
        let w = baseRect.width * ownElScale.x * k
        let h = baseRect.height * ownElScale.y * k
        let trigger = [anchorDrawnRect.left, anchorDrawnRect.top, anchorDrawnRect.right, anchorDrawnRect.bottom]
        let bounds = overlayBounds(anchor, viewport: viewport, windowBounds: windowBounds, boundary: boundaryRect)
        let placed = anchorPositionInBounds(zoomedAnchor, trigger: trigger, size: (w, h), bounds: bounds)
        let ax = placed.x
        let ay = placed.y
        let pivot = attachPoint(zoomedAnchor, trigger: trigger, box: [ax, ay, ax + w, ay + h])
        if abs(k - 1.0) <= 1e-5 {
            return PresentedTransform(
                dx: ax - baseRect.x,
                dy: ay - baseRect.y,
                anchor: .zero,
                anchorTo: .zero,
                scale: Vec2(1, 1)
            )
        }
        let dx = pivot.x + (ax - pivot.x) / k - baseRect.x
        let dy = pivot.y + (ay - pivot.y) / k - baseRect.y
        return PresentedTransform(
            dx: dx,
            dy: dy,
            anchor: pivot,
            anchorTo: pivot,
            scale: Vec2(k, k)
        )
    }

    /// Upstream `partial(width, strength)` (`scroll/edge.rs:11-18`).
    static func partialEdge(width: Float, strength: Float) -> (width: Float, offset: Float) {
        if strength <= 0 || width <= 0 { return (0, 0) }
        if strength >= 1 { return (width, 0) }
        let clampedS = (2.0 * strength - 1.0).clamped(to: -1.0...1.0)
        let offset = (0.5 - sinf(asinf(clampedS) / 3.0)).clamped(to: 0.0...0.995)
        return (width / (1.0 - offset), offset)
    }

    /// Upstream `partial_linear(width, strength)` (`scroll/edge.rs:116-121`).
    static func partialLinearEdge(width: Float, strength: Float) -> (width: Float, offset: Float) {
        if strength <= 0 || width <= 0 { return (0, 0) }
        if strength >= 1 { return (width, 0) }
        let offset = min(0.995, 1.0 - strength)
        return (width / (1.0 - offset), offset)
    }

    /// Returns ALL matching edge fade vectors/origins for `specs` touching `primRectPx`
    /// (`scroll/edge.rs:37-59, 102-121`).
    static func edgeFadeEdges(
        specs: [EdgeFadeSpec],
        primRectPx: SIMD4<Float>,
        pxScale: Float
    ) -> [(fade: SIMD4<Float>, origin: SIMD2<Float>)] {
        guard !specs.isEmpty else { return [] }
        let primTop = primRectPx.y
        let primBot = primRectPx.y + primRectPx.w
        let primLeft = primRectPx.x
        let primRight = primRectPx.x + primRectPx.z

        var out: [(fade: SIMD4<Float>, origin: SIMD2<Float>)] = []
        for spec in specs {
            let clipTopPx = spec.rect.top * pxScale
            let clipBotPx = spec.rect.bottom * pxScale
            let clipLeftPx = spec.rect.left * pxScale
            let clipRightPx = spec.rect.right * pxScale

            func appendEdge(rawWidth: Float, strength: Float, preOffset: Float?, touches: Bool, dir: SIMD2<Float>, baseOrigin: SIMD2<Float>) {
                guard touches, abs(rawWidth) > 0.05 else { return }
                let widthPx = abs(rawWidth) * pxScale
                let (effW, offset): (Float, Float)
                if let preOffset {
                    (effW, offset) = (widthPx, preOffset)
                } else {
                    guard strength > 0, abs(rawWidth) > 0.5 else { return }
                    (effW, offset) = (rawWidth < 0)
                        ? partialLinearEdge(width: widthPx, strength: strength)
                        : partialEdge(width: widthPx, strength: strength)
                }
                guard effW > 0 else { return }
                let shiftedOrigin = baseOrigin - dir * (offset * effW)
                out.append((
                    fade: SIMD4<Float>(dir.x, dir.y, 1.0 / max(1, effW), 0.0),
                    origin: shiftedOrigin
                ))
            }

            // widths = [left, top, right, bottom]; strengths = [left, top, right, bottom]
            let po = spec.packedOffsets
            appendEdge(
                rawWidth: spec.widths.y,
                strength: spec.strengths.y,
                preOffset: po?.y,
                touches: primTop < clipTopPx + abs(spec.widths.y) * pxScale,
                dir: SIMD2<Float>(0, 1),
                baseOrigin: SIMD2<Float>(0, clipTopPx)
            )
            appendEdge(
                rawWidth: spec.widths.w,
                strength: spec.strengths.w,
                preOffset: po?.w,
                touches: primBot > clipBotPx - abs(spec.widths.w) * pxScale,
                dir: SIMD2<Float>(0, -1),
                baseOrigin: SIMD2<Float>(0, clipBotPx)
            )
            appendEdge(
                rawWidth: spec.widths.x,
                strength: spec.strengths.x,
                preOffset: po?.x,
                touches: primLeft < clipLeftPx + abs(spec.widths.x) * pxScale,
                dir: SIMD2<Float>(1, 0),
                baseOrigin: SIMD2<Float>(clipLeftPx, 0)
            )
            appendEdge(
                rawWidth: spec.widths.z,
                strength: spec.strengths.z,
                preOffset: po?.z,
                touches: primRight > clipRightPx - abs(spec.widths.z) * pxScale,
                dir: SIMD2<Float>(-1, 0),
                baseOrigin: SIMD2<Float>(clipRightPx, 0)
            )
        }
        return out
    }
}
