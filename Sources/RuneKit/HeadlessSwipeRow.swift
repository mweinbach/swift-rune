import Rune

public let DEFAULT_ACTION_WIDTH: Float = 76
public let DEFAULT_REVEAL_THRESHOLD: Float = 0.45
public let DEFAULT_FULL_SWIPE_FRACTION: Float = 0.62
public let DEFAULT_FULL_SWIPE_HYSTERESIS: Float = 0.06
public let DEFAULT_SWIPE_VELOCITY: Float = 300
public let DEFAULT_OVERSWIPE_LIMIT: Float = 48

public func swipeContentKey(_ key: String) -> String { key + "-content" }
public func swipeActionKey(_ rowKey: String, _ actionID: String) -> String { "\(rowKey)-action-\(actionID)" }
public func swipeMenuKey(_ key: String) -> String { key + "-context-menu" }

private func nonnegative(_ x: Float, fallback: Float = 0) -> Float {
    x.isFinite ? max(0, x) : fallback
}

private func fraction(_ x: Float, in range: ClosedRange<Float>, fallback: Float) -> Float {
    x.isFinite ? min(max(x, range.lowerBound), range.upperBound) : fallback
}

/// Offsets are logical. Positive motion reveals the leading tray.
public enum SwipeSide: Hashable, Sendable {
    case leading, trailing

    internal var sign: Float { self == .leading ? 1 : -1 }
}

public struct SwipeConfig: Equatable, Sendable {
    public var actionWidth: Float
    public var revealThreshold: Float
    public var fullSwipeFraction: Float
    public var fullSwipeHysteresis: Float
    public var flickVelocity: Float
    public var leadingFullSwipe: Bool
    public var trailingFullSwipe: Bool
    public var overswipeLimit: Float

    public init(
        actionWidth: Float = DEFAULT_ACTION_WIDTH,
        revealThreshold: Float = DEFAULT_REVEAL_THRESHOLD,
        fullSwipeFraction: Float = DEFAULT_FULL_SWIPE_FRACTION,
        fullSwipeHysteresis: Float = DEFAULT_FULL_SWIPE_HYSTERESIS,
        flickVelocity: Float = DEFAULT_SWIPE_VELOCITY,
        leadingFullSwipe: Bool = true,
        trailingFullSwipe: Bool = true,
        overswipeLimit: Float = DEFAULT_OVERSWIPE_LIMIT
    ) {
        self.actionWidth = max(1, nonnegative(actionWidth, fallback: DEFAULT_ACTION_WIDTH))
        self.revealThreshold = fraction(revealThreshold, in: 0.05...0.95, fallback: DEFAULT_REVEAL_THRESHOLD)
        self.fullSwipeFraction = fraction(fullSwipeFraction, in: 0.25...0.90, fallback: DEFAULT_FULL_SWIPE_FRACTION)
        self.fullSwipeHysteresis = fraction(fullSwipeHysteresis, in: 0...0.25, fallback: DEFAULT_FULL_SWIPE_HYSTERESIS)
        self.flickVelocity = nonnegative(flickVelocity, fallback: DEFAULT_SWIPE_VELOCITY)
        self.leadingFullSwipe = leadingFullSwipe
        self.trailingFullSwipe = trailingFullSwipe
        self.overswipeLimit = nonnegative(overswipeLimit, fallback: DEFAULT_OVERSWIPE_LIMIT)
    }

    public static let `default` = Self()

    public func actionWidth(_ value: Float) -> Self {
        var c = self
        c.actionWidth = max(1, nonnegative(value, fallback: DEFAULT_ACTION_WIDTH))
        return c
    }

    public func revealThreshold(_ value: Float) -> Self {
        var c = self
        c.revealThreshold = fraction(value, in: 0.05...0.95, fallback: DEFAULT_REVEAL_THRESHOLD)
        return c
    }

    public func fullSwipeFraction(_ value: Float) -> Self {
        var c = self
        c.fullSwipeFraction = fraction(value, in: 0.25...0.90, fallback: DEFAULT_FULL_SWIPE_FRACTION)
        return c
    }

    public func fullSwipeHysteresis(_ value: Float) -> Self {
        var c = self
        c.fullSwipeHysteresis = fraction(value, in: 0...0.25, fallback: DEFAULT_FULL_SWIPE_HYSTERESIS)
        return c
    }

    public func flickVelocity(_ value: Float) -> Self {
        var c = self
        c.flickVelocity = nonnegative(value, fallback: DEFAULT_SWIPE_VELOCITY)
        return c
    }

    public func leadingFullSwipe(_ value: Bool) -> Self {
        var c = self
        c.leadingFullSwipe = value
        return c
    }

    public func trailingFullSwipe(_ value: Bool) -> Self {
        var c = self
        c.trailingFullSwipe = value
        return c
    }

    public func overswipeLimit(_ value: Float) -> Self {
        var c = self
        c.overswipeLimit = nonnegative(value, fallback: DEFAULT_OVERSWIPE_LIMIT)
        return c
    }
}

public struct SwipeRowBounds: Equatable, Sendable {
    public var rowWidth: Float
    public var leadingWidth: Float
    public var trailingWidth: Float
    public var leadingFullSwipe: Bool
    public var trailingFullSwipe: Bool

    public init(rowWidth: Float, leadingCount: Int, trailingCount: Int, config: SwipeConfig = .default) {
        let width = nonnegative(rowWidth)
        self.rowWidth = width
        leadingWidth = min(Float(max(0, leadingCount)) * config.actionWidth, width)
        trailingWidth = min(Float(max(0, trailingCount)) * config.actionWidth, width)
        leadingFullSwipe = config.leadingFullSwipe && leadingCount > 0 && width > 0
        trailingFullSwipe = config.trailingFullSwipe && trailingCount > 0 && width > 0
    }

    public init(rowWidth: Float, leadingWidth: Float, trailingWidth: Float, leadingFullSwipe: Bool, trailingFullSwipe: Bool) {
        self.rowWidth = rowWidth
        self.leadingWidth = leadingWidth
        self.trailingWidth = trailingWidth
        self.leadingFullSwipe = leadingFullSwipe
        self.trailingFullSwipe = trailingFullSwipe
    }

    public func trayWidth(_ side: SwipeSide) -> Float {
        nonnegative(side == .leading ? leadingWidth : trailingWidth)
    }

    public func allowsFullSwipe(_ side: SwipeSide) -> Bool {
        nonnegative(rowWidth) > 0 && trayWidth(side) > 0 && (side == .leading ? leadingFullSwipe : trailingFullSwipe)
    }

    public func fullSwipeDistance(_ config: SwipeConfig, side: SwipeSide) -> Float {
        let width = nonnegative(rowWidth)
        guard width > 0 else { return .infinity }
        // Leave 24pt beyond the last button except where that would push
        // the gesture past the 90% reach limit on a narrow row.
        return min(max(width * config.fullSwipeFraction, trayWidth(side) + 24), width * 0.90)
    }

    public func fullSwipeDisarmDistance(_ config: SwipeConfig, side: SwipeSide) -> Float {
        let arm = fullSwipeDistance(config, side: side)
        return max(arm - nonnegative(rowWidth) * config.fullSwipeHysteresis, min(trayWidth(side), arm))
    }
}

public enum SwipePhase<ID> {
    case closed
    case dragging(id: ID, offset: Float, startOffset: Float, startSide: SwipeSide?, velocity: Float, fullSwipeArmed: SwipeSide?)
    case open(id: ID, side: SwipeSide, offset: Float)

    fileprivate var row: ID? {
        switch self {
        case .closed: nil
        case .dragging(let id, _, _, _, _, _), .open(let id, _, _): id
        }
    }
}

public struct SwipeContextMenu<ID> {
    public var id: ID
    public var point: Vec2
    public init(id: ID, point: Vec2) {
        self.id = id
        self.point = point
    }
}

public enum SwipeEvent<ID> {
    case dragStart(id: ID, bounds: SwipeRowBounds, now: Double)
    case dragMove(id: ID, logicalDX: Float, bounds: SwipeRowBounds, now: Double)
    case dragEnd(id: ID, logicalDX: Float, bounds: SwipeRowBounds, now: Double)
    case dragCancel(id: ID)
    case open(id: ID, side: SwipeSide, width: Float)
    case close
    case closeRow(ID)
    case openContextMenu(id: ID, point: Vec2)
    case closeContextMenu
}

public enum SwipeEffect<ID> {
    case opened(id: ID, side: SwipeSide)
    case closed(ID)
    case fullSwipeArmed(id: ID, side: SwipeSide)
    case fullSwipeDisarmed(id: ID, side: SwipeSide)
    case committed(id: ID, side: SwipeSide)
    case contextMenuOpened(ID)
    case contextMenuClosed(ID)
}

extension SwipePhase: Equatable where ID: Equatable {}
extension SwipeContextMenu: Equatable where ID: Equatable {}
extension SwipeEvent: Equatable where ID: Equatable {}
extension SwipeEffect: Equatable where ID: Equatable {}
extension SwipePhase: Sendable where ID: Sendable {}
extension SwipeContextMenu: Sendable where ID: Sendable {}
extension SwipeEvent: Sendable where ID: Sendable {}
extension SwipeEffect: Sendable where ID: Sendable {}

private struct SwipeVelocity: Equatable, Sendable {
    var dx: Float = 0
    var time: Double = 0
    var lastMove: Double = 0
    var valid = false

    mutating func sample(dx next: Float, now: Double, previous: Float) -> Float {
        let dt = now - time
        let delta = next - dx
        let moved = abs(delta) > Float.ulpOfOne
        defer {
            if moved || dt >= 1e-4 {
                dx = next
                time = now
            }
        }
        if dt >= 1e-4, moved {
            let instant = delta / Float(dt)
            let v = valid ? 0.65 * instant + (1 - Float(0.65)) * previous : instant
            valid = true
            lastMove = now
            return v
        }
        if dt >= 0.12 {
            valid = false
            return 0
        }
        return previous
    }
}

/// Share one state across a list so starting a new swipe closes the prior row.
public struct SwipeState<ID> {
    public var config: SwipeConfig
    public private(set) var phase: SwipePhase<ID> = .closed
    public private(set) var contextMenu: SwipeContextMenu<ID>?
    public var reducedMotion = false
    private var velocity = SwipeVelocity()

    public init(config: SwipeConfig = .default) { self.config = config }
    public mutating func setConfig(_ config: SwipeConfig) { self.config = config }
    public mutating func setReducedMotion(_ reduced: Bool) { reducedMotion = reduced }

    public var openRow: (id: ID, side: SwipeSide)? {
        if case .open(let id, let side, _) = phase { return (id, side) }
        return nil
    }

    private func clampOffset(_ raw: Float, bounds: SwipeRowBounds) -> Float {
        let side: SwipeSide = raw > 0 ? .leading : .trailing
        let tray = bounds.trayWidth(side)
        guard tray > 0, raw != 0 else { return 0 }
        if bounds.allowsFullSwipe(side) {
            return side.sign * min(abs(raw), nonnegative(bounds.rowWidth))
        }
        guard abs(raw) > tray else { return raw }
        let excess = abs(raw) - tray, limit = config.overswipeLimit
        let stretch = excess.isFinite && limit > 0 ? excess * limit / (excess + limit) : 0
        return side.sign * (tray + stretch)
    }
}

extension SwipeState: Equatable where ID: Equatable {}
extension SwipeState: Sendable where ID: Sendable {}

private func sameRow<ID: Equatable>(_ lhs: ID, _ rhs: ID) -> Bool {
    if let a = lhs as? String, let b = rhs as? String { return KitSourceKey.equalBytes(a, b) }
    return lhs == rhs
}

public extension SwipeState where ID: Equatable {
    func isOpen(_ id: ID) -> Bool {
        if case .open(let current, _, _) = phase { return sameRow(current, id) }
        return false
    }

    func isDragging(_ id: ID) -> Bool {
        if case .dragging(let current, _, _, _, _, _) = phase { return sameRow(current, id) }
        return false
    }

    func offsetFor(_ id: ID) -> Float {
        switch phase {
        case .closed: return 0
        case .open(let current, _, let offset), .dragging(let current, let offset, _, _, _, _):
            return sameRow(current, id) ? offset : 0
        }
    }

    func physicalOffsetFor(_ id: ID, rtl: Bool) -> Float {
        rtl ? -offsetFor(id) : offsetFor(id)
    }

    func armedSide(_ id: ID) -> SwipeSide? {
        if case .dragging(let current, _, _, _, _, let side) = phase, sameRow(current, id) { return side }
        return nil
    }

    func contextMenuFor(_ id: ID) -> Vec2? {
        guard let menu = contextMenu, sameRow(menu.id, id) else { return nil }
        return menu.point
    }

    @discardableResult
    mutating func close() -> Effects<SwipeEffect<ID>> { step(.close) }

    @discardableResult
    mutating func closeRow(_ id: ID) -> Effects<SwipeEffect<ID>> { step(.closeRow(id)) }

    @discardableResult
    mutating func openContextMenu(id: ID, point: Vec2) -> Effects<SwipeEffect<ID>> {
        step(.openContextMenu(id: id, point: point))
    }

    @discardableResult
    mutating func closeContextMenu() -> Effects<SwipeEffect<ID>> { step(.closeContextMenu) }

    @discardableResult
    mutating func step(_ event: SwipeEvent<ID>) -> Effects<SwipeEffect<ID>> {
        var effects: Effects<SwipeEffect<ID>> = .none
        switch event {
        case .dragStart(let id, _, let time):
            if let menu = contextMenu {
                contextMenu = nil
                effects.push(.contextMenuClosed(menu.id))
            }
            var start: Float = 0
            var startSide: SwipeSide?
            if case .open(let current, let side, let offset) = phase, sameRow(current, id) {
                start = offset
                startSide = side
            } else if let prior = phase.row {
                effects.push(.closed(prior))
            }
            let now = time.isFinite ? time : 0
            phase = .dragging(id: id, offset: start, startOffset: start, startSide: startSide,
                              velocity: 0, fullSwipeArmed: nil)
            velocity = SwipeVelocity(time: now, lastMove: now)

        case .dragMove(let id, let dx, let bounds, let now):
            return drag(id: id, delta: dx, bounds: bounds, now: now, end: false)

        case .dragEnd(let id, let dx, let bounds, let now):
            return drag(id: id, delta: dx, bounds: bounds, now: now, end: true)

        case .dragCancel(let id):
            guard case .dragging(let current, _, let start, let side, _, let armed) = phase,
                  sameRow(current, id) else { return .none }
            velocity = SwipeVelocity()
            if let armed { effects.push(.fullSwipeDisarmed(id: id, side: armed)) }
            phase = side.map { .open(id: id, side: $0, offset: start) } ?? .closed

        case .open(let id, let side, let width):
            let width = nonnegative(width)
            guard width > 0 else { return closeRow(id) }
            let alreadyOpen = isOpen(id) && openRow?.side == side
            if let prior = phase.row, !sameRow(prior, id) { effects.push(.closed(prior)) }
            velocity = SwipeVelocity()
            phase = .open(id: id, side: side, offset: side.sign * width)
            if !alreadyOpen { effects.push(.opened(id: id, side: side)) }

        case .closeRow(let id):
            guard let current = phase.row, sameRow(current, id) else { return .none }
            return close()

        case .close:
            velocity = SwipeVelocity()
            if let prior = phase.row { effects.push(.closed(prior)) }
            phase = .closed

        case .openContextMenu(let id, let point):
            if phase.row != nil { effects = close() }
            if let prior = contextMenu, !sameRow(prior.id, id) { effects.push(.contextMenuClosed(prior.id)) }
            contextMenu = SwipeContextMenu(id: id, point: Vec2(point.x.isFinite ? point.x : 0, point.y.isFinite ? point.y : 0))
            effects.push(.contextMenuOpened(id))

        case .closeContextMenu:
            if let prior = contextMenu { effects.push(.contextMenuClosed(prior.id)) }
            contextMenu = nil
        }
        return effects
    }

    private mutating func drag(
        id: ID, delta: Float, bounds: SwipeRowBounds, now time: Double, end: Bool
    ) -> Effects<SwipeEffect<ID>> {
        guard case .dragging(let current, _, let start, let startSide, let previous, let armed) = phase,
              sameRow(current, id) else { return .none }
        let dx = delta.isFinite ? delta : 0
        let now = time.isFinite ? time : 0
        let speed = velocity.sample(dx: dx, now: now, previous: previous)
        let offset = clampOffset(start + dx, bounds: bounds)
        var effects: Effects<SwipeEffect<ID>> = .none
        let latch = updateLatch(id: id, offset: offset, bounds: bounds, armed: armed, effects: &effects)
        guard end else {
            phase = .dragging(id: id, offset: offset, startOffset: start, startSide: startSide,
                              velocity: speed, fullSwipeArmed: latch)
            return effects
        }

        let fresh = velocity.valid && now - velocity.lastMove <= 0.12 ? speed : 0
        velocity = SwipeVelocity()
        if let latch {
            phase = .closed
            effects.push(.committed(id: id, side: latch))
            return effects
        }

        let side: SwipeSide = offset > 0 ? .leading : .trailing
        let tray = bounds.trayWidth(side)
        let flick = config.flickVelocity
        let signed = side.sign * fresh
        if offset != 0, tray > 0, signed >= flick || (signed > -flick && abs(offset) >= tray * config.revealThreshold) {
            phase = .open(id: id, side: side, offset: side.sign * tray)
            if startSide != side { effects.push(.opened(id: id, side: side)) }
        } else {
            phase = .closed
            if startSide != nil { effects.push(.closed(id)) }
        }
        return effects
    }

    private func updateLatch(
        id: ID, offset: Float, bounds: SwipeRowBounds, armed: SwipeSide?, effects: inout Effects<SwipeEffect<ID>>
    ) -> SwipeSide? {
        if let armed {
            if bounds.allowsFullSwipe(armed), offset * armed.sign >= bounds.fullSwipeDisarmDistance(config, side: armed) {
                return armed
            }
            effects.push(.fullSwipeDisarmed(id: id, side: armed))
        }
        let side: SwipeSide = offset > 0 ? .leading : .trailing
        if offset != 0, bounds.allowsFullSwipe(side), abs(offset) >= bounds.fullSwipeDistance(config, side: side) {
            effects.push(.fullSwipeArmed(id: id, side: side))
            return side
        }
        return nil
    }
}

public extension Headless {
    typealias SwipeConfig = RuneKit.SwipeConfig
    typealias SwipeSide = RuneKit.SwipeSide
    typealias SwipeRowBounds = RuneKit.SwipeRowBounds
    typealias SwipePhase<ID> = RuneKit.SwipePhase<ID>
    typealias SwipeEvent<ID> = RuneKit.SwipeEvent<ID>
    typealias SwipeEffect<ID> = RuneKit.SwipeEffect<ID>
    typealias SwipeContextMenu<ID> = RuneKit.SwipeContextMenu<ID>
    typealias SwipeState<ID> = RuneKit.SwipeState<ID>
}
