import Foundation

extension AndroidMachine {
    /// Matches the action IDs shared by NativeActivity and embedded views.
    static func clockChangeKind(_ raw: Int32) -> ClockChangeKind? {
        switch raw {
        case 0: .timeZoneChanged
        case 1: .systemClockAdjusted
        case 2: .significantTimeChange
        default: nil
        }
    }
}

/// Native overlays can outlive every visible application window. Keep weak
/// deliveries for their independent runtimes, including temporarily hidden
/// panels with pending wall-clock timers.
final class NativeOverlayClock: @unchecked Sendable {
    private typealias Sink = @MainActor @Sendable (ClockChangeKind) -> Void
    private let lock = NSLock()
    private var sinks: [UUID: Sink] = [:]
    private static let registry = NativeOverlayClock()

    final class Registration {
        fileprivate let id = UUID()
        deinit {
            let registry = NativeOverlayClock.registry
            registry.lock.withLock { registry.sinks[id] = nil }
        }
    }

    static func register(_ handler: @escaping @MainActor @Sendable (ClockChangeKind) -> Void) -> Registration {
        let token = Registration()
        registry.lock.withLock { registry.sinks[token.id] = handler }
        return token
    }

    @MainActor static func notify(_ kind: ClockChangeKind) {
        // A callback may open or close a panel, so dispatch outside the lock.
        let pending = registry.lock.withLock { Array(registry.sinks.values) }
        for deliver in pending { deliver(kind) }
    }
}
