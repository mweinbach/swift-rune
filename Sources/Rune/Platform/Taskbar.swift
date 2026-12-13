import Foundation
#if os(macOS)
import AppKit
#elseif os(WASI) && RUNE_BROWSER_TEXT
import CRuneDesktopText
#endif

/// Overrides the fallback desktop file identity for Linux shell badges.
public func setLinuxDesktopId(_ id: String) {
    #if os(Linux)
    LinuxTaskbar.shared.setDesktopID(id)
    #endif
}

/// Elect one session-bus publisher for all processes sharing the same Linux desktop identity.
public func setLinuxMultiprocessAggregation(_ enabled: Bool) {
    #if os(Linux)
    LinuxTaskbar.shared.setMultiprocess(enabled)
    #endif
}

public enum AppBadgeError: Error, LocalizedError, Sendable, Equatable {
    case unsupported
    case notMainThread
    case noApplication

    public var errorDescription: String? {
        switch self {
        case .unsupported: return "App-wide badge is unsupported on this platform"
        case .notMainThread: return "setAppBadge must be called on the main thread"
        case .noApplication: return "NSApplication has not been initialized yet"
        }
    }
}

/// Set the app badge independently of the open windows. Passing zero hides it.
/// On macOS nil restores the sum of the per-window counts. On the web nil clears
/// the badge. The browser may reject a queued badge change asynchronously.
public func setAppBadge(_ count: UInt32?) throws {
    #if os(macOS)
    guard Thread.isMainThread else { throw AppBadgeError.notMainThread }
    try MainActor.assumeIsolated {
        guard NSApp != nil else { throw AppBadgeError.noApplication }
        MacTaskbar.setAppOverride(count)
    }
    #elseif os(WASI) && RUNE_BROWSER_TEXT
    guard rune_browser_app_badge(count ?? 0) != 0 else { throw AppBadgeError.unsupported }
    #else
    throw AppBadgeError.unsupported
    #endif
}

internal struct DockBadgeState {
    private var windows: [UInt64: UInt32] = [:]
    private(set) var appOverride: UInt32?

    var windowAggregate: UInt32 {
        windows.values.reduce(0) { sum, next in
            let (value, overflow) = sum.addingReportingOverflow(next)
            return overflow ? .max : value
        }
    }

    var effectiveCount: UInt32 { appOverride ?? windowAggregate }

    static func label(for count: UInt32) -> String? { count == 0 ? nil : String(count) }

    mutating func setWindowCount(_ id: UInt64, count: UInt32) -> UInt32? {
        windows[id] = count == 0 ? nil : count
        return appOverride == nil ? windowAggregate : nil
    }

    mutating func removeWindow(_ id: UInt64) -> UInt32? {
        let before = effectiveCount
        guard windows.removeValue(forKey: id) != nil else { return nil }
        let after = effectiveCount
        return after == before ? nil : after
    }

    mutating func setAppOverride(_ count: UInt32?) -> UInt32 {
        appOverride = count
        return effectiveCount
    }
}

#if os(macOS)
@MainActor
internal final class MacTaskbar {
    private static var badges = DockBadgeState()
    private var active = true
    private var id: UInt64 { UInt64(UInt(bitPattern: ObjectIdentifier(self))) }

    func set(_ state: TaskbarState) {
        guard active else { return }
        if let count = Self.badges.setWindowCount(id, count: state.count) {
            TaskbarState.applyDockBadge(totalCount: count)
        }
    }

    func close() {
        guard active else { return }
        active = false
        if let count = Self.badges.removeWindow(id) {
            TaskbarState.applyDockBadge(totalCount: count)
        }
    }

    static func setAppOverride(_ count: UInt32?) {
        TaskbarState.applyDockBadge(totalCount: badges.setAppOverride(count))
    }
}
#endif
