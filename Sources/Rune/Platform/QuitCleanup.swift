// crates/rune/src/quit/cleanup.rs and app/quit_request.rs
import Foundation

/// State of deferred work after the app accepts a quit request.
public enum QuitCleanupStatus: String, Hashable, Sendable {
    case idle, waiting, completed, timedOut, sessionEnd
}

/// One barrier per accepted quit. A completion may happen on any worker,
/// including after the host timed out or disposed its event loop.
final class CleanupBarrier: @unchecked Sendable {
    private let lock = NSLock()
    private var unfinished: Int
    private var closed: Bool
    private var wake: (@Sendable () -> Void)?

    init(count: Int, wake: (@Sendable () -> Void)? = nil) {
        precondition(count >= 0)
        unfinished = count
        closed = count == 0
        self.wake = count > 0 ? wake : nil
    }

    func tokens(_ count: Int) -> [QuitCleanup] {
        (0..<count).map { _ in QuitCleanup(self) }
    }

    var remaining: Int { lock.withLock { unfinished } }
    var isClosed: Bool { lock.withLock { closed } }

    func completeOne() {
        let notify: (@Sendable () -> Void)? = lock.withLock {
            guard unfinished > 0 else { return nil }
            unfinished -= 1
            guard unfinished == 0, !closed else { return nil }
            closed = true
            defer { wake = nil }
            return wake
        }
        notify?()
    }

    func close() {
        let old = lock.withLock {
            closed = true
            defer { wake = nil }
            return wake
        }
        withExtendedLifetime(old) {}
    }
}

/// A worker may retain this token to keep the app alive while it finishes.
/// Explicit completion and releasing the last reference have the same effect.
public final class QuitCleanup: @unchecked Sendable, CustomDebugStringConvertible {
    private let lock = NSLock()
    private var barrier: CleanupBarrier?
    init(_ barrier: CleanupBarrier) { self.barrier = barrier }

    public func finish() {
        let pending = lock.withLock {
            defer { barrier = nil }
            return barrier
        }
        pending?.completeOne()
    }

    public var debugDescription: String {
        "QuitCleanup(pending: \(lock.withLock { barrier != nil }))"
    }

    deinit { finish() }
}

struct QuitCleanupHook<State> {
    let timeout: Duration
    let f: (inout State, QuitCleanup, inout Tx) -> Void
}

extension App {
    /// After an interactive quit is accepted, start cleanup once and wait up
    /// to `timeout` for completion. Session end skips or cuts short this wait.
    public func onQuitCleanup(_ timeout: Duration, _ body: @escaping (inout State, QuitCleanup, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onQuitCleanupHook = QuitCleanupHook(timeout: max(.zero, timeout), f: body)
        return copy
    }

    /// Keep the window visible to show progress during interactive cleanup.
    public func keepVisibleDuringQuitCleanup(_ keep: Bool = true) -> Self {
        var copy = self
        copy.keepVisibleDuringQuitCleanupEnabled = keep
        return copy
    }
}

extension AppWindowSpec {
    public func onQuitCleanup(_ timeout: Duration, _ body: @escaping (inout State, QuitCleanup, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onQuitCleanupHook = QuitCleanupHook(timeout: max(.zero, timeout), f: body)
        return copy
    }

    public func keepVisibleDuringQuitCleanup(_ keep: Bool = true) -> Self {
        var copy = self
        copy.keepVisibleDuringQuitCleanupEnabled = keep
        return copy
    }
}
