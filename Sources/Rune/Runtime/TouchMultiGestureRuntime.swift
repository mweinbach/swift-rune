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
            if !hoverAllowed(i) || subtreeExiting(i) { break }
            if n.el.hasAuthoredHandlers && predicate(n.el.handlers) {
                return n.path
            }
            if n.el.isModal { break }
            cur = n.parentIndex
        }
        return nil
    }

    /// Checks whether any element on the hit chain specifies `El.touchDragAxis(horizontal:)` (`99f1ac201`).
    internal func touchDragAxisConstraint(at point: Vec2) -> Bool? {
        guard let startIdx = rawGestureStartIndex(at: point) else { return nil }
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
        guard let startIdx = rawGestureStartIndex(at: point) else { return false }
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

    /// Retire the pending press exactly once while keeping the primary's
    /// original scroll viewport. Extra contacts cannot start a second tap.
    private func absorbExtraContact(_ point: TouchPoint, at now: Double) {
        if sync2921.activeTouches.count < 13 { sync2921.activeTouches[point.id] = point }
        guard var finger = slice2State.touchFinger,
              case .pending(let scroll, _) = finger.mode else { return }
        let caption = pressedPath == nil && isBareTitlebarDragRegion(at: finger.origin)
        finger.mode = caption ? .cancelled : .multiPending(scroll: scroll)
        finger.panFromCatch = true
        slice2State.touchFinger = finger
        cancelActiveEdgeDrag(at: now)
        clearTitlebarPress()
        cancelPointerForTouchHold(at: now)
    }

    /// Intercept contacts before single-finger scrolling and clicks. A
    /// canvas at the midpoint can still take ownership after a declined pair.
    @discardableResult
    internal func interceptMultiOrEdgeTouch(id: UInt64, phase: TouchPhase, at pos: Vec2, time: Double) -> Bool {
        switch phase {
        case .started:
            let point = TouchPoint(id: id, pos: pos, startPos: pos, time: time)
            let otherId: UInt64
            switch sync2921.touchMultiPhase {
            case .idle:
                if sync2921.activeEdgeDrag != nil { cancelActiveEdgeDrag(at: time) }
                sync2921.activeTouches[id] = point
                _ = beginEdgeDragIfMatched(at: pos, touchId: id, mods: inputMachines.currentMods, at: time)
                let axis = touchDragAxisConstraint(at: pos)
                sync2921.touchMultiPhase = .oneFinger(id: id, axisLocked: axis)
                return false
            case .oneFinger(let first, _):
                guard first != id, sync2921.activeTouches[id] == nil else { return true }
                if sync2921.activeEdgeDrag?.started == true ||
                    touchInMenu() || touchInSelectDrag() || slice2State.touchFinger?.mode == .cancelled {
                    absorbExtraContact(point, at: time)
                    return true
                }
                otherId = first
            case .draining:
                if sync2921.activeTouches.count < 12 { sync2921.activeTouches[id] = point }
                return true
            case .postPinch(let remaining):
                otherId = remaining
            case .twoFinger:
                return true
            }
            guard otherId != id, let other = sync2921.activeTouches[otherId] else { return true }
            let mid = Vec2((other.pos.x + pos.x) * 0.5, (other.pos.y + pos.y) * 0.5)
            let wheel = touchGestureOwnerPath(at: mid) { $0.onWheel != nil } != nil
            let magnify = touchGestureOwnerPath(at: mid) { $0.onMagnify != nil } != nil
            let rotate = touchGestureOwnerPath(at: mid) { $0.onRotate != nil } != nil
            guard wheel || magnify || rotate else {
                if case .oneFinger = sync2921.touchMultiPhase { absorbExtraContact(point, at: time) }
                return true
            }
            let pair = TwoFingerGesture(other, point, wheel: wheel, magnify: magnify, twist: rotate)
            let replacingSingle: Bool
            if case .oneFinger = sync2921.touchMultiPhase { replacingSingle = true }
            else { replacingSingle = false }
            if sync2921.activeTouches.count > 1 {
                sync2921.activeTouches.removeAll(keepingCapacity: true)
                sync2921.activeTouches[otherId] = other
            }
            sync2921.activeTouches[id] = point
            sync2921.touchMultiPhase = .twoFinger(pair)
            if replacingSingle {
                cancelActiveEdgeDrag(at: time)
                cancelSingleTouchForGestureTakeover(at: time)
                clearTitlebarPress()
            }
            return true

        case .moved:
            guard var tracked = sync2921.activeTouches[id] else { return true }
            if pos.x.isFinite, pos.y.isFinite { tracked.pos = pos }
            tracked.time = time
            sync2921.activeTouches[id] = tracked
            switch sync2921.touchMultiPhase {
            case .oneFinger(let first, _):
                guard first == id else { return true }
                if touchInMenu() || touchInSelectDrag() { return false }
                return sync2921.activeEdgeDrag?.touchId == id &&
                    advanceActiveEdgeDrag(to: pos, touchId: id, at: time)
            case .twoFinger(var pair):
                guard let a = sync2921.activeTouches[pair.first], let b = sync2921.activeTouches[pair.second] else {
                    return true
                }
                let samples = pair.move(a.pos, b.pos)
                sync2921.touchMultiPhase = .twoFinger(pair)
                dispatchTwoFinger(samples, at: time)
                return true
            case .postPinch, .draining, .idle: return true
            }

        case .ended, .cancelled:
            guard sync2921.activeTouches.removeValue(forKey: id) != nil else { return true }
            let cancelled = phase == .cancelled
            switch sync2921.touchMultiPhase {
            case .twoFinger(let pair):
                let otherId = pair.first == id ? pair.second : pair.first
                let remaining = sync2921.activeTouches[otherId]?.pos ?? pos
                sync2921.touchMultiPhase = .postPinch(otherId)
                dispatchTwoFinger(pair.end(lifted: pos, remaining: remaining, cancelled: cancelled), at: time)
                return true
            case .postPinch:
                sync2921.touchMultiPhase = .idle
                return true
            case .draining:
                if sync2921.activeTouches.isEmpty { sync2921.touchMultiPhase = .idle }
                return true
            case .idle: return true
            case .oneFinger(let first, _):
                guard first == id else { return true }
                sync2921.touchMultiPhase = sync2921.activeTouches.isEmpty ? .idle : .draining
                if sync2921.activeEdgeDrag?.touchId == id {
                    return endActiveEdgeDrag(at: pos, touchId: id, cancelled: cancelled, at: time)
                }
                return false
            }
        }
    }

    private func dispatchTwoFinger(_ samples: [TwoFingerGesture.Sample], at time: Double) {
        let generation = gestureOwners.generation
        for sample in samples {
            if generation != gestureOwners.generation { return }
            let phase = sample.phase
            let point = sample.point
            switch sample.delta {
            case .pan(let delta):
                let event = WheelEvent(dx: delta.x, dy: delta.y, phase: phase, x: point.x, y: point.y,
                                       touch: true, time: time, cancelled: sample.cancelled)
                deliverTouchWheel(event, point: point, hit: sample.hit, now: time)
            case .pinch(let delta):
                let event = MagnifyEvent(delta: delta, phase: phase, cancelled: sample.cancelled)
                deliverMagnify(event, point: point, hit: sample.hit, now: time)
            case .rotate(let degrees):
                let event = RotateEvent(degrees: degrees, phase: phase, cancelled: sample.cancelled)
                deliverRotate(event, point: point, hit: sample.hit, now: time)
            }
        }
    }

    internal func cancelTouchMulti(at now: Double, includingTrackpad: Bool) {
        let previous = sync2921.touchMultiPhase
        sync2921.activeTouches.removeAll(keepingCapacity: true)
        sync2921.touchMultiPhase = .idle
        if case .twoFinger(let pair) = previous {
            dispatchTwoFinger(pair.end(cancelled: true), at: now)
        }
        if includingTrackpad { gestureOwners.cancel() }
    }
}
