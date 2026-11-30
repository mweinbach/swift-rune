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
            if let tid = cap.touchId {
                if isTouching {
                    touchUp(id: tid, at: windowPos, time: now, cancelled: true)
                }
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
        guard let cap = sync2921.activeEdgeDrag else { return }
        sync2921.activeEdgeDrag = nil
        guard cap.started else { return }
        deliverEdgeDrag(cap, phase: .up, windowPos: cap.lastWindow, delta: .zero, cancelled: true, at: now)
    }

    private func deliverEdgeDrag(
        _ cap: ActiveEdgeDragCapture<State>,
        phase: DragPhase,
        windowPos: Vec2,
        delta: Vec2,
        cancelled: Bool,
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
            edge: cap.edge,
            direction: cap.direction
        )
        var tx = makeTx(at: now, mods: cap.mods)
        cap.handler(&state, &drag, &tx)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
    }
}

// MARK: - Declarative Pointer Lock (`crates/rune/src/runtime/input/pointer_lock.rs`)

extension Runtime {
    /// Whether pointer lock is currently held (`Cx.pointerLocked`).
    public var isPointerLocked: Bool {
        sync2921.pointerLock.isLocked
    }

    /// Configures whether the host platform supports pointer lock and whether grants are async (web).
    public func configurePointerLock(supported: Bool, asyncGrant: Bool = false) {
        sync2921.pointerLock.supported = supported
        sync2921.pointerLock.asyncGrant = asyncGrant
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

    /// Delivers a relative mouse-motion delta `(dx, dy)` in logical points while pointer lock is held (`Runtime::pointer_motion`).
    public func pointerMotion(dx: Float, dy: Float, at now: Double? = nil) {
        guard sync2921.pointerLock.isLocked, dx.isFinite, dy.isFinite, (dx != 0 || dy != 0) else { return }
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
