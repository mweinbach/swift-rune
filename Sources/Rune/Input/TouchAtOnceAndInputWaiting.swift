import Foundation

// MARK: - `El::touch_drags_at_once` (`el/handlers.rs`, `runtime/input/touch.rs`, #938)

extension El {
    /// A finger on this `El.onDrag` element drags it from where it lands: no 8-point slop,
    /// no long press (a finger held still keeps dragging, as a game's paddle wants), and never a
    /// pan of the page under it. A mouse is unchanged (`El::touch_drags_at_once`).
    public func touchDragsAtOnce() -> Self {
        var copy = self
        copy.handlers.touchAtOnce = true
        return copy
    }
}

extension Runtime {
    /// Whether the held press is on an `El.touchDragsAtOnce` element (`Runtime::press_drags_at_once`).
    internal func pressDragsAtOnce() -> Bool {
        pressDragSource()?.atOnce == true
    }
}

// MARK: - `Tx::input_waiting` (`el/tx/keys.rs`, `runtime/input/action.rs`, #945)

extension Tx {
    /// In `poll`: whether the user's input (a key, a press, the pointer, the wheel, text) is
    /// waiting for this frame, which runs after `poll`. Work that can wait a frame (a
    /// background start, a cache warm-up) waits, so the input's frame comes without it. False
    /// everywhere else (`Tx::input_waiting`).
    ///
    /// The port runs an input's handlers as the host dispatches it, so the input waiting here is
    /// what a host dispatched through `Runtime.hostInput` since the last frame that left handler
    /// work (see `hostInput`), plus the sent keys and clipboard replies its handlers queued for this frame.
    public func inputWaiting() -> Bool { isInputWaiting }
}

/// The arrival times of the user's input waiting for the next frame, which runs after its
/// `poll` (`ActionQueue`'s `Queued::at`). `dispatched` is the latest input a host dispatched
/// (`Runtime.hostInput`) since the last frame that left handler work: the port's counterpart of
/// the queued `Key`/`Press`/`PointerMove`/`Hover`/`Wheel`/`Gesture`/`Ime` actions, whose
/// handlers already ran but whose frame has not. `sentKeys` holds one stamp per queued key or command:
/// the input being dispatched when it was queued, `nil` for what timers, updates and polls
/// queue. Each runs under its own stamp. Ordered paste reads and their buffered
/// edits keep their stamps in `PasteQueue`, other replies in `ClipboardRoutingState`.
internal struct QueuedInputArrivals {
    var dispatched: Double?
    var unstamped = false
    var sentKeys: [Double?] = []

    /// A headless host can deliver user input without an event timestamp.
    var hasInput: Bool { dispatched != nil || unstamped || !sentKeys.isEmpty }
}

/// The platform input events a host stamps with their arrival (`input::time::Kind`), split where
/// they queue handler work differently.
public enum HostInputKind: Sendable, Equatable {
    /// A key press, typed text or an input method event: always handler work (upstream queues
    /// its `Key`/`Physical`/`Ime` action unconditionally).
    case keyPress
    /// A key release or a modifier change: handler work only when a handler hears it
    /// (`key_up`, `physical_observation`).
    case keyRelease
    /// The pointer moved, pressed, lifted or left.
    case pointer
    case wheel
    case magnify
    case rotate
    case smartMagnify
}

extension Runtime {
    /// Dispatches the platform input event `body` delivers inside a scope holding when it
    /// arrived: `eventTimestamp` is the event's own stamp in seconds since boot
    /// (`NSEvent.timestamp`, `UIEvent.timestamp`), else now. `InputTime.lastInput` becomes now,
    /// the moment it was dispatched (`input::time::arrived`, which `window.rs` wraps around every
    /// window input event).
    ///
    /// When the input left handler work for the next frame, the next poll sees it waiting: the
    /// port's counterpart of the stamped actions upstream queues. A key press always does; any
    /// other input does when a handler ran for it (an `on_pointer_move`, a press, an `on_wheel`
    /// chain, a gesture handler), when it moved the hover to an element that takes primary input
    /// (`primaryTargetPath`), or when it moved focus.
    /// A move over nothing that handles it, or a wheel that only scrolls, leaves nothing waiting.
    @discardableResult
    public func hostInput<R>(_ kind: HostInputKind, eventTimestamp: Double? = nil, _ body: () throws -> R) rethrows -> R {
        let log = LiveFrameLog.current
        let logStart = log == nil ? 0 : RuneExecutionContext.uptimeNanoseconds
        defer { log?.input(start: logStart) }
        let now = RuneExecutionContext.hostUptime
        let arrival = InputTime.arrival(ofEventStamped: eventTimestamp, at: now)
        switch kind {
        case .wheel: InputTime.PersonInput.wheel.arrived()
        case .magnify, .rotate, .smartMagnify: InputTime.PersonInput.gesture.arrived()
        case .pointer, .keyPress, .keyRelease: break
        }
        InputTime.noteDispatched(at: now)
        let (handlersBefore, hoveredBefore, focusedBefore) = (inputHandlerRuns, primaryTargetPath(), focusedPath)
        defer {
            let hovered = primaryTargetPath()
            let queued = kind == .keyPress
                || inputHandlerRuns != handlersBefore
                || (hovered != nil && hovered != hoveredBefore)
                || focusedPath != focusedBefore
            if queued { queuedInputArrivals.dispatched = arrival }
        }
        return try InputTime.withArrival(arrival, body)
    }

    /// What upstream's hover holds under the pointer (`hit.rs::primary_target`): the topmost
    /// element there that takes primary input (`top_target`), or for plain selectable text the
    /// nearest ancestor that handles a press or takes focus. A move that changes it to an element
    /// queues `Action::Hover` (`hover.rs::apply_hovered`); a hover colour alone is no target, so
    /// moving onto one queues nothing.
    internal func primaryTargetPath(at point: Vec2? = nil) -> String? {
        let pos = point ?? pointerPosition
        guard pos.x > -9000, pos.y > -9000 else { return nil }
        guard let top = hitTest(at: pos, ignoreBlockers: true, predicate: {
            self.takesPrimaryInput($0) && self.hoverAllowed($0) && !self.subtreeExiting($0.index)
        })?.node else { return nil }
        guard top.el.isSelectable, !hasPrimaryHandler(top), linkIndex(atPath: top.path, at: pos) == nil else { return top.path }
        return selectablePressReceiver(top) { self.hasPrimaryHandler($0) || $0.el.focusable }.path
    }

    /// A plain selectable label lets the nearest enclosing control take its press. With no
    /// such control, the label itself holds the press while a drag extends the text selection.
    internal func selectablePressReceiver(_ top: FlatNode, handles: (FlatNode) -> Bool) -> FlatNode {
        var parent = top.ancestorIndex
        while let p = parent {
            let node = flatNodes[p]
            if !hoverAllowed(node) || node.el.isModal || subtreeExiting(p) { break }
            if handles(node) {
                // A `claimsDragAxis` container leaves selectable text to select under a mouse and
                // only claims a finger past touch slop (`hit.rs::resolve_selectable_target`, 3d05a2652).
                if node.el._cold?.claimsDragAxis != nil && claimDragsWithPrimary(p) { break }
                return node
            }
            parent = node.ancestorIndex
        }
        return top
    }

    /// `Handlers::has_primary`: a press, double press, hover, drag or drag-out handler.
    private func hasPrimaryHandler(_ node: FlatNode) -> Bool {
        let h = node.el.handlers
        return h.onClick != nil || h.onClickPress != nil || h.onDoubleClick != nil || h.onHover != nil
            || h.onDrag != nil || h.dragOut != nil || node.el.attachedDragOutItem != nil
            || node.el.appDragSource != nil || h.hasLongPress || h.pointerLockHandler != nil
    }

    /// `top_target`'s test: an element that takes primary input, selectable text included.
    private func takesPrimaryInput(_ node: FlatNode) -> Bool {
        let el = node.el
        return hasPrimaryHandler(node) || el.handlers.editLens != nil || el.role == .textInput
            || (el.role == .button && (el.explicitHit || el.hoverBg != nil || el.pressBg != nil || el.pressColor != nil))
            || el.isWindowDrag || el.focusable || el.isModal || el.isSelectable || isLineWidgetChild(node)
            || (hasActiveTextLinks(el) && !isNodeDisabled(node.index))
    }

    /// `Queued::new` and `Action::is_user_input_by_default`. Pastes are
    /// input in their own right. An asynchronous clipboard read is an
    /// observer unless it was queued in an input scope.
    internal var queuedInputWaiting: Bool {
        if queuedInputArrivals.hasInput || clipboardRouting.pastes.hasReady ||
            !pendingTouches.isEmpty || gestureBridge.hasPending { return true }
        if !pendingFileDialogAnswers.isEmpty || presenceQueue?.answers.isEmpty == false ||
            fileStepsHeld || accessibilityActivity.hasPendingActions { return true }
        return clipboardRouting.replies.contains { reply, arrival in
            if case .paste = reply { return true }
            return arrival != nil
        }
    }

    /// Direct Swift handlers run synchronously. Expose their work to the
    /// next poll without inventing an arrival time for headless input.
    internal func noteUnstampedInput() {
        if !insideFramePollOrInput && inputObserverDepth == 0 && InputTime.arrival() == nil {
            queuedInputArrivals.unstamped = true
        }
    }

    /// The frame has run past its poll: the input dispatched before it is no longer waiting.
    internal func frameTookDispatchedInput() {
        queuedInputArrivals.dispatched = nil
        queuedInputArrivals.unstamped = false
    }
}
