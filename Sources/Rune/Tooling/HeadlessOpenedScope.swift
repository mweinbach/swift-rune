import Foundation

// Upstream keeps `open_window`'s queue per UI thread (`tooling::OpenedGuard`, d4cf8549d), so two
// headless runs never see each other's windows. Swift tests run headless pools concurrently on
// the cooperative pool, so a headless run scopes the queue to its task instead of sharing the
// process-global one (which the desktop event loop keeps using).
extension RuneMultiWindow {
    /// A per-run `openWindow` queue installed by headless entry points.
    internal final class OpenedScope: @unchecked Sendable {
        private let lock = NSLock()
        private var specs: [AnyWindowSpec] = []

        func append(_ spec: AnyWindowSpec) {
            lock.lock(); specs.append(spec); lock.unlock()
        }

        func drain() -> [AnyWindowSpec] {
            lock.lock(); defer { lock.unlock() }
            let out = specs
            specs.removeAll()
            return out
        }
    }

    @TaskLocal internal static var openedScope: OpenedScope?

    /// Runs `body` with a fresh task-scoped `openWindow` queue unless one is already installed.
    internal static func withOpenedScope<R>(_ body: () throws -> R) rethrows -> R {
        if openedScope != nil { return try body() }
        return try $openedScope.withValue(OpenedScope()) { try body() }
    }
}
