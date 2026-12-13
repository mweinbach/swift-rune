import Foundation
import RuneMotion

/// The embedded surface shares a bounded retry budget for timeout and
/// outdated-buffer failures, independent of the window system.
public typealias EmbedSurfaceHealth = AndroidEmbedSurfaceHealth
public typealias EmbedSurfaceEvent = AndroidEmbedSurfaceEvent
public typealias EmbedSurfaceMissed = AndroidSurfaceMissed

/// Surface dimensions in device pixels and their exact logical equivalent.
/// A zero or non-finite dimension suspends the surface without configuring
/// a zero-sized swap chain or introducing non-finite coordinates into layout.
public struct EmbedViewport: Sendable, Equatable {
    public let width: UInt32
    public let height: UInt32
    public let logical: Vec2
    public let scale: Float
    public let suspended: Bool

    public init(_ viewport: Vec2, scale: Float, maxDimension: UInt32) {
        let s = scale.isFinite ? max(1, scale) : 1
        let limit = max(1, maxDimension)
        func pixels(_ points: Float) -> UInt32 {
            guard points.isFinite, points > 0 else { return 1 }
            let rounded = (points * s).rounded()
            guard rounded < Float(limit) else { return limit }
            return max(1, UInt32(rounded))
        }
        width = pixels(viewport.x)
        height = pixels(viewport.y)
        logical = Vec2(Float(width) / s, Float(height) / s)
        self.scale = s
        suspended = !viewport.x.isFinite || !viewport.y.isFinite || viewport.x <= 0 || viewport.y <= 0
    }
}

public struct EmbedSurfaceError: Error, Equatable, Sendable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) { self.description = description }
}

/// Native display connection owned by the embedding application.
public enum EmbedDisplayHandle: Equatable {
    case windows
    case xlib(display: OpaquePointer?, screen: Int32 = 0)
    case xcb(connection: OpaquePointer?, screen: Int32 = 0)
    case wayland(display: OpaquePointer?)

    var name: String {
        switch self {
        case .windows: return "Windows"
        case .xlib: return "Xlib"
        case .xcb: return "Xcb"
        case .wayland: return "Wayland"
        }
    }
}

/// Host-owned drawable. Rune neither pumps events nor destroys this window.
public enum EmbedWindowHandle: Equatable {
    case win32(hwnd: UnsafeMutableRawPointer?, hinstance: UnsafeMutableRawPointer? = nil)
    case xlib(window: UInt)
    case xcb(window: UInt32)
    case wayland(surface: OpaquePointer?)

    var name: String {
        switch self {
        case .win32: return "Win32"
        case .xlib: return "Xlib"
        case .xcb: return "Xcb"
        case .wayland: return "Wayland"
        }
    }
}

enum EmbedDesktopPlatform: Equatable {
    case windows
    case unix
}

struct EmbedNativeTarget: Equatable {
    enum Kind: Int32 {
        case win32 = 1, xlib, xcb, wayland, android
    }
    let kind: Kind
    let display: OpaquePointer?
    let screen: Int32
    let window: UInt

    init(platform: EmbedDesktopPlatform, display: EmbedDisplayHandle, window: EmbedWindowHandle) throws {
        switch (platform, display, window) {
        case (.windows, .windows, .win32(let hwnd, _)):
            guard let hwnd else { throw EmbedSurfaceError("invalid Win32 window handle: null HWND") }
            self.init(kind: .win32, display: nil, screen: 0, window: UInt(bitPattern: hwnd))
        case (.unix, .xlib(let pointer, let screen), .xlib(let id)):
            guard let pointer else { throw EmbedSurfaceError("invalid Xlib display handle: null Display pointer") }
            guard id != 0 else { throw EmbedSurfaceError("invalid Xlib window handle: window ID is 0") }
            self.init(kind: .xlib, display: pointer, screen: screen, window: id)
        case (.unix, .xcb(let pointer, let screen), .xcb(let id)):
            guard let pointer else { throw EmbedSurfaceError("invalid Xcb display handle: null xcb_connection_t pointer") }
            guard id != 0 else { throw EmbedSurfaceError("invalid Xcb window handle: window ID is 0") }
            self.init(kind: .xcb, display: pointer, screen: screen, window: UInt(id))
        case (.unix, .wayland(let pointer), .wayland(let surface)):
            guard let pointer, let surface else { throw EmbedSurfaceError("invalid Wayland display or surface handle") }
            self.init(kind: .wayland, display: pointer, screen: 0, window: UInt(bitPattern: surface))
        default:
            let expected = platform == .windows
                ? "Windows: expected (Windows, Win32)" : "Unix: expected matching Xlib, Xcb, or Wayland pair"
            throw EmbedSurfaceError(
                "unsupported desktop window handles for \(expected), got (\(display.name), \(window.name))"
            )
        }
    }

    init(nativeWindow: UnsafeMutableRawPointer?) throws {
        guard let nativeWindow else { throw EmbedSurfaceError("invalid Android surface: null ANativeWindow") }
        self.init(kind: .android, display: nil, screen: 0, window: UInt(bitPattern: nativeWindow))
    }

    private init(kind: Kind, display: OpaquePointer?, screen: Int32, window: UInt) {
        self.kind = kind
        self.display = display
        self.screen = screen
        self.window = window
    }
}
