import RuneMotion
import RuneRef

/// Lifted matches retain a logical screen clip across backing-scale changes.
/// An infinite edge is kept as the renderer sentinel, never divided by scale.
enum MatchedFlightClip {
    typealias Edges = SIMD4<Float>

    private static func converting(_ clip: Edges, by factor: Float) -> Edges {
        var result = clip * factor
        for edge in 0...3 where edge < 2 ? clip[edge] <= -500_000 : clip[edge] >= 500_000 {
            result[edge] = NO_CLIP[edge]
        }
        return result
    }

    static func points(_ pixels: Edges, scale: Float) -> Edges {
        converting(pixels, by: 1 / max(scale, 0.001))
    }

    static func pixels(_ points: Edges, scale: Float) -> Edges {
        converting(points, by: scale)
    }

    static func edges(_ rect: MotionRect?) -> Edges {
        guard let rect else { return NO_CLIP }
        return Edges(rect.left, rect.top, rect.right, rect.bottom)
    }

    static func rect(_ edges: Edges) -> MotionRect {
        MotionRect(left: edges.x, top: edges.y, right: edges.z, bottom: edges.w)
    }

    private static func fraction(_ value: Float) -> Float {
        value.isFinite ? min(1, max(0, value)) : 1
    }

    /// Interpolate only edges that can reach the viewport. Identical panes
    /// keep exact edges, including the no-clip sentinel on one axis.
    static func blend(from: Edges, to: Edges, travel: Vec2, viewport: Vec2) -> Edges {
        guard from != to, viewport.x > 0, viewport.y > 0 else { return to }
        var result = to
        for edge in 0...3 {
            let axis = edge % 2
            let limit = axis == 0 ? viewport.x : viewport.y
            let a = from[edge], b = to[edge], t = fraction(axis == 0 ? travel.x : travel.y)
            if t >= 1 || (edge < 2 ? a <= 0 && b <= 0 : a >= limit && b >= limit) { continue }
            let x = min(limit, max(0, a))
            let y = min(limit, max(0, b))
            result[edge] = x + (y - x) * t
        }
        return result
    }

    /// Unchanged edges keep the scroll ramp exactly. On other edges the
    /// ramp deepens with travel, preserving linear and authored-stop tags.
    static func apply(
        from: Edges, destination: Edges, scale: Float, travel: Vec2, viewport: Vec2,
        width: inout Edges, origin: inout Edges
    ) -> Edges {
        let dest = points(destination, scale: scale)
        let drawn = blend(from: from, to: dest, travel: travel, viewport: viewport)
        guard drawn != dest else { return destination }
        let clip = pixels(drawn, scale: scale)
        for edge in 0...3 where width[edge] != 0 && abs(clip[edge] - destination[edge]) > 0.5 {
            let t = fraction(edge % 2 == 0 ? travel.x : travel.y)
            let w = width[edge]
            if w > STOP_FADE_BIAS {
                let scaled = (w - STOP_FADE_BIAS) * t
                width[edge] = scaled > 0 ? STOP_FADE_BIAS + scaled : 0
            } else {
                width[edge] = w * t
            }
            origin[edge] = clip[edge] + (origin[edge] - destination[edge]) * t
        }
        return clip
    }
}

extension MatchedFlightClip {
    /// Last painted geometry in logical points. Source and destination can
    /// belong to different scale factors or to different scroll containers.
    struct Seen: Equatable, Sendable {
        var clip: Edges = NO_CLIP
        var width: Edges = .zero
        var origin: Edges = NO_CLIP
        var stops: SIMD2<Float>?

        var usesStops: Bool {
            width.x > STOP_FADE_BIAS || width.y > STOP_FADE_BIAS ||
            width.z > STOP_FADE_BIAS || width.w > STOP_FADE_BIAS
        }

        static func points(clip: Edges, width: Edges, origin: Edges,
                           scale: Float, stops: SIMD2<Float>?, turned: Bool = false) -> Seen {
            var value = Seen(clip: MatchedFlightClip.points(clip, scale: scale))
            guard !turned else { return value }
            let inverse = 1 / max(scale, 0.001)
            for edge in 0..<4 {
                value.width[edge] = tagged(width[edge], extent(width[edge]) * inverse)
            }
            value.origin = MatchedFlightClip.points(origin, scale: scale)
            if value.usesStops { value.stops = stops }
            return value
        }
    }

    @inline(__always) private static func extent(_ width: Float) -> Float {
        width > STOP_FADE_BIAS ? width - STOP_FADE_BIAS : abs(width)
    }

    @inline(__always) private static func tagged(_ template: Float, _ width: Float) -> Float {
        guard width > 0, width.isFinite else { return 0 }
        let amount = min(width, 65504)
        if template > STOP_FADE_BIAS {
            let biased = amount + STOP_FADE_BIAS
            return biased > STOP_FADE_BIAS ? biased : amount
        }
        return template < 0 ? -amount : amount
    }

    static func blend(from: Seen, to dest: Seen, travel: Vec2, viewport: Vec2) -> Seen {
        guard from != dest, viewport.x > 0, viewport.y > 0 else { return dest }
        var result = dest
        let tx = fraction(travel.x), ty = fraction(travel.y)
        for edge in 0..<4 {
            let horizontal = edge.isMultiple(of: 2)
            let t = horizontal ? tx : ty
            guard t < 1 else { continue }
            let limit = horizontal ? viewport.x : viewport.y
            let a = from.clip[edge], b = dest.clip[edge]
            let source = extent(from.width[edge]), target = extent(dest.width[edge])
            let hasSource = source > 0 && source.isFinite, hasTarget = target > 0 && target.isFinite
            let start = min(max(0, a), limit), finish = min(max(0, b), limit)
            if hasSource || hasTarget {
                if a == b && from.width[edge] == dest.width[edge] && from.origin[edge] == dest.origin[edge] {
                    continue
                }
                let x: Float = hasSource ? source : 0
                let y: Float = hasTarget ? target : 0
                result.width[edge] = tagged(hasTarget ? dest.width[edge] : from.width[edge], x + (y - x) * t)
                if extent(result.width[edge]) > 0 {
                    let p = hasSource && abs(from.origin[edge]) < 500_000 ? from.origin[edge] : start
                    let q = hasTarget && abs(dest.origin[edge]) < 500_000 ? dest.origin[edge] : finish
                    result.origin[edge] = p + (q - p) * t
                } else {
                    result.origin[edge] = NO_CLIP[edge]
                }
            }
            // A fade needs its viewport edge even when the geometric clip
            // would otherwise be redundant at that edge of the window.
            if extent(result.width[edge]) <= 0 &&
                (edge < 2 ? a <= 0 && b <= 0 : a >= limit && b >= limit) { continue }
            result.clip[edge] = start + (finish - start) * t
        }
        result.stops = result.usesStops ? (dest.usesStops ? dest.stops : from.stops) : nil
        return result
    }

    /// Return the exact visible origin and curve for a subsequent rematch.
    /// Untouched components keep the original device-pixel bits, even at
    /// scales where converting to logical points and back would lose a ULP.
    @discardableResult
    static func apply(from: Seen, travel: Vec2, viewport: Vec2, scale: Float,
                      clip: inout Edges, width: inout Edges, origin: inout Edges,
                      stops: SIMD2<Float>?) -> Seen {
        let dest = Seen.points(clip: clip, width: width, origin: origin, scale: scale, stops: stops)
        let result = blend(from: from, to: dest, travel: travel, viewport: viewport)
        guard result != dest else { return dest }
        let px = pixels(result.clip, scale: scale), base = pixels(result.origin, scale: scale)
        for edge in 0..<4 {
            if result.clip[edge] != dest.clip[edge] { clip[edge] = px[edge] }
            if result.width[edge] != dest.width[edge] {
                width[edge] = tagged(result.width[edge], extent(result.width[edge]) * scale)
            }
            if result.origin[edge] != dest.origin[edge] { origin[edge] = base[edge] }
        }
        return result
    }
}

extension Runtime {
    /// In the reference pass the parent edge descriptions live on the
    /// mounted nodes. Rebuild the same inherited logical state that native
    /// paint keeps in device pixels.
    func referenceMatchedClip(_ specs: [EdgeFadeSpec], edges: SIMD4<Float>, turned: Bool = false) -> MatchedFlightClip.Seen {
        var result = MatchedFlightClip.Seen(clip: edges)
        guard !turned else { return result }
        for spec in specs where spec.movementOwner.map(clipFadeActive) ?? true {
            let offsets = spec.packedOffsets ?? .zero
            var widths = spec.widths
            let rect = MatchedFlightClip.edges(spec.rect)
            var origins = rect
            var style: ScrollFadeStyle?
            var end: ScrollFadeStyle?
            if let path = spec.scrollPath, let index = nodeByPath[path], flatNodes.indices.contains(index) {
                let el = flatNodes[index].el
                style = el.scrollFadeStyle
                end = el.scrollFadeStyle.edge(width: el.scrollEdgeFadeWidth, end: true).0
            }
            for edge in 0..<4 where widths[edge] != 0 {
                origins[edge] += (edge < 2 ? -1 : 1) * abs(widths[edge]) * offsets[edge]
                if let stops = (edge < 2 ? style : end)?.stops, !stops.isEmpty {
                    widths[edge] = STOP_FADE_BIAS + abs(widths[edge])
                    if result.stops == nil { result.stops = packFadeStops(stops) }
                }
            }
            inheritFade(width: &result.width, origin: &result.origin, clip: edges, rect: origins, own: widths)
        }
        if !result.usesStops { result.stops = nil }
        return result
    }
}

extension MatchedFlightClip.Seen {
    /// Use a single group for the directional masks. A cut applied to each
    /// descendant would darken their overlapping portions twice.
    func referenceLayer(visible: MotionRect, scale: Float) -> Primitive {
        let bounds = SIMD4(visible.x, visible.y, visible.width, visible.height) * scale
        var marker = Primitive.layerBegin(rect: bounds, clip: bounds)
        marker._pad = 9
        marker.uv = MatchedFlightClip.pixels(origin, scale: scale)
        var mask: UInt8 = 0
        for edge in 0..<4 {
            let w = width[edge]
            if w > STOP_FADE_BIAS { mask |= 1 << edge }
            let px = (w < 0 ? -1 : Float(1)) * fadeMagnitude(w) * scale
            marker.border[edge] = f16BitsToF32(f32ToF16Bits(min(65504, max(-65504, px))))
        }
        if let stops, mask != 0 {
            let curve = unpackFadeStops(stops)
            marker.fill = curve.ts
            marker.fade = curve.ys
            marker.fadeOrigin.x = Float(mask)
        }
        return marker
    }
}
