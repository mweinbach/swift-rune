#if os(macOS)
import AppKit

/// One owner for the single-window and multi-window AppKit event loops.
/// All AppKit replies are deferred through QuitRequestController so asking
/// the app to quit cannot reenter an outstanding state transaction.
@MainActor
final class MacOSWindowLifecycle {
    private struct Window {
        let native: NSWindow
        let key: String
        let main: Bool
        let keepRunning: Bool
        let request: ((QuitReason) -> Bool)?
        let shouldClose: (Bool) -> Bool
        let terminate: () -> Void
        let activate: () -> Void
        let participant: NativeCleanupHost
        let onPower: ((PowerEvent) -> Void)?
    }

    private static weak var current: MacOSWindowLifecycle?
    private let driver = CleanupDriver.forProcess()
    private let registry = QuitCleanupRegistry.shared
    private var windows: [Window] = []
    private let power = PowerWatch()
    private var timer: Timer?
    private var ending = false
    private var terminateOpenOnExit = false
    private var closedForCleanup = Set<ObjectIdentifier>()
    private var pendingFocus: (order: UInt64, key: String)?

    init() {
        Self.current = self
        QuitRequestController.setWakeHandler { [weak self] in
            guard let self else { return false }
            DispatchQueue.main.async { self.answerRequest() }
            return true
        }
    }

    func shutdown() {
        power.shutdown()
        timer?.invalidate()
        timer = nil
        driver.onExiting()
        if Self.current === self {
            Self.current = nil
            QuitRequestController.setHasHooks(false)
            QuitRequestController.setWakeHandler(nil)
        }
        windows.removeAll()
    }

    func add<S>(
        _ native: NSWindow, runtime: Runtime<S>, main: Bool, keepRunning: Bool,
        onPower: ((PowerEvent) -> Void)? = nil,
        onCloseRequest: ((inout S, inout Tx) -> CloseResponse)?,
        onQuitRequest: ((inout S, QuitReason, inout Tx) -> QuitResponse)?,
        cleanup: QuitCleanupHook<S>?, keepVisible: Bool,
        hide: @escaping () -> Void, cancel: @escaping () -> Void,
        activate: @escaping () -> Void, redraw: @escaping () -> Void,
        now: @escaping () -> Double
    ) {
        let ask: ((QuitReason) -> Bool)? = onQuitRequest.map { hook in
            { reason in
                var answer = QuitResponse.quit
                QuitLifecycle.withScopedQuit(.request(reason)) {
                    runtime.update(at: now()) { state, tx in answer = hook(&state, reason, &tx) }
                }
                Self.collectQuit(runtime)
                redraw()
                return answer == .quit
            }
        }
        let close: (Bool) -> Bool = { user in
            let allowed = runtime.requestNativeClose(fromUser: user, hook: onCloseRequest, at: now())
            Self.submitFocus(runtime.takeFocusWindow())
            Self.collectQuit(runtime)
            redraw()
            return allowed
        }
        var delivered = false
        let participant = NativeCleanupHost(
            timeout: cleanup?.timeout, keepVisible: keepVisible, hide: hide,
            quit: {
                guard !delivered else { return }
                delivered = true
                runtime.dispatchQuit(at: now())
            },
            cleanup: { token in
                runtime.runNativeQuitCleanup(cleanup, token: token, at: now())
                redraw()
            }, cancel: cancel
        )
        windows.append(Window(native: native, key: runtime.windowKey ?? "main", main: main,
                              keepRunning: keepRunning, request: ask, shouldClose: close,
                              terminate: { _ = runtime.dispatchClose(at: now()) },
                              activate: activate, participant: participant, onPower: onPower))
        syncHooks()
    }

    /// A last primary is still a live host until AppKit returns from
    /// windowWillClose. Run its quit hook before releasing its native handle.
    func closingLastPrimary(_ native: NSWindow) {
        guard !ending, !driver.isActive, !registry.hasPendingQuit,
              !QuitLifecycle.isQuitting else { return }
        QuitLifecycle.send(.start(ending: false, after: .exit), reason: .user)
        if QuitLifecycle.shouldHideEarly(.user) {
            for window in windows where window.native !== native { window.native.orderOut(nil) }
        }
        for window in windows { window.participant.quit() }
        QuitLifecycle.send(.hooksRan)
        for window in windows where window.native !== native { window.terminate() }
    }

    func remove(_ window: NSWindow) {
        windows.removeAll { $0.native === window }
        syncHooks()
    }

    private func syncHooks() {
        power.sync(needed: windows.contains { $0.onPower != nil }) { [weak self] event in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.ending else { return }
                // One observer per app, including shared and hidden peers.
                let order = self.windows.map { $0.native }
                for native in order {
                    self.windows.first(where: { $0.native === native })?.onPower?(event)
                }
            }
        }
        QuitRequestController.setHasHooks(windows.contains { $0.request != nil })
        registry.setHooks(windows.contains { $0.participant.timeout != nil },
                          liveMainHosts: windows.filter(\.main).count)
    }

    static var suppressReopen: Bool {
        QuitLifecycle.isQuitting || QuitCleanupRegistry.shared.isActive || QuitCleanupRegistry.shared.hasPendingQuit
    }

    /// Called for both keyboard/title-bar closes and programmatic closes. Only
    /// user closes go through onCloseRequest. Keep the last runtime alive for
    /// cleanup, including its drawable when the app shows cleanup progress.
    static func shouldClose(_ native: NSWindow, user: Bool) -> Bool {
        guard let owner = current, let window = owner.windows.first(where: { $0.native === native })
        else { return true }
        if owner.ending { return true }
        guard !owner.driver.isActive, !owner.registry.hasPendingQuit,
              window.shouldClose(user), !owner.registry.hasPendingQuit else { return false }
        if !window.main || window.keepRunning {
            window.participant.cancel?()
            window.participant.hide()
            return false
        }
        if owner.registry.shouldHoldLastWindowVisible {
            owner.closedForCleanup.insert(ObjectIdentifier(native))
            owner.enqueue(PendingQuit(terminateOpen: true))
            return false
        }
        return true
    }

    static func close(_ native: NSWindow?) {
        guard let native, shouldClose(native, user: false) else { return }
        native.close()
    }

    static func submitFocus(_ request: (order: UInt64, key: String)?) {
        guard let request, let owner = current, !suppressReopen,
              request.order >= (owner.pendingFocus?.order ?? 0) else { return }
        let post = owner.pendingFocus == nil
        owner.pendingFocus = request
        if post {
            DispatchQueue.main.async { [weak owner] in
                guard let owner, let request = owner.pendingFocus else { return }
                owner.pendingFocus = nil
                guard !Self.suppressReopen, !request.key.isEmpty,
                      let target = owner.windows.first(where: { $0.key == request.key }),
                      target.native.isVisible || target.native.isMiniaturized else { return }
                target.activate()
            }
        }
    }

    @discardableResult
    static func collectQuit<S>(_ runtime: Runtime<S>) -> Bool {
        guard runtime.quitRequested || runtime.relaunchRequested else { return false }
        let after: QuitAfter = runtime.relaunchRequested ? .relaunch : .exit
        runtime.quitRequested = false
        runtime.relaunchRequested = false
        requestQuit(after)
        return true
    }

    static func requestQuit(_ after: QuitAfter = .exit) {
        if let owner = current, !owner.ending {
            let reason = quitReason() ?? .user
            if owner.driver.isActive && after == .exit && !reason.isSessionEnd { return }
            owner.enqueue(PendingQuit(after: after, reason: reason))
        } else if current == nil, !QuitLifecycle.startProgrammaticQuit(after: after) {
            NSApplication.shared.terminate(nil)
        }
    }

    private func enqueue(_ request: PendingQuit) {
        let post = !registry.hasPendingQuit
        registry.queue(request)
        if post {
            DispatchQueue.main.async { [weak self] in
                guard let self, !ending, let pending = registry.takePendingQuit() else { return }
                begin(pending)
            }
        }
    }

    static func applicationShouldTerminate() -> NSApplication.TerminateReply {
        let reason = MacOSQuitAppleEvent.currentQuitReason()
        if let owner = current, owner.ending { return .terminateNow }
        let effects = QuitRequestController.send(
            .osQuitRequested(hasHooks: QuitRequestController.hasHooks, quitting: QuitLifecycle.isQuitting),
            reason: reason
        )
        for effect in effects {
            switch effect {
            case .wakeAndReturnLater:
                if QuitRequestController.wakeForQuitRequest() { return .terminateLater }
                _ = QuitRequestController.send(.wakeFailed)
            case .returnLater:
                return .terminateLater
            default: break
            }
        }
        if reason.isSessionEnd { _ = current?.driver.sessionEnd() }
        if !QuitLifecycle.isQuitting { current?.terminateOpenOnExit = true }
        QuitLifecycle.send(.start(ending: false, after: .exit), reason: reason)
        return .terminateNow
    }

    private func answerRequest() {
        guard let reason = QuitRequestController.askingReason else { return }
        if driver.isActive {
            if reason.isSessionEnd {
                _ = driver.sessionEnd()
                for window in windows { window.participant.hide() }
            }
            MacOSQuitHook.decide(allow: reason.isSessionEnd)
            return
        }
        // First defer wins. Do not stack prompts or keep asking after a hook
        // accepted the request by calling Tx.quit or Tx.relaunch itself.
        var allow = true
        for window in windows {
            if registry.hasPendingQuit { break }
            if window.request?(reason) == false { allow = false; break }
        }
        let pending = registry.takePendingQuit()
        guard pending != nil || allow else { MacOSQuitHook.decide(allow: false); return }
        var request = pending ?? PendingQuit(terminateOpen: true)
        request.reason = reason.merged(with: pending?.reason ?? .unknown)
        if registry.hasHooks && !request.reason.isSessionEnd {
            begin(request)
            // Reply NO while waiting to leave AppKit's modal termination loop.
            // A later completion starts one programmatic termination.
            MacOSQuitHook.decide(allow: !driver.isActive)
        } else {
            terminateOpenOnExit = request.terminateOpen
            if request.after == .relaunch {
                QuitLifecycle.send(.start(ending: false, after: .relaunch), reason: request.reason)
            }
            MacOSQuitHook.decide(allow: true)
        }
    }

    private func begin(_ request: PendingQuit) {
        let exit = driver.begin(request, hosts: windows.map(\.participant), now: RuneExecutionContext.hostUptime) {
            [weak self] in DispatchQueue.main.async { self?.poll() }
        }
        if let exit { finish(exit); return }
        armTimer()
    }

    private func armTimer() {
        guard let deadline = driver.deadline, timer == nil else { return }
        let delay = min(86_400, max(0, deadline - RuneExecutionContext.hostUptime))
        let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.timer = nil; self?.poll() }
        }
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func poll() {
        guard !ending else { return }
        if let exit = driver.advance(now: RuneExecutionContext.hostUptime) { finish(exit) }
        else { armTimer() }
    }

    private func finish(_ exit: CleanupDriver.Exit) {
        guard !ending else { return }
        ending = true
        timer?.invalidate()
        timer = nil
        let hide = QuitLifecycle.shouldHideEarly(QuitLifecycle.currentReason ?? .unknown)
        for window in windows {
            window.participant.cancel?()
            if hide { window.participant.hide() }
        }
        if exit.terminateOpen {
            for window in windows where !closedForCleanup.contains(ObjectIdentifier(window.native)) {
                window.terminate()
            }
        }
        if !QuitLifecycle.startProgrammaticQuit(after: exit.after) {
            NSApplication.shared.terminate(nil)
        }
    }

    func willTerminate() {
        ending = true
        power.shutdown()
        driver.onExiting()
        for window in windows { window.participant.quit() }
        if terminateOpenOnExit {
            terminateOpenOnExit = false
            for window in windows { window.terminate() }
        }
    }
}
#endif
