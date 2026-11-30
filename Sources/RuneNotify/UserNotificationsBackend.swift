import Foundation
#if canImport(UserNotifications)
import ObjectiveC
import os
import UserNotifications
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Native Apple `UNUserNotificationCenter` backend.
///
/// On macOS, `UNUserNotificationCenter.current()` throws an Objective-C exception if accessed
/// from an unbundled executable (such as `swift test` or `swift run`). This backend checks
/// `isBundledApp` before touching `UNUserNotificationCenter` and safely degrades to no-ops when
/// unbundled.
public final class UserNotificationsBackend: NSObject, NotificationBackend, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public static let shared = UserNotificationsBackend()

    /// Maximum categories retained process-wide before the oldest is evicted (`mac.rs::CATEGORIES_MAX`).
    public static let categoriesMax = 64

    /// Process-wide registered `UNNotificationCategory` table: `UNUserNotificationCenter` keeps one
    /// set replaced whole, and `add` runs on the center's completion queues across threads.
    internal static let processCategories = BoundedCategoryStore<UNNotificationCategory>(limit: categoriesMax)

    private struct State: Sendable {
        var clickHandler: (@Sendable (NotificationClick) -> Void)?
        var delegateInstalled: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public override init() {
        super.init()
    }

    /// Authorization options requested from `UNUserNotificationCenter`.
    ///
    /// Always requests `.badge` alongside `.alert` so macOS does not suppress
    /// `NSDockTile.badgeLabel` and exposes the "Badge application icon" toggle in System Settings.
    /// `.sound` is added only when a notification opts in via `Notification.sound(true)` /
    /// `Notification.sound(.default)` / `Notification.sound(.named(_))`.
    public static func authorizationOptions(sound: Bool) -> UNAuthorizationOptions {
        sound ? [.badge, .alert, .sound] : [.badge, .alert]
    }

    /// Presentation options returned from `userNotificationCenter(_:willPresent:withCompletionHandler:)`.
    public static func presentationOptions(hasSound: Bool) -> UNNotificationPresentationOptions {
        hasSound ? [.list, .banner, .sound] : [.list, .banner]
    }

    /// True when running inside a `.app` bundle with a valid bundle identifier.
    public static var isBundledApp: Bool {
        let bundle = Bundle.main
        guard let id = bundle.bundleIdentifier, !id.isEmpty else {
            return false
        }
        #if os(macOS)
        return bundle.bundlePath.hasSuffix(".app")
        #else
        return true
        #endif
    }

    public var isAvailable: Bool {
        Self.isBundledApp
    }

    public var isAppFocused: Bool {
        #if os(macOS)
        if !Self.isBundledApp {
            return false
        }
        let check: @MainActor () -> Bool = {
            NSApplication.shared.isActive && NSApplication.shared.keyWindow != nil
        }
        if Thread.isMainThread {
            return MainActor.assumeIsolated(check)
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated(check)
        }
        #else
        return false
        #endif
    }

    public func permission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        guard isAvailable else {
            completion(.unavailable)
            return
        }
        Self.readPermission(on: UNUserNotificationCenter.current(), completion: completion)
    }

    public func requestPermission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        guard isAvailable else {
            completion(.unavailable)
            return
        }
        Self.requestPermission(on: UNUserNotificationCenter.current(), completion: completion)
    }

    /// Runs `body` inside an Objective-C completion block boundary, catching any thrown error so
    /// failures never escape across an Apple framework callback (`rune_notify::caught`).
    @discardableResult
    internal static func caught(_ what: StaticString, _ body: () throws -> Void) -> Bool {
        do {
            try body()
            return true
        } catch {
            if let data = "rune-notify: \(what) failed: \(error)\n".data(using: .utf8) {
                try? FileHandle.standardError.write(contentsOf: data)
            }
            return false
        }
    }

    /// Reads authorization status from `center` (a real `UNUserNotificationCenter` or an ObjC
    /// stand-in implementing `getNotificationSettingsWithCompletionHandler:`).
    internal static func readPermission(
        on center: AnyObject,
        completion: @escaping @Sendable (NotificationPermission) throws -> Void
    ) {
        let callback = NotifyLock<(@Sendable (NotificationPermission) throws -> Void)?>(initialState: completion)
        let deliver: @Sendable (NotificationPermission) -> Void = { status in
            Self.caught("a notification permission callback") {
                let cb = callback.withLock { slot -> (@Sendable (NotificationPermission) throws -> Void)? in
                    let taken = slot
                    slot = nil
                    return taken
                }
                try cb?(status)
            }
        }

        if let realCenter = center as? UNUserNotificationCenter {
            realCenter.getNotificationSettings { settings in
                deliver(NotificationPermission.fromUNAuthorizationStatus(settings.authorizationStatus.rawValue))
            }
            return
        }

        let sel = NSSelectorFromString("getNotificationSettingsWithCompletionHandler:")
        guard let cls: AnyClass = object_getClass(center),
              let method = class_getInstanceMethod(cls, sel) else {
            deliver(.unavailable)
            return
        }
        typealias GetSettingsIMP = @convention(c) (
            AnyObject,
            Selector,
            @convention(block) (AnyObject?) -> Void
        ) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: GetSettingsIMP.self)
        imp(center, sel) { settings in
            Self.caught("a notification permission callback") {
                guard let settings else {
                    deliver(.unavailable)
                    return
                }
                let statusSel = NSSelectorFromString("authorizationStatus")
                guard let settingsClass: AnyClass = object_getClass(settings),
                      let statusMethod = class_getInstanceMethod(settingsClass, statusSel) else {
                    deliver(.unavailable)
                    return
                }
                typealias AuthStatusIMP = @convention(c) (AnyObject, Selector) -> Int
                let statusImp = unsafeBitCast(method_getImplementation(statusMethod), to: AuthStatusIMP.self)
                let raw = statusImp(settings, statusSel)
                deliver(NotificationPermission.fromUNAuthorizationStatus(raw))
            }
        }
    }

    /// Requests authorization (badge + alert, matching silent default) on `center` without posting.
    internal static func requestPermission(
        on center: AnyObject,
        completion: @escaping @Sendable (NotificationPermission) throws -> Void
    ) {
        requestAuthorization(on: center, options: authorizationOptions(sound: false)) { granted, _ in
            try completion(granted ? .allowed : .denied)
        }
    }

    /// Invokes `requestAuthorizationWithOptions:completionHandler:` on `center` (a real
    /// `UNUserNotificationCenter` or an ObjC stand-in).
    internal static func requestAuthorization(
        on center: AnyObject,
        options: UNAuthorizationOptions = UserNotificationsBackend.authorizationOptions(sound: false),
        completion: @escaping @Sendable (Bool, (any Error)?) throws -> Void
    ) {
        let callback = NotifyLock<(@Sendable (Bool, (any Error)?) throws -> Void)?>(initialState: completion)
        let deliver: @Sendable (Bool, (any Error)?) -> Void = { granted, error in
            Self.caught("a notification permission callback") {
                let cb = callback.withLock { slot -> (@Sendable (Bool, (any Error)?) throws -> Void)? in
                    let taken = slot
                    slot = nil
                    return taken
                }
                try cb?(granted, error)
            }
        }

        if let realCenter = center as? UNUserNotificationCenter {
            realCenter.requestAuthorization(options: options) { granted, error in
                deliver(granted, error)
            }
            return
        }

        let sel = NSSelectorFromString("requestAuthorizationWithOptions:completionHandler:")
        guard let cls: AnyClass = object_getClass(center),
              let method = class_getInstanceMethod(cls, sel) else {
            deliver(false, nil)
            return
        }
        typealias RequestAuthIMP = @convention(c) (
            AnyObject,
            Selector,
            UInt,
            @convention(block) (ObjCBool, AnyObject?) -> Void
        ) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: RequestAuthIMP.self)
        imp(center, sel, options.rawValue) { granted, errorObj in
            deliver(granted.boolValue, errorObj as? any Error)
        }
    }

    /// Testable post seam (`mac.rs::post_on`): requests authorization on `center` and invokes `add`
    /// only when granted, catching any thrown error inside the completion block boundary.
    internal static func postOn(
        center: AnyObject,
        notification: Notification,
        add: @escaping @Sendable (Notification) throws -> Void
    ) {
        let options = Self.authorizationOptions(sound: notification.sound != .none)
        Self.requestAuthorization(on: center, options: options) { granted, _ in
            guard granted else { return }
            Self.caught("a notification post callback") {
                try add(notification)
            }
        }
    }

    public func post(_ notification: Notification) -> Bool {
        guard isAvailable else { return false }

        let center = UNUserNotificationCenter.current()
        Self.postOn(center: center, notification: notification) { [weak self] note in
            guard let self else { return }
            self.enqueue(note, on: UNUserNotificationCenter.current())
        }
        return true
    }

    public func remove(ids: [String]) {
        guard !ids.isEmpty, isAvailable else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    public func setClickHandler(_ handler: (@Sendable (NotificationClick) -> Void)?) {
        let shouldInstall = lock.withLock { state -> Bool in
            state.clickHandler = handler
            if handler != nil, !state.delegateInstalled, isAvailable {
                state.delegateInstalled = true
                return true
            }
            return false
        }
        if shouldInstall {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    public func bringToFront() {
        #if os(macOS)
        let activate: @MainActor () -> Void = {
            let app = NSApplication.shared
            let window = app.mainWindow ?? app.windows.first
            if let window {
                window.deminiaturize(nil)
                window.makeKeyAndOrderFront(nil)
            }
            app.activate(ignoringOtherApps: true)
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated(activate)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated(activate)
            }
        }
        #endif
    }

    private func enqueue(_ notification: Notification, on center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        if let subtitle = notification.subtitle {
            content.subtitle = subtitle
        }
        content.body = notification.body

        var userInfo: [String: String] = [:]
        userInfo.reserveCapacity(notification.info.count)
        for (key, value) in notification.info {
            userInfo[key] = value
        }
        content.userInfo = userInfo

        switch notification.sound {
        case .none:
            content.sound = nil
        case .default:
            content.sound = .default
        case .named(let name):
            content.sound = UNNotificationSound(named: UNNotificationSoundName(rawValue: name))
        }

        switch notification.urgency {
        case .passive:
            content.interruptionLevel = .passive
        case .active:
            content.interruptionLevel = .active
        case .timeSensitive:
            content.interruptionLevel = .timeSensitive
        case .critical:
            content.interruptionLevel = .critical
        }

        if let categoryId = registerCategoryIfNeeded(for: notification, on: center) {
            content.categoryIdentifier = categoryId
        }

        let request = UNNotificationRequest(
            identifier: notification.id,
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
    }

    private func registerCategoryIfNeeded(
        for notification: Notification,
        on center: UNUserNotificationCenter
    ) -> String? {
        if notification.actions.isEmpty {
            return notification.categoryIdentifier
        }

        let categoryId = notification.categoryIdentifier
            ?? NotificationCategoryHasher.identifier(for: notification.actions)
        let actions = Array(notification.actions.prefix(10))

        // Held across building the category and updating the center: the set is replaced whole, so
        // two threads adding at once would otherwise each send a set without the other's category.
        Self.processCategories.registerIfNeeded(
            id: categoryId,
            make: {
                let unActions: [UNNotificationAction] = actions.map { action in
                    switch action {
                    case .button(let id, let label):
                        return UNNotificationAction(identifier: id, title: label, options: [])
                    case .reply(let id, let placeholder, let label):
                        return UNTextInputNotificationAction(
                            identifier: id,
                            title: label,
                            options: [],
                            textInputButtonTitle: label,
                            textInputPlaceholder: placeholder
                        )
                    }
                }
                return UNNotificationCategory(
                    identifier: categoryId,
                    actions: unActions,
                    intentIdentifiers: [],
                    options: []
                )
            },
            apply: { allCategories in
                center.setNotificationCategories(Set(allCategories))
            }
        )
        return categoryId
    }

    /// Parses a `NotificationClick` from raw notification response components.
    public static func parseClick(
        identifier: String,
        userInfo: [AnyHashable: Any],
        actionIdentifier: String,
        userText: String? = nil
    ) -> NotificationClick {
        var pairs: [(String, String)] = []
        for (rawKey, rawValue) in userInfo {
            if let key = rawKey as? String, let value = rawValue as? String {
                pairs.append((key, value))
            }
        }
        pairs.sort { $0.0 < $1.0 }

        if !actionIdentifier.isEmpty, !actionIdentifier.hasPrefix("com.apple.UNNotification") {
            if let userText {
                pairs.append((RuneNotifyConstants.inputPrefix + actionIdentifier, userText))
            }
            pairs.append((RuneNotifyConstants.actionKey, actionIdentifier))
        }

        return NotificationClick(id: identifier, info: pairs)
    }

    // MARK: - UNUserNotificationCenterDelegate

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }
        let request = response.notification.request
        let userText = (response as? UNTextInputNotificationResponse)?.userText
        let click = Self.parseClick(
            identifier: request.identifier,
            userInfo: request.content.userInfo,
            actionIdentifier: response.actionIdentifier,
            userText: userText
        )
        // Copy out and drop the lock before running the handler so a handler calling `onClick`
        // installs its replacement without deadlocking.
        let handler = lock.withLock { $0.clickHandler }
        handler?(click)
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(Self.presentationOptions(hasSound: notification.request.content.sound != nil))
    }
}
#endif

#if os(macOS) || os(Linux) || os(Windows)
private func defaultNotificationCommandRunner(executableURL: URL, arguments: [String]) throws {
    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    try process.run()
}
#else
private func defaultNotificationCommandRunner(executableURL: URL, arguments: [String]) throws {
    throw NotificationError.message("Process execution is unavailable on this platform")
}
#endif

/// Injectable subprocess runner used by `LinuxNotifySendBackend` and `WindowsToastBackend`.
public typealias NotificationCommandRunner = @Sendable (_ executableURL: URL, _ arguments: [String]) throws -> Void

/// Freedesktop notifications. Pass a command runner to use the legacy `notify-send` transport.
public final class LinuxNotifySendBackend: NotificationBackend, @unchecked Sendable {
    public static let shared = LinuxNotifySendBackend()

    private struct State: Sendable {
        var identity: NotificationIdentity?
    }

    private let lock = NotifyLock(initialState: State())
    private let availableOverride: Bool?
    private let native: (any NotificationBackend)?
    private let runner: NotificationCommandRunner

    public init(isAvailable: Bool? = nil, runner: NotificationCommandRunner? = nil) {
        #if os(Linux)
        native = runner == nil ? NativeLinuxNotifications.shared : nil
        #else
        native = nil
        #endif
        self.availableOverride = isAvailable
        self.runner = runner ?? defaultNotificationCommandRunner
    }

    public var isAvailable: Bool {
        if let availableOverride {
            return availableOverride
        }
        if let native { return native.isAvailable }
        return FileManager.default.isExecutableFile(atPath: "/usr/bin/notify-send")
            || FileManager.default.isExecutableFile(atPath: "/bin/notify-send")
    }

    public var isAppFocused: Bool { native?.isAppFocused ?? false }

    public func permission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        if let availableOverride {
            completion(LinuxNotificationFormat.permission(forAvailable: availableOverride))
            return
        }
        if let native {
            native.permission(completion)
            return
        }
        completion(LinuxNotificationFormat.permission(forAvailable: isAvailable))
    }

    public func requestPermission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        permission(completion)
    }

    public func register(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        adopt(identity)
    }

    public func adopt(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        guard !identity.id.isEmpty else {
            return .failure(.message("not an app id: \(identity.id)"))
        }
        if case let .failure(error)? = native?.adopt(identity) { return .failure(error) }
        lock.withLock { $0.identity = identity }
        return .success(())
    }

    /// Builds the `notify-send` CLI argument list for `notification`.
    public func buildArguments(for notification: Notification) -> [String] {
        let identity = lock.withLock { $0.identity }
        var args = ["notify-send"]
        switch notification.urgency {
        case .passive:
            args.append("--urgency=low")
        case .active:
            args.append("--urgency=normal")
        case .timeSensitive, .critical:
            args.append("--urgency=critical")
        }
        if let identity {
            let appName = identity.name.isEmpty ? identity.id : identity.name
            if !appName.isEmpty {
                args.append("--app-name=\(appName)")
            }
            if let iconPath = identity.iconPath, !iconPath.isEmpty {
                args.append("--icon=\(iconPath)")
            }
        }
        if !notification.id.isEmpty {
            args.append("--replace-id=\(Self.replaceIdentifier(for: notification.id))")
        }
        for action in notification.actions {
            switch action {
            case .button(let id, let label), .reply(let id, _, let label):
                args.append("--action=\(id)=\(label)")
            }
        }
        args.append("--")
        args.append(notification.title)
        if !notification.body.isEmpty {
            args.append(notification.body)
        }
        return args
    }

    public func post(_ notification: Notification) -> Bool {
        if availableOverride == false { return false }
        if let native { return native.post(notification) }
        guard isAvailable else { return false }
        let args = buildArguments(for: notification)
        do {
            try runner(URL(fileURLWithPath: "/usr/bin/env"), args)
            return true
        } catch {
            return false
        }
    }

    public func remove(ids: [String]) { native?.remove(ids: ids) }
    public func setClickHandler(_ handler: (@Sendable (NotificationClick) -> Void)?) {
        native?.setClickHandler(handler)
    }
    public func bringToFront() { native?.bringToFront() }

    private static func replaceIdentifier(for id: String) -> UInt32 {
        if let numeric = UInt32(id), numeric > 0 {
            return numeric
        }
        var hash: UInt32 = 0x811c9dc5
        for byte in id.utf8 {
            hash ^= UInt32(byte)
            hash &*= 0x01000193
        }
        return hash == 0 ? 1 : hash
    }
}

/// Windows toast notifications. A custom command runner can be injected for legacy callers and tests.
public final class WindowsToastBackend: NotificationBackend, @unchecked Sendable {
    public static let shared = WindowsToastBackend()

    private struct State: Sendable {
        var identity: NotificationIdentity?
    }

    private let lock = NotifyLock(initialState: State())
    private let availableOverride: Bool?
    private let runner: NotificationCommandRunner
    #if os(Windows)
    private let native: NativeWindowsNotifications?
    #endif

    public init(isAvailable: Bool? = nil, runner: NotificationCommandRunner? = nil) {
        #if os(Windows)
        self.native = runner == nil ? .shared : nil
        #endif
        self.availableOverride = isAvailable
        self.runner = runner ?? defaultNotificationCommandRunner
    }

    public var isAvailable: Bool {
        #if os(Windows)
        availableOverride ?? native?.isAvailable ?? true
        #else
        availableOverride ?? true
        #endif
    }

    public var isAppFocused: Bool {
        #if os(Windows)
        native?.isAppFocused ?? false
        #else
        false
        #endif
    }

    public func permission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        #if os(Windows)
        if let native {
            native.permission(completion)
            return
        }
        #endif
        guard isAvailable else {
            completion(.unavailable)
            return
        }
        let hasIdentity = lock.withLock { $0.identity != nil }
        completion(hasIdentity ? .allowed : .unavailable)
    }

    public func requestPermission(_ completion: @escaping @Sendable (NotificationPermission) -> Void) {
        permission(completion)
    }

    public func register(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        #if os(Windows)
        if let native { return native.register(identity) }
        #endif
        return adopt(identity)
    }

    public func adopt(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        #if os(Windows)
        if let native { return native.adopt(identity) }
        #endif
        guard !identity.id.isEmpty, !identity.id.contains("\\") else {
            return .failure(.message("not an app id: \(identity.id)"))
        }
        var normalized = identity
        if let scheme = identity.activationScheme {
            guard let valid = WindowsToastContent.validScheme(scheme) else {
                return .failure(.message("not a URL scheme: \(scheme)"))
            }
            normalized.activationScheme = valid
        }
        lock.withLock { $0.identity = normalized }
        return .success(())
    }

    public func clickFromURL(_ url: String) -> NotificationClick? {
        #if os(Windows)
        if let native { return native.clickFromURL(url) }
        #endif
        return WindowsToastContent.click(url: url, scheme: lock.withLock { $0.identity?.activationScheme })
    }

    public func post(_ notification: Notification) -> Bool {
        guard isAvailable else { return false }
        #if os(Windows)
        if let native { return native.post(notification) }
        #endif
        let appId = lock.withLock { $0.identity?.id } ?? "Rune"
        let escapedApp = Self.escapePowerShellSingleQuoted(appId)
        let escapedTitle = Self.escapePowerShellSingleQuoted(Self.escapeXML(notification.title))
        let escapedBody = Self.escapePowerShellSingleQuoted(Self.escapeXML(notification.body))
        let script = """
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        $xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
        $nodes = $xml.GetElementsByTagName('text')
        $nodes.Item(0).AppendChild($xml.CreateTextNode('\(escapedTitle)')) | Out-Null
        $nodes.Item(1).AppendChild($xml.CreateTextNode('\(escapedBody)')) | Out-Null
        $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('\(escapedApp)').Show($toast)
        """
        do {
            try runner(
                URL(fileURLWithPath: "powershell.exe"),
                ["-NoProfile", "-NonInteractive", "-Command", script]
            )
            return true
        } catch {
            return false
        }
    }

    public func remove(ids: [String]) {
        #if os(Windows)
        native?.remove(ids: ids)
        #endif
    }

    public func setClickHandler(_ handler: (@Sendable (NotificationClick) -> Void)?) {
        #if os(Windows)
        native?.setClickHandler(handler)
        #endif
    }

    public func bringToFront() {
        #if os(Windows)
        native?.bringToFront()
        #endif
    }

    public func serveActivations(_ clsid: String) -> Result<Void, NotificationError> {
        #if os(Windows)
        if let native { return native.serveActivations(clsid) }
        #endif
        return .success(())
    }

    public func waitActivation(_ clsid: String, timeout: TimeInterval) -> NotificationClick? {
        #if os(Windows)
        return native?.waitActivation(clsid, timeout: timeout)
        #else
        return nil
        #endif
    }

    private static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func escapePowerShellSingleQuoted(_ s: String) -> String {
        s.replacingOccurrences(of: "'", with: "''")
    }
}

public enum PlatformDefaultNotificationBackend {
    public static var shared: any NotificationBackend {
        #if canImport(UserNotifications)
        return UserNotificationsBackend.shared
        #elseif os(Linux)
        return NativeLinuxNotifications.shared
        #elseif os(Windows)
        return NativeWindowsNotifications.shared
        #else
        return MockNotificationBackend(available: false)
        #endif
    }
}
