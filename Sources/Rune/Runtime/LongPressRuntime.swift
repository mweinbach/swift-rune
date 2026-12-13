import RuneMotion

internal struct ArmedLongPress {
    var path: String
    var origin: Vec2
    var point: Vec2
    var due: Double
    var slop: Float
    var mods: Mods
    var telemetry: PointerTelemetry
    var downTime: Double
    var downClock: Double
    var ownsTimer: Bool
}

internal final class HeldLongPressDrag<State> {
    var path: String
    let key: String?
    var drag: Drag
    var velocity: DragVelocity
    var handler: (inout State, inout Drag, inout Tx) -> Void

    init(path: String, key: String?, drag: Drag, clock: Double, touch: Bool,
         handler: @escaping (inout State, inout Drag, inout Tx) -> Void) {
        self.path = path
        self.key = key
        self.drag = drag
        velocity = DragVelocity(at: drag.time, runtimeAt: clock, externalClock: touch)
        self.handler = handler
    }
}

internal struct LongPressState<State> {
    var mouse: ArmedLongPress?
    var touch: ArmedLongPress?
    var active: HeldLongPressDrag<State>?
    var timer = TouchHoldTimer()
    var downTelemetry: PointerTelemetry?
}

extension Runtime {
    internal var holdDeadline: Double? {
        let due = min(longPress.mouse?.due ?? .infinity, longPress.timer.deadline ?? .infinity,
                      touchPressDelayDeadline ?? .infinity,
                      gestureBridge.nextDeadline ?? .infinity)
        return due.isFinite ? due : nil
    }

    private func longPressIndex(_ path: String) -> Int? {
        guard let i = nodeByPath[path], hoverAllowed(i), !subtreeExiting(i),
              !isNodeDisabled(i), flatNodes[i].el.handlers.hasLongPress else { return nil }
        return i
    }

    private func longPressTarget(at p: Vec2, mods: Mods, time: Double, now: Double) -> ArmedLongPress? {
        guard !pointerPositionLocked else { return nil }
        var index = rawGestureStartIndex(at: p)
        while let i = index, !subtreeExiting(i), hoverAllowed(i) {
            let node = flatNodes[i]
            if node.el.hasAuthoredHandlers, node.el.handlers.hasLongPress, !isNodeDisabled(i) {
                let handlers = node.el.handlers
                let delay = handlers.longPressDelay ?? touchLongPress()
                return ArmedLongPress(path: node.path, origin: p, point: p, due: now + delay,
                    slop: handlers.clickSlop ?? PressRun.clickSlop, mods: mods,
                    telemetry: currentPointerTelemetry, downTime: time, downClock: now, ownsTimer: true)
            }
            if node.el.isModal { break }
            index = node.parentIndex
        }
        return nil
    }

    internal func armMouseLongPress(at p: Vec2, mods: Mods, time: Double) {
        longPress.mouse = longPressTarget(at: p, mods: mods, time: time, now: time)
    }

    internal func moveMouseLongPress(to p: Vec2) {
        guard var arm = longPress.mouse else { return }
        guard abs(p.x - arm.origin.x) <= arm.slop && abs(p.y - arm.origin.y) <= arm.slop else {
            longPress.mouse = nil
            return
        }
        arm.point = p
        if let sample = pointerTelemetry.active { arm.telemetry = sample }
        longPress.mouse = arm
    }

    internal func fireMouseLongPress(at now: Double) {
        guard let arm = longPress.mouse, now >= arm.due else { return }
        longPress.mouse = nil
        withPointerTelemetry(arm.telemetry) {
            _ = fireLongPress(arm, at: arm.point, touch: false, now: now)
        }
    }

    internal func armTouchLongPress(at p: Vec2, time: Double, now: Double, suppressed: Bool) -> Double {
        longPress.downTelemetry = currentPointerTelemetry
        var arm = longPressTarget(at: p, mods: inputMachines.currentMods, time: time, now: now)
        if let path = arm?.path, case .pending(let source, _, _) = appDragState.phase,
           source.hasPrefix(path + "/") {
            arm?.ownsTimer = false
        }
        longPress.touch = arm
        if arm == nil && suppressed {
            longPress.timer.cancel()
            return .infinity
        }
        let explicit = arm?.ownsTimer == true
        let delay: Double
        if let arm, explicit {
            delay = nodeByPath[arm.path].flatMap { flatNodes[$0].el.handlers.longPressDelay } ?? touchLongPress()
        } else {
            delay = touchLongPress()
        }
        return longPress.timer.start(now: now, eventTime: time, delay: delay, explicit: explicit)
    }

    internal func cancelTouchHold() {
        longPress.touch = nil
        longPress.downTelemetry = nil
        longPress.timer.cancel()
    }

    internal func setTouchHoldPolicy(_ policy: TouchHoldPolicy) { longPress.timer.policy = policy }

    internal func takeTouchHoldCommand() -> TouchHoldCommand? { longPress.timer.takeCommand() }

    @discardableResult
    internal func confirmTouchHold(_ attempt: AttemptToken, at now: Double) -> Bool {
        guard pendingTouches.isEmpty, let finger = slice2State.touchFinger, case .pending = finger.mode else {
            cancelTouchHold()
            return false
        }
        return longPress.timer.confirm(attempt) && commitTouchHold(at: now)
    }

    @discardableResult
    internal func hostTouchHold(id: UInt64, at now: Double) -> Bool {
        guard pendingTouches.isEmpty, let finger = slice2State.touchFinger, finger.id == id,
              case .pending = finger.mode, longPress.touch?.ownsTimer != true else { return false }
        guard longPress.timer.hostHold() else { return false }
        return hostInput(.pointer) { commitTouchHold(at: now) }
    }

    /// The closest explicit hold takes precedence over an outer payload.
    /// An inner payload gets its normal device timeout and may decline.
    internal func resolveTouchHold(at p: Vec2, now: Double) -> (drag: Bool, secondary: Bool) {
        let target = longPress.touch
        longPress.touch = nil
        if let target {
            if !target.ownsTimer, liftTouchAppDrag(at: p, now: now) { return (true, false) }
            if let drag = fireLongPress(target, at: p, touch: true, now: now) { return (drag, false) }
            if target.ownsTimer { return (false, false) }
        }
        let lifted = liftTouchAppDrag(at: p, now: now)
        return (lifted, !lifted)
    }

    private func fireLongPress(_ arm: ArmedLongPress, at p: Vec2, touch: Bool, now: Double) -> Bool? {
        guard let i = longPressIndex(arm.path), let local = contactPosition(i, window: p) else { return nil }
        fillTextNearNode(i)
        let node = flatNodes[i]
        let sample = currentPointerTelemetry
        let event = PointerEvent(x: local.x, y: local.y, windowX: p.x, windowY: p.y,
            w: node.localSize.x, h: node.localSize.y, pressing: true,
            pointerKind: sample.kind, pointerId: sample.id, metrics: sample.metrics)
        let handler = node.el.handlers.onLongPress
        let drag = node.el.handlers.onLongPressDrag

        _ = cancelAppDragWith(escaped: false)
        _ = cancelActiveDrag(at: p, time: now)
        cancelActiveEdgeDrag(at: now)
        endKitPressRepeat()
        armedDragOut = nil
        pendingDragOutStart = nil
        inputMachines.currentDoubleClickPair = nil
        inputMachines.firstDoubleClick = nil
        inputMachines.pressClicks.clear()
        clickCount = 0
        lastClickTime = -.infinity
        primaryPointerHeld = false
        pressedPath = nil
        pressedKey = nil
        pressedLink = nil
        pressedTint = nil
        pressedPointerInside = false
        pointerPosition = p
        syncPressScale(at: cxSettings.scaledTime(at: now), cut: false)

        if let drag {
            var down = Drag(window: p, local: local, delta: .zero, startLocal: local, size: node.localSize,
                            mods: arm.mods, phase: .down, screen: screenPixels(at: p),
                            direction: node.flow == .rtl ? .rtl : .ltr).withTelemetry(sample)
            down.time = touch && arm.downTime.isFinite ? arm.downTime + max(0, now - arm.downClock) : now
            longPress.active = HeldLongPressDrag(path: node.path, key: node.key, drag: down,
                                               clock: now, touch: touch, handler: drag)
        }
        if let handler {
            var tx = makePressTx(at: now, button: .primary, mods: arm.mods, source: i)
            tx.pressWasTouchTap = touch
            if !touch { tx.pressActivationValue = pressActivations.held(.primary) }
            tx.pressPointValue = event
            let traceTiming = beginInteraction("on_long_press", 3, arm.path)
            defer { endInteraction(traceTiming) }
            invokeInputHandler(&tx, element: arm.path) { state, tx in handler(&state, event, &tx) }
            applyTx(tx, at: now)
        }
        if let active = longPress.active {
            invokeLongPressDrag(active, at: now)
            return true
        }
        return false
    }

    private func invokeLongPressDrag(_ active: HeldLongPressDrag<State>, at now: Double) {
        fillTextNearPath(active.path)
        var tx = makeTx(at: now, mods: active.drag.mods, sourcePath: active.path)
        tx.pressActivationValue = pressActivations.held(.primary)
        if !active.drag.touch { tx.pressActivationValue = pressActivations.held(.primary) }
        if active.drag.phase == .move { tx.instant() }
        let traceTiming = beginInteraction("on_long_press_drag", 2, active.path)
        defer { endInteraction(traceTiming) }
        invokeInputHandler(&tx, element: active.path) { state, tx in active.handler(&state, &active.drag, &tx) }
        applyTx(tx, at: now)
    }

    /// Capture persists until release and bypasses sibling hover and click
    /// targets. Keep the last mutable drag so data survives replacement views.
    @discardableResult
    internal func stepLongPressDrag(
        to p: Vec2, at now: Double, release: Bool = false, cancel: Bool = false, escaped: Bool = false
    ) -> Bool {
        guard let active = longPress.active else { return false }
        let sample = dragTelemetry(active.drag.telemetry)
        if !release && !cancel && p == active.drag.window && sample == active.drag.telemetry { return true }
        if release || cancel { longPress.active = nil }
        var drag = active.drag
        let origin = Vec2(drag.window.x - drag.delta.x, drag.window.y - drag.delta.y)
        drag.phase = release || cancel ? .up : .move
        drag.isCancelled = cancel
        drag.isEscaped = cancel && escaped
        drag.telemetry = sample
        drag.window = p
        drag.delta = Vec2(p.x - origin.x, p.y - origin.y)
        drag.screen = screenPixels(at: p)
        if let i = longPressIndex(active.path) {
            drag.local = contactPosition(i, window: p) ?? drag.local
            drag.startLocal = contactPosition(i, window: origin) ?? drag.startLocal
            drag.size = flatNodes[i].localSize
            drag.direction = flatNodes[i].flow == .rtl ? .rtl : .ltr
        }
        active.velocity.update(&drag, eventTime: drag.touch ? pointerTelemetry.touchEventTime : nil,
                               now: inputClock(at: drag.touch ? nowClock() : now))
        active.drag = drag
        invokeLongPressDrag(active, at: now)
        if release || cancel {
            hoverPaused = false
            releaseHoverHold()
            if !inputMachines.pressedLeft {
                refreshHover(at: now, isPointerEvent: true)
            }
            leaveAfterRelease(at: now)
        }
        return true
    }

    @discardableResult
    internal func cancelLongPressDrag(at now: Double, escaped: Bool = false) -> Bool {
        guard let active = longPress.active else { return false }
        return stepLongPressDrag(to: active.drag.window, at: now, cancel: true, escaped: escaped)
    }

    internal func syncLongPress(at now: Double) {
        if let mouse = longPress.mouse, longPressIndex(mouse.path) == nil { longPress.mouse = nil }
        if let touch = longPress.touch, longPressIndex(touch.path) == nil {
            longPress.touch = nil
            if touch.ownsTimer { longPress.timer.cancel() }
        }
        guard let active = longPress.active else { return }
        if let i = longPressIndex(active.path), let handler = flatNodes[i].el.handlers.onLongPressDrag {
            active.handler = handler
        } else {
            cancelLongPressDrag(at: now)
        }
    }
}
