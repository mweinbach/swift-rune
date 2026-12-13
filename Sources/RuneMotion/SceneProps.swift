import Foundation

extension Scene {
    // MARK: - Properties & Tracks

    /// Animates one property of a scene node (`Props.OPACITY`, `Props.RADIUS`, ..., or a custom one).
    /// The first animation starts from the node's base value.
    public mutating func animate<T: Animatable>(
        _ id: NodeId,
        _ prop: Prop<T>,
        to target: T,
        anim: Anim<T>
    ) {
        guard let i = slot(id) else { return }
        let impulse: Bool
        if case .uniform = anim.velocityRule { impulse = true }
        else if case .decay = anim.curve { impulse = true }
        else { impulse = anim.initialVelocity != nil }
        if impulse || !atBase(i, prop, target) {
            ensureProp(i, prop)
            trackAnimate(i, prop, target, anim)
        } else if anim.token != 0 {
            store.eventCarry.push(.completed(token: anim.token, node: id, prop: prop.id, finished: true))
        }
        let bits = TraceIntent.forProp(prop.id)
        intent(id, bits, anim.curve.logicalDuration)
    }

    /// Convenience overload accepting a `Spring`.
    public mutating func animate<T: Animatable>(
        _ id: NodeId,
        _ prop: Prop<T>,
        to target: T,
        spring: Spring,
        delay: Float = 0
    ) {
        animate(id, prop, to: target, anim: Anim(curve: Curve.from(spring), delay: delay))
    }

    /// `animate(_:_:to:anim:)` from the property's current value at `velocity` (units per second)
    /// rather than the velocity it currently has.
    public mutating func animateWithVelocity<T: Animatable>(
        _ id: NodeId,
        _ prop: Prop<T>,
        to target: T,
        velocity: T,
        anim: Anim<T>
    ) {
        guard let i = slot(id) else { return }
        ensureProp(i, prop)
        let t = store.animateWithVelocity(nodes[i].id, prop, to: target, velocity: velocity, anim: anim)
        recordTrack(i, prop.id, t, changed: true)
        let bits = TraceIntent.forProp(prop.id)
        intent(id, bits, anim.curve.logicalDuration)
    }

    /// Convenience overload accepting a `Spring` with explicit initial `velocity`.
    public mutating func animateWithVelocity<T: Animatable>(
        _ id: NodeId,
        _ prop: Prop<T>,
        to target: T,
        velocity: T,
        spring: Spring,
        delay: Float = 0
    ) {
        animateWithVelocity(id, prop, to: target, velocity: velocity, anim: Anim(curve: Curve.from(spring), delay: delay))
    }

    /// Puts the node at `frame` immediately, ending any motion toward another.
    public mutating func landFrame(_ id: NodeId, _ frame: MotionRect) {
        guard let i = slot(id) else { return }
        let old = nodes[i].frame
        if old == frame && !nodes[i].hasPath && !store.isAnimating(id, Props.FRAME) {
            return
        }
        if frame.width != old.width {
            rebaseTrailing(i, dw: frame.width - old.width)
        }
        if frame.height != old.height {
            rebaseVertical(i, dh: frame.height - old.height)
        }
        endPath(i)
        nodes[i].frame = frame
        // Only update an existing FRAME track; resting nodes read `nodes[i].frame` directly
        // without allocating a settled track in `store`.
        if hotTracks[nodes[i].hotSlot][Int(Props.FRAME.id.rawValue)] != nil || store.has(id, Props.FRAME) {
            trackSet(i, Props.FRAME, frame)
        }
        markDirty(i)
    }

    /// Moves the scene's coordinates with its scrolling viewport, retaining progress and velocity.
    package mutating func translateFrame(_ id: NodeId, by localDelta: Vec2, screenDelta: Vec2, carryTakeoff: Bool = true) {
        guard localDelta != .zero || screenDelta != .zero, let i = slot(id) else { return }
        if localDelta != .zero {
            nodes[i].frame = nodes[i].frame.translated(localDelta)
            if let track = hotTracks[nodes[i].hotSlot][Int(Props.FRAME.id.rawValue)] {
                let edges = MotionLanes(localDelta.x, localDelta.y, localDelta.x, localDelta.y)
                store.translateTrack(track, delta: edges, count: 4)
            }
            markDirty(i)
        }
        if var path = screenPath(i) {
            if carryTakeoff { path.start = path.start.translated(screenDelta) }
            path.endLocal = path.endLocal.translated(localDelta)
            path.origin = Vec2(path.origin.x + screenDelta.x - localDelta.x, path.origin.y + screenDelta.y - localDelta.y)
            setScreenPath(i, path)
            markDirty(i)
        }
    }

    /// The scrolling layout supplied the new endpoint. Move only the
    /// takeoff by the distance the viewport glided under the launch.
    package mutating func translateLaunchStart(_ id: NodeId, by delta: Vec2) {
        guard delta != .zero, let i = slot(id), var path = screenPath(i) else { return }
        path.start = path.start.translated(delta)
        setScreenPath(i, path)
        markDirty(i)
    }

    /// Sets a property immediately (direct manipulation).
    public mutating func set<T: Animatable>(_ id: NodeId, _ prop: Prop<T>, _ value: T) {
        if inFlightTo(id, prop, value) {
            return
        }
        guard let i = slot(id), !atBase(i, prop, value) else { return }
        trackSet(i, prop, value)
    }

    /// Immediately lands a property and clears its velocity, including when
    /// the active trajectory was already headed toward the requested value.
    public mutating func snap<T: Animatable>(_ id: NodeId, _ prop: Prop<T>, _ value: T) {
        guard let i = slot(id), !atBase(i, prop, value) else { return }
        trackSet(i, prop, value)
    }

    /// The property's presented/stored value, falling back to the node's base value.
    public func get<T: Animatable>(_ id: NodeId, _ prop: Prop<T>) -> T? {
        guard let i = slot(id) else { return nil }
        return store.get(id, prop) ?? baseValue(i, prop)
    }

    /// True when `id` is `ScenePhase.present` at `frame` with no screen-space path and no active track.
    @inline(__always)
    public func isRestingAt(_ id: NodeId, _ frame: MotionRect) -> Bool {
        guard let i = slot(id) else { return false }
        let n = nodes[i]
        let frameAtRest: MotionRect
        if let vals = values(i, Props.FRAME.id), vals.count >= 4 {
            let b = vals.startIndex
            frameAtRest = MotionRect.fromEdges(vals[b], vals[b + 1], vals[b + 2], vals[b + 3])
        } else {
            frameAtRest = n.frame
        }
        return isResting(i)
            && !n.hasPath
            && frameAtRest == frame
            && (store.activeLen == 0 || !store.isNodeAnimating(id))
    }

    internal mutating func ensureProp<T: Animatable>(_ i: Int, _ prop: Prop<T>) {
        if !hasTrack(i, prop), let base: T = baseValue(i, prop) {
            trackSet(i, prop, base)
        }
    }

    internal func hasTrack<T: Animatable>(_ i: Int, _ prop: Prop<T>) -> Bool {
        let pid = Int(prop.id.rawValue)
        if hotTracks[nodes[i].hotSlot][pid] != nil {
            return true
        }
        return store.has(nodes[i].id, prop)
    }

    /// True when the property has no track yet and `value` already equals its base value.
    internal func atBase<T: Animatable>(_ i: Int, _ prop: Prop<T>, _ value: T) -> Bool {
        guard !hasTrack(i, prop), let base: T = baseValue(i, prop) else { return false }
        let a = base.toLanes()
        let b = value.toLanes()
        for k in 0..<T.laneCount {
            if a[k] != b[k] { return false }
        }
        return true
    }

    internal func baseValue<T: Animatable>(_ i: Int, _ prop: Prop<T>) -> T? {
        let n = nodes[i]
        var lanes = MotionLanes.zero
        switch prop.id {
        case Props.OPACITY.id:
            lanes[0] = n.opacity
        case Props.UNIFORM_SCALE.id, Props.PRESENCE.id, Props.PRESENCE_OPACITY.id:
            lanes[0] = 1.0
        case Props.SCALE.id:
            lanes[0] = n.baseScale2D.x
            lanes[1] = n.baseScale2D.y
        case Props.FRAME.id:
            if let r = n.frame as? T { return r }
            lanes = n.frame.toLanes()
        case Props.CORNERS.id:
            if let c = nodeVisual(n).radius as? T { return c }
            lanes = nodeVisual(n).radius.toLanes()
        case Props.FILL.id:
            if let c = nodeVisual(n).fill as? T { return c }
            lanes = nodeVisual(n).fill.toLanes()
        case Props.BORDER.id:
            if let c = n.border as? T { return c }
            lanes = n.border.toLanes()
        case Props.OFFSET.id:
            lanes[0] = n.baseOffset.x
            lanes[1] = n.baseOffset.y
        case Props.ROTATE.id:
            lanes[0] = n.baseRotate
        case Props.ROTATE_Y.id:
            lanes[0] = n.baseRotateY
        case Props.ROTATE_X.id:
            lanes[0] = n.baseRotateX
        case Props.BLUR_SCALAR.id, Props.BLUR.id:
            lanes[0] = n.baseBlur
        case Props.MASK.id:
            break
        default:
            return nil
        }
        return T.fromLanes(lanes)
    }

    internal func currentValue<T: Animatable>(_ i: Int, _ prop: Prop<T>) -> T? {
        let pid = Int(prop.id.rawValue)
        guard let tid = hotTracks[nodes[i].hotSlot][pid] else { return nil }
        guard let (x, _) = sample(tid) else { return nil }
        var lanes = MotionLanes.zero
        for k in 0..<T.laneCount {
            lanes[k] = x[k]
        }
        return T.fromLanes(lanes)
    }

    internal mutating func trackSet<T: Animatable>(_ i: Int, _ prop: Prop<T>, _ value: T) {
        let (tid, changed) = store.setChanged(nodes[i].id, prop, value)
        recordTrack(i, prop.id, tid, changed: changed)
    }

    internal mutating func trackAnimate<T: Animatable>(
        _ i: Int,
        _ prop: Prop<T>,
        _ target: T,
        _ anim: Anim<T>
    ) {
        let (tid, changed) = store.animateChanged(nodes[i].id, prop, to: target, anim: anim)
        recordTrack(i, prop.id, tid, changed: changed)
    }

    internal mutating func recordTrack(_ i: Int, _ propId: PropId, _ tid: TrackId, changed: Bool) {
        let pid = Int(propId.rawValue)
        store.tMeta[tid.indexInt].sceneOwned = true
        hotTracks.set(&nodes[i].hotSlot, pid, tid)
        if changed {
            markChanged(i, propId)
        }
    }

    internal mutating func intent(_ id: NodeId, _ bits: UInt32, _ seconds: Float) {
        if trace != nil {
            intents.append((id, bits, seconds))
        }
    }
}
