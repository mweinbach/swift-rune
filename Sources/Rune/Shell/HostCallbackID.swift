import Foundation

/// A native readback or presentation may complete after its window already
/// cancelled the request. Keep ids distinct even when the lightweight queue
/// has drained and a new instance is created on the next transaction.
enum HostCallbackID {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var serial: UInt64 = 0

    static func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        serial = max(serial &+ 1, 1)
        return serial
    }
}
