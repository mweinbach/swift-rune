import Foundation

/// One nonzero generation for each recreation, including immediate successive
/// changes. Counters are process-local, just like Android non-configuration state.
final class AndroidRetentionTokens: @unchecked Sendable {
    static let shared = AndroidRetentionTokens()
    private let lock = NSLock()
    private var last: UInt64 = 0

    func next() -> UInt64 {
        lock.withLock {
            repeat { last &+= 1 } while last == 0
            return last
        }
    }
}

/// A claim consumes a parked instance. A late watchdog can only release an
/// instance with the same token, never its replacement.
@MainActor
final class AndroidRetainedHosts<Host: AnyObject> {
    private var parked: [UInt64: Host] = [:]

    @discardableResult
    func park(_ host: Host, token: UInt64) -> Bool {
        guard token != 0, parked[token] == nil else { return false }
        parked[token] = host
        return true
    }

    func take(_ token: UInt64) -> Host? { parked.removeValue(forKey: token) }
}
