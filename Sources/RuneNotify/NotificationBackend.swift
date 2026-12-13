import Foundation

/// Cross-platform state lock backed by `NSLock`.
final class NotifyLock<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State

    init(initialState: State) {
        self.state = initialState
    }

    func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
}

/// Process-wide FIFO-bounded category registry (`CATEGORIES_MAX = 64` in upstream `mac.rs`).
///
/// The lock is held across creating a missing category and replacing the system center's whole
/// category set so concurrent threads do not drop one another's categories.
internal final class BoundedCategoryStore<Element>: @unchecked Sendable {
    internal static var defaultLimit: Int { 64 }

    private let lock = NSLock()
    private let limit: Int
    private var entries: [(id: String, element: Element)] = []

    internal init(limit: Int = 64) {
        self.limit = max(limit, 1)
    }

    internal var ids: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries.map(\.id)
    }

    internal var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Returns `true` if `id` was newly inserted and `apply` was invoked with the full retained set.
    @discardableResult
    internal func registerIfNeeded(
        id: String,
        make: () -> Element,
        apply: ([Element]) -> Void
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if entries.contains(where: { $0.id == id }) {
            return false
        }
        let item = make()
        if entries.count >= limit {
            entries.removeFirst()
        }
        entries.append((id: id, element: item))
        apply(entries.map(\.element))
        return true
    }

    internal func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}

public typealias NotificationPermissionHandler = @Sendable (NotificationPermission) -> Void

/// Abstraction over a platform notification delivery backend.
public protocol NotificationBackend: Sendable {
    var isAvailable: Bool { get }
    var isAppFocused: Bool { get }
    func prepare()
    func setPermissionChangeHandler(_ handler: NotificationPermissionHandler?)
    func setBadge(_ count: UInt32) -> Bool
    func setClickRetention(_ limit: Int) -> Int
    func permission(_ completion: @escaping @Sendable (NotificationPermission) -> Void)
    func requestPermission(_ completion: @escaping @Sendable (NotificationPermission) -> Void)
    func post(_ notification: Notification) -> Bool
    func remove(ids: [String])
    func delivered(_ completion: @escaping @Sendable ([DeliveredNotification]) -> Void)
    func removeGroup(_ group: String)
    func setClickHandler(_ handler: (@Sendable (NotificationClick) -> Void)?)
    func bringToFront()
    func register(_ identity: NotificationIdentity) -> Result<Void, NotificationError>
    func adopt(_ identity: NotificationIdentity) -> Result<Void, NotificationError>
    func clickFromURL(_ url: String) -> NotificationClick?
    func serveActivations(_ clsid: String) -> Result<Void, NotificationError>
    func waitActivation(_ clsid: String, timeout: TimeInterval) -> NotificationClick?
}

public extension NotificationBackend {
    func prepare() {}
    func delivered(_ completion: @escaping @Sendable ([DeliveredNotification]) -> Void) { completion([]) }
    func removeGroup(_ group: String) {}
    func setPermissionChangeHandler(_ handler: NotificationPermissionHandler?) {}
    func setBadge(_ count: UInt32) -> Bool { false }
    func setClickRetention(_ limit: Int) -> Int { 0 }

    func permission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        completion(.unavailable)
    }

    func requestPermission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        permission(completion)
    }

    func register(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        .success(())
    }

    func adopt(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        .success(())
    }

    func clickFromURL(_ url: String) -> NotificationClick? {
        nil
    }

    func serveActivations(_ clsid: String) -> Result<Void, NotificationError> {
        .success(())
    }

    func waitActivation(_ clsid: String, timeout: TimeInterval) -> NotificationClick? {
        nil
    }
}

/// Deterministic headless notification backend for unit tests and non-bundled environments.
public final class MockNotificationBackend: NotificationBackend, @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var available: Bool = true
        var appFocused: Bool = false
        var permissionOverride: NotificationPermission?
        var permissionHandler: NotificationPermissionHandler?
        var permission: NotificationPermission {
            available ? permissionOverride ?? .allowed : .unavailable
        }
        var requestPermissionResult: NotificationPermission?
        var requestPermissionCount: Int = 0
        var registeredIdentity: NotificationIdentity?
        var activeNotifications: [Notification] = []
        var postedHistory: [Notification] = []
        var removedIds: [String] = []
        var registeredCategories: [String: [NotificationAction]] = [:]
        var deliveredClicks: [NotificationClick] = []
        var clickHandler: (@Sendable (NotificationClick) -> Void)?
        var bringToFrontCount: Int = 0
    }

    private let lock = NotifyLock(initialState: State())

    public init(available: Bool = true, appFocused: Bool = false) {
        lock.withLock { state in
            state.available = available
            state.appFocused = appFocused
        }
    }

    public var isAvailable: Bool {
        lock.withLock { $0.available }
    }

    public var isAppFocused: Bool {
        lock.withLock { $0.appFocused }
    }

    public func setPermissionChangeHandler(_ handler: NotificationPermissionHandler?) {
        let old = lock.withLock { state in
            let old = state.permissionHandler
            state.permissionHandler = handler
            return old
        }
        withExtendedLifetime(old) {}
    }

    @discardableResult
    private func updatePermission(_ update: (inout State) -> Void) -> NotificationPermission {
        let (status, handler) = lock.withLock { state -> (NotificationPermission, NotificationPermissionHandler?) in
            let old = state.permission
            update(&state)
            return (state.permission, old == state.permission ? nil : state.permissionHandler)
        }
        handler?(status)
        return status
    }

    public func setAvailable(_ available: Bool) {
        updatePermission { $0.available = available }
    }

    public func setAppFocused(_ focused: Bool) {
        lock.withLock { $0.appFocused = focused }
    }

    public func setPermission(_ permission: NotificationPermission?) {
        updatePermission { $0.permissionOverride = permission }
    }

    public func setRequestPermissionResult(_ result: NotificationPermission?) {
        lock.withLock { $0.requestPermissionResult = result }
    }

    public var requestPermissionCount: Int {
        lock.withLock { $0.requestPermissionCount }
    }

    public func permission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        completion(lock.withLock { $0.permission })
    }

    public func requestPermission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        let status = updatePermission { state in
            state.requestPermissionCount += 1
            if state.available, let result = state.requestPermissionResult { state.permissionOverride = result }
        }
        completion(status)
    }

    public func post(_ notification: Notification) -> Bool {
        lock.withLock { state in
            guard state.available else { return false }
            if !notification.actions.isEmpty {
                let categoryId = notification.categoryIdentifier
                    ?? NotificationCategoryHasher.identifier(for: notification.actions)
                state.registeredCategories[categoryId] = Array(notification.actions.prefix(10))
            }
            if let existingIndex = state.activeNotifications.firstIndex(where: { $0.id == notification.id }) {
                state.activeNotifications[existingIndex] = notification
            } else {
                state.activeNotifications.append(notification)
            }
            state.postedHistory.append(notification)
            return true
        }
    }

    public func remove(ids: [String]) {
        guard !ids.isEmpty else { return }
        lock.withLock { state in
            guard state.available else { return }
            let idSet = Set(ids)
            state.activeNotifications.removeAll { idSet.contains($0.id) }
            state.removedIds.append(contentsOf: ids)
        }
    }

    public func setClickHandler(_ handler: (@Sendable (NotificationClick) -> Void)?) {
        lock.withLock { $0.clickHandler = handler }
    }

    public func bringToFront() {
        lock.withLock { $0.bringToFrontCount += 1 }
    }

    /// Simulates a user clicking a notification or one of its actions.
    @discardableResult
    public func simulateClick(
        notificationId: String,
        actionId: String? = nil,
        inputText: String? = nil,
        activationToken: String? = nil
    ) -> NotificationClick {
        let (click, handler) = lock.withLock { state -> (NotificationClick, (@Sendable (NotificationClick) -> Void)?) in
            var pairs = state.activeNotifications.first(where: { $0.id == notificationId })?.info ?? []
            pairs.sort { $0.0 < $1.0 }
            if let actionId {
                if let inputText {
                    pairs.append((RuneNotifyConstants.inputPrefix + actionId, inputText))
                }
                pairs.append((RuneNotifyConstants.actionKey, actionId))
            }
            if let activationToken {
                pairs.append((RuneNotifyConstants.activationTokenKey, activationToken))
            }
            let click = NotificationClick(id: notificationId, info: pairs)
            state.deliveredClicks.append(click)
            return (click, state.clickHandler)
        }
        handler?(click)
        return click
    }

    public func delivered(_ completion: @escaping @Sendable ([DeliveredNotification]) -> Void) {
        let snapshot = lock.withLock { state in
            state.available ? state.activeNotifications.map(DeliveredNotification.init) : []
        }
        completion(snapshot)
    }

    public func removeGroup(_ group: String) {
        guard !group.isEmpty else { return }
        lock.withLock { state in
            guard state.available else { return }
            let ids = state.activeNotifications.compactMap { notification in
                notification.group?.utf8.elementsEqual(group.utf8) == true ? notification.id : nil
            }
            state.removedIds.append(contentsOf: ids)
            state.activeNotifications.removeAll { $0.group?.utf8.elementsEqual(group.utf8) == true }
        }
    }

    public var activeNotifications: [Notification] {
        lock.withLock { $0.activeNotifications }
    }

    public var postedHistory: [Notification] {
        lock.withLock { $0.postedHistory }
    }

    public var removedIds: [String] {
        lock.withLock { $0.removedIds }
    }

    public var registeredCategories: [String: [NotificationAction]] {
        lock.withLock { $0.registeredCategories }
    }

    public var deliveredClicks: [NotificationClick] {
        lock.withLock { $0.deliveredClicks }
    }

    public var bringToFrontCount: Int {
        lock.withLock { $0.bringToFrontCount }
    }

    public var registeredIdentity: NotificationIdentity? {
        lock.withLock { $0.registeredIdentity }
    }

    public func register(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        lock.withLock { $0.registeredIdentity = identity }
        return .success(())
    }

    public func adopt(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        lock.withLock { $0.registeredIdentity = identity }
        return .success(())
    }

    public func clickFromURL(_ url: String) -> NotificationClick? {
        let scheme = lock.withLock { $0.registeredIdentity?.activationScheme }
        guard let scheme, !scheme.isEmpty else { return nil }
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeSplit = trimmed.range(of: "://") else { return nil }
        let head = String(trimmed[..<schemeSplit.lowerBound])
        guard head.caseInsensitiveCompare(scheme) == .orderedSame else { return nil }
        let rest = String(trimmed[schemeSplit.upperBound...])
        guard rest.hasPrefix("notification/") else { return nil }
        let afterHost = String(rest.dropFirst("notification/".count))
        let parts = afterHost.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawId = String(parts[0]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let id = rawId.removingPercentEncoding ?? rawId
        var info: [(String, String)] = []
        if parts.count > 1, !parts[1].isEmpty {
            for item in parts[1].split(separator: "&") {
                let kv = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let k = String(kv[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[0])
                let v = kv.count > 1
                    ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1]))
                    : ""
                info.append((k, v))
            }
        }
        return NotificationClick(id: id, info: info)
    }
}

/// Deterministic FNV-1a 64-bit category identifier for a list of actions.
public enum NotificationCategoryHasher {
    public static func identifier(for actions: [NotificationAction]) -> String {
        identifier(for: actions, buttonTag: "button", replyTag: "reply")
    }

    static func identifier(for actions: some Sequence<NotificationAction>, buttonTag: String, replyTag: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        func mix(_ string: String) {
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash &*= prime
            }
            hash ^= 0xff
            hash &*= prime
        }
        for action in actions {
            switch action {
            case .button(let id, let label):
                mix(buttonTag)
                mix(id)
                mix(label)
            case .reply(let id, let placeholder, let label):
                mix(replyTag)
                mix(id)
                mix(placeholder)
                mix(label)
            }
        }
        return String(format: "rune.%016llx", hash)
    }
}
