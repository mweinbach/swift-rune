import Foundation
import RuneMotion

// Wheel lock types (`WheelOwner`, `WheelRun`, `WheelPhaseState`, `WheelLock`) live in `WheelLock.swift`.

// MARK: - WheelEvent Fluent Builders (`c719534e1`, `ecbe830bd`)

public extension WheelEvent {
    func at(_ x: Float, _ y: Float) -> WheelEvent {
        var copy = self; copy.x = x; copy.y = y; return copy
    }

    func mods(_ mods: Mods) -> WheelEvent {
        var copy = self; copy.mods = mods; return copy
    }

    func phase(_ phase: GesturePhase) -> WheelEvent {
        var copy = self; copy.phase = phase; return copy
    }

    func momentum(_ momentum: Bool) -> WheelEvent {
        var copy = self; copy.momentum = momentum; return copy
    }

    func precise(_ precise: Bool) -> WheelEvent {
        var copy = self; copy.precise = precise; return copy
    }

    func touch(_ touch: Bool) -> WheelEvent {
        var copy = self; copy.touch = touch; return copy
    }
}

// MARK: - Runtime Canvas Gesture, Wheel Lock & Touch

internal enum WheelStart {
    case unknown, at(Int?)
}

extension Runtime {
    /// The last paint determines which branch receives a gesture. Ordinary decorative boxes
    /// allow the wheel through, while raised, anchored and sticky roots mask their siblings.
    internal func gestureStartIndex(at point: Vec2) -> Int? {
        let candidatePaths = hasPaintOrder
            ? pickCandidates.inputPaths(at: point, geometry: hitGeometryByPath,
                                        pathAt: { paintOrderPath(at: $0) }, fallback: { paintOrderPaths })
            : paintOrderPaths
        for path in candidatePaths.reversed() {
            guard let geometry = hitGeometryByPath[path], !geometry.isExiting,
                  geometry.opacity > 0.001, geometry.contains(point),
                  let i = nodeByPath[path], hoverAllowed(i), !subtreeExiting(i) else { continue }
            let el = flatNodes[i].el
            if !el.layout.scrollAxes.isEmpty || el.anchor != nil || el.isRaised || el.layout.sticky != nil
                || el.wheelScrollsTarget != nil {
                return i
            }
            if hasActiveTextLinks(el) && !el.isSelectable {
                if linkBoxesByPath[path]?.contains(where: { $0.visibleUnion.z > 0 && $0.visibleUnion.w > 0 }) == true {
                    return i
                }
                continue
            }
            if el.explicitHit || el.focusable || el.isSelectable || el.isModal || el.isWindowDrag
                || el.noWindowDrag || el.role == .textInput || el.attachedDragOutItem != nil { return i }
            guard el.hasAuthoredHandlers else { continue }
            let h = el.handlers
            if h.onClick != nil || h.onClickPress != nil || h.onDoubleClick != nil || h.onSecondaryClick != nil
                || h.onMiddlePress != nil || h.onHover != nil || h.onHoverChange != nil || h.onDrag != nil
                || h.dragOut != nil || h.onPointerDown != nil || h.onPointerUp != nil || h.onPointerMove != nil
                || h.onWheel != nil || h.onMagnify != nil || h.onRotate != nil || h.onSmartMagnify != nil
                || h.editLens != nil { return i }
        }
        return nil
    }

    /// `pointer.rs` `scroll_at_axis` / `scroll_in_chain` (`#1214`, `#1219`): the innermost scroll
    /// viewport at `pos` that moves on `axis`, walking up from `gestureStartIndex(at:)` so
    /// raised/anchored overlays occlude viewports beneath. An element naming a target viewport
    /// via `El.wheelScrolls(_:)` hands off to that viewport once before chaining upward from it.
    internal func scrollContainerAt(at pos: Vec2, axis: ScrollAxes) -> String? {
        var walkIdx = gestureStartIndex(at: pos)
        var handed = false
        while let i = walkIdx, flatNodes.indices.contains(i) {
            let n = flatNodes[i]
            if !n.effectiveInert && n.el.layout.scrollAxes.contains(axis) && scrollHasRoom(n.path, axis: axis)
                && hoverAllowed(i) && !subtreeExiting(i) {
                return n.path
            }
            if !handed, let targetKey = n.el.wheelScrollsTarget,
               let targetIdx = wheelScrollViewport(from: i, key: targetKey), targetIdx != i {
                handed = true
                walkIdx = targetIdx
            } else {
                walkIdx = n.parentIndex
            }
        }
        return nil
    }

    /// Resolves `El.wheelScrolls(key)` starting inside `from` and walking up its ancestor scopes
    /// innermost-first (`pointer.rs::wheel_scroll_viewport`, `#1214`). The first scope containing
    /// a matching element decides; if that match is exiting or inert/disallowed, returns `nil`
    /// rather than spilling into another pane.
    internal func wheelScrollViewport(from: Int, key: String) -> Int? {
        var at: Int? = from
        while let a = at, flatNodes.indices.contains(a) {
            let scope = flatNodes[a].path
            if let match = flatNodes.firstIndex(where: { n in
                selectsElementSelector(key, path: n.path, key: n.key) && Self.pathWithinScope(n.path, scope: scope)
            }) {
                return (!subtreeExiting(match) && hoverAllowed(match) && !flatNodes[match].effectiveInert) ? match : nil
            }
            at = flatNodes[a].parentIndex
        }
        return nil
    }

    /// Whether `path` equals `scope` or lies inside `scope` on path-segment boundaries (`pointer.rs::within`).
    private static func pathWithinScope(_ path: String, scope: String) -> Bool {
        guard path.hasPrefix(scope) else { return false }
        let rest = path.dropFirst(scope.count)
        return rest.isEmpty || rest.first == "/"
    }

    internal func subtreeExiting(_ idx: Int) -> Bool {
        guard !scene.exiting.isEmpty else { return false }
        var cur: Int? = idx
        while let i = cur, flatNodes.indices.contains(i) {
            if case .exiting = scene.phase(flatNodes[i].nodeId) { return true }
            cur = flatNodes[i].parentIndex
        }
        return false
    }

    /// A wheel or trackpad scroll at window point (`ev.x`, `ev.y`), with its modifiers and phase
    /// (`Runtime::wheel_event`, `runtime/input/gesture.rs:25`). The innermost `onWheel` handler
    /// there hears it first, up to the nearest scroll view; what none takes scrolls as
    /// `wheelXY` does.
    public func wheelEvent(_ ev: WheelEvent, now: Double) {
        // A wheel is input (`Action::Wheel`): a resting poll's change splits from it (#970).
        let inputMark = beginInputDispatch(at: now)
        defer { endInputDispatch(inputMark, queuedAction: true) }
        dispatchLockedWheel(ev, at: Vec2(ev.x, ev.y), now: now)
    }

    /// A wheel or trackpad delta in points on both axes at window point (x, y), positive moving
    /// content right and down (`Runtime::wheel_xy`, `runtime/scroll/x.rs`). The gesture's first
    /// delta picks the axis and the rest keeps it; without phases a pause of 0.1 s ends a gesture.
    /// An `onWheel` handler under the pointer hears it first.
    public func wheelXY(_ x: Float, _ y: Float, _ dx: Float, _ dy: Float, now: Double) {
        if dx == 0 && dy == 0 { return }
        // `WheelEvent::new(dx, dy).at(x, y)`: the derived default leaves `precise` false.
        wheelEvent(WheelEvent(dx: dx, dy: dy, precise: false, x: x, y: y), now: now)
    }

    /// `gesture.rs` `wheel_event`: a wheel or trackpad scroll at `pos`, with its modifiers and
    /// phase. The innermost `onWheel` handler there hears it first, up to the nearest scroll
    /// view; what none takes scrolls on the axis the gesture locked to.
    internal func dispatchLockedWheel(_ event: WheelEvent, at pos: Vec2?, now: Double) {
        releaseHoverHold()
        let targetPos = pos ?? pointerPosition

        // Upstream #2005 (`El.modalWheelOutside` / `wheelDismissBelow`): dismiss active modal on
        // outside wheel and allow the wheel to repost beneath.
        if let mPath = activeModalPath, let mIdx = nodeByPath[mPath] {
            let modalEl = flatNodes[mIdx].el
            let wantsWheelDismiss = (modalEl._cold?.modalWheelOutside == true) || (modalEl._cold?.wheelDismissBelow == true)
            if wantsWheelDismiss {
                let insideModal = modalMemberPaths.contains { memberPath in
                    if let geom = hitGeometryByPath[memberPath] { return geom.contains(targetPos) }
                    if let r = presentedRectByPath[memberPath] ?? nodeByPath[memberPath].map({ flatNodes[$0].targetRect }) {
                        return halfOpenContains(r, targetPos)
                    }
                    return false
                }
                if !insideModal, let dismiss = modalEl.handlers.modalDismiss {
                    var tx = makeTx(at: now, mods: event.mods)
                    dismiss(&state, &tx)
                    applyTx(tx, at: now)
                    flushPendingCommitIfNeeded(at: now)
                }
            }
        }
        // Host-scoped modals (`El.modalScope`) isolate wheels inside their host (`e8ce021c5`).
        if hasScopedModalLayers, scopedModalWheelBlocks(at: targetPos, mods: event.mods, now: now) { return }

        if event.phase == .began {
            wheelBegan(now: now)
        }
        let moved = event.dx != 0 || event.dy != 0
        if moved {
            dismissHelp(at: now)
            // Shift + vertical wheel turns horizontal for scroll locking (`215ee1e6a`).
            let (lockDx, lockDy): (Float, Float) = (event.mods.shift && !event.mods.ctrl && event.dx == 0 && event.dy != 0 && !event.precise)
                ? (event.dy, 0)
                : (event.dx, event.dy)
            wheelDeltaArrived(dx: lockDx, dy: lockDy, now: now)
        }
        if moved || event.phase != .changed {
            var ev = event
            // `WheelEvent { momentum: self.wheel_lock.momentum(), ..ev }`: the lock alone says
            // whether a delta is momentum, whatever the caller passed.
            ev.momentum = inputMachines.wheelLock.momentum
            // Each delta carries its own gesture and that gesture's axis policy (r241).
            let gesture = inputMachines.wheelLock.gesture
            let phased = inputMachines.wheelLock.phased
            runWheel(gesture: gesture, ev, phased: phased, at: targetPos, moved: moved, now: now)
        }
        if event.phase == .ended || event.phase == .cancelled {
            wheelEnded(now: now)
        }
    }

    /// `gesture.rs` `run_wheel`: bubbles `onWheel` past scroll views (`215ee1e6a`); if a locked owner
    /// declines, unpicks and continues bubbling to outer ancestors; two-finger `WheelEvent.touch` never
    /// falls through to scroll views (`ecbe830bd`).
    private func runWheel(gesture: AttemptToken, _ ev: WheelEvent, phased: Bool, at targetPos: Vec2, moved: Bool, now: Double) {
        inputMachines.wheelLock.syncGesture(gesture)
        var handled = false
        var start = WheelStart.unknown

        func bubbleWheel(from firstIdx: Int?) {
            var walkIdx = firstIdx
            while let i = walkIdx, i < flatNodes.count {
                let node = flatNodes[i]
                if !hoverAllowed(i) || subtreeExiting(i) { break }
                if let onWheel = node.el.handlers.onWheel {
                    let local = wheelLocalPoint(for: node, at: targetPos)
                    var localEv = ev
                    localEv.x = local.x
                    localEv.y = local.y
                    var tx = makeTx(at: now, mods: ev.mods)
                    let took = Tx.took(onWheel(&state, localEv, &tx), &tx)
                    applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
                    if took {
                        inputMachines.wheelLock.setOwner(gesture, .handler(node.path))
                        handled = true
                        break
                    }
                }
                if node.el.isModal { break }
                walkIdx = node.parentIndex
            }
        }

        switch inputMachines.wheelLock.ownerOf(gesture) {
        case .handler(let ownerPath)?:
            if let idx = nodeByPath[ownerPath],
               !flatNodes[idx].effectiveInert,
               !subtreeExiting(idx),
               let onWheel = flatNodes[idx].el.handlers.onWheel {
                let local = wheelLocalPoint(for: flatNodes[idx], at: targetPos)
                var localEv = ev
                localEv.x = local.x
                localEv.y = local.y
                var tx = makeTx(at: now, mods: ev.mods)
                let took = Tx.took(onWheel(&state, localEv, &tx), &tx)
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
                if took {
                    handled = true
                } else {
                    inputMachines.wheelLock.setOwner(gesture, .unpicked)
                    bubbleWheel(from: flatNodes[idx].parentIndex)
                }
            } else {
                inputMachines.wheelLock.setOwner(gesture, .unpicked)
                let hit = gestureStartIndex(at: targetPos)
                start = .at(hit)
                bubbleWheel(from: hit)
            }
        case .unpicked?:
            let hit = gestureStartIndex(at: targetPos)
            start = .at(hit)
            bubbleWheel(from: hit)
        case .vertical?, .horizontal?, nil:
            break
        }

        if !handled && moved && !ev.touch {
            let (scrollDx, scrollDy): (Float, Float) = (ev.mods.shift && !ev.mods.ctrl && ev.dx == 0 && ev.dy != 0 && !ev.precise)
                ? (ev.dy, 0)
                : (ev.dx, ev.dy)
            if trackpadWheelScroll(gesture: gesture, dx: scrollDx, dy: scrollDy, event: ev, phased: phased, at: targetPos, start: start, now: now) { return }
            wheelScrollLocked(gesture: gesture, dx: scrollDx, dy: scrollDy, notch: ev.notch, phased: phased, at: targetPos, start: start, now: now)
        }
    }

    private func wheelLocalPoint(for node: FlatNode, at windowPos: Vec2) -> Vec2 {
        if let geom = hitGeometryByPath[node.path], let lp = geom.unturnedLocalPoint(for: windowPos) {
            let scale = max(1e-4, node.inheritedScale)
            return Vec2((lp.x - geom.rect.x) / scale, (lp.y - geom.rect.y) / scale)
        }
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let scale = max(1e-4, node.inheritedScale)
        return Vec2((windowPos.x - rect.x) / scale, (windowPos.y - rect.y) / scale)
    }

    /// `scroll/x.rs` `wheel_scroll_for`: scrolls by a delta no `onWheel` handler took, on the
    /// axis `gesture` locked to. `phased` is that delta's own gesture's policy.
    private func wheelScrollLocked(gesture: AttemptToken, dx: Float, dy: Float, notch: Bool, phased: Bool, at targetPos: Vec2, start: WheelStart, now: Double) {
        if dx == 0 && dy == 0 { return }
        inputMachines.wheelLock.syncGesture(gesture)
        let horizontal: Bool
        if let locked = inputMachines.wheelLock.keepsAxis(gesture, dx: dx, dy: dy, phased: phased) {
            horizontal = locked
        } else {
            let across: String? = (abs(dx) > abs(dy))
                ? scrollContainerAt(at: targetPos, axis: .horizontal)
                : nil
            horizontal = inputMachines.wheelLock.repick(gesture, acrossPath: across)
        }

        if horizontal {
            guard dx != 0 else { return }
            let latchedPath: String? = {
                if case .horizontal(let p)? = inputMachines.wheelLock.ownerOf(gesture),
                   let idx = nodeByPath[p],
                   !flatNodes[idx].effectiveInert,
                   !subtreeExiting(idx),
                   flatNodes[idx].el.layout.scrollAxes.contains(.horizontal) {
                    return p
                }
                return nil
            }()
            if let path = latchedPath ?? scrollContainerAt(at: targetPos, axis: .horizontal) {
                interruptScrollCoast(path: path, horizontal: true)
                if notch {
                    logEvent(String(format: "wheel-x %.1f", dx))
                    _ = startOrRetargetWheelNotchX(path: path, dx: dx, at: now)
                    return
                }
                cancelWheelGlides(for: path, vertical: false, horizontal: true)
                let maxExt = scrollMaxExtents[path] ?? .zero
                let prev = scrollOffsets[path] ?? .zero
                let isRtl = nodeByPath[path].map { flatNodes[$0].flow == .rtl } ?? false
                let signDx = isRtl ? -dx : dx
                var cur = prev
                cur.x = (cur.x - signDx).clamped(to: 0...maxExt.x)
                if cur != prev {
                    if dx != 0 {
                        logEvent(String(format: "wheel-x %.1f", dx))
                    }
                    applyManualScroll(path: path, to: cur, at: now)
                }
            }
        } else if dy != 0 {
            scrollVerticalWheel(dy: dy, notch: notch, at: targetPos, start: start, now: now)
        }
    }

    /// An exhausted viewport passes a new run to its enclosing viewport, honoring `El.wheelScrolls(_:)` (`#1214`).
    internal func verticalWheelTarget(dy: Float, at point: Vec2, start: WheelStart) -> Int? {
        var next: Int?
        switch start {
        case .unknown: next = gestureStartIndex(at: point)
        case .at(let hit): next = hit
        }
        var handed = false
        while let i = next, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            if !node.effectiveInert, node.el.layout.scrollAxes.contains(.vertical),
               hoverAllowed(i), !subtreeExiting(i),
               let limit = scrollMaxExtents[node.path]?.y {
                let offset = wheelTargetY(for: node.path)
                if dy > 0 ? offset > 0 : offset < limit { return i }
            }
            if !handed, let targetKey = node.el.wheelScrollsTarget,
               let targetIdx = wheelScrollViewport(from: i, key: targetKey), targetIdx != i {
                handed = true
                next = targetIdx
            } else {
                next = node.parentIndex
            }
        }
        return nil
    }

    private func scrollVerticalWheel(dy: Float, notch: Bool, at point: Vec2, start: WheelStart, now: Double) {
        let held = inputMachines.wheelLock.verticalTarget(at: now, x: point.x, y: point.y, dy: dy).flatMap { path -> Int? in
            guard let i = nodeByPath[path], !flatNodes[i].el.layout.scrollAxes.isEmpty,
                  hoverAllowed(i), !subtreeExiting(i) else { return nil }
            return i
        }
        guard let i = held ?? verticalWheelTarget(dy: dy, at: point, start: start) else {
            inputMachines.wheelLock.endVertical()
            return
        }
        let node = flatNodes[i]
        let path = node.path
        guard let limit = scrollMaxExtents[path]?.y else { return }
        interruptScrollCoast(path: path, horizontal: false)
        logEvent(String(format: "wheel %.1f", dy))
        if notch {
            let moved = startOrRetargetWheelNotchY(path: path, dy: dy, at: now)
            inputMachines.wheelLock.ranVertical(path: path, at: now, x: point.x, y: point.y, dy: dy, moved: moved, continued: held != nil)
            return
        }
        cancelWheelGlides(for: path, vertical: true, horizontal: false)
        let previous = scrollOffsets[path] ?? .zero
        var current = previous
        current.y = (current.y - dy).clamped(to: 0...limit)
        let moved = current != previous
        if moved {
            applyManualScroll(path: path, to: current, at: now)
        } else {
            updateScrollMode(forPath: path, event: .moved)
        }
        let pinned = node.el.layout.stickBottom && current.y >= limit - 0.5
        updateScrollMode(forPath: path, event: pinned ? .pin : .rest)
        if pinned { wasPinnedToBottom.insert(path) } else { wasPinnedToBottom.remove(path) }
        inputMachines.wheelLock.ranVertical(path: path, at: now, x: point.x, y: point.y, dy: dy, moved: moved, continued: held != nil)
    }

    internal func applyManualScroll(path: String, to cur: Vec2, at now: Double) {
        cancelWheelGlides(for: path)
        let nid = NodeId.hash("scroll:" + path)
        scrollOffsets[path] = cur
        // Upstream `pointer.rs::wheel` / `scroll/x.rs::wheel_scroll_for`: a wheel that moved the
        // offset cancels a held press inside this viewport (`scroll_cancels_press`).
        if let scrollIdx = nodeByPath[path] {
            cancelPressedOnScrollIfNeeded(scrollNodeIndex: scrollIdx, at: now)
        }
        frameMovedScrollPaths.insert(path)
        slice2State.touchOverscrollX.removeValue(forKey: path)
        slice2State.touchOverscrollY.removeValue(forKey: path)
        updateScrollMode(forPath: path, event: .moved)
        scrollStore.snap(nid, Props.SCROLL, to: cur)
        scrollGlidingPaths.remove(path)
        markScrollMovedByHand(path: path)
        scrollRequestsState.stepCancel()
        scrollMovedSinceLastFrame = true
        if scrollRequiresCommit {
            directScrolledPaths.insert(path)
            pendingCommitKind = pendingCommitKind.instant()
            dirtyCommit(at: now, external: false, why: scrollCommitWhy)
        } else {
            directScrolledPaths.remove(path)
            updateScrollPositions(at: now)
        }
    }

    /// Converts Ctrl+wheel `dy` (or line `ticks`) into a magnification gesture when an `onMagnify`
    /// handler sits under `pos` (`gesture.rs:111`, #1431/#1779): positive `dy` (wheel away from user)
    /// zooms IN; line-delta `ticks` zooms by `1.2^ticks - 1`, matching Chromium.
    @discardableResult
    public func pinchWheel(dy: Float, ticks: Float? = nil, at pos: Vec2, now: Double = 0) -> Bool {
        let delta: Float
        if let ticks, ticks != 0, ticks.isFinite {
            delta = powf(1.2, ticks) - 1.0
        } else {
            guard dy != 0, dy.isFinite else { return false }
            delta = dy / 200.0
        }
        guard let startIdx = gestureStartIndex(at: pos) else { return false }
        var walkIdx: Int? = startIdx
        var hasHandler = false
        while let i = walkIdx, i < flatNodes.count {
            let n = flatNodes[i]
            if n.effectiveInert || subtreeExiting(i) { break }
            if n.el.handlers.onMagnify != nil {
                hasHandler = true
                break
            }
            if n.el.isModal { break }
            walkIdx = n.parentIndex
        }
        guard hasHandler else { return false }
        return magnify(MagnifyEvent(delta: delta, x: pos.x, y: pos.y), at: pos, now: now)
    }

    /// Routes mouse button press for primary, secondary (release-captured), and middle/back/forward buttons (`gesture.rs:179`).
    public func buttonDown(at pos: Vec2, button: PointerButton, mods: Mods = .none, at now: Double = 0) {
        switch button {
        case .primary:
            pointerDown(at: pos, button: .primary, mods: mods, at: now)
        case .secondary:
            secondaryDown(at: pos, at: now)
        case .middle, .back, .forward:
            if pressedPath != nil || hasActivePointerDrag {
                _ = recordRawPointerButton(button, pressed: true)
                return
            }
            pointerDown(at: pos, button: button, mods: mods, at: now)
        }
    }

    /// Routes mouse button release for `buttonDown` (`gesture.rs:208`).
    public func buttonUp(at pos: Vec2, button: PointerButton, mods: Mods = .none, at now: Double = 0) {
        switch button {
        case .primary:
            pointerUp(at: pos, button: .primary, mods: mods, at: now)
        case .secondary:
            secondaryUp(at: pos, mods: mods, at: now)
        case .middle, .back, .forward:
            let holdingButton = (activeDrag?.button == button) || (inputMachines.pressedButton == button)
            if holdingButton || slice2State.autoscroll.willTakeRelease(button) || (button == .middle && primaryPointerHeld) {
                pointerUp(at: pos, button: button, mods: mods, at: now)
            } else {
                _ = recordRawPointerButton(button, pressed: false)
            }
        }
    }

    // MARK: - Touch & Pen Input (`input/touch.rs`)

    /// Whether a touch finger is currently held (`Runtime::touching`).
    public func touching() -> Bool {
        isTouching
    }

    /// Delivers a touchscreen/pen event, arbitrating tap vs element drag vs scrollable pan & fling (`input/touch.rs`).
    public func touch(id: UInt64 = 1, phase: TouchPhase, at pos: Vec2, time: Double) {
        touch(id: id, phase: phase, at: pos, time: time, holdClock: nil)
    }

    /// Event timestamps measure movement. A live host schedules a long press on the clock
    /// its next frame will use, including when the last frame preceded a long idle interval.
    internal func touch(id: UInt64, phase: TouchPhase, at pos: Vec2, time: Double, holdClock: Double?) {
        if interceptMultiOrEdgeTouch(id: id, phase: phase, at: pos, time: time) {
            return
        }
        switch phase {
        case .started:
            touchDown(id: id, at: pos, time: time, holdClock: holdClock)
        case .moved:
            touchMove(id: id, at: pos, time: time)
        case .ended:
            touchUp(id: id, at: pos, time: time, cancelled: false)
        case .cancelled:
            touchUp(id: id, at: pos, time: time, cancelled: true)
        }
    }

}
