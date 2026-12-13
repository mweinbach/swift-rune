import Rune

/// Distances are in points and velocities in points per second along the back direction.
public struct NavigationSwipeConfig: Equatable, Sendable {
    public static let defaultEdgeWidth: Float = 24
    public static let defaultCommitProgress: Float = 0.35
    public static let defaultCommitVelocity: Float = 300
    public static let defaultMinFlickProgress: Float = 0.05
    public static let defaultUnderlayParallax: Float = 0.30
    public static let defaultMaxScrimOpacity: Float = 0.14
    public static let defaultTransitionSeconds: Double = 0.35

    public var edgeWidth: Float
    public var commitProgress: Float
    public var commitVelocity: Float
    public var minFlickProgress: Float
    public var underlayParallax: Float
    public var maxScrimOpacity: Float

    public init(
        edgeWidth: Float = Self.defaultEdgeWidth, commitProgress: Float = Self.defaultCommitProgress,
        commitVelocity: Float = Self.defaultCommitVelocity, minFlickProgress: Float = Self.defaultMinFlickProgress,
        underlayParallax: Float = Self.defaultUnderlayParallax, maxScrimOpacity: Float = Self.defaultMaxScrimOpacity
    ) {
        self.edgeWidth = edgeWidth
        self.commitProgress = commitProgress
        self.commitVelocity = commitVelocity
        self.minFlickProgress = minFlickProgress
        self.underlayParallax = underlayParallax
        self.maxScrimOpacity = maxScrimOpacity
    }

    public func edgeWidth(_ points: Float) -> Self {
        var copy = self
        copy.edgeWidth = points.isFinite ? max(0, points) : 0
        return copy
    }

    public func commitProgress(_ fraction: Float) -> Self {
        var copy = self
        copy.commitProgress = unit(fraction, Self.defaultCommitProgress)
        return copy
    }

    public func commitVelocity(_ velocity: Float) -> Self {
        var copy = self
        copy.commitVelocity = velocity.isFinite ? max(0, velocity) : Self.defaultCommitVelocity
        return copy
    }

    public func minFlickProgress(_ fraction: Float) -> Self {
        var copy = self
        copy.minFlickProgress = unit(fraction, Self.defaultMinFlickProgress)
        return copy
    }

    public func underlayParallax(_ fraction: Float) -> Self {
        var copy = self
        copy.underlayParallax = unit(fraction, Self.defaultUnderlayParallax)
        return copy
    }

    public func maxScrimOpacity(_ fraction: Float) -> Self {
        var copy = self
        copy.maxScrimOpacity = unit(fraction, Self.defaultMaxScrimOpacity)
        return copy
    }

    public func sanitized() -> Self {
        edgeWidth(edgeWidth.isFinite ? edgeWidth : Self.defaultEdgeWidth)
            .commitProgress(commitProgress).commitVelocity(commitVelocity).minFlickProgress(minFlickProgress)
            .underlayParallax(underlayParallax).maxScrimOpacity(maxScrimOpacity)
    }

    public func shouldCommit(progress: Float, velocity: Float) -> Bool {
        let cfg = sanitized()
        let p = unit(progress, 0)
        let v = velocity.isFinite ? velocity : 0
        if cfg.commitVelocity > 0, v <= -cfg.commitVelocity { return false }
        return p >= cfg.commitProgress ||
            (cfg.commitVelocity > 0 && p >= cfg.minFlickProgress && v >= cfg.commitVelocity)
    }
}

private func unit(_ value: Float, _ fallback: Float) -> Float {
    value.isFinite ? max(0, min(1, value)) : fallback
}

public enum NavigationDirection: Hashable, Sendable { case push, pop, replace }

public struct NavigationOffsets: Equatable, Sendable {
    public var topX: Float
    public var underlayX: Float
    public var scrimOpacity: Float

    public init(topX: Float, underlayX: Float, scrimOpacity: Float) {
        self.topX = topX
        self.underlayX = underlayX
        self.scrimOpacity = scrimOpacity
    }
}

/// A progress of one fully reveals the underlay. The scrim never changes handedness.
public func pageOffsets(
    progress: Float, width: Float, config: NavigationSwipeConfig = .init(), rtl: Bool = false
) -> NavigationOffsets {
    let cfg = config.sanitized()
    let p = unit(progress, 0)
    let w = width.isFinite && width > 0 ? width : 0
    let sign: Float = rtl ? -1 : 1
    return .init(
        topX: sign * w * p + 0,
        underlayX: -sign * w * cfg.underlayParallax * (1 - p) + 0,
        scrimOpacity: cfg.maxScrimOpacity * (1 - p) + 0
    )
}

public enum NavigationKeyAction: Hashable, Sendable { case back }

public func decodeNavigationKey(_ event: KeyEvent) -> NavigationKeyAction? {
    let m = event.mods
    if m.shift || m.cmd || m.alt || m.ctrl || m.logo { return nil }
    return event.key == .browserBack ? .back : nil
}

public enum NavigationPhase<ID> {
    case idle
    case pushing(from: ID, attempt: AttemptToken, due: Double)
    case popping(removed: ID, startProgress: Float, velocity: Float, attempt: AttemptToken, due: Double)
    case swiping(
        offset: Float, width: Float, progress: Float, velocity: Float,
        lastMoveTime: Double, lastTime: Double, hasVelocity: Bool
    )
    case cancellingSwipe(fromProgress: Float, velocity: Float, attempt: AttemptToken, due: Double)

    public var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }

    public var isSwiping: Bool {
        if case .swiping = self { return true }
        return false
    }

    public var due: (attempt: AttemptToken, due: Double)? {
        switch self {
        case let .pushing(_, attempt, due), let .popping(_, _, _, attempt, due),
            let .cancellingSwipe(_, _, attempt, due):
            (attempt, due)
        case .idle, .swiping: nil
        }
    }
}

public enum NavigationEvent<ID> {
    case push(id: ID, now: Double)
    case pop(now: Double)
    case popToRoot(now: Double)
    case popTo(target: ID, now: Double)
    case replace(id: ID)
    case swipeStart(width: Float, now: Double)
    case swipeMove(offset: Float, width: Float, now: Double)
    case swipeEnd(velocity: Float?, cancelled: Bool, now: Double)
    case transitionFinished(attempt: AttemptToken)
    case setReducedMotion(Bool)
}

public enum NavigationEffect<ID> {
    case pushed(ID)
    case popped(ID)
    case replaced(from: ID, to: ID)
    case swipeLiveChanged(offset: Float, progress: Float)
    case swipeCommitted(progress: Float, velocity: Float)
    case swipeCancelled(fromProgress: Float, velocity: Float)
    case wakeAt(attempt: AttemptToken, due: Double)
    case focusTop
}

extension NavigationPhase: Equatable where ID: Equatable {}
extension NavigationPhase: Sendable where ID: Sendable {}
extension NavigationEvent: Equatable where ID: Equatable {}
extension NavigationEvent: Sendable where ID: Sendable {}
extension NavigationEffect: Equatable where ID: Equatable {}
extension NavigationEffect: Sendable where ID: Sendable {}

private func navigationTime(_ time: Double) -> Double { time.isFinite ? time : 0 }

/// A nonempty stack whose logical top changes immediately. The outgoing page is
/// available in the popping phase until a matching completion or poll retires it.
public struct NavigationStackState<ID> {
    public typealias Changes = Effects<NavigationEffect<ID>>
    public private(set) var entries: [ID]
    public private(set) var phase: NavigationPhase<ID> = .idle
    public private(set) var lastDirection: NavigationDirection?
    /// Changes only when a page is pushed, replaced, or committed as the result of a pop.
    public private(set) var focusGeneration: UInt64 = 0
    public private(set) var swipeConfig = NavigationSwipeConfig()
    public private(set) var transitionDuration = NavigationSwipeConfig.defaultTransitionSeconds
    public private(set) var reducedMotion = false
    private var sequence = Seq()

    public init(_ root: ID) { entries = [root] }
    public init(root: ID) { self.init(root) }
    public init?(entries: [ID]) {
        guard !entries.isEmpty else { return nil }
        self.entries = entries
    }
    public static func withEntries(_ entries: [ID]) -> Self? { .init(entries: entries) }

    public func withSwipeConfig(_ config: NavigationSwipeConfig) -> Self {
        var copy = self
        copy.setSwipeConfig(config)
        return copy
    }

    public func withTransitionDuration(_ seconds: Double) -> Self {
        var copy = self
        copy.setTransitionDuration(seconds)
        return copy
    }

    public func withReducedMotion(_ reduced: Bool) -> Self {
        var copy = self
        copy.reducedMotion = reduced
        return copy
    }

    public mutating func setSwipeConfig(_ config: NavigationSwipeConfig) { swipeConfig = config.sanitized() }

    public mutating func setTransitionDuration(_ seconds: Double) {
        transitionDuration = seconds.isFinite ? max(0, seconds) : NavigationSwipeConfig.defaultTransitionSeconds
    }

    @discardableResult public mutating func setReducedMotion(_ reduced: Bool) -> Changes {
        reducedMotion = reduced
        if reduced, !isSwiping { settle() }
        return .none
    }

    public var root: ID { entries[0] }
    public var top: ID { entries[entries.count - 1] }
    public var previous: ID? { canPop ? entries[entries.count - 2] : nil }
    public var depth: Int { entries.count }
    public var canPop: Bool { depth > 1 }
    public var isSwiping: Bool { phase.isSwiping }
    public var isTransitioning: Bool { !phase.isIdle }
    public var due: (attempt: AttemptToken, due: Double)? { phase.due }

    public var swipeProgress: Float {
        if case .swiping(_, _, let progress, _, _, _, _) = phase { return progress }
        return 0
    }

    public var swipeOffset: Float {
        if case .swiping(let offset, _, _, _, _, _, _) = phase { return offset }
        return 0
    }

    public var swipeVelocity: Float {
        if case .swiping(_, _, _, let velocity, _, _, _) = phase { return velocity }
        return 0
    }

    public var underlay: ID? {
        switch phase {
        case .idle: nil
        case .pushing(let from, _, _): from
        case .popping: top
        case .swiping, .cancellingSwipe: previous
        }
    }

    @discardableResult public mutating func replace(_ id: ID) -> ID {
        let old = top
        entries[depth - 1] = id
        sequence.cancel()
        phase = .idle
        lastDirection = .replace
        focusGeneration &+= 1
        return old
    }

    @discardableResult public mutating func replaceWithEffects(_ id: ID) -> Changes {
        .two(.replaced(from: replace(id), to: id), .focusTop)
    }

    @discardableResult public mutating func finishTransition(_ attempt: AttemptToken) -> Bool {
        guard attempt == due?.attempt else { return false }
        phase = .idle
        return true
    }

    @discardableResult public mutating func poll(_ now: Double) -> Bool {
        guard let due, navigationTime(now) >= due.due else { return false }
        return finishTransition(due.attempt)
    }

    @discardableResult public mutating func settle() -> Bool {
        guard !phase.isIdle else { return false }
        sequence.cancel()
        phase = .idle
        return true
    }

    @discardableResult public mutating func beginSwipe(width: Float, now: Double) -> Changes {
        guard canPop else { return .none }
        let time = navigationTime(now)
        sequence.cancel()
        phase = .swiping(
            offset: 0, width: width.isFinite && width > 0 ? width : 1, progress: 0, velocity: 0,
            lastMoveTime: time, lastTime: time, hasVelocity: false
        )
        return .one(.swipeLiveChanged(offset: 0, progress: 0))
    }

    @discardableResult public mutating func updateSwipe(offset: Float, width: Float, now: Double) -> Changes {
        guard case let .swiping(prior, priorWidth, _, priorVelocity, lastMoveTime, lastTime, hadVelocity) = phase
        else { return .none }
        let w = width.isFinite && width > 0 ? width : priorWidth
        let clamped = offset.isFinite ? min(max(0, offset), w) : prior
        let p = min(max(0, clamped / w), 1)
        let time = navigationTime(now)
        let delta = clamped - prior
        var moved = lastMoveTime
        var velocity = priorVelocity
        var hasVelocity = hadVelocity
        if abs(delta) >= 1e-4 {
            let dt = time - lastTime
            if dt >= 1e-4 {
                let instant = delta / Float(dt)
                velocity = hasVelocity ? velocity * (1 - 0.65) + instant * 0.65 : instant
                hasVelocity = true
            }
            moved = time
        } else if time - moved > 0.12 {
            velocity = 0
            hasVelocity = false
        }
        phase = .swiping(
            offset: clamped, width: w, progress: p, velocity: velocity,
            lastMoveTime: moved, lastTime: time, hasVelocity: hasVelocity
        )
        return .one(.swipeLiveChanged(offset: clamped, progress: p))
    }

    @discardableResult public mutating func endSwipe(
        velocity: Float? = nil, cancelled: Bool = false, now: Double
    ) -> Changes {
        guard case let .swiping(_, _, progress, tracked, lastMove, _, _) = phase else { return .none }
        let time = navigationTime(now)
        let v = velocity.map { $0.isFinite ? $0 : 0 } ?? (time - lastMove > 0.12 ? 0 : tracked)
        if !cancelled, canPop, swipeConfig.shouldCommit(progress: progress, velocity: v) {
            let removed = entries.removeLast()
            return finishPop(removed, now: time, progress: progress, velocity: v)
        }
        var effects = Changes.one(.swipeCancelled(fromProgress: progress, velocity: v))
        transition(now: time, fraction: progress > 1e-4 ? max(0.15, Double(progress)) : 0, effects: &effects) {
            .cancellingSwipe(fromProgress: progress, velocity: v, attempt: $0, due: $1)
        }
        return effects
    }

    @discardableResult public mutating func push(_ id: ID) -> Changes { pushAt(id, now: 0) }

    @discardableResult public mutating func pushAt(_ id: ID, now: Double) -> Changes {
        let from = top
        entries.append(id)
        lastDirection = .push
        focusGeneration &+= 1
        var effects = Changes.one(.pushed(id))
        transition(now: now, fraction: 1, effects: &effects) { .pushing(from: from, attempt: $0, due: $1) }
        effects.push(.focusTop)
        return effects
    }

    @discardableResult public mutating func pop() -> ID? {
        guard canPop else { return nil }
        let removed = top
        popAt(0)
        return removed
    }

    @discardableResult public mutating func popAt(_ now: Double) -> Changes {
        guard canPop else { return .none }
        let removed = entries.removeLast()
        return finishPop(removed, now: now)
    }

    @discardableResult public mutating func popToRoot() -> [ID] { removeAbove(0) }

    @discardableResult public mutating func popToRootAt(_ now: Double) -> Changes { popAbove(0, now: now) }

    private mutating func removeAbove(_ index: Int) -> [ID] {
        guard index + 1 < depth else { return [] }
        let removed = Array(entries[(index + 1)...])
        _ = popAbove(index, now: 0)
        return removed
    }

    private mutating func popAbove(_ index: Int, now: Double) -> Changes {
        guard index + 1 < depth else { return .none }
        let removed = top
        entries.removeSubrange((index + 1)...)
        return finishPop(removed, now: now)
    }

    private mutating func finishPop(_ removed: ID, now: Double, progress: Float? = nil, velocity: Float = 0) -> Changes {
        lastDirection = .pop
        focusGeneration &+= 1
        var effects = Changes.none
        if let progress { effects.push(.swipeCommitted(progress: progress, velocity: velocity)) }
        effects.push(.popped(removed))
        let start = progress ?? 0
        transition(now: now, fraction: max(0.15, Double(1 - start)), effects: &effects) {
            .popping(removed: removed, startProgress: start, velocity: velocity, attempt: $0, due: $1)
        }
        effects.push(.focusTop)
        return effects
    }

    private mutating func transition(
        now: Double, fraction: Double, effects: inout Changes, _ make: (AttemptToken, Double) -> NavigationPhase<ID>
    ) {
        let attempt = sequence.nextAttempt()
        guard !reducedMotion, transitionDuration > 0, fraction > 0 else {
            phase = .idle
            return
        }
        let due = navigationTime(now) + fraction * transitionDuration
        phase = make(attempt, due)
        effects.push(.wakeAt(attempt: attempt, due: due))
    }
}

extension NavigationStackState: Equatable where ID: Equatable {}
extension NavigationStackState: Sendable where ID: Sendable {}

public extension NavigationStackState where ID: Equatable {
    @discardableResult mutating func popTo(_ target: ID) -> [ID] {
        guard let index = entries.lastIndex(of: target) else { return [] }
        return removeAbove(index)
    }

    @discardableResult mutating func popToAt(_ target: ID, now: Double) -> Changes {
        guard let index = entries.lastIndex(of: target) else { return .none }
        return popAbove(index, now: now)
    }

    @discardableResult mutating func step(_ event: NavigationEvent<ID>) -> Changes {
        switch event {
        case let .push(id, now): return pushAt(id, now: now)
        case let .pop(now): return popAt(now)
        case let .popToRoot(now): return popToRootAt(now)
        case let .popTo(target, now): return popToAt(target, now: now)
        case let .replace(id): return replaceWithEffects(id)
        case let .swipeStart(width, now): return beginSwipe(width: width, now: now)
        case let .swipeMove(offset, width, now): return updateSwipe(offset: offset, width: width, now: now)
        case let .swipeEnd(velocity, cancelled, now): return endSwipe(velocity: velocity, cancelled: cancelled, now: now)
        case let .transitionFinished(attempt):
            finishTransition(attempt)
            return .none
        case let .setReducedMotion(value): return setReducedMotion(value)
        }
    }
}
