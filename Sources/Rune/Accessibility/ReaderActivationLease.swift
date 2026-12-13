import Foundation

/// Opening the desktop bridge is owed once, after a drawable frame succeeds.
/// Platform paths that already have a reader use the eager state.
internal enum ReaderAdapterStart {
    case made, afterFirstFrame

    mutating func claim(firstFrameReady: Bool) -> Bool {
        guard self == .afterFirstFrame, firstFrameReady else { return false }
        self = .made
        return true
    }
}

/// Cached UI Automation providers may outlive a WM_GETOBJECT call. Only
/// arm a timer for the first grace interval. A client that remains attached
/// is checked again on an ordinary application turn, without an idle tick.
internal enum WindowsReaderProbe: Equatable {
    static let grace = 10.0
    static let recheck = 30.0

    case inactive
    case armed(due: Double)
    case listening(next: Double)

    var deadline: Double? {
        if case .armed(let due) = self { return due }
        return nil
    }

    mutating func requested(at now: Double) { self = .armed(due: now + Self.grace) }

    func isDue(at now: Double) -> Bool {
        switch self {
        case .inactive: return false
        case .armed(let due), .listening(let due): return now >= due
        }
    }

    mutating func probed(at now: Double, remainsActive: Bool) {
        self = remainsActive ? .listening(next: now + Self.recheck) : .inactive
    }
}

/// AppKit can query a view directly even without AXManualAccessibility or
/// AXEnhancedUserInterface set on the application. Attribute queries renew
/// that view's lease, without taking ownership of any other window's tree.
internal enum DirectViewLease: Equatable {
    static let interval = 30.0
    case inactive
    case leased(due: Double)
    case heldByWorkspace(next: Double)

    var deadline: Double? {
        if case .leased(let due) = self { return due }
        return nil
    }

    mutating func activate(at now: Double) {
        if self == .inactive { self = .leased(due: now + Self.interval) }
    }

    mutating func workspaceChanged(at now: Double) {
        if case .heldByWorkspace = self { self = .leased(due: now) }
    }

    /// Check only when due. Workspace-owned demand has priority over direct
    /// view reads, then a recent query can renew only the remaining interval.
    mutating func expired(at now: Double, workspaceActive: @autoclosure () -> Bool,
                          elapsed: @autoclosure () -> Double?) -> Bool {
        switch self {
        case .inactive: return false
        case .leased(let due), .heldByWorkspace(let due): guard now >= due else { return false }
        }
        if workspaceActive() {
            self = .heldByWorkspace(next: now + Self.interval)
            return false
        }
        if let elapsed = elapsed(), elapsed < Self.interval {
            self = .leased(due: now + (Self.interval - max(0, elapsed)))
            return false
        }
        self = .inactive
        return true
    }
}

/// UIA and AppKit callbacks can run off the window thread. Expose a
/// timestamp only, so client queries cannot retain a window or its state.
internal final class AccessibilityQueryClock: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: Double?

    func note(at now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.withLock { latest = max(now, latest ?? now) }
    }

    func elapsed(at now: Double) -> Double? {
        lock.withLock { latest.map { max(0, now - $0) } }
    }
}
