// crates/rune/src/tooling/headless/windows/quit.rs
import Foundation

/// Retains one typed runtime's lifecycle hooks while the pool coordinates
/// windows with unrelated state types. Script quit requests ask handlers for
/// a decision. Only a committed shell quit actually stops the simulation.
final class HeadlessQuitWindow {
    private let request: (QuitReason) -> QuitResponse
    private let take: () -> Shell?
    private let restore: (Shell) -> Void
    private let notify: () -> Void
    private let cancel: () -> Void
    private let cleanup: (QuitCleanup) -> Void
    private let release: () -> Void
    let timeout: Duration?
    private let keepVisible: Bool
    private(set) var notified = false
    private(set) var closing = false

    var pauseHost: ((Bool) -> Void)?
    var finishHost: (() -> Void)?

    init<State>(
        _ runtime: Runtime<State>,
        request: ((inout State, QuitReason, inout Tx) -> QuitResponse)?,
        cleanup: QuitCleanupHook<State>?,
        keepVisible: Bool
    ) {
        timeout = cleanup?.timeout
        self.keepVisible = keepVisible
        self.request = { reason in
            guard let request else { return .quit }
            var response: QuitResponse = .quit
            runtime.update(at: runtime.currentTime) { state, tx in response = request(&state, reason, &tx) }
            return response
        }
        take = { runtime.takeHeadlessShell() }
        restore = { runtime.forwardHeadlessShell($0) }
        notify = { runtime.dispatchQuit(at: runtime.currentTime) }
        cancel = {
            runtime.cancelPopups()
            runtime.cancelFileDialogs(at: runtime.currentTime)
            runtime.cancelShares(at: runtime.currentTime)
            runtime.cancelUserPresence()
            _ = runtime.takeHeadlessShell()
            _ = runtime.takeUserCloseRequest()
        }
        self.cleanup = { token in
            runtime.runNativeQuitCleanup(cleanup, token: token, at: runtime.currentTime, process: false)
        }
        release = {
            runtime.closeFrameCaptureHost()
            runtime.cancelAfterPresented()
        }
    }

    func ask(_ reason: QuitReason) -> (response: QuitResponse, triggered: Bool) {
        // Isolate a Tx.quit() from this handler, leaving older requests intact.
        let pending = take()
        let response = QuitLifecycle.withScopedQuit(.request(reason)) { request(reason) }
        if response == .quit {
            QuitLifecycle.withScopedQuit(.quitting(reason)) { runOnQuitOnce() }
        }
        let action = take()
        if let pending { restore(pending) }
        if let action, action != .quit { restore(action) }
        return (response, action == .quit)
    }

    func runOnQuitOnce() {
        guard !notified else { return }
        notified = true
        notify()
    }

    func suspendForCleanup() {
        closing = true
        cancel()
        pauseHost?(keepVisible)
    }

    func dispatchCleanup(_ barrier: CleanupBarrier) {
        // Give the callback the only reference to the token. Releasing it on
        // return completes this slot synchronously, as does an explicit finish.
        cleanup(QuitCleanup(barrier))
    }

    func finish() {
        closing = true
        finishHost?()
        cancel()
        release()
    }
}

/// A run-local barrier. A token retained by a worker can wake a realtime
/// frame wait, but is disconnected as soon as this simulation ends.
final class HeadlessQuitCoordinator {
    private let wake: HeadlessWakeSignal
    private var participants: [HeadlessQuitWindow] = []
    private var barrier: CleanupBarrier?
    private(set) var deadline: Double?
    private(set) var exited = false
    var waiting: Bool { barrier != nil }
    var quitting: Bool { exited || waiting }
    var remaining: Int { barrier?.remaining ?? 0 }

    init(wake: HeadlessWakeSignal) { self.wake = wake }
    deinit { barrier?.close() }

    @discardableResult
    func handleRequest(_ reason: QuitReason, at now: Double, windows: [HeadlessQuitWindow],
                       settle: () -> Void = {}) -> Bool {
        guard !quitting else {
            if reason.isSessionEnd { finish() }
            return false
        }
        for window in windows {
            let (response, triggered) = window.ask(reason)
            if triggered {
                begin(reason, at: now, windows: windows, settle: settle)
                return true
            }
            if response == .defer { return false }
        }
        return true
    }

    func begin(_ reason: QuitReason, at now: Double, windows: [HeadlessQuitWindow],
               settle: () -> Void = {}) {
        guard !quitting else {
            if reason.isSessionEnd { finish() }
            return
        }
        participants = windows
        let timeouts = reason.isSessionEnd ? [] : windows.compactMap(\.timeout)
        guard let longest = timeouts.max() else {
            QuitLifecycle.withScopedQuit(.quitting(reason)) {
                for window in windows { window.runOnQuitOnce() }
            }
            finish()
            return
        }
        let barrier = CleanupBarrier(count: timeouts.count) { [wake] in wake.notify() }
        self.barrier = barrier
        deadline = CleanupState.computeDeadline(now: now, timeout: longest)
        for window in windows { window.suspendForCleanup() }
        settle()
        QuitLifecycle.withScopedQuit(.quitting(reason)) {
            for window in windows { window.runOnQuitOnce() }
            for window in windows where window.timeout != nil { window.dispatchCleanup(barrier) }
        }
        poll(at: now)
    }

    @discardableResult
    func poll(at now: Double) -> Bool {
        guard let barrier, let deadline, barrier.remaining == 0 || now >= deadline else { return false }
        finish()
        return true
    }

    private func finish() {
        guard !exited else { return }
        exited = true
        barrier?.close()
        barrier = nil
        deadline = nil
        for window in participants { window.finish() }
        participants.removeAll()
    }
}

extension HeadlessWindowPool {
    private var quitWindows: [HeadlessQuitWindow] {
        windows.compactMap { $0.finished ? nil : $0.quitWindow }
    }

    var quitting: Bool { quitCoordinator.quitting }
    var cleanupWaiting: Bool { quitCoordinator.waiting }
    var cleanupDeadline: Double? { quitCoordinator.deadline }
    var exited: Bool { quitCoordinator.exited }

    @discardableResult
    func handleQuitRequest(_ reason: QuitReason, at now: Double) -> Bool {
        defer { clearQuitRouting() }
        return quitCoordinator.handleRequest(reason, at: now, windows: quitWindows, settle: settleActive)
    }

    func beginQuit(_ reason: QuitReason, at now: Double) {
        quitCoordinator.begin(reason, at: now, windows: quitWindows, settle: settleActive)
        clearQuitRouting()
    }

    @discardableResult
    func pollQuitCleanup(at now: Double) -> Bool {
        guard quitCoordinator.poll(at: now) else { return false }
        clearQuitRouting()
        return true
    }

    private func clearQuitRouting() {
        if exited { active = nil; pointerCaptured = nil }
    }

    #if !os(WASI)
    func waitRealtimeFrame(_ frame: Int, until target: Double, since start: Double,
                           args: ToolingArgs, desktop: VirtualDesktop) {
        guard !exited else { return }
        let reached = wake.waitRealtime(until: target, since: start, cleanup: { cleanupDeadline }) { elapsed in
            _ = drainAll(args: args, desktop: desktop, t: elapsed, currentFrame: frame)
            return !exited
        }
        if reached { pollQuitCleanup(at: min(target, cleanupDeadline ?? target)) }
    }
    #endif
}
