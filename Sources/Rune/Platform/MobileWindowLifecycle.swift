import Foundation

/// Native activities and embedded surface views own their lifetimes separately.
/// A close requested by the app can wait for cleanup. Losing the activity, or a
/// UIKit termination notification, closes the barrier without delaying the OS.
@MainActor
internal final class MobileWindowLifecycle<State> {
    private let driver = CleanupDriver()
    private var onCloseRequest: ((inout State, inout Tx) -> CloseResponse)?
    private var cleanup: QuitCleanupHook<State>?
    private var keepVisible = false
    private var quitDelivered = false
    private var closeDelivered = false
    private(set) var didDeliverClose = false

    func configure(_ app: App<State>) {
        cleanup = app.onQuitCleanupHook
        keepVisible = app.keepVisibleDuringQuitCleanupEnabled
        onCloseRequest = app.onCloseRequestHook
    }

    var status: QuitCleanupStatus { driver.state.status }
    var hiddenForCleanup: Bool { driver.isActive && !keepVisible }

    func delay(until next: Double?, wall: Double = RuneExecutionContext.hostUptime) -> Double? {
        guard let deadline = driver.deadline else { return next }
        let remaining = max(0, deadline - wall)
        if let next, keepVisible { return min(next, remaining) }
        return remaining
    }

    func step(_ runtime: Runtime<State>, close: Bool, quit: Bool,
              at now: Double, wall: Double = RuneExecutionContext.hostUptime,
              hide: @escaping () -> Void = {}) -> Bool {
        guard !closeDelivered else { return false }
        if driver.isActive {
            guard driver.advance(now: wall) != nil else { return false }
            closeDelivered = true
            return true
        }
        let userClose = runtime.takeUserCloseRequest()
        let wantsClose = close || userClose || runtime.closeWindowRequested
        let wantsQuit = quit || runtime.quitRequested || runtime.relaunchRequested
        guard wantsClose || wantsQuit else { return false }
        runtime.quitRequested = false
        runtime.clearShellRequests()
        if !wantsQuit && !runtime.requestNativeClose(fromUser: userClose, hook: onCloseRequest, at: now) {
            return false
        }
        if !wantsQuit { didDeliverClose = true }
        guard let cleanup else { return true }

        let participant = NativeCleanupHost(
            timeout: cleanup.timeout, keepVisible: keepVisible, hide: hide,
            quit: { [self] in
                quitDelivered = true
                runtime.dispatchQuit(at: now)
            },
            cleanup: { token in
                runtime.runNativeQuitCleanup(cleanup, token: token, at: now, process: false)
            }
        )
        let wake = runtime.waker
        closeDelivered = driver.begin(PendingQuit(), hosts: [participant], now: wall,
                                      wake: { wake.wake() }) != nil
        return closeDelivered
    }

    /// Hand final delivery to AndroidPageStack. The root might have run
    /// onQuit already while handling an explicit request with async cleanup.
    func handOffAndroidQuit() -> Bool {
        _ = driver.sessionEnd()
        driver.onExiting()
        let alreadyDelivered = quitDelivered
        quitDelivered = true
        return alreadyDelivered
    }

    /// An embedded Android SurfaceView has no page stack.
    func terminateAndroid(_ runtime: Runtime<State>, at now: Double) {
        let skipQuit = handOffAndroidQuit()
        QuitLifecycle.withScopedQuit(.quitting(.unknown)) {
            if !skipQuit { runtime.dispatchQuit(at: now) }
            if !didDeliverClose {
                didDeliverClose = true
                _ = runtime.dispatchClose(at: now)
            }
        }
    }

    func terminate(_ runtime: Runtime<State>, at now: Double, deliverClose: Bool = false) {
        _ = driver.sessionEnd()
        driver.onExiting()
        guard !quitDelivered else { return }
        quitDelivered = true
        QuitLifecycle.withScopedQuit(.quitting(.sessionEnd)) {
            if deliverClose { _ = runtime.dispatchClose(at: now) }
            runtime.dispatchQuit(at: now)
        }
    }
}
