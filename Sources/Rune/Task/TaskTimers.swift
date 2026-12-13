#if !os(WASI)
import Foundation

/// A monotonic deadline queue, owned by a pool. Its only consumer is the
/// pool's single lazy timer thread. Work always runs on ordinary workers.
final class RuneTaskTimers {
    struct Entry {
        var due: Double
        let sequence: UInt64
        let name: String
        let work: @Sendable () -> Void

        func precedes(_ other: Self) -> Bool {
            due == other.due ? sequence < other.sequence : due < other.due
        }
    }

    let condition = NSCondition()
    var running = false
    var sequence: UInt64 = 0
    private var pending: [Entry] = []

    var first: Entry? { pending.first }
    var count: Int { pending.count }

    func insert(_ job: Entry) {
        var child = pending.count
        pending.append(job)
        while child > 0 {
            let parent = (child - 1) / 2
            guard job.precedes(pending[parent]) else { break }
            pending.swapAt(child, parent)
            child = parent
        }
    }

    func popFirst() -> Entry {
        let first = pending[0]
        let last = pending.removeLast()
        if !pending.isEmpty {
            pending[0] = last
            var i = 0
            while i < pending.count / 2 {
                var child = 2 * i + 1
                if child + 1 < pending.count, pending[child + 1].precedes(pending[child]) {
                    child += 1
                }
                guard pending[child].precedes(last) else { break }
                pending.swapAt(i, child)
                i = child
            }
        }
        return first
    }

    func retire() {
        precondition(pending.isEmpty)
        pending.removeAll(keepingCapacity: false)
        running = false
    }

    enum Action: Equatable { case dispatch, wait(Double), stop }

    static func nextAction(due: Double?, now: Double, lingerDue: Double) -> Action {
        if let due {
            return now >= due ? .dispatch : .wait(due - now)
        }
        return now >= lingerDue ? .stop : .wait(lingerDue - now)
    }
}

extension RuneTaskPool {
    public enum TimerError: Error { case invalidDelay }

    var timerRunning: Bool { timers.condition.withLock { timers.running } }
    var pendingTimerCount: Int { timers.condition.withLock { timers.count } }

    /// Submit immediately or after the requested number of seconds. A
    /// non-finite or unrepresentable monotonic deadline is rejected.
    public func runAfter(name: String, delaySeconds delay: Double,
                         work: @escaping @Sendable () -> Void) throws {
        if delay == 0 { return try run(name: name, work: work) }
        let due = Self.now + delay
        guard delay > 0, due < Double(UInt64.max) / 1_000_000_000 else {
            throw TimerError.invalidDelay
        }
        let condition = timers.condition
        condition.lock()
        defer { condition.unlock() }
        if !timers.running {
            timers.running = true
            let timer = Thread { [self] in runTimers() }
            timer.name = "rune-timer"
            timer.stackSize = 512 * 1024
            timer.start()
        }
        let earliest = timers.first.map { due < $0.due } ?? true
        timers.insert(.init(due: due, sequence: timers.sequence, name: name, work: work))
        timers.sequence &+= 1
        if earliest { condition.signal() }
    }

    // The timer lock protects the pop. Drop it before handing work to
    // the worker queue or releasing the last copy of a job's captures.
    private func submitTimer(_ job: RuneTaskTimers.Entry) -> RuneTaskTimers.Entry? {
        timers.condition.unlock()
        do {
            try run(name: job.name, work: job.work)
            return nil
        } catch {
            var retry = job
            retry.due = Self.now + 0.1
            return retry
        }
    }

    private func runTimers() {
        let condition = timers.condition
        var lastActive = Self.now
        condition.lock()
        while true {
            let action = RuneTaskTimers.nextAction(due: timers.first?.due, now: Self.now,
                                                   lingerDue: lastActive + lingerSeconds)
            switch action {
            case .dispatch:
                if let retry = submitTimer(timers.popFirst()) {
                    condition.lock()
                    timers.insert(retry)
                } else {
                    lastActive = Self.now
                    condition.lock()
                }
            case .wait(let seconds):
                _ = condition.wait(until: Date(timeIntervalSinceNow: min(seconds, 86_400)))
            case .stop:
                timers.retire()
                condition.unlock()
                return
            }
        }
    }
}
#endif
