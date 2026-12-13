#if os(Linux) || os(Windows)
import Foundation
#if os(Linux)
import CRuneLinux
import CRuneDesktopServices
#else
import CRuneWin32
#endif

/// Native per-window pointer ownership. The shared negotiation maintains
/// separate requested and granted modes (X11 retries lock as confinement).
@MainActor
struct DesktopWindowPointer {
    private var grab = WindowPointerGrab()
    private var observing = false

    private static func apply(_ mode: CursorGrabTarget, to window: OpaquePointer) -> Result<Void, PointerPositionError> {
        let code: Int32
        switch mode {
        case .none: code = 0
        case .confined: code = 1
        case .locked: code = 2
        }
        #if os(Windows)
        let granted = rune_win_pointer_grab(window, code)
        #else
        let granted = rune_linux_is_x11()
            ? rune_linux_x11_pointer_grab(window, code)
            : rune_desktop_wayland_pointer_grab(rune_linux_id(window), code)
        #endif
        return granted != 0 ? .success(()) : .failure(.unsupported)
    }

    private static func observe(_ wanted: Bool, window: OpaquePointer) {
        #if os(Windows)
        _ = rune_win_raw_motion(window, wanted ? 1 : 0)
        #else
        if rune_linux_is_x11() {
            _ = rune_linux_x11_raw_motion(window, wanted ? 1 : 0)
        } else if wanted {
            _ = rune_desktop_wayland_relative_motion(
                rune_linux_id(window), rune_linux_wake_type(window), rune_linux_relative_motion)
        } else {
            _ = rune_desktop_wayland_relative_motion(rune_linux_id(window), 0, nil)
        }
        #endif
    }

    mutating func sync<S>(_ runtime: Runtime<S>, window: OpaquePointer, focused: Bool) {
        _ = grab.sync(runtime: runtime, focused: focused) { Self.apply($0, to: window) }
        let wants = focused && runtime.wantsRawPointerMotion
        if wants != observing {
            observing = wants
            Self.observe(wants, window: window)
        }
    }

    mutating func close(window: OpaquePointer) {
        if observing { Self.observe(false, window: window) }
        if grab.actual != .none { _ = Self.apply(.none, to: window) }
        self = Self()
    }
}
#endif
