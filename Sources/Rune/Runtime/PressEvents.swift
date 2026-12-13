import RuneMotion

extension Runtime {
    /// A queued begin and end share one token even if the same path is
    /// pressed again before the frame. Only a delivered begin needs an end.
    final class PressingObservation {
        var path: String
        var handler: (inout State, Bool, inout Tx) -> Void
        let activation: PressActivation?
        var delivered = false

        init(path: String, activation: PressActivation?,
             handler: @escaping (inout State, Bool, inout Tx) -> Void) {
            self.path = path
            self.handler = handler
            self.activation = activation
        }
    }

    enum PendingPressEvent {
        case began(PressingObservation)
        case ended(PressingObservation, observed: Bool)
        case modified(String, Mods, PointerEvent, PressActivation?)
        case largeContent(NodeId, String, PointerEvent?)
    }

    private func enabledPressTarget(_ i: Int) -> Bool {
        flatNodes.indices.contains(i) && hoverAllowed(i) && !subtreeExiting(i) && !isNodeDisabled(i)
    }

    func beginPressingObservation(path: String) {
        endPressingObservation()
        guard let i = nodeByPath[path],
              let handler = flatNodes[i].el.handlers.onPressingChange,
              enabledPressTarget(i) else { return }
        let observation = PressingObservation(path: path, activation: pressActivations.held(.primary),
                                              handler: handler)
        pressingObservation = observation
        pendingPressEvents.append(.began(observation))
    }

    func endPressingObservation(observed: Bool = false) {
        guard let observation = pressingObservation else { return }
        pressingObservation = nil
        pendingPressEvents.append(.ended(observation, observed: observed))
    }

    /// Commit can move a keyed control, replace its closure, disable it,
    /// or remove it entirely. Keep only the last handler, never the subtree.
    func syncPressingObservation() {
        guard let observation = pressingObservation else { return }
        guard pressedPath == observation.path, let i = nodeByPath[observation.path],
              enabledPressTarget(i) else {
            endPressingObservation(observed: true)
            return
        }
        if let handler = flatNodes[i].el.handlers.onPressingChange {
            observation.handler = handler
        }
    }

    private func deliverPressing(_ observation: PressingObservation, _ value: Bool,
                                  observed: Bool, at now: Double) {
        let index = nodeByPath[observation.path]
        if value {
            guard let index, enabledPressTarget(index),
                  let handler = flatNodes[index].el.handlers.onPressingChange else {
                if pressingObservation === observation { pressingObservation = nil }
                return
            }
            observation.handler = handler
        } else {
            guard observation.delivered else { return }
            if let index, let handler = flatNodes[index].el.handlers.onPressingChange {
                observation.handler = handler
            }
        }
        observation.delivered = value
        var tx = makeTx(at: now, source: index, sourcePath: observation.path)
        tx.pressActivationValue = observed ? nil : observation.activation
        tx.pressPointValue = nil
        let timing = beginInteraction("on_pressing_change", 2, observation.path)
        invokeInputHandler(&tx, element: observation.path) { state, tx in observation.handler(&state, value, &tx) }
        endInteraction(timing)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
    }

    func drainPressEvents(at now: Double) {
        guard !pendingPressEvents.isEmpty else { return }
        let batch = pendingPressEvents
        pendingPressEvents.removeAll(keepingCapacity: true)
        for event in batch {
            switch event {
            case .began(let observation):
                deliverPressing(observation, true, observed: false, at: now)
            case .ended(let observation, let observed):
                deliverPressing(observation, false, observed: observed, at: now)
            case let .largeContent(id, path, sample):
                guard let i = nodeByPath[path], enabledPressTarget(i), flatNodes[i].nodeId == id else { continue }
                let prior = sync2921.activePressPointForTx
                sync2921.activePressPointForTx = sample
                defer { sync2921.activePressPointForTx = prior }
                _ = dispatchPointerClick(flatNodes[i], press: (sample ?? PointerEvent(touch: true)).window(),
                                         at: now, touchTap: true, synthetic: true)
            case let .modified(path, mods, point, activation):
                guard let i = nodeByPath[path], enabledPressTarget(i),
                      let handler = flatNodes[i].el.handlers.matchingModifiedPress(mods, on: keyPlatform) else { continue }
                logInputEvent("modified press \(path)")
                var tx = makeTx(at: now, button: .primary, mods: mods, source: i)
                tx.pressWasTouchTap = point.touch
                tx.pressPointValue = point
                tx.pressActivationValue = activation
                let timing = beginInteraction("on_press_with", 3, path)
                invokeInputHandler(&tx, element: path, handler.action())
                endInteraction(timing)
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
            }
        }
    }

    /// A failed callback cannot safely enter another user handler on the
    /// same stack. Keep only the ends paired with an already-observed true
    /// and deliver them as passive observations on the next action drain.
    func clearPointerForStage() {
        let active = pressingObservation
        pressingObservation = nil
        let pending = pendingPressEvents
        pendingPressEvents.removeAll(keepingCapacity: true)
        for case let .ended(observation, _) in pending where observation.delivered {
            pendingPressEvents.append(.ended(observation, observed: true))
        }
        if let active, active.delivered {
            pendingPressEvents.append(.ended(active, observed: true))
        }
    }

    /// Run only outstanding ends before invalidating the old stage's lifted
    /// state. Undelivered begins and queued activations leave with that stage.
    func finishPressingForStage(at now: Double) {
        let active = pressingObservation
        pressingObservation = nil
        let batch = pendingPressEvents
        pendingPressEvents.removeAll(keepingCapacity: true)
        for case .ended(let observation, _) in batch {
            deliverPressing(observation, false, observed: true, at: now)
        }
        if let active { deliverPressing(active, false, observed: true, at: now) }
    }

    /// Climb the top hit's ancestors only. A sibling behind that hit, an
    /// interactive child, or an enclosing modal must not leak the chord.
    func modifiedPressTarget(at point: Vec2, mods: Mods) -> Int? {
        guard !mods.isEmpty else { return nil }
        var current = hitTest(at: point, predicate: { self.admitsNodeHit($0) })?.node.index
        while let i = current {
            guard enabledPressTarget(i) else { return nil }
            let node = flatNodes[i]
            let el = node.el
            let handlers = el.handlers
            if handlers.matchingModifiedPress(mods, on: keyPlatform) != nil { return i }
            if handlers.hasPress || handlers.onDoubleClick != nil || handlers.onPointerDown != nil ||
                handlers.onDrag != nil || handlers.dragOut != nil || el.attachedDragOutItem != nil ||
                el.appDragSource != nil || handlers.pointerLockHandler != nil || handlers.hasLongPress ||
                el.isModal || el.hasEditLens || el.role == .textInput || (el.role == .button && el.explicitHit) ||
                el.isWindowDrag || el.noWindowDrag || isLineWidgetChild(node) ||
                (hasActiveTextLinks(el) && linkIndex(atPath: node.path, at: point) != nil) {
                return nil
            }
            current = node.parentIndex
        }
        return nil
    }

    func startModifiedPress(on index: Int, at position: Vec2, mods: Mods, touch: Bool) {
        inputMachines.firstDoubleClick = nil
        inputMachines.currentDoubleClickPair = nil
        inputMachines.pressClicks.clear()
        kitHooks.titlebar.otherPress()
        pressedLink = nil
        clickCount = 1
        lastClickTime = -.infinity
        inputMachines.pressedWindowPoint = position
        inputMachines.pressedStillInside = true
        let node = flatNodes[index]
        holdPress(path: node.path, key: node.key, button: .primary, touch: touch, modified: mods)
    }
}
