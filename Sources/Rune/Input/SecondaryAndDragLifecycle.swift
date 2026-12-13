import Foundation

// MARK: - Event Markers, Drag Lifecycle & Secondary Capture (`event_log.rs`, `secondary.rs`, `pointer.rs`, `drag_out_host.rs`)

internal enum RuntimeEventLog {
    static let capacity = 512

    static func push(_ events: inout [String], _ event: String) {
        if events.count >= capacity {
            events.removeFirst(capacity / 2)
        }
        events.append(event)
    }
}

extension Runtime {
    /// Indicates an active trace stream reading input markers (`Runtime::trace_channels`).
    public var traceChannelsActive: Bool {
        get { inputMachines.traceChannelsActive }
        set { inputMachines.traceChannelsActive = newValue }
    }

    internal func logInputEvent(_ event: @autoclosure () -> String) {
        logEvent(event())
    }

    // MARK: - Runtime Inspection & Pointer Utilities

    /// Whether an element currently owns keyboard focus (`Runtime::has_focus`).
    public func hasFocus() -> Bool {
        focusedPath != nil
    }

    /// Whether a primary or secondary press is currently held (`Runtime::pressing`).
    public func pressing() -> Bool {
        inputTextDrag != nil || pressedPath != nil || longPress.active != nil || inputMachines.secondaryCapture.isHeld || gestureBridge.hasMouse
    }

    /// Current pointer coordinates in logical window points, or `nil` when outside (`Runtime::pointer`).
    public func pointer() -> Vec2? {
        guard pointerPosition.x > -9000, pointerPosition.y > -9000 else { return nil }
        return pointerPosition
    }

    /// Whether an external drag, including a text-only drag, is over this window.
    public func draggingFiles() -> Bool {
        fileDragSession.overId != nil
    }

    /// Delivers a repeated logical key event (`Runtime::repeat_key`).
    @discardableResult
    public func repeatKey(_ ev: KeyEvent, at now: Double) -> Bool {
        keyDown(ev, isRepeat: true, at: now)
    }

    /// Enables or disables host outbound OS drag support (`Runtime::set_os_drag`).
    public func setOsDrag(_ supported: Bool) {
        inputMachines.osDragSupported = supported
    }

    public var osDragSupported: Bool {
        inputMachines.osDragSupported
    }

    /// Sink used by the platform host to enqueue completed OS drag outcomes.
    public func dragEndSink() -> DragEndSink {
        inputMachines.dragEndSink
    }

    /// Queue a completed OS drag outcome from the platform host to drain on the next `frame`.
    public func queueDragEnd(path: String? = nil, _ outcome: DragOutcome) {
        inputMachines.dragEndSink.push(path: path, outcome)
    }

    /// Whether an outbound OS drag completion is pending (`Runtime::drag_ends_pending`).
    public var dragEndsPending: Bool {
        !inputMachines.dragEndSink.isEmpty || hasAppDragPending
    }

    // MARK: - Pointer Leave, Window Move, Cancel & Lost Release

    /// Leaves the window without discarding an active capture (`Runtime::pointer_leave`).
    public func pointerLeave(at now: Double = 0.0) {
        kitHooks.titlebar.leave()
        dragEdge.stop()
        clearWindowPointer()
        longPress.mouse = nil
        if pointerPositionLocked { return }
        if handoffInputTextDrag(at: pointerPosition, now: now) { return }
        let inputMark = beginInputDispatch(at: now)
        defer { endInputDispatch(inputMark) }
        if pressing() {
            wheelLost()
            inputMachines.pressedLeft = true
            endLinkHover(at: now)
        } else {
            pointerExit(at: now)
        }
        if appDragState.hasHover || appDragState.store.isGloballyActive {
            appDragPointerLeave()
        }
    }

    internal func leaveAfterRelease(at now: Double) {
        guard inputMachines.pressedLeft, !pressing() else { return }
        inputMachines.pressedLeft = false
        pointerExit(at: now)
    }

    /// Drag completion and press handlers can update the model. Only then
    /// should newly exposed hover observers see it, once per release.
    func restoreHoverAfterRelease(at now: Double, left: Bool) {
        if left {
            inputMachines.pressedLeft = true
            leaveAfterRelease(at: now)
        } else if pointerPosition.x > -9000 && pointerPosition.y > -9000 {
            _ = refreshHover(at: now, isPointerEvent: true, updateHoverHighlight: false)
            updateLinkHover(at: pointerPosition, at: now)
        }
    }

    /// Cancels all held pointer, drag, edge-drag, pointer-lock, secondary, touch, and file-drop captures (`Runtime::cancel_pointer`).
    public func cancelPointer(at now: Double = 0.0) {
        cancelTouchCaptures(at: now)
        cancelGestureArena(invalidatePending: true)
        cancelBuiltInPointer(at: now)
    }

    internal func cancelBuiltInPointer(at now: Double) {
        inputMachines.controlClick = .ordinary
        defer { pressActivations.cancel() }
        longPress.mouse = nil
        cancelTouchHold()
        cancelLongPressDrag(at: now)
        if let finger = slice2State.touchFinger {
            finishTouchKeyboardDismiss(cancelled: true)
            slice2State.touchFinger = nil
            if finger.mode == .selectDrag { endHoldSelectionDrag(at: finger.position, cancelled: true, at: now) }
            applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: finger.mode.scroll, velocity: 0)), at: now)
        }
        _ = releasePointerLock(at: now)
        cancelActiveEdgeDrag(at: now)
        slice2State.autoscroll.cancel()
        _ = cancelActiveDrag(at: nil, time: now)
        armedDragOut = nil
        pendingDragOutStart = nil
        cancelUntakenDragOuts()
        pressedPath = nil
        pressedKey = nil
        pressedLink = nil
        primaryPointerHeld = false
        sync2921.activePressPointForTx = nil
        cancelTouchMulti(at: now, includingTrackpad: true)
        inputMachines.pressClicks.clear()
        selectionState.armedForDrift = nil
        // The run of presses on selectable text stays: `cancel_pointer` leaves
        // `selectable.presses` as it is (`pointer.rs::cancel_pointer`).
        inputMachines.firstDoubleClick = nil
        inputMachines.currentDoubleClickPair = nil
        inputMachines.secondaryCapture = .up
        inputMachines.pressedLeft = false
        pressedButton = .primary
        pressedPointerInside = false
        pressedTint = nil
        pointerExit(at: now)
        dragFilesLeave(at: now)
    }

    /// Shifts window-relative pointer & drag origin after the window moved `(dx, dy)` (`Runtime::window_moved`).
    public func windowMoved(dx: Float, dy: Float) {
        gestureBridge.windowMoved(dx: dx, dy: dy)
        if pointerPosition.x > -9000, pointerPosition.y > -9000 {
            pointerPosition = Vec2(pointerPosition.x - dx, pointerPosition.y - dy)
        }
        if var drag = activeDrag {
            drag.startWindow = Vec2(drag.startWindow.x - dx, drag.startWindow.y - dy)
            activeDrag = drag
        }
        if let pt = inputMachines.pressedWindowPoint {
            inputMachines.pressedWindowPoint = Vec2(pt.x - dx, pt.y - dy)
        }
    }

    /// Ends a primary drag whose button-up was lost by the platform (`Runtime::pointer_release_lost`).
    public func pointerReleaseLost(at pos: Vec2, at now: Double = 0.0) {
        if inputMachines.controlClick == .secondary {
            secondaryAbandon()
            _ = cancelActiveDrag(at: pos, time: now)
            return
        }
        inputMachines.controlClick = .ordinary
        if gestureBridge.hasMouse, arenaSample(kind: .cancel, at: pos, time: now, touch: false) {
            pressActivations.end(.primary)
            return
        }
        longPress.mouse = nil
        if cancelLongPressDrag(at: now) { return }
        let movedPastSlop = (activeDrag?.movedBeyondSlop ?? false)
            || (inputMachines.pressedWindowPoint.map { !inputMachines.insideHeldSlop($0, pos) } ?? false)
        let left = inputMachines.pressedLeft
        if activeDrag != nil || selectionState.isDraggingSelection || selectionState.edgeScroll.isRunning {
            pointerPosition = pos
            if cancelActiveDrag(at: pos, time: now) {
                if movedPastSlop {
                    clickCount = 0
                    lastClickTime = -.infinity
                    inputMachines.pressClicks.clear()
                    selectionState.clearClicks()
                }
                if left {
                    inputMachines.pressedLeft = false
                    pointerExit(at: now)
                }
                return
            }
        }
        pointerUp(at: pos, button: .primary, mods: .none, at: now)
    }

    private func stopTextSelectionDrag(at now: Double) {
        selectionState.isDraggingSelection = false
        selectionState.edgeScroll.stop()
        selectionState.suppressedClickOnRelease = false
        // gap2/el (r365): a cancelled selection drag lets go where the selection stands
        // (`pointer.rs::drop_press` -> `select_step(Release)`), and its listeners hear it.
        selectionState.coordinator.phase.endDrag()
        dirtyCommit(at: now)
        dispatchSelectionChanges(at: now)
    }

    /// Cancels an active pointer drag without firing press, emitting `DragPhase.up` with `isCancelled = true`
    /// and `onDragEnd(..., cancelled: true)` (`pointer.rs:122`).
    @discardableResult
    internal func cancelActiveDrag(at point: Vec2? = nil, time now: Double, escaped: Bool = false) -> Bool {
        dragEdge.stop()
        // An in-app payload drag cancels first (`cancel_drag_with` -> `cancel_app_drag_with`).
        if cancelAppDragWith(escaped: escaped) || cancelInputTextDrag() { return true }
        guard let drag = activeDrag else {
            guard selectionState.isDraggingSelection || selectionState.edgeScroll.isRunning else {
                return false
            }
            primaryPointerHeld = false
            pressedPath = nil
            pressedKey = nil
            pressedLink = nil
            pressedButton = .primary
            pressedPointerInside = false
            inputMachines.pressedLeft = false
            inputMachines.currentDoubleClickPair = nil
            stopTextSelectionDrag(at: now)
            return true
        }
        activeDrag = nil
        // gap/platform (#963): a cancelled drag releases the held pointer buttons it was tracking.
        primaryPointerHeld = false
        if drag.button == .secondary {
            secondaryPointerHeld = false
        }
        endKitPressRepeat()
        armedDragOut = nil
        pressedPath = nil
        pressedKey = nil
        pressedLink = nil
        pressedButton = .primary
        pressedPointerInside = false
        inputMachines.pressedLeft = false
        inputMachines.currentDoubleClickPair = nil

        if drag.isTextSelectionDrag {
            stopTextSelectionDrag(at: now)
            return true
        }

        let pt = point ?? ((pointerPosition.x > -9000 && pointerPosition.y > -9000) ? pointerPosition : drag.startWindow)
        if let callbacks = drag.callbacks {
            sendHeldDrag(drag, callbacks, phase: .up, window: pt, mods: drag.mods,
                         at: now, cancelled: true, escaped: escaped)
        }
        dirtyCommit(at: now)
        return true
    }

    // MARK: - Secondary Gesture (`secondary.rs`)

    internal func secondaryTarget(at pos: Vec2, fromTouch: Bool = false) -> (path: String, linkIndex: Int?)? {
        // A layout-only overlay (for example, a menubar's full-window key
        // layer) has no hit of its own. Walk the top interactive hit instead.
        guard let topHit = hitTest(at: pos, predicate: { node in
            self.admitsNodeHit(node) && !node.isHidden
        }) else { return nil }
        let start = topHit.node.index
        var cursor: Int? = start
        var fallback: (String, Int?)?
        var group: Int?
        while let i = cursor, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            guard !node.effectiveInert && !node.isHidden else { break }
            let field = node.el.hasEditLens
            let disabled = isNodeDisabled(i)
            let link = field && !disabled && resolveOnLinkSecondary(from: i) != nil
                ? fieldLink(node, at: pos)?.index
                : (hasActiveTextLinks(node.el) ? linkIndex(atPath: node.path, at: pos) : nil)
            if !field || !disabled {
                if let link, !disabled, resolveOnLinkSecondary(from: i) != nil {
                    return (node.path, link)
                }
                if node.el.handlers.onSecondaryClick != nil { return (node.path, nil) }
            }
            if !disabled && ((field && node.el.handlers.activeEditLens(in: state) != nil) || node.el._cold?.imageMenu != nil) {
                return (node.path, nil)
            }
            if i == start, let input = textboxInput(i) { return (flatNodes[input].path, nil) }
            if fromTouch && group == nil && node.el.isSelectionGroup { group = i }
            if fallback == nil, !field {
                if let link, node.el.textLinks.indices.contains(link),
                   supportsLinkSecondary(node, link: node.el.textLinks[link]) {
                    fallback = (node.path, link)
                } else if isSelectableNode(node) { fallback = (node.path, nil) }
            }
            cursor = node.ancestorIndex
        }
        guard fromTouch, fallback == nil, let group,
              let child = secondaryGroupSelectable(group: group, under: start, at: pos) else { return fallback }
        return (flatNodes[child].path, nil)
    }

    /// A virtual row's hit wrapper can sit above selectable text. Only
    /// resolve a descendant of that wrapper, never a covered sibling.
    func secondaryGroupSelectable(group: Int, under start: Int, at pos: Vec2) -> Int? {
        guard flatNodes.indices.contains(start), flatNodes.indices.contains(group) else { return nil }
        let probe = SIMD4(pos.x, pos.y, max(pos.x.nextUp, pos.x + 0.001), max(pos.y.nextUp, pos.y + 0.001))
        var best: (index: Int, order: Int)?
        for j in selectionGroupTexts(group) where j != start && observedNodeContains(j, pos) {
            guard selectableLive(j), !flatNodes[j].effectiveInert else { continue }
            var parent = flatNodes[j].ancestorIndex
            while let i = parent, i != start {
                let n = flatNodes[i]
                if n.el.handlers.onSecondaryClick != nil || n.el.isModal { break }
                parent = n.ancestorIndex
            }
            guard parent == start else { continue }
            let geometry = hitGeometryByPath[flatNodes[j].path]
            if let geometry, !acceptsPointer(j, geometry: geometry, at: pos) { continue }
            let order = geometry?.paintOrder ?? j
            if let best, best.order > order { continue }
            if drawnAboveNode(j, probe).contains(where: {
                $0.alpha > 0.001 && halfOpenContains($0.bounds, pos)
            }) { continue }
            best = (j, order)
        }
        return best?.index
    }

    internal func secondaryOnField(_ node: FlatNode, rect: MotionRect, local: Vec2, at position: Vec2,
                                   mods: Mods, now: Double) {
        guard !isNodeDisabled(node.index) else { return }
        if let action = node.el.handlers.onPillSecondary,
           let pill = inputPillAt(node.index, x: position.x, y: position.y) {
            let press = PointerPress(window: position, local: local, elementSize: Vec2(rect.width, rect.height),
                                     button: .secondary, mods: mods, clicks: 1).withTelemetry(currentPointerTelemetry)
            var tx = makePressTx(at: now, button: .secondary, mods: mods, source: node.index)
            let handled = invokeInputHandler(&tx, element: node.path, onFailure: true) { state, tx in action(&state, pill, press, &tx) }
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: handled)
            if handled { return }
        }
        _ = openFieldMenu(node: node, at: position, fromPointer: true, at: now)
    }

    private func isSelectableNode(_ node: FlatNode) -> Bool {
        guard node.el.isSelectable else { return false }
        return !(selectableNodeText(node)?.isEmpty ?? true)
    }

    private func onMisspelledWord(path: String) -> Bool {
        guard let idx = currentNodeIndex(path),
              let editLens = flatNodes[idx].el.handlers.activeEditLens(in: state),
              pointerPosition.x > -9000,
              pointerPosition.y > -9000 else {
            return false
        }
        let node = flatNodes[idx]
        var edit = editLens.get(state)
        let spellEnabled = edit.spellcheckEnabled || node.el.spellcheck
        guard spellEnabled, !node.el.isSecure, !edit.isSecure else { return false }
        edit.spellcheckEnabled = true
        let offset = textHitOffset(node: node, windowPos: pointerPosition, edit: edit)
        return edit.misspelledUTF8Ranges().contains { range in
            offset >= range.lowerBound && offset <= range.upperBound
        }
    }

    /// Secondary-button drag opt-in is independent from the secondary menu
    /// capture. Only a drag that exceeds drift slop suppresses the menu.
    internal func beginSecondaryDrag(at p: Vec2, mods: Mods, now: Double) -> Bool {
        guard pressedPath == nil, activeDrag == nil, longPress.active == nil else { return false }
        var current = rawGestureStartIndex(at: p)
        while let i = current, hoverAllowed(i), !subtreeExiting(i) {
            let node = flatNodes[i]
            let handlers = node.el.handlers
            if handlers.pointerButtons?.contains(.secondary) == true, handlers.onDrag != nil,
               !isNodeDisabled(i), let local = contactPosition(i, window: p) {
                let touch = currentPointerTelemetry.kind == .touch
                if touch { inputMachines.pressClicks.clear() }
                clickCount = touch ? 1 : Int(inputMachines.pressClicks.press(
                    path: node.path, at: now, point: p, interval: doubleClickInterval, button: .secondary))
                let rect = hitGeometryByPath[node.path]?.rect ?? presentedRectByPath[node.path] ?? node.targetRect
                let scale = Vec2(node.localSize.x > 0 ? rect.width / node.localSize.x : 1,
                                 node.localSize.y > 0 ? rect.height / node.localSize.y : 1)
                inputMachines.pressedWindowPoint = p
                inputMachines.pressedStillInside = true
                holdPress(path: node.path, key: node.key, button: .secondary, touch: touch)
                secondaryPointerHeld = true
                _ = pressDownStartDrag(nodeIndex: i, at: p, rect: rect, local: local, safeSc: scale,
                                       elemSize: node.localSize, button: .secondary,
                                       mods: mods, at: now)
                return true
            }
            if node.el.isModal { break }
            current = node.ancestorIndex
        }
        return false
    }

    /// Captures a secondary press at `pos` without firing primary handlers (`Runtime::secondary_down`).
    public func secondaryDown(at pos: Vec2, at now: Double = 0.0) {
        secondaryDown(at: pos, mods: inputMachines.currentMods, at: now)
    }

    public func secondaryDown(at pos: Vec2, mods: Mods, at now: Double = 0.0) {
        secondaryDown(at: pos, mods: mods, mouse: true, at: now)
    }

    func secondaryDown(at pos: Vec2, mods: Mods = .none, mouse: Bool, at now: Double) {
        secondaryDown(at: pos, mods: mods, mouse: mouse, platform: .current, at: now)
    }

    internal func secondaryDown(at pos: Vec2, mods: Mods = .none, mouse: Bool = true,
                                platform: SecondaryPlatform, at now: Double) {
        accessKeys.disarm()
        cancelPendingKeySequence()
        longPress.mouse = nil
        if recordRawPointerButton(.secondary, pressed: true) { return }
        interruptScrollCoast(nil)
        if slice2State.autoscroll.press(.secondary) { return }
        // A secondary press is input: a resting poll's change splits from it (#970).
        let inputMark = noteInput(at: now)
        defer { endInputDispatch(inputMark) }
        pointerPosition = pos
        releaseHoverHold()
        dismissHelp(at: now)
        pressActivations.begin(.secondary, mouse: mouse, nonactivating: nonactivatingOverlay)
        pressDownDispatchAnyPressObservers(at: pos, button: .secondary, mods: mods, at: now)
        if let modal = blockingModal(at: pos) {
            inputMachines.pressClicks.clear()
            let capture = dismissForSecondary(modal, at: pos, platform: platform, now: now)
            inputMachines.secondaryCapture = capture
            return
        }
        let dragging = beginSecondaryDrag(at: pos, mods: mods, now: now)
        if !dragging { inputMachines.pressClicks.clear() }
        let target = secondaryTarget(at: pos, fromTouch: !mouse)
        if mouse { recordSecondaryTitlebarDown(at: pos, captured: dragging || target != nil) }
        if let target {
            holdSecondaryPress(path: target.path, link: target.linkIndex, left: false, touch: !mouse)
        } else {
            inputMachines.secondaryCapture = .up
        }
    }

    /// Classifies the held secondary press target for browser hosts (`Runtime::secondary_claim`).
    public func secondaryClaim() -> String {
        if inputMachines.controlClick == .primary { return "app" }
        if activeDrag?.button == .secondary { return "app" }
        switch inputMachines.secondaryCapture {
        case .dismissed, .dismissRepost: return "app"
        case .up, .held: break
        }
        guard case .held(let path, let link, _, _) = inputMachines.secondaryCapture,
              let idx = currentNodeIndex(path) else {
            return ""
        }
        let n = flatNodes[idx]
        if n.el.hasEditLens && isNodeDisabled(idx) { return "" }
        if n.el.handlers.onSecondaryClick != nil || (link != nil && resolveOnLinkSecondary(from: idx) != nil)
            || (n.el._cold?.imageMenu != nil && !isNodeDisabled(idx)) {
            return "app"
        }
        if link != nil { return isSelectableNode(n) ? "text" : "" }
        if n.el.hasEditLens {
            let onPill = n.el.handlers.onPillSecondary != nil
                && pointerPosition.x > -9000
                && pointerPosition.y > -9000
                && inputPillAt(idx, x: pointerPosition.x, y: pointerPosition.y) != nil
            return (onPill || n.el.fieldMenuDisabled || n.el.handlers.onFieldMenu != nil ||
                    onMisspelledWord(path: path)) ? "app" : "field"
        }
        return "text"
    }

    /// Abandons a captured secondary press so release opens nothing (`Runtime::secondary_abandon`).
    public func secondaryAbandon() {
        inputMachines.controlClick = .ordinary
        pressActivations.end(.secondary)
        inputMachines.secondaryCapture = .up
    }

    /// Completes a captured secondary press at `pos` (`Runtime::secondary_up`).
    public func secondaryUp(at pos: Vec2, at now: Double = 0.0) {
        secondaryUp(at: pos, mods: inputMachines.currentMods, at: now)
    }

    public func secondaryUp(at pos: Vec2, mods: Mods, at now: Double = 0.0) {
        defer { pressActivations.end(.secondary) }
        if recordRawPointerButton(.secondary, pressed: false) { return }
        recordSecondaryTitlebarUp(at: pos)
        let left = pointerHasLeft
        let wasCaptured = inputMachines.secondaryCapture.isHeld || activeDrag?.button == .secondary
        defer {
            if wasCaptured || left { restoreHoverAfterRelease(at: now, left: left) }
        }
        if let drag = activeDrag, drag.button == .secondary {
            let dragged = drag.movedBeyondSlop || !inputMachines.insideHeldSlop(drag.startWindow, pos)
            releasePressedButton(at: pos, button: .secondary, mods: mods, at: now, syncHover: false)
            if dragged { inputMachines.secondaryCapture = .up; return }
        }
        if slice2State.autoscroll.release(.secondary) { return }
        let inputMark = noteInput(at: now)
        // The release queued `Action::LinkSecondary`, `Action::SecondaryPress` or a field menu:
        // an input action whatever it changes (#970).
        var queuedPress = false
        defer { endInputDispatch(inputMark, queuedAction: queuedPress) }
        pointerPosition = pos
        let captured = inputMachines.secondaryCapture
        inputMachines.secondaryCapture = .up
        let path: String
        let downLink: Int?
        var fromTouch = false
        switch captured {
        case .up, .dismissed: return
        case let .held(heldPath, link, _, touch):
            fromTouch = touch
            path = heldPath
            downLink = link
        case let .dismissRepost(modal, outer, down):
            flushPendingCommitIfNeeded(at: now)
            guard secondaryRepostAllowed(after: modal, outer: outer),
                  let original = secondaryTarget(at: down) else { return }
            path = original.path
            downLink = original.linkIndex
        }
        fillTextNearPath(path)
        guard let target = secondaryTarget(at: pos, fromTouch: fromTouch), target.path == path,
              let idx = currentNodeIndex(path) else {
            return
        }
        let node = flatNodes[idx]
        let upLink = target.linkIndex
        queuedPress = (upLink != nil && upLink == downLink) || (upLink == nil && downLink == nil)
        if queuedPress && cxSettings.viewDefaults.webFocus {
            var walk: Int? = idx
            while let i = walk, flatNodes.indices.contains(i) {
                let candidate = flatNodes[i]
                if canFocusIndex(i) {
                    // A secondary press over a field must never focus an outer
                    // container. The field-menu path owns selection and focus.
                    if candidate.el.hasEditLens { break }
                    if allowsPressFocus(candidate.el) {
                        setFocus(path: candidate.path, keyboard: false, at: now)
                        inputMachines.focusMachine.step(.set(path: candidate.path, keyboard: false))
                        break
                    }
                }
                walk = candidate.ancestorIndex
            }
        }
        if let k = upLink, let d = downLink, k == d {
            if dispatchLinkDown(node: node, linkIdx: k, at: pos, button: .secondary, mods: mods, at: now) {
                _ = dispatchLinkUp(at: pos, button: .secondary, mods: mods, suppressed: false, at: now)
            }
            return
        }
        if upLink == nil && downLink == nil {
            if let onSec = node.el.handlers.onSecondaryClick {
                let rect = presentedRectByPath[path] ?? node.targetRect
                let unturned = hitGeometryByPath[path]?.turn?.unturn(pos) ?? pos
                let press = PointerPress(
                    window: pos,
                    local: Vec2(unturned.x - rect.x, unturned.y - rect.y),
                    elementSize: Vec2(rect.width, rect.height),
                    button: .secondary,
                    mods: mods,
                    clicks: 1
                ).withTelemetry(currentPointerTelemetry)
                logInputEvent("secondary press \(path)")
                var tx = makePressTx(at: now, button: .secondary, source: node.index)
                invokeInputHandler(&tx, element: node.path) { state, tx in onSec(&state, press, &tx) }
                applyTx(tx, at: now)
            } else if node.el.handlers.editLens != nil {
                let r = presentedRectByPath[path] ?? node.targetRect
                let unturned = hitGeometryByPath[path]?.turn?.unturn(pos) ?? pos
                let localText = Vec2(unturned.x - r.x, unturned.y - r.y)
                secondaryOnField(node, rect: r, local: localText, at: pos, mods: mods, now: now)
            } else if node.el._cold?.imageMenu != nil {
                _ = openImageMenu(on: idx, at: pos, at: now)
            } else if isSelectableNode(node) {
                handleSelectableSecondaryClick(at: pos, fromTouch: fromTouch, target: idx, at: now)
            }
        }
    }

    /// Dispatches `ContextMenu` / `Shift+F10` on the focused link, field, or nearest `onSecondaryClick` ancestor
    /// (`secondary.rs:122`, `tests/context_menu_key.rs`).
    @discardableResult
    internal func contextMenuKey(_ ev: KeyEvent, at now: Double) -> Bool {
        let m = ev.mods
        let plain = !m.cmd && !m.ctrl && !m.alt && !m.logo
        let isMenuKey: Bool
        switch ev.key {
        case .contextMenu:
            isMenuKey = plain && !m.shift
        case .f(10):
            isMenuKey = plain && m.shift
        default:
            isMenuKey = false
        }
        guard isMenuKey,
              let fPath = focusedPath,
              let fIdx = currentNodeIndex(fPath),
              !flatNodes[fIdx].effectiveInert else {
            return false
        }
        let fNode = flatNodes[fIdx]

        // 1. Focused link menu at bottom-left of its first box
        if hasActiveTextLinks(fNode.el),
           let k = focusedLinkIndex,
           k >= 0, k < fNode.el.textLinks.count,
           let onSec = fNode.el.handlers.onLinkSecondary,
           let box = linkBoxesByPath[fNode.path]?.first(where: { $0.linkIndex == k }) {
            let r = box.windowRects.first ?? box.windowUnion
            let pt = Vec2(r.x, r.y + r.w)
            let nodeRect = presentedRectByPath[fNode.path] ?? fNode.targetRect
            let press = PointerPress(
                window: pt,
                local: Vec2(pt.x - nodeRect.x, pt.y - nodeRect.y),
                elementSize: Vec2(nodeRect.width, nodeRect.height),
                button: .secondary,
                mods: ev.mods,
                clicks: 1
            )
            logInputEvent("link secondary \(fNode.path) \(box.link.id)")
            var tx = makeTx(at: now, button: .secondary, source: fNode.index)
            invokeInputHandler(&tx, element: fNode.path) { state, tx in onSec(&state, box.link.id, press, &tx) }
            applyTx(tx, at: now)
            return true
        }

        // 2. Focused text field opens its own context menu when it has no custom onSecondaryClick
        let fRect = presentedRectByPath[fNode.path] ?? fNode.targetRect
        let anchorPt = Vec2(fRect.x, fRect.y + fRect.height)
        if fNode.el.handlers.editLens != nil && fNode.el.handlers.onSecondaryClick == nil {
            return openFieldMenu(path: fNode.path, at: anchorPt, localTextPos: nil, at: now)
        }

        // 3. Walk focused node and non-inert ancestors for onSecondaryClick
        var curIdx: Int? = fIdx
        while let idx = curIdx, idx < flatNodes.count {
            let n = flatNodes[idx]
            if n.effectiveInert { return false }
            if let onSec = n.el.handlers.onSecondaryClick {
                let r = presentedRectByPath[n.path] ?? n.targetRect
                let press = PointerPress(
                    window: anchorPt,
                    local: Vec2(anchorPt.x - r.x, anchorPt.y - r.y),
                    elementSize: Vec2(r.width, r.height),
                    button: .secondary,
                    mods: ev.mods,
                    clicks: 1
                )
                logInputEvent("secondary press \(n.path)")
                var tx = makeTx(at: now, button: .secondary, source: n.index)
                invokeInputHandler(&tx, element: n.path) { state, tx in onSec(&state, press, &tx) }
                applyTx(tx, at: now)
                return true
            }
            curIdx = n.ancestorIndex
        }
        return false
    }
}
