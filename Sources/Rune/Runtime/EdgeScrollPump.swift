/// Shared edge-scrolling state machine. Each move waits for layout before
/// hit testing resumes. Attempts let stale timer events expire harmlessly.
internal enum EdgeScrollPump<Key: Equatable>: Equatable {
    struct Target: Equatable {
        let key: Key
        let speed: Float
        let room: Double
        let offset: Double
        let maximum: Double
        var moving: Bool { speed != 0 && room > 0 }
        var direction: Int { speed > 0 ? 1 : speed < 0 ? -1 : 0 }
        var rest: Rest { Rest(key: key, maximum: maximum) }
    }

    struct StepFrom: Equatable {
        let key: Key
        let offset: Double
        let direction: Int
    }

    struct Rest: Equatable {
        let key: Key
        let maximum: Double
    }

    enum Policy { case drag, selection }

    enum Event {
        case moved(Double, [Target?])
        case due(EdgeScrollAttempt, Double, [Target?])
        case laid
        case extent(Double, [Target?])
        case stop
    }

    enum Effect: Equatable {
        case scroll(axis: Int, key: Key, by: Double)
        case follow
        case wakeAt(Double)
    }

    case idle
    case running(attempt: EdgeScrollAttempt, keys: [Key?], last: Double, due: Double, from: [StepFrom?])
    case laying(next: EdgeScrollAttempt?, keys: [Key?], last: Double, from: [StepFrom?], rest: [Rest?])
    case atEnd([Rest?])

    var attempt: EdgeScrollAttempt? {
        switch self {
        case .running(let attempt, _, _, _, _): return attempt
        case .laying(let next, _, _, _, _): return next
        case .idle, .atEnd: return nil
        }
    }

    var running: Bool {
        switch self {
        case .running, .laying: true
        case .idle, .atEnd: false
        }
    }

    func holds(_ key: Key, axis: Int) -> Bool {
        switch self {
        case .running(_, let keys, _, _, _), .laying(_, let keys, _, _, _): keys[axis] == key
        case .atEnd(let rest): rest[axis]?.key == key
        case .idle: false
        }
    }

    private static func watched(_ targets: [Target?], only: Key? = nil) -> Self {
        let rest = targets.map { target -> Rest? in
            guard let target, target.speed != 0, only == nil || only == target.key else { return nil }
            return target.rest
        }
        return rest.contains { $0 != nil } ? .atEnd(rest) : .idle
    }

    private mutating func arm(_ targets: [Target?], at now: Double, sequence: inout EdgeScrollSeq) -> [Effect] {
        let keys = targets.map { $0?.speed == 0 ? nil : $0?.key }
        self = .running(attempt: sequence.next(), keys: keys, last: now, due: now,
                        from: [StepFrom?](repeating: nil, count: keys.count))
        return [.wakeAt(now)]
    }

    mutating func step(_ event: Event, policy: Policy, sequence: inout EdgeScrollSeq) -> [Effect] {
        switch event {
        case .stop:
            self = .idle
        case let .moved(now, targets):
            guard targets.contains(where: { $0?.moving == true }) else {
                self = Self.watched(targets)
                return []
            }
            let keys = targets.map { $0?.speed == 0 ? nil : $0?.key }
            if policy == .selection {
                if case .running(_, let previous, _, _, _) = self, previous == keys { return [] }
                return arm(targets, at: now, sequence: &sequence)
            }
            let empty = [StepFrom?](repeating: nil, count: keys.count)
            switch self {
            case let .running(token, _, last, due, _):
                self = .running(attempt: token, keys: keys, last: last, due: due, from: empty)
            case let .laying(next, _, last, _, end):
                self = .laying(next: next ?? sequence.next(), keys: keys, last: last, from: empty, rest: end)
                if next == nil { return [.wakeAt(now)] }
            case .idle, .atEnd:
                return arm(targets, at: now, sequence: &sequence)
            }
        case let .due(token, now, targets):
            guard case let .running(attempt, keys, last, due, from) = self,
                  token == attempt, now >= due, targets.count == keys.count else { return [] }
            return advance(targets, policy: policy, now: now, dt: min(0.05, max(0, now - last)),
                           keys: keys, previous: from, sequence: &sequence)
        case .laid:
            guard case let .laying(next, keys, last, from, rest) = self else { return [] }
            if let next {
                self = .running(attempt: next, keys: keys, last: last, due: last, from: from)
            } else {
                self = .atEnd(rest)
            }
            return [.follow]
        case let .extent(now, targets):
            guard case .atEnd(let rest) = self else { return [] }
            if policy == .selection {
                guard let old = rest.first ?? nil, let target = targets.first ?? nil,
                      old.key == target.key, target.maximum >= old.maximum else {
                    self = .idle
                    return []
                }
                if !target.moving {
                    self = Self.watched(targets, only: old.key)
                    return target.speed != 0 && target.maximum > old.maximum ? [.follow] : []
                }
            }
            if targets.contains(where: { $0?.moving == true }) { return arm(targets, at: now, sequence: &sequence) }
            self = Self.watched(targets)
        }
        return []
    }

    private mutating func advance(
        _ targets: [Target?], policy: Policy, now: Double, dt: Double, keys: [Key?],
        previous: [StepFrom?], sequence: inout EdgeScrollSeq
    ) -> [Effect] {
        var effects: [Effect] = []
        var from = [StepFrom?](repeating: nil, count: keys.count)
        var rest = [Rest?](repeating: nil, count: keys.count)
        var continues = false
        for (axis, target) in targets.enumerated() {
            guard let target, target.speed != 0,
                  policy == .drag || target.key == keys[axis] else { continue }
            let undone = previous[axis].map { prior in
                prior.key == target.key && (prior.direction == 0 || prior.direction == target.direction)
                    && abs(target.offset - prior.offset) <= 1e-9
            } ?? false
            guard target.moving && !undone else {
                rest[axis] = target.rest
                continue
            }
            let delta = Double(target.speed) * dt
            if delta == 0 && policy == .drag {
                continues = true
                continue
            }
            let ends = target.room - abs(delta) <= 1e-3
            let by = ends ? target.room * Double(target.direction) : delta
            effects.append(.scroll(axis: axis, key: target.key, by: by))
            if by != 0 { from[axis] = StepFrom(key: target.key, offset: target.offset, direction: target.direction) }
            if ends || policy == .selection { rest[axis] = target.rest }
            if !ends { continues = true }
        }
        if effects.isEmpty {
            if continues {
                self = .running(attempt: sequence.next(), keys: keys, last: now, due: now, from: from)
                return [.wakeAt(now)]
            }
            self = Self.watched(targets, only: policy == .selection ? keys[0] : nil)
            return []
        }
        self = .laying(next: continues ? sequence.next() : nil, keys: keys, last: now, from: from, rest: rest)
        if continues { effects.append(.wakeAt(now)) }
        return effects
    }
}
