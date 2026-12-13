import Foundation
import RuneMotion

/// Host window action emitted when a primary press lands on a bare `.windowDrag()` region (`rune::TitlebarAction`).
public enum TitlebarAction: Equatable, Sendable {
    case drag
    case doubleClick
}

internal struct RuntimeGrowthClosingRow: Sendable {
    var segment: String
    var nodeId: NodeId
    var track: GrowTrack
    var spring: Spring
    var edge: StreamEdge
    var originalLocalRect: MotionRect
}

internal struct KitGrowthStackState: Sendable {
    var order: [String] = []
    var closing: [String: RuntimeGrowthClosingRow] = [:]
    var spacerPaths: [NodeId: String] = [:]
    var isNewStack: Bool = true
}

internal struct KitRuntimeHooksState {
    var titlebar = TitlebarMachine()
    var doubleClickInterval: Double = 0.5
    var hoverDelays = KitHoverDelayList()
    var hoverDelayCallbacks: [String: (inout Any, Bool, inout Tx) -> Void] = [:]
    var hoverHoldAfterActionUntilMove: Bool = false
    var windowFocused: Bool = true
    var windowFocusReportedState: Bool? = nil
    var pendingWindowFocusTransitions: [(focused: Bool, at: Double, arrival: Double?)] = []
    var frameGrowthStepDt: Double = 0
    var isDispatchingByKeys: Bool = false
    var isDispatchingFocusLost: Bool = false
    var pressRepeat = PressRepeatMachine()
    var deferFirstRepeat = false
    var heldDragRechecks: [String] = []
    var pendingTxFocusVisible: Bool? = nil
    var isKeyRepeat: Bool = false
    var unseenPresence = KitUnseenPresenceState()
    var growthStacks: [String: KitGrowthStackState] = [:]
}

extension Tx {
    /// Moves keyboard focus to `.key(targetKey)` with an explicit focus-ring visibility flag (`Tx::focus(key, ring)`).
    public mutating func focus(_ targetKey: String, focusVisible: Bool) {
        requestedFocusScope = nil
        requestedFocusKey = targetKey
        requestedFocusVisible = focusVisible
        focusAskedByReturn = false
        focusAskedWhenShown = false
    }

    /// Resolves the navigation page's candidates after all of its focusable
    /// descendants have mounted. An explicit app request inside it takes priority.
    package mutating func focusMountedPage(_ scope: String, candidates: [String], ring: Bool) {
        runtimeActions[MountedPageFocus.key] = MountedPageFocus(scope: scope, candidates: candidates, ring: ring)
    }

    /// Whether keyboard focus was showing its focus ring when this event arrived (`Tx::focus_visible()`).
    public var isFocusVisible: Bool {
        (runtimeActions["focusVisible"] as? Bool) ?? (preparationWindowID == nil || focusVisibleAtEvent)
    }

    /// Whether this event originated from keyboard input (`Tx::by_keys()`).
    public var byKeys: Bool {
        (runtimeActions["byKeys"] as? Bool) ?? byKeysAtEvent
    }

    /// Schedules a repeat delivery to the active drag handler after `delay` seconds (`Tx::drag_repeat_after`).
    public mutating func dragRepeatAfter(_ delay: Double) {
        guard delay.isFinite else { return }
        let clamped = max(0.0, delay)
        runtimeActions["dragRepeatAfter"] = clamped
    }

    /// Deliver a move at the stationary pointer on the next frame after
    /// this drag sample. Call again from the repeat to keep ticking.
    public mutating func dragRepeatNextFrame() { dragRepeatAfter(0) }

    internal static var heldDragRecheckKey: String { "tx.recheckHeldDrag" }
    internal var heldDragRechecks: [String] {
        get { runtimeActions[Self.heldDragRecheckKey] as? [String] ?? [] }
        set { runtimeActions[Self.heldDragRecheckKey] = newValue }
    }

    /// Ask a held drag matching a key, keyed suffix, or full path to
    /// sample the pointer again after pending layout and scroll work.
    public mutating func recheckHeldDrag(_ key: String) {
        heldDragRechecks.append(key)
    }

    /// True when the current drag callback was invoked by a scheduled hold repeat (`Tx::drag_repeat`).
    public var isDragRepeat: Bool {
        (runtimeActions["dragRepeat"] as? Bool) ?? false
    }
}

fileprivate let kitHoverDelaysKey = "kitHoverDelays"
fileprivate let kitWindowFocusHandlersKey = "kitWindowFocusHandlers"

extension El {
    /// Delays enter/leave hover reporting for `onHover` (`El::hover_delays`).
    public func hoverDelays(_ enter: Double, _ leave: Double) -> Self {
        var copy = self
        copy.runtimeExtras[kitHoverDelaysKey] = (max(0.0, enter), max(0.0, leave))
        return copy
    }

    /// Invoked when the window gains (`true`) or loses (`false`) OS focus (`El::on_window_focus`).
    public func onWindowFocus(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        var existing = (copy.runtimeExtras[kitWindowFocusHandlersKey] as? [(inout Any, Bool, inout Tx) -> Void]) ?? []
        let wrapped: (inout Any, Bool, inout Tx) -> Void = { stateAny, focused, tx in
            guard var typed = stateAny as? State else { return }
            handler(&typed, focused, &tx)
            stateAny = typed
        }
        existing.append(wrapped)
        copy.runtimeExtras[kitWindowFocusHandlersKey] = existing
        return copy
    }

    internal var kitHoverDelaysSpec: (enter: Double, leave: Double)? {
        runtimeExtras[kitHoverDelaysKey] as? (Double, Double)
    }

    internal var hasKitHoverDelays: Bool {
        kitHoverDelaysSpec != nil
    }

    internal var kitWindowFocusHandlers: [(inout Any, Bool, inout Tx) -> Void] {
        (runtimeExtras[kitWindowFocusHandlersKey] as? [(inout Any, Bool, inout Tx) -> Void]) ?? []
    }

    /// Animates opacity transitions for this element using an explicit `Anim<Float>` curve (delay + velocity rule).
    public func animateOpacity(_ anim: Anim<Float>) -> Self {
        var copy = self
        copy.runtimeExtras["rune.kit.opacityAnim"] = anim
        return copy
    }

    internal var kitOpacityAnim: Anim<Float>? {
        runtimeExtras["rune.kit.opacityAnim"] as? Anim<Float>
    }
}

extension Runtime {

    /// Returns and clears any pending OS titlebar drag/zoom action requested by the last press (`Runtime::take_titlebar_action`).
    public func takeTitlebarAction() -> TitlebarAction? {
        defer { kitHooks.titlebar.action = nil }
        return kitHooks.titlebar.action
    }

    /// Notifies the runtime of OS window activation/blur (`Runtime::window_focus`).
    public func windowFocus(_ focused: Bool, at now: Double? = nil) {
        pressActivations.focus.onFocus(focused)
        let t = now ?? currentTime
        defer { if !focused { clearHeldHostModifiers() } }
        // Window blur ends upstream's same-frame lookahead: deferred modifier releases land first.
        if !focused { flushDeferredModifierReleases(at: t) }
        let transitionChanged = kitHooks.windowFocusReportedState != focused
        if windowFocused != focused || (headlessLifecycle != nil && kitHooks.windowFocusReportedState == nil) {
            dispatchFocus(focused, at: t)
            return
        }
        guard transitionChanged else {
            if !focused { repeatWindowBlur(at: t) }
            else {
                if inputMachines.hasPendingKeyLoss { flushPendingKeysLost(at: t) }
                inputMachines.keysLostLatched = false
                sync2921.lastWindowBlurredFocusPath = nil
            }
            return
        }
        kitHooks.windowFocusReportedState = focused
        _ = deliverWindowFocusTransition(focused, at: t)
    }

    internal func flushPendingKitWindowFocus(at now: Double) {
        guard !kitHooks.pendingWindowFocusTransitions.isEmpty else { return }
        let queued = kitHooks.pendingWindowFocusTransitions
        kitHooks.pendingWindowFocusTransitions.removeAll()
        for entry in queued {
            InputTime.withArrival(entry.arrival) {
                _ = deliverWindowFocusTransition(entry.focused, at: entry.at)
            }
        }
    }

    /// After a blur cancels the pointer, frame.rs queues WindowFocus, FinishIme and Physical(FocusLost) in order.
    internal func deliverWindowFocusTransition(_ focused: Bool, at now: Double) -> Bool {
        if flatNodes.isEmpty {
            kitHooks.pendingWindowFocusTransitions.append((focused, now, InputTime.arrival()))
            return false
        }
        let ran: Bool
        if InputTime.arrival() == nil {
            ran = asInputObserver { dispatchKitWindowFocusHandlers(focused, at: now, why: CommitWhy.dirty) }
        } else {
            let mark = beginInputDispatch(at: now)
            ran = dispatchKitWindowFocusHandlers(focused, at: now, why: CommitWhy.input)
            endInputDispatch(mark, queuedAction: true)
        }
        guard !focused else {
            inputMachines.keysLostLatched = false
            sync2921.lastWindowBlurredFocusPath = nil
            return ran
        }
        keysLost(at: now)
        return flushPendingKeysLost(at: now) || ran
    }

    internal func observeWindowKeysLost(at now: Double) -> Bool {
        var focusLostRan = false
        if let fp = focusedPath, let fIdx = nodeByPath[fp], flatNodes.indices.contains(fIdx) {
            sync2921.lastWindowBlurredFocusPath = fp
            if let onFocusLost = flatNodes[fIdx].el.handlers.onFocusLost {
                var tx = makeTx(at: now, source: fIdx)
                invokeInputHandler(&tx, onFocusLost)
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
                focusLostRan = true
            }
        }
        return focusLostRan
    }

    private func dispatchKitWindowFocusHandlers(_ focused: Bool, at now: Double, why: UInt16) -> Bool {
        enterWindowTurn()
        defer { leaveWindowTurn() }
        var ranHandler = false
        for node in flatNodes where !node.effectiveInert {
            let handlers = node.el.kitWindowFocusHandlers
            guard !handlers.isEmpty else { continue }
            for handler in handlers {
                var tx = makeTx(at: now, source: node.index)
                var boxedState: Any = state
                handler(&boxedState, focused, &tx)
                if let typed = boxedState as? State {
                    state = typed
                }
                ranHandler = true
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, why: why)
            }
        }
        return ranHandler
    }

    internal func cancelKitHoverAndRepeatOnPress() {
        kitHooks.hoverHoldAfterActionUntilMove = true
        for path in kitHooks.hoverDelays.paths {
            _ = kitHooks.hoverDelays.step(path, .pressed)
        }
    }

    internal func resetKitHoverHoldOnPointerMove() {
        kitHooks.hoverHoldAfterActionUntilMove = false
    }

    internal func hoverVisualNeedsCommit(oldPath: String?, newPath: String?) -> Bool {
        func nodeHasHoverVisual(_ path: String?) -> Bool {
            guard let path, let idx = nodeByPath[path] else { return false }
            let el = flatNodes[idx].el
            return el.hoverBg != nil
                || el.hoverMotionSpec != nil
                || el.hoverWithinSpec != nil
                || el.isHoverGroup
                || el.isHoverAlone
                || el.hoverGroupShare != nil
                || el.groupOpacity != nil
                || el.groupColor != nil
                || el.a11yHelp != nil
                || el.attachedCursor != nil
        }
        return nodeHasHoverVisual(oldPath) || nodeHasHoverVisual(newPath)
    }

    internal func nodeHasPressVisuals(_ node: FlatNode) -> Bool {
        node.el.pressBg != nil || node.el.pressColor != nil || node.el.pressScaleFactor != nil
            || node.el._cold?.pressFill != nil || node.el._cold?.pressBorder != nil || node.el._cold?.pressOffset != nil
    }

    private func isPointerInsideHoverDelayNode(_ node: FlatNode, at pos: Vec2) -> Bool {
        guard !node.effectiveInert, !node.el.a11yDisabled else { return false }
        if activeModalPath != nil && !modalMemberPaths.contains(node.path) {
            return false
        }
        if let geom = hitGeometryByPath[node.path] {
            return geom.contains(pos)
        }
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        return rect.width > 0 && rect.height > 0
            && pos.x >= rect.x && pos.x < rect.x + rect.width
            && pos.y >= rect.y && pos.y < rect.y + rect.height
    }

    @discardableResult
    private func stepKitHoverDelay(path: String, event: KitHoverDelayEvent, at now: Double) -> Bool {
        enterWindowTurn()
        defer { leaveWindowTurn() }
        var didMarkDirty = false
        let effects = kitHooks.hoverDelays.step(path, event)
        for effect in effects {
            if case .report(let inside) = effect {
                if let idx = nodeByPath[path], let onHover = flatNodes[idx].el.handlers.onHover {
                    var tx = makeTx(at: now, source: idx)
                    onHover(&state, inside, &tx)
                    if !tx.liveOnlyRequested { didMarkDirty = true }
                    applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
                } else if let boxedCb = kitHooks.hoverDelayCallbacks[path] {
                    var tx = makeTx(at: now, sourcePath: path)
                    var boxed: Any = state
                    boxedCb(&boxed, inside, &tx)
                    if let typed = boxed as? State { state = typed }
                    if !tx.liveOnlyRequested { didMarkDirty = true }
                    applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
                }
            }
        }
        if !kitHooks.hoverDelays.paths.contains(path) {
            kitHooks.hoverDelayCallbacks.removeValue(forKey: path)
        }
        return didMarkDirty
    }

    internal func settleKitHoverDelays(at pos: Vec2, now: Double) {
        guard !layoutObservers.kitHoverDelays.isEmpty || !kitHooks.hoverDelays.isEmpty else { return }
        let mayEnter = pressedPath == nil && activeDrag == nil && !kitHooks.hoverHoldAfterActionUntilMove
        var activeSpecByPath: [String: (enter: Double, leave: Double)] = [:]
        for index in layoutObservers.kitHoverDelays {
            let node = flatNodes[index]
            guard let spec = node.el.kitHoverDelaysSpec, let onHover = node.el.handlers.onHover else { continue }
            activeSpecByPath[node.path] = spec
            kitHooks.hoverDelayCallbacks[node.path] = { boxed, inside, tx in
                guard var typed = boxed as? State else { return }
                onHover(&typed, inside, &tx)
                boxed = typed
            }
        }
        var paths = Set(kitHooks.hoverDelays.paths)
        paths.formUnion(activeSpecByPath.keys)
        for path in paths.sorted() {
            let event: KitHoverDelayEvent
            if let spec = activeSpecByPath[path], let idx = nodeByPath[path] {
                let inside = isPointerInsideHoverDelayNode(flatNodes[idx], at: pos)
                event = .settle(
                    inside: inside,
                    mayEnter: mayEnter,
                    enterDelay: spec.enter,
                    leaveDelay: spec.leave,
                    now: now
                )
            } else {
                event = .ended
            }
            _ = stepKitHoverDelay(path: path, event: event, at: now)
        }
    }

    internal func stepKitHoverDelaysOnFrame(at now: Double) {
        guard kitHooks.hoverDelays.waiting else { return }
        let clockNow = now + 1e-6
        for path in kitHooks.hoverDelays.paths {
            _ = stepKitHoverDelay(path: path, event: .due(now: clockNow), at: now)
        }
    }

    @discardableResult
    internal func endKitHoverDelays(at now: Double) -> Bool {
        var didMarkDirty = false
        for path in kitHooks.hoverDelays.paths {
            if stepKitHoverDelay(path: path, event: .ended, at: now) {
                didMarkDirty = true
            }
        }
        return didMarkDirty
    }

    internal func armKitDragRepeatIfRequested(_ tx: Tx, path: String, now: Double) {
        guard let delay = tx.runtimeActions["dragRepeatAfter"] as? Double,
              activeDrag?.path == path, pressedPath == path else { return }
        // A direct Swift drag callback already ran before the frame that
        // owns its input. A zero delay starts one frame after that input.
        kitHooks.deferFirstRepeat = delay == 0 && !slice2State.dragRepeatFiringNow
        _ = kitHooks.pressRepeat.step(.arm(path: path, due: now + delay))
    }

    internal func endKitPressRepeat() {
        _ = kitHooks.pressRepeat.step(.end)
        kitHooks.deferFirstRepeat = false
        kitHooks.heldDragRechecks.removeAll(keepingCapacity: true)
    }

    /// A due repeat is an input action even when the host supplied no
    /// event timestamp. The first poll sees it before the handler runs.
    func hasDueDragRepeat(at now: Double) -> Bool {
        guard !kitHooks.deferFirstRepeat,
              case let .armed(_, path, due) = kitHooks.pressRepeat.state,
              due <= now + 1e-6, pressedPath == path,
              let drag = activeDrag, drag.path == path else { return false }
        return drag.callbacks != nil && (nodeByPath[path] != nil || virtualDragAlive(path))
    }

    internal func stepKitDragRepeatOnFrame(at now: Double) {
        guard let attempt = kitHooks.pressRepeat.attempt, activeDrag != nil else {
            if activeDrag == nil { endKitPressRepeat() }
            return
        }
        if kitHooks.deferFirstRepeat {
            kitHooks.deferFirstRepeat = false
            return
        }
        let effects = kitHooks.pressRepeat.step(.due(attempt: attempt, now: now))
        for effect in effects {
            guard case .fire(let path) = effect else { continue }
            let dispatch = beginInputDispatch(at: now)
            defer { endInputDispatch(dispatch, queuedAction: true) }
            guard let drag = activeDrag,
                  drag.path == path,
                  pressedPath == path,
                  let callbacks = drag.callbacks else {
                continue
            }
            let point = pointerHasLeft ? drag.lastWindow : pointerPosition
            let local: Vec2
            if let i = nodeByPath[path], let fresh = contactPosition(i, window: point) {
                local = fresh
            } else if virtualDragAlive(path) {
                local = Vec2(drag.startLocal.x + point.x - drag.startWindow.x,
                             drag.startLocal.y + point.y - drag.startWindow.y)
            } else {
                continue
            }
            let prevRepeat = slice2State.dragRepeatFiringNow
            let prevMods = slice2State.currentMods
            let prevTime = slice2State.currentInputTime
            slice2State.dragRepeatFiringNow = true
            slice2State.currentMods = drag.mods
            slice2State.currentInputTime = now
            defer {
                slice2State.dragRepeatFiringNow = prevRepeat
                slice2State.currentMods = prevMods
                slice2State.currentInputTime = prevTime
            }
            sendHeldDrag(drag, callbacks, phase: .move, window: point, mods: drag.mods,
                         at: now, syntheticLocal: local)
        }
    }

    internal func kitNextWakeDeadline(after now: Double) -> Double? {
        var best = kitHooks.hoverDelays.nextWakeDeadline(after: now)
        if let repDue = kitHooks.pressRepeat.nextWakeDeadline(after: now) {
            best = best.map { min($0, repDue) } ?? repDue
        }
        return best
    }

    /// Commits open composition and delivers `.focusLost`, `El.onFocusLost`, `El.onFocusChange`,
    /// and `El.onFocusWithinChange` when focus transitions from `prevNode` to `newPath`.
    internal func handleKitFocusTransition(prevNode: FlatNode?, newPath: String?, at now: Double, why: UInt16 = CommitWhy.input,
                                            revealKeyboardTarget: Int? = nil, previousNodes: [FlatNode]? = nil,
                                            newLink: Int? = nil) {
        let prevPath = prevNode?.path
        var reveal = revealKeyboardTarget.flatMap { index -> Int? in
            guard flatNodes.indices.contains(index) else { return nil }
            let el = flatNodes[index].el
            return el.hasEditLens && el._cold?.revealCaretOnFocus == true ? nil : index
        }
        defer {
            if let reveal, flatNodes.indices.contains(reveal), focusedPath == newPath,
               newPath == flatNodes[reveal].path, let newPath, flatNodes[reveal].enclosingScrollIndex != nil {
                pendingScrollReveals.append(.intoView(scope: nil, key: newPath))
            }
        }
        guard prevPath != newPath else { return }
        if !kitHooks.isDispatchingFocusLost {
            kitHooks.isDispatchingFocusLost = true
            defer { kitHooks.isDispatchingFocusLost = false }

            // Some pointer paths must finish composition on the outgoing
            // field before changing focusedPath. All transition observers see
            // the destination, regardless of the caller's assignment order.
            func applyFocusCallback(_ tx: Tx) {
                if let i = reveal, overridesFocusReveal(tx, target: i) { reveal = nil }
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, why: why)
            }
            func transitionTx(source: Int, leaving: Bool = false) -> Tx {
                let oldPath = leaving ? previousNodes?[source].path : nil
                var tx = makeTx(at: now, source: oldPath == nil ? source : nil, sourcePath: oldPath)
                if tx.focusedPathValue != newPath || newLink != nil {
                    captureFocus(in: &tx, path: newPath, linkIndex: newLink)
                }
                return tx
            }

            if let prevNode {
                // Commit reconciliation finished any surviving composition using
                // the current binding. Removed fields can have invalid array indices.
                if previousNodes == nil, let editLens = prevNode.el.handlers.activeEditLens(in: state) {
                    var edit = editLens.get(state)
                    if edit.preedit != nil, edit.finishPreedit() {
                        writeEdit(edit, through: editLens, source: prevNode.index)
                        if let onChange = prevNode.el.handlers.onTextChange {
                            var tx = transitionTx(source: prevNode.index, leaving: true)
                            invokeInputHandler(&tx) { state, tx in onChange(&state, edit.text, &tx) }
                            applyFocusCallback(tx)
                        }
                        dirtyCommit(at: now, why: why)
                    }
                }
                if sync2921.lastWindowBlurredFocusPath != prevNode.path,
                   let onPhys = prevNode.el.handlers.onPhysicalInput {
                    var tx = transitionTx(source: prevNode.index, leaving: true)
                    let handled = invokeInputHandler(&tx, onFailure: true) { state, tx in onPhys(&state, .focusLost, &tx) }
                    Tx.took(handled, &tx)
                    if handled || !tx.liveOnlyRequested {
                        applyFocusCallback(tx)
                    }
                }
                // Upstream #2295/#2303: `El.onFocusLost` (deduplicated after window blur).
                if sync2921.lastWindowBlurredFocusPath != prevNode.path,
                   let onFocusLost = prevNode.el.handlers.onFocusLost {
                    var tx = transitionTx(source: prevNode.index, leaving: true)
                    invokeInputHandler(&tx, onFocusLost)
                    applyFocusCallback(tx)
                }
                // Upstream #1985: `El.onFocusChange(false)`.
                if let onFocusChange = currentNodeIndex(prevNode.path).flatMap({ flatNodes[$0].el.handlers.onFocusChange })
                    ?? prevNode.el.handlers.onFocusChange {
                    var tx = transitionTx(source: prevNode.index, leaving: true)
                    invokeInputHandler(&tx) { state, tx in onFocusChange(&state, false, &tx) }
                    applyFocusCallback(tx)
                }
            }

            // A commit can remove the old leaf or its whole branch. Walk the
            // previous chain for leaves and the current one for enters, choosing
            // fresh handlers on paths that survived. All leaves precede enters.
            func ancestors(_ index: Int?, in nodes: [FlatNode]) -> [Int] {
                var chain: [Int] = []
                var current = index
                while let i = current, nodes.indices.contains(i) {
                    chain.append(i)
                    current = nodes[i].ancestorIndex
                }
                return chain
            }
            let oldNodes = previousNodes ?? flatNodes
            let oldChain = ancestors(prevNode?.index, in: oldNodes)
            let newChain = ancestors(newPath.flatMap(currentNodeIndex), in: flatNodes)
            let oldAncestors = Set(oldChain.map { oldNodes[$0].path })
            let newAncestors = Set(newChain.map { flatNodes[$0].path })
            for index in oldChain {
                let path = oldNodes[index].path
                if newAncestors.contains(path) { break }
                if let fn = currentNodeIndex(path).flatMap({ flatNodes[$0].el.handlers.onFocusWithinChange })
                    ?? oldNodes[index].el.handlers.onFocusWithinChange {
                    var tx = transitionTx(source: index, leaving: true)
                    invokeInputHandler(&tx) { state, tx in fn(&state, false, &tx) }
                    applyFocusCallback(tx)
                }
            }
            // Upstream #1985: `El.onFocusChange(true)` for newly focused element.
            if let newPath, let newIdx = nodeByPath[newPath] {
                sync2921.lastWindowBlurredFocusPath = nil
                let newNode = flatNodes[newIdx]
                if let onFocusChange = newNode.el.handlers.onFocusChange {
                    var tx = transitionTx(source: newIdx)
                    invokeInputHandler(&tx) { state, tx in onFocusChange(&state, true, &tx) }
                    applyFocusCallback(tx)
                }
                // Upstream #2027: opt-in `El.revealCaretOnFocus(true)` schedules caret reveal on focus.
                if newNode.el._cold?.revealCaretOnFocus == true && newNode.el.handlers.editLens != nil {
                    pendingCaretFollow = true
                }
            }

            for idx in newChain {
                if oldAncestors.contains(flatNodes[idx].path) { break }
                if let fn = flatNodes[idx].el.handlers.onFocusWithinChange {
                    var tx = transitionTx(source: idx)
                    invokeInputHandler(&tx) { state, tx in fn(&state, true, &tx) }
                    applyFocusCallback(tx)
                }
            }
            sync2921.lastFocusWithinPaths = newAncestors
        }
    }

    /// Dispatches Menu / Shift+F10 to the focused element's or ancestor's `onSecondaryClick` at its bottom-left (`secondary.rs:122`).
    internal func dispatchContextMenuKey(
        _ ev: KeyEvent,
        at now: Double,
        drawnRectByPath: FrameGeometry<MotionRect>,
        presentedRectByPath: FrameGeometry<MotionRect>
    ) -> Bool {
        let m = ev.mods
        let plain = !m.cmd && !m.ctrl && !m.alt && !m.logo
        let menuKey: Bool = switch ev.key {
        case .contextMenu: plain
        case .f(10): plain && m.shift
        default: false
        }
        guard menuKey,
              let fp = focusedPath,
              let fIdx = nodeByPath[fp],
              fIdx < flatNodes.count,
              !flatNodes[fIdx].effectiveInert else {
            return false
        }
        let fNode = flatNodes[fIdx]
        let box = drawnRectByPath[fNode.path] ?? presentedRectByPath[fNode.path] ?? fNode.targetRect
        let pt = Vec2(box.left, box.bottom)
        var walkIdx: Int? = fIdx
        while let curIdx = walkIdx {
            let cur = flatNodes[curIdx]
            if cur.effectiveInert { return false }
            if let onSecondary = cur.el.handlers.onSecondaryClick {
                let nr = presentedRectByPath[cur.path] ?? cur.targetRect
                let press = PointerPress(
                    window: pt,
                    local: Vec2(pt.x - nr.x, pt.y - nr.y),
                    elementSize: Vec2(nr.width, nr.height),
                    button: .secondary,
                    mods: m,
                    clicks: 1
                )
                var tx = makeTx(at: now, button: .secondary, source: curIdx)
                invokeInputHandler(&tx, element: flatNodes[curIdx].path) { state, tx in onSecondary(&state, press, &tx) }
                applyTx(tx, at: now)
                return true
            }
            if cur.el.isModal { return false }
            walkIdx = cur.parentIndex
        }
        return false
    }
}

private struct MountedPageFocus {
    static let key = "mountedPageFocus"
    let scope: String
    let candidates: [String]
    let ring: Bool
}

extension Runtime {
    internal func resolveMountedPageFocus(_ tx: inout Tx, rescuedFocusPath: String?) {
        guard let page = tx.runtimeActions[MountedPageFocus.key] as? MountedPageFocus,
              tx.requestedFocusKey == nil else { return }
        if tx.focusWithin(page.scope) && tx.focusedPath() != rescuedFocusPath { return }
        // Resolve in order against the committed tree. Failed requests do not
        // trigger a view rebuild in Swift's live-only mount handlers.
        for key in page.candidates {
            if key == page.scope {
                tx.focus(key, ring: page.ring)
                return
            }
            if focusWhenShownTarget(key, scope: page.scope) != nil {
                tx.focusIn(page.scope, key, ring: page.ring)
                return
            }
        }
    }
}
