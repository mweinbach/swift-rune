import RuneMotion

/// Emits a single tap at release. In exclusive mode it waits for the arena
/// to settle, giving a double tap time to consume the same initial contact.
public struct TapRecognizer: ArenaMember, Sendable {
    private enum Phase: Sendable {
        case idle
        case armed(id: UInt64, origin: Vec2, time: Double)
        case waiting(pos: Vec2, time: Double)
        case done
    }

    private var phase = Phase.idle
    private var slop = ArenaDefaults.tapSlop
    private var maxDuration: Double = 0
    private var exclusiveHold = false
    private var arenaWon = false
    public var name: String { "tap" }
    public private(set) var priority = 0

    public init() {}
    public static func exclusive() -> Self { Self().withExclusiveHold(true) }

    public func withSlop(_ value: Float) -> Self {
        var copy = self
        copy.slop = arenaSlop(value, ArenaDefaults.tapSlop)
        return copy
    }

    public func withMaxDuration(_ seconds: Double?) -> Self {
        var copy = self
        copy.maxDuration = arenaInterval(seconds ?? 0, 0)
        return copy
    }

    public func withExclusiveHold(_ enabled: Bool) -> Self {
        var copy = self
        copy.exclusiveHold = enabled
        return copy
    }

    public func withPriority(_ priority: Int) -> Self {
        var copy = self
        copy.priority = priority
        return copy
    }

    private mutating func reject() -> ArenaDecision {
        phase = .done
        return .reject
    }

    public mutating func onEvent(_ event: ArenaEvent, contacts: ContactTracker,
                                 out: inout [RecognizerOutput]) -> ArenaDecision {
        guard case .pointer(let ev) = event else { return .pending }
        switch phase {
        case .idle:
            if ev.kind == .down {
                guard contacts.count <= 1 else { return reject() }
                phase = .armed(id: ev.contactId, origin: ev.pos, time: ev.time)
            }
        case .armed(let id, let origin, let down):
            guard contacts.count <= 1 else { return reject() }
            guard id == ev.contactId else { return .pending }
            switch ev.kind {
            case .down: break
            case .cancel: return reject()
            case .move, .up:
                guard arenaDistance(origin, ev.pos) <= slop else { return reject() }
                if ev.kind == .up {
                    if maxDuration > 0 && ev.time - down > maxDuration { return reject() }
                    phase = .waiting(pos: ev.pos, time: ev.time)
                    if arenaWon { onResolve(.accepted, out: &out) }
                    else if !exclusiveHold { return .accept }
                }
            }
        case .waiting, .done: break
        }
        return .pending
    }

    public mutating func onResolve(_ resolution: ArenaResolution, out: inout [RecognizerOutput]) {
        guard resolution == .accepted else { phase = .done; return }
        arenaWon = true
        if case .waiting(let pos, let time) = phase {
            phase = .done
            out.append(.tap(pos: pos, time: time))
        }
    }

    public mutating func reset() {
        arenaWon = false
        phase = .idle
    }
}

public struct DoubleTapRecognizer: ArenaMember, Sendable {
    private enum Phase: Sendable {
        case idle
        case armed(id: UInt64, origin: Vec2, second: Bool)
        case waiting(first: Vec2, deadline: Double)
        case ready(pos: Vec2, time: Double)
        case done
    }

    private var phase = Phase.idle
    private var slop = ArenaDefaults.tapSlop
    private var multiTapSlop = ArenaDefaults.multiTapSlop
    private var interval = ArenaDefaults.doubleTapInterval
    private var acceptOnSecondDown = false
    private var arenaWon = false
    public var name: String { "double_tap" }
    public private(set) var priority = 1
    public var nextDeadline: Double? {
        if case .waiting(_, let deadline) = phase { return deadline }
        return nil
    }
    public var wantsHold: Bool { nextDeadline != nil }

    public init() {}

    public func withSlop(_ value: Float) -> Self {
        var copy = self
        copy.slop = arenaSlop(value, ArenaDefaults.tapSlop)
        return copy
    }

    public func withMultiTapSlop(_ value: Float) -> Self {
        var copy = self
        copy.multiTapSlop = arenaSlop(value, ArenaDefaults.multiTapSlop)
        return copy
    }

    public func withInterval(_ seconds: Double) -> Self {
        var copy = self
        copy.interval = arenaInterval(seconds, ArenaDefaults.doubleTapInterval)
        return copy
    }

    public func withAcceptOnSecondDown(_ enabled: Bool) -> Self {
        var copy = self
        copy.acceptOnSecondDown = enabled
        return copy
    }

    public func withPriority(_ priority: Int) -> Self {
        var copy = self
        copy.priority = priority
        return copy
    }

    private mutating func reject() -> ArenaDecision {
        phase = .done
        return .reject
    }

    private mutating func commit(_ event: ArenaPointerEvent, into out: inout [RecognizerOutput]) -> ArenaDecision {
        phase = .ready(pos: event.pos, time: event.time)
        guard arenaWon else { return .accept }
        onResolve(.accepted, out: &out)
        return .pending
    }

    public mutating func onEvent(_ event: ArenaEvent, contacts: ContactTracker,
                                 out: inout [RecognizerOutput]) -> ArenaDecision {
        switch event {
        case .blur: return reject()
        case .tick(let now):
            if let nextDeadline, now >= nextDeadline { return reject() }
        case .pointer(let ev):
            switch phase {
            case .idle:
                if ev.kind == .down {
                    guard contacts.count <= 1 else { return reject() }
                    phase = .armed(id: ev.contactId, origin: ev.pos, second: false)
                }
            case .armed(let id, let origin, let second):
                guard contacts.count <= 1 else { return reject() }
                guard id == ev.contactId else { return .pending }
                switch ev.kind {
                case .down: break
                case .cancel: return reject()
                case .move, .up:
                    guard arenaDistance(origin, ev.pos) <= slop else { return reject() }
                    if ev.kind == .up {
                        if second { return commit(ev, into: &out) }
                        phase = .waiting(first: origin, deadline: ev.time + interval)
                    }
                }
            case .waiting(let first, let deadline):
                guard ev.kind != .cancel && ev.time < deadline else { return reject() }
                if ev.kind == .down {
                    guard contacts.count <= 1, arenaDistance(first, ev.pos) <= multiTapSlop else {
                        return reject()
                    }
                    if acceptOnSecondDown { return commit(ev, into: &out) }
                    phase = .armed(id: ev.contactId, origin: ev.pos, second: true)
                }
            case .ready, .done: break
            }
        }
        return .pending
    }

    public mutating func onResolve(_ resolution: ArenaResolution, out: inout [RecognizerOutput]) {
        guard resolution == .accepted else { phase = .done; return }
        arenaWon = true
        if case .ready(let pos, let time) = phase {
            phase = .done
            out.append(.doubleTap(pos: pos, time: time))
        }
    }

    public mutating func reset() {
        arenaWon = false
        phase = .idle
    }
}
