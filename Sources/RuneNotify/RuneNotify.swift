import Foundation

/// High-level notification service wrapping a `NotificationBackend`.
public final class NotificationService: Sendable {
    public let backend: any NotificationBackend

    public init(backend: any NotificationBackend = PlatformDefaultNotificationBackend.shared) {
        self.backend = backend
    }

    /// Installs the mobile delegate or begins a background Linux permission probe.
    /// Call before launching to receive notification taps that start the app.
    public func prepare() { backend.prepare() }

    /// Observes future permission changes. Use `permission` to read the current snapshot.
    public func onPermissionChange(_ handler: @escaping NotificationPermissionHandler) {
        backend.setPermissionChangeHandler(handler)
    }

    public func clearPermissionChangeHandler() {
        backend.setPermissionChangeHandler(nil)
    }

    /// Sets the iOS app icon count, returning whether the request was dispatched.
    @discardableResult public func setBadge(_ count: UInt32) -> Bool { backend.setBadge(count) }

    @discardableResult public func clearBadge() -> Bool { setBadge(0) }

    /// Bounds in-process Windows toast activation handles. Other hosts return zero.
    @discardableResult public func setClickRetention(_ limit: Int) -> Int { backend.setClickRetention(limit) }

    /// Whether notifications can be posted in the current process environment.
    public var isAvailable: Bool {
        backend.isAvailable
    }

    /// Whether the application is currently active and focused.
    public var isAppFocused: Bool {
        backend.isAppFocused
    }

    /// Reads the system's notification permission for this app without prompting the user or
    /// posting a notification (`rune_notify::permission`).
    public func permission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        backend.permission(completion)
    }

    /// Async convenience wrapper around `permission(_:)`.
    public func permission() async -> NotificationPermission {
        await withCheckedContinuation { continuation in
            backend.permission { status in
                continuation.resume(returning: status)
            }
        }
    }

    /// Asks the user for notification permission without posting a notification
    /// (`rune_notify::request_permission`).
    public func requestPermission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        backend.requestPermission(completion)
    }

    /// Async convenience wrapper around `requestPermission(_:)`.
    public func requestPermission() async -> NotificationPermission {
        await withCheckedContinuation { continuation in
            backend.requestPermission { status in
                continuation.resume(returning: status)
            }
        }
    }

    /// Registers an application identity (no-op on Apple platforms where identity comes from the bundle).
    public func register(_ identity: NotificationIdentity) {
        _ = backend.register(identity)
    }

    /// Registers an application identity, returning `Result` parity with upstream `rune-notify::register`.
    @discardableResult
    public func registerWithResult(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        backend.register(identity)
    }

    /// Adopts a pre-registered application identity (no-op on Apple platforms).
    public func adopt(_ identity: NotificationIdentity) {
        _ = backend.adopt(identity)
    }

    /// Adopts a pre-registered application identity, returning `Result` parity with upstream `rune-notify::adopt`.
    @discardableResult
    public func adoptWithResult(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        backend.adopt(identity)
    }

    /// Parses an activation URL (`<scheme>://notification/<id>?...`) into a click when supported.
    public func clickFromURL(_ url: String) -> NotificationClick? {
        backend.clickFromURL(url)
    }

    /// Serves toast activations for `clsid` on Windows; no-op returning `.success(())` elsewhere.
    @discardableResult
    public func serveActivations(_ clsid: String) -> Result<Void, NotificationError> {
        backend.serveActivations(clsid)
    }

    /// Waits up to `timeout` for a COM activation for `clsid` on Windows; returns `nil` elsewhere.
    public func waitActivation(_ clsid: String, timeout: TimeInterval) -> NotificationClick? {
        backend.waitActivation(clsid, timeout: timeout)
    }

    /// Posts a notification, returning `false` if unavailable.
    @discardableResult
    public func post(_ notification: Notification) -> Bool {
        backend.post(notification)
    }

    /// Removes delivered and pending notifications with the given identifiers.
    public func remove(ids: [String]) {
        backend.remove(ids: ids)
    }

    /// Fetches notifications currently shown to the user. Backends without
    /// system history report the notifications still tracked in this process.
    public func delivered(_ completion: @escaping @Sendable ([DeliveredNotification]) -> Void) {
        backend.delivered(completion)
    }

    public func delivered() async -> [DeliveredNotification] {
        await withCheckedContinuation { continuation in
            delivered { continuation.resume(returning: $0) }
        }
    }

    public func removeGroup(_ group: String) {
        guard !group.isEmpty else { return }
        backend.removeGroup(group)
    }

    /// Installs a callback invoked when the user clicks a notification or action.
    public func onClick(_ handler: @escaping @Sendable (NotificationClick) -> Void) {
        backend.setClickHandler(handler)
    }

    /// Clears the click callback.
    public func clearClickHandler() {
        backend.setClickHandler(nil)
    }

    /// Brings the application's main window forward and activates the app.
    public func bringToFront() {
        backend.bringToFront()
    }
}

/// Top-level convenience namespace matching upstream `rune-notify`.
public enum RuneNotify {
    public typealias Permission = NotificationPermission
    public static let shared = NotificationService(backend: PlatformDefaultNotificationBackend.shared)

    public static let defaultClickRetention = 256
    public static let maxClickRetention = 4096
    public static let maxImageBytes = NotificationImage.maxBytes
    public static let maxImageDimension = NotificationImage.maxDimension

    public static func prepare() { shared.prepare() }
    public static func onPermissionChange(_ handler: @escaping NotificationPermissionHandler) {
        shared.onPermissionChange(handler)
    }

    public static func clearPermissionChangeHandler() { shared.clearPermissionChangeHandler() }
    public static func clearClickHandler() { shared.clearClickHandler() }

    @discardableResult public static func setBadge(_ count: UInt32) -> Bool { shared.setBadge(count) }
    @discardableResult public static func clearBadge() -> Bool { shared.clearBadge() }
    @discardableResult public static func setClickRetention(_ limit: Int) -> Int { shared.setClickRetention(limit) }

    public static var isAvailable: Bool { shared.isAvailable }
    public static var isAppFocused: Bool { shared.isAppFocused }

    public static func permission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        shared.permission(completion)
    }

    public static func permission() async -> NotificationPermission {
        await shared.permission()
    }

    public static func requestPermission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        shared.requestPermission(completion)
    }

    public static func requestPermission() async -> NotificationPermission {
        await shared.requestPermission()
    }

    public static func register(_ identity: NotificationIdentity) {
        shared.register(identity)
    }

    @discardableResult
    public static func registerWithResult(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        shared.registerWithResult(identity)
    }

    public static func adopt(_ identity: NotificationIdentity) {
        shared.adopt(identity)
    }

    @discardableResult
    public static func adoptWithResult(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        shared.adoptWithResult(identity)
    }

    public static func clickFromURL(_ url: String) -> NotificationClick? {
        shared.clickFromURL(url)
    }

    @discardableResult
    public static func serveActivations(_ clsid: String) -> Result<Void, NotificationError> {
        shared.serveActivations(clsid)
    }

    public static func waitActivation(_ clsid: String, timeout: TimeInterval) -> NotificationClick? {
        shared.waitActivation(clsid, timeout: timeout)
    }

    @discardableResult
    public static func post(_ notification: Notification) -> Bool {
        shared.post(notification)
    }

    public static func remove(ids: [String]) {
        shared.remove(ids: ids)
    }

    public static func delivered(_ completion: @escaping @Sendable ([DeliveredNotification]) -> Void) {
        shared.delivered(completion)
    }

    public static func delivered() async -> [DeliveredNotification] { await shared.delivered() }
    public static func removeGroup(_ group: String) { shared.removeGroup(group) }

    public static func onClick(_ handler: @escaping @Sendable (NotificationClick) -> Void) {
        shared.onClick(handler)
    }

    public static func bringToFront() {
        shared.bringToFront()
    }
}
