import Foundation

extension GpuDeviceTracker {
    /// The GL bridge reports the actual driver code from glGetError.
    /// Only GL_CONTEXT_LOST destroys the device. Ordinary GL validation
    /// errors can still trip an application that opted into terminal loss.
    func noteOpenGLFailure(_ message: String) {
        let text = message.lowercased()
        if text.contains("gl error 0x0507") || text.contains("gl_context_lost") {
            driverLost(.unknown, message: message)
        } else if text.contains("gl error 0x") {
            driverError(kind: "OpenGL", message: message)
        }
    }
}

/// Per-window registration on a possibly shared device. Removing one
/// window's hook must not detach other windows using the same tracker.
final class GpuLossRegistration: @unchecked Sendable {
    fileprivate typealias Action = @Sendable (GpuFailureKind, String) -> Void
    private let lock = NSLock()
    private var action: Action?
    private weak var watchedLatch: GpuLossLatch?
    fileprivate let terminal: Bool

    fileprivate init(terminal: Bool, latch: GpuLossLatch?, _ action: @escaping Action) {
        self.terminal = terminal
        watchedLatch = latch
        self.action = action
    }

    var active: Bool { lock.withLock { action != nil } }
    fileprivate var terminalLatch: GpuLossLatch? { lock.withLock { watchedLatch } }
    func cancel() { lock.withLock { action = nil; watchedLatch = nil } }

    fileprivate func fire(_ kind: GpuFailureKind, message: String) {
        let callback = lock.withLock {
            defer { action = nil }
            return action
        }
        callback?(kind, message)
    }
}

/// Registrations are retained by the window, never by the device. Copy
/// the current targets under the lock and notify after releasing it so an
/// application wake can inspect, detach, or register another callback.
final class GpuLossCallbacks: @unchecked Sendable {
    private struct Entry {
        weak var hook: GpuLossRegistration?
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func connect(terminal: Bool, latch: GpuLossLatch? = nil,
                 _ action: @escaping @Sendable (GpuFailureKind, String) -> Void) -> GpuLossRegistration {
        let hook = GpuLossRegistration(terminal: terminal, latch: latch, action)
        lock.withLock {
            entries.removeAll { $0.hook?.active != true && $0.hook?.terminalLatch == nil }
            entries.append(Entry(hook: hook))
        }
        return hook
    }

    /// A terminal owner can fail independently of device loss. Its one-shot
    /// notification ends before the owner disconnects the renderer.
    var anyTerminalFailed: Bool {
        lock.withLock { entries.contains { $0.hook?.terminalLatch?.isFailed == true } }
    }

    func notify(_ kind: GpuFailureKind, message: String) {
        let receivers = lock.withLock { () -> [GpuLossRegistration] in
            var receivers = [GpuLossRegistration]()
            entries.removeAll { entry in
                guard let hook = entry.hook else { return true }
                if kind == .uncapturedError && !hook.terminal { return false }
                if hook.active { receivers.append(hook) }
                return hook.terminalLatch == nil
            }
            return receivers
        }
        for receiver in receivers { receiver.fire(kind, message: message) }
    }
}

extension GpuDeviceTracker {
    var isLostOrTerminalFailed: Bool { isLost || callbacks.anyTerminalFailed }

    /// Registration and the loss sample intentionally overlap. The one-shot
    /// gate covers a callback racing a late registration on a lost device.
    func attachTerminalLatch(_ latch: GpuLossLatch) -> GpuLossRegistration {
        let hook = callbacks.connect(terminal: true, latch: latch) { [weak latch] kind, reason in
            _ = latch?.recordFailure(kind: kind, message: reason)
        }
        if isLost { hook.fire(.deviceLost, message: lossReason ?? TerminalLoss.defaultLostReason) }
        return hook
    }

    func registerRecoverWake(_ waker: Waker) -> GpuLossRegistration {
        let hook = callbacks.connect(terminal: false) { _, _ in waker.wake() }
        if isLost { hook.fire(.deviceLost, message: lossReason ?? TerminalLoss.defaultLostReason) }
        return hook
    }
}
