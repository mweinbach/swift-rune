import Foundation

/// A non-consuming global mouse or trackpad event.
public enum DesktopPointerKind: Sendable, Hashable {
    case move
    case down(PointerButton)
    case up(PointerButton)
}

/// Global logical points measured right and down from the primary
/// display's top-left. Secondary displays can have negative coordinates.
public struct DesktopPointerEvent: Equatable, Sendable {
    public var x, y: Float
    public var kind: DesktopPointerKind

    public init(x: Float, y: Float, kind: DesktopPointerKind) {
        self.x = x
        self.y = y
        self.kind = kind
    }

    public static func moveTo(_ x: Float, _ y: Float) -> Self { Self(x: x, y: y, kind: .move) }
    public static func down(_ x: Float, _ y: Float, _ button: PointerButton) -> Self {
        Self(x: x, y: y, kind: .down(button))
    }
    public static func up(_ x: Float, _ y: Float, _ button: PointerButton) -> Self {
        Self(x: x, y: y, kind: .up(button))
    }

    public var position: (Float, Float) { (x, y) }
    public var button: PointerButton? {
        switch kind {
        case .move: nil
        case .up(let button), .down(let button): button
        }
    }
}

public enum DesktopPointerError: Error, Sendable, Equatable, CustomStringConvertible {
    case unsupported, permissionDenied, notRunning
    case backend(String)

    public var description: String {
        switch self {
        case .unsupported: "desktop pointer observation is unsupported on this platform or session"
        case .permissionDenied: "permission denied to observe global desktop pointer events"
        case .notRunning: "desktop pointer observation requires a running native Rune event loop"
        case .backend(let detail): "desktop pointer backend error: " + detail
        }
    }
}

/// Keep this token alive while observing. Releasing the last subscription
/// removes the system monitor. Cancellation is safe inside the callback.
public final class DesktopPointerSubscription: Sendable {
    private let remove: @Sendable () -> Void
    init(_ remove: @escaping @Sendable () -> Void) { self.remove = remove }
    /// An observer may cancel itself. Cancellation on a different thread
    /// waits for an in-progress callback and its captures to be released.
    public func cancel() { remove() }
    deinit { cancel() }
}

/// Checks platform support independently of event-loop state and permissions.
/// Linux supports observation in an X11 session. Wayland and XWayland do
/// not expose a global pointer stream.
public func desktopPointerSupported() -> Bool {
    #if os(Windows) || os(macOS)
    true
    #elseif os(Linux)
    DesktopPointerMapping.supportsX11(wayland: DesktopPointerHub.shared.wayland,
                                      environment: ProcessInfo.processInfo.environment)
    #else
    false
    #endif
}

/// Observe movement and mouse-button transitions across the desktop without
/// consuming the events. Start from a running native app and keep the returned
/// token alive. Callbacks run on the event-loop thread, so keep them brief.
/// X11 and Windows may coalesce movement when the event queue fills.
public func observeDesktopPointer(
    _ onEvent: @escaping @Sendable (DesktopPointerEvent) throws -> Void
) throws(DesktopPointerError) -> DesktopPointerSubscription {
    try subscribeDesktopPointer(onEvent)
}

extension AppHandle {
    /// The same global observation as the free function observeDesktopPointer.
    public func observeDesktopPointer(
        _ onEvent: @escaping @Sendable (DesktopPointerEvent) throws -> Void
    ) throws(DesktopPointerError) -> DesktopPointerSubscription {
        try subscribeDesktopPointer(onEvent)
    }
}

private func subscribeDesktopPointer(
    _ callback: @escaping @Sendable (DesktopPointerEvent) throws -> Void
) throws(DesktopPointerError) -> DesktopPointerSubscription {
    #if os(Windows) || os(macOS) || os(Linux)
    guard desktopPointerSupported() else { throw .unsupported }
    return try DesktopPointerHub.shared.subscribe(callback)
    #else
    throw .unsupported
    #endif
}

enum DesktopPointerMapping {
    static func supportsX11(wayland: Bool, environment env: [String: String]) -> Bool {
        func read(_ key: String) -> String {
            (env[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !wayland, !read("DISPLAY").isEmpty else { return false }
        switch read("XDG_SESSION_TYPE").lowercased() {
        case "x11": return true
        case "wayland": return false
        default: return read("WAYLAND_DISPLAY").isEmpty
        }
    }

    static func macButton(_ number: Int) -> PointerButton {
        switch number {
        case 0: .primary
        case 1: .secondary
        case 2: .middle
        case 3: .back
        case 4: .forward
        default: .other(UInt16(truncatingIfNeeded: number))
        }
    }

    static func x11Button(_ detail: UInt32) -> PointerButton? {
        switch detail {
        case 0, 4...7: nil
        case 1: .primary
        case 2: .middle
        case 3: .secondary
        case 8: .back
        case 9: .forward
        default: .other(UInt16(truncatingIfNeeded: detail))
        }
    }

    static func windows(_ message: UInt32, _ data: UInt32) -> DesktopPointerKind? {
        let button: PointerButton
        switch message {
        case 0x200: return .move
        case 0x201, 0x202: button = .primary
        case 0x204, 0x205: button = .secondary
        case 0x207, 0x208: button = .middle
        case 0x20b, 0x20c:
            switch data >> 16 {
            case 1: button = .back
            case 2: button = .forward
            default: button = .other(UInt16(data >> 16))
            }
        default: return nil
        }
        switch message {
        case 0x201, 0x204, 0x207, 0x20b: return .down(button)
        default: return .up(button)
        }
    }

    static func appKit(x: Double, y: Double, top: Double, kind: DesktopPointerKind) -> DesktopPointerEvent {
        DesktopPointerEvent(x: Float(x), y: Float(top - y), kind: kind)
    }
}

struct DesktopPointerMetrics: Sendable {
    var origin: (Int32, Int32) = (0, 0)
    var scale = 1.0

    init(displays: [DisplayInfo] = []) {
        if let primary = displays.first(where: { $0.primary }) ?? displays.first {
            origin = primary.position
            if primary.scale.isFinite && primary.scale > 0 { scale = primary.scale }
        }
    }

    func event(_ x: Int32, _ y: Int32, _ kind: DesktopPointerKind) -> DesktopPointerEvent {
        let factor = scale.isFinite && scale > 0 ? scale : 1
        return DesktopPointerEvent(x: Float((Double(x) - Double(origin.0)) / factor),
                                   y: Float((Double(y) - Double(origin.1)) / factor), kind: kind)
    }
}
