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

    func time(_ time: Double?) -> WheelEvent {
        var copy = self; copy.time = time; return copy
    }

    func ticks(_ ticks: Float?) -> WheelEvent {
        var copy = self; copy.ticks = ticks; return copy
    }

    func unroutedDy(_ dy: Float?) -> WheelEvent {
        var copy = self; copy.unroutedDy = dy; return copy
    }

    func page(_ page: Bool) -> WheelEvent {
        var copy = self; copy.page = page; return copy
    }

    func cancelled(_ cancelled: Bool) -> WheelEvent {
        var copy = self; copy.cancelled = cancelled; return copy
    }

    /// Keep the handler's deltas intact and turn only the fallback scroll and its axis lock.
    fileprivate var scrollDelta: (Float, Float) {
        if mods.shift && !mods.ctrl && dx == 0 && dy != 0 && (WheelDistance.shiftTurnsWheel || !precise) {
            return (dy, 0)
        }
        return (dx, dy)
    }
}

public extension MagnifyEvent {
    func at(_ x: Float, _ y: Float) -> Self {
        var copy = self; copy.x = x; copy.y = y; return copy
    }

    func phase(_ phase: GesturePhase) -> Self {
        var copy = self; copy.phase = phase; return copy
    }

    func cancelled(_ cancelled: Bool) -> Self {
        var copy = self; copy.cancelled = cancelled; return copy
    }

    func wheel(_ wheel: Bool) -> Self {
        var copy = self; copy.wheel = wheel; return copy
    }
}

public extension RotateEvent {
    func at(_ x: Float, _ y: Float) -> Self {
        var copy = self; copy.x = x; copy.y = y; return copy
    }

    func phase(_ phase: GesturePhase) -> Self {
        var copy = self; copy.phase = phase; return copy
    }

    func cancelled(_ cancelled: Bool) -> Self {
        var copy = self; copy.cancelled = cancelled; return copy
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
        gestureStartIndex(at: point, wheel: true)
    }

    internal func rawGestureStartIndex(at point: Vec2) -> Int? {
        gestureStartIndex(at: point, wheel: false)
    }

    internal func hoverScrollStartIndex(at point: Vec2) -> Int? {
        gestureStartIndex(at: point, wheel: false, hover: true)
    }

    private func gestureStartIndex(at point: Vec2, wheel: Bool, hover: Bool = false) -> Int? {
        guard blockingModal(at: point) == nil else { return nil }
        let candidatePaths = hasPaintOrder ? paintCandidates(at: point) : paintOrderPaths
        for path in candidatePaths.reversed() {
            guard let geometry = hitGeometryByPath[path], geometry.contains(point),
                  let i = nodeByPath[path], hoverAllowed(i), !subtreeExiting(i),
                  acceptsPointer(i, geometry: geometry, at: point) else { continue }
            let el = flatNodes[i].el
            if wheel && el.passesWheelBelow { continue }
            if hover && el._cold?.hoverPassesBelow == true { continue }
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
                || h.onTouch != nil || h.onGestureArena != nil || h.hasLongPress || h.onWheel != nil || h.onMagnify != nil || h.onRotate != nil || h.onSmartMagnify != nil || h.onButton != nil
                || !h.edgeDrags.isEmpty || h.editLens != nil { return i }
        }
        return nil
    }

    /// `pointer.rs` `scroll_at_axis` / `scroll_in_chain` (`#1214`, `#1219`): the innermost scroll
    /// viewport at `pos` that moves on `axis`, walking up from `gestureStartIndex(at:)` so
    /// raised/anchored overlays occlude viewports beneath. An element naming a target viewport
    /// via `El.wheelScrolls(_:)` hands off to that viewport once before chaining upward from it.
    internal func scrollContainerAt(at pos: Vec2, axis: ScrollAxes) -> String? {
        scrollContainerAt(at: pos, axis: axis, start: .unknown)
    }

    internal func scrollContainerAt(at pos: Vec2, axis: ScrollAxes, start: WheelStart) -> String? {
        scrollChain(at: pos, axis: axis, start: start).path
    }

    /// Also return a containment boundary when the inner viewport has no
    /// overflow at all, so a diagonal wheel cannot leak onto another axis.
    func scrollChain(at pos: Vec2, axis: ScrollAxes, start: WheelStart)
        -> (path: String?, behavior: OverscrollBehavior) {
        var walkIdx: Int?
        switch start {
        case .unknown: walkIdx = gestureStartIndex(at: pos)
        case .at(let hit): walkIdx = hit
        }
        var handed = false
        while let i = walkIdx, flatNodes.indices.contains(i) {
            let n = flatNodes[i]
            if !n.effectiveInert && n.el.layout.scrollAxes.contains(axis)
                && hoverAllowed(i) && !subtreeExiting(i) {
                let behavior = axis == .horizontal ? n.el.overscrollX : n.el.overscrollY
                if scrollHasRoom(n.path, axis: axis) { return (n.path, behavior) }
                if behavior.stopsChaining { return (nil, behavior) }
            }
            if !handed, let targetKey = n.el.wheelScrollsTarget,
               let targetIdx = wheelScrollViewport(from: i, key: targetKey), targetIdx != i {
                handed = true
                walkIdx = targetIdx
            } else {
                walkIdx = n.parentIndex
            }
        }
        return (nil, .auto)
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

    /// A wheel or trackpad scroll at window point (`ev.x`, `ev.y`), with its modifiers and phase
    /// (`Runtime::wheel_event`, `runtime/input/gesture.rs:25`). The innermost `onWheel` handler
    /// there hears it first, up to the nearest scroll view; what none takes scrolls as
    /// `wheelXY` does.
    public func wheelEvent(_ ev: WheelEvent, now: Double) {
        // A wheel is input (`Action::Wheel`): a resting poll's change splits from it (#970).
        let inputMark = beginInputDispatch(at: now, wheel: true)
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
        retainedHostTouch.touchedWheel()
        if !tracksHandScrollHover { releaseHoverHold() }
        let targetPos = pointerPositionLocked && pointerPosition != Vec2(-10000, -10000)
            ? pointerPosition : (pos ?? pointerPosition)
        var ev = event.at(targetPos.x, targetPos.y)
        if ev.time?.isFinite != true { ev.time = inputClock(at: now) }
        if ev.touch {
            deliverTouchWheel(ev, point: targetPos, hit: targetPos, now: now)
            return
        }
        let wheelTiming = InteractionGate.isOn
            ? beginInteraction("on_wheel", 2, gestureStartIndex(at: targetPos).map { flatNodes[$0].path }) : nil
        defer { endInteraction(wheelTiming) }
        if !isTouching { setPrimaryPointer(.hover) }

        if event.phase == .began {
            wheelBegan(now: now)
        }
        let moved = event.dx != 0 || event.dy != 0
        if moved {
            dismissHelpOnScroll(at: now)
            let (lockDx, lockDy) = event.scrollDelta
            wheelDeltaArrived(dx: lockDx, dy: lockDy, mods: event.mods, now: now)
            ev.notch = inputMachines.wheelLock.notched(at: now, whole: event.notch)
            if event.notch && !ev.notch {
                // A precise run sometimes contains an exact whole-wheel delta.
                // Preserve its distance, but no observer or horizontal strip
                // should consume it as a discrete mouse-wheel tick.
                ev.precise = true
                ev.ticks = nil
            }
        }
        defer {
            if event.phase == .ended || event.cancelled {
                if event.cancelled && hasActiveRetainedLayers {
                    noteWheelRejectedForPose(.wheelHandlerOrModifier)
                }
                finishWheel(at: now, cancelled: event.cancelled)
            }
        }
        guard moved || event.phase != .changed || event.cancelled else { return }
        ev.momentum = ev.momentum || inputMachines.wheelLock.momentum
        let gesture = inputMachines.wheelLock.gesture
        let phased = inputMachines.wheelLock.phased
        inputMachines.wheelLock.syncGesture(gesture)
        let canDismiss: Bool
        switch inputMachines.wheelLock.ownerOf(gesture) {
        case _ where scrollCommands.wheelForward?.gesture == gesture: canDismiss = false
        case .unpicked?: canDismiss = moved && !ev.momentum
        case .vertical?, .horizontal?: canDismiss = moved && !ev.momentum && !phased
        default: canDismiss = false
        }

        // A wheel can dismiss only the uppermost blocking surface. Route its delta once
        // through the rebuilt tree. Never dismiss a second overlay from the same event.
        var dismissed = false
        if canDismiss, let mPath = activeModalPath, let mIdx = nodeByPath[mPath] {
            let modalEl = flatNodes[mIdx].el
            let wantsWheelDismiss = (modalEl._cold?.modalWheelOutside == true) || (modalEl._cold?.wheelDismissBelow == true)
            if wantsWheelDismiss {
                let insideModal = modalMemberPaths.contains { memberPath in
                    guard contributesToModalSurface(memberPath, modal: mPath) else { return false }
                    if let geom = hitGeometryByPath[memberPath] { return geom.contains(targetPos) }
                    if let r = presentedRectByPath[memberPath] ?? nodeByPath[memberPath].map({ flatNodes[$0].targetRect }) {
                        return halfOpenContains(r, targetPos)
                    }
                    return false
                }
                if !insideModal, let dismiss = modalEl.handlers.modalDismiss {
                    resetDismissedWheel(gesture)
                    var tx = makeTx(at: now, mods: event.mods, source: mIdx)
                    let traceTiming = beginInteraction("dismiss", 3, mPath)
                    defer { endInteraction(traceTiming) }
                    invokeInputHandler(&tx, dismiss)
                    applyTx(tx, at: now)
                    flushPendingCommitIfNeeded(at: now)
                    guard activeModalPath != mPath else { return }
                    dismissed = true
                }
            }
        }
        if hasScopedModalLayers, scopedModalBlockingPoint(targetPos) != nil {
            guard canDismiss && !dismissed else { return }
            if scopedModalWheelBlocks(at: targetPos, mods: event.mods, now: now) { return }
            resetDismissedWheel(gesture)
            dismissed = true
        }
        if canDismiss && !dismissed, let i = gestureStartIndex(at: targetPos) {
            let node = flatNodes[i]
            let el = node.el
            if el._cold?.wheelDismissBelow == true,
               el.handlers.onClick != nil || el.handlers.onClickPress != nil {
                let outer = activeModalPath
                resetDismissedWheel(gesture)
                let press = PointerPress(window: targetPos, local: wheelLocalPoint(for: node, at: targetPos),
                                         elementSize: node.localSize, button: .primary, mods: ev.mods, clicks: 1)
                    .withTelemetry(currentPointerTelemetry)
                _ = dispatchPointerClick(node, press: press, at: now, synthetic: true)
                flushPendingCommitIfNeeded(at: now)
                guard currentNodeIndex(node.path) == nil, activeModalPath == outer else { return }
            }
        }
        runWheel(gesture: gesture, ev, phased: phased, at: targetPos, moved: moved, now: now)
    }

    private func resetDismissedWheel(_ gesture: AttemptToken) {
        if scrollCommands.wheelForward?.gesture == gesture { scrollCommands.wheelForward = nil }
        if inputMachines.wheelLock.ownerOf(gesture) != .unpicked {
            inputMachines.wheelLock.setOwner(gesture, .unpicked)
            inputMachines.wheelLock.endVertical()
        }
    }

    /// A wheel gesture keeps either a handler, a viewport axis or an explicit
    /// forwarded target. A release re-picks the live branch for this event.
    private func runWheel(gesture: AttemptToken, _ ev: WheelEvent, phased: Bool, at targetPos: Vec2, moved: Bool, now: Double) {
        inputMachines.wheelLock.syncGesture(gesture)
        var start = WheelStart.unknown
        if let forward = scrollCommands.wheelForward, forward.gesture == gesture {
            // Never leak a forwarded gesture to whatever replaces the target.
            guard let i = nodeIndexById[forward.target], !flatNodes[i].effectiveInert,
                  hoverAllowed(i), !subtreeExiting(i) else { return }
            start = .at(i)
        } else {
            var first: Int?
            switch inputMachines.wheelLock.ownerOf(gesture) {
            case .handler(let path)?:
                if let i = nodeByPath[path], !flatNodes[i].effectiveInert, hoverAllowed(i),
                   !subtreeExiting(i), flatNodes[i].el.handlers.onWheel != nil {
                    first = i
                } else {
                    inputMachines.wheelLock.setOwner(gesture, .unpicked)
                    first = gestureStartIndex(at: targetPos)
                    start = .at(first)
                }
            case .unpicked?:
                first = gestureStartIndex(at: targetPos)
                start = .at(first)
            case .horizontal?, .vertical?, nil:
                break
            }

            var visited: Set<String> = []
            var current = first
            dispatch: while let i = current, flatNodes.indices.contains(i) {
                let node = flatNodes[i]
                if !hoverAllowed(i) || subtreeExiting(i) { break }
                current = node.el.isModal ? nil : node.parentIndex
                guard !node.effectiveInert, let onWheel = node.el.handlers.onWheel,
                      visited.insert(node.path).inserted else { continue }
                let local = wheelLocalPoint(for: node, at: targetPos)
                var localEv = ev
                localEv.x = local.x
                localEv.y = local.y
                var tx = makeTx(at: now, mods: ev.mods, source: i)
                let took = Tx.took(invokeInputHandler(&tx, element: node.path, onFailure: true) { state, tx in onWheel(&state, localEv, &tx) }, &tx)
                let route = tx.takeWheelRoute()
                // Commit each callback's own state change. A later live-only
                // handler cannot undo an earlier handler's dirty mark.
                if took && !tx.liveOnlyRequested {
                    perfWatch.meter.handler(.wheel, path: node.path, in: node.el.handlers)
                }
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: took && !tx.liveOnlyRequested)
                switch route {
                case .forwardTo(let key):
                    inputMachines.wheelLock.setOwner(gesture, .unpicked)
                    scrollCommands.wheelForward = nil
                    guard let target = wheelScrollViewport(from: i, key: key) else { return }
                    let active = inputMachines.wheelLock.verticalTarget(
                        at: now, x: targetPos.x, y: targetPos.y, dy: ev.scrollDelta.1)
                    if active != flatNodes[target].path { inputMachines.wheelLock.endVertical() }
                    scrollCommands.wheelForward = (gesture, flatNodes[target].nodeId)
                    start = .at(target)
                    break dispatch
                case .release:
                    inputMachines.wheelLock.setOwner(gesture, .unpicked)
                    inputMachines.wheelLock.endVertical()
                    scrollCommands.wheelForward = nil
                    current = gestureStartIndex(at: targetPos)
                    start = .at(current)
                case nil:
                    if took {
                        if hasActiveRetainedLayers { noteWheelRejectedForPose(.wheelHandlerOrModifier) }
                        inputMachines.wheelLock.setOwner(gesture, .handler(node.path))
                        return
                    }
                    inputMachines.wheelLock.setOwner(gesture, .unpicked)
                }
            }
        }
        guard moved else { return }
        let (dx, dy) = ev.scrollDelta
        if trackpadWheelScroll(gesture: gesture, dx: dx, dy: dy, event: ev, phased: phased,
                               at: targetPos, start: start, now: now) { return }
        guard let pick = pickWheelAxis(gesture: gesture, dx: dx, dy: dy, event: ev, phased: phased,
                                       rubberBand: false, at: targetPos, start: start, now: now) else { return }
        wheelScrollLocked(horizontal: pick.horizontal, gesture: gesture, dx: pick.dx, dy: pick.dy, notch: ev.notch, precise: ev.precise, phased: phased,
                          source: ev.momentum ? .momentum : .direct, at: targetPos, start: start, now: now)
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
    private func wheelScrollLocked(horizontal: Bool, gesture: AttemptToken, dx: Float, dy: Float, notch: Bool, precise: Bool, phased: Bool, source: ScrollSource, at targetPos: Vec2, start: WheelStart, now: Double) {
        if dx == 0 && dy == 0 { return }
        if horizontal {
            guard dx != 0 else { return }
            let latchedPath: String? = {
                if case .horizontal(let p)? = inputMachines.wheelLock.ownerOf(gesture),
                   let idx = nodeByPath[p],
                   !flatNodes[idx].effectiveInert, hoverAllowed(idx),
                   !subtreeExiting(idx),
                   flatNodes[idx].el.layout.scrollAxes.contains(.horizontal) {
                    return p
                }
                return nil
            }()
            if let path = latchedPath ?? scrollContainerAt(at: targetPos, axis: .horizontal, start: start) {
                interruptScrollCoast(path: path, horizontal: true)
                if notch {
                    logEvent(String(format: "wheel-x %.1f", dx))
                    let moved = startOrRetargetWheelNotchX(path: path, dx: dx, at: now)
                    if moved, !wheelGlides, let index = nodeByPath[path] { pixelSnapGlides.snapRigidX(flatNodes[index].nodeId) }
                    if hasActiveRetainedLayers { noteWheelRejectedForPose(.unsupportedSubtree) }
                    return
                }
                let interrupted = wheelCurvesX[path] != nil || scrollGlidingPaths.contains(path)
                cancelWheelGlides(for: path, vertical: false, horizontal: true)
                let maxExt = preciseScrollMax(path: path)
                let prev = preciseScrollOffset(path: path)
                let isRtl = nodeByPath[path].map { flatNodes[$0].flow == .rtl } ?? false
                let signDx = isRtl ? -dx : dx
                let raw = min(max(0, prev.x - Double(signDx)), maxExt.x)
                let next = raw != prev.x || interrupted
                    ? directWheelSnap(path: path, horizontal: true, start: prev.x, offset: raw) : raw
                let cur = Vec2(Float(next), Float(prev.y))
                if next != prev.x {
                    scrollCommands.store(SIMD2(next, prev.y), path: path)
                    if dx != 0 {
                        logEvent(String(format: "wheel-x %.1f", dx))
                    }
                    applyManualScroll(path: path, to: cur, source: source, at: now, wheel: Vec2(-signDx, 0))
                } else if hasActiveRetainedLayers, let i = nodeByPath[path] {
                    routeWheelToRetainedPose(flatNodes[i].nodeId, newOffset: cur, residualDelta: Vec2(-signDx, 0),
                                             moved: false)
                }
            }
        } else if dy != 0 {
            scrollVerticalWheel(dy: dy, notch: notch, source: source, at: targetPos, start: start,
                                unphasedSwipe: precise && !phased ? gesture : nil, now: now)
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
        var releasedAtEnd: (String, Float)?
        while let i = next, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            if !node.effectiveInert, node.el.layout.scrollAxes.contains(.vertical),
               hoverAllowed(i), !subtreeExiting(i),
               let limit = scrollMaxExtents[node.path]?.y {
                let y = wheelTargetY64(for: node.path)
                if dy < 0, releasedAtEnd == nil, scrollCommands.released.contains(node.path) {
                    releasedAtEnd = (node.path, Float(y))
                }
                let maximum = wideScrollLayouts[node.path]?.maximum ?? Double(limit)
                if dy > 0 ? y > 0 : y < maximum { return i }
                if node.el.overscrollY.stopsChaining { break }
            }
            if !handed, let targetKey = node.el.wheelScrollsTarget,
               let targetIdx = wheelScrollViewport(from: i, key: targetKey), targetIdx != i {
                handed = true
                next = targetIdx
            } else {
                next = node.parentIndex
            }
        }
        if let (path, y) = releasedAtEnd { rearmReleasedBottom(path: path, at: y) }
        return nil
    }

    private func scrollVerticalWheel(dy: Float, notch: Bool, source: ScrollSource, at point: Vec2, start: WheelStart,
                                     unphasedSwipe: AttemptToken?, now: Double) {
        let held = inputMachines.wheelLock.verticalTarget(at: now, x: point.x, y: point.y, dy: dy).flatMap { path -> Int? in
            guard let i = nodeByPath[path], flatNodes[i].el.layout.scrollAxes.contains(.vertical),
                  hoverAllowed(i), !subtreeExiting(i) else { return nil }
            return i
        }
        guard let i = held ?? verticalWheelTarget(dy: dy, at: point, start: start) else {
            inputMachines.wheelLock.endVertical()
            // An unphased swipe over an isolated horizontal strip has no
            // vertical owner. Keep the precise run, letting observers see
            // its next delta. Real vertical views retain their lock at edges.
            if let gesture = unphasedSwipe, scrollContainerAt(at: point, axis: .vertical, start: start) == nil {
                inputMachines.wheelLock.setOwner(gesture, .unpicked)
            }
            return
        }
        let node = flatNodes[i]
        let path = node.path
        guard let limit = scrollMaxExtents[path]?.y else { return }
        interruptScrollCoast(path: path, horizontal: false)
        let beforeFold = preciseScrollOffset(path: path).y
        foldScrollSlack(path: path)
        logEvent(String(format: "wheel %.1f", dy))
        if notch {
            let moved = startOrRetargetWheelNotchY(path: path, dy: dy, at: now, scheduleWake: false)
            if moved && !wheelGlides { pixelSnapGlides.snapRigidY(node.nodeId) }
            var admitted = false
            if hasActiveRetainedLayers {
                if wheelGlides { admitted = routeWheelNotchToRetainedPose(node.nodeId, path: path, moved: moved) }
                else { noteWheelRejectedForPose(.unsupportedSubtree) }
            }
            // The presenter drives an admitted curve. An extra timer due now
            // would immediately veto its own first sample at the pose gate.
            if moved && wheelGlides && !admitted { wakeAt(now) }
            inputMachines.wheelLock.ranVertical(path: path, at: now, x: point.x, y: point.y, dy: dy, moved: moved, continued: held != nil)
            return
        }
        let interrupted = wheelCurvesY[path] != nil || scrollGlidingPaths.contains(path)
        cancelWheelGlides(for: path, vertical: true, horizontal: false)
        let previous = scrollOffsets[path] ?? .zero
        var current = previous
        let oldY = preciseScrollOffset(path: path).y
        let maximum = wideScrollLayouts[path]?.maximum ?? Double(limit)
        let raw = min(maximum, max(0, oldY - Double(dy)))
        let stick = node.el.layout.stickBottom
        let wantsPin = stick && raw >= maximum - 0.5
        let settled: Bool
        switch slice2State.scrollModes[path] ?? .default {
        case .rest: settled = !wantsPin
        case .pinned: settled = wantsPin && !scrollCommands.released.contains(path)
        default: settled = false
        }
        // A clamped delta can still stop a moving viewport. It must not
        // introduce a new hand latch or a pending snap on a settled one.
        let needsSnap = raw != oldY || oldY != beforeFold || interrupted || !settled
        let newY = needsSnap ? directWheelSnap(path: path, horizontal: false, start: oldY, offset: raw) : raw
        let moved = newY != oldY || oldY != beforeFold
        if moved {
            current.y = setPreciseScrollY(newY, path: path)
            applyManualScroll(path: path, to: current, source: source, at: now, wheel: Vec2(0, -dy))
        } else {
            if hasActiveRetainedLayers {
                routeWheelToRetainedPose(node.nodeId, newOffset: current, residualDelta: Vec2(0, -dy), moved: false)
            }
        }
        if moved || !settled || interrupted {
            if stick && newY >= maximum - 0.5 {
                if dy > 0 { detachAtShrinkingEnd(path) }
                else { armAtScrollEnd(path) }
            } else {
                updateScrollMode(forPath: path, event: .rest)
                wasPinnedToBottom.remove(path)
            }
        }
        inputMachines.wheelLock.ranVertical(path: path, at: now, x: point.x, y: point.y, dy: dy, moved: moved, continued: held != nil)
    }

    internal func applyManualScroll(path: String, to cur: Vec2, at now: Double) {
        applyManualScroll(path: path, to: cur, source: .direct, at: now)
    }

    private func applyManualScroll(path: String, to cur: Vec2, source: ScrollSource, at now: Double,
                                   wheel: Vec2? = nil) {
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
        markScrollMovedByHand(path: path, source: source, at: now)
        scrollRequestsState.cancelGlide(viewport: path)
        scrollRequestsState.stepCancel()
        scrollMovedSinceLastFrame = true
        if let wheel, hasActiveRetainedLayers, let i = nodeByPath[path],
           routeWheelToRetainedPose(flatNodes[i].nodeId, newOffset: cur, residualDelta: wheel, moved: true) {
            retainedScrollDeferred = path
            return
        }
        if retainedScrollDeferred == path { retainedScrollDeferred = nil }
        if scrollRequiresCommit {
            directScrolledPaths.insert(path)
            requestInstantGeometryCommit()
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
        return magnify(MagnifyEvent(delta: delta, x: pos.x, y: pos.y, wheel: true), at: pos, now: now)
    }

    /// Routes mouse button press for primary, secondary (release-captured), and middle/back/forward buttons (`gesture.rs:179`).
    public func buttonDown(at pos: Vec2, button: PointerButton, mods: Mods = .none, at now: Double = 0) {
        cancelPendingKeySequence()
        switch button {
        case .primary:
            pointerDown(at: pos, button: .primary, mods: mods, at: now)
        case .secondary:
            secondaryDown(at: pos, mods: mods, at: now)
        case .middle, .back, .forward, .other:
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
        case .middle, .back, .forward, .other:
            let holdingButton = (activeDrag?.button == button) || (inputMachines.pressedButton == button)
            if holdingButton || slice2State.autoscroll.willTakeRelease(button) || (button == .middle && primaryPointerHeld) {
                pointerUp(at: pos, button: button, mods: mods, at: now)
            } else {
                pressActivations.end(button)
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
        let time = time.isFinite ? time : inputClock(at: nowClock())
        if phase != .cancelled {
            // The direct touch API also drives Cx.hoverNone. A stylus
            // forwarded through this route retains its hover capability.
            _ = syncPrimaryPointer(pointerTelemetry.active?.kind == .pen ? .hover : .touch)
        }
        if phase == .started {
            cancelPendingKeySequence()
            let oldID = pointerTelemetry.touchEventId
            pointerTelemetry.touchEventId = id
            endMouseHoverForTouch(at: time)
            pointerTelemetry.touchEventId = oldID
        }
        if enqueueTouchContact(id: id, phase: phase, at: pos, time: time, holdClock: holdClock) { return }
        builtinTouch(id: id, phase: phase, at: pos, time: time, holdClock: holdClock)
    }

    internal func builtinTouch(id: UInt64, phase: TouchPhase, at pos: Vec2, time: Double, holdClock: Double?) {
        let previous = (pointerTelemetry.touchEventId, pointerTelemetry.touchEventTime)
        pointerTelemetry.touchEventId = id
        pointerTelemetry.touchEventTime = time
        defer { (pointerTelemetry.touchEventId, pointerTelemetry.touchEventTime) = previous }
        if phase == .started {
            if arenaDown(id, at: pos, time: time, touch: true) { return }
        } else if gestureBridge.hasTouch {
            let kind: ArenaPointerKind = phase == .moved ? .move : phase == .ended ? .up : .cancel
            if arenaSample(id, kind: kind, at: pos, time: time, touch: true) { return }
        }
        if kitHooks.titlebar.holding?.touch == true {
            if phase == .moved {
                if kitHooks.titlebar.movePointer(pos) { sync2921.pendingResizeAction = nil }
            } else if phase == .started {
                kitHooks.titlebar.otherPress()
            } else {
                kitHooks.titlebar.releasePrimary()
            }
        }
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
