import Foundation

/// Notification taps can cold-launch a mobile app before its callback has
/// been registered. Keep a bounded FIFO and a separate recent-key history,
/// so a response repeated by the OS after draining still delivers only once.
final class NotificationClickInbox: Sendable {
    typealias Handler = @Sendable (NotificationClick) -> Void

    private struct State: Sendable {
        var handler: Handler?
        var pending: [NotificationClick] = []
        var seen: [Data] = []
    }

    private let state = NotifyLock(initialState: State())
    private let capacity: Int
    private let historyCapacity: Int

    init(maxPending: Int = 32) {
        capacity = max(0, maxPending)
        historyCapacity = min(capacity, Int.max / 2) * 2
    }

    func setHandler(_ handler: Handler?) {
        let (old, pending) = state.withLock { state -> (Handler?, [NotificationClick]) in
            let previous = state.handler
            state.handler = handler
            guard handler != nil else { return (previous, []) }
            let clicks = state.pending
            state.pending.removeAll()
            return (previous, clicks)
        }
        withExtendedLifetime(old) {}
        // A callback can install a new handler during the drain. The next
        // click belongs to that replacement. Never invoke a handler locked.
        for click in pending {
            state.withLock { $0.handler }?(click)
        }
    }

    @discardableResult
    func receive(_ click: NotificationClick, key: String?) -> Bool {
        var accepted = true
        let handler = state.withLock { state -> Handler? in
            if let key, historyCapacity > 0 {
                let bytes = Data(key.utf8)
                guard !state.seen.contains(bytes) else { accepted = false; return nil }
                if state.seen.count == historyCapacity { state.seen.removeFirst() }
                state.seen.append(bytes)
            }
            if let handler = state.handler { return handler }
            if capacity > 0 {
                if state.pending.count == capacity { state.pending.removeFirst() }
                state.pending.append(click)
            }
            return nil
        }
        handler?(click)
        return accepted
    }
}
