import Foundation

/// Constants shared between notification posting and click handling.
public enum RuneNotifyConstants {
    /// User-info key carrying the clicked action identifier.
    public static let actionKey = "rune.action"
    /// User-info key prefix carrying text entered into a reply action.
    public static let inputPrefix = "rune.input."
    /// User-info key carrying the XDG activation token on Linux (`Click::activation_token`).
    public static let activationTokenKey = "rune.activation_token"
}

/// Whether the system allows this app to deliver notifications (`rune_notify::Permission`).
public enum NotificationPermission: String, Sendable, Equatable, Hashable, CaseIterable {
    /// Notifications are allowed (macOS `Authorized` / `Ephemeral`, Windows `Enabled`, Linux
    /// with an active notification backend).
    case allowed
    /// Notifications are allowed quietly, delivered to Notification Center without banners or
    /// sound (macOS `Provisional`).
    case provisional
    /// The user has not been asked yet (macOS `NotDetermined`); call `requestPermission` to
    /// ask without posting a notification.
    case notDetermined
    /// Notifications are turned off (macOS `Denied`; Windows `DisabledForApplication`,
    /// `DisabledForUser`, `DisabledByGroupPolicy`, or `DisabledByManifest`).
    case denied
    /// This process cannot check or post notifications (not a `.app` bundle on macOS, not
    /// registered or adopted on Windows, no notification server on Linux, or an unsupported
    /// platform).
    case unavailable

    /// Whether notifications can be delivered (`.allowed` or `.provisional`).
    public var isAllowed: Bool {
        switch self {
        case .allowed, .provisional:
            return true
        case .notDetermined, .denied, .unavailable:
            return false
        }
    }

    /// Maps Apple's `UNAuthorizationStatus` raw value (`NSInteger`) to `NotificationPermission`.
    public static func fromUNAuthorizationStatus(_ status: Int) -> NotificationPermission {
        switch status {
        case 0:
            return .notDetermined
        case 1:
            return .denied
        case 2, 4:
            return .allowed
        case 3:
            return .provisional
        default:
            return .unavailable
        }
    }

    /// Maps WinRT `Windows.UI.Notifications.NotificationSetting` raw value (`Int32`) to
    /// `NotificationPermission`.
    public static func fromWindowsNotificationSetting(_ setting: Int32) -> NotificationPermission {
        switch setting {
        case 0:
            return .allowed
        case 1, 2, 3, 4:
            return .denied
        default:
            return .unavailable
        }
    }
}

/// Interactive action attached to a notification.
public enum NotificationAction: Sendable, Equatable, Hashable {
    /// A button whose click delivers `id` without bringing the app forward.
    case button(id: String, label: String)
    /// A text input field with a send button.
    case reply(id: String, placeholder: String, label: String)

    public var id: String {
        switch self {
        case .button(let id, _), .reply(let id, _, _):
            return id
        }
    }
}

/// Sound behavior for a notification.
public enum NotificationSound: Sendable, Equatable, Hashable {
    /// Silent notification (default).
    case none
    /// System default notification sound.
    case `default`
    /// Custom named sound in the app bundle or system sounds.
    case named(String)
}

/// Interruption / urgency level for a notification.
public enum NotificationUrgency: Sendable, Equatable, Hashable {
    /// Added to Notification Center without lighting up the screen or playing a sound.
    case passive
    /// Standard banner / alert presentation.
    case active
    /// Breaks through Focus / Do Not Disturb when permitted.
    case timeSensitive
    /// Critical alert (requires entitlement on Apple platforms).
    case critical
}

/// A notification to post, built with fluent setters.
public struct Notification: Sendable, Equatable, Hashable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var body: String
    public var info: [(String, String)]
    public var actions: [NotificationAction]
    public var sound: NotificationSound
    public var urgency: NotificationUrgency
    public var categoryIdentifier: String?
    public var group: String? {
        didSet { if group?.isEmpty == true { group = nil } }
    }
    public var avatar: NotificationImage?
    public var image: NotificationImage?
    public var expiresAfter: Duration?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        body: String = "",
        info: [(String, String)] = [],
        actions: [NotificationAction] = [],
        sound: NotificationSound = .none,
        urgency: NotificationUrgency = .active,
        categoryIdentifier: String? = nil,
        group: String? = nil,
        avatar: NotificationImage? = nil,
        image: NotificationImage? = nil,
        expiresAfter: Duration? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.info = info
        self.actions = actions
        self.sound = sound
        self.urgency = urgency
        self.categoryIdentifier = categoryIdentifier
        self.group = group?.isEmpty == true ? nil : group
        self.avatar = avatar
        self.image = image
        self.expiresAfter = expiresAfter
    }

    public static func == (lhs: Notification, rhs: Notification) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.subtitle == rhs.subtitle
            && lhs.body == rhs.body
            && lhs.info.count == rhs.info.count
            && zip(lhs.info, rhs.info).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            && lhs.actions == rhs.actions
            && lhs.sound == rhs.sound
            && lhs.urgency == rhs.urgency
            && lhs.categoryIdentifier == rhs.categoryIdentifier
            && lhs.group == rhs.group
            && lhs.avatar == rhs.avatar
            && lhs.image == rhs.image
            && lhs.expiresAfter == rhs.expiresAfter
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(title)
        hasher.combine(subtitle)
        hasher.combine(body)
        for (k, v) in info {
            hasher.combine(k)
            hasher.combine(v)
        }
        hasher.combine(actions)
        hasher.combine(sound)
        hasher.combine(urgency)
        hasher.combine(categoryIdentifier)
        hasher.combine(group)
        hasher.combine(avatar)
        hasher.combine(image)
        hasher.combine(expiresAfter)
    }

    public func subtitle(_ subtitle: String?) -> Notification {
        var copy = self
        copy.subtitle = subtitle
        return copy
    }

    public func body(_ body: String) -> Notification {
        var copy = self
        copy.body = body
        return copy
    }

    public func info(_ key: String, _ value: String) -> Notification {
        var copy = self
        copy.info.append((key, value))
        return copy
    }

    public func action(id: String, label: String) -> Notification {
        var copy = self
        copy.actions.append(.button(id: id, label: label))
        return copy
    }

    public func reply(id: String, placeholder: String, label: String) -> Notification {
        var copy = self
        copy.actions.append(.reply(id: id, placeholder: placeholder, label: label))
        return copy
    }

    public func sound(_ sound: NotificationSound) -> Notification {
        var copy = self
        copy.sound = sound
        return copy
    }

    /// Whether the notification plays the system's default notification sound. Silent by default (`false`).
    ///
    /// - Linux: outside Flatpak (`org.freedesktop.Notifications`), `false` sends
    ///   `suppress-sound: true` and `true` sends `sound-name: "message-new-instant"`. Inside
    ///   Flatpak (`org.freedesktop.portal.Notification`), portal v2+ sends `sound: "silent"` or
    ///   `sound: "default"`; portal v1 ignores it.
    /// - Windows: `false` emits `<audio silent="true"/>`; `true` uses the system toast sound.
    /// - macOS: `false` stays silent; `true` requests sound authorization and plays the default
    ///   notification sound.
    public func sound(_ enabled: Bool) -> Notification {
        var copy = self
        copy.sound = enabled ? .default : .none
        return copy
    }

    /// Whether this notification is configured to play a sound (`sound != .none`).
    public var isSoundEnabled: Bool {
        sound != .none
    }

    public func urgency(_ urgency: NotificationUrgency) -> Notification {
        var copy = self
        copy.urgency = urgency
        return copy
    }

    public func group(_ group: String?) -> Self {
        var copy = self
        copy.group = group
        return copy
    }

    public func avatar(_ image: NotificationImage?) -> Self {
        var copy = self
        copy.avatar = image
        return copy
    }

    public func image(_ image: NotificationImage?) -> Self {
        var copy = self
        copy.image = image
        return copy
    }

    /// A nonpositive interval restores the platform's normal dismissal policy.
    public func expiresAfter(_ duration: Duration?) -> Self {
        var copy = self
        copy.expiresAfter = duration
        return copy
    }

    public func expiresAfter(_ seconds: TimeInterval) -> Self {
        if !seconds.isFinite || seconds >= Double(Int64.max) {
            return expiresAfter(seconds > 0 ? .seconds(Int64.max) : nil)
        }
        return expiresAfter(.seconds(max(0, seconds)))
    }

    public func category(_ identifier: String?) -> Notification {
        var copy = self
        copy.categoryIdentifier = identifier
        return copy
    }
}

public extension NotificationUrgency {
    static let low: Self = .passive
    static let normal: Self = .active
}

/// A summary from the platform's notification center, without private payloads.
public struct DeliveredNotification: Hashable, Sendable, Codable {
    public var id: String
    public var group: String?
    public var title: String

    public init(id: String, group: String? = nil, title: String = "") {
        self.id = id
        self.group = group?.isEmpty == true ? nil : group
        self.title = title
    }

    init(_ notification: Notification) {
        self.init(id: notification.id, group: notification.group, title: notification.title)
    }
}

/// A user click or action response on a delivered notification.
public struct NotificationClick: Sendable, Equatable {
    public var id: String
    public var info: [(String, String)]

    public init(id: String, info: [(String, String)] = []) {
        self.id = id
        self.info = info
    }

    public static func == (lhs: NotificationClick, rhs: NotificationClick) -> Bool {
        lhs.id == rhs.id
            && lhs.info.count == rhs.info.count
            && zip(lhs.info, rhs.info).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }

    /// Returns the user-info value for `key`.
    public func get(_ key: String) -> String? {
        info.first(where: { $0.0 == key })?.1
    }

    /// The action button or reply identifier clicked, or `nil` for the default notification tap.
    public var action: String? {
        self.get(RuneNotifyConstants.actionKey)
    }

    /// Text typed into the reply box `id`, if any.
    public func input(for id: String) -> String? {
        let targetKey = RuneNotifyConstants.inputPrefix + id
        return info.first(where: { $0.0 == targetKey })?.1
    }

    /// Linux: the XDG activation token the notification server sent with the click, for the app
    /// to raise its window with (on Wayland, a window can't take focus without one). `nil`
    /// elsewhere, or from a server that sends none.
    public var activationToken: String? {
        self.get(RuneNotifyConstants.activationTokenKey)
    }
}

/// App identity used for notification registration.
public struct NotificationIdentity: Sendable, Equatable {
    public var id: String
    public var name: String
    public var iconPath: String?
    /// Freedesktop themed icon, preferred over the cross-platform image on Linux.
    public var iconName: String?
    public var activationScheme: String?

    public init(
        id: String,
        name: String,
        iconPath: String? = nil,
        activationScheme: String? = nil,
        iconName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.iconPath = iconPath
        self.iconName = iconName
        self.activationScheme = activationScheme
    }

    public func icon(_ path: String) -> NotificationIdentity {
        var copy = self
        copy.iconPath = path
        return copy
    }

    public func iconName(_ name: String) -> NotificationIdentity {
        var copy = self
        copy.iconName = name
        return copy
    }

    public func activation(_ scheme: String) -> NotificationIdentity {
        var copy = self
        copy.activationScheme = scheme
        return copy
    }
}

/// Error returned by notification registration or activation serving calls.
public enum NotificationError: Error, Sendable, Equatable, CustomStringConvertible {
    case message(String)

    public var description: String {
        switch self {
        case .message(let text):
            return text
        }
    }
}
