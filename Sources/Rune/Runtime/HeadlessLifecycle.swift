// crates/rune/src/runtime/shared_state/headless_lifecycle.rs
import Foundation

/// Only the flag crosses threads. All app hooks and window state remain on
/// the runtime's owning thread, and the flag outlives a worker's late wake.
final class HeadlessWake: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var pending: Bool { lock.withLock { value } }
    func signal() { lock.withLock { value = true } }
    func take() -> Bool {
        lock.withLock {
            defer { value = false }
            return value
        }
    }
}

final class HeadlessLifecycle<State> {
    let wake = HeadlessWake()
    lazy var waker = Waker { [wake] in wake.signal() }
    let owner: AppShared<State>?
    let secondary: Bool
    let onCloseRequest: ((inout State, inout Tx) -> CloseResponse)?
    let onQuitRequest: ((inout State, QuitReason, inout Tx) -> QuitResponse)?
    let keepVisible: Bool
    var cleanup: QuitCleanupHook<State>?
    var ready: ((WindowHandle) -> Void)?
    var readyHandle: WindowHandle?
    var closed = false
    var reason: QuitReason?
    var status: QuitCleanupStatus = .idle
    var barrier: CleanupBarrier?
    var deadline: Double?
    var windows: [HeadlessWindow<State>] = []
    var draining = false
    var changingFocus = false
    var focused: String?

    init(_ app: App<State>? = nil, runOnReady: Bool = false, secondary: Bool = false,
         sceneOwner: AppShared<State>? = nil) {
        owner = app?.sharedHandle.shared ?? sceneOwner
        self.secondary = secondary
        onCloseRequest = app?.onCloseRequestHook
        onQuitRequest = app?.effectiveOnQuitRequestHook
        keepVisible = app?.keepVisibleDuringQuitCleanupEnabled ?? false
        cleanup = app?.onQuitCleanupHook
        ready = runOnReady ? app?.onReadyHook : nil
    }

    deinit { barrier?.close() }

    func beforeFrame(_ rt: Runtime<State>, now: Double) {
        guard let owner, wake.take() || owner.deferredOverlays.hasWork else { return }
        // Take one batch. A callback queuing another update schedules a
        // distinct turn, even if it queues it synchronously.
        rt.cancelTimerFrame()
        owner.applyStateUpdates(to: rt, at: now)
    }

    func afterFrame(_ rt: Runtime<State>, now: Double) {
        guard !secondary else { return }
        drain(rt)
        if let callback = ready {
            ready = nil
            if !closed && reason == nil {
                let handle = WindowHandle(key: rt.windowKey ?? "main")
                readyHandle = handle
                rt.withPanicScope { callback(handle) }
                var tx = Tx()
                _ = rt.absorbPanic(&tx, phase: .update, at: now)
                drain(rt)
            }
        }
        settle(rt, at: now)
    }

    func settle(_ rt: Runtime<State>, at now: Double, sessionEnd: Bool = false) {
        guard status == .waiting, let barrier, let deadline else { return }
        if sessionEnd {
            reason = .sessionEnd
            status = .sessionEnd
        } else if barrier.remaining == 0 {
            status = .completed
        } else if now >= deadline {
            status = .timedOut
        } else { return }
        barrier.close()
        self.barrier = nil
        self.deadline = nil
        QuitLifecycle.withScopedQuit(.quitting(reason ?? .user)) { finishQuit(rt) }
    }

    func finishQuit(_ rt: Runtime<State>) {
        if !closed { closePrimary(rt) }
        for window in windows where !window.hidden { close(rt, window) }
        for window in windows {
            window.handle.markClosed()
            window.runtime.unlinkSharedState()
        }
        windows.removeAll()
    }

    func closePrimary(_ rt: Runtime<State>) {
        closed = true
        ready = nil
        _ = rt.dispatchClose()
        readyHandle?.markClosed()
        owner?.closeHost()
        rt.retireHeadlessWindow()
    }
}

extension Runtime {
    public var windowClosed: Bool { headlessLifecycle?.closed == true }
    public var quitted: Bool { headlessLifecycle?.reason != nil }
    public var quitReason: QuitReason? { headlessLifecycle?.reason }
    public var quitCleanupStatus: QuitCleanupStatus { headlessLifecycle?.status ?? .idle }
    var headlessHandleWoken: Bool { headlessLifecycle?.wake.pending == true }

    private func lifecycle() -> HeadlessLifecycle<State> {
        if let headlessLifecycle { return headlessLifecycle }
        let host = HeadlessLifecycle<State>()
        headlessLifecycle = host
        return host
    }

    func retireHeadlessWindow() {
        _ = keysLost(at: currentTime)
        cancelPopups()
        cancelFileDialogs(at: currentTime)
        cancelShares(at: currentTime)
        cancelUserPresence()
        cancelPointer(at: currentTime)
        setLiveVisible(false)
    }

    /// Keep commands queued before a request separate from those issued
    /// by its hook. An explicit matching command overrides a deferral.
    private func resolveRequest(_ request: Shell, decide: () -> Bool) -> Bool {
        let previous = slice2State.lastShellRequest
        let priorFlags = (closeWindowRequested, quitRequested, relaunchRequested)
        slice2State.lastShellRequest = nil
        let accepted = decide()
        if !accepted, let hook = slice2State.lastShellRequest,
           request == .close ? hook == .close : hook >= .quit {
            slice2State.lastShellRequest = previous
            (closeWindowRequested, quitRequested, relaunchRequested) = priorFlags
            return true
        }
        if let previous {
            slice2State.lastShellRequest = max(previous, slice2State.lastShellRequest ?? previous)
        }
        return accepted
    }

    /// Simulate the user closing the main window. A secondary runtime is
    /// controlled by requestCloseWindow on its host.
    @discardableResult
    public func requestClose() -> CloseResponse {
        let host = lifecycle()
        guard !host.secondary else { return .defer }
        host.drain(self)
        guard !host.closed && host.status != .waiting else { return .close }
        if let request = host.onCloseRequest {
            let accepted = resolveRequest(.close) {
                var response = CloseResponse.close
                update { state, tx in response = request(&state, &tx) }
                return response == .close
            }
            if !accepted { return .defer }
        }
        host.closePrimary(self)
        host.drain(self)
        return .close
    }

    @discardableResult
    public func requestQuit(_ reason: QuitReason = .user) -> QuitResponse {
        let host = lifecycle()
        guard !host.secondary else { return .defer }
        host.drain(self)
        if host.reason != nil {
            if reason.isSessionEnd { host.settle(self, at: currentTime, sessionEnd: true) }
            return .quit
        }
        if let request = host.onQuitRequest {
            let accepted = resolveRequest(.quit) {
                var response = QuitResponse.quit
                QuitLifecycle.withScopedQuit(.request(reason)) {
                    update { state, tx in response = request(&state, reason, &tx) }
                }
                return response == .quit
            }
            if !accepted { return .defer }
        }
        host.reason = reason
        host.ready = nil
        let hook = reason.isSessionEnd ? nil : host.cleanup
        host.cleanup = nil
        if hook != nil && !host.keepVisible && !host.closed {
            cancelPopups()
            setLiveVisible(false)
        }
        QuitLifecycle.withScopedQuit(.quitting(reason)) {
            if let onQuit { update(onQuit) }
            guard let hook else {
                host.finishQuit(self)
                return
            }
            let barrier = CleanupBarrier(count: 1) { [wake = host.wake] in wake.signal() }
            let timeout = hook.timeout.components
            host.status = .waiting
            host.barrier = barrier
            host.deadline = currentTime + Double(timeout.seconds) + Double(timeout.attoseconds) / 1e18
            update { state, tx in hook.f(&state, QuitCleanup(barrier), &tx) }
            host.settle(self, at: currentTime)
        }
        return .quit
    }
}
