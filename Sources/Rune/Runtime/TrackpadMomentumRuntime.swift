import Foundation
import RuneMotion

// MARK: - Trackpad Momentum Runtime Wiring (`runtime/scroll/trackpad.rs` `impl RuntimeCore`, upstream 93b148549)
//
// Swift mapping: upstream drives the trackpad pan through `RuntimeCore::touch_scroll_move` /
// `touch_scroll_end`, i.e. the same `TouchScroll` machine a finger uses. The Swift runtime keeps
// that machine in `slice2State.touchScroll` and carries out its effects with `applyTouchEffects`
// (`Runtime/Slice2RuntimeWiring.swift`), which elastically pans, coasts with `SCROLL_DECAY` and
// springs back at the ends. Scroll state is keyed by path here (`scrollOffsets`,
// `scrollMaxExtents`, `slice2State.scrollModes`, `slice2State.scrollHorizontalVelocities`), so
// viewport `NodeId`s are resolved to their paths.

extension Runtime {
    // MARK: Public API (`runtime/input/api.rs`)

    /// Whether phased trackpad scroll gestures synthesize elastic edge rubber-band and release
    /// momentum coasting (enabled automatically on native Linux/BSD windows and overlays;
    /// defaults to `false` on macOS, Windows, web, and headless runtimes)
    /// (`Runtime::trackpad_momentum`).
    public var trackpadMomentum: Bool { slice2State.trackpadMomentum }

    /// Turns synthesized trackpad rubber-band and release momentum on or off for this runtime
    /// (`Runtime::set_trackpad_momentum`).
    public func setTrackpadMomentum(_ on: Bool) {
        let was = trackpadMomentum
        slice2State.trackpadMomentum = on
        if !on && was { cancelTrackpadPanClamped() }
    }

    /// The trackpad pan machine's phase (`ScrollTables::trackpad_state`).
    internal var trackpadState: TrackpadMomentum.State { slice2State.trackpad }

    // MARK: Gesture phases

    /// Fingers touched down for a phased trackpad gesture on a host without OS momentum.
    internal func trackpadBegan(now: Double) {
        applyTrackpadEffects(TrackpadMomentum.step(&slice2State.trackpad, .began(now: now)), now: now)
    }

    /// Fingers lifted from a phased trackpad gesture on a host without OS momentum.
    internal func trackpadEnded(now: Double) {
        applyTrackpadEffects(TrackpadMomentum.step(&slice2State.trackpad, .ended(now: now)), now: now)
    }

    /// Pointer left, focus was lost, or a phased trackpad gesture was cancelled mid-flight.
    internal func trackpadLost() {
        applyTrackpadEffects(TrackpadMomentum.step(&slice2State.trackpad, .lost), now: nowClock())
    }

    internal var hasActiveTrackpadScroll: Bool {
        trackpadState != .idle || slice2State.touchScroll != nil
    }

    /// Cancels an active trackpad pan cleanly (clamping any overscroll back into bounds) when
    /// reduced motion turns on or a conflicting scroll takes over.
    internal func cancelTrackpadPanClamped() {
        if let (id, horizontal) = slice2State.trackpad.panning {
            slice2State.trackpad = .idle
            interruptScrollCoast((id, horizontal))
        } else if case .armed = slice2State.trackpad {
            slice2State.trackpad = .idle
            if let touch = slice2State.touchScroll { interruptScrollCoast((touch.id, touch.horizontal)) }
        } else if let touch = slice2State.touchScroll, touch.coasting {
            interruptScrollCoast((touch.id, touch.horizontal))
        }
    }

    /// Interrupts in-flight touch/trackpad coasting on a new mouse press (`target == nil`) or
    /// when a mouse wheel / programmatic scroll takes over a specific viewport (`(id, h)`).
    /// A pointer press over an overscrolled viewport zeroes momentum so the edge spring finishes
    /// returning to bounds without leaving the viewport stranded past its end.
    internal func interruptScrollCoast(_ target: (id: NodeId, horizontal: Bool)?) {
        guard let current = slice2State.touchScroll else { return }
        guard let (id, horizontal) = target else {
            guard current.coasting else { return }
            var inBounds = true
            if let path = trackpadViewportPath(current.id) {
                let cur = scrollOffsets[path] ?? .zero
                let maxExt = scrollMaxExtents[path] ?? .zero
                if current.horizontal {
                    slice2State.scrollHorizontalVelocities[path] = 0
                    inBounds = cur.x >= 0 && cur.x <= maxExt.x
                } else {
                    updateScrollMode(forPath: path, event: .halt)
                    inBounds = cur.y >= 0 && cur.y <= maxExt.y
                }
                if inBounds { trackpadForgetOverscroll(path: path, horizontal: current.horizontal) }
            }
            if inBounds {
                slice2State.touchScroll = nil
                pixelSnapGlides.settleRigid(current.id)
            }
            return
        }
        if current.id == id && current.horizontal == horizontal {
            if let path = trackpadViewportPath(id) {
                trackpadClampAndHalt(path: path, horizontal: horizontal)
            }
            if trackpadStopsDead || !trackpadMomentum {
                if horizontal { pixelSnapGlides.snapRigidX(id) }
                else { pixelSnapGlides.snapRigidY(id) }
            } else {
                pixelSnapGlides.settleRigid(id)
            }
            slice2State.touchScroll = nil
        }
        if let pan = slice2State.trackpad.panning, pan.id == id, pan.horizontal == horizontal {
            slice2State.trackpad = .idle
        }
    }

    /// Path-keyed `interruptScrollCoast(Some((id, horizontal)))` for wheel / offset callers.
    internal func interruptScrollCoast(path: String, horizontal: Bool) {
        guard slice2State.touchScroll != nil, let idx = nodeByPath[path] else { return }
        interruptScrollCoast((flatNodes[idx].nodeId, horizontal))
    }

    /// `offset.rs::scroll_to_offsets` / `stop_scrolls`: a programmatic offset request (or stop)
    /// on an axis of the viewport at `path` interrupts touch/trackpad coasting on that axis.
    internal func interruptScrollCoastForOffsetRequest(path: String, x: Bool, y: Bool) {
        guard slice2State.touchScroll != nil, let idx = nodeByPath[path] else { return }
        let axes = flatNodes[idx].el.layout.scrollAxes
        if x && axes.contains(.horizontal) { interruptScrollCoast(path: path, horizontal: true) }
        if y && axes.contains(.vertical) { interruptScrollCoast(path: path, horizontal: false) }
    }

    // MARK: Wheel routing (`scroll/x.rs::wheel_scroll_for` synth branch)

    /// `x.rs::wheel_scroll_for`: an unclaimed phased precise trackpad delta (no notch, no OS
    /// momentum) on a host with synthesized trackpad momentum pans through the trackpad machine.
    /// Returns `true` when it took the delta; `false` sends it on to plain 1:1 wheel scrolling
    /// (also after cancelling a pan under reduced motion or a settling frame).
    internal func trackpadWheelScroll(gesture: AttemptToken, dx: Float, dy: Float, event ev: WheelEvent, phased: Bool, at point: Vec2, start: WheelStart, now: Double) -> Bool {
        guard trackpadMomentum && phased && ev.precise && !ev.notch && !ev.momentum else { return false }
        if ev.phase == .began, case .idle = slice2State.trackpad {
            trackpadBegan(now: now)
        }
        guard dx != 0 || dy != 0 else { return true }
        if trackpadStopsDead {
            cancelTrackpadPanClamped()
            return false
        }
        guard let pick = pickWheelAxis(gesture: gesture, dx: dx, dy: dy, event: ev, phased: phased,
                                       rubberBand: true, at: point, start: start, now: now) else { return true }
        trackpadPanDelta(gesture: gesture, x: point.x, y: point.y, dx: pick.dx, dy: pick.dy,
                         horizontal: pick.horizontal, start: start, now: now)
        return true
    }

    /// Routes an unclaimed phased precise trackpad delta on a host without OS momentum through
    /// the trackpad pan state machine, supporting elastic rubber-band past scroll ends and
    /// velocity-driven coasting on lift (`trackpad.rs::trackpad_pan_delta`).
    internal func trackpadPanDelta(gesture: AttemptToken, x: Float, y: Float, dx: Float, dy: Float, horizontal: Bool, start: WheelStart, now: Double) {
        let delta = horizontal ? dx : dy
        guard delta != 0 else { return }
        let point = Vec2(x, y)
        let livePath: (String, Bool) -> Bool = { path, h in
            guard let i = self.nodeByPath[path] else { return false }
            let n = self.flatNodes[i]
            return !n.effectiveInert && self.hoverAllowed(i) && !self.subtreeExiting(i)
                && n.el.layout.scrollAxes.contains(h ? .horizontal : .vertical)
        }
        let latchedPan: String? = slice2State.trackpad.panning.flatMap { pan in
            guard pan.horizontal == horizontal, let path = trackpadViewportPath(pan.id), livePath(path, horizontal) else { return nil }
            return path
        }
        let path: String
        let held: Bool
        if let latchedPan {
            (path, held) = (latchedPan, true)
        } else if horizontal {
            var latched: String? = nil
            if case .horizontal(let p)? = inputMachines.wheelLock.ownerOf(gesture), livePath(p, true) { latched = p }
            guard let picked = latched ?? scrollContainerAt(at: point, axis: .horizontal, start: start) else { return }
            (path, held) = (picked, latched != nil)
        } else {
            let heldPath = inputMachines.wheelLock.verticalTarget(at: now, x: x, y: y, dy: dy).flatMap { livePath($0, false) ? $0 : nil }
            if let heldPath {
                (path, held) = (heldPath, true)
            } else if let i = verticalWheelTarget(dy: dy, at: point, start: start) {
                (path, held) = (flatNodes[i].path, false)
            } else if let innermost = scrollContainerAt(at: point, axis: .vertical, start: start) {
                // When already at an end and no outer ancestor has room, pick the innermost
                // scrollable viewport so pulling past the top or bottom rubber-bands cleanly.
                (path, held) = (innermost, false)
            } else {
                inputMachines.wheelLock.endVertical()
                return
            }
        }
        guard let idx = nodeByPath[path] else { return }
        let id = flatNodes[idx].nodeId
        let before = hasActiveRetainedLayers ? preciseScrollOffset(path: path) : nil
        let effects = TrackpadMomentum.step(&slice2State.trackpad, .delta(id: id, horizontal: horizontal, delta: delta, now: now))
        applyTrackpadEffects(effects, now: now)
        if let before, let limit = scrollMaxExtents[path] {
            let cur = preciseScrollOffset(path: path)
            if cur.x >= 0, cur.x <= Double(limit.x), cur.y >= 0,
               cur.y <= (wideScrollLayouts[path]?.maximum ?? Double(limit.y)) {
                let residual = horizontal ? Vec2(-dx, 0) : Vec2(0, -dy)
                routeWheelToRetainedPose(id, newOffset: Vec2(Float(cur.x), Float(cur.y)), residualDelta: residual,
                                         moved: abs(cur.x - before.x) > 1e-6 || abs(cur.y - before.y) > 1e-6)
            } else { noteWheelRejectedForPose(.outsidePaintedCoverage) }
        }
        if horizontal {
            logEvent(String(format: "trackpad-x %.1f", dx))
        } else {
            logEvent(String(format: "trackpad %.1f", dy))
            inputMachines.wheelLock.ranVertical(path: path, at: now, x: x, y: y, dy: dy, moved: true, continued: held)
        }
    }

    // MARK: Effects

    /// Reduced motion (`Cx.reducedMotion` or the system setting) or a settling frame: no
    /// rubber-band and no coasting (`self.reduced_motion || self.settled`). Upstream builds the
    /// first tree in `Runtime::new`, so its `settled` means a deliberate cut (`Tx.settle`); the
    /// Swift runtime's first frame is itself a settling cut, which doesn't count here.
    internal var trackpadStopsDead: Bool { reducedMotion || (settled && viewCommitCount > 1) }

    private func applyTrackpadEffects(_ effects: Effects<TrackpadMomentum.Effect>, now: Double) {
        for effect in effects {
            switch effect {
            case .catch:
                trackpadCatch()
            case .releaseCatch:
                trackpadReleaseCatch()
            case .startPan(let id, let horizontal):
                trackpadStartPan(id: id, horizontal: horizontal)
            case .pan(let id, _, let travel):
                applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .move(id: id, d: travel)), at: now)
            case .end(let id, let horizontal, let velocity):
                trackpadEndPan(id: id, horizontal: horizontal, velocity: velocity, now: now)
            }
        }
    }

    private func trackpadCatch() {
        guard case .coasting(let id, let horizontal)? = slice2State.touchScroll else { return }
        guard let path = trackpadViewportPath(id) else {
            slice2State.touchScroll = nil
            return
        }
        if !horizontal { foldScrollSlack(path: path) }
        let cur = preciseScrollOffset(path: path)
        let maxExt = preciseScrollMax(path: path)
        let origin: Double
        if horizontal {
            slice2State.scrollHorizontalVelocities[path] = 0
            origin = TrackpadMomentum.invRubberBand(cur.x, max: maxExt.x)
        } else {
            updateScrollMode(forPath: path, event: .halt)
            origin = TrackpadMomentum.invRubberBand(cur.y, max: maxExt.y)
        }
        slice2State.touchScroll = .held(id: id, origin: origin, horizontal: horizontal)
        rememberTouchBounds()
    }

    private func trackpadReleaseCatch() {
        guard case .held(let id, _, let horizontal)? = slice2State.touchScroll else { return }
        let path = trackpadViewportPath(id)
        let overscrolled = path.map { trackpadOverscrolled(path: $0, horizontal: horizontal) } ?? false
        if overscrolled, !trackpadStopsDead, let path, allowsRubberBand(path: path, horizontal: horizontal) {
            slice2State.touchScroll = .coasting(id: id, horizontal: horizontal)
            slice2State.touchCoastOrigin = .trackpad
        } else {
            if let path { trackpadClampAndHalt(path: path, horizontal: horizontal) }
            slice2State.touchScroll = nil
        }
    }

    private func trackpadStartPan(id: NodeId, horizontal: Bool) {
        if let prev = slice2State.touchScroll, prev.id != id || prev.horizontal != horizontal,
           let prevPath = trackpadViewportPath(prev.id) {
            trackpadClampAndHalt(path: prevPath, horizontal: prev.horizontal)
        }
        guard let path = trackpadViewportPath(id) else {
            slice2State.touchScroll = nil
            return
        }
        if !horizontal { foldScrollSlack(path: path) }
        let cur = preciseScrollOffset(path: path)
        let maxExt = preciseScrollMax(path: path)
        let origin: Double
        if horizontal {
            slice2State.scrollHorizontalVelocities[path] = 0
            origin = TrackpadMomentum.invRubberBand(cur.x, max: maxExt.x)
        } else {
            slice2State.scrollModes[path] = (slice2State.scrollModes[path] ?? .default).toRest()
            origin = TrackpadMomentum.invRubberBand(cur.y, max: maxExt.y)
        }
        // The wheel's own ease on this axis gives way to the hand.
        cancelWheelGlides(for: path, vertical: !horizontal, horizontal: horizontal)
        slice2State.touchScroll = .dragging(id: id, origin: origin, horizontal: horizontal)
        rememberTouchBounds()
    }

    private func trackpadEndPan(id: NodeId, horizontal: Bool, velocity: Float, now: Double) {
        if trackpadStopsDead {
            interruptScrollCoast((id, horizontal))
            return
        }
        let path = trackpadViewportPath(id)
        let overscrolled = path.map { trackpadOverscrolled(path: $0, horizontal: horizontal) } ?? false
        if velocity == 0 && !overscrolled {
            if let path {
                if horizontal {
                    slice2State.scrollHorizontalVelocities[path] = 0
                } else {
                    // `st.land(stick)`: a stick-to-bottom viewport left at its end follows it again.
                    let stick = nodeByPath[path].map { flatNodes[$0].el.layout.stickBottom } ?? false
                    let limit = preciseScrollMax(path: path).y
                    let pinned = stick && preciseScrollOffset(path: path).y >= limit - 0.5
                    updateScrollMode(forPath: path, event: pinned ? .pin : .rest)
                    if pinned { wasPinnedToBottom.insert(path) } else { wasPinnedToBottom.remove(path) }
                }
            }
            if let t = slice2State.touchScroll, t.id == id, t.horizontal == horizontal {
                if let path { trackpadForgetOverscroll(path: path, horizontal: horizontal) }
                slice2State.touchScroll = nil
            }
            return
        }
        let effects = TouchScrollMachine.step(&slice2State.touchScroll, .up(id: id, velocity: velocity))
        if slice2State.touchScroll?.coasting == true { slice2State.touchCoastOrigin = .trackpad }
        applyTouchEffects(effects, at: now)
    }

    // MARK: Helpers

    /// The path of scroll viewport `id` in the current tree.
    internal func trackpadViewportPath(_ id: NodeId) -> String? {
        flatNodes.first(where: { $0.nodeId == id })?.path
    }

    private func trackpadOverscrolled(path: String, horizontal: Bool) -> Bool {
        let cur = preciseScrollOffset(path: path)
        let maxExt = preciseScrollMax(path: path)
        return horizontal ? (cur.x < 0 || cur.x > maxExt.x) : (cur.y < 0 || cur.y > maxExt.y)
    }

    /// Drops the touch overscroll the runtime re-applies while touch owns the axis.
    private func trackpadForgetOverscroll(path: String, horizontal: Bool) {
        if horizontal {
            slice2State.touchOverscrollX.removeValue(forKey: path)
        } else {
            slice2State.touchOverscrollY.removeValue(forKey: path)
        }
    }

    /// Clamps the axis back into bounds and puts its motion at rest (`offset.clamp(0, max)` +
    /// `st.halt()` / `XMotion::Rest`).
    private func trackpadClampAndHalt(path: String, horizontal: Bool) {
        let maxExt = preciseScrollMax(path: path)
        let before = preciseScrollOffset(path: path)
        var cur = before
        if horizontal {
            cur.x = min(max(cur.x, 0), max(0, maxExt.x))
            slice2State.scrollHorizontalVelocities[path] = 0
        } else {
            cur.y = min(max(cur.y, 0), max(0, maxExt.y))
            updateScrollMode(forPath: path, event: .halt)
        }
        trackpadForgetOverscroll(path: path, horizontal: horizontal)
        guard cur != before else { return }
        storePreciseScrollOffset(cur, path: path)
        scrollMovedSinceLastFrame = true
        updateScrollPositions(at: nowClock())
    }
}
