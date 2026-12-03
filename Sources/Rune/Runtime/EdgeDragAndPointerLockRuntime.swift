import Foundation
import RuneMotion

// MARK: - Edge-Swipe Drag Routing (`crates/rune/src/runtime/input/edge_drag.rs`)

extension Runtime {
    /// Checks whether a touch or pointer starting at `windowPos` lands inside any element's
    /// `El.onEdgeDrag(edge, width:)` capture band, respecting `safeArea`, occlusion, and modals.
    internal func matchEdgeDrag(at windowPos: Vec2, touchId: UInt64?, mods: Mods) -> ActiveEdgeDragCapture<State>? {
        let topHit = hitTest(at: windowPos, predicate: { _ in true })
        let topIdx = topHit?.node.index

        // Walk from innermost hit node up through ancestors (`edge_drag.rs:105`: innermost matching ancestor wins).
        let candidates: [Int]
        if let topIdx {
            var chain: [Int] = []
            var cur: Int? = topIdx
            while let i = cur, flatNodes.indices.contains(i) {
                chain.append(i)
                cur = flatNodes[i].parentIndex
            }
            candidates = chain
        } else {
            candidates = flatNodes.indices.reversed().filter { !flatNodes[$0].el.handlers.edgeDrags.isEmpty }
        }

        let safe = cxSettings.safeAreaInsets // [top, right, bottom, left]
        let safeTop = safe[0]
        let safeRight = safe[1]
        let safeBottom = safe[2]
        let safeLeft = safe[3]
        for idx in candidates {
            let node = flatNodes[idx]
            guard !node.effectiveInert, !subtreeExiting(idx), hoverAllowed(idx), !node.el.a11yDisabled else { continue }
            guard node.el.hasAuthoredHandlers, !node.el.handlers.edgeDrags.isEmpty else { continue }

            let rect = presentedRectByPath[node.path] ?? node.targetRect
            guard halfOpenContains(rect, windowPos) else { continue }

            // Compute matching edges with effective safe-area inset extension when aligned to window edge.
            var bestEdge: (edge: SwipeEdge, distance: Float, handler: (inout State, inout Drag, inout Tx) -> Void)? = nil
            for (edge, spec) in node.el.handlers.edgeDrags {
                guard spec.width > 0 else { continue }
                let dist: Float
                let effectiveBand: Float
                switch edge {
                case .left:
                    dist = windowPos.x - rect.left
                    effectiveBand = spec.width + (rect.left <= 1.0 ? safeLeft : 0)
                case .right:
                    dist = rect.right - windowPos.x
                    effectiveBand = spec.width + (abs(rect.right - viewport.x) <= 1.0 ? safeRight : 0)
                case .top:
                    dist = windowPos.y - rect.top
                    effectiveBand = spec.width + (rect.top <= 1.0 ? safeTop : 0)
                case .bottom:
                    dist = rect.bottom - windowPos.y
                    effectiveBand = spec.width + (abs(rect.bottom - viewport.y) <= 1.0 ? safeBottom : 0)
                }
                guard dist >= 0 && dist <= effectiveBand else { continue }
                if bestEdge == nil || dist < bestEdge!.distance {
                    bestEdge = (edge, dist, spec.handler)
                }
            }

            if let match = bestEdge {
                let scale = max(1e-4, node.inheritedScale)
                let startLocal = Vec2((windowPos.x - rect.x) / scale, (windowPos.y - rect.y) / scale)
                return ActiveEdgeDragCapture(
                    path: node.path,
                    edge: match.edge,
                    touchId: touchId,
                    startWindow: windowPos,
                    startLocal: startLocal,
                    lastWindow: windowPos,
                    scale: scale,
                    nodeSize: Vec2(rect.width / scale, rect.height / scale),
                    direction: node.flow == .rtl ? .rtl : .ltr,
                    mods: mods,
                    started: false,
                    handler: match.handler
                )
            }
        }
        return nil
    }

    /// Starts tracking a candidate edge drag when a touch or primary press starts inside an edge band.
    @discardableResult
    internal func beginEdgeDragIfMatched(at windowPos: Vec2, touchId: UInt64?, mods: Mods, at now: Double) -> Bool {
        guard let capture = matchEdgeDrag(at: windowPos, touchId: touchId, mods: mods) else { return false }
        sync2921.activeEdgeDrag = capture
        _ = now
        return true
    }

    /// Advances an active edge drag; returns `true` when the edge drag consumed the move.
    @discardableResult
    internal func advanceActiveEdgeDrag(to windowPos: Vec2, touchId: UInt64?, at now: Double) -> Bool {
        guard var cap = sync2921.activeEdgeDrag else { return false }
        if cap.touchId != touchId { return false }
        let dx = windowPos.x - cap.startWindow.x
        let dy = windowPos.y - cap.startWindow.y

        if !cap.started {
            let slop: Float = 4.0
            let dist = hypotf(dx, dy)
            // Stay passive under slop so taps/clicks inside the edge band complete normally.
            guard dist >= slop else { return false }
            // Verify movement matches the edge's inward direction; otherwise release to normal gestures.
            let inward: Bool
            switch cap.edge {
            case .left:   inward = dx > 0 && abs(dx) >= abs(dy)
            case .right:  inward = dx < 0 && abs(dx) >= abs(dy)
            case .top:    inward = dy > 0 && abs(dy) >= abs(dx)
            case .bottom: inward = dy < 0 && abs(dy) >= abs(dx)
            }
            guard inward else {
                sync2921.activeEdgeDrag = nil
                return false
            }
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

        let stepDelta = Vec2(windowPos.x - cap.lastWindow.x, windowPos.y - cap.lastWindow.y)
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
        let stepDelta = Vec2(windowPos.x - cap.lastWindow.x, windowPos.y - cap.lastWindow.y)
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
        deliverEdgeDrag(cap, phase: .up, windowPos: cap.lastWindow, delta: .zero, cancelled: true, escaped: escaped, at: now)
        return true
    }

    /// `cancel_drag` triggered by Escape (`pointer/drag.rs::escape_drag`, eab1bc147): cancels a held
    /// edge drag, else a held pointer/touch drag or text-selection drag, marking the queued cancelled
    /// `.up` with `Drag.escaped()` as well as `Drag.cancelled()`. False when no drag is held.
    @discardableResult
    internal func escapeDrag(at now: Double) -> Bool {
        if cancelAppDragWith(escaped: true) { return true }
        if cancelActiveEdgeDrag(at: now, escaped: true) { return true }
        return cancelActiveDrag(at: nil, time: now, escaped: true)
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
        let local = Vec2(
            cap.startLocal.x + (windowPos.x - cap.startWindow.x) / cap.scale,
            cap.startLocal.y + (windowPos.y - cap.startWindow.y) / cap.scale
        )
        var drag = Drag(
            window: windowPos,
            local: local,
            delta: delta,
            startLocal: cap.startLocal,
            size: cap.nodeSize,
            clicks: 1,
            mods: cap.mods,
            phase: phase,
            isCancelled: cancelled,
            isEscaped: escaped,
            edge: cap.edge,
            direction: cap.direction
        )
        var tx = makeTx(at: now, mods: cap.mods)
        cap.handler(&state, &drag, &tx)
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
            hoveredPath = nil
            hoveredKey = nil
            hoveredCallbackPaths = []
            hoveredLink = nil
            sync2921.hoveredLinkPath = nil
            sync2921.hoveredLinkId = nil
            sync2921.hoveredLinkRect = nil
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

    /// Finds the topmost eligible mounted element asking for `El.pointerLock`.
    internal func pointerLockTargetIndex() -> Int? {
        guard sync2921.pointerLock.supported else { return nil }
        for i in flatNodes.indices.reversed() {
            let node = flatNodes[i]
            guard !node.effectiveInert, !subtreeExiting(i), hoverAllowed(i), !node.el.a11yDisabled else { continue }
            guard node.el.hasAuthoredHandlers, node.el.handlers.pointerLockHandler != nil else { continue }
            let rect = presentedRectByPath[node.path] ?? node.targetRect
            if rect.width > 0 && rect.height > 0 {
                return i
            }
        }
        return nil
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
        var tx = makeTx(at: t)
        handler(&state, Vec2(dx, dy), &tx)
        applyTx(tx, at: t, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
    }
}
