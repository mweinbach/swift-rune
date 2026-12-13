import Foundation

extension Scene {
    /// Presence effects remain enabled at any population. Kept for source compatibility.
    @available(*, deprecated, message: "Presence blur no longer has a concurrent limit")
    public static let maxConcurrentPresenceBlurs = Int.max

    /// Count only live nodes, without bookkeeping on every phase transition.
    public func activePresenceBlurs() -> Int {
        guard !reducedMotion else { return 0 }
        return nodes.indices.reduce(into: 0) { count, i in
            if nodes[i].alive && presence(i).hasActiveBlur { count += 1 }
        }
    }

    // MARK: - Presence & Tree Lifecycle

    /// Keyed node enters, lands (`Mount.initial`), or revives if exiting.
    /// Only a plain default fade rides an entering ancestor. Explicit child motion
    /// and stagger delays survive when both nodes mount in the same commit.
    public mutating func insert(_ id: NodeId, _ spec: NodeSpec, _ mount: Mount) {
        insertDelayed(id, spec, mount, delay: 0.0)
    }

    /// Inserts with a delayed start (held at the insertion effect for `delay` seconds before moving).
    public mutating func insertDelayed(_ id: NodeId, _ spec: NodeSpec, _ mount: Mount, delay: Float) {
        mutationGen &+= 1
        let transition = spec.transition ?? .none
        if let existing = slot(id) {
            // Ensure parent linkage stays up-to-date if reparented in compat commit or callers.
            let oldParentId = nodes[existing].parent == Self.noneIdx ? nil : nodes[Int(nodes[existing].parent)].id
            if oldParentId != spec.parent {
                reparentSlot(existing, to: spec.parent)
            }
            setNodeTransition(existing, transition)
            nodes[existing].exitDelay = spec.exitDelay
            let exiting = isExiting(existing)
            if exiting && mount == .initial {
                triggerPresentNow(existing)
                setFrame(id, spec.frame, LayoutAnim.instant)
                return
            }
            if exiting {
                if exitWaiting(existing) {
                    triggerPresentNow(existing)
                } else {
                    revive(existing)
                }
            }
            if nodes[existing].frame != spec.frame && !nodes[existing].hasPath {
                setFrame(id, spec.frame, LayoutAnim(MotionTokens.REFLOW))
            }
            return
        }

        // A parent removed since the app asked to insert: the node roots, as it would have on
        // its own, rather than trapping for a stale id.
        let parentIdx = spec.parent.flatMap { slot($0) }.map(UInt32.init) ?? Self.noneIdx
        let i = allocNodeSlot(id: id, parent: parentIdx, spec: spec)
        linkNodeSlot(i, parent: parentIdx)

        let baseEnter: Anim<Float>
        if !transitionMotion.isEmpty, let pair = transitionMotion[id.rawValue] {
            baseEnter = pair.enter
        } else {
            baseEnter = Anim(curve: Curve.from(transition.enterSpring))
        }
        var fxEntrance = transitionOpacityMotion[id.rawValue]?.enter
        let fxDelay = Self.safeDelay(fxEntrance?.delay ?? 0)
        let baseDelay = Self.safeDelay(baseEnter.delay)
        let extraDelay: Float = delay.isFinite ? max(0.0, delay) : 0.0
        let totalDelay = baseDelay + extraDelay
        var ins = transition.insertion.kitRules(removal: false)
        let hasDelay = totalDelay > 0 || fxDelay > 0
        let plain = !hasDelay && ins.isOpacityOnly && ins.zeroOpacity == 0 && ins.opacityWindow == (0, 1)
        var ridesParent = false
        var ancestorFading = false
        var ancestor = parentIdx
        ancestors: while ancestor != Self.noneIdx {
            let parent = nodes[Int(ancestor)]
            switch presence(Int(ancestor)) {
            case .present: break
            case .entering(let from, let to):
                let progress = presenceNow(parent.id)
                let effects = presenceOpacityNow(Int(ancestor), progress)
                if plain {
                    ridesParent = min(progress, effects) < 0.5
                    break ancestors
                }
                if effects < 0.5, from.0 < 1, from.0 <= (ins.zeroOpacity ?? 1),
                   sampleFxSplit(from, to, progress, effects, reduced: reducedMotion).0 < 0.5 {
                    ancestorFading = true
                }
            case .exiting:
                ridesParent = true
                break ancestors
            }
            ancestor = parent.parent
        }
        // Preserve the child's movement without multiplying two simultaneous fades.
        if !plain, !ridesParent, ancestorFading, !hasDelay, fxEntrance == nil,
           (ins.zeroOpacity ?? 1) < 1, ins.opacityWindow == (0, 1) {
            ins.zeroOpacity = 1
            ridesParent = reducedMotion
        }
        let shouldAnimate = (mount == .animated) && !ridesParent && !ins.showsNothing

        var entrance = baseEnter
        if !ins.isOpacityOnly { entrance.preservesReducedEasing = false }
        entrance.delay = totalDelay
        fxEntrance?.delay = fxDelay + extraDelay
        if !ins.isOpacityOnly { fxEntrance?.preservesReducedEasing = false }
        let acts = phaseStep(i, .mount(ins: ins, animate: shouldAnimate, entrance: entrance, fxEntrance: fxEntrance)
        )
        applyPhaseActs(i, acts)
    }

    public mutating func setTransition(_ id: NodeId, _ transition: Transition) {
        guard let i = slot(id) else { return }
        if !isExiting(i) {
            setNodeTransition(i, transition)
            nodes[i].compatHadTransition = true
        }
    }

    /// Overrides the enter and exit curves for `id`'s presence transitions, accepting any
    /// `Anim<Float>` (including timed curves) in place of `Transition.springs`.
    ///
    /// Call before `insert` / `insertDelayed` so the initial entrance uses `enter`, or on a
    /// present node so its next exit or revive uses them. An entrance or exit already running is
    /// left undisturbed. Reduce Motion continues to apply to presence tracks as usual.
    public mutating func setTransitionMotion(_ id: NodeId, enter: Anim<Float>, exit: Anim<Float>) {
        transitionMotion[id.rawValue] = (enter: enter, exit: exit)
    }

    /// Convenience overload accepting `AnimConvertible` values (`Curve`, `Spring`, `SpringPair`).
    public mutating func setTransitionMotion<E: AnimConvertible, X: AnimConvertible>(
        _ id: NodeId,
        enter: E,
        exit: X
    ) {
        transitionMotion[id.rawValue] = (enter: enter.intoAnim(Float.self), exit: exit.intoAnim(Float.self))
    }

    /// Convenience overload accepting `Anim<Float>` for enter and `AnimConvertible` for exit.
    public mutating func setTransitionMotion<X: AnimConvertible>(
        _ id: NodeId,
        enter: Anim<Float>,
        exit: X
    ) {
        transitionMotion[id.rawValue] = (enter: enter, exit: exit.intoAnim(Float.self))
    }

    /// Convenience overload accepting `AnimConvertible` for enter and `Anim<Float>` for exit.
    public mutating func setTransitionMotion<E: AnimConvertible>(
        _ id: NodeId,
        enter: E,
        exit: Anim<Float>
    ) {
        transitionMotion[id.rawValue] = (enter: enter.intoAnim(Float.self), exit: exit)
    }

    /// Removes any curve override installed by `setTransitionMotion` for `id`, falling back to
    /// `Transition.springs`.
    public mutating func clearTransitionMotion(_ id: NodeId) {
        if !transitionMotion.isEmpty {
            transitionMotion.removeValue(forKey: id.rawValue)
        }
    }

    /// Override just the opacity and blur curves of a transition. Scale,
    /// offset, reveal and path drawing keep their authored spatial timing.
    public mutating func setTransitionOpacityMotion(_ id: NodeId, enter: Anim<Float>, exit: Anim<Float>) {
        transitionOpacityMotion[id.rawValue] = (enter: enter, exit: exit)
    }

    /// Convenience overload accepting `AnimConvertible` values (`Curve`, `Spring`, `SpringPair`).
    public mutating func setTransitionOpacityMotion<E: AnimConvertible, X: AnimConvertible>(
        _ id: NodeId,
        enter: E,
        exit: X
    ) {
        transitionOpacityMotion[id.rawValue] = (enter: enter.intoAnim(Float.self), exit: exit.intoAnim(Float.self))
    }

    /// Convenience overload accepting `Anim<Float>` for enter and `AnimConvertible` for exit.
    public mutating func setTransitionOpacityMotion<X: AnimConvertible>(
        _ id: NodeId,
        enter: Anim<Float>,
        exit: X
    ) {
        transitionOpacityMotion[id.rawValue] = (enter: enter, exit: exit.intoAnim(Float.self))
    }

    /// Convenience overload accepting `AnimConvertible` for enter and `Anim<Float>` for exit.
    public mutating func setTransitionOpacityMotion<E: AnimConvertible>(
        _ id: NodeId,
        enter: E,
        exit: Anim<Float>
    ) {
        transitionOpacityMotion[id.rawValue] = (enter: enter.intoAnim(Float.self), exit: exit)
    }

    /// Removes any curve override installed by `setTransitionOpacityMotion` for `id`, falling back to
    /// `Transition.springs`.
    public mutating func clearTransitionOpacityMotion(_ id: NodeId) {
        if !transitionOpacityMotion.isEmpty {
            transitionOpacityMotion.removeValue(forKey: id.rawValue)
        }
    }

    @inline(__always)
    private static func safeDelay(_ delay: Float) -> Float {
        delay.isFinite ? max(0, delay) : 0
    }

    @inline(__always)
    internal func presenceOpacityNow(_ i: Int, _ progress: Float) -> Float {
        currentValue(i, Props.PRESENCE_OPACITY) ?? progress
    }

    internal func effectsEntrance(_ i: Int, fallback: Anim<Float>, isOpacityOnly: Bool) -> Anim<Float>? {
        var anim = transitionOpacityMotion[nodes[i].id.rawValue]?.enter
        if anim == nil, hasTrack(i, Props.PRESENCE_OPACITY) { anim = fallback }
        if !isOpacityOnly { anim?.preservesReducedEasing = false }
        return anim
    }

    internal func enterAnim(_ i: Int) -> Anim<Float> {
        if !transitionMotion.isEmpty, let pair = transitionMotion[nodes[i].id.rawValue] {
            return pair.enter
        }
        return Anim(curve: Curve.from(nodeTransition(i).enterSpring))
    }

    internal func exitAnim(_ i: Int) -> Anim<Float> {
        if !transitionMotion.isEmpty, let pair = transitionMotion[nodes[i].id.rawValue] {
            return pair.exit
        }
        return Anim(curve: Curve.from(nodeTransition(i).exitSpring))
    }

    /// Keyed node leaves; stays mounted and drawn until its exit settles (or fades invisible).
    public mutating func remove(_ id: NodeId) {
        removeDelayed(id, delay: 0)
    }

    /// Start an exit after the requested stagger. An interrupted entrance
    /// reverses immediately. A reinsert during the delay cancels it cleanly.
    public mutating func removeDelayed(_ id: NodeId, delay: Float) {
        guard let i = slot(id), nodes[i].alive, !isExiting(i) else { return }
        mutationGen &+= 1
        let p = presenceNow(id)
        let effects = presenceOpacityNow(i, p)
        let rem = nodeTransition(i).removal.kitRules(removal: true)
        let extra = presence(i).isEntering ? 0 : Self.safeDelay(delay)
        var exit = exitAnim(i)
        exit.delay = Self.safeDelay(exit.delay) + extra
        exit.preservesReducedEasing = false
        var fxExit = transitionOpacityMotion[id.rawValue]?.exit
        if let delay = fxExit?.delay {
            fxExit?.delay = Self.safeDelay(delay) + extra
            fxExit?.preservesReducedEasing = false
        } else if hasTrack(i, Props.PRESENCE_OPACITY) {
            fxExit = exit
        }
        let event = PhaseEvent.exit(rem: rem, exit: exit, p: p, effects: effects, fxExit: fxExit)
        let acts = phaseStep(i, event)
        if isExiting(i) { exitingSlot = UInt32(i) }
        applyPhaseActs(i, acts)
    }

    private func exitWaiting(_ i: Int) -> Bool {
        guard let spatial = hotTracks[nodes[i].hotSlot][Int(Props.PRESENCE.id.rawValue)],
              store.isWaitingToStart(spatial) else { return false }
        guard let effects = hotTracks[nodes[i].hotSlot][Int(Props.PRESENCE_OPACITY.id.rawValue)] else { return true }
        return store.isWaitingToStart(effects)
    }

    public mutating func unmount(_ id: NodeId) {
        guard let i = slot(id), nodes[i].alive else { return }
        removeNow(i)
    }

    /// Lands an entering node at rest immediately (`enter_now`).
    public mutating func enterNow(_ id: NodeId) {
        guard let i = slot(id), presence(i).isEntering else { return }
        triggerPresentNow(i)
    }

    /// Lands an entrance only if it is still waiting at the start (`p < 1e-3`).
    public mutating func landWaiting(_ id: NodeId) {
        guard let i = slot(id), presence(i).isEntering else { return }
        let p = presenceNow(id)
        guard p < 1e-3, presenceOpacityNow(i, p) < 1e-3 else { return }
        triggerPresentNow(i)
    }

    /// Re-runs an already present node's entrance from `0 -> 1`.
    public mutating func reenter(_ id: NodeId) {
        guard let i = slot(id), nodes[i].alive, isResting(i) else { return }
        mutationGen &+= 1
        trackSet(i, Props.PRESENCE, 0)
        if transitionOpacityMotion[id.rawValue] != nil || hasTrack(i, Props.PRESENCE_OPACITY) {
            trackSet(i, Props.PRESENCE_OPACITY, 0)
        }
        revive(i)
    }

    internal mutating func revive(_ i: Int) {
        let p = presenceNow(nodes[i].id)
        let effects = presenceOpacityNow(i, p)
        let ins = nodeTransition(i).insertion.kitRules(removal: false)
        var entrance = enterAnim(i)
        if !ins.isOpacityOnly { entrance.preservesReducedEasing = false }
        let fx = effectsEntrance(i, fallback: entrance, isOpacityOnly: ins.isOpacityOnly)
        let event = PhaseEvent.revive(ins: ins, entrance: entrance, p: p, effects: effects, fxEntrance: fx)
        let acts = phaseStep(i, event)
        applyPhaseActs(i, acts)
    }

    internal mutating func triggerPresentNow(_ i: Int) {
        let ins = nodeTransition(i).insertion.kitRules(removal: false)
        let acts = phaseStep(i, .land(ins: ins))
        applyPhaseActs(i, acts)
    }

    internal func presenceNow(_ id: NodeId) -> Float {
        guard let i = slot(id), let tid = hotTracks[nodes[i].hotSlot][Int(Props.PRESENCE.id.rawValue)] else {
            return 1.0
        }
        return sample(tid)?.0.first ?? 1.0
    }

    /// Returns whether any ancestor of `id` currently has an active entering presence transition.
    public func hasEnteringAncestor(_ id: NodeId) -> Bool {
        guard let i = slot(id), nodes[i].alive else { return false }
        var p = nodes[i].parent
        while p != Self.noneIdx {
            let pi = Int(p)
            if presence(pi).isEntering {
                if let fx = hotTracks[nodes[pi].hotSlot][Int(Props.PRESENCE_OPACITY.id.rawValue)],
                   store.isActive(fx) || (sample(fx)?.0.first ?? 1) < 0.999 { return true }
                if let tid = hotTracks[nodes[pi].hotSlot][Int(Props.PRESENCE.id.rawValue)] {
                    if store.isActive(tid) {
                        return true
                    }
                    if let (vals, _) = sample(tid), let pv = vals.first, pv < 0.999 {
                        return true
                    }
                } else {
                    return true
                }
            }
            p = nodes[pi].parent
        }
        return false
    }

    internal mutating func applyPhaseActs(_ i: Int, _ acts: [PhaseAct]) {
        let id = nodes[i].id
        for act in acts {
            switch act {
            case let .anchor(a):
                if !equalLaneBits(a, nodeAnchor(i)) { snapshotVisuals(i) }
                setNodeAnchor(i, a)
            case let .reveal(rv):
                setNodeReveal(i, rv)
            case let .land(v):
                trackSet(i, Props.PRESENCE, v)
            case let .landIfNeeded(v):
                if hasTrack(i, Props.PRESENCE) || hotTracks[nodes[i].hotSlot][Int(Props.PRESENCE.id.rawValue)] != nil {
                    trackSet(i, Props.PRESENCE, v)
                }
            case .ensure:
                if !hasTrack(i, Props.PRESENCE) && hotTracks[nodes[i].hotSlot][Int(Props.PRESENCE.id.rawValue)] == nil {
                    trackSet(i, Props.PRESENCE, 1.0)
                }
            case let .run(target, anim):
                trackAnimate(i, Props.PRESENCE, target, anim)
            case let .landFx(value):
                trackSet(i, Props.PRESENCE_OPACITY, value)
            case let .landFxIfTracked(value):
                if hasTrack(i, Props.PRESENCE_OPACITY) { trackSet(i, Props.PRESENCE_OPACITY, value) }
            case let .ensureFx(value):
                if !hasTrack(i, Props.PRESENCE_OPACITY) { trackSet(i, Props.PRESENCE_OPACITY, value) }
            case let .runFx(target, anim):
                trackAnimate(i, Props.PRESENCE_OPACITY, target, anim)
            case .dirty:
                markDirty(i)
            case .retire:
                toRemove.append(UInt32(i))
            case .unmount:
                removeNow(i)
                return
            case let .intent(seconds):
                intent(id, TraceIntent.transition | TraceIntent.opacity, seconds)
            }
        }
    }
}
