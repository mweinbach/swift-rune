// crates/rune/src/window/handle{,/requests}.rs

/// Native identifiers borrowed during a call to WindowHandle.withRawHandle.
/// Never destroy a borrowed object or use a pointer after the callback returns.
public enum RawWindowHandle: Equatable {
    case appKit(nsView: UnsafeMutableRawPointer)
    case win32(hwnd: UnsafeMutableRawPointer)
    case xlib(window: UInt)
    case wayland(surface: OpaquePointer)
}

/// The display that owns the window. Keep Wayland proxies and event queues
/// on this connection. Do not disconnect the display or take over its reads.
public enum RawDisplayHandle: Equatable {
    case appKit
    case windows
    case xlib(display: OpaquePointer, screen: Int32)
    case wayland(display: OpaquePointer)
}

struct NativeWindowBorrow {
    let window: RawWindowHandle
    let display: RawDisplayHandle
    let raise: () -> Bool
}

extension WindowHandle {
    /// Call on the UI thread while the window is bound. Headless and web
    /// windows have no native handle. The callback may call other handle APIs.
    public func withRawHandle<R>(_ use: (RawWindowHandle) throws -> R) throws -> R {
        guard let borrowed = borrowNativeWindow() else { throw WindowHandleError.closed }
        return try withExtendedLifetime(borrowed) { try use(borrowed.window) }
    }

    /// Register cleanup for any attached protocol objects before app display shutdown.
    public func withRawDisplayHandle<R>(_ use: (RawDisplayHandle) throws -> R) throws -> R {
        guard let borrowed = borrowNativeWindow() else { throw WindowHandleError.closed }
        return try withExtendedLifetime(borrowed) { try use(borrowed.display) }
    }

    /// Bring a visible macOS or Windows window forward without moving focus.
    @discardableResult
    public func raise() -> Bool { !isClosed && (borrowNativeWindow()?.raise() ?? false) }
}
