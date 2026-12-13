import Foundation

/// Drops stale pointer presses queued during a blocking macOS window zoom toggle (`#2356`).
public struct MacOSZoomPressGuard: Equatable, Sendable {
    private var suppressUntilTimestamp: Double?

    public init() {}

    /// Marks the timestamp when a zoom toggle completed; any press timestamped at or before this
    /// instant is considered stale and dropped.
    public mutating func markZoomCompleted(at timestamp: Double) {
        if let existing = suppressUntilTimestamp {
            suppressUntilTimestamp = max(existing, timestamp)
        } else {
            suppressUntilTimestamp = timestamp
        }
    }

    /// Returns `true` if a pointer press timestamped at `eventTimestamp` should be dropped.
    public mutating func shouldDropPress(eventTimestamp: Double) -> Bool {
        guard let cutoff = suppressUntilTimestamp else { return false }
        if eventTimestamp <= cutoff {
            return true
        }
        suppressUntilTimestamp = nil
        return false
    }

    public mutating func reset() {
        suppressUntilTimestamp = nil
    }
}

#if os(macOS) && canImport(AppKit)
import AppKit

/// The input event AppKit is dispatching now, for the hosts' arrival stamps (`input::time::native`).
@MainActor
internal enum MacOSInputEvents {
    /// AppKit's current event when its type is the `kind` being dispatched; nil otherwise, so the
    /// input arrived now (`input::time::native(kind)`).
    static func current(_ kind: HostInputKind) -> NSEvent? {
        guard let event = NSApp?.currentEvent, matches(event.type, kind) else { return nil }
        return event
    }

    /// The arrival stamp for input of `kind` a view override received as `event` (AppKit's
    /// current event while it dispatches it): its timestamp when it is that kind, else AppKit's
    /// current event's when that is, else nil, so it arrived now (`native(kind)`).
    static func timestamp(_ kind: HostInputKind, _ event: NSEvent?) -> Double? {
        let matched = event.flatMap { matches($0.type, kind) ? $0 : nil } ?? current(kind)
        switch matched?.type {
        case .keyDown: InputTime.PersonInput.key.arrived()
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: InputTime.PersonInput.press.arrived()
        default: break
        }
        return matched?.timestamp
    }

    /// Whether an event of `type` is input of `kind` (`native`'s `matches`).
    static func matches(_ type: NSEvent.EventType, _ kind: HostInputKind) -> Bool {
        switch kind {
        case .keyPress, .keyRelease:
            return type == .keyDown || type == .keyUp || type == .flagsChanged
        case .pointer:
            switch type {
            case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
                 .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseExited:
                return true
            default:
                return false
            }
        case .wheel:
            return type == .scrollWheel
        case .magnify:
            return type == .magnify
        case .rotate:
            return type == .rotate
        case .smartMagnify:
            return type == .smartMagnify
        }
    }
}
#endif
