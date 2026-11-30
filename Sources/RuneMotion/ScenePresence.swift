import Foundation

extension Scene {
    // MARK: - Presence & Tree Lifecycle

    /// Keyed node enters, lands (`Mount.initial`), or revives if exiting.
    /// When `spec.parent` sits inside a newly entering subtree (`opacity < 0.5`), the child
    /// rides that parent unless a `delay` was requested (via `insertDelayed`).
    public mutating func insert(_ id: NodeId, _ spec: NodeSpec, _ mount: Mount) {
        insertDelayed(id, spec, mount, delay: 0.0)
    }

    /// Inserts with a delayed start (held at the insertion effect for `delay` seconds before moving).
    public mutating func insertDelayed(_ id: NodeId, _ spec: NodeSpec, _ mount: Mount, delay: Float) {
        let transition = spec.transition ?? .none
        if let existing = slot(id) {
            // Ensure parent linkage stays up-to-date if reparented in compat commit or callers.
            let oldParentId = nodes[existing].parent == Self.noneIdx ? nil : nodes[Int(nodes[existing].parent)].id
            if oldParentId != spec.parent {
                reparentSlot(existing, to: spec.parent)
            }
            nodes[existing].transition = transition
            let exiting = nodes[existing].presence.isExiting
            if exiting && mount == .initial {
                triggerPresentNow(existing)
                setFrame(id, spec.frame, LayoutAnim.instant)
                return
            }
            if exiting {
                revive(existing)
            }
            if nodes[existing].frame != spec.frame && nodes[existing].path == nil {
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
        let baseDelay: Float = baseEnter.delay.isFinite ? max(0.0, baseEnter.delay) : 0.0
        let extraDelay: Float = delay.isFinite ? max(0.0, delay) : 0.0
        let totalDelay = baseDelay + extraDelay
        let plain = totalDelay <= 0.0 && transition.insertion == Transition.opacity.insertion
        let ridesParent = hasEnteringAncestorBelowHalf(parentIdx, plain: plain)
        let ins = transition.insertion.kitRules(removal: false)
        let shouldAnimate = (mount == .animated) && !ridesParent && !ins.showsNothing

        var entrance = baseEnter
        entrance.delay = totalDelay
        let acts = nodes[i].phaseStep(
            exiting: &exitingNodes,
            .mount(ins: ins, animate: shouldAnimate, entrance: entrance)
        )
        applyPhaseActs(i, acts)
    }

    public mutating func setTransition(_ id: NodeId, _ transition: Transition) {
        guard let i = slot(id) else { return }
        if !nodes[i].presence.isExiting {
            nodes[i].transition = transition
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

    internal func enterAnim(_ i: Int) -> Anim<Float> {
        if !transitionMotion.isEmpty, let pair = transitionMotion[nodes[i].id.rawValue] {
            return pair.enter
        }
        return Anim(curve: Curve.from(nodes[i].transition.enterSpring))
    }

    internal func exitAnim(_ i: Int) -> Anim<Float> {
        if !transitionMotion.isEmpty, let pair = transitionMotion[nodes[i].id.rawValue] {
            return pair.exit
        }
        return Anim(curve: Curve.from(nodes[i].transition.exitSpring))
    }

    /// Keyed node leaves; stays mounted and drawn until its exit settles (or fades invisible).
    public mutating func remove(_ id: NodeId) {
        guard let i = slot(id) else { return }
        if !nodes[i].alive || nodes[i].presence.isExiting { return }
        let p = presenceNow(id)
        let rem = nodes[i].transition.removal.kitRules(removal: true)
        let exit = exitAnim(i)
        let acts = nodes[i].phaseStep(exiting: &exitingNodes, .exit(rem: rem, exit: exit, p: p))
        if nodes[i].presence.isExiting { exitingSlot = UInt32(i) }
        applyPhaseActs(i, acts)
    }

    /// Removes a node and its subtree immediately without running an exit transition, reporting them in `exited`.
    public mutating func unmount(_ id: NodeId) {
        guard let i = slot(id), nodes[i].alive else { return }
        removeNow(i)
    }

    /// Lands an entering node at rest immediately (`enter_now`).
    public mutating func enterNow(_ id: NodeId) {
        guard let i = slot(id), nodes[i].presence.isEntering else { return }
        triggerPresentNow(i)
    }

    /// Lands an entrance only if it is still waiting at the start (`p < 1e-3`).
    public mutating func landWaiting(_ id: NodeId) {
        guard let i = slot(id), nodes[i].presence.isEntering else { return }
        let p = presenceNow(id)
        guard p < 1e-3 else { return }
        triggerPresentNow(i)
    }

    /// Re-runs an already present node's entrance from `0 -> 1`.
    public mutating func reenter(_ id: NodeId) {
        guard let i = slot(id), nodes[i].alive, nodes[i].presence.isPresent else { return }
        trackSet(i, Props.PRESENCE, 0.0)
        let ins = nodes[i].transition.insertion.kitRules(removal: false)
        let entrance = enterAnim(i)
        let acts = nodes[i].phaseStep(exiting: &exitingNodes, .revive(ins: ins, entrance: entrance, p: 0.0))
        applyPhaseActs(i, acts)
    }

    // MARK: - Internal Presence Helpers

    internal mutating func revive(_ i: Int) {
        let p = presenceNow(nodes[i].id)
        let ins = nodes[i].transition.insertion.kitRules(removal: false)
        let entrance = enterAnim(i)
        let acts = nodes[i].phaseStep(exiting: &exitingNodes, .revive(ins: ins, entrance: entrance, p: p))
        applyPhaseActs(i, acts)
    }

    internal mutating func triggerPresentNow(_ i: Int) {
        let ins = nodes[i].transition.insertion.kitRules(removal: false)
        let acts = nodes[i].phaseStep(exiting: &exitingNodes, .land(ins: ins))
        applyPhaseActs(i, acts)
    }

    internal func presenceNow(_ id: NodeId) -> Float {
        guard let i = slot(id), let tid = nodes[i].tracks[Int(Props.PRESENCE.id.rawValue)] else {
            return 1.0
        }
        return sample(tid)?.0.first ?? 1.0
    }

    private func hasEnteringAncestorBelowHalf(_ startParent: UInt32, plain: Bool) -> Bool {
        var p = startParent
        while p != Self.noneIdx {
            let pi = Int(p)
            switch nodes[pi].presence {
            case .present:
                if plain {
                    p = nodes[pi].parent
                } else {
                    return false
                }
            case .entering:
                let pv: Float
                if let tid = nodes[pi].tracks[Int(Props.PRESENCE.id.rawValue)],
                   let (vals, _) = sample(tid), let first = vals.first {
                    pv = first
                } else {
                    pv = 1.0
                }
                return pv < 0.5
            case .exiting:
                return true
            }
        }
        return false
    }

    /// Returns whether any ancestor of `id` currently has an active entering presence transition.
    public func hasEnteringAncestor(_ id: NodeId) -> Bool {
        guard let i = slot(id), nodes[i].alive else { return false }
        var p = nodes[i].parent
        while p != Self.noneIdx {
            let pi = Int(p)
            if nodes[pi].presence.isEntering {
                if let tid = nodes[pi].tracks[Int(Props.PRESENCE.id.rawValue)] {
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
                nodes[i].anchor = a
            case let .reveal(rv):
                nodes[i].reveal = rv
            case let .land(v):
                trackSet(i, Props.PRESENCE, v)
            case let .landIfNeeded(v):
                if hasTrack(i, Props.PRESENCE) || nodes[i].tracks[Int(Props.PRESENCE.id.rawValue)] != nil {
                    trackSet(i, Props.PRESENCE, v)
                }
            case .ensure:
                if !hasTrack(i, Props.PRESENCE) && nodes[i].tracks[Int(Props.PRESENCE.id.rawValue)] == nil {
                    trackSet(i, Props.PRESENCE, 1.0)
                }
            case let .run(target, anim):
                trackAnimate(i, Props.PRESENCE, target, anim)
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
