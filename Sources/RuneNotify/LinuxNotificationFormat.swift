import Foundation

/// Platform-independent Linux notification formatting, backend selection, and portal state
/// (`crates/rune-notify/src/linux_format.rs` and pure-Swift helpers from `src/linux.rs`).
///
/// Compiled on all platforms so formatting, Flatpak sandbox detection, portal version gating,
/// and bounded state tracking run in unit tests without a D-Bus daemon.
public enum LinuxNotificationFormat {
    /// The action key invoked for a click on the notification itself (both FDO and portal).
    public static let defaultAction = "default"
    /// Themeable freedesktop sound name used on `org.freedesktop.Notifications` when sound is enabled.
    public static let fdoSoundName = "message-new-instant"
    /// Portal v2 `sound` value for the desktop's default notification sound.
    public static let portalSoundDefault = "default"
    /// Portal v2 `sound` value for a silent notification.
    public static let portalSoundSilent = "silent"
    /// Minimum `org.freedesktop.portal.Notification` version that accepts v2 keys such as `sound`.
    public static let portalV2: UInt32 = 2
    /// Maximum portal notifications kept in memory to pair `ActionInvoked` clicks with user info.
    public static let portalKeep = 256
    /// Prefix applied to button ids that start with `app.` on the portal, because actions starting
    /// with `app.` are routed to `org.freedesktop.Application.ActivateAction` instead of
    /// `ActionInvoked`.
    static let portalActionPrefix = "rune.action."

    /// Whether the process is running inside a Flatpak sandbox: either `FLATPAK_ID` is non-empty
    /// or `/.flatpak-info` exists.
    public static func inFlatpak(flatpakID: String?, flatpakInfoExists: Bool) -> Bool {
        if let flatpakID, !flatpakID.isEmpty {
            return true
        }
        return flatpakInfoExists
    }

    /// Detects whether the current process is inside a Flatpak sandbox.
    public static func isRunningInFlatpak() -> Bool {
        let envID = ProcessInfo.processInfo.environment["FLATPAK_ID"]
        let markerExists = FileManager.default.fileExists(atPath: "/.flatpak-info")
        return inFlatpak(flatpakID: envID, flatpakInfoExists: markerExists)
    }

    /// Maps Linux notification backend availability to `NotificationPermission`.
    public static func permission(forAvailable available: Bool) -> NotificationPermission {
        available ? .allowed : .unavailable
    }

    /// Sound hint sent to `org.freedesktop.Notifications` for a boolean sound toggle.
    public static func fdoSound(_ enabled: Bool) -> LinuxFdoSound {
        enabled ? .name(fdoSoundName) : .suppress
    }

    /// Sound hint sent to `org.freedesktop.Notifications` for a `NotificationSound`.
    public static func fdoSound(for sound: NotificationSound) -> LinuxFdoSound {
        switch sound {
        case .none:
            return .suppress
        case .default:
            return .name(fdoSoundName)
        case .named(let name):
            return .name(name.isEmpty ? fdoSoundName : name)
        }
    }

    /// `sound` entry for `org.freedesktop.portal.Notification.AddNotification`.
    ///
    /// Only emitted when the portal reports `version >= 2`: v1 portals reject unknown keys.
    public static func portalSound(version: UInt32, sound: Bool) -> String? {
        guard version >= portalV2 else { return nil }
        return sound ? portalSoundDefault : portalSoundSilent
    }

    /// `sound` entry for `org.freedesktop.portal.Notification.AddNotification` from `NotificationSound`.
    public static func portalSound(version: UInt32, sound: NotificationSound) -> String? {
        portalSound(version: version, sound: sound != .none)
    }

    /// Wire action name for a portal button: keeps ids that do not start with `app.` verbatim, and
    /// prefixes `app.*` ids so the portal emits `ActionInvoked` instead of D-Bus activating
    /// `org.freedesktop.Application`.
    public static func portalActionWire(_ id: String) -> String {
        if id.hasPrefix("app.") {
            return portalActionPrefix + id
        }
        return id
    }

    /// Restores the Rune button id from a portal `ActionInvoked` action name.
    public static func portalActionUnwire(_ wire: String) -> String {
        if wire.hasPrefix(portalActionPrefix) {
            return String(wire.dropFirst(portalActionPrefix.count))
        }
        return wire
    }

    /// Builds the portal `AddNotification` payload for `notification` at portal interface `version`.
    ///
    /// Text boxes (`NotificationAction.reply`) are omitted, matching the
    /// `org.freedesktop.Notifications` backend. The body is sent as plain text (`body`), never
    /// HTML-escaped.
    public static func portalPayload(for notification: Notification, version: UInt32) -> LinuxPortalPayload {
        let buttons: [LinuxPortalButton] = notification.actions.compactMap { action in
            switch action {
            case .button(let id, let label):
                return LinuxPortalButton(label: label, action: portalActionWire(id))
            case .reply:
                return nil
            }
        }
        let combinedBody = [notification.subtitle ?? "", notification.body]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return LinuxPortalPayload(
            id: notification.id,
            title: notification.title,
            body: combinedBody.isEmpty ? nil : combinedBody,
            defaultAction: defaultAction,
            buttons: buttons,
            sound: portalSound(version: version, sound: notification.urgency == .passive ? .none : notification.sound),
            priority: portalPriority(notification.urgency),
            category: version >= portalV2 ? notification.group : nil
        )
    }

    public static func fdoUrgency(_ urgency: NotificationUrgency) -> UInt8 {
        switch urgency {
        case .passive: 0
        case .active: 1
        case .timeSensitive, .critical: 2
        }
    }

    public static func fdoExpireTimeout(_ duration: Duration?) -> Int32 {
        NotificationExpiry.milliseconds32(duration) ?? -1
    }

    public static func portalPriority(_ urgency: NotificationUrgency) -> String {
        switch urgency {
        case .passive: "low"
        case .active: "normal"
        case .timeSensitive: "high"
        case .critical: "urgent"
        }
    }

    public static func fdoSound(for sound: NotificationSound, urgency: NotificationUrgency) -> LinuxFdoSound {
        urgency == .passive ? .suppress : fdoSound(for: sound)
    }

    static func imageHint(for notification: Notification) -> (key: String, value: LinuxDBusValue)? {
        guard let image = notification.image ?? notification.avatar else { return nil }
        if case let .rgba(w, h, bytes) = image {
            guard (1...NotificationImage.maxDimension).contains(w),
                  (1...NotificationImage.maxDimension).contains(h),
                  bytes.count == w * h * 4, bytes.count <= NotificationImage.maxBytes else { return nil }
            return ("image-data", .imageData(width: w, height: h, rowStride: w * 4,
                                             alpha: true, bitsPerSample: 8, channels: 4, pixels: bytes))
        }
        #if !os(WASI)
        if let file = image.localFile() { return ("image-path", .string(file.path)) }
        #endif
        return nil
    }

    /// Builds the FDO `Notify` hints dictionary for `notification` (matching `linux::fdo_hints`).
    public static func fdoHints(
        for notification: Notification,
        desktopEntry: String?
    ) -> [String: LinuxDBusValue] {
        var hints: [String: LinuxDBusValue] = ["urgency": .byte(fdoUrgency(notification.urgency))]
        if let group = notification.group {
            hints["category"] = .string(group)
            hints["x-canonical-private-synchronous"] = .string(group)
        } else if let category = notification.categoryIdentifier, !category.isEmpty {
            hints["category"] = .string(category)
        }
        if let image = imageHint(for: notification) { hints[image.key] = image.value }
        switch fdoSound(for: notification.sound, urgency: notification.urgency) {
        case .suppress:
            hints["suppress-sound"] = .bool(true)
        case .name(let name):
            hints["sound-name"] = .string(name)
        }
        if let entry = desktopEntry, !entry.isEmpty {
            hints["desktop-entry"] = .string(entry)
        }
        return hints
    }

    /// Builds the `org.freedesktop.portal.Notification.AddNotification` vardict representation for
    /// `notification` at `version`, omitting v2-only keys when `version < 2`
    /// (matching `linux::portal_notification`).
    public static func portalVardict(
        for notification: Notification,
        version: UInt32
    ) -> [String: LinuxDBusValue] {
        let payload = portalPayload(for: notification, version: version)
        var map: [String: LinuxDBusValue] = [
            "title": .string(payload.title),
            "priority": .string(payload.priority),
            "default-action": .string(payload.defaultAction),
        ]
        if let category = payload.category { map["category"] = .string(category) }
        if let body = payload.body {
            map["body"] = .string(body)
        }
        if !payload.buttons.isEmpty {
            let encodedButtons: [LinuxDBusValue] = payload.buttons.map { button in
                .dict([
                    "label": .string(button.label),
                    "action": .string(button.action),
                ])
            }
            map["buttons"] = .array(encodedButtons)
        }
        if let sound = payload.sound {
            map["sound"] = .string(sound)
        }
        return map
    }

    /// Extracts the XDG activation token from `org.freedesktop.portal.Notification::ActionInvoked`'s
    /// `parameter` (`av`) array, where portal v2 places `platform-data` (`a{sv}`) containing
    /// `activation-token` (`s`).
    public static func portalActivationToken(from parameters: [LinuxDBusValue]) -> String? {
        for param in parameters {
            guard case .dict(let map) = param else { continue }
            if case .string(let token)? = map["activation-token"], !token.isEmpty {
                return token
            }
        }
        return nil
    }

    /// The `Notify` action list: key, label pairs, flattened. A click on the notification itself
    /// invokes `default`; each button its own id. Text boxes have no equivalent and are left out.
    public static func actions(for notification: Notification, caps: LinuxNotificationCaps) -> [String] {
        guard caps.actions else { return [] }
        var list = [defaultAction, ""]
        for action in notification.actions {
            if case .button(let id, let label) = action {
                list.append(id)
                list.append(label)
            }
        }
        return list
    }

    /// The body as the FDO server reads it: escaped where it would take it for markup.
    public static func body(for body: String, caps: LinuxNotificationCaps) -> String {
        guard caps.markup else { return body }
        var out = ""
        out.reserveCapacity(body.utf8.count)
        for ch in body {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.append(ch)
            }
        }
        return out
    }

    /// The click for action `key` on notification `id`: its user info, plus the button and the
    /// activation token when there are any.
    public static func click(
        for id: String,
        info: [(String, String)],
        key: String,
        token: String?
    ) -> NotificationClick {
        var pairs = info
        if key != defaultAction {
            pairs.append((RuneNotifyConstants.actionKey, key))
        }
        if let token {
            pairs.append((RuneNotifyConstants.activationTokenKey, token))
        }
        return NotificationClick(id: id, info: pairs)
    }
}

/// What the `org.freedesktop.Notifications` server can do, from `GetCapabilities`.
public struct LinuxNotificationCaps: Sendable, Equatable, Hashable {
    /// Clicks and buttons: without it the notification posts without either.
    public var actions: Bool
    /// The body is read as a small markup language, so it is escaped.
    public var markup: Bool

    public init(actions: Bool = false, markup: Bool = false) {
        self.actions = actions
        self.markup = markup
    }

    public static func fromList(_ caps: [String]) -> LinuxNotificationCaps {
        LinuxNotificationCaps(
            actions: caps.contains("actions"),
            markup: caps.contains("body-markup")
        )
    }
}

/// Sound hint sent to `org.freedesktop.Notifications`.
public enum LinuxFdoSound: Sendable, Equatable, Hashable {
    /// `suppress-sound: true` (default, silent).
    case suppress
    /// `sound-name: "<name>"` without `suppress-sound`.
    case name(String)
}

/// One serialized button in `org.freedesktop.portal.Notification.AddNotification`.
public struct LinuxPortalButton: Sendable, Equatable, Hashable {
    public var label: String
    public var action: String

    public init(label: String, action: String) {
        self.label = label
        self.action = action
    }
}

/// Structured `AddNotification` payload prior to D-Bus variant encoding.
public struct LinuxPortalPayload: Sendable, Equatable, Hashable {
    public var id: String
    public var title: String
    public var body: String?
    public var defaultAction: String
    public var buttons: [LinuxPortalButton]
    public var sound: String?
    public var priority: String
    public var category: String?

    public init(
        id: String,
        title: String,
        body: String?,
        defaultAction: String,
        buttons: [LinuxPortalButton],
        sound: String?,
        priority: String = "normal",
        category: String? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.defaultAction = defaultAction
        self.buttons = buttons
        self.sound = sound
        self.priority = priority
        self.category = category
    }
}

/// Platform-independent D-Bus variant value model for testing FDO hints and portal vardicts.
public enum LinuxDBusValue: Sendable, Equatable, Hashable {
    case bool(Bool)
    case byte(UInt8)
    case imageData(width: Int, height: Int, rowStride: Int, alpha: Bool,
                   bitsPerSample: Int, channels: Int, pixels: [UInt8])
    case string(String)
    case dict([String: LinuxDBusValue])
    case array([LinuxDBusValue])
}

/// Bounded map from posted portal notification id to its user info.
///
/// The portal has no `NotificationClosed` signal, so entries are capped to prevent unbounded growth.
public struct LinuxPortalShown: Sendable {
    private var entries: [(summary: DeliveredNotification, info: [(String, String)])] = []
    public let capacity: Int

    public init(capacity: Int = LinuxNotificationFormat.portalKeep) {
        self.capacity = max(0, capacity)
    }

    public mutating func record(id: String, info: [(String, String)]) {
        record(id: id, group: nil, title: "", info: info)
    }

    public func delivered() -> [DeliveredNotification] { entries.map(\.summary) }

    public func groupIDs(_ group: String) -> [String] {
        guard !group.isEmpty else { return [] }
        return entries.compactMap {
            $0.summary.group?.utf8.elementsEqual(group.utf8) == true ? $0.summary.id : nil
        }
    }

    public mutating func record(id: String, group: String?, title: String, info: [(String, String)]) {
        guard capacity > 0 else { return }
        entries.removeAll { $0.summary.id.utf8.elementsEqual(id.utf8) }
        if entries.count >= capacity {
            entries.removeFirst()
        }
        entries.append((DeliveredNotification(id: id, group: group, title: title), info))
    }

    public mutating func remove(id: String) {
        entries.removeAll { $0.summary.id.utf8.elementsEqual(id.utf8) }
    }

    public func info(for id: String) -> [(String, String)] {
        entries.reversed().first(where: { $0.summary.id.utf8.elementsEqual(id.utf8) })?.info ?? []
    }
}
