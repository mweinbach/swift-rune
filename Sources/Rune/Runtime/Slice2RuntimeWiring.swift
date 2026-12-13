import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

// MARK: - Slice 2 Runtime State & Wiring (Scroll Core, WheelLock, Touch, Nudge, PixelHold, ScrollMode, Tx Actions)

/// Consolidated runtime state for Slice 2 parity features (kept out of `Runtime.swift` body).
internal final class Slice2RuntimeState {
    var autoscroll = MiddleAutoscroll()
    struct TouchFinger: Equatable {
        var id: UInt64
        var origin: Vec2
        var position: Vec2
        var at: Double
        var velocity: TrackpadMomentum.VelocityTrack
        var downTime: Double = 0
        var downMods: Mods = .init()
        var panFromCatch = false
        var boost: CaughtScroll?
        var holdSelectedText = false
        var mode: Mode

        enum Mode: Equatable {
            case pending(scroll: NodeId?, holdDue: Double)
            case multiPending(scroll: NodeId?)
            case caught(vertical: NodeId?, motion: CaughtScroll)
            case drag
            case menu
            case selectDrag
            case cancelled
            case pan(scroll: NodeId, horizontal: Bool)

            var scroll: NodeId? {
                switch self {
                case .pending(let id, _), .multiPending(let id): return id
                case .caught(_, let motion): return motion.id
                case .pan(let id, _): return id
                case .drag, .menu, .selectDrag, .cancelled: return nil
                }
            }

            /// A press cancelled by a second finger pans like a caught scroll,
            /// without inheriting its velocity or offering a drag claim.
            var unpressedPan: (vertical: NodeId?, caught: CaughtScroll?)? {
                switch self {
                case .multiPending(let id): (id, nil)
                case .caught(let id, let motion): (id, motion)
                default: nil
                }
            }

            var horizontal: Bool {
                if case .pan(_, let h) = self { return h }
                if case .caught(_, let motion) = self { return motion.horizontal }
                return false
            }
        }
    }

    // Keep the origin beside the shared machine so Swift's public
    // TouchScroll and TouchEffect pattern matches stay source-compatible.
    var touchCoastOrigin: CoastOrigin = .finger
    var touchScroll: TouchScroll? = nil {
        didSet {
            if touchScroll?.coasting != true { touchCoastOrigin = .finger }
        }
    }
    /// The previous extent in the space in which the finger origin was measured.
    var touchBounds: (id: NodeId, horizontal: Bool, maximum: Double, offset: Double)?
    var touchFinger: TouchFinger? = nil
    var touchOverscrollX: [String: Float] = [:]
    var touchOverscrollY: [String: Float] = [:]
    /// Phased trackpad pan and release-velocity state machine (`runtime/scroll/trackpad.rs`).
    var trackpad: TrackpadMomentum.State = .idle
    /// Synthesize trackpad rubber-band and release coasting for hosts without OS momentum.
    var trackpadMomentum: Bool = false

    var scrollModes: [String: ScrollMode] = [:]
    // A keep shifts the observer's offset too, but does not interrupt a
    // fold's rigid pixel phase. Never derive these bits from observer reads.
    var scrollPixelSnapOverride: Bool?
    var userDirectScrolls = Set<String>()
    var userScrolling = Set<String>()

    func stepScrollInput() {
        guard !userDirectScrolls.isEmpty || !userScrolling.isEmpty else { return }
        swap(&userDirectScrolls, &userScrolling)
        userDirectScrolls.removeAll(keepingCapacity: true)
    }

    func userHandMoving(_ path: String) -> Bool {
        userDirectScrolls.contains(path) || userScrolling.contains(path) || abs(scrollModes[path]?.coast() ?? 0) > 1
    }
    var scrollSlacks: [String: ScrollSlack] = [:]
    var scrollHeldByPath: [String: Bool] = [:]
    var scrollExtraYByPath: [String: Float] = [:]
    var growthGrownByScrollPath: [String: Float] = [:]
    var scrollLastSlackTickAt: Double? = nil
    var scrollWatches: [String: ScrollWatch.Watch] = [:]
    var pixelHolds: [String: PixelHold] = [:]
    var scrollHorizontalVelocities: [String: Float] = [:]
    var growthStackOrders: [NodeId: [NodeId]] = [:]
    var growthReorderViewport: Vec2?
    var joinedRowSeams: [NodeId: [JoinedRowSeam]] = [:]
    var joinedRowsWithoutRevealMask: Set<NodeId> = []
    var liveContentSlides = ContentSlides()
    var frameGrowthSnapOffsetsY: [NodeId: Float] = [:]
    var liveTailExitParents: Set<NodeId> = []
    var pendingLiveTail = LiveTailRequests()
    var activeLiveTail = LiveTailRequests()
    var liveTailWindows: [String: LiveTailWindow] = [:]
    var growthRowReorder: [NodeId: VirtualRowReorder] = [:]
    var unclampedBottomByPath: [String: Float] = [:]
    /// Height each sticky section lost in its own still-closing fold.
    var foldSections: [StickyFoldSection: Float] = [:]
    var growthScrollByKey: [String: String] = [:]
    var growthRowPathByKey: [String: String] = [:]

    var tracingEnabled: Bool = false
    var traceEvents: [String] = []
    var traceChannels: [(name: String, kind: String, value: Float)] = []
    var assistiveTechnologyActive: Bool = false

    var dragRepeatFiringNow: Bool = false

    var currentInputTime: Double? = nil
    var currentKeyRepeat: Bool = false
    var currentPhysicalKey: PhysicalKeyCode? = nil
    var currentKeyBase: Character? = nil
    var currentMods: Mods = .none
    var currentByKeys: Bool = false

    var announcements: [(text: String, politeness: LiveRegionPoliteness)] = []
    var toggleMaximizedRequested: Bool = false
    var toggleFullScreenRequested: Bool = false
    var lastShellRequest: Shell? = nil
    var customFontFamilies: (sans: String, mono: String)? = nil
    var pendingTxFocusVisible: Bool? = nil
    var lastPressedPhysicalKey: PhysicalKeyCode? = nil
    var lastPressedKeyBase: Character? = nil
    var activeReorderSlides: Set<NodeId> = []
    var preservePendingScrollSlack = false
    var preserveActiveScrollSlack = false
}

internal func slice2DefaultKeyBase(for code: PhysicalKeyCode, fallbackKey: KeyEvent? = nil) -> Character? {
    if let fk = fallbackKey, case .text(let s) = fk.key, s.count == 1 {
        return s.first
    }
    switch code {
    case .keyA: return "a"; case .keyB: return "b"; case .keyC: return "c"; case .keyD: return "d"
    case .keyE: return "e"; case .keyF: return "f"; case .keyG: return "g"; case .keyH: return "h"
    case .keyI: return "i"; case .keyJ: return "j"; case .keyK: return "k"; case .keyL: return "l"
    case .keyM: return "m"; case .keyN: return "n"; case .keyO: return "o"; case .keyP: return "p"
    case .keyQ: return "q"; case .keyR: return "r"; case .keyS: return "s"; case .keyT: return "t"
    case .keyU: return "u"; case .keyV: return "v"; case .keyW: return "w"; case .keyX: return "x"
    case .keyY: return "y"; case .keyZ: return "z"
    case .digit0: return "0"; case .digit1: return "1"; case .digit2: return "2"; case .digit3: return "3"
    case .digit4: return "4"; case .digit5: return "5"; case .digit6: return "6"; case .digit7: return "7"
    case .digit8: return "8"; case .digit9: return "9"
    case .space: return " "
    case .minus: return "-"; case .equal: return "="; case .bracketLeft: return "["; case .bracketRight: return "]"
    case .backslash: return "\\"; case .semicolon: return ";"; case .quote: return "'"; case .backquote: return "`"
    case .comma: return ","; case .period: return "."; case .slash: return "/"
    default: return nil
    }
}

internal enum Slice2ScrollConstants {
    static let touchLongPress: Double = 0.5
    static let touchSlop: Float = 8.0
    static let scrollDecay: Float = 2.002

    /// Match the sampled velocity precision while keeping position in the
    /// document's coordinate space until layout and paint project it.
    static func coast(_ offset: Double, velocity: Float, dt: Float) -> (offset: Double, velocity: Float) {
        let decay = exp(-scrollDecay * dt)
        return (offset + Double(velocity * (1 - decay) / scrollDecay), velocity * decay)
    }
}

extension Runtime {
    // MARK: - El/Cx Queries (`scrollAtBottom`, `isTouchActive`, `lastWheelLock`, etc.)

    /// Returns whether the scrolled container matching `key` is within `tolerance` points of its bottom (`Runtime::scroll_at_bottom`).
    public func scrollAtBottom(forKey key: String, tolerance: Float = 1.0) -> Bool? {
        if let idx = scrollViewportForOffset(key: key, x: nil, y: 0) {
            let path = flatNodes[idx].path
            let cur = scrollOffsets[path]?.y ?? 0
            let maxExt = scrollMaxExtents[path]?.y ?? 0
            return max(0, maxExt - cur) <= tolerance
        }
        return nil
    }

    /// Whether a finger is currently down (`Runtime::touching`).
    public var isTouching: Bool {
        slice2State.touchFinger != nil || !sync2921.activeTouches.isEmpty || !heldContacts.isEmpty || gestureBridge.hasTouch
    }

    internal var isTouchScrollActive: Bool {
        // A trackpad's resting fingers hold the viewport without animating (93b148549).
        guard let t = slice2State.touchScroll else { return false }
        return t.coasting || slice2State.touchFinger != nil
    }

    internal func isTouchOwning(path: String, horizontal: Bool) -> Bool {
        guard let t = slice2State.touchScroll,
              t.horizontal == horizontal,
              let ownerPath = nodePath(forId: t.id) else {
            return false
        }
        return ownerPath == path
    }

    // MARK: - Hover Nudge (`ScrollNudge`) Wiring

    internal func isHoverHeldByNudge(at now: Double) -> Bool {
        scrollNudges.values.contains { $0.holdAt(now: now) }
    }

    internal func cancelActiveScrollHolds(forPath path: String) {
        scrollNudges.removeValue(forKey: path)
        scrollHands.removeValue(forKey: path)
        updateScrollHoldWake()
    }

    // MARK: - PixelHold & ScrollMode Helpers

    internal func resolveDrawnScrollOffset(for path: String, exact: Vec2, scale: Float, stickBottom: Bool) -> Vec2 {
        let hold = slice2State.pixelHolds[path] ?? .unseen
        let (drawnY, nextHold) = hold.draw(exact: exact.y, offset: exact.y, pinned: stickBottom && wasPinnedToBottom.contains(path), scale: scale)
        slice2State.pixelHolds[path] = nextHold
        return Vec2(exact.x, drawnY)
    }

    internal func markScrollKeepMoved(_ path: String) {
        var mode = slice2State.scrollModes[path] ?? .default
        _ = ScrollMode.step(&mode, .moved)
        slice2State.scrollModes[path] = mode
    }

    internal func updateScrollMode(forPath path: String, event: ScrollMode.Event) {
        switch event {
        case .moved:
            slice2State.userDirectScrolls.insert(path)
        case .still:
            slice2State.userDirectScrolls.remove(path)
            slice2State.userScrolling.remove(path)
        default:
            break
        }
        var mode = slice2State.scrollModes[path] ?? .default
        _ = ScrollMode.step(&mode, event)
        slice2State.scrollModes[path] = mode
    }

    // MARK: - Horizontal & Phased Wheel Locking (`runtime/scroll/x.rs`)

    /// Delivers a 2D wheel/trackpad delta `(dx, dy)` in points (`Runtime::wheel_xy`).
    public func wheelXY(_ x: Float, _ y: Float, dx: Float, dy: Float, at now: Double? = nil) {
        wheelXY(x, y, dx, dy, now: now ?? currentClockForScrollInput())
    }

    /// Marks the beginning of a trackpad wheel gesture (`Runtime::wheel_began`).
    public func wheelBegan(at now: Double? = nil) {
        let clock = now ?? currentClockForScrollInput()
        wheelBegan(now: clock)
    }

    public func wheelEnded(at now: Double? = nil) {
        wheelEnded(now: now ?? currentClockForScrollInput())
    }

    /// Converts a platform `MouseScrollDelta` into points using display scale & Shift turning, then dispatches wheel scrolling.
    public func wheel(
        _ delta: MouseScrollDelta,
        at pos: Vec2,
        scale: Float? = nil,
        shift: Bool = false,
        phase: GesturePhase? = nil,
        now: Double? = nil
    ) {
        let effScale = max(1.0, scale ?? self.pixelScale)
        let (dx, dy) = WheelDistance.wheelDelta(delta, scale: effScale, shift: shift && WheelDistance.shiftTurnsWheel,
                                                linePoints: wheelLine ?? WheelDistance.linePoints)
        let evPhase = phase ?? .changed
        let mods = Mods(shift: shift)
        let clock = now ?? currentClockForScrollInput()
        dispatchLockedWheel(WheelEvent(dx: dx, dy: dy, precise: {
            if case .pixel = delta { return true }
            return false
        }(), phase: evPhase, mods: mods), at: pos, now: clock)
    }

    /// Starts an inertial fling along `(vx, vy)` on whichever axis `wheelXY` would pick (`Runtime::fling_xy`).
    public func flingXY(vx: Float, vy: Float, at pos: Vec2, now: Double? = nil) {
        fling(vx: vx, vy: vy, at: pos, now: now ?? currentClockForScrollInput())
    }

    /// Convenience alias for touch start (`Runtime::touch_down`).
    public func touchDown(id: UInt64, at pos: Vec2, time: Double) {
        touch(id: id, phase: .started, at: pos, time: time)
    }

    /// Hosts with a separate display clock supply its current time for the long-press wake.
    internal func touchDown(id: UInt64, at pos: Vec2, time: Double, holdClock: Double?) {
        // Register a direct host down with the same contact dispatcher as
        // move and up. Otherwise the up looks like an unknown second finger.
        if pointerTelemetry.touchEventId == nil {
            touch(id: id, phase: .started, at: pos, time: time, holdClock: holdClock)
            return
        }
        guard slice2State.touchFinger == nil else { return }
        let previous = pointerTelemetry.touchEventId
        pointerTelemetry.touchEventId = id
        defer { pointerTelemetry.touchEventId = previous }
        let vIdx = scrollNodeAt(pos, horizontal: false)
        let vNode = vIdx.map { flatNodes[$0] }
        if let vNode { foldScrollSlack(path: vNode.path) }
        let acrossIdx = scrollNodeAt(pos, horizontal: true)
        let caught = caughtScroll(vertical: vIdx, across: acrossIdx)
        let across: (NodeId, Double)? = acrossIdx.map { i in
            let n = flatNodes[i]
            return (n.nodeId, touchPanOrigin(n.path, horizontal: true))
        }
        let vertical: (NodeId, Double)? = vNode.map { n in
            (n.nodeId, touchPanOrigin(n.path, horizontal: false))
        }
        applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .down(across: across, vertical: vertical)), at: time)
        rememberTouchBounds()
        pointerMove(to: pos, at: time)
        let mods = inputMachines.currentMods
        let mode: Slice2RuntimeState.TouchFinger.Mode
        if let caught, shouldCatch(caught, at: pos) {
            inputMachines.pressClicks.clear()
            inputMachines.currentDoubleClickPair = nil
            inputMachines.firstDoubleClick = nil
            kitHooks.titlebar.otherPress()
            syncPresentedScrollChromeForInput()
            mode = .caught(vertical: vNode?.nodeId, motion: caught)
        } else {
            let clock = holdClock ?? nowClock()
            pressDown(at: pos, mods: mods, at: time, mouse: false, touchClock: clock)
            if pressDragsAtOnce() && pressDragAxis() == nil {
                applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: vNode?.nodeId, velocity: 0)), at: time)
                mode = .drag
            } else {
                let due = armTouchLongPress(at: pos, time: time, now: clock,
                                            suppressed: pressSuppressesHold())
                mode = .pending(scroll: vNode?.nodeId, holdDue: due)
            }
        }
        slice2State.touchFinger = Slice2RuntimeState.TouchFinger(
            id: id,
            origin: pos,
            position: pos,
            at: time,
            velocity: .init(at: time, pos: 0),
            downTime: time,
            downMods: mods,
            mode: mode
        )
    }

    /// Convenience alias for touch move (`Runtime::touch_move`).
    public func touchMove(id: UInt64, at pos: Vec2, time: Double) {
        if pointerTelemetry.touchEventId == nil {
            touch(id: id, phase: .moved, at: pos, time: time)
            return
        }
        guard var finger = slice2State.touchFinger, finger.id == id else { return }
        let previous = pointerTelemetry.touchEventId
        pointerTelemetry.touchEventId = id
        defer { pointerTelemetry.touchEventId = previous }
        let linkBefore = pressedLink.flatMap { activeLinkPress(on: $0.path) }
        let horizontalBefore = finger.mode.horizontal
        let dx = pos.x - finger.origin.x
        let dy = pos.y - finger.origin.y
        if case .pending = finger.mode, let history = activeDrag?.history {
            // Keep pre-threshold samples so a slow hold followed by a flick
            // starts at the flick's speed without delivering a premature move.
            history.observe(delta: Vec2(dx, dy), eventTime: time, now: nowClock())
        }
        if case .pending(let pendingScroll, _) = finger.mode, hypot(dx, dy) > Slice2ScrollConstants.touchSlop {
            cancelTouchHold()
            let origin = finger.origin
            let horizontal = abs(dx) > abs(dy)
            let drags = pressDragsElement()
            let dragAxis = pressDragAxis()
            if drags && (dragAxis == nil || dragAxis == horizontal) {
                applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: pendingScroll, velocity: 0)), at: time)
                finger.mode = .drag
            } else if let claimer = touchDragClaim(
                horizontal: horizontal,
                sameAxisScroll: horizontal ? scrollNodeAt(origin, horizontal: true).map { flatNodes[$0].nodeId } : pendingScroll
            ) {
                // A child constrained to the other axis yields to a claiming
                // ancestor before an outer scroll view can take the finger.
                applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: pendingScroll, velocity: 0)), at: time)
                claimPressDrag(nodeIndex: claimer, horizontal: horizontal, at: time)
                finger.mode = .drag
            } else {
                let across: (NodeId, Double)? = horizontal
                    ? scrollNodeAt(origin, horizontal: true).map { idx in
                        let n = flatNodes[idx]
                        return (n.nodeId, touchPanOrigin(n.path, horizontal: true))
                    }
                    : nil
                let vert: (NodeId, Double)? = (drags && horizontal ? nil : pendingScroll).flatMap { vid in
                    nodePath(forId: vid).map { vPath in (vid, touchPanOrigin(vPath, horizontal: false)) }
                }
                if appDragState.isPending && (drags || across != nil || vert != nil) {
                    // A swipe on a plain payload pans a viewport. Outside a
                    // viewport the payload is still eligible to start on move.
                    cancelPointerForTouchHold(at: time)
                } else if drags {
                    _ = cancelActiveDrag(at: pos, time: time)
                }
                if drags && across == nil && vert == nil {
                    applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: pendingScroll, velocity: 0)), at: time)
                    finger.mode = .cancelled
                } else {
                    applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .pan(horizontal: horizontal, across: across, vertical: vert)), at: time)
                    rememberTouchBounds()
                    beginTouchKeyboardDismiss(origin: origin, horizontal: horizontal,
                                              pan: across?.0 ?? vert?.0, downTime: finger.downTime)
                    if let (chosenId, _) = across {
                        finger.mode = .pan(scroll: chosenId, horizontal: true)
                    } else if let (chosenId, _) = vert {
                        finger.mode = .pan(scroll: chosenId, horizontal: false)
                    } else {
                        finger.mode = .drag
                    }
                }
            }
        } else if let (vertical, motion) = finger.mode.unpressedPan,
                  hypot(dx, dy) > Slice2ScrollConstants.touchSlop {
            cancelTouchHold()
            let horizontal = abs(dx) > abs(dy)
            let across: (NodeId, Double)? = horizontal ? scrollNodeAt(finger.origin, horizontal: true).map { i in
                let node = flatNodes[i]
                return (node.nodeId, touchPanOrigin(node.path, horizontal: true))
            } : nil
            let down: (NodeId, Double)? = vertical.flatMap { id in
                nodePath(forId: id).map { (id, touchPanOrigin($0, horizontal: false)) }
            }
            if let motion, horizontal != motion.horizontal,
               let claimer = touchDragClaim(at: finger.origin, horizontal: horizontal,
                                            sameAxisScroll: horizontal ? across?.0 : vertical) {
                applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: motion.id, velocity: 0)), at: time)
                let claimed = claimPressDrag(nodeIndex: claimer, horizontal: horizontal, at: time, caught: finger)
                finger.mode = claimed ? .drag : .cancelled
            } else if let (chosen, _) = across ?? down {
                applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll,
                    .pan(horizontal: horizontal, across: across, vertical: down)), at: time)
                rememberTouchBounds()
                beginTouchKeyboardDismiss(origin: finger.origin, horizontal: horizontal,
                                          pan: chosen, downTime: finger.downTime)
                let alongX = across != nil
                finger.mode = .pan(scroll: chosen, horizontal: alongX)
                finger.panFromCatch = true
                if let motion, chosen == motion.id, horizontal == motion.horizontal, alongX == motion.horizontal {
                    finger.boost = motion
                }
            } else {
                applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: motion?.id ?? vertical, velocity: 0)), at: time)
                finger.panFromCatch = true
                finger.mode = .cancelled
            }
        } else if finger.mode == .menu, finger.holdSelectedText,
                  selectionState.coordinator.phase.selection != nil,
                  hypot(dx, dy) > Slice2ScrollConstants.touchSlop {
            finger.mode = .selectDrag
            beginHoldSelectionDrag(origin: finger.origin, at: time)
        }
        let along = finger.mode.horizontal ? dx : dy
        // A horizontal pan can be claimed after vertical pre-slop motion.
        // Restart the rolling fit from the previous point on the chosen axis.
        let previousAlong = finger.mode.horizontal
            ? finger.position.x - finger.origin.x : finger.position.y - finger.origin.y
        if horizontalBefore != finger.mode.horizontal {
            finger.velocity = .init(at: finger.at, pos: previousAlong)
        }
        finger.velocity.record(at: time, delta: along - previousAlong, pos: along)
        finger.position = pos
        if time >= finger.at { finger.at = time }
        slice2State.touchFinger = finger
        if linkBefore != pressedLink.flatMap({ activeLinkPress(on: $0.path) }) { redrawPressFeedback() }
        updateTouchKeyboardDismiss(y: pos.y, time: time)

        switch finger.mode {
        case .pan(let scrollId, _):
            applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .move(id: scrollId, d: along)), at: time)
        case .drag:
            pointerMove(to: pos, at: time)
        case .selectDrag:
            moveHoldSelectionDrag(to: pos, at: time)
        case .pending, .multiPending, .caught, .menu, .cancelled:
            break
        }
    }

    /// Convenience alias for touch end/cancel (`Runtime::touch_up`).
    public func touchUp(id: UInt64, at pos: Vec2, time: Double, cancelled: Bool = false) {
        if pointerTelemetry.touchEventId == nil {
            touch(id: id, phase: cancelled ? .cancelled : .ended, at: pos, time: time)
            return
        }
        guard let finger = slice2State.touchFinger, finger.id == id else { return }
        let previous = pointerTelemetry.touchEventId
        pointerTelemetry.touchEventId = id
        defer { pointerTelemetry.touchEventId = previous }
        cancelTouchHold()
        if !cancelled { updateTouchKeyboardDismiss(y: pos.y, time: time) }
        finishTouchKeyboardDismiss(cancelled: cancelled)
        slice2State.touchFinger = nil
        let isPan: Bool
        if case .pan = finger.mode { isPan = true } else { isPan = false }
        let release = isPan && !cancelled ? CoastOrigin.fingerRelease(finger.velocity.releaseVelocity(now: time)) : 0
        slice2State.touchCoastOrigin = .finger
        let velocity = finger.boost?.releaseVelocity(release, down: finger.downTime, lift: time) ?? release
        applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: finger.mode.scroll, velocity: velocity)), at: time)

        if case .caught = finger.mode {
            pointerLeave(at: time)
            return
        }
        if finger.mode == .selectDrag {
            endHoldSelectionDrag(at: pos, cancelled: cancelled, at: time)
            if cancelled { cancelBuiltInPointer(at: time) }
            else { pointerLeave(at: time) }
            return
        }
        if finger.panFromCatch || finger.mode == .menu || finger.mode == .cancelled {
            pointerLeave(at: time)
            return
        }
        if cancelled {
            cancelBuiltInPointer(at: time)
            return
        }
        if case .drag = finger.mode, pos != finger.position {
            pointerMove(to: pos, at: time)
        }
        if case .pending = finger.mode {
            // A caption tap belongs to the region under the initial contact,
            // even when small movements carry it into a neighboring region.
            let caption = pressedPath == nil && isBareTitlebarDragRegion(at: finger.origin)
            commitTouchTap(at: caption ? finger.origin : pos, time: time)
        }
        let releasePos = isPan ? finger.origin : pos
        if case .pending = finger.mode { flashDelayedTouchPress(at: releasePos) }
        pointerUp(at: releasePos, at: time)
        // Upstream leaves no hover under a lifted finger.
        pointerLeave(at: time)
    }

    func touchInMenu() -> Bool { slice2State.touchFinger?.mode == .menu }
    func touchInSelectDrag() -> Bool { slice2State.touchFinger?.mode == .selectDrag }

    /// Query this before delivering the matching release. Web activation
    /// must not interpret an intercepted touch as a content tap.
    var touchSuppressesActivation: Bool {
        switch sync2921.touchMultiPhase {
        case .draining, .postPinch: return true
        case .idle, .oneFinger, .twoFinger: break
        }
        guard let finger = slice2State.touchFinger else { return false }
        switch finger.mode {
        case .caught, .multiPending, .menu, .selectDrag: return true
        default: return finger.panFromCatch
        }
    }

    internal func fireTouchHold(at now: Double) {
        guard pendingTouches.isEmpty else { return }
        fireTouchPressDelay(at: now)
        guard let finger = slice2State.touchFinger, case .pending = finger.mode else { return }
        if longPress.timer.tick(at: now) { _ = commitTouchHold(at: now) }
    }

    @discardableResult
    internal func commitTouchHold(at now: Double) -> Bool {
        guard let finger = slice2State.touchFinger,
              case .pending(let scroll, _) = finger.mode else { return false }
        return withPointerTelemetry(longPress.downTelemetry ?? .touch(finger.id)) {
            let outcome = resolveTouchHold(at: finger.position, now: now)
            if outcome.secondary && secondaryTarget(at: finger.origin, fromTouch: true) == nil {
                slice2State.touchFinger?.mode = .pending(scroll: scroll, holdDue: .infinity)
                return false
            }
            slice2State.touchFinger?.mode = outcome.drag ? .drag : .menu
            applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: scroll, velocity: 0)), at: now)
            if outcome.secondary {
                slice2State.touchFinger?.holdSelectedText = false
                cancelPointerForTouchHold(at: now)
                secondaryDown(at: finger.origin, mouse: false, at: now)
                secondaryUp(at: finger.origin, at: now)
            }
            return true
        }
    }

    /// Cancels single-finger touch scroll/press capture when an edge drag or multi-touch gesture
    /// takes ownership, preserving `sync2921.activeTouches` and `sync2921.activeEdgeDrag`.
    internal func cancelSingleTouchForGestureTakeover(at now: Double) {
        finishTouchKeyboardDismiss(cancelled: true)
        if let finger = slice2State.touchFinger {
            slice2State.touchFinger = nil
            applyTouchEffects(TouchScrollMachine.step(&slice2State.touchScroll, .up(id: finger.mode.scroll, velocity: 0)), at: now)
        }
        cancelPointerForTouchHold(at: now)
    }

    /// Convenience alias for touch cancellation (`Runtime::touch_up(..., cancelled: true)`).
    public func touchCancel(id: UInt64, at pos: Vec2, time: Double) {
        touchUp(id: id, at: pos, time: time, cancelled: true)
    }

    internal func stepTouchScrollFrame(at now: Double, dt: Float, reposition: Bool = true) -> Bool {
        guard let active = slice2State.touchScroll,
              let path = nodePath(forId: active.id) else {
            if slice2State.touchScroll != nil && slice2State.touchFinger == nil {
                slice2State.touchScroll = nil
            }
            return false
        }
        guard let index = nodeByPath[path], !flatNodes[index].isHidden else { return false }
        let maxExt = preciseScrollMax(path: path)
        let overflow = active.horizontal ? maxExt.x : maxExt.y
        let effects = TouchScrollMachine.step(&slice2State.touchScroll, .tick(id: active.id, horizontal: active.horizontal, overflow: overflow, dt: dt))
        let stillMoving = applyTouchEffects(effects, at: now, reposition: reposition) ?? false
        return stillMoving
    }

    @discardableResult
    internal func applyTouchEffects(_ effects: Effects<TouchEffect>, at now: Double, reposition: Bool = true) -> Bool? {
        var active: Bool? = nil
        for effect in effects {
            switch effect {
            case .halt(let id):
                if let path = nodePath(forId: id) {
                    let nid = NodeId.hash("scroll:" + path)
                    let cur = scrollOffsets[path] ?? .zero
                    scrollGlidingPaths.remove(path)
                    cancelWheelGlides(for: path, vertical: true, horizontal: false)
                    scrollRequestsState.cancelGlide(viewport: path)
                    scrollStore.snap(nid, Props.SCROLL, to: cur)
                    updateScrollMode(forPath: path, event: .halt)
                }
            case .stopAcross(let id):
                if let path = nodePath(forId: id) {
                    slice2State.scrollHorizontalVelocities[path] = 0
                    cancelWheelGlides(for: path, vertical: false, horizontal: true)
                    let nid = NodeId.hash("scroll:" + path)
                    let cur = scrollOffsets[path] ?? .zero
                    scrollStore.snap(nid, Props.SCROLL, to: cur)
                }
            case .fling(let id, let horizontal, let velocity):
                guard let path = nodePath(forId: id),
                      let idx = nodeByPath[path], !flatNodes[idx].isHidden else { continue }
                let clampedV = velocity.clamped(to: -8000...8000)
                let logicalVelocity = horizontal && scrollFlow(at: idx) == .rtl ? clampedV : -clampedV
                if !allowsRubberBand(path: path, horizontal: horizontal) {
                    let axis = horizontal ? 0 : 1
                    let pos = preciseScrollOffset(path: path)[axis]
                    let maximum = preciseScrollMax(path: path)[axis]
                    if (pos <= 0 && logicalVelocity < 0) || (pos >= maximum && logicalVelocity > 0) {
                        if horizontal {
                            slice2State.scrollHorizontalVelocities[path] = 0
                            slice2State.touchOverscrollX[path] = nil
                        } else {
                            slice2State.touchOverscrollY[path] = nil
                            updateScrollMode(forPath: path, event: .halt)
                            if flatNodes[idx].el.layout.stickBottom, pos >= maximum - 0.5 {
                                if logicalVelocity < 0 && maximum <= 0.5 { detachAtShrinkingEnd(path) }
                                else { armAtScrollEnd(path) }
                            }
                        }
                        slice2State.touchScroll = nil
                        continue
                    }
                }
                if startScrollSnapFling(path: path, horizontal: horizontal, velocity: logicalVelocity,
                                        stopVelocity: slice2State.touchCoastOrigin.stopVelocity, at: now) {
                    slice2State.touchScroll = nil
                    continue
                }
                if horizontal {
                    let toward = scrollFlow(at: idx) == .rtl ? clampedV : -clampedV
                    slice2State.scrollHorizontalVelocities[path] = toward
                } else {
                    slice2State.scrollModes[path] = (slice2State.scrollModes[path] ?? .default).toMomentum(-clampedV)
                }
                if hasActiveRetainedLayers { requestLazyPoseArmForTouchCoast(id, path: path, horizontal: horizontal) }
            case .pan(let id, let origin, let horizontal, let d):
                guard let path = nodePath(forId: id),
                      let idx = nodeByPath[path], !flatNodes[idx].isHidden else { continue }
                let maxExt = preciseScrollMax(path: path)
                let maxAxis = horizontal ? maxExt.x : maxExt.y
                let toward = horizontal && scrollFlow(at: idx) == .rtl ? Double(d) : -Double(d)
                holdScrollSnap(path: path, horizontal: horizontal)
                let raw = origin + toward
                let elastic: Double
                if allowsRubberBand(path: path, horizontal: horizontal) {
                    elastic = TouchScrollMachine.rubberBand(raw, max: maxAxis)
                } else {
                    elastic = min(maxAxis, max(0, raw))
                    // Drop the excess finger travel so reversing moves
                    // immediately, even after a long push against the wall.
                    if abs(elastic - raw) > 1e-6 {
                        TouchScrollMachine.step(&slice2State.touchScroll,
                            .anchorShift(id: id, horizontal: horizontal, delta: elastic - raw))
                    }
                }
                var offset = preciseScrollOffset(path: path)
                let before = offset
                let previous = horizontal ? offset.x : offset.y
                if horizontal {
                    offset.x = elastic
                    slice2State.touchOverscrollX[path] = Float(elastic)
                } else {
                    offset.y = elastic
                    slice2State.touchOverscrollY[path] = Float(elastic)
                    updateScrollMode(forPath: path, event: .rest)
                    scrollRequestsState.cancelGlide(viewport: path)
                    scrollRequestsState.stepCancel()
                }
                updateScrollMode(forPath: path, event: .moved)
                storePreciseScrollOffset(offset, path: path)
                slice2State.touchBounds = (id, horizontal, maxAxis, elastic)
                scrollGlidingPaths.remove(path)
                directScrolledPaths.insert(path)
                if abs(previous - elastic) > 1e-6 {
                    scrollMovedSinceLastFrame = true
                    markScrollMovedByHand(path: path, at: now)
                }
                cancelPressedOnScrollIfNeeded(scrollNodeIndex: idx, at: now)
                if hasActiveRetainedLayers, touchPanViewport() == id,
                   routeTouchScrollToRetainedPose(id, path: path, index: idx, previous: before) {
                    retainedScrollDeferred = path
                } else {
                    if retainedScrollDeferred == path { retainedScrollDeferred = nil }
                    updateScrollPositionsWithoutClampingTouch(at: now)
                }
            case .hold(let id, let horizontal, let overflow):
                guard let path = nodePath(forId: id), let index = nodeByPath[path],
                      !flatNodes[index].isHidden else { continue }
                rebaseTouchHold(id: id, path: path, horizontal: horizontal, overflow: overflow)
                updateScrollMode(forPath: path, event: .hold)
                active = false
            case .coast(let id, let horizontal, let overflow, let dt):
                guard let path = nodePath(forId: id), let index = nodeByPath[path],
                      !flatNodes[index].isHidden else { continue }
                let maxAxis = max(0.0, overflow)
                var cur = preciseScrollOffset(path: path)
                var offset = horizontal ? cur.x : cur.y
                var v: Float = horizontal
                    ? (slice2State.scrollHorizontalVelocities[path] ?? 0)
                    : (slice2State.scrollModes[path]?.coast() ?? 0)
                let leavingBottom = !horizontal && v < 0 && maxAxis <= 0.5
                let edge = min(max(0.0, offset), maxAxis)
                let before = offset
                let wasMoving = abs(v) > 1 || offset != edge
                let elastic = allowsRubberBand(path: path, horizontal: horizontal)
                if trackpadStopsDead || (!elastic && offset != edge) {
                    // Reduced motion or a settling frame snaps to the edge and stops (93b148549).
                    offset = edge
                    v = 0
                } else if offset != edge {
                    (offset, v) = TouchScrollMachine.rebound(offset: offset, velocity: v, target: edge, dt: dt)
                    if abs(offset - edge) < 0.1 && abs(v) < 1.0 {
                        offset = edge
                        v = 0
                    }
                } else {
                    if dt > 0 { (offset, v) = Slice2ScrollConstants.coast(offset, velocity: v, dt: dt) }
                    if !elastic && (offset < 0 || offset > maxAxis) {
                        offset = min(maxAxis, max(0, offset))
                        v = 0
                    } else if offset >= 0, offset <= maxAxis, slice2State.touchCoastOrigin.stopped(v) {
                        v = 0
                    }
                }
                let moved = abs(offset - before) > 1e-6
                let source: ScrollSource
                if trackpadStopsDead {
                    source = moved ? .edgeReturn : .none
                } else if before != edge {
                    source = dt > 0 || moved ? .edgeReturn : .none
                } else {
                    source = moved ? .momentum : .none
                }
                updateScrollMode(forPath: path, event: .coast(moving: wasMoving, source: source))
                noteScrollSource(source, path: path)
                if moved {
                    // A stationary tail must let the hand hover deadline expire.
                    if dt > 0 { armHandScroll(path: path, at: now, fromFrame: true) }
                    if wasMoving { scrollMovedByHand.insert(path) }
                }
                let moving = abs(v) > 1.0 || offset < 0.0 || offset > maxAxis
                if horizontal {
                    slice2State.scrollHorizontalVelocities[path] = v
                    cur.x = offset
                    if moving { slice2State.touchOverscrollX[path] = Float(offset) } else { slice2State.touchOverscrollX.removeValue(forKey: path) }
                } else {
                    cur.y = offset
                    if moving {
                        slice2State.touchOverscrollY[path] = Float(offset)
                        slice2State.scrollModes[path] = (slice2State.scrollModes[path] ?? .default).toMomentum(v)
                    } else {
                        slice2State.touchOverscrollY.removeValue(forKey: path)
                        updateScrollMode(forPath: path, event: .halt)
                    }
                    if maxAxis - cur.y <= 2.0 && maxAxis > 0.5 {
                        wasPinnedToBottom.insert(path)
                    } else {
                        wasPinnedToBottom.remove(path)
                    }
                }
                storePreciseScrollOffset(cur, path: path)
                if moved { scrollMovedSinceLastFrame = true }
                if reposition { updateScrollPositionsWithoutClampingTouch(at: now) }
                _ = TouchScrollMachine.step(&slice2State.touchScroll, .settled(moving: moving))
                // `tracks.rs`: a stick-to-bottom viewport a coast left at its end follows it again.
                if !moving, !horizontal, slice2State.touchScroll == nil,
                   let idx = nodeByPath[path], flatNodes[idx].el.layout.stickBottom,
                   cur.y >= maxAxis - 0.5 {
                    if leavingBottom { detachAtShrinkingEnd(path) }
                    else { armAtScrollEnd(path) }
                }
                active = moving
            }
        }
        return active
    }

    /// Payload sources take priority over a node's ordinary drag handler.
    /// Decorations such as a preview alone do not make a drag source.
    internal func pressDragSource() -> (payload: Bool, atOnce: Bool, horizontal: Bool?, secondary: Bool)? {
        guard let path = pressedPath ?? activeDrag?.path, let i = nodeByPath[path], !isNodeDisabled(i) else { return nil }
        let el = flatNodes[i].el
        let payload = el.appDragSource?.payload != nil
        guard payload || claimDragsWithPrimary(i) else { return nil }
        return (payload, el.handlers.touchAtOnce, el._cold?.touchDragHorizontal, el.handlers.onSecondaryClick != nil)
    }

    internal func pressDragsElement() -> Bool {
        guard let source = pressDragSource() else { return false }
        return !source.payload || source.atOnce || source.horizontal != nil
    }

    internal func pressDragAxis() -> Bool? { pressDragSource()?.horizontal }

    private func pressSuppressesHold() -> Bool {
        guard let source = pressDragSource() else { return false }
        return source.atOnce || (!source.payload && !source.secondary)
    }

    private func updateScrollPositionsWithoutClampingTouch(at now: Double) {
        let savedX = slice2State.touchOverscrollX
        let savedY = slice2State.touchOverscrollY
        for (path, ox) in savedX {
            var c = scrollOffsets[path] ?? .zero
            c.x = ox
            scrollOffsets[path] = c
        }
        for (path, oy) in savedY {
            var c = scrollOffsets[path] ?? .zero
            c.y = oy
            scrollOffsets[path] = c
        }
        updateScrollPositions(at: now)
    }

    // MARK: - Highlight & Virtual Target Lookup

    internal func resolveTextHighlightRevealTarget(scope: String?, key: String) -> (nodeIndex: Int, rect: MotionRect)? {
        highlightTargetWithNode(selector: key) { index in
            guard !self.subtreeExiting(index) else { return false }
            guard let scope else { return true }
            var parent = self.flatNodes[index].parentIndex
            while let i = parent {
                let node = self.flatNodes[i]
                if selectsElementSelector(scope, path: node.path, key: node.key) { return true }
                parent = node.parentIndex
            }
            return false
        }
    }

    internal func resolveVirtualRowBounds(forKey key: String, scope: String?) -> (vIdx: Int, itemTop: Double, itemH: Double, itemLeft: Double, itemW: Double, cur: Vec2)? {
        guard let (index, row) = resolveVirtualRow(key: key, scope: scope) else { return nil }
        let node = flatNodes[index]
        guard let list = virtualLists[node.path], list.lastKeys.indices.contains(row),
              let viewport = nodeByPath[list.scrollPath],
              !flatNodes[viewport].el.layout.scrollAxes.isEmpty else { return nil }
        let estimate = node.el.effectiveVirtualEstimate
        let height = list.rowHeight(forKey: list.lastKeys[row], estimated: estimate)
        let vp = flatNodes[viewport]
        let c = scrollOffsets[vp.path] ?? .zero
        let prefix = list.computeOffsets(estimated: estimate).prefix
        let top = Double(list.top) + Double(list.padTop) + prefix.wide(row)
        let left = Double(node.targetRect.left - vp.targetRect.x) + Double(c.x)
        return (viewport, top, Double(height), left, Double(node.targetRect.width), c)
    }

    // MARK: - Horizontal Reveal (`runtime/scroll/x.rs::reveal_row_x`)

    internal func revealRowX(scope: String?, key: String) -> (path: String, nextX: Float)? {
        let target: (idx: Int, x: Float, w: Float)?
        if let tIdx = flatNodes.indices.first(where: { i in
            let node = flatNodes[i]
            return selectsElementSelector(key, path: node.path, key: node.key)
                && !subtreeExiting(i)
                && (node.parentIndex.map { Self.inScrollRevealScope(scope, path: flatNodes[$0].path) } ?? true)
        }) {
            target = (tIdx, flatNodes[tIdx].targetRect.x, flatNodes[tIdx].targetRect.width)
        } else if let hl = resolveTextHighlightRevealTarget(scope: scope, key: key), !subtreeExiting(hl.nodeIndex) {
            target = (hl.nodeIndex, hl.rect.x, hl.rect.width)
        } else {
            target = nil
        }
        guard let (tIdx, targetX, targetW) = target else { return virtualRevealRowX(scope: scope, key: key) }
        var curP = flatNodes[tIdx].parentIndex
        var foundVIdx: Int? = nil
        while let pi = curP {
            guard Self.inScrollRevealScope(scope, path: flatNodes[pi].path) else { return nil }
            if flatNodes[pi].el.layout.scrollAxes.contains(.horizontal) {
                foundVIdx = pi
                break
            }
            curP = flatNodes[pi].parentIndex
        }
        guard let vIdx = foundVIdx else { return nil }
        let view = flatNodes[vIdx]
        let path = view.path
        let maxX = Double(scrollMaxExtents[path]?.x ?? 0)
        let cur = scrollOffsets[path] ?? .zero
        let vpStart = scrollFlow(at: vIdx) == .rtl
            ? (view.targetRect.right - (targetX + targetW))
            : (targetX - view.targetRect.left)
        let startWithScroll = Double(vpStart) + Double(cur.x)
        let destX = ScrollEdgeMath.reveal(
            offset: Double(cur.x),
            top: startWithScroll,
            height: Double(targetW),
            viewport: Double(view.targetRect.width),
            margin: Double(view.el.scrollMarginPts)
        ).clamped(to: 0...maxX)
        guard abs(destX - Double(cur.x)) > 1e-4 else { return nil }
        let snapped = snapReveal(path: path, horizontal: true, raw: destX, start: startWithScroll,
                                 size: Double(targetW), viewport: Double(view.targetRect.width),
                                 margin: Double(view.el.scrollMarginPts), estimated: false)
        return (path, Float(snapped))
    }

    // MARK: - Tx Slice 2 Actions & Input Context (`el/tx.rs`)

    internal func populateTxSlice2Context(_ tx: inout Tx, at now: Double) {
        // These event fields already live on Tx. Keep the actions dictionary
        // unallocated for a plain live-only pointer or hover callback.
        tx.tracingEnabled = tx.tracingEnabled || slice2State.tracingEnabled
        tx.assistiveTechnologyActive = tx.assistiveTechnologyActive || slice2State.assistiveTechnologyActive
        tx.focusVisibleAtEvent = tx.focusVisibleAtEvent || focusVisible
        tx.byKeysAtEvent = tx.byKeysAtEvent || kitHooks.isDispatchingByKeys || slice2State.currentByKeys
        tx.keyRepeatValue = tx.keyRepeatValue || slice2State.currentKeyRepeat
        if let pk = tx.physicalKeyValue ?? slice2State.currentPhysicalKey {
            tx.physicalKeyValue = pk
        }
        if let kb = tx.keyBaseValue ?? slice2State.currentKeyBase {
            tx.keyBaseValue = kb
        }
        let arrival = InputTime.arrival()
        if arrival == nil && InputTime.isVirtualInput {
            tx.eventInputTime = nil
        } else {
            let resolvedTime = arrival ?? slice2State.currentInputTime ?? tx.eventInputTime ?? now
            tx.eventInputTime = resolvedTime
        }
        if slice2State.dragRepeatFiringNow {
            tx.runtimeActions["dragRepeat"] = true
        }
    }

    internal func processTxSlice2Actions(_ tx: inout Tx, at now: Double) {
        if tx.blurFocusRequested && tx.requestedFocusKey == nil {
            slice2State.pendingTxFocusVisible = nil
        } else if tx.requestedFocusKey != nil {
            // Visibility belongs to the resolved target. A missing or still
            // hidden target must not change the current owner's ring.
            slice2State.pendingTxFocusVisible = tx.requestedFocusVisible
        }
        if let focus = tx.runtimeActions[Tx.windowFocusSlot] as? (order: UInt64, key: String) {
            queueFocusWindow(focus)
        }
        if let shell = tx.shellRequest {
            slice2State.lastShellRequest = max(slice2State.lastShellRequest ?? shell, shell)
        }
        if tx.toggleMaximizedRequested || tx.isToggleMaximizedRequested {
            slice2State.toggleMaximizedRequested.toggle()
        }
        if tx.toggleFullScreenRequested || tx.isToggleFullScreenRequested {
            slice2State.toggleFullScreenRequested = true
        } else if tx.setFullScreenRequest != nil {
            slice2State.toggleFullScreenRequested = false
        }
        slice2State.announcements.append(contentsOf: tx.announcementRequests)
        if let ff = tx.fontFamiliesRequest {
            slice2State.customFontFamilies = ff
        }
        if !tx.traceEvents.isEmpty {
            slice2State.traceEvents.append(contentsOf: tx.traceEvents)
        }
        if !tx.traceChannels.isEmpty {
            slice2State.traceChannels.append(contentsOf: tx.traceChannels.map { ($0.name, $0.kind.rawValue, $0.value) })
        }
        if !tx.traceEventsRecorded.isEmpty {
            slice2State.traceEvents.append(contentsOf: tx.traceEventsRecorded)
        }
        if !tx.traceChannelsRecorded.isEmpty {
            slice2State.traceChannels.append(contentsOf: tx.traceChannelsRecorded)
        }
    }

    // MARK: - Private Utilities

    private func scrollNodeAt(_ pos: Vec2, horizontal: Bool) -> Int? {
        scrollContainerAt(at: pos, axis: horizontal ? .horizontal : .vertical).flatMap { nodeByPath[$0] }
    }

    private func nodePath(forId id: NodeId) -> String? {
        nodeIndexById[id].map { flatNodes[$0].path }
    }

    func scrollFlow(at nodeIndex: Int) -> ScrollAxisHelper.Flow {
        flatNodes[nodeIndex].flow == .rtl ? .rtl : .ltr
    }

    private func currentClockForScrollInput() -> Double {
        slice2State.currentInputTime ?? currentTime
    }

    internal struct ReorderedRowSlide {
        var id: NodeId
        var jump: Float
        var targetOffset: Vec2
        var spring: Spring
        var prevOff: Vec2
        var prevVel: Vec2?
    }

    internal func prepareGrowthRowReorderSlides(
        specs: inout [NodeSpec],
        colorSpring: Spring?,
        nodes: [FlatNode],
        instant: Bool,
        lands: Bool,
        relayout: Bool,
        commitCut: Bool,
        concealing: Bool,
        ancestorInstants: [Bool],
        naturalTargets: [NodeId: MotionRect],
        previous: [FlatNode],
        previousByID: [NodeId: Int]
    ) -> [ReorderedRowSlide] {
        slice2State.liveTailExitParents.removeAll(keepingCapacity: true)
        guard specs.count == nodes.count else { return [] }
        let resized = slice2State.growthReorderViewport.map { $0 != viewport } ?? false
        slice2State.growthReorderViewport = viewport
        let canMove = !lands && !relayout && !commitCut && !reducedMotion && !concealing
        if !slice2State.activeReorderSlides.isEmpty {
            var retained: Set<NodeId> = []
            if canMove && !resized {
                for i in nodes.indices where slice2State.activeReorderSlides.contains(nodes[i].nodeId) {
                    let id = nodes[i].nodeId
                    guard !ancestorInstants[i], !nodes[i].el.hasInstantChanges, scene.store.isAnimating(id, Props.OFFSET),
                          scene.store.target(id, Props.OFFSET) == specs[i].offset else { continue }
                    // The row is still sliding to this same authored offset. Preserve its
                    // driver and velocity through an unrelated view commit, such as a press.
                    if specs[i].offsetAnim == nil { specs[i].offsetAnim = .instant }
                    retained.insert(id)
                }
            }
            slice2State.activeReorderSlides = retained
        }
        var seenStacks: Set<NodeId> = []
        var slides: [ReorderedRowSlide] = []
        let rowHeight: (FlatNode) -> Float? = { node in
            let gKey = node.el.foldGlideSpec != nil ? "fold:\(node.path)" : "growth:\(node.path)"
            if let gh = self.growthRows[gKey]?.track.h {
                return gh
            }
            if !node.el.hasLiveRectBinding, let sh = self.scene.get(node.nodeId, Props.FRAME)?.height {
                return sh
            }
            return node.targetRect.height
        }

        // Most nodes are descendants of rows, not rows themselves. Index each
        // stack once, avoiding a mutating dictionary lookup for every descendant.
        let stacks = layoutObservers.growthStacks
        var children = [[Int]](repeating: [], count: stacks.count)
        if !stacks.isEmpty {
            var groupByParent: [Int: Int] = [:]
            groupByParent.reserveCapacity(stacks.count)
            for (group, parent) in stacks.enumerated() { groupByParent[parent] = group }
            for i in nodes.indices {
                guard let p = nodes[i].parentIndex, let group = groupByParent[p] else { continue }
                let k = nodes[i].element.withValuePointer { $0.pointee.keyId }
                if k != "__v_top_spacer" && k != "__v_bot_spacer" { children[group].append(i) }
            }
        }

        for (group, sIdx) in stacks.enumerated() {
            let stackNode = nodes[sIdx]
            let stackId = stackNode.nodeId
            seenStacks.insert(stackId)

            let childIndices = children[group]
            let newOrder = childIndices.map { nodes[$0].nodeId }
            let oldOrder = slice2State.growthStackOrders[stackId]
            slice2State.growthStackOrders[stackId] = newOrder

            let window = slice2State.liveTailWindows[stackNode.path]
            let animates = canMove && (!instant || window != nil)
            var reorder = slice2State.growthRowReorder[stackId] ?? VirtualRowReorder()
            var nodeByChildId: [NodeId: FlatNode] = [:]
            for cIdx in childIndices {
                nodeByChildId[nodes[cIdx].nodeId] = nodes[cIdx]
            }
            reorder.measure(
                animates: animates && oldOrder != nil,
                old: oldOrder ?? [],
                new: newOrder,
                gap: virtualGapY(stackNode.el.layout),
                height: { nid in
                    if let fn = nodeByChildId[nid] {
                        return rowHeight(fn)
                    }
                    return self.scene.get(nid, Props.FRAME)?.height
                }
            )
            slice2State.growthRowReorder[stackId] = reorder
            let reader = virtualLists[stackNode.path] != nil && stackNode.enclosingVScrollIndex.map { index in
                let path = nodes[index].path
                return !wasPinnedToBottom.contains(path) && !scrollRequestsState.keeps.contains { $0.viewport == path }
            } == true
            let instantStack = stackNode.el.hasInstantChanges || ancestorInstants[sIdx]
            updateJoinedRowSeams(stack: stackNode, nodes: nodes, rows: childIndices, oldOrder: oldOrder ?? [],
                                 reorder: reorder, naturalTargets: naturalTargets,
                                 reset: !canMove || resized || reader || instantStack)
            guard animates else { continue }
            if let window, let oldOrder, oldOrder != newOrder || window.ink {
                if window.ink, growthStacks[stackNode.path]?.closing.isEmpty == false {
                    slice2State.liveTailExitParents.insert(stackId)
                    if !stackNode.el.hasChildExitOverride {
                        let authored = Set(lastCommittedSpecs.lazy.filter { $0.transition != nil }.map(\.id))
                        for id in oldOrder where nodeByChildId[id] == nil && !scene.isExiting(id) && !authored.contains(id) {
                            scene.setTransition(id, .opacity)
                        }
                    }
                }
                slides += carryLiveTailInk(window: window, colorSpring: colorSpring, rows: childIndices,
                                           previous: oldOrder, reorder: reorder, nodes: nodes, specs: &specs)
            }

            let (vpTop, vpBottom): (Float, Float) = {
                if let encIdx = !stackNode.el.layout.scrollAxes.isEmpty ? sIdx : stackNode.enclosingVScrollIndex {
                    let r = nodes[encIdx].targetRect
                    return (max(0, r.top), min(viewport.y, r.bottom))
                }
                return (0, viewport.y)
            }()

            if window == nil, let oldOrder, !oldOrder.isEmpty, !resized, !instantStack,
               stackNode.el.layoutAnim == nil {
                appendContentSlides(rows: childIndices, nodes: nodes, specs: specs, instants: ancestorInstants,
                                    previous: previous, previousByID: previousByID,
                                    viewportTop: vpTop, viewportBottom: vpBottom, into: &slides)
            }
            for cIdx in childIndices {
                let node = nodes[cIdx]
                let cid = node.nodeId
                if let window, let key = node.key, !window.visibleKeys.contains(key) || !window.drawnKeys.contains(key) { continue }
                let rawJump = reorder.jump(for: cid)
                guard abs(rawJump) > 1.0 / 64.0 else { continue }
                if activeFlightIds.contains(cid) || launchedFlightIds.contains(cid) { continue }
                if node.el.hasInstantChanges || !node.el.liveBindings.isEmpty || node.el.loopingSpec != nil { continue }

                if let la = specs[cIdx].layoutAnim {
                    specs[cIdx].layoutAnim = LayoutAnim(x: la.x, y: .instant, travel: la.travel)
                }

                let h = rowHeight(node) ?? node.targetRect.height
                let newTop = node.targetRect.top
                let oldTop = presentedRectByPath[node.path]?.top ?? (newTop + rawJump)
                let oldVisible = (oldTop + h) > vpTop && oldTop < vpBottom
                let newVisible = (newTop + h) > vpTop && newTop < vpBottom
                if !oldVisible && !newVisible {
                    continue
                }
                var jump = rawJump
                if oldTop > vpBottom && newTop < vpBottom {
                    jump = min(rawJump, vpBottom - newTop)
                } else if (oldTop + h) < vpTop && (newTop + h) > vpTop {
                    jump = max(rawJump, (vpTop - h) - newTop)
                }
                guard abs(jump) > 1.0 / 64.0 else { continue }

                let prevOff = scene.get(cid, Props.OFFSET) ?? .zero
                let prevVel = scene.store.velocity(cid, Props.OFFSET)
                let curve = node.el.layoutAnim?.y.curve ?? node.el.layoutAnim?.x.curve ?? Curve.from(MotionTokens.SETTLE)
                let spring: Spring
                if case .spring(let s) = curve {
                    spring = s
                } else {
                    spring = MotionTokens.SETTLE
                }
                slides.append(ReorderedRowSlide(
                    id: cid,
                    jump: jump,
                    targetOffset: specs[cIdx].offset,
                    spring: spring,
                    prevOff: prevOff,
                    prevVel: prevVel
                ))
            }
        }

        slice2State.growthStackOrders = slice2State.growthStackOrders.filter { seenStacks.contains($0.key) }
        slice2State.growthRowReorder = slice2State.growthRowReorder.filter { seenStacks.contains($0.key) }
        if !slice2State.liveContentSlides.slides.isEmpty {
            if lands || commitCut || reducedMotion {
                slice2State.liveContentSlides = ContentSlides()
            } else {
                slice2State.liveContentSlides.keep(rows: slice2State.growthStackOrders.values.flatMap { $0 })
            }
        }
        return slides
    }

    /// A padding change moves the first child and its siblings together.
    /// A later sibling displaced by a change to a preceding child's size
    /// stays in its new layout instead, revealed by the row's growth.
    private func appendContentSlides(
        rows: [Int], nodes: [FlatNode], specs: [NodeSpec], instants: [Bool],
        previous: [FlatNode], previousByID: [NodeId: Int],
        viewportTop: Float, viewportBottom: Float, into slides: inout [ReorderedRowSlide]
    ) {
        var shifts: [Int: Float] = [:]
        for index in rows {
            let row = nodes[index]
            guard index + 1 < nodes.count, nodes[index + 1].parentIndex == index,
                  !row.isHidden, !instants[index], !row.el.hasInstantChanges, row.el.layoutAnim == nil,
                  row.el.growthSpec == nil, row.el.virtualEstimate == nil, scene.hasNode(row.nodeId) else { continue }
            let was = presentedRectByPath[row.path] ?? row.targetRect
            guard (was.bottom > viewportTop && was.top < viewportBottom) ||
                  (row.targetRect.bottom > viewportTop && row.targetRect.top < viewportBottom) else { continue }
            let growth = growthRows[(row.el.foldGlideSpec == nil ? "growth:" : "fold:") + row.path]
            shifts.removeAll(keepingCapacity: true)
            var skipParent = Int.max
            for child in (index + 1)..<nodes.count {
                let node = nodes[child]
                guard let parent = node.parentIndex, parent >= index else { break }
                if parent >= skipParent { continue }
                skipParent = Int.max
                let el = node.el
                if node.isHidden || instants[child] || el.hasInstantChanges || el.layoutAnim != nil ||
                    el.growthSpec != nil || el.virtualEstimate != nil {
                    // A nested stack handles its own rows. Explicit horizontal
                    // animation also owns all the layout below its root.
                    skipParent = child
                    continue
                }
                // Swift can already apply the row's direct inset in the
                // growth layout pass. Never apply that same movement twice.
                if parent == index && growth?.contentSlide != nil { continue }
                guard !el.hasLiveRectBinding, el._cold?.rideBottomMinTop == nil,
                      !activeFlightIds.contains(node.nodeId), !launchedFlightIds.contains(node.nodeId),
                      scene.hasNode(node.nodeId) else { continue }
                if child == parent + 1, let old = previousByID[node.nodeId],
                   previous[old].localRect.y != node.localRect.y,
                   let prior = scene.get(node.nodeId, Props.FRAME) {
                    // The direct growth translation can be present in the
                    // sampled frame on its last tick. Only begin a slide
                    // when the authored local layout actually changed.
                    let dy = prior.y - node.localRect.y
                    if abs(dy) > 1.0 / 64.0 { shifts[parent] = dy }
                }
                guard let shift = shifts[parent] else { continue }
                let remainder = growth.map {
                    slice2State.liveContentSlides.follow(node: node.nodeId, row: row.nodeId, growth: $0.track, dy: shift)
                } ?? shift
                guard abs(remainder) > 1.0 / 64.0, el.loopingSpec == nil,
                      !el.liveBindings.contains(where: { $0.target == .offset }) else { continue }
                slides.append(ReorderedRowSlide(
                    id: node.nodeId, jump: remainder, targetOffset: specs[child].offset,
                    spring: specs[child].styleSpring ?? growth?.spring ?? MotionTokens.DEFAULT,
                    prevOff: scene.get(node.nodeId, Props.OFFSET) ?? .zero,
                    prevVel: scene.store.velocity(node.nodeId, Props.OFFSET)
                ))
            }
        }
    }

    internal func commitGrowthRowReorderSlides(_ slides: [ReorderedRowSlide], at scaledNow: Double) {
        guard !slides.isEmpty else { return }
        for s in slides {
            slice2State.activeReorderSlides.insert(s.id)
            scene.set(s.id, Props.OFFSET, Vec2(s.prevOff.x, s.prevOff.y + s.jump))
            let anim = Anim<Vec2>(curve: Curve.from(s.spring))
            if let v = s.prevVel, (abs(v.x) > 1e-4 || abs(v.y) > 1e-4) {
                scene.store.animateWithVelocity(s.id, Props.OFFSET, to: s.targetOffset, velocity: v, anim: anim)
            } else {
                scene.animate(s.id, Props.OFFSET, to: s.targetOffset, anim: anim)
            }
        }
    }
}

extension El {
    /// Sets horizontal scroll flow direction (`ltr` or `rtl`) (`El::flow` / `types.rs::AxisScroll`).
    public func flow(_ direction: ScrollAxisHelper.Flow) -> Self {
        dir(direction == .rtl ? .rtl : .ltr)
    }
}
