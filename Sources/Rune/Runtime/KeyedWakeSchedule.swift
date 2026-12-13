/// Equal deadlines remain independent. A repeated arm at the same time leaves storage untouched.
internal struct KeyedWakeDeadline: Equatable, Comparable {
    var key: WakeKey
    var deadline: Double

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.deadline == rhs.deadline ? lhs.key < rhs.key : lhs.deadline < rhs.deadline
    }
}

internal struct KeyedWakeSchedule {
    private(set) var armed: [KeyedWakeDeadline] = []
    private(set) var pending: [KeyedWakeRequest] = []

    mutating func append(_ requests: [KeyedWakeRequest]) {
        for request in requests { pending.record(request) }
    }

    mutating func promote(at now: Double) {
        guard !pending.isEmpty else { return }
        for request in pending { apply(request, at: now) }
        pending.removeAll(keepingCapacity: true)
    }

    private mutating func apply(_ request: KeyedWakeRequest, at now: Double) {
        let position = armed.firstIndex { $0.key == request.key }
        guard let deadline = request.kind.deadline(from: now) else {
            if let position { armed.remove(at: position) }
            return
        }
        let item = KeyedWakeDeadline(key: request.key, deadline: deadline)
        if let position {
            if armed[position].deadline.bitPattern == deadline.bitPattern { return }
            if (position == 0 || armed[position - 1] < item)
                && (position + 1 == armed.count || item < armed[position + 1]) {
                armed[position] = item
                return
            }
            armed.remove(at: position)
        }
        var low = 0, high = armed.count
        while low < high {
            let mid = low + (high - low) / 2
            if armed[mid] < item { low = mid + 1 } else { high = mid }
        }
        armed.insert(item, at: low)
    }

    /// A pending replacement suppresses the stale timer during a coarse headless step.
    func firstUnshadowed(at clock: Double) -> Double? {
        if pending.isEmpty { return armed.first?.deadline }
        return armed.first { item in
            guard let replacement = pending.first(where: { $0.key == item.key }) else { return true }
            return (replacement.kind.deadline(from: clock) ?? .infinity) <= item.deadline
        }?.deadline
    }

    func nextIncludingPending(at clock: Double) -> Double? {
        var earliest = firstUnshadowed(at: clock)
        for request in pending {
            if let due = request.kind.deadline(from: clock) {
                earliest = min(earliest ?? due, due)
            }
        }
        return earliest
    }

    mutating func drain(through clock: Double) {
        let count = armed.prefix { $0.deadline <= clock }.count
        if count > 0 { armed.removeFirst(count) }
    }
}

extension Runtime {
    /// The logical clock of the last frame or poll, in seconds.
    public func clock() -> Double { currentTime }

    /// Seconds until the next wake, with a one-nanosecond floor for a future deadline.
    public func nextWake() -> Double? {
        guard let deadline = wakeDeadline() else { return nil }
        let left = deadline - currentTime
        guard left.isFinite else { return nil }
        return left > 0 ? max(1, (left * 1e9).rounded()) / 1e9 : 0
    }

    internal func nextTimerWake(includingPending: Bool) -> Double? {
        let deadline = includingPending
            ? keyedWakeSchedule.nextIncludingPending(at: currentTime)
            : keyedWakeSchedule.firstUnshadowed(at: currentTime)
        var result = deadline
        if let wake = wakeDeadlines.first { result = min(result ?? wake, wake) }
        if let wall = wallWakes.next(at: currentTime, pending: keyedWakeSchedule.pending,
                                     includingPending: includingPending) {
            result = min(result ?? wall, wall)
        }
        return result
    }

    internal func nextPendingKeyedWake() -> Double? {
        var result: Double?
        for request in keyedWakeSchedule.pending {
            let deadline: Double
            if let instant = request.wallDeadline {
                deadline = currentTime + WallTime.delay(until: instant, now: wallWakes.now(currentTime))
            } else if let due = request.kind.deadline(from: currentTime) {
                deadline = due
            } else { continue }
            result = min(result ?? deadline, deadline)
        }
        return result
    }

    internal func promoteKeyedWakes(at now: Double) {
        // Keys belong to one time domain at a time. The logical schedule
        // treats a wall request as a cancellation, and vice versa.
        for request in keyedWakeSchedule.pending {
            wallWakes.set(request.key, deadline: request.wallDeadline)
        }
        keyedWakeSchedule.promote(at: now)
    }
}
