import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

public enum PanAxis: Sendable, Hashable {
    case free, horizontal, vertical

    public static func fromHorizontal(_ horizontal: Bool) -> Self {
        horizontal ? .horizontal : .vertical
    }
}

public extension GesturePhase {
    /// Equivalent phase name used by the recognizers in the Rust API.
    static var moved: Self { .changed }
}

public struct LongPressRecognizer: ArenaMember, Sendable {
    private enum Phase: Sendable {
        case idle
        case armed(id: UInt64, origin: Vec2, pos: Vec2, deadline: Double)
        case ready(pos: Vec2, now: Double)
        case done
    }

    private var phase = Phase.idle
    private var slop = ArenaDefaults.tapSlop
    private var delay = ArenaDefaults.longPressDelay
    private var arenaWon = false
    public var name: String { "long_press" }
    public private(set) var priority = 0
    public var nextDeadline: Double? {
        if case .armed(_, _, _, let deadline) = phase { return deadline }
        return nil
    }

    public init() {}

    public func withSlop(_ value: Float) -> Self {
        var copy = self
        copy.slop = arenaSlop(value, ArenaDefaults.tapSlop)
        return copy
    }

    public func withDelay(_ seconds: Double) -> Self {
        var copy = self
        copy.delay = arenaInterval(seconds, ArenaDefaults.longPressDelay)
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

    private mutating func commit(_ pos: Vec2, _ time: Double, into out: inout [RecognizerOutput]) -> ArenaDecision {
        phase = .ready(pos: pos, now: time)
        guard arenaWon else { return .accept }
        onResolve(.accepted, out: &out)
        return .pending
    }

    public mutating func onEvent(_ event: ArenaEvent, contacts: ContactTracker,
                                 out: inout [RecognizerOutput]) -> ArenaDecision {
        switch event {
        case .blur: return reject()
        case .tick(let now):
            if case .armed(_, _, let pos, let deadline) = phase, now >= deadline {
                return commit(pos, now, into: &out)
            }
        case .pointer(let ev):
            switch phase {
            case .idle:
                if ev.kind == .down {
                    guard contacts.count <= 1 else { return reject() }
                    phase = .armed(id: ev.contactId, origin: ev.pos, pos: ev.pos, deadline: ev.time + delay)
                }
            case .armed(let id, let origin, _, let deadline):
                guard contacts.count <= 1 else { return reject() }
                guard id == ev.contactId else { return .pending }
                switch ev.kind {
                case .down: break
                case .cancel, .up: return reject()
                case .move:
                    guard arenaDistance(origin, ev.pos) <= slop else { return reject() }
                    if ev.time >= deadline { return commit(ev.pos, ev.time, into: &out) }
                    phase = .armed(id: id, origin: origin, pos: ev.pos, deadline: deadline)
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
            out.append(.longPress(pos: pos, time: time))
        }
    }

    public mutating func reset() {
        arenaWon = false
        phase = .idle
    }
}

public struct PanRecognizer: ArenaMember, Sendable {
    private enum Phase: Sendable {
        case idle
        case armed(id: UInt64, origin: Vec2)
        case active(id: UInt64, previous: Vec2, total: Vec2, lastTime: Double)
        case done
    }
    private enum Activation {
        case wait
        case reject
        case start(Vec2)
    }

    public var name: String { "pan" }
    public private(set) var priority = 0
    private var phase = Phase.idle
    private var axis = PanAxis.free
    private var slop = ArenaDefaults.panSlop
    private var maxContacts: Int?
    private var arenaWon = false
    private var pending: [RecognizerOutput] = []

    public init() {}
    public static func horizontal() -> Self { Self().withAxis(.horizontal) }
    public static func vertical() -> Self { Self().withAxis(.vertical) }

    public func withSlop(_ value: Float) -> Self {
        var copy = self
        copy.slop = arenaSlop(value, ArenaDefaults.panSlop)
        return copy
    }

    public func withAxis(_ axis: PanAxis) -> Self {
        var copy = self
        copy.axis = axis
        return copy
    }

    public func withMaxContacts(_ count: Int?) -> Self {
        var copy = self
        copy.maxContacts = count.map { max(1, min(Int(clamping: UInt32.max), $0)) }
        return copy
    }

    public func withPriority(_ priority: Int) -> Self {
        var copy = self
        copy.priority = priority
        return copy
    }

    /// Only the excess past the threshold contributes to the first delta.
    /// Directional pans leave the other axis available for cross-axis drift.
    private func activation(_ dx: Float, _ dy: Float) -> Activation {
        guard dx.isFinite && dy.isFinite else { return .wait }
        switch axis {
        case .free:
            let d = hypot(dx, dy)
            guard d.isFinite && d > slop else { return .wait }
            let scale = (d - slop) / d
            return .start(Vec2(dx * scale, dy * scale))
        case .horizontal:
            if abs(dx) > slop && abs(dx) > abs(dy) {
                return .start(Vec2(dx > 0 ? dx - slop : dx + slop, dy))
            }
            return abs(dy) > slop ? .reject : .wait
        case .vertical:
            if abs(dy) > slop && abs(dy) > abs(dx) {
                return .start(Vec2(dx, dy > 0 ? dy - slop : dy + slop))
            }
            return abs(dx) > slop ? .reject : .wait
        }
    }

    private mutating func emit(_ phase: GesturePhase, _ pos: Vec2, delta: Vec2 = .zero,
                               total: Vec2, at time: Double, cancelled: Bool = false,
                               into out: inout [RecognizerOutput]) {
        let value = RecognizerOutput.pan(phase: phase, pos: pos, dx: delta.x, dy: delta.y,
                                         totalDx: total.x, totalDy: total.y, time: time, cancelled: cancelled)
        if arenaWon { out.append(value) } else { pending.append(value) }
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
                if let maxContacts, contacts.count > maxContacts { return reject() }
                phase = .armed(id: ev.contactId, origin: ev.pos)
            }
        case .armed(let id, let origin):
            if let maxContacts, contacts.count > maxContacts { return reject() }
            guard ev.contactId == id else { return .pending }
            switch ev.kind {
            case .down: break
            case .cancel, .up: return reject()
            case .move:
                switch activation(ev.pos.x - origin.x, ev.pos.y - origin.y) {
                case .wait: return .pending
                case .reject: return reject()
                case .start(let delta):
                    phase = .active(id: id, previous: ev.pos, total: delta, lastTime: ev.time)
                    emit(.began, ev.pos, total: .zero, at: ev.time, into: &out)
                    emit(.changed, ev.pos, delta: delta, total: delta, at: ev.time, into: &out)
                    return arenaWon ? .pending : .accept
                }
            }
        case .active(let id, let previous, let total, _):
            guard id == ev.contactId else { return .pending }
            switch ev.kind {
            case .down: break
            case .move:
                let dx = ev.pos.x - previous.x, dy = ev.pos.y - previous.y
                let next = Vec2(total.x + dx, total.y + dy)
                phase = .active(id: id, previous: ev.pos, total: next, lastTime: ev.time)
                if (dx != 0 || dy != 0) && dx.isFinite && dy.isFinite {
                    emit(.changed, ev.pos, delta: Vec2(dx, dy), total: next, at: ev.time, into: &out)
                }
            case .up, .cancel:
                phase = .done
                emit(.ended, ev.pos, total: total, at: ev.time, cancelled: ev.kind == .cancel, into: &out)
            }
        case .done: break
        }
        return .pending
    }

    public mutating func onResolve(_ resolution: ArenaResolution, out: inout [RecognizerOutput]) {
        if resolution == .accepted {
            arenaWon = true
            out.append(contentsOf: pending)
        } else {
            if resolution == .cancelled, arenaWon, case .active(_, let p, let total, let time) = phase {
                emit(.ended, p, total: total, at: time, cancelled: true, into: &out)
            }
            phase = .done
        }
        pending.removeAll(keepingCapacity: true)
    }

    public mutating func reset() {
        arenaWon = false
        phase = .idle
        pending.removeAll(keepingCapacity: true)
    }
}
