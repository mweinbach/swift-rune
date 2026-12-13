import Foundation

/// Shared by the app state on the UI thread and its driver on any thread.
/// Callback invocation never holds the queue lock. Recursive deliveries are
/// buffered for the next drain instead of blocking the event producer.
final class EventQueue: @unchecked Sendable {
    typealias Handler = @Sendable (EmbedEvent) -> Void
    private let lock = NSLock()
    private let capacity: Int
    private var entries: [EmbedEvent] = []
    private var start = 0
    private var dropped: UInt64 = 0
    private var callback: Handler?
    private var delivering = false
    private var mounted = true

    init(capacity: Int) { self.capacity = max(0, capacity) }

    var isMounted: Bool { lock.withLock { mounted } }
    var droppedEvents: UInt64 { lock.withLock { dropped } }

    func setCallback(_ value: Handler?) {
        // Drop old captures after leaving the lock.
        let previous = lock.withLock {
            let old = callback
            callback = value
            return old
        }
        withExtendedLifetime(previous) {}
    }

    func push(_ event: EmbedEvent) {
        let destination: Handler? = lock.withLock {
            if let callback, !delivering {
                delivering = true
                return callback
            }
            if entries.count < capacity {
                entries.append(event)
            } else {
                if capacity > 0 {
                    entries[start] = event
                    start = (start + 1) % capacity
                }
                if dropped != .max { dropped += 1 }
            }
            return nil
        }
        guard let destination else { return }
        defer { lock.withLock { delivering = false } }
        destination(event)
    }

    func drain() -> [EmbedEvent] {
        lock.withLock {
            defer { entries = []; start = 0 }
            guard start != 0 else { return entries }
            return Array(entries[start...] + entries[..<start])
        }
    }

    @discardableResult
    func unmount() -> Bool {
        let wasMounted = lock.withLock {
            defer { mounted = false }
            return mounted
        }
        if wasMounted {
            push(.unmounted)
            setCallback(nil)
        }
        return wasMounted
    }
}
