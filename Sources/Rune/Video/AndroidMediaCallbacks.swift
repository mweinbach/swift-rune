#if !os(WASI)
import Foundation

/// Process-local numeric handles keep Java workers from addressing Swift
/// objects after shutdown. Callbacks retain a snapshot for the duration of a
/// read or wake, allowing the client to reenter close on that same thread.
final class AndroidMediaCallbacks: @unchecked Sendable {
    static let shared = AndroidMediaCallbacks()
    private let lock = NSLock()
    private var next: UInt64 = 0
    private var streams: [UInt64: MediaStream] = [:]
    private var wakes: [UInt64: @Sendable () -> Void] = [:]

    private func fresh() -> UInt64 {
        repeat { next &+= 1 } while next == 0 || streams[next] != nil || wakes[next] != nil
        return next
    }

    func retain(_ source: AndroidSourceSpec) -> UInt64 {
        guard case .stream(let stream) = source else { return 0 }
        return lock.withLock {
            let key = fresh()
            streams[key] = stream
            return key
        }
    }

    func retain(wake: @escaping @Sendable () -> Void) -> UInt64 {
        lock.withLock {
            let key = fresh()
            wakes[key] = wake
            return key
        }
    }

    func remove(stream: UInt64 = 0, wake: UInt64 = 0) {
        // Destructors can run arbitrary application code. Release both
        // references after the mutex is unlocked.
        let removed = lock.withLock {
            (streams.removeValue(forKey: stream), wakes.removeValue(forKey: wake))
        }
        withExtendedLifetime(removed) {}
    }

    func signal(_ key: UInt64) {
        let wake = lock.withLock { wakes[key] }
        wake?()
    }

    func length(_ key: UInt64) -> Int64 {
        let stream = lock.withLock { streams[key] }
        return stream.map { Int64(clamping: $0.length) } ?? -1
    }

    /// MediaDataSource uses -1 for EOF. -2 asks the Java adapter to raise
    /// IOException for an invalid provider result or a failed read.
    func read(_ key: UInt64, position: Int64, bytes: UnsafeMutableRawBufferPointer) -> Int32 {
        guard position >= 0 else { return -2 }
        guard let stream = lock.withLock({ streams[key] }) else { return -1 }
        if bytes.isEmpty { return 0 }
        let offset = UInt64(position)
        let length = stream.length
        guard offset < length else { return -1 }
        let count = min(bytes.count, 1 << 20, Int(clamping: length - offset))
        let destination = UnsafeMutableRawBufferPointer(rebasing: bytes[..<count])
        guard let n = try? stream.read(at: offset, into: destination), (0...count).contains(n) else { return -2 }
        return n == 0 ? -1 : Int32(n)
    }
}

/// A single Activity can contain several Swift surface hosts. Stopping one
/// must leave a visible sibling's media running. A configuration change can
/// detach an Activity while preserving its pages and media sessions.
final class AndroidMediaHost {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var live: [ObjectIdentifier: Bool] = [:]
    private let pause: () -> Void
    private let release: () -> Void

    init(pause: @escaping () -> Void = pauseAllAndroidPlayers,
         release: @escaping () -> Void = releaseAllAndroidPlayers) {
        self.pause = pause
        self.release = release
        Self.lock.withLock { Self.live[ObjectIdentifier(self)] = true }
    }

    func visible(_ active: Bool) {
        let needsPause = Self.lock.withLock {
            let key = ObjectIdentifier(self)
            guard let old = Self.live[key], old != active else { return false }
            Self.live[key] = active
            return !active && !Self.live.values.contains(true)
        }
        if needsPause { pause() }
    }

    func shutdown() {
        let actions = Self.lock.withLock { () -> (pause: Bool, release: Bool) in
            guard let old = Self.live.removeValue(forKey: ObjectIdentifier(self)) else { return (false, false) }
            if Self.live.isEmpty { return (false, true) }
            return (old && !Self.live.values.contains(true), false)
        }
        if actions.pause { pause() }
        if actions.release { release() }
    }

    deinit { shutdown() }
}
#endif
