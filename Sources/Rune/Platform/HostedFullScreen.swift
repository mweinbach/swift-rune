#if os(Linux)
import CRuneLinux
#elseif os(Windows)
import CRuneWin32
#elseif os(macOS)
import AppKit
#endif

/// A turn has one full-screen instruction. An explicit target replaces a toggle
/// and a later toggle discards any earlier target.
internal enum FullScreenRequest: Equatable, Sendable {
    case toggle
    case set(Bool)

    func target(current: Bool) -> Bool {
        switch self {
        case .toggle: return !current
        case .set(let enabled): return enabled
        }
    }

    /// One transaction code per browser turn. The DOM reports the confirmed state.
    var webCode: Int32 {
        switch self {
        case .toggle: return 1
        case .set(true): return 2
        case .set(false): return 3
        }
    }
}

extension Runtime {
    internal func takeFullScreenRequest() -> FullScreenRequest? {
        let target = takeSetFullScreen()
        let toggle = toggleFullScreenRequested
        toggleFullScreenRequested = false
        slice2State.toggleFullScreenRequested = false
        if let target { return .set(target) }
        return toggle ? .toggle : nil
    }

    #if os(Windows) || os(Linux)
    /// Placement can be unavailable on Wayland. Window flags are independent
    /// of global placement and describe the compositor's confirmed state.
    internal func syncDesktopWindowMode(_ window: OpaquePointer) {
        #if os(Windows)
        let mode = rune_win_window_mode(window)
        #else
        let mode = rune_linux_window_mode(window)
        #endif
        setFullScreenState(mode & 1 != 0)
        setMaximizedState(mode & 2 != 0)
    }

    internal func applyDesktopFullScreen(_ window: OpaquePointer, explicit: FullScreenRequest? = nil) {
        syncDesktopWindowMode(window)
        guard let request = explicit ?? takeFullScreenRequest(),
              request.target(current: isFullScreen()) != isFullScreen() else { return }
        #if os(Windows)
        rune_win_toggle_fullscreen(window)
        #else
        rune_linux_toggle_fullscreen(window)
        #endif
        syncDesktopWindowMode(window)
    }
    #endif
}

#if os(macOS)
internal protocol AppKitFullScreenRuntime {
    @MainActor func setHostedFullScreenState(_ state: MacOSFullScreenState)
    @MainActor func applyAppKitFullScreen(_ window: NSWindow?)
}

extension Runtime: AppKitFullScreenRuntime {
    @MainActor internal func setHostedFullScreenState(_ state: MacOSFullScreenState) {
        sync2921.hostedFullScreenState = state
    }

    @MainActor internal func applyAppKitFullScreen(_ window: NSWindow?) {
        guard let window, let request = takeFullScreenRequest(), !(window is NSPanel) else { return }
        // During a transition chrome changes ahead of the style mask.
        let reported = isFullScreen()
        guard request.target(current: reported) != reported else { return }
        window.toggleFullScreen(nil)
    }
}
#endif
