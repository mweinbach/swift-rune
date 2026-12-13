/// Integer conversion keeps sub-millisecond intervals positive and saturates
/// very large values at each destination API's largest representable timeout.
enum NotificationExpiry {
    private static func units(_ duration: Duration?, perSecond: Int64, roundUp: Bool = false) -> Int64? {
        guard let duration, duration > .zero else { return nil }
        let parts = duration.components
        let (whole, overflow) = parts.seconds.multipliedReportingOverflow(by: perSecond)
        guard !overflow else { return .max }
        let divisor = 1_000_000_000_000_000_000 / perSecond
        var fraction = parts.attoseconds / divisor
        if roundUp && parts.attoseconds % divisor != 0 { fraction += 1 }
        let (total, exceeds) = whole.addingReportingOverflow(fraction)
        return exceeds ? .max : max(1, total)
    }

    static func milliseconds(_ duration: Duration?) -> Int64? {
        units(duration, perSecond: 1000)
    }

    static func milliseconds32(_ duration: Duration?) -> Int32? {
        milliseconds(duration).map { Int32(clamping: $0) }
    }

    static func nanoseconds(_ duration: Duration?) -> Int64? {
        units(duration, perSecond: 1_000_000_000)
    }

    static func expirationFileTime(now: Int64, duration: Duration?) -> Int64? {
        guard let ticks = units(duration, perSecond: 10_000_000, roundUp: true) else { return nil }
        let (deadline, overflow) = now.addingReportingOverflow(ticks)
        return overflow ? .max : deadline
    }
}

/// Swift String equality folds canonically equivalent spellings. A native
/// notification id is an opaque byte sequence for replacement and dismissal.
struct NotificationKey: Sendable, Hashable {
    let value: String
    init(_ value: String) { self.value = value }

    static func == (a: Self, b: Self) -> Bool { a.value.utf8.elementsEqual(b.value.utf8) }
    func hash(into hasher: inout Hasher) {
        if value.utf8.withContiguousStorageIfAvailable({ bytes in
            hasher.combine(bytes: UnsafeRawBufferPointer(bytes))
            return true
        }) == nil {
            Array(value.utf8).withUnsafeBytes { hasher.combine(bytes: $0) }
        }
    }
}

private struct NotificationSequence: Sendable {
    private var next: UInt64 = 1

    mutating func take() -> UInt64 {
        let result = next
        next &+= 1
        if next == 0 { next = 1 }
        return result
    }
}

/// Bounds outstanding asynchronous preparations independently of active
/// delivery timers. A late attachment completion cannot replace a newer post.
struct PendingNotificationGenerations: Sendable {
    private let capacity: Int
    private var sequence = NotificationSequence()
    private var current = [NotificationKey: UInt64]()
    private var order = [NotificationKey]()
    var count: Int { current.count }

    init(capacity: Int = 512) { self.capacity = max(0, capacity) }

    mutating func post(_ id: String) -> UInt64 {
        guard capacity > 0 else { return 0 }
        let key = NotificationKey(id)
        let token = sequence.take()
        if current.updateValue(token, forKey: key) != nil { order.removeAll { $0 == key } }
        order.append(key)
        if order.count > capacity { current.removeValue(forKey: order.removeFirst()) }
        return token
    }

    func isCurrent(_ id: String, _ token: UInt64) -> Bool {
        token != 0 && current[NotificationKey(id)] == token
    }

    mutating func remove(_ id: String) {
        let key = NotificationKey(id)
        if current.removeValue(forKey: key) != nil { order.removeAll { $0 == key } }
    }

    @discardableResult
    mutating func complete(_ id: String, _ token: UInt64) -> Bool {
        guard isCurrent(id, token) else { return false }
        remove(id)
        return true
    }
}

struct NotificationExpiryTracker: Sendable {
    private struct Entry: Sendable {
        let sequence: UInt64
        let deadline: UInt64?
    }
    private let sweepThreshold: Int
    private var sequence = NotificationSequence()
    private var entries = [NotificationKey: Entry]()
    private var nextSweep: UInt64?
    var count: Int { entries.count }

    init(sweepThreshold: Int = 512) { self.sweepThreshold = max(0, sweepThreshold) }

    mutating func arm(_ id: String, nowMS: UInt64, ttl: Duration) -> (token: UInt64, expired: [String]) {
        let token = sequence.take()
        let ms = UInt64(NotificationExpiry.milliseconds(ttl) ?? 0)
        let (time, overflow) = nowMS.addingReportingOverflow(ms)
        let deadline = overflow ? nil : time
        entries[NotificationKey(id)] = Entry(sequence: token, deadline: deadline)
        if let deadline { nextSweep = min(nextSweep ?? .max, deadline) }

        // A caller may post more than 512 live notifications. Retiring the
        // oldest timer on overflow would silently prevent its removal.
        guard entries.count > sweepThreshold, let nextSweep, nextSweep <= nowMS else { return (token, []) }
        var expired = [(UInt64, UInt64, NotificationKey)]()
        self.nextSweep = nil
        for (key, entry) in entries {
            guard let deadline = entry.deadline else { continue }
            if entry.sequence != token, deadline <= nowMS {
                expired.append((deadline, entry.sequence, key))
            } else {
                self.nextSweep = min(self.nextSweep ?? .max, deadline)
            }
        }
        expired.sort { ($0.0, $0.1) < ($1.0, $1.1) }
        return (token, expired.map { item in
            entries.removeValue(forKey: item.2)
            return item.2.value
        })
    }

    mutating func cancel(_ id: String) {
        entries.removeValue(forKey: NotificationKey(id))
    }

    mutating func complete(_ id: String, _ token: UInt64) -> Bool {
        guard token != 0, entries[NotificationKey(id)]?.sequence == token else { return false }
        cancel(id)
        return true
    }
}
