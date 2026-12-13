import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

extension GpuRetireState {
    /// The released host is not counted as an external GPU owner.
    static func shouldPollDroppedGpu(strongCount: Int, lost: Bool) -> Bool {
        !lost && shouldRetireSharedDevice(strongCount: strongCount)
    }
}

/// A nonblocking retirement set for shared native submissions. The pending
/// reader is weak. Its resources remain strongly owned until the submission
/// finishes, fails, or goes away. No entry keeps a closed renderer alive.
struct WindowGpuRetireSet<Payload> {
    private struct Pending {
        weak var reader: AnyObject?
        var payloads: [Payload]
        var state = GpuRetireState.idle
        let completed: (AnyObject) -> Bool

        var active: Bool {
            guard let reader else { return false }
            return !completed(reader)
        }
    }

    private var entries: [ObjectIdentifier: Pending] = [:]

    var isEmpty: Bool { !entries.values.contains(where: \.active) }
    var deadline: Double? {
        entries.values.compactMap { $0.active ? $0.state.deadline : nil }.min()
    }
    var payloads: [Payload] {
        entries.values.flatMap { $0.active ? $0.payloads : [] }
    }

    mutating func clear() { entries.removeAll(keepingCapacity: true) }

    mutating func pruneInactive() {
        entries = entries.filter { $0.value.active }
    }

    /// Register a batch once per reader, retaining all associated buffers.
    /// An extra batch for the same reader must not restart the retry clock.
    mutating func retire(_ reader: AnyObject, payload: Payload, at now: Double,
                         completed: @escaping (AnyObject) -> Bool) {
        let key = ObjectIdentifier(reader)
        guard !completed(reader) else {
            entries.removeValue(forKey: key)
            return
        }
        if entries[key]?.reader === reader {
            entries[key]?.payloads.append(payload)
        } else {
            var pending = Pending(reader: reader, payloads: [payload], completed: completed)
            pending.state.step(.busy(now: now))
            entries[key] = pending
        }
    }

    /// A completed or dropped submission is removed even before its next
    /// scheduled poll. Polls must not wait for an in-flight reader.
    mutating func pollDue(at now: Double, poll: (AnyObject) -> Bool) {
        for key in Array(entries.keys) {
            guard var pending = entries[key], let reader = pending.reader, pending.active else {
                entries.removeValue(forKey: key)
                continue
            }
            guard pending.state.step(.due(now: now, completed: false)) == [.pollNow] else { continue }
            if poll(reader) || !pending.active {
                entries.removeValue(forKey: key)
            } else {
                pending.state.step(.stillBusy(now: now, completed: false))
                entries[key] = pending
            }
        }
    }
}

#if canImport(Dispatch)
/// Used when a command was already committed and cannot receive another
/// completion handler. A single utility task wakes at the earliest due time
/// and holds this queue, not the renderer, until submission ownership ends.
final class WindowGpuRetirement<Payload: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = WindowGpuRetireSet<Payload>()
    private var armed: Double?
    private let completed: @Sendable (AnyObject) -> Bool

    init(completed: @escaping @Sendable (AnyObject) -> Bool) {
        self.completed = completed
    }

    func retire(_ reader: AnyObject, payload: Payload) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            pending.retire(reader, payload: payload, at: now, completed: completed)
            scheduleLocked(now: now)
        }
    }

    var payloads: [Payload] { lock.withLock { pending.payloads } }

    private func scheduleLocked(now: Double) {
        pending.pruneInactive()
        guard let due = pending.deadline else {
            pending.clear()
            armed = nil
            return
        }
        if let armed, due >= armed { return }
        armed = due
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, due - now)) { [self] in
            let at = ProcessInfo.processInfo.systemUptime
            lock.withLock {
                guard armed == due else { return }
                armed = nil
                pending.pollDue(at: at, poll: completed)
                scheduleLocked(now: at)
            }
        }
    }
}
#endif
