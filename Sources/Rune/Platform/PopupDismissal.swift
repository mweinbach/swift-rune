import Foundation

/// AppKit reposts the click that dismisses an NSMenu. Reopening the same anchor on that
/// press makes the menu impossible to close. Compare window coordinates before routing it.
internal struct PopupDismissal {
    struct Bounds {
        let minX: Double
        let maxX: Double
        let minY: Double
        let maxY: Double
        let flipped: Bool

        init?(x0: Double, y0: Double, x1: Double, y1: Double, flipped: Bool) {
            guard x0.isFinite, y0.isFinite, x1.isFinite, y1.isFinite, x0 != x1, y0 != y1 else { return nil }
            minX = min(x0, x1)
            maxX = max(x0, x1)
            minY = min(y0, y1)
            maxY = max(y0, y1)
            self.flipped = flipped
        }

        func contains(x: Double, y: Double) -> Bool {
            guard x >= minX && x < maxX else { return false }
            return flipped ? y > minY && y <= maxY : y >= minY && y < maxY
        }
    }

    struct Press: Sendable {
        let window: Int
        let number: Int
        let timestamp: Double
        let x: Double
        let y: Double

        func sameStamp(as other: Self?) -> Bool {
            guard let other else { return false }
            return window == other.window && number == other.number && timestamp == other.timestamp
        }
    }

    struct Anchor {
        let window: Int
        let bounds: Bounds
        let uptime: Double
        let closeNumber: Int?

        init(window: Int, bounds: Bounds, uptime: Double, opened: Press?, closed: Press?) {
            self.window = window
            self.bounds = bounds
            self.uptime = uptime
            if let closed, closed.window == window, closed.number != 0, !closed.sameStamp(as: opened) {
                closeNumber = closed.number
            } else {
                closeNumber = nil
            }
        }

        func matches(_ press: Press) -> Bool {
            guard press.window == window, bounds.contains(x: press.x, y: press.y) else { return false }
            if press.number == closeNumber { return true }
            return press.timestamp.isFinite && press.timestamp > 0 && uptime.isFinite && press.timestamp <= uptime
        }
    }

    enum Decision { case idle, suppress, passAndDisarm }
    var pending: Anchor?

    func peek(_ press: Press) -> Decision {
        guard let pending else { return .idle }
        return pending.matches(press) ? .suppress : .passAndDisarm
    }

    mutating func step(_ press: Press) -> Decision {
        defer { pending = nil }
        return peek(press)
    }
}

#if os(macOS)
import AppKit

extension PopupDismissal.Press {
    @MainActor init?(_ event: NSEvent?) {
        guard let event, event.type == .leftMouseDown else { return nil }
        let point = event.locationInWindow
        self.init(window: event.windowNumber, number: event.eventNumber, timestamp: event.timestamp,
                  x: Double(point.x), y: Double(point.y))
    }
}

extension PopupDismissal.Anchor {
    @MainActor init?(view: NSView, anchor: PopupShowAnchor, opened: PopupDismissal.Press?) {
        guard let window = view.window, window.isVisible, window.windowNumber > 0,
              case .rect(let rect) = anchor, rect.width > 0, rect.height > 0,
              [rect.left, rect.top, rect.right, rect.bottom].allSatisfy({ $0.isFinite }) else { return nil }
        let first = view.convert(NSPoint(x: CGFloat(rect.left), y: CGFloat(rect.top)), to: nil)
        let last = view.convert(NSPoint(x: CGFloat(rect.right), y: CGFloat(rect.bottom)), to: nil)
        guard let bounds = PopupDismissal.Bounds(x0: first.x, y0: first.y, x1: last.x, y1: last.y,
                                                 flipped: view.isFlipped) else { return nil }
        self.init(window: window.windowNumber, bounds: bounds, uptime: ProcessInfo.processInfo.systemUptime,
                  opened: opened, closed: PopupDismissal.Press(NSApp.currentEvent))
    }
}

@MainActor
internal enum MacPopupDismissal {
    private static var pending = PopupDismissal()
    private static var monitor: Any?

    /// The overlay's click observer may run before the consuming monitor.
    static func willSuppress(_ event: NSEvent) -> Bool {
        guard monitor != nil, let press = PopupDismissal.Press(event) else { return false }
        return pending.peek(press) == .suppress
    }

    static func clear(for window: Int? = nil) {
        guard let anchor = pending.pending, window == nil || anchor.window == window else { return }
        pending.pending = nil
        unwatchWhenIdle()
    }

    private static func unwatchWhenIdle() {
        DispatchQueue.main.async {
            guard pending.pending == nil, let token = monitor else { return }
            NSEvent.removeMonitor(token)
            monitor = nil
        }
    }

    static func suppressRepost(_ anchor: PopupDismissal.Anchor) {
        let queued = NSApp.nextEvent(matching: .leftMouseDown, until: nil, inMode: .default, dequeue: false)
        if let press = PopupDismissal.Press(queued), anchor.matches(press) {
            _ = NSApp.nextEvent(matching: .leftMouseDown, until: nil, inMode: .default, dequeue: true)
            clear()
            return
        }
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                nonisolated(unsafe) let local = event
                let consumed = MainActor.assumeIsolated {
                    guard let press = PopupDismissal.Press(local) else { return false }
                    let decision = pending.step(press)
                    if decision != .idle { unwatchWhenIdle() }
                    return decision == .suppress
                }
                return consumed ? nil : event
            }
        }
        if monitor != nil { pending.pending = anchor }
    }
}
#endif
