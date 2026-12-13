import Foundation

/// The Rust and Swift Android hosts exchange the same byte-counted tap
/// payload. Strings can contain colons, supplementary code points and NULs.
public enum AndroidNotificationFormat {
    public static let permission = "android.permission.POST_NOTIFICATIONS"
    public static let requestCode: Int32 = 0x5257
    public static let silentChannel = "rune.notifications.silent"
    public static let defaultChannel = "rune.notifications.default"
    public static let urgentChannel = "rune.notifications.urgent"
    public static let urgentSilentChannel = "rune.notifications.urgent.silent"

    public static func channelID(sound: Bool, urgency: NotificationUrgency) -> String {
        switch urgency {
        case .passive: silentChannel
        case .active: sound ? defaultChannel : silentChannel
        case .timeSensitive, .critical: sound ? urgentChannel : urgentSilentChannel
        }
    }

    /// API 25 and older use Notification.PRIORITY_* directly.
    static func priority(sound: Bool, urgency: NotificationUrgency) -> Int {
        switch urgency {
        case .passive: -1
        case .active: sound ? 0 : -1
        case .timeSensitive, .critical: 1
        }
    }

    #if !os(WASI)
    /// Reject malformed headers before copying an image across the VM boundary.
    static func media(_ image: NotificationImage?) -> [UInt8] {
        guard let encoded = image?.validatedBytes(),
              encoded.format.acceptsDimensions(of: encoded.bytes) else { return [] }
        return encoded.bytes
    }
    #endif
    public static let clickAction = "dev.rune.notify.ACTION_CLICK"
    public static let notificationID = "dev.rune.notify.NOTIFICATION_ID"
    public static let payloadExtra = "dev.rune.notify.NOTIFICATION_PAYLOAD"
    public static let actionExtra = "dev.rune.notify.NOTIFICATION_ACTION"
    public static let nonceExtra = "dev.rune.notify.NOTIFICATION_NONCE"
    public static let payloadLimit = 64 * 1024
    public static let infoLimit = 256

    static func channelName(_ name: String?) -> String {
        let raw = (name ?? "").unicodeScalars.filter { $0.properties.generalCategory != .control }
        let trimmed = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Notifications" : String(trimmed.unicodeScalars.prefix(80))
    }

    static func smallIcon(override: Int32, application: Int32, fallback: Int32) -> Int32 {
        for value in [override, application, fallback] where value > 0 { return value }
        return 0x0108_0093
    }

    public static func requestCode(for id: String) -> Int32 {
        var value: UInt32 = 0x811c9dc5
        for byte in id.utf8 { value = (value ^ UInt32(byte)) &* 0x01000193 }
        return Int32(value & 0x7fffffff)
    }

    public static func encodePayload(id: String, info: [(String, String)]) -> String? {
        guard info.count <= infoLimit else { return nil }
        var payload = "rn1:"
        func append(_ value: String) -> Bool {
            let length = value.utf8.count
            guard length <= payloadLimit else { return false }
            let prefix = String(length) + ":"
            guard payload.utf8.count + prefix.utf8.count + length <= payloadLimit else { return false }
            payload += prefix
            payload += value
            return true
        }
        guard append(id) else { return nil }
        payload += String(info.count) + ":"
        guard payload.utf8.count <= payloadLimit else { return nil }
        for (key, value) in info {
            guard append(key), append(value) else { return nil }
        }
        return payload
    }

    public static func decodePayload(_ raw: String) -> NotificationClick? {
        guard raw.utf8.count <= payloadLimit, raw.utf8.starts(with: "rn1:".utf8) else { return nil }
        let input = Array(raw.utf8)
        var index = 4
        func count() -> Int? {
            let start = index
            var value = 0
            while index < input.count, input[index] != 58 {
                guard (48...57).contains(input[index]) else { return nil }
                value = value * 10 + Int(input[index] - 48)
                guard value <= payloadLimit else { return nil }
                index += 1
            }
            guard index > start && index < input.count else { return nil }
            index += 1
            return value
        }
        func take() -> String? {
            guard let length = count(), length <= input.count - index else { return nil }
            let start = index
            index += length
            return String(validating: input[start..<index], as: UTF8.self)
        }
        guard let id = take(), let entries = count(), entries <= infoLimit else { return nil }
        var info: [(String, String)] = []
        info.reserveCapacity(entries)
        for _ in 0..<entries {
            guard let key = take(), let value = take() else { return nil }
            info.append((key, value))
        }
        return index == input.count ? NotificationClick(id: id, info: info) : nil
    }

    struct IntentTap: Decodable {
        var payload: String?
        var id: String?
        var action: String?
        var nonce: String?
        var flags: Int32?
        var recreated: Bool?

        func extract() -> (NotificationClick, String?)? {
            guard recreated != true && (flags ?? 0) & 0x0010_0000 == 0 else { return nil }
            var click: NotificationClick
            if let payload {
                guard let parsed = decodePayload(payload) else { return nil }
                click = parsed
            } else if let id, !id.isEmpty {
                click = NotificationClick(id: id)
            } else {
                return nil
            }
            if let action, !action.isEmpty, click.action == nil {
                click.info.append((RuneNotifyConstants.actionKey, action))
            }
            guard let nonce, !nonce.isEmpty else { return (click, nil) }
            return (click, click.id + "\0" + (click.action ?? "") + "\0" + nonce)
        }
    }

    struct PermissionProbe: Equatable {
        var sdk: Int32
        var enabled: Bool
        var granted: Bool
        var rationale: Bool
        var requested: Bool
        var activity: Bool

        init?(packed: Int32) {
            guard packed >= 0 else { return nil }
            sdk = packed >> 5
            enabled = packed & 1 != 0
            granted = packed & 2 != 0
            rationale = packed & 4 != 0
            requested = packed & 8 != 0
            activity = packed & 16 != 0
        }

        var status: NotificationPermission {
            if sdk < 33 || granted { return enabled ? .allowed : .denied }
            return rationale || requested ? .denied : .notDetermined
        }

        var shouldPrompt: Bool {
            sdk >= 33 && !granted && activity && (!requested || rationale)
        }
    }

    static func permissionResult(
        code: Int32, permissions: [String], grants: [Int32], enabled: Bool
    ) -> NotificationPermission? {
        guard code == requestCode else { return nil }
        guard let index = permissions.firstIndex(of: permission), grants.indices.contains(index),
              grants[index] == 0, enabled else { return .denied }
        return .allowed
    }
}

/// Only the first caller launches an Android permission prompt. A canceled
/// Activity can return empty result arrays. All waiting calls still resolve.
final class AndroidPermissionRequests: Sendable {
    private let callbacks = NotifyLock(initialState: [NotificationPermissionHandler]())
    private let limit = 32

    func request(_ completion: @escaping NotificationPermissionHandler,
                 launch: () -> Bool, fallback: () -> NotificationPermission) {
        let launchNow = callbacks.withLock { callbacks -> Bool? in
            guard callbacks.count < limit else { return nil }
            callbacks.append(completion)
            return callbacks.count == 1
        }
        guard let launchNow else { completion(.denied); return }
        if launchNow && !launch() { answer(fallback()) }
    }

    func answer(_ status: NotificationPermission) {
        let pending = callbacks.withLock { callbacks in
            let pending = callbacks
            callbacks.removeAll()
            return pending
        }
        for callback in pending { callback(status) }
    }
}
