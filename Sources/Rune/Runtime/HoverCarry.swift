import RuneMotion

/// Only secondary and tinted presses depend on hit geometry. Primary
/// capture already records whether the pointer is inside the button.
struct CarriedPress {
    var secondary: (NodeId, Bool)?
    var tint: (NodeId, Bool)?
}

extension El {
    var tracksPressTint: Bool {
        pressColor != nil || (pressBg?.a ?? 0) > 0 || _cold?.pressFill != nil ||
            _cold?.pressBorder != nil || tracksPressBrightness
    }
}

/// A change measured in the last painted geometry. Only its ID is used
/// after commit, since siblings may have been inserted, removed or moved.
struct CarriedHoverFlip {
    enum Kind {
        case hover
        case groupLit(Anim<Float>)
        case hoverScale
        case groupScale
    }

    let id: NodeId
    let previousIndex: Int
    let kind: Kind
    let on: Bool
    let forceNow: Bool
    var snapUnseen = false
}

extension Runtime {
    /// Visit changed tracks without allocating candidates when the caller
    /// only needs to know if a moving ancestor holds a change.
    @discardableResult
    func visitPendingHoverFlips(_ visit: (CarriedHoverFlip) -> Bool) -> Bool {
        let context = hoverFlipContext()
        for i in layoutObservers.hoverTracks where !subtreeExiting(i) {
            let node = flatNodes[i]
            let flip = hoverFlip(node, at: i, context)
            guard hoverTarget(node.nodeId) != (flip.on ? 1 : 0) else { continue }
            if visit(.init(id: node.nodeId, previousIndex: i, kind: .hover,
                           on: flip.on, forceNow: !flip.on && !flip.allowed)) { return true }
        }
        for i in layoutObservers.groupMotions where !subtreeExiting(i) {
            let node = flatNodes[i]
            guard let curves = node.el._cold?.groupMotionAnims else { continue }
            let flip = memberHoverFlip(node, at: i, context)
            guard (scene.store.target(node.nodeId, Props.GROUP_LIT) ?? 0) != (flip.on ? 1 : 0) else { continue }
            let kind = CarriedHoverFlip.Kind.groupLit(flip.on ? curves.enter : curves.exit)
            if visit(.init(id: node.nodeId, previousIndex: i, kind: kind,
                           on: flip.on, forceNow: !flip.on && !flip.allowed)) { return true }
        }
        for i in layoutObservers.interactionScales where !subtreeExiting(i) {
            let node = flatNodes[i]
            guard let cold = node.el._cold else { continue }
            let enabled = !reducedMotion && !cxSettings.hostReducedMotion && hoverAllowed(node) && !isNodeDisabled(i)
            if let factor = cold.hoverScale {
                let current = scene.store.target(node.nodeId, Props.HOVER_SCALE) ?? 1
                let on = enabled && scaleHoverInside(node, at: i, current: current, context)
                if current != (on ? factor : 1),
                   visit(.init(id: node.nodeId, previousIndex: i, kind: .hoverScale, on: on, forceNow: !enabled)) {
                    return true
                }
            }
            if let factor = cold.groupScale {
                let current = scene.store.target(node.nodeId, Props.GROUP_SCALE) ?? 1
                let on = enabled && memberHoverFlip(node, at: i, context).on
                if current != (on ? factor : 1),
                   visit(.init(id: node.nodeId, previousIndex: i, kind: .groupScale, on: on, forceNow: !enabled)) {
                    return true
                }
            }
        }
        return false
    }

    /// A commit may change node order between input delivery and painting.
    /// Use a single hold decision for all four families of visual changes.
    func carryInteraction() {
        guard hoverOrderMatchesPaint else { return }
        if carriedPress == nil, pressedPath != nil || secondaryCapturedPath != nil ||
            pressedTint != nil || !hoverHold.activeTracksEmpty {
            func containment(_ path: String?) -> (NodeId, Bool)? {
                guard !pointerHasLeft, let path, let i = nodeByPath[path] else { return nil }
                return (flatNodes[i].nodeId, pressRestingContains(path: path, at: pointerPosition))
            }
            carriedPress = CarriedPress(secondary: containment(secondaryCapturedPath), tint: containment(pressedTint?.path))
        }
        guard carriedInteraction.isEmpty, !layoutObservers.hoverTracks.isEmpty || !layoutObservers.groupMotions.isEmpty ||
                !layoutObservers.interactionScales.isEmpty else { return }
        let hasPointer = pointerPosition.x > -9_000 && pointerPosition.y > -9_000
        guard hasPointer || focusVisible || buttonHoldsPointer() || hoverHold.hoverDirty ||
                !hoverHold.activeTracksEmpty || !interactionScaleTrackOwners.isEmpty else { return }
        var pending = [CarriedHoverFlip]()
        swap(&pending, &carriedInteraction)
        visitPendingHoverFlips { flip in
            pending.append(flip)
            return false
        }
        guard !pending.isEmpty else {
            carriedInteraction = pending
            return
        }

        if hoverMayHold() && layoutMoving() {
            let candidate = capturedHoverHit(at: pointerPosition)?.node.index
            if decideHoverHold(candidatePath: candidate.map { flatNodes[$0].path }, candidateIndex: candidate,
                               within: computeHoverWithin(), flips: pending) {
                pending.removeAll { !$0.forceNow && ($0.on || !handCarries($0.previousIndex)) }
            }
        }
        var unseen: [Bool]?
        for index in pending.indices {
            if case .hover = pending[index].kind {
                let i = pending[index].previousIndex
                pending[index].snapUnseen = kitHooks.unseenPresence.drewNothing(at: i, nodes: flatNodes, cached: &unseen)
            }
        }
        carriedInteraction = pending
    }

    /// Resolve against the committed tree, including its new motion curves
    /// and scale factors. Removed, exiting and newly disabled nodes cannot
    /// enter. A matching order lets the usual geometry pass do the work.
    func landCarriedInteraction() {
        defer {
            if let press = carriedPress {
                carriedPress = nil
                landCarriedPress(press)
            }
        }
        guard !carriedInteraction.isEmpty else {
            if !hoverOrderMatchesPaint { seedMountedGroupMotion() }
            return
        }
        defer { carriedInteraction.removeAll(keepingCapacity: true) }
        if hoverOrderMatchesPaint {
            // A callback can commit without reordering. Retarget against this
            // tree before stepping the clock, just like a carried flip.
            syncHoverTracks(at: lastScaledAnimNow, cut: false, held: hoverHold.held)
            return
        }
        let away = !focusVisible && (pointerHasLeft || pointerPosition.x <= -9_000 || pointerPosition.y <= -9_000 ||
                                    isTouchInput || currentPointerTelemetry.kind == .touch)
        for flip in carriedInteraction {
            let id = flip.id
            guard let i = nodeIndexById[id], !subtreeExiting(i), scene.contains(id),
                  !(flip.on && away) else { continue }
            let node = flatNodes[i]
            let cold = node.el._cold
            if flip.on && !hoverAllowed(node) { continue }
            let target: Float = flip.on ? 1 : 0
            switch flip.kind {
            case .hover:
                if flip.on && !node.el.opensHoverScope { continue }
                let anim = hoverCurvesById[id].map { flip.on ? $0.enter : $0.exit }
                    ?? (flip.on ? .instant : Anim<Float>(curve: .tween(duration: 0.1, easing: .easeOut)))
                if readyHoverFromRest(id, to: target) {
                    let track = Self.hoverTrackId(id)
                    if flip.snapUnseen {
                        liveStore.snap(track, Self.hoverProp, to: target)
                    } else {
                        liveStore.set(track, Self.hoverProp, to: target, anim: anim, at: lastScaledAnimNow)
                    }
                }
                lastHoverTargetById[id] = target
            case .groupLit(let fallback):
                let motion = cold?.groupMotionAnims
                if flip.on && (motion == nil || (nearestHoverScope(above: i) == nil && !groupFocused(node))) {
                    continue
                }
                if !scene.store.has(id, Props.GROUP_LIT) {
                    if !flip.on { continue }
                    scene.set(id, Props.GROUP_LIT, 0)
                }
                let anim = motion.map { flip.on ? $0.enter : $0.exit } ?? fallback
                scene.store.set(id, Props.GROUP_LIT, to: target, anim: anim, at: scene.now)
            case .hoverScale, .groupScale:
                if flip.on && (isNodeDisabled(i) || reducedMotion || cxSettings.hostReducedMotion) { continue }
                if case .hoverScale = flip.kind {
                    if flip.on && cold?.hoverScale == nil { continue }
                    setInteractionScale(id, Props.HOVER_SCALE, factor: cold?.hoverScale ?? 1, active: flip.on,
                                        snap: false, held: false, curves: hoverCurvesById[id])
                } else {
                    let scope = nearestHoverScope(above: i)
                    if flip.on && (cold?.groupScale == nil || (scope == nil && !groupFocused(node))) { continue }
                    let curves = cold?.groupMotionAnims ?? scope.flatMap { hoverCurvesById[flatNodes[$0].nodeId] }
                        ?? hoverCurvesById[id]
                    setInteractionScale(id, Props.GROUP_SCALE, factor: cold?.groupScale ?? 1, active: flip.on,
                                        snap: false, held: false, curves: curves)
                }
            }
            if flip.on { hoverHold.trackActive(id) }
        }
        seedMountedGroupMotion()
    }

    /// Apply each previously active press and the two possible current
    /// targets before motion sampling, without scanning other controls.
    private func landCarriedPress(_ before: CarriedPress) {
        let capture = pressedPath ?? secondaryCapturedPath
        let tint = pressedTint?.path
        let reduce = reducedMotion || cxSettings.hostReducedMotion
        // The commit has already moved Scene to its event time. A newly
        // mounted press track must start alongside its tint, at the last
        // drawn sample, before this frame advances them together.
        var restoreTime: Double?
        func apply(_ i: Int) {
            let node = flatNodes[i]
            let id = node.nodeId
            guard scene.contains(id), !subtreeExiting(i) else { return }
            let contains: Bool
            if let (prior, inside) = before.secondary, id == prior {
                contains = inside
            } else if let (prior, inside) = before.tint, id == prior {
                contains = inside
            } else {
                contains = pressRestingContains(path: node.path, at: pointerPosition)
            }
            let down = isNodePressedVisually(node, restingContains: contains)
            if node.el.tracksPressTint {
                applyPressTint(node, pressed: down, at: lastScaledAnimNow, cut: false)
            }
            guard node.el.pressScaleFactor != nil || node.el._cold?.pressOffset != nil else { return }
            if !reduce, restoreTime == nil, lastScaledAnimNow < scene.now {
                restoreTime = scene.now
                scene.setTime(lastScaledAnimNow)
            }
            applyPressScale(node, isDown: down && !reduce, snap: reduce)
            applyPressOffset(node, isDown: down && !reduce, snap: reduce)
        }
        for k in hoverHold.activeTracks.indices {
            let id = hoverHold.activeTracks[k]
            if let i = nodeIndexById[id] { apply(i) }
        }
        func applyTarget(_ path: String?) {
            guard let path, let i = nodeByPath[path],
                  !hoverHold.activeTracks.contains(flatNodes[i].nodeId) else { return }
            apply(i)
        }
        applyTarget(capture)
        if tint != capture { applyTarget(tint) }
        if let restoreTime { scene.setTime(restoreTime) }
        var changed = false
        retainActiveInteractionTracks(changed: &changed)
    }

    /// Geometry still describes the old order until the next paint. A
    /// newly mounted action can already use its scope's hover target.
    private func seedMountedGroupMotion() {
        guard !layoutObservers.groupMotions.isEmpty,
              !hoverHold.activeTracksEmpty || focusVisible,
              !layoutObservers.hoverGroups.contains(where: { flatNodes[$0].el.isHoverAlone }) else { return }
        let away = !focusVisible && (pointerHasLeft || isTouchInput || currentPointerTelemetry.kind == .touch)
        for i in layoutObservers.groupMotions {
            let node = flatNodes[i]
            let id = node.nodeId
            guard let motion = node.el._cold?.groupMotionAnims, !scene.store.has(id, Props.GROUP_LIT),
                  scene.contains(id), !subtreeExiting(i), hoverAllowed(node) else { continue }
            let lit = !away && nearestHoverScope(above: i).map { hoverTarget(flatNodes[$0].nodeId) > 0 } == true
            guard lit || groupFocused(node) else { continue }
            hoverHold.trackActive(id)
            scene.set(id, Props.GROUP_LIT, 0)
            scene.store.set(id, Props.GROUP_LIT, to: 1, anim: motion.enter, at: scene.now)
        }
    }
}
