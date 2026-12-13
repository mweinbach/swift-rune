import Foundation

extension Scene {
    // MARK: - Matched Geometry & Screen Travel

    /// Shared-element handoff: `from` exits immediately while `to` flies from `from`'s exact
    /// root-space rect, corner radius, fill, and rotation to its own layout on a straight
    /// screen-space path.
    public mutating func matchGeometry(_ from: NodeId, _ to: NodeId, _ anim: LayoutAnim) {
        matchGeometryScaled(from, to, scale: 1.0, anchor: .zero, anchorTo: .zero, offset: .zero, anim)
    }

    /// `matchGeometry` starting from where `from` was drawn if shifted by scroll/gesture offset
    /// (and optional velocity).
    public mutating func matchGeometryOffset(
        _ from: NodeId,
        _ to: NodeId,
        _ anim: LayoutAnim,
        drawnOffset: Vec2,
        drawnVelocity: Vec2 = .zero
    ) {
        guard let f = slot(from) else { return }
        let (fe, fv) = exactShown(f)
        let start: (Float, Float, Float, Float) = (
            fe.0 + drawnOffset.x,
            fe.1 + drawnOffset.y,
            fe.2 + drawnOffset.x,
            fe.3 + drawnOffset.y
        )
        let vel: (Float, Float, Float, Float) = (
            fv.0 + drawnVelocity.x,
            fv.1 + drawnVelocity.y,
            fv.2 + drawnVelocity.x,
            fv.3 + drawnVelocity.y
        )
        finishMatch(from, to, start: start, vel: vel, radiusScale: 1.0, anim: anim)
    }

    /// Upstream parameter-order overload for `match_geometry_offset`.
    public mutating func matchGeometryOffset(
        _ from: NodeId,
        _ to: NodeId,
        offset: Vec2,
        _ anim: LayoutAnim
    ) {
        matchGeometryScaled(from, to, scale: 1.0, anchor: .zero, anchorTo: .zero, offset: offset, anim)
    }

    /// `matchGeometry` for a `from` drawn with `offset` added to its scene rect and scaled by
    /// `scale` about `anchor` (mapping `anchor` to `anchorTo`): a scroll offset and ancestor zoom
    /// the renderer applies outside the scene.
    public mutating func matchGeometryScaled(
        _ from: NodeId,
        _ to: NodeId,
        scale: Float,
        anchor: Vec2,
        anchorTo: Vec2,
        offset: Vec2,
        _ anim: LayoutAnim
    ) {
        guard let a = slot(from) else { return }
        let (fe, fv) = exactShown(a)
        let start: (Float, Float, Float, Float) = (
            anchorTo.x + (fe.0 + offset.x - anchor.x) * scale,
            anchorTo.y + (fe.1 + offset.y - anchor.y) * scale,
            anchorTo.x + (fe.2 + offset.x - anchor.x) * scale,
            anchorTo.y + (fe.3 + offset.y - anchor.y) * scale
        )
        let vel: (Float, Float, Float, Float) = (
            fv.0 * scale,
            fv.1 * scale,
            fv.2 * scale,
            fv.3 * scale
        )
        finishMatch(from, to, start: start, vel: vel, radiusScale: scale, anim: anim)
    }

    /// `matchGeometry` for a `from` that was mid-flight with renderer edge delta `delta` blended
    /// by its travel progress and drawn radius scale `radiusScale`.
    /// Samples `Props.TRAVEL` at `now` alongside `exactShown` so between-tick re-matches keep
    /// the path and renderer delta aligned.
    public mutating func matchGeometryFromFlight(
        _ from: NodeId,
        _ to: NodeId,
        delta: [Float],
        radiusScale: Float,
        _ anim: LayoutAnim
    ) {
        precondition(delta.count >= 4, "matchGeometryFromFlight requires 4 edge deltas")
        guard let a = slot(from) else { return }
        let (fe, fv) = exactShown(a)
        var travel = [SceneDual.c(1.0), SceneDual.c(1.0)]
        lanesDual(a, Props.TRAVEL.id, into: &travel)
        let start: (Float, Float, Float, Float) = (
            fe.0 + delta[0] * travel[0].x,
            fe.1 + delta[1] * travel[1].x,
            fe.2 + delta[2] * travel[0].x,
            fe.3 + delta[3] * travel[1].x
        )
        let vel: (Float, Float, Float, Float) = (
            fv.0 + delta[0] * travel[0].v,
            fv.1 + delta[1] * travel[1].v,
            fv.2 + delta[2] * travel[0].v,
            fv.3 + delta[3] * travel[1].v
        )
        finishMatch(from, to, start: start, vel: vel, radiusScale: radiusScale, anim: anim)
    }

    private mutating func finishMatch(
        _ from: NodeId,
        _ to: NodeId,
        start: (Float, Float, Float, Float),
        vel: (Float, Float, Float, Float),
        radiusScale: Float,
        anim: LayoutAnim
    ) {
        guard let f = slot(from), let t = slot(to) else { return }
        if store.reducedMotion && !anim.isInstant {
            remove(from)
            var entrance = enterAnim(t)
            entrance.preservesReducedEasing = false
            let effects = effectsEntrance(t, fallback: entrance, isOpacityOnly: false)
            let allowBlur = !reducedMotion
            let acts = phaseStep(t, .fadeIn(entrance: entrance, fxEntrance: effects, allowBlur: allowBlur))
            applyPhaseActs(t, acts)
            return
        }
        let rawRadius: Corners = currentValue(f, Props.CORNERS) ?? nodeVisual(nodes[f]).radius
        let radius: Corners
        if abs(radiusScale - 1.0) > 1e-5 {
            radius = Corners(
                rawRadius.topLeft * radiusScale,
                rawRadius.topRight * radiusScale,
                rawRadius.bottomRight * radiusScale,
                rawRadius.bottomLeft * radiusScale
            )
        } else {
            radius = rawRadius
        }
        let fill: MotionColor = currentValue(f, Props.FILL) ?? nodeVisual(nodes[f]).fill
        let fromRot = shownRotation(f)
        let toRadius = nodeVisual(nodes[t]).radius
        let toFill = nodeVisual(nodes[t]).fill

        // `to` is the one surface from now on: fully present, no presence effect.
        let acts = phaseStep(t, .appear)
        applyPhaseActs(t, acts)

        let startRect = MotionRect.fromEdges(start.0, start.1, start.2, start.3)
        startPath(t, start: startRect, velocity: vel, anim: anim)
        paths[nodes[t].id]?.startRotation = fromRot

        trackSet(t, Props.CORNERS, radius)
        trackAnimate(
            t,
            Props.CORNERS,
            toRadius,
            Anim<Corners>(
                curve: anim.x.curve,
                blend: anim.x.blend,
                delay: anim.x.delay,
                velocityRule: anim.x.velocityRule,
                token: anim.x.token
            )
        )
        trackSet(t, Props.FILL, fill)
        trackAnimate(
            t,
            Props.FILL,
            toFill,
            Anim<MotionColor>(
                curve: anim.y.curve,
                blend: anim.y.blend,
                delay: anim.y.delay,
                velocityRule: anim.y.velocityRule,
                token: anim.y.token
            )
        )
        intent(to, TraceIntent.position | TraceIntent.size | TraceIntent.shape, anim.y.curve.logicalDuration)
        let own = currentValue(t, Props.OFFSET) ?? nodes[t].baseOffset
        let endRect = nodes[t].frame.translated(parentTargetOrigin(t)).translated(own)
        handovers.append(Handover(from: from, to: to, start: startRect, end: endRect))
        removeNow(f)
    }

    /// Drains the matched-geometry handovers completed since the last call.
    public mutating func takeHandovers() -> [Handover] {
        let taken = handovers
        handovers.removeAll(keepingCapacity: true)
        return taken
    }

    /// Where node `id`'s screen path ends in scene root space (`endLocal + parentTargetOrigin`),
    /// or `nil` when `id` is not on a screen path.
    public func pathEnd(_ id: NodeId) -> MotionRect? {
        guard let i = slot(id), let path = screenPath(i) else { return nil }
        return path.endLocal.translated(parentTargetOrigin(i))
    }

    /// Launches `id` on a straight screen-space flight from root-space rect `from` to its current frame.
    public mutating func launch(_ id: NodeId, from: MotionRect, anim: LayoutAnim) {
        guard let i = slot(id), !store.reducedMotion else { return }
        let acts = phaseStep(i, .appear)
        applyPhaseActs(i, acts)
        startPath(i, start: from, velocity: (0, 0, 0, 0), anim: anim)
        intent(id, TraceIntent.position, anim.y.curve.logicalDuration)
    }

    /// `setFrame` with screen travel for a node drawn `offset`/`velocity` away from its scene rect.
    public mutating func retargetDrawn(
        _ id: NodeId,
        _ frame: MotionRect,
        _ anim: LayoutAnim,
        offset: Vec2,
        velocity: Vec2
    ) {
        setFrameDrawn(id, frame, anim, drawnOffset: offset, drawnVelocity: velocity)
    }

    /// How far node `id`'s screen path draws its top-left corner from where its layout under
    /// its parent's presented origin would, and how much faster it moves it (root space).
    /// Returns `nil` without a path, or while the path still draws it at another size or rotation.
    public func pathLead(_ id: NodeId) -> [Vec2]? {
        guard let i = slot(id), let path = screenPath(i) else { return nil }
        let on = pathDual(i, path: path, origin: path.origin)
        let rawLaid = laidDual(i)
        let base = nodes[i].baseOffset
        var off = [SceneDual.c(base.x), SceneDual.c(base.y)]
        lanesDual(i, Props.OFFSET.id, into: &off)
        let laid = (
            rawLaid.0.add(off[0]),
            rawLaid.1.add(off[1]),
            rawLaid.2.add(off[0]),
            rawLaid.3.add(off[1])
        )
        let q = 1.0 / (64.0 * store.pixelScale)
        let wOn = on.2.x - on.0.x
        let hOn = on.3.x - on.1.x
        let wLaid = laid.2.x - laid.0.x
        let hLaid = laid.3.x - laid.1.x
        if abs(wOn - wLaid) > q || abs(hOn - hLaid) > q {
            return nil
        }
        if path.startRotation != nil {
            let ownRot = currentValue(i, Props.ROTATE) ?? nodes[i].baseRotate
            let curRot = shownRotation(i)
            let rem = abs(shortestAngleDelta(from: curRot, to: ownRot))
            let radius = 0.5 * hypotf(laid.2.x - laid.0.x, laid.3.x - laid.1.x)
            if rem * max(radius, 1.0) > q {
                return nil
            }
        }
        var relativeVelocity = Vec2(on.0.v - laid.0.v, on.1.v - laid.1.v)
        if let endpoint = launchEndpoints[id], let travel = get(id, Props.TRAVEL) {
            // The launch moves with its endpoint by its travel fraction. The layout
            // it would land on moves with the whole endpoint.
            relativeVelocity.x -= (1 - travel.x) * endpoint.velocity.x
            relativeVelocity.y -= (1 - travel.y) * endpoint.velocity.y
        }
        return [Vec2(on.0.x - laid.0.x, on.1.x - laid.1.x), relativeVelocity]
    }

    /// Ends node `id`'s screen travel at its layout: it then shows under its parent's presented origin.
    public mutating func landPath(_ id: NodeId) {
        guard let i = slot(id), let path = screenPath(i) else { return }
        endPath(i)
        trackSet(i, Props.FRAME, path.endLocal)
        markDirty(i)
    }

    /// Starts or updates screen-space path for slot `i`.
    internal mutating func startPath(
        _ i: Int,
        start: MotionRect,
        velocity: (Float, Float, Float, Float),
        anim: LayoutAnim
    ) {
        let origin = parentTargetOrigin(i)
        let endLocal = nodes[i].frame
        let own = currentValue(i, Props.OFFSET) ?? nodes[i].baseOffset
        let endWorld = endLocal.translated(origin).translated(own)
        let isNew = !nodes[i].hasPath
        setScreenPath(i, ScreenPath(start: start, endLocal: endLocal, origin: origin, startRotation: nil))
        if isNew {
            travelling.append(UInt32(i))
        }

        // Project edge velocities onto each axis' path to keep velocity continuous.
        let vProg = axisProgressVelocity(start: start, end: endWorld, vel: velocity)
        let ti = store.ensure(nodes[i].id, Props.TRAVEL.id, .scale, initLanes: .zero, count: 2)
        store.setRaw(ti, lanes: .zero, count: 2)
        let tid = store.idOf(Int(ti))
        recordTrack(i, Props.TRAVEL.id, tid, changed: true)

        store.animateAxes2(Int(ti), targets: (1.0, 1.0), anims: (anim.x, anim.y), vels: (vProg.x, vProg.y))
        if hotTracks[nodes[i].hotSlot][Int(Props.FRAME.id.rawValue)] != nil {
            trackSet(i, Props.FRAME, endLocal)
        }
        markDirty(i)
    }

    internal mutating func endPath(_ i: Int) {
        guard nodes[i].hasPath else { return }
        setScreenPath(i, nil)
        launchEndpoints.removeValue(forKey: nodes[i].id)
        if let tid = hotTracks[nodes[i].hotSlot][Int(Props.TRAVEL.id.rawValue)] {
            store.remove(nodes[i].id, Props.TRAVEL)
            hotTracks.set(&nodes[i].hotSlot, Int(Props.TRAVEL.id.rawValue), nil)
            _ = tid
        }
        travelling.removeAll { Int($0) == i }
    }

    internal func laidDual(_ i: Int) -> (SceneDual, SceneDual, SceneDual, SceneDual) {
        let p = nodes[i].parent
        let parentOrigin: (SceneDual, SceneDual)
        if p == Self.noneIdx {
            parentOrigin = (.c(0), .c(0))
        } else {
            parentOrigin = originDual(Int(p))
        }
        let local: (SceneDual, SceneDual, SceneDual, SceneDual)
        if let tid = hotTracks[nodes[i].hotSlot][Int(Props.FRAME.id.rawValue)], let (x, v) = sample(tid) {
            local = (SceneDual(x: x[0], v: v[0]), SceneDual(x: x[1], v: v[1]),
                     SceneDual(x: x[2], v: v[2]), SceneDual(x: x[3], v: v[3]))
        } else {
            let e = nodes[i].frame.edges
            local = (.c(e.0), .c(e.1), .c(e.2), .c(e.3))
        }
        let trail = trailDual(i)
        let poX = parentOrigin.0.add(SceneDual(x: trail.x, v: trail.v))
        let poY = parentOrigin.1.add(trailYDual(i))
        return (
            local.0.add(poX),
            local.1.add(poY),
            local.2.add(poX),
            local.3.add(poY)
        )
    }

    /// Node `i`'s presented rotation (radians) at `now`, including any active matched-flight blend.
    internal func shownRotation(_ i: Int) -> Float {
        let own = currentValue(i, Props.ROTATE) ?? nodes[i].baseRotate
        if let path = screenPath(i), let sr = path.startRotation {
            let p = currentValue(i, Props.TRAVEL) ?? Vec2(1.0, 1.0)
            return blendRotation(from: sr, to: own, t: 0.5 * (p.x + p.y))
        }
        return own
    }

    internal func axisProgressVelocity(
        start: MotionRect,
        end: MotionRect,
        vel: (Float, Float, Float, Float)
    ) -> Vec2 {
        func axisRate(s0: Float, s1: Float, e0: Float, e1: Float, v0: Float, v1: Float) -> Float {
            let d0 = e0 - s0
            let d1 = e1 - s1
            let len2 = d0 * d0 + d1 * d1
            return len2 < 1e-6 ? 0.0 : (v0 * d0 + v1 * d1) / len2
        }
        return Vec2(
            axisRate(s0: start.left, s1: start.right, e0: end.left, e1: end.right, v0: vel.0, v1: vel.2),
            axisRate(s0: start.top, s1: start.bottom, e0: end.top, e1: end.bottom, v0: vel.1, v1: vel.3)
        )
    }
}

/// Signed shortest angular difference `to - from` in `(-pi, pi]`.
@inline(__always)
internal func shortestAngleDelta(from: Float, to: Float) -> Float {
    let tau = Float.pi * 2.0
    var d = (to - from).truncatingRemainder(dividingBy: tau)
    if d < 0 {
        d += tau
    }
    if d > Float.pi {
        d -= tau
    }
    return d
}

/// Interpolates from `from` to `to` along the shortest angular arc, returning `from` at `t = 0`
/// and `to` at `t = 1`.
@inline(__always)
internal func blendRotation(from: Float, to: Float, t: Float) -> Float {
    if from == to {
        return to
    }
    let delta = shortestAngleDelta(from: from, to: to)
    return (to - delta) + delta * t
}
