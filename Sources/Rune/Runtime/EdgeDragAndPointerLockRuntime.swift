import Foundation
import RuneMotion

// MARK: - Edge-Swipe Drag Routing (`crates/rune/src/runtime/input/edge_drag.rs`)

extension Runtime {
    /// Edge ownership follows the raw hit chain. An overlay allowing wheel
    /// events through still blocks edge grabs. The band belongs to the window
    /// (including its safe area) even when the handler is on an inset child.
    internal func edgeDragCandidates(at point: Vec2) -> [SwipeEdge: String] {
        var candidates: [SwipeEdge: String] = [:]
        let safe = cxSettings.safeAreaInsets
        var current = rawGestureStartIndex(at: point)
        while let i = current, hoverAllowed(i), !subtreeExiting(i) {
            let node = flatNodes[i]
            current = node.parentIndex
            guard node.el.hasAuthoredHandlers, !node.el.handlers.edgeDrags.isEmpty,
                  !node.effectiveInert, !isNodeDisabled(i),
                  let geometry = hitGeometryByPath[node.path], geometry.contains(point) else { continue }
            for (edge, spec) in node.el.handlers.edgeDrags where candidates[edge] == nil && spec.width > 0 {
                let inZone: Bool
                switch edge {
                case .left:   inZone = point.x <= safe[3] + spec.width
                case .right:  inZone = point.x >= viewport.x - safe[1] - spec.width
                case .top:    inZone = point.y <= safe[0] + spec.width
                case .bottom: inZone = point.y >= viewport.y - safe[2] - spec.width
                }
                if inZone { candidates[edge] = node.path }
            }
        }
        return candidates
    }

    private func edgeCapture(
        _ edge: SwipeEdge, path: String, at point: Vec2, touchId: UInt64?, mods: Mods
    ) -> ActiveEdgeDragCapture<State>? {
        guard let i = nodeByPath[path], hoverAllowed(i), !subtreeExiting(i), !isNodeDisabled(i),
              let spec = flatNodes[i].el.handlers.edgeDrags[edge],
              let geometry = hitGeometryByPath[path] else { return nil }
        let node = flatNodes[i]
        let scale = max(1e-4, node.inheritedScale)
        let local = geometry.turn?.unturnPoint(point) ?? point
        let start = Vec2((local.x - geometry.rect.x) / scale, (local.y - geometry.rect.y) / scale)
        return ActiveEdgeDragCapture(
            path: path, edge: edge, touchId: touchId,
            telemetry: currentPointerTelemetry.withTouch(touchId != nil),
            startWindow: point, startLocal: start, lastWindow: point, scale: scale,
            nodeSize: Vec2(node.targetRect.width, node.targetRect.height),
            direction: node.flow == .rtl ? .rtl : .ltr, mods: mods,
            started: false, handler: spec.handler
        )
    }

    internal func matchEdgeDrag(at windowPos: Vec2, touchId: UInt64?, mods: Mods) -> ActiveEdgeDragCapture<State>? {
        let candidates = edgeDragCandidates(at: windowPos)
        guard !candidates.isEmpty,
              let edge = [SwipeEdge.left, .right, .top, .bottom].first(where: { candidates[$0] != nil }),
              let path = candidates[edge],
              var pending = edgeCapture(edge, path: path, at: windowPos, touchId: touchId, mods: mods) else {
            return nil
        }
        pending.candidates = candidates
        return pending
    }

    private func edgeMovingInward(dx: Float, dy: Float) -> SwipeEdge? {
        if dx > abs(dy) { return .left }
        if -dx > abs(dy) { return .right }
        if dy > abs(dx) { return .top }
        if -dy > abs(dx) { return .bottom }
        // Exactly diagonal motion leaves the gesture to the ordinary drag.
        return nil
    }

    /// Starts tracking a candidate edge drag when a touch or primary press starts inside an edge band.
    @discardableResult
    internal func beginEdgeDragIfMatched(at windowPos: Vec2, touchId: UInt64?, mods: Mods, at now: Double) -> Bool {
        guard var capture = matchEdgeDrag(at: windowPos, touchId: touchId, mods: mods) else { return false }
        let stamp = inputClock(at: touchId == nil ? now : nowClock())
        capture.history = DragSampleHistory(time: touchId == nil ? stamp : now, now: stamp, touch: touchId != nil, pressMods: mods)
        sync2921.activeEdgeDrag = capture
        return true
    }

    /// Advances an active edge drag; returns `true` when the edge drag consumed the move.
    @discardableResult
    internal func advanceActiveEdgeDrag(to windowPos: Vec2, touchId: UInt64?, at now: Double) -> Bool {
        guard var cap = sync2921.activeEdgeDrag else { return false }
        if cap.touchId != touchId { return false }
        cap.telemetry = dragTelemetry(cap.telemetry)
        let dx = windowPos.x - cap.startWindow.x
        let dy = windowPos.y - cap.startWindow.y

        if !cap.started {
            let dist = hypotf(dx, dy)
            // Mouse drags retain the shorter desktop press threshold.
            guard touchId == nil ? dist >= 4 : dist > 8 else {
                cap.history?.observe(delta: Vec2(dx, dy), eventTime: now, now: inputClock(at: touchId == nil ? now : nowClock()))
                return false
            }
            guard let edge = edgeMovingInward(dx: dx, dy: dy),
                  let path = cap.candidates[edge],
                  var chosen = edgeCapture(edge, path: path, at: cap.startWindow, touchId: touchId, mods: cap.mods)
            else {
                sync2921.activeEdgeDrag = nil
                return false
            }
            chosen.history = cap.history
            chosen.telemetry = cap.telemetry
            cap = chosen
            // Take over from any underlying tap/press/drag/touch once inward slop is crossed.
            if cap.touchId != nil {
                cancelSingleTouchForGestureTakeover(at: now)
            } else {
                cancelPointerForTouchHold(at: now)
            }
            cap.started = true
            let stepDelta = Vec2(windowPos.x - cap.startWindow.x, windowPos.y - cap.startWindow.y)
            cap.lastWindow = windowPos
            sync2921.activeEdgeDrag = cap
            deliverEdgeDrag(cap, phase: .down, windowPos: cap.startWindow, delta: .zero, cancelled: false, at: now)
            deliverEdgeDrag(cap, phase: .move, windowPos: windowPos, delta: stepDelta, cancelled: false, at: now)
            return true
        }

        let stepDelta = Vec2(windowPos.x - cap.startWindow.x, windowPos.y - cap.startWindow.y)
        cap.lastWindow = windowPos
        sync2921.activeEdgeDrag = cap
        deliverEdgeDrag(cap, phase: .move, windowPos: windowPos, delta: stepDelta, cancelled: false, at: now)
        return true
    }

    /// Finishes or cancels an active edge drag; returns `true` if a started edge drag consumed the release.
    @discardableResult
    internal func endActiveEdgeDrag(at windowPos: Vec2, touchId: UInt64?, cancelled: Bool, at now: Double) -> Bool {
        guard let cap = sync2921.activeEdgeDrag, cap.touchId == touchId else { return false }
        sync2921.activeEdgeDrag = nil
        guard cap.started else { return false }
        let stepDelta = Vec2(windowPos.x - cap.startWindow.x, windowPos.y - cap.startWindow.y)
        deliverEdgeDrag(cap, phase: .up, windowPos: windowPos, delta: stepDelta, cancelled: cancelled, at: now)
        return true
    }

    internal func cancelActiveEdgeDrag(at now: Double) {
        _ = cancelActiveEdgeDrag(at: now, escaped: false)
    }

    /// Cancels the active edge drag, marking its cancelled `.up` escaped when Escape triggered it
    /// (`edge_drag.rs::cancel_edge_drag_with`, eab1bc147). False when no started edge drag is held.
    @discardableResult
    internal func cancelActiveEdgeDrag(at now: Double, escaped: Bool) -> Bool {
        guard let cap = sync2921.activeEdgeDrag else { return false }
        sync2921.activeEdgeDrag = nil
        guard cap.started else { return false }
        let total = Vec2(cap.lastWindow.x - cap.startWindow.x, cap.lastWindow.y - cap.startWindow.y)
        deliverEdgeDrag(cap, phase: .up, windowPos: cap.lastWindow, delta: total, cancelled: true, escaped: escaped, at: now)
        return true
    }

    /// `cancel_drag` triggered by Escape (`pointer/drag.rs::escape_drag`, eab1bc147): cancels a held
    /// edge drag, else a held pointer/touch drag or text-selection drag, marking the queued cancelled
    /// `.up` with `Drag.escaped()` as well as `Drag.cancelled()`. False when no drag is held.
    @discardableResult
    internal func escapeDrag(at now: Double) -> Bool {
        longPress.mouse = nil
        let left = pointerHasLeft
        let secondary = activeDrag?.button == .secondary
        guard cancelLongPressDrag(at: now, escaped: true) || cancelAppDragWith(escaped: true) ||
              cancelActiveEdgeDrag(at: now, escaped: true) || cancelActiveDrag(at: nil, time: now, escaped: true)
        else { return false }
        if secondary { inputMachines.secondaryCapture = .up }
        restoreHoverAfterRelease(at: now, left: left)
        return true
    }

    private func deliverEdgeDrag(
        _ cap: ActiveEdgeDragCapture<State>,
        phase: DragPhase,
        windowPos: Vec2,
        delta: Vec2,
        cancelled: Bool,
        escaped: Bool = false,
        at now: Double
    ) {
        // A drawer can move while held. Reproject both endpoints through
        // its current transform, preserving physical window-space deltas.
        let live = hitGeometryByPath[cap.path]
        let scale = nodeByPath[cap.path].map { max(1e-4, flatNodes[$0].inheritedScale) } ?? cap.scale
        func project(_ p: Vec2) -> Vec2 {
            if let geometry = live {
                let pt = geometry.turn?.unturnPoint(p) ?? p
                return Vec2((pt.x - geometry.rect.x) / scale, (pt.y - geometry.rect.y) / scale)
            }
            return Vec2(cap.startLocal.x + (p.x - cap.startWindow.x) / cap.scale,
                        cap.startLocal.y + (p.y - cap.startWindow.y) / cap.scale)
        }
        let local = project(windowPos)
        var drag = Drag(
            window: windowPos,
            local: local,
            delta: delta,
            startLocal: project(cap.startWindow),
            size: cap.nodeSize,
            clicks: 1,
            mods: cap.mods,
            phase: phase,
            isCancelled: cancelled,
            isEscaped: escaped,
            screen: screenPixels(at: windowPos),
            edge: cap.edge,
            direction: cap.direction
        ).withTelemetry(dragTelemetry(cap.telemetry).withTouch(cap.touchId != nil))
        var tx = makeTx(at: now, mods: cap.mods, sourcePath: cap.path)
        if phase == .down {
            drag.time = cap.history?.downTime ?? now
            drag.pressModifiers = cap.mods
        } else {
            cap.history?.prepare(&drag, eventTime: pointerTelemetry.touchEventTime, now: inputClock(at: drag.touch ? nowClock() : now))
        }
        let traceTiming = beginInteraction("on_edge_drag", 2, cap.path)
        defer { endInteraction(traceTiming) }
        invokeInputHandler(&tx, element: cap.path) { state, tx in cap.handler(&state, &drag, &tx) }
        cap.history?.store(drag)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
    }
}

// MARK: - Unified Pointer Lock & Programmatic Pointer Mode (`crates/rune/src/runtime/input/pointer_lock.rs`)

extension Runtime {
    /// Whether declarative pointer lock is currently held (`Cx.pointerLocked`).
    public var isPointerLocked: Bool {
        sync2921.pointerLock.isLocked
    }

    /// Platform-applied programmatic pointer mode (`Runtime::pointer_mode`, `#2924`).
    public var pointerMode: PointerMode {
        sync2921.pointerLock.appliedMode
    }

    /// Programmatic pointer mode last requested via `Tx.setPointerMode(_:)`.
    public var requestedPointerMode: PointerMode {
        sync2921.pointerLock.requestedMode
    }

    /// Whether the OS cursor should be hidden by declarative lock or programmatic pointer mode.
    public var hidesCursor: Bool {
        sync2921.pointerLock.hidesCursor
    }

    /// Whether raw relative pointer motion deltas should be delivered to `pointerMotion(dx:dy:at:)`.
    public var wantsRawPointerMotion: Bool {
        sync2921.pointerLock.wantsRawMotion
    }

    /// Whether programmatic `.locked` mode is diverting mouse buttons and cursor moves from elements.
    public var divertsPointerInput: Bool {
        sync2921.pointerLock.divertsPointerInput
    }

    /// Whether cursor coordinates are frozen (either declarative lock or programmatic `.locked`).
    internal var pointerPositionLocked: Bool {
        sync2921.pointerLock.isLocked || sync2921.pointerLock.divertsPointerInput
    }

    /// Configures whether the host platform supports pointer lock and whether grants are async (web).
    public func configurePointerLock(supported: Bool, asyncGrant: Bool = false) {
        let policy: PointerLockPolicy
        if !supported {
            policy = .unsupported
        } else {
            policy = asyncGrant ? .async : .immediate
        }
        setPointerLockPolicy(policy)
    }

    /// Sets the host pointer-lock grant policy (`.immediate`, `.async`, or `.unsupported`).
    public func setPointerLockPolicy(_ policy: PointerLockPolicy, at now: Double? = nil) {
        if sync2921.pointerLock.setPolicy(policy) {
            cxSettings.pointerLocked = sync2921.pointerLock.isLocked
            cxSettings.pointerMode = sync2921.pointerLock.appliedMode
            dirtyCommit(at: now ?? currentTime)
        }
    }

    /// Updates the requested programmatic pointer mode (idempotent when unchanged).
    public func setPointerMode(_ mode: PointerMode, at now: Double? = nil) {
        if sync2921.pointerLock.setProgrammatic(mode) {
            cxSettings.pointerMode = sync2921.pointerLock.appliedMode
            dirtyCommit(at: now ?? currentTime)
        }
    }

    /// Updates window focus for programmatic pointer mode (releases on blur, re-arms on return).
    @discardableResult
    public func syncPointerFocus(_ focused: Bool, at now: Double? = nil) -> Bool {
        if sync2921.pointerLock.setWindowFocused(focused) {
            cxSettings.pointerMode = sync2921.pointerLock.appliedMode
            dirtyCommit(at: now ?? currentTime)
            return true
        }
        return false
    }

    /// Reports the OS-applied programmatic pointer mode back from the desktop window host.
    /// Marks the view dirty when the applied mode changed and clears active element press/drag/hover
    /// when entering programmatic `.locked` input diversion.
    public func reportAppliedPointerMode(_ applied: PointerMode, at now: Double? = nil) {
        let t = now ?? currentTime
        let divertedBefore = divertsPointerInput
        if sync2921.pointerLock.reportApplied(applied) {
            cxSettings.pointerMode = sync2921.pointerLock.appliedMode
            dirtyCommit(at: t)
        }
        if !divertedBefore && divertsPointerInput {
            _ = cancelActiveDrag(at: nil, time: t)
            cancelActiveEdgeDrag(at: t)
            pressedPath = nil
            pressedKey = nil
            pressedLink = nil
            primaryPointerHeld = false
            secondaryPointerHeld = false
            pressedTint = nil
            inputMachines.secondaryCapture = .up
            inputMachines.controlClick = .ordinary
            hoveredPath = nil
            hoveredKey = nil
            hoveredCallbackPaths = []
            hoveredLink = nil
            endLinkHover(at: t)
        }
    }

    /// Unified effective grab and active programmatic mode for desktop window hosts.
    public func pointerGrabDesire(focused: Bool) -> PointerDesire {
        _ = syncPointerLock(at: currentTime)
        _ = sync2921.pointerLock.takeEffect()
        return sync2921.pointerLock.desire(focused: focused)
    }

    /// Records a mouse button event into the raw pointer button stream while programmatic mode is
    /// taken. Returns `true` when the button event must be diverted from elements (programmatic `.locked`).
    @discardableResult
    public func recordRawPointerButton(_ button: PointerButton, pressed: Bool) -> Bool {
        guard sync2921.pointerLock.isProgrammaticTaken else { return false }
        sync2921.pointerLock.pushRawButton(button, pressed: pressed)
        return sync2921.pointerLock.divertsPointerInput
    }

    /// Drains summed raw mouse motion in logical points recorded while programmatic pointer mode was taken.
    public func takeRawPointerMotion() -> Vec2 {
        sync2921.pointerLock.takeRawMotion()
    }

    /// Drains raw mouse button events recorded while programmatic pointer mode was taken, in arrival order.
    public func takeRawPointerButtons() -> [PointerButtonEvent] {
        sync2921.pointerLock.takeRawButtons()
    }

    internal func pointerLockEligible(_ i: Int) -> Bool {
        guard flatNodes.indices.contains(i) else { return false }
        let node = flatNodes[i]
        guard !node.effectiveInert, !subtreeExiting(i), hoverAllowed(i), !node.el.a11yDisabled,
              node.el.hasAuthoredHandlers, node.el.handlers.pointerLockHandler != nil else { return false }
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        return rect.width > 0 && rect.height > 0
    }

    /// Finds the topmost eligible mounted element asking for `El.pointerLock`.
    internal func pointerLockTargetIndex() -> Int? {
        guard sync2921.pointerLock.supported else { return nil }
        return flatNodes.indices.reversed().first(where: pointerLockEligible)
    }

    @discardableResult
    internal func stepPointerLock(_ event: PointerLockEvent, at now: Double) -> Bool {
        let flipped = sync2921.pointerLock.step(event)
        if flipped {
            cxSettings.pointerLocked = sync2921.pointerLock.isLocked
            dirtyCommit(at: now)
        }
        return flipped
    }

    /// Synchronizes pointer lock with whether an eligible element currently asks for it.
    @discardableResult
    public func syncPointerLock(at now: Double? = nil) -> Bool {
        let targetIdx = pointerLockTargetIndex()
        sync2921.pointerLockTargetPath = targetIdx.map { flatNodes[$0].path }
        return stepPointerLock(.asked(targetIdx != nil), at: now ?? currentTime)
    }

    /// Attempts to capture pointer lock when a primary mouse press lands on the asking element.
    internal func tryCapturePointerLock(at pos: Vec2, targetPath: String?, touch: Bool, at now: Double) {
        guard !touch, !sync2921.pointerLock.isLocked, !sync2921.pointerLock.isPending,
              sync2921.pointerLock.supported else { return }
        guard let lockIdx = pointerLockTargetIndex() else { return }
        let lockPath = flatNodes[lockIdx].path
        let rect = presentedRectByPath[lockPath] ?? flatNodes[lockIdx].targetRect
        guard halfOpenContains(rect, pos) else { return }
        if let targetPath, targetPath != lockPath {
            // Do not hijack clicks on a nested interactive control inside the pointer-lock element.
            if let tIdx = nodeByPath[targetPath], isInteractivePickTarget(tIdx) {
                return
            }
        }
        sync2921.pointerLockTargetPath = lockPath
        _ = stepPointerLock(.asked(true), at: now)
        _ = stepPointerLock(.pressed, at: now)
    }

    /// Releases an active or pending pointer lock (e.g. Escape, focus loss, pointer cancel).
    @discardableResult
    public func releasePointerLock(at now: Double? = nil) -> Bool {
        stepPointerLock(.released, at: now ?? currentTime)
    }

    /// Async host callback when browser grants pointer lock (`pointerlockchange`).
    @discardableResult
    public func pointerLockGranted(at now: Double? = nil) -> Bool {
        let t = now ?? currentTime
        _ = syncPointerLock(at: t)
        return stepPointerLock(.granted, at: t)
    }

    /// Async host callback when browser exits or refuses pointer lock (`pointerlockerror`).
    @discardableResult
    public func pointerLockLost(at now: Double? = nil) -> Bool {
        stepPointerLock(.platformReleased, at: now ?? currentTime)
    }

    /// Takes any grab/ungrab effect owed to the desktop or web host (`Runtime::take_pointer_lock_effect`).
    public func takePointerLockEffect() -> PointerLockEffect? {
        _ = syncPointerLock(at: currentTime)
        return sync2921.pointerLock.takeEffect()
    }

    /// Delivers a relative mouse-motion delta `(dx, dy)` in logical points while declarative
    /// pointer lock or programmatic pointer mode (grabbed or hidden) is active (`Runtime::pointer_motion`).
    public func pointerMotion(dx: Float, dy: Float, at now: Double? = nil) {
        guard dx.isFinite, dy.isFinite, (dx != 0 || dy != 0) else { return }
        if sync2921.pointerLock.isProgrammaticTaken {
            sync2921.pointerLock.pushRawMotion(dx: dx, dy: dy)
        }
        guard sync2921.pointerLock.isLocked else { return }
        let t = now ?? currentTime
        let targetIdx = sync2921.pointerLockTargetPath.flatMap { nodeByPath[$0] } ?? pointerLockTargetIndex()
        guard let idx = targetIdx,
              flatNodes.indices.contains(idx),
              let handler = flatNodes[idx].el.handlers.pointerLockHandler else { return }
        var tx = makeTx(at: t, source: idx)
        let traceTiming = beginInteraction("pointer_lock", 1, flatNodes[idx].path)
        defer { endInteraction(traceTiming) }
        invokeInputHandler(&tx, element: flatNodes[idx].path) { state, tx in handler(&state, Vec2(dx, dy), &tx) }
        applyTx(tx, at: t, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
    }
}
