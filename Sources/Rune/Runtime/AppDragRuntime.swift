import Foundation

// MARK: - In-App Payload Drag Runtime Dispatch (`crates/rune/src/runtime/input/app_drag.rs`, upstream 08fd995bc + a3a375c81)

extension Runtime {
    // MARK: Press, move, release

    /// Arms a pending in-app drag on primary press-down over an app-drag source (`arm_app_drag`).
    internal func armAppDrag(path: String, origin: Vec2, threshold: Float) {
        let s = appDragState
        s.preview.armedRect = nodeByPath[path].flatMap(sourceDragRect)
        for effect in stepAppDrag(&s.phase, .arm(path: path, origin: origin, threshold: threshold)) {
            if case .finish(let id, let sourcePath, let outcome) = effect {
                s.store.clear(ifOwner: s.windowId, id: id)
                queueAppDrag(.end(path: sourcePath, outcome: outcome))
            }
        }
    }

    /// Advances a pending in-app drag on pointer movement. Returns `true` if the drag crossed
    /// `dragThreshold` and started, claiming the press (`step_pending_app_drag`).
    internal func stepPendingAppDrag(to at: Vec2, at now: Double) -> Bool {
        let s = appDragState
        guard s.isPending else { return false }
        var started = false
        for effect in stepAppDrag(&s.phase, .move(at: at)) {
            if case .requestStart(let path) = effect {
                started = tryStartAppDrag(path: path, at: at, now: now) || started
            }
        }
        return started
    }

    /// A touch hold can lift the payload before any movement. Declining
    /// sources leave the explicit ancestor hold or context menu eligible.
    internal func liftTouchAppDrag(at point: Vec2, now: Double) -> Bool {
        guard case .pending(let path, _, _) = appDragState.phase,
              pressedPath != nil, !pointerPositionLocked else { return false }
        pointerPosition = point
        guard tryStartAppDrag(path: path, at: point, now: now) else { return false }
        sync2921.pendingHaptics.push(.impact(.medium), at: now)
        return true
    }

    private func tryStartAppDrag(path: String, at: Vec2, now: Double) -> Bool {
        let s = appDragState
        guard let i = nodeByPath[path], !subtreeExiting(i), !isNodeDisabled(i),
              let spec = flatNodes[i].el.appDragSource,
              let payload = withTurnRead({ spec.payload?($0) }) else {
            _ = stepAppDrag(&s.phase, .declined)
            return false
        }
        let id = AppDragSessionStore.allocDragId()
        let sourceWindow = s.windowId
        let prepared = prepareAppDragPreview(index: i, at: at, spec: spec)
        s.handoff = captureAppDragHandoff(i, at: at, grab: s.preview.grab)
        s.observe(waker)
        s.store.publish(ActiveAppDrag(id: id, payload: payload, preview: spec.preview,
                                      sourceWindow: sourceWindow, sourcePath: path, prepared: prepared,
                                      grabOffset: s.preview.grab, sourceSize: s.preview.sourceSize,
                                      canDragOut: s.handoff?.canDragOut == true))
        s.endHandler = spec.onEnd
        let effects = stepAppDrag(&s.phase, .started(id: id, payload: payload, sourceWindow: sourceWindow))
        dropPressForAppDrag(at: now)
        for effect in effects {
            if case .notifyStart(let sourcePath, let payload) = effect {
                queueAppDrag(.start(path: sourcePath, payload: payload))
            }
        }
        queueAppDragHoverMove(id: id, payload: payload, at: at)
        return true
    }

    /// `drop_press`: a started payload drag owns the gesture, so its release fires no press.
    private func dropPressForAppDrag(at now: Double) {
        activeDrag = nil
        armedDragOut = nil
        endKitPressRepeat()
        pressedPath = nil
        pressedKey = nil
        pressedLink = nil
        pressedPointerInside = false
        inputMachines.currentDoubleClickPair = nil
        syncPressScale(at: cxSettings.scaledTime(at: now), cut: false)
    }

    /// Routes pointer motion over this window while an in-app drag is active in this UI thread,
    /// same window or cross-window (`app_drag_pointer_move`).
    internal func appDragPointerMove(to at: Vec2) {
        guard let active = appDragState.store.peek() else { return }
        appDragState.observe(waker)
        appDragState.preview.pointerLeft = false
        queueAppDragHoverMove(id: active.id, payload: active.payload, at: at)
    }

    private func queueAppDragHoverMove(id: AppDragId, payload: DragPayload, at: Vec2) {
        let s = appDragState
        if case .hoverMove(let prevId, let prevPayload, _)? = s.queue.last, prevId == id {
            s.queue[s.queue.count - 1] = .hoverMove(id: prevId, payload: prevPayload, at: at)
            return
        }
        queueAppDrag(.hoverMove(id: id, payload: payload, at: at))
    }

    /// Pointer left this window: clear any hovered in-app drop target here without cancelling the
    /// active cross-window drag session (`app_drag_pointer_leave`).
    internal func appDragPointerLeave() {
        let s = appDragState
        s.preview.pointerLeft = true
        s.queue.removeAll { $0.isHoverMove }
        if s.hasHover, !(s.queue.last?.isHoverLeave ?? false) {
            queueAppDrag(.hoverLeave)
        }
    }

    /// Handles primary button release while an in-app drag is pending or active in this UI
    /// thread. Returns `true` if the release was consumed by an active drag, preventing the
    /// ordinary press (`finish_app_drag_on_up`).
    internal func finishAppDragOnUp(at pos: Vec2) -> Bool {
        dragEdge.stop()
        let s = appDragState
        if s.isPending {
            _ = stepAppDrag(&s.phase, .release)
            return false
        }
        let outside = !appDragInViewport(pos)
        if let ids = s.phase.draggingIds {
            if s.store.take(ifId: ids.id) != nil {
                s.handoff = nil
                for effect in stepAppDrag(&s.phase, .release) {
                    if case .resolveLocalDrop(let id, let sourcePath, let payload) = effect {
                        queueAppDrag(.drop(id: id, payload: payload, at: pos, outside: outside,
                                           screen: screenPixels(at: pos), sourceWindow: s.windowId, sourcePath: sourcePath))
                    }
                }
            }
            return true
        }
        if let active = s.store.take() {
            queueAppDrag(.drop(id: active.id, payload: active.payload, at: pos, outside: outside,
                               screen: screenPixels(at: pos), sourceWindow: active.sourceWindow, sourcePath: active.sourcePath))
            return true
        }
        return false
    }

    // MARK: Cancel & Escape

    /// Cancels an active in-app drag (Escape, `cancelPointer`, modal open, or a new press).
    /// Returns `true` if an active drag was cancelled, consuming Escape (`cancel_app_drag_with`).
    @discardableResult
    internal func cancelAppDragWith(escaped: Bool) -> Bool {
        dragEdge.stop()
        let s = appDragState
        if s.isPending {
            if !escaped { _ = stepAppDrag(&s.phase, .cancel) }
            return false
        }
        if let ids = s.phase.draggingIds {
            guard s.store.clear(ifOwner: s.windowId, id: ids.id) else {
                appDragPointerLeave()
                return false
            }
            let effects = stepAppDrag(&s.phase, escaped ? .escape : .cancel)
            appDragPointerLeave()
            for effect in effects {
                if case .finish(_, let sourcePath, let outcome) = effect {
                    queueAppDrag(.end(path: sourcePath, outcome: outcome))
                }
            }
            return true
        }
        if escaped, let active = s.store.take() {
            appDragPointerLeave()
            s.store.pushPendingEnd(window: active.sourceWindow, id: active.id, outcome: .escaped)
            return true
        }
        if !escaped, s.hasHover {
            appDragPointerLeave()
        }
        return false
    }

    /// A modal that opened since the last frame cancels gestures, an in-app drag among them
    /// (`ModalEffect::CancelGestures` -> `cancel_drag`).
    internal func observeAppDragModal() {
        let s = appDragState
        let modal = activeModalPath
        defer { s.observedModalPath = modal }
        guard let modal, modal != s.observedModalPath else { return }
        if !s.isIdle || s.hasHover { cancelAppDragWith(escaped: false) }
    }

    // MARK: Frame reconciliation

    /// Reconciles cross-window drag outcomes and stale hovers, then runs this window's queued
    /// in-app drag actions (`sync_remote_app_drag` + `Action::AppDrag` in `frame.rs`). Free when
    /// this window is neither dragging nor hovering a drop target and has nothing queued.
    internal func flushAppDragFrameWork(at now: Double) {
        syncRemoteAppDrag()
        let s = appDragState
        guard !s.queue.isEmpty else { return }
        let actions = s.queue
        s.queue.removeAll(keepingCapacity: true)
        for action in actions {
            if insideFramePollOrInput && panicRecovery.caughtInFrame { break }
            _ = runAppDrag(action, at: now)
        }
    }

    /// `sync_remote_app_drag`.
    internal func syncRemoteAppDrag() {
        let s = appDragState
        if s.isIdle && !s.hasHover { return }
        if let hovered = s.hovered, !s.store.isActive(id: hovered.id) {
            appDragPointerLeave()
        }
        for (id, outcome) in s.store.drainPendingEnds(for: s.windowId) {
            for effect in stepAppDrag(&s.phase, .remoteFinished(id: id, outcome: outcome)) {
                if case .finish(_, let sourcePath, let outcome) = effect {
                    // On a compositor-managed drag the source may never see
                    // the physical release delivered to its target surface.
                    if primaryPointerHeld { releaseRemoteAppDragPointer(at: currentTime) }
                    queueAppDrag(.end(path: sourcePath, outcome: outcome))
                }
            }
        }
    }

    /// True when this window has a pending cross-window end outcome or a stale hover whose drag
    /// already ended in another window (`has_app_drag_pending`).
    internal var hasAppDragPending: Bool {
        let s = appDragState
        if let drawn = s.preview.drawnId, !s.store.isActive(id: drawn) { return true }
        if appDragViewDirty { return true }
        if s.isIdle && !s.hasHover { return false }
        if let hovered = s.hovered, !s.store.isActive(id: hovered.id) { return true }
        return s.store.hasPendingEnds(for: s.windowId)
    }

    /// Whether this window has in-app drag actions waiting for the next frame.
    internal var hasQueuedAppDragActions: Bool { !appDragState.queue.isEmpty }

    internal func queueAppDrag(_ action: AppDragAction) {
        appDragState.queue.append(action)
    }

    // MARK: Public queries (`Runtime::is_app_dragging`, `active_app_drag`, `app_drag_hovered`)

    /// Whether an in-app payload drag session is currently active in this process's UI thread
    /// (`Runtime::is_app_dragging`).
    public func isAppDragging() -> Bool {
        appDragState.store.isGloballyActive
    }

    /// Read-only snapshot of the currently active in-app payload drag session, if any
    /// (`Runtime::active_app_drag`).
    public func activeAppDrag() -> ActiveAppDragInfo? {
        appDragState.store.activeInfo(at: appDragWindowPointer)
    }

    /// Key (or path when unkeyed) of the currently hovered in-app drop target in this window
    /// (`Runtime::app_drag_hovered`).
    public func appDragHovered() -> String? {
        guard let hovered = appDragState.hovered else { return nil }
        return nodeByPath[hovered.path].flatMap { flatNodes[$0].key } ?? hovered.path
    }

    // MARK: Cross-window host entry points (`window/host/events/window/pointer.rs`)

    /// Whether this window owns the currently active in-app payload drag (`owns_active_app_drag`).
    internal var ownsActiveAppDrag: Bool {
        guard let ids = appDragState.phase.draggingIds else { return false }
        return appDragState.store.isActive(id: ids.id)
    }

    /// Whether this window currently tracks a hovered in-app drop target (`has_app_drag_hover`).
    internal var hasAppDragHover: Bool { appDragState.hasHover }

    /// Desktop pixel coordinates for logical point `point` when this window owns an active in-app
    /// drag and `point` lies outside its viewport (`app_drag_outside_screen_point`).
    internal func appDragOutsideScreenPoint(_ point: Vec2) -> (Int32, Int32)? {
        guard ownsActiveAppDrag, !appDragInViewport(point) else { return nil }
        return screenPixels(at: point)
    }

    /// Last pointer position in desktop pixels while this window owns an active in-app drag
    /// outside its bounds (`host_app_drag_last_outside_screen`).
    internal func appDragLastOutsideScreenPoint() -> (Int32, Int32)? {
        guard let p = pointer() else { return nil }
        return appDragOutsideScreenPoint(p)
    }

    /// Maps desktop pixel coordinates into this window's logical points when they lie inside its
    /// viewport and the window's desktop origin is known (`window_point_from_screen`).
    internal func windowPointFromScreen(_ sx: Int32, _ sy: Int32) -> Vec2? {
        guard let (px, py) = screenPixels(at: Vec2(0, 0)) else { return nil }
        let s = inputScale()
        guard s > 0 else { return nil }
        let p = Vec2(Float(Int64(sx) - Int64(px)) / s, Float(Int64(sy) - Int64(py)) / s)
        return appDragInViewport(p) ? p : nil
    }

    /// Delivers a cross-window in-app drag move or release at desktop pixels `(sx, sy)` from the
    /// window that owns the drag; returns whether this window took it. A point outside this window
    /// clears any hover it still shows (`host_deliver_cross_window_app_drag`, minus the host's
    /// shown-window check and redraw request).
    @discardableResult
    internal func deliverCrossWindowAppDrag(screenX sx: Int32, screenY sy: Int32, release: Bool, at now: Double) -> Bool {
        if let p = windowPointFromScreen(sx, sy) {
            if release {
                pointerUp(at: p, button: .primary, mods: .none, at: now)
            } else {
                pointerMove(to: p, at: now)
            }
            return true
        }
        if hasAppDragHover || appDragPreviewRect() != nil {
            pointerLeave(at: now)
        }
        return false
    }

    /// `in_viewport`.
    internal func appDragInViewport(_ p: Vec2) -> Bool {
        p.x >= 0 && p.y >= 0 && p.x < viewport.x && p.y < viewport.y
    }

    // MARK: Action dispatch (`run_app_drag`)

    @discardableResult
    internal func runAppDrag(_ action: AppDragAction, at now: Double) -> Bool {
        switch action {
        case .start(let path, let payload):
            logEvent("app-drag-start \(path)")
            guard let f = nodeByPath[path].flatMap({ flatNodes[$0].el.appDragSource?.onStart }) else { return false }
            var tx = makeTx(at: now, sourcePath: path)
            invokeInputHandler(&tx) { state, tx in f(&state, payload, &tx) }
            applyTx(tx, at: now, liveOnlyLabel: "onPayloadDragStart")
            return true
        case .hoverMove(let id, let payload, let at):
            guard appDragState.store.isActive(id: id) else { return clearAppDragHover(at: now) }
            return updateAppDragHover(id: id, payload: payload, at: at, now: now)
        case .hoverLeave:
            return clearAppDragHover(at: now)
        case .drop(let id, let payload, let at, let outside, let screen, let sourceWindow, let sourcePath):
            let chain = outside ? [] : appDropHitChain(at: at)
            let target = appDropTargetInChain(chain, payload: payload, forDrop: true)
            // The drop handler may inspect the last hover state to determine
            // an insertion slot. Send the terminal leave after the drop.
            var ran = false
            let outcome: PayloadDragOutcome
            if outside {
                logEvent("app-drag-release-outside")
                outcome = .releasedOutside(screen: screen)
            } else if let ti = target, let dropFn = flatNodes[ti].el.appDropTarget?.drops.handler(for: payload.typeId) {
                let point = appDragPointerEvent(ti, at)
                logEvent("app-drag-drop \(flatNodes[ti].path)")
                var tx = makeTx(at: now, source: ti)
                invokeInputHandler(&tx) { state, tx in dropFn.call(&state, payload, point, &tx) }
                applyTx(tx, at: now, liveOnlyLabel: "onPayloadDrop")
                ran = true
                outcome = .dropped
            } else {
                outcome = .cancelled
            }
            ran = clearAppDragHover(at: now) || ran
            if sourceWindow == appDragState.windowId {
                ran = deliverAppDragEnd(path: sourcePath, outcome: outcome, at: now) || ran
            } else {
                appDragState.store.pushPendingEnd(window: sourceWindow, id: id, outcome: outcome)
            }
            return ran
        case .end(let path, let outcome):
            var ran = clearAppDragHover(at: now)
            ran = deliverAppDragEnd(path: path, outcome: outcome, at: now) || ran
            return ran
        }
    }

    /// Drop-hit chain at `at`: the topmost drop target or interactive element there, its allowed
    /// ancestors, then the modal or app root (`drop_hit_chain`). Empty outside the viewport or
    /// where an open modal blocks the point.
    internal func appDropHitChain(at: Vec2?) -> [Int] {
        var start: Int?
        if let p = at {
            guard appDragInViewport(p), !appDragModalBlocks(p) else { return [] }
            start = hitTestDetailed(at: p, canRepaintDuringQuery: true, predicate: { node in
                node.el.appDropTarget != nil || node.el.handlers.drop != nil || self.isInteractivePickTarget(node.index)
            })?.node.index
        }
        let root: Int? = activeModalPath.flatMap { nodeByPath[$0] }
            ?? (flatNodes.isEmpty ? nil : playgroundAppRootNodeIndex())
        var chain: [Int] = []
        var cur = start
        while let i = cur, flatNodes.indices.contains(i) {
            if hoverAllowed(i) && !subtreeExiting(i) { chain.append(i) }
            cur = flatNodes[i].parentIndex
        }
        if let root, flatNodes.indices.contains(root), hoverAllowed(root), !subtreeExiting(root), !chain.contains(root) {
            chain.append(root)
        }
        return chain
    }

    /// `modal_blocking_point`: an open modal swallows points outside its members.
    private func appDragModalBlocks(_ p: Vec2) -> Bool {
        guard activeModalPath != nil else { return false }
        return !modalMemberPaths.contains { path in
            if let geom = hitGeometryByPath[path], geom.contains(p) { return true }
            if let r = presentedRectByPath[path] ?? nodeByPath[path].map({ flatNodes[$0].targetRect }) {
                return halfOpenContains(r, p)
            }
            return false
        }
    }

    private func appDropTargetInChain(_ chain: [Int], payload: DragPayload, forDrop: Bool) -> Int? {
        chain.first { i in
            guard !isNodeDisabled(i), let spec = flatNodes[i].el.appDropTarget else { return false }
            return withTurnRead { model in
                forDrop ? spec.acceptsForDrop(model, payload) : spec.acceptsForHover(model, payload)
            }
        }
    }

    /// `pointer_event(i, x, y)`: element-local coordinates of window point `at` over node `i`.
    private func appDragPointerEvent(_ i: Int, _ at: Vec2) -> PointerEvent {
        let node = flatNodes[i]
        let scale = max(1e-4, node.inheritedScale)
        let rect: MotionRect
        let local: Vec2
        if let geom = hitGeometryByPath[node.path] {
            rect = geom.rect
            let unturned = geom.unturnedLocalPoint(for: at) ?? at
            local = Vec2((unturned.x - rect.x) / scale, (unturned.y - rect.y) / scale)
        } else {
            rect = presentedRectByPath[node.path] ?? node.targetRect
            local = Vec2((at.x - rect.x) / scale, (at.y - rect.y) / scale)
        }
        return PointerEvent(
            x: local.x,
            y: local.y,
            windowX: at.x,
            windowY: at.y,
            w: max(0, node.targetRect.width),
            h: max(0, node.targetRect.height),
            pressing: primaryPointerHeld || secondaryPointerHeld
        )
    }

    private func updateAppDragHover(id: AppDragId, payload: DragPayload, at: Vec2, now: Double) -> Bool {
        let s = appDragState
        let chain = appDropHitChain(at: at)
        let nextIdx = appDropTargetInChain(chain, payload: payload, forDrop: false)
        let nextPath = nextIdx.map { flatNodes[$0].path }
        let sameTarget = s.hovered.map { $0.id == id && nextPath == $0.path } ?? false

        if sameTarget {
            guard let ti = nextIdx else { return false }
            let onHover = flatNodes[ti].el.appDropTarget?.onHover
            s.hovered?.onHover = onHover
            guard let f = onHover else { return false }
            let ev = PayloadHover(id: id, phase: .over, point: appDragPointerEvent(ti, at), payload: payload)
            var tx = makeTx(at: now, source: ti)
            invokeInputHandler(&tx) { state, tx in f(&state, ev, &tx) }
            applyTx(tx, at: now, liveOnlyLabel: "onPayloadHover")
            return true
        }

        var ran = clearAppDragHover(at: now)
        guard let ti = nextIdx else { return ran }
        let onHover = flatNodes[ti].el.appDropTarget?.onHover
        s.hovered = AppDragState<State>.Hovered(path: flatNodes[ti].path, id: id, payload: payload, onHover: onHover)
        if let f = onHover {
            let ev = PayloadHover(id: id, phase: .enter, point: appDragPointerEvent(ti, at), payload: payload)
            var tx = makeTx(at: now, source: ti)
            invokeInputHandler(&tx) { state, tx in f(&state, ev, &tx) }
            applyTx(tx, at: now, liveOnlyLabel: "onPayloadHover")
            ran = true
        }
        return ran
    }

    private func clearAppDragHover(at now: Double) -> Bool {
        let s = appDragState
        guard let old = s.hovered else { return false }
        s.hovered = nil
        let live = nodeByPath[old.path].flatMap { flatNodes[$0].el.appDropTarget?.onHover }
        guard let f = live ?? old.onHover else { return false }
        let ev = PayloadHover(id: old.id, phase: .leave, point: nil, payload: old.payload)
        var tx = makeTx(at: now, sourcePath: old.path)
        invokeInputHandler(&tx) { state, tx in f(&state, ev, &tx) }
        applyTx(tx, at: now, liveOnlyLabel: "onPayloadHover")
        return true
    }

    private func deliverAppDragEnd(path: String, outcome: PayloadDragOutcome, at now: Double) -> Bool {
        logEvent("app-drag-end \(outcome) \(path)")
        let s = appDragState
        if s.isIdle {
            s.preview.clearSession()
            s.handoff = nil
        }
        let fallback = s.endHandler
        s.endHandler = nil
        let live = nodeByPath[path].flatMap { flatNodes[$0].el.appDragSource?.onEnd }
        guard let f = live ?? fallback else { return false }
        var tx = makeTx(at: now, sourcePath: path)
        invokeInputHandler(&tx) { state, tx in f(&state, outcome, &tx) }
        applyTx(tx, at: now, liveOnlyLabel: "onPayloadDragEnd")
        return true
    }
}
