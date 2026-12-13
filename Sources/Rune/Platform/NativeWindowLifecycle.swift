// Window-group dispatch shared by the native hosts.
import Foundation

internal enum NativeWindowFocus {
    /// Drain every sender, even a window that finished in the same turn as its
    /// focus request. The last call wins across runtimes, even if its target
    /// is missing or hidden. A hidden window needs an explicit open request.
    @discardableResult
    static func apply<Hosts: Collection>(
        _ hosts: Hosts,
        take: (Hosts.Element) -> (order: UInt64, key: String)?,
        matches: (Hosts.Element, String) -> Bool,
        activateIfShown: (Hosts.Element) -> Bool
    ) -> Bool {
        var latest: (order: UInt64, key: String)?
        for host in hosts {
            guard let request = take(host), request.order >= (latest?.order ?? 0) else { continue }
            latest = request
        }
        guard let key = latest?.key, !key.isEmpty,
              let host = hosts.first(where: { matches($0, key) }) else { return false }
        return activateIfShown(host)
    }
}

/// A resizable client-drawn frame still has a minimize action on Windows
/// and Linux. AppKit can only miniaturize a titled window with its button.
enum NativeWindowMinimize {
    static func permits(macOS: Bool, panel: Bool, clickThrough: Bool, borderless: Bool,
                        resizable: Bool, hasButton: Bool) -> Bool {
        !panel && !clickThrough && hasButton && (!borderless || (!macOS && resizable))
    }
}

extension WindowOptions {
    func permitsDesktopMinimize(chrome: Chrome) -> Bool {
        NativeWindowMinimize.permits(macOS: false, panel: false, clickThrough: clickThrough,
                                     borderless: borderless || chrome.borderless,
                                     resizable: resizable, hasButton: minimizable)
    }
}

/// Close, quit and minimize requests are one decision per shell turn.
enum NativeShellAction: Equatable {
    case quit(QuitAfter)
    case programmaticClose
    case userClose
    case minimize
    case none
}

extension Runtime {
    /// Consume competing requests before invoking any user callback. A
    /// deferred close can queue fresh work without reviving an older action.
    func takeNativeShellAction() -> NativeShellAction {
        let minimize = shellTakeMinimize()
        let userClose = takeUserCloseRequest()
        let close = closeWindowRequested
        closeWindowRequested = false
        if quitRequested || relaunchRequested {
            let after: QuitAfter = relaunchRequested ? .relaunch : .exit
            quitRequested = false
            relaunchRequested = false
            return .quit(after)
        }
        if close { return .programmaticClose }
        if userClose { return .userClose }
        return minimize ? .minimize : .none
    }

    /// Only a user-initiated request asks the app to defer. The existing Swift
    /// close callback still runs for both native and programmatic closes.
    internal func requestNativeClose(
        fromUser: Bool, hook: ((inout State, inout Tx) -> CloseResponse)?, at now: Double
    ) -> Bool {
        if fromUser, let hook {
            var decision = CloseResponse.close
            update(at: now) { state, tx in decision = hook(&state, &tx) }
            guard decision == .close else { return false }
        }
        return dispatchClose(at: now)
    }

    internal func runNativeQuitCleanup(_ hook: QuitCleanupHook<State>?, token: QuitCleanup, at now: Double, process: Bool = true) {
        keepFirstLayout()
        guard let hook else { token.finish(); return }
        update(at: now) { state, tx in hook.f(&state, token, &tx) }
        if process, relaunchRequested {
            QuitLifecycle.send(.start(ending: false, after: .relaunch), reason: QuitLifecycle.currentReason ?? .user)
        }
        schedulePendingWakes(from: now)
    }
}

extension Runtime {
    /// Measure only after the host links its shared state and window key.
    /// Later changes are handled by FitWindowState during ordinary commits.
    internal func initialContentSize(limits: ((Float, Float), (Float, Float)?)) -> Vec2 {
        guard fitHeight else { return windowViewport() }
        let (width, height) = WindowFrame.clampSize(
            (windowViewport().x, contentHeight()), min: limits.0, max: limits.1
        )
        let size = Vec2(width, height)
        if windowViewport() != size { setViewport(size, pixelScale: windowScale()) }
        return size
    }

    /// Settings that belong to a native host and must be installed before
    /// any launch measurements or promotion to shared state.
    internal func configureDesktopWindow(
        _ app: App<State>?, key: String, resizeEdges: ResizeEdges, borderless: Bool
    ) {
        setWindowKey(key)
        setRespectUserFontSmoothing(true)
        if let app {
            fitHeight = app.isFitContentHeight
            fitWindowState.anchor = app.windowOptionsValue.resizeAnchor
            fitWindowState.centering.setCenterOnFirstFit(app.creationPlacement == .centered)
        }
        setResizeEdgesConfig(resizeEdges, borderless: borderless)
        setTrackpadMomentum(app?.trackpadMomentumEnabled ?? TrackpadMomentum.nativeDefault)
        if let previous = app?.layoutSeedValue { offerLayoutSeed(previous) }
        if let keep = app?.layoutSeedSaver {
            let previous = app?.layoutSeedValue
            sync2921.layoutSeedKeeper = { next in
                if next != previous { keep(next) }
            }
        }
    }
}
