import Rune

/// One set of springs per navigation surface. Window-local storage keeps a
/// matching key in another runtime from interrupting a gesture in this one.
final class NavigationSlide: KitGestureSlot {
    let top = Live<Vec2>(.zero)
    let underlay = Live<Vec2>(.zero)
    let opacity = Live<Float>(0)
    var width: Float = 0
    var dragging = false
    var lastAttempt: AttemptToken?
    var unmanaged: NavigationStackState<Bool>?

    var lastFocusGeneration: UInt64?
    var focusReturns: [String?] = []
    var pendingReturn: (generation: UInt64, key: String)?
    var pendingRing: Bool?

    func snapRest() {
        top.snap(.zero)
        underlay.snap(.zero)
        opacity.snap(0)
    }

    func snap(_ offsets: NavigationOffsets) {
        top.snap(Vec2(offsets.topX, 0))
        underlay.snap(Vec2(offsets.underlayX, 0))
        opacity.snap(offsets.scrimOpacity)
    }

    func animate(
        to offsets: NavigationOffsets, velocity: Float = 0, withVelocity: Bool = false
    ) {
        let target = Vec2(offsets.topX, 0)
        if withVelocity || abs(velocity) > 0.01 {
            top.setWithVelocity(target, velocity: Vec2(velocity, 0))
        } else {
            top.set(target)
        }
        underlay.set(Vec2(offsets.underlayX, 0))
        opacity.set(offsets.scrimOpacity)
    }

    func sync<ID>(_ state: NavigationStackState<ID>, rtl: Bool, reduced: Bool) {
        let sign: Float = rtl ? -1 : 1
        let cfg = state.swipeConfig
        if reduced && !state.phase.isIdle && !state.isSwiping {
            lastAttempt = nil
            snapRest()
            return
        }
        switch state.phase {
        case .idle:
            lastAttempt = nil
            if !dragging { snapRest() }
        case let .swiping(_, dragWidth, progress, _, _, _, _):
            lastAttempt = nil
            if !dragging {
                snap(pageOffsets(progress: progress, width: width > 0 ? width : dragWidth, config: cfg, rtl: rtl))
            }
        case let .pushing(_, attempt, _) where lastAttempt != attempt:
            lastAttempt = attempt
            guard !reduced, width > 0 else { snapRest(); return }
            let rest = pageOffsets(progress: 0, width: width, config: cfg, rtl: rtl)
            top.snap(.zero)
            underlay.set(Vec2(rest.underlayX, 0))
            opacity.set(rest.scrimOpacity)
        case let .popping(_, _, velocity, attempt, _) where lastAttempt != attempt:
            lastAttempt = attempt
            guard !reduced, width > 0 else { snapRest(); return }
            animate(to: pageOffsets(progress: 1, width: width, config: cfg, rtl: rtl), velocity: sign * velocity)
        case let .cancellingSwipe(_, velocity, attempt, _) where lastAttempt != attempt:
            lastAttempt = attempt
            guard !reduced, width > 0 else { snapRest(); return }
            animate(to: pageOffsets(progress: 0, width: width, config: cfg, rtl: rtl), velocity: sign * velocity)
        default: break
        }
    }

    func resolveWidth(_ drag: Drag) -> Float {
        // A pointer strip can be only a few points wide. Measure its travel
        // against the entire viewport just like an edge touch on the root.
        if drag.edge != nil || width <= 0, drag.size.x.isFinite, drag.size.x > 0 { width = drag.size.x }
        return max(width, 1)
    }

    static func travel(_ drag: Drag, rtl: Bool) -> Float {
        let sign: Float
        switch drag.edge {
        case .right: sign = -1
        case .left: sign = 1
        default: sign = rtl ? -1 : 1
        }
        let raw = sign * drag.delta.x
        return raw.isFinite ? max(0, raw) : 0
    }
}

struct NavigationActions<State, ID> {
    typealias Lens = Headless.Lens<NavigationStackState<ID>>
    typealias HandleDrag = (inout State, inout Drag, inout Tx) -> Void

    var lens: Lens?
    var onPop: ((inout State, ID, inout Tx) -> Void)?
    var onBack: TxHandler?

    func back(_ slot: NavigationSlide, rtl: Bool, reduced: Bool) -> TxHandler? {
        guard let lens else { return onBack }
        return TxHandler { (state: inout State, tx: inout Tx) in
            let removed = lens.update(&state) { stack -> ID? in
                guard stack.canPop else { return nil }
                if reduced, !stack.reducedMotion { stack.setReducedMotion(true) }
                let popped = Self.popAndSchedule(stack.popAt(tx.clock), slot, &tx)
                slot.dragging = false
                slot.lastAttempt = stack.due?.attempt
                if reduced || stack.reducedMotion || slot.width <= 0 || stack.phase.isIdle {
                    slot.snapRest()
                } else {
                    slot.animate(to: pageOffsets(progress: 1, width: slot.width, config: stack.swipeConfig, rtl: rtl))
                }
                return popped
            }
            if let removed { onPop?(&state, removed, &tx) }
        }
    }

    private static func popAndSchedule(
        _ effects: Effects<NavigationEffect<ID>>, _ slot: NavigationSlide, _ tx: inout Tx
    ) -> ID? {
        var popped: ID?
        for effect in effects {
            switch effect {
            case let .popped(id): popped = id
            case let .wakeAt(_, due): tx.wakeAt(due)
            case .focusTop: slot.pendingRing = tx.byKeys || tx.isFocusVisible
            default: break
            }
        }
        return popped
    }

    func dragHandler(
        _ slot: NavigationSlide, rtl: Bool, reduced: Bool, config: NavigationSwipeConfig
    ) -> HandleDrag? {
        guard let lens else {
            guard let onBack else { return nil }
            return Self.unmanagedDrag(slot, rtl: rtl, config: config, onBack: onBack)
        }
        return { state, drag, tx in
            let rtl = rtl || drag.direction == .rtl
            let sign: Float = rtl ? -1 : 1
            let width = slot.resolveWidth(drag)
            let offset = NavigationSlide.travel(drag, rtl: rtl)
            let now = tx.clock
            let popped = lens.update(&state) { stack -> ID? in
                let cfg = stack.swipeConfig
                switch drag.phase {
                case .down:
                    guard stack.canPop else { tx.liveOnly(); return nil }
                    if reduced, !stack.reducedMotion { stack.setReducedMotion(true) }
                    stack.beginSwipe(width: width, now: now)
                    slot.dragging = true
                    slot.lastAttempt = nil
                    slot.snap(pageOffsets(progress: 0, width: width, config: cfg, rtl: rtl))
                case .move:
                    guard stack.isSwiping else { tx.liveOnly(); return nil }
                    stack.updateSwipe(offset: offset, width: width, now: now)
                    slot.snap(pageOffsets(progress: stack.swipeProgress, width: width, config: cfg, rtl: rtl))
                    tx.liveOnly()
                case .up:
                    slot.dragging = false
                    guard stack.isSwiping else { tx.liveOnly(); return nil }
                    if !drag.isCancelled { stack.updateSwipe(offset: offset, width: width, now: now) }
                    let effects = stack.endSwipe(cancelled: drag.isCancelled, now: now)
                    slot.lastAttempt = stack.due?.attempt
                    if reduced || stack.reducedMotion || stack.phase.isIdle {
                        slot.snapRest()
                    } else {
                        for effect in effects {
                            switch effect {
                            case let .swipeCommitted(_, velocity):
                                slot.animate(to: pageOffsets(progress: 1, width: width, config: cfg, rtl: rtl),
                                             velocity: sign * velocity, withVelocity: true)
                            case let .swipeCancelled(_, velocity):
                                slot.animate(to: pageOffsets(progress: 0, width: width, config: cfg, rtl: rtl),
                                             velocity: sign * velocity, withVelocity: true)
                            default: break
                            }
                        }
                    }
                    return Self.popAndSchedule(effects, slot, &tx)
                }
                return nil
            }
            if let popped { onPop?(&state, popped, &tx) }
        }
    }

    private static func unmanagedDrag(
        _ slot: NavigationSlide, rtl: Bool, config: NavigationSwipeConfig, onBack: TxHandler
    ) -> HandleDrag {
        { state, drag, tx in
            let rtl = rtl || drag.direction == .rtl
            let width = slot.resolveWidth(drag)
            let offset = NavigationSlide.travel(drag, rtl: rtl)
            let now = tx.clock
            switch drag.phase {
            case .down:
                // Keep velocity, timeout and reversal logic identical even when
                // the application owns the actual stack mutation.
                var gesture = NavigationStackState(false).withSwipeConfig(config).withReducedMotion(true)
                gesture.push(true)
                gesture.beginSwipe(width: width, now: now)
                slot.unmanaged = gesture
                slot.dragging = true
                slot.snap(pageOffsets(progress: 0, width: width, config: config, rtl: rtl))
            case .move:
                if slot.unmanaged != nil {
                    slot.unmanaged?.updateSwipe(offset: offset, width: width, now: now)
                    slot.snap(pageOffsets(progress: slot.unmanaged?.swipeProgress ?? 0,
                                          width: width, config: config, rtl: rtl))
                }
            case .up:
                slot.dragging = false
                guard var gesture = slot.unmanaged else { tx.liveOnly(); return }
                slot.unmanaged = nil
                if !drag.isCancelled { gesture.updateSwipe(offset: offset, width: width, now: now) }
                gesture.endSwipe(cancelled: drag.isCancelled, now: now)
                slot.snapRest()
                if !gesture.canPop {
                    slot.pendingRing = tx.byKeys || tx.isFocusVisible
                    onBack.call(&state, &tx)
                    return
                }
            }
            tx.liveOnly()
        }
    }
}
