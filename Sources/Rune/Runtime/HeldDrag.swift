import RuneMotion

extension Runtime {
    private func acceptsHeldDrag(_ node: borrowing FlatNode, button: PointerButton) -> Bool {
        let handlers = node.el.handlers
        if handlers.onDrag == nil { return false }
        if button != .primary && handlers.pointerButtons?.accepts(button) != true { return false }
        if inputMachines.osDragSupported && (handlers.dragOut != nil || node.el.attachedDragOutItem != nil) {
            return false
        }
        return button != .primary || node.el.appDragSource?.payload == nil
    }

    /// Follow a keyed control through a sibling insertion in an unkeyed
    /// parent. A duplicate match or another live owner cannot inherit the
    /// original control's capture.
    func rebindHeldPress(previousByPath: [String: Int]) {
        guard let old = pressedPath ?? longPress.active?.path,
              nodeByPath[old] == nil else { return }
        let longDrag = pressedPath == nil
        let dragging = activeDrag?.callbacks != nil
        var replacement: String?
        for node in flatNodes {
            guard SelectionMath.sameKeyedPath(old, node.path) else { continue }
            if longDrag {
                guard node.el.handlers.onLongPressDrag != nil else { continue }
            } else if dragging && !acceptsHeldDrag(node, button: pressedButton) {
                continue
            }
            guard replacement == nil else { return }
            replacement = node.path
        }
        guard let next = replacement, previousByPath[next] == nil else { return }
        if pressedPath == old {
            pressedPath = next
            if pressingObservation?.path == old { pressingObservation?.path = next }
            if activeDrag?.path == old { activeDrag?.path = next }
            kitHooks.pressRepeat.rebind(from: old, to: next)
            appDragState.rebindPath(old, next)
        }
        if longPress.mouse?.path == old { longPress.mouse?.path = next }
        if longPress.touch?.path == old { longPress.touch?.path = next }
        if longPress.active?.path == old { longPress.active?.path = next }
        gestureBridge.rebindPath(from: old, to: next)
        hoverHold.hoverDirty = true
    }

    /// Consume only this transaction's checks for a clean update. A frame
    /// consumes all the remaining checks after layout, including remounts.
    @discardableResult
    func armHeldDragRechecks(since start: Int = 0, at now: Double) -> Bool {
        guard start < kitHooks.heldDragRechecks.count else { return false }
        defer { kitHooks.heldDragRechecks.removeSubrange(start...) }
        guard let drag = activeDrag, drag.callbacks != nil, pressedPath == drag.path,
              let i = nodeByPath[drag.path], hoverAllowed(i), !subtreeExiting(i), !isNodeDisabled(i),
              acceptsHeldDrag(flatNodes[i], button: drag.button) else { return false }
        let path = drag.path
        let key = flatNodes[i].key
        guard kitHooks.heldDragRechecks[start...].contains(where: {
            matchesAuthoredKey(path, $0) || selectsElementSelector($0, path: path, key: key)
        }) else { return false }
        kitHooks.deferFirstRepeat = false
        _ = kitHooks.pressRepeat.step(.arm(path: path, due: now))
        return true
    }

    /// Captures just the active actions. Keeping the original element here
    /// would retain every child and its handlers for the lifetime of the drag.
    struct HeldDragCallbacks {
        let direction: Direction
        let action: (inout State, inout Drag, inout Tx) -> Void
        let end: ((inout State, Bool, inout Tx) -> Void)?

        init?(_ node: borrowing FlatNode) {
            guard let body = node.el.handlers.onDrag else { return nil }
            action = node.el.handlers.mutableDrag ?? { state, sample, tx in body(&state, sample, &tx) }
            end = node.el.handlers.onDragEnd
            direction = node.flow == .rtl ? .rtl : .ltr
        }
    }

    /// An unmounted row still owns capture while its key belongs to an
    /// active list. Removing the row or one of its mounted controls ends it.
    func virtualDragAlive(_ path: String) -> Bool {
        for (root, list) in virtualLists {
            guard let i = nodeByPath[root], hoverAllowed(i), !subtreeExiting(i),
                  let row = list.rowPlaces.row(containing: path, below: root),
                  !list.isMounted(row.rowIndex) else { continue }
            return true
        }
        return false
    }

    func syncDragCaptures(at now: Double) {
        if let edge = sync2921.activeEdgeDrag, edge.started {
            if let i = nodeByPath[edge.path], hoverAllowed(i), !subtreeExiting(i), !isNodeDisabled(i),
               let fresh = flatNodes[i].el.handlers.edgeDrags[edge.edge] {
                sync2921.activeEdgeDrag?.handler = fresh.handler
            } else {
                cancelActiveEdgeDrag(at: now)
            }
        }
        guard let drag = activeDrag, !drag.isTextSelectionDrag else { return }
        if let i = nodeByPath[drag.path], hoverAllowed(i), !subtreeExiting(i), !isNodeDisabled(i),
           acceptsHeldDrag(flatNodes[i], button: drag.button),
           let fresh = HeldDragCallbacks(flatNodes[i]) {
            activeDrag?.callbacks = fresh
            return
        }
        if !virtualDragAlive(drag.path) {
            _ = cancelActiveDrag(at: drag.lastWindow, time: now)
        }
    }

    /// Returns whether the callback explicitly requested live-only work.
    /// Use the last live action for a cancelled .up or an offscreen virtual row.
    @discardableResult
    func sendHeldDrag(
        _ drag: DragSession, _ callbacks: HeldDragCallbacks, phase: DragPhase,
        window p: Vec2, mods: Mods, at now: Double,
        cancelled: Bool = false, escaped: Bool = false, syntheticLocal: Vec2? = nil
    ) -> Bool {
        var tx = makePressTx(at: now, button: drag.button, source: nodeByPath[drag.path])
        let sampleTime = inputClock(at: drag.telemetry.kind == .touch && !tx.isDragRepeat ? nowClock() : now)
        if phase == .up, let end = callbacks.end {
            // Swift's separate end action replaces the final drag sample.
            let traceTiming = beginInteraction("on_drag_end", 2, drag.path)
            defer { endInteraction(traceTiming) }
            invokeInputHandler(&tx, element: drag.path) { state, tx in end(&state, cancelled, &tx) }
        } else {
            let sx = abs(drag.startScale.x) > 1e-6 ? drag.startScale.x : 1
            let sy = abs(drag.startScale.y) > 1e-6 ? drag.startScale.y : 1
            var sample = Drag(
                window: p,
                local: syntheticLocal ?? Vec2((p.x - drag.startElementOrigin.x) / sx, (p.y - drag.startElementOrigin.y) / sy),
                delta: Vec2(p.x - drag.startWindow.x, p.y - drag.startWindow.y),
                startLocal: drag.startLocal,
                size: drag.elementSize,
                clicks: drag.clicks,
                mods: mods,
                phase: phase,
                isCancelled: cancelled,
                isEscaped: escaped,
                screen: screenPixels(at: p),
                direction: callbacks.direction
            ).withTelemetry(dragTelemetry(drag.telemetry))
            let externalTime = syntheticLocal == nil ? pointerTelemetry.touchEventTime : nil
            drag.history?.prepare(&sample, eventTime: externalTime, now: sampleTime)
            let traceTiming = beginInteraction("on_drag", 2, drag.path)
            defer { endInteraction(traceTiming) }
            invokeInputHandler(&tx, element: drag.path) { state, tx in callbacks.action(&state, &sample, &tx) }
            drag.history?.store(sample)
            if phase == .move, !tx.askedMotion, !tx.liveOnlyRequested { tx.instant() }
        }
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, liveOnlyLabel: "onDrag")
        if phase == .move { armKitDragRepeatIfRequested(tx, path: drag.path, now: sampleTime) }
        return tx.liveOnlyRequested
    }
}
