import Foundation
import RuneMotion

// MARK: - Multi-Touch Pinch, Pan, Rotate & Drag-Axis Machine (`crates/rune/src/runtime/input/touch_machine.rs`)

extension Runtime {
    /// Finds the innermost handler along `gestureStartIndex(at:)` that satisfies `predicate`.
    private func touchGestureOwnerPath(at point: Vec2, predicate: (ElementHandlers<State>) -> Bool) -> String? {
        guard let startIdx = gestureStartIndex(at: point) else { return nil }
        var cur: Int? = startIdx
        while let i = cur, flatNodes.indices.contains(i) {
            let n = flatNodes[i]
            if n.effectiveInert || subtreeExiting(i) { break }
            if n.el.hasAuthoredHandlers && predicate(n.el.handlers) {
                return n.path
            }
            if n.el.isModal { break }
            cur = n.parentIndex
        }
        return nil
    }

    private func touchLocalPoint(path: String, at windowPos: Vec2) -> Vec2 {
        guard let idx = nodeByPath[path] else { return windowPos }
        let node = flatNodes[idx]
        let rect = presentedRectByPath[path] ?? node.targetRect
        let scale = max(1e-4, node.inheritedScale)
        return Vec2((windowPos.x - rect.x) / scale, (windowPos.y - rect.y) / scale)
    }

    /// Checks whether any element on the hit chain specifies `El.touchDragAxis(horizontal:)` (`99f1ac201`).
    internal func touchDragAxisConstraint(at point: Vec2) -> Bool? {
        guard let startIdx = gestureStartIndex(at: point) else { return nil }
        var cur: Int? = startIdx
        while let i = cur, flatNodes.indices.contains(i) {
            let n = flatNodes[i]
            if let horizontal = n.el._cold?.touchDragHorizontal {
                return horizontal
            }
            if n.el.handlers.onDrag != nil {
                return nil
            }
            cur = n.parentIndex
        }
        return nil
    }

    /// True if a plain `onDrag` element sits under `point`, suppressing long-press secondary menu (`99f1ac201`).
    internal func suppressesTouchLongPressMenu(at point: Vec2) -> Bool {
        guard let startIdx = gestureStartIndex(at: point) else { return false }
        var cur: Int? = startIdx
        while let i = cur, flatNodes.indices.contains(i) {
            let n = flatNodes[i]
            if n.el.hasAuthoredHandlers && n.el.handlers.onDrag != nil {
                return true
            }
            if n.el.hasAuthoredHandlers && (n.el.handlers.onSecondaryClick != nil || n.el.handlers.editLens != nil) {
                return false
            }
            cur = n.parentIndex
        }
        return false
    }

    /// Intercepts multi-touch (2-finger pinch -> `onMagnify`, 2-finger pan -> `onWheel(touch: true)`,
    /// 2-finger twist -> `onRotate`) and `El.onEdgeDrag` before single-finger touch handling.
    /// Returns `true` when the touch event was consumed by multi-touch or edge-drag routing.
    @discardableResult
    internal func interceptMultiOrEdgeTouch(id: UInt64, phase: TouchPhase, at pos: Vec2, time: Double) -> Bool {
        switch phase {
        case .started:
            sync2921.activeTouches[id] = TouchPoint(id: id, pos: pos, startPos: pos, time: time)
            if sync2921.activeTouches.count == 1 {
                // Cancel any prior edge drag (e.g. mouse or lost touch) before arming the new touch candidate.
                if sync2921.activeEdgeDrag != nil {
                    cancelActiveEdgeDrag(at: time)
                }
                // Arm edge-drag candidate passively without blocking single-finger tap/scroll
                // until inward slop is actually crossed (`edge_drag.rs` + `touch_machine.rs`).
                _ = beginEdgeDragIfMatched(at: pos, touchId: id, mods: .none, at: time)
                let axis = touchDragAxisConstraint(at: pos)
                sync2921.touchMultiPhase = .oneFinger(id: id, axisLocked: axis)
                return false
            }
            if sync2921.activeTouches.count == 2 {
                // Cancel any pending single-finger edge drag when second finger lands.
                cancelActiveEdgeDrag(at: time)
                let pts = Array(sync2921.activeTouches.values).sorted { $0.id < $1.id }
                let a = pts[0]
                let b = pts[1]
                let mid = Vec2((a.pos.x + b.pos.x) * 0.5, (a.pos.y + b.pos.y) * 0.5)
                let dist = max(1.0, hypotf(b.pos.x - a.pos.x, b.pos.y - a.pos.y))
                let angle = atan2f(b.pos.y - a.pos.y, b.pos.x - a.pos.x)

                let magOwner = touchGestureOwnerPath(at: mid) { $0.onMagnify != nil }
                let wheelOwner = touchGestureOwnerPath(at: mid) { $0.onWheel != nil }
                let rotOwner = touchGestureOwnerPath(at: mid) { $0.onRotate != nil }

                // Only hijack into a two-finger canvas gesture when an eligible multi-touch
                // handler exists; otherwise let single-touch contact tracking keep ownership.
                guard magOwner != nil || wheelOwner != nil || rotOwner != nil else {
                    return false
                }

                cancelSingleTouchForGestureTakeover(at: time)

                if let magOwner {
                    dispatchTouchMagnify(ownerPath: magOwner, delta: 0, mid: mid, phase: .began, at: time)
                }
                if let wheelOwner {
                    dispatchTouchPanWheel(ownerPath: wheelOwner, dx: 0, dy: 0, mid: mid, phase: .began, at: time)
                }
                if let rotOwner {
                    dispatchTouchRotate(ownerPath: rotOwner, degrees: 0, mid: mid, phase: .began, at: time)
                }

                sync2921.touchMultiPhase = .twoFinger(
                    idA: a.id,
                    idB: b.id,
                    lastMid: mid,
                    lastDist: dist,
                    lastAngle: angle,
                    magnifyOwner: magOwner,
                    wheelOwner: wheelOwner,
                    rotateOwner: rotOwner
                )
                return true
            }
            if case .twoFinger = sync2921.touchMultiPhase {
                return true
            }
            return false

        case .moved:
            guard var tracked = sync2921.activeTouches[id] else { return false }
            tracked.pos = pos
            tracked.time = time
            sync2921.activeTouches[id] = tracked

            if sync2921.activeEdgeDrag?.touchId == id {
                if advanceActiveEdgeDrag(to: pos, touchId: id, at: time) {
                    return true
                }
            }

            if case let .twoFinger(idA, idB, lastMid, lastDist, lastAngle, magOwner, wheelOwner, rotOwner) = sync2921.touchMultiPhase,
               let a = sync2921.activeTouches[idA],
               let b = sync2921.activeTouches[idB] {
                let mid = Vec2((a.pos.x + b.pos.x) * 0.5, (a.pos.y + b.pos.y) * 0.5)
                let dist = max(1.0, hypotf(b.pos.x - a.pos.x, b.pos.y - a.pos.y))
                let angle = atan2f(b.pos.y - a.pos.y, b.pos.x - a.pos.x)

                let scaleDelta = (dist / max(1.0, lastDist)) - 1.0
                if let magOwner, abs(scaleDelta) > 1e-4 {
                    dispatchTouchMagnify(ownerPath: magOwner, delta: scaleDelta, mid: mid, phase: .changed, at: time)
                }

                let panDx = mid.x - lastMid.x
                let panDy = mid.y - lastMid.y
                if let wheelOwner, (abs(panDx) > 1e-4 || abs(panDy) > 1e-4) {
                    dispatchTouchPanWheel(ownerPath: wheelOwner, dx: panDx, dy: panDy, mid: mid, phase: .changed, at: time)
                }

                var dAngle = angle - lastAngle
                if dAngle > .pi { dAngle -= 2 * .pi }
                if dAngle < -.pi { dAngle += 2 * .pi }
                let deg = dAngle * (180.0 / .pi)
                if let rotOwner, abs(deg) > 1e-3 {
                    dispatchTouchRotate(ownerPath: rotOwner, degrees: deg, mid: mid, phase: .changed, at: time)
                }

                sync2921.touchMultiPhase = .twoFinger(
                    idA: idA,
                    idB: idB,
                    lastMid: mid,
                    lastDist: dist,
                    lastAngle: angle,
                    magnifyOwner: magOwner,
                    wheelOwner: wheelOwner,
                    rotateOwner: rotOwner
                )
                return true
            }
            return false

        case .ended, .cancelled:
            let wasCancelled = (phase == .cancelled)
            sync2921.activeTouches.removeValue(forKey: id)

            if sync2921.activeEdgeDrag?.touchId == id {
                if endActiveEdgeDrag(at: pos, touchId: id, cancelled: wasCancelled, at: time) {
                    if sync2921.activeTouches.isEmpty {
                        sync2921.touchMultiPhase = .idle
                    }
                    return true
                }
            }

            if case let .twoFinger(idA, idB, lastMid, _, _, magOwner, wheelOwner, rotOwner) = sync2921.touchMultiPhase,
               (id == idA || id == idB) {
                let endPhase: GesturePhase = wasCancelled ? .cancelled : .ended
                if let magOwner {
                    dispatchTouchMagnify(ownerPath: magOwner, delta: 0, mid: lastMid, phase: endPhase, at: time)
                }
                if let wheelOwner {
                    dispatchTouchPanWheel(ownerPath: wheelOwner, dx: 0, dy: 0, mid: lastMid, phase: endPhase, at: time)
                }
                if let rotOwner {
                    dispatchTouchRotate(ownerPath: rotOwner, degrees: 0, mid: lastMid, phase: endPhase, at: time)
                }
                sync2921.touchMultiPhase = .idle
                return true
            }

            if sync2921.activeTouches.isEmpty {
                sync2921.touchMultiPhase = .idle
            }
            return false
        }
    }

    private func dispatchTouchMagnify(ownerPath: String, delta: Float, mid: Vec2, phase: GesturePhase, at now: Double) {
        guard let idx = nodeByPath[ownerPath],
              let handler = flatNodes[idx].el.handlers.onMagnify else { return }
        let local = touchLocalPoint(path: ownerPath, at: mid)
        let ev = MagnifyEvent(delta: delta, x: local.x, y: local.y, phase: phase)
        var tx = makeTx(at: now)
        _ = handler(&state, ev, &tx)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
    }

    private func dispatchTouchPanWheel(ownerPath: String, dx: Float, dy: Float, mid: Vec2, phase: GesturePhase, at now: Double) {
        guard let idx = nodeByPath[ownerPath],
              let handler = flatNodes[idx].el.handlers.onWheel else { return }
        let local = touchLocalPoint(path: ownerPath, at: mid)
        let ev = WheelEvent(dx: dx, dy: dy, precise: true, notch: false, phase: phase, mods: .none, momentum: false, x: local.x, y: local.y, touch: true)
        var tx = makeTx(at: now)
        _ = handler(&state, ev, &tx)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
    }

    private func dispatchTouchRotate(ownerPath: String, degrees: Float, mid: Vec2, phase: GesturePhase, at now: Double) {
        guard let idx = nodeByPath[ownerPath],
              let handler = flatNodes[idx].el.handlers.onRotate else { return }
        let local = touchLocalPoint(path: ownerPath, at: mid)
        let ev = RotateEvent(degrees: degrees, x: local.x, y: local.y, phase: phase)
        var tx = makeTx(at: now)
        _ = handler(&state, ev, &tx)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
    }
}
