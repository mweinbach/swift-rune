// crates/rune/src/platform/macos/display_link_recovery.rs
import Foundation

/// Covers teardown independently of the pacing core. An idle display link
/// still owns native callbacks that must be detached on shutdown.
enum DisplayLinkAttachment: Sendable, Equatable {
    case attached
    case rebuilding
    case broken(status: Int32)
    case detached

    var failureStatus: Int32? {
        if case .broken(let status) = self { return status }
        return nil
    }

    enum Event {
        case rebuild(wasActive: Bool)
        case rebuilt(restart: Bool)
        case failed(status: Int32)
        case detach
    }

    enum Effect: Sendable, Equatable {
        case stopAndDetach
        case resetCore
        case create(restart: Bool)
        case clearFailure
        case restart
        case recordFailure(status: Int32)
    }

    mutating func step(_ event: Event) -> [Effect] {
        switch (self, event) {
        case (.detached, _), (.rebuilding, .rebuild), (.attached, .rebuilt), (.broken, .rebuilt):
            return []
        case let (.attached, .rebuild(active)):
            self = .rebuilding
            return [.stopAndDetach, .resetCore, .create(restart: active)]
        case let (.broken, .rebuild(active)):
            self = .rebuilding
            return [.resetCore, .create(restart: active)]
        case let (.rebuilding, .rebuilt(restart)):
            self = .attached
            return restart ? [.clearFailure, .restart] : [.clearFailure]
        case let (.attached, .failed(status)):
            self = .broken(status: status)
            return [.stopAndDetach, .resetCore, .recordFailure(status: status)]
        case let (_, .failed(status)):
            self = .broken(status: status)
            return [.recordFailure(status: status)]
        case (.attached, .detach):
            self = .detached
            return [.stopAndDetach]
        case (_, .detach):
            self = .detached
            return []
        }
    }
}

/// The process-wide failure cooldown prevents each window from repeatedly
/// requesting a new backend while the display is unavailable.
final class DisplayLinkFailures: @unchecked Sendable {
    static let shared = DisplayLinkFailures()
    static let cooldown = 1.0
    private let lock = NSLock()
    private var latest: (status: Int32, at: Double)?

    var status: Int32? { lock.withLock { latest?.status } }

    func record(_ status: Int32, now: Double) {
        lock.withLock { latest = (status, now) }
    }

    func clear() { lock.withLock { latest = nil } }

    func retryDue(at now: Double) -> Bool {
        lock.withLock { latest.map { now - $0.at >= Self.cooldown } ?? true }
    }
}

/// Sleep itself leaves an idle app asleep. Wake and reconfiguration queue
/// one main-thread recovery for active frames until the stale flag is taken.
final class DisplayWakeSignal: @unchecked Sendable {
    enum Notice: Sendable { case sleep, wake, reconfigured }

    private let lock = NSLock()
    private var running = false
    private var stale = false
    private var queued = false

    func setRunning(_ running: Bool) { lock.withLock { self.running = running } }

    @discardableResult
    func record(_ notice: Notice) -> Bool {
        lock.withLock {
            stale = true
            guard notice != .sleep, running, !queued else { return false }
            queued = true
            return true
        }
    }

    func takeStale() -> Bool {
        lock.withLock {
            defer { stale = false; queued = false }
            return stale
        }
    }
}

#if !os(WASI)
final class DisplayWakeObserver {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    init?(workspace: NotificationCenter?, application: NotificationCenter?,
          signal: DisplayWakeSignal, wake: @escaping @Sendable () -> Void) {
        func install(_ center: NotificationCenter, _ name: String, _ notice: DisplayWakeSignal.Notice) {
            let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { _ in
                if signal.record(notice) { wake() }
            }
            tokens.append((center, token))
        }
        if let workspace {
            install(workspace, "NSWorkspaceScreensDidSleepNotification", .sleep)
            install(workspace, "NSWorkspaceWillSleepNotification", .sleep)
            install(workspace, "NSWorkspaceScreensDidWakeNotification", .wake)
            install(workspace, "NSWorkspaceDidWakeNotification", .wake)
        }
        if let application {
            install(application, "NSApplicationDidChangeScreenParametersNotification", .reconfigured)
        }
        if tokens.isEmpty { return nil }
    }

    deinit {
        for (center, token) in tokens { center.removeObserver(token) }
    }
}
#endif
