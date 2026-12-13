#if !os(WASI)
import Foundation
#if os(macOS)
import AppKit
#endif

/// Every window remembers the last system value it actually used. A sibling
/// may have refreshed the process cache before this window's observer runs.
@MainActor
final class MacSystemAppearanceWatch {
    static let changed = Notification.Name("AppleInterfaceThemeChangedNotification")

    private let center: NotificationCenter
    private var token: NSObjectProtocol?
    private let read: @MainActor () -> Bool
    private let refreshWindow: @MainActor (Bool) -> Void
    private var previous: Bool
    #if os(macOS)
    private var appObservation: NSKeyValueObservation?

    convenience init(refresh: @escaping @MainActor (Bool) -> Void) {
        self.init(center: DistributedNotificationCenter.default(), queue: .main, read: {
            MacOSAppearanceBridge.systemDark()
        }, refresh: refresh)
        // No old or new values are needed. During frame replacement AppKit
        // can supply NSNull here, even for a non-optional appearance.
        appObservation = NSApplication.shared.observe(\.effectiveAppearance, options: []) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }
    #endif

    init(center: NotificationCenter, queue: OperationQueue? = nil, read: @escaping @MainActor () -> Bool,
         refresh: @escaping @MainActor (Bool) -> Void) {
        self.center = center
        self.read = read
        self.previous = read()
        self.refreshWindow = refresh
        token = center.addObserver(forName: Self.changed, object: nil, queue: queue) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        let next = read()
        guard next != previous else { return }
        previous = next
        refreshWindow(next)
    }

    isolated deinit {
        if let token { center.removeObserver(token) }
        #if os(macOS)
        appObservation?.invalidate()
        #endif
    }
}
#endif
