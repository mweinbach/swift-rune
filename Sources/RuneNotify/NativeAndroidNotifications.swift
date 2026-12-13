#if os(Android)
import CRuneNotify
import Foundation

/// Owns notification state for the process. Java holds the application
/// context. Activity references are weak and replaced across recreation.
final class NativeAndroidNotifications: NotificationBackend {
    static let shared = NativeAndroidNotifications()

    private struct Settings {
        var icon: Int32 = 0
        var name: String?
        var focused: Bool?
    }

    private struct Post: Encodable {
        var id: String
        var title: String
        var body: String
        var icon: Int32
        var sound: Bool
        var requestCode: Int32
        var channelName: String
        var channel: String
        var priority: Int
        var group: String?
        var timeoutMS: Int64?
        var payload: String?
    }

    private struct PermissionReply: Decodable {
        var code: Int32
        var permissions: [String]
        var grants: [Int32]
    }

    private typealias Format = AndroidNotificationFormat
    private let settings = NotifyLock(initialState: Settings())
    private let inbox = NotificationClickInbox()
    private let requests = AndroidPermissionRequests()

    private init() {
        rune_notify_android_bind { kind, ptr, length in
            let backend = NativeAndroidNotifications.shared
            switch kind {
            case 1:
                guard let ptr, let tap = try? JSONDecoder().decode(
                    Format.IntentTap.self, from: Data(bytes: ptr, count: length)
                ) else { return 0 }
                return backend.accept(tap) ? 1 : 0
            case 2:
                guard let ptr, let result = try? JSONDecoder().decode(
                    PermissionReply.self, from: Data(bytes: ptr, count: length)
                ) else { return 0 }
                return backend.receivePermissionResult(
                    result.code, permissions: result.permissions, grants: result.grants
                ) ? 1 : 0
            case 3:
                backend.requests.answer(backend.probe?.status ?? .unavailable)
                return 1
            case 4:
                backend.prepare()
                return 1
            default: return 0
            }
        }
    }

    @discardableResult
    private func call(_ op: RuneNotifyAndroidOperation, _ bytes: Data? = nil,
                      object: UnsafeMutableRawPointer? = nil) -> Int32 {
        let code = Int32(op.rawValue)
        guard let bytes else { return rune_notify_android_dispatch(code, nil, 0, object) }
        return bytes.withUnsafeBytes {
            rune_notify_android_dispatch(code, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, object)
        }
    }

    var isAvailable: Bool { call(RUNE_NOTIFY_ANDROID_AVAILABLE) == 1 }

    var isAppFocused: Bool {
        settings.withLock { $0.focused } ?? (call(RUNE_NOTIFY_ANDROID_FOCUSED) == 1)
    }

    private var probe: Format.PermissionProbe? {
        Format.PermissionProbe(packed: call(RUNE_NOTIFY_ANDROID_PROBE))
    }

    func permission(_ completion: @escaping NotificationPermissionHandler) {
        completion(probe?.status ?? .unavailable)
    }

    func requestPermission(_ completion: @escaping NotificationPermissionHandler) {
        guard let current = probe else { completion(.unavailable); return }
        guard current.shouldPrompt else { completion(current.status); return }
        requests.request(completion, launch: {
            call(RUNE_NOTIFY_ANDROID_PROMPT) == 1
        }, fallback: {
            probe?.status ?? .unavailable
        })
    }

    fileprivate func receivePermissionResult(
        _ code: Int32, permissions: [String], grants: [Int32]
    ) -> Bool {
        guard code == Format.requestCode else { return false }
        let current = probe
        if permissions.isEmpty || grants.isEmpty {
            requests.answer(current?.status ?? .denied)
        } else {
            call(RUNE_NOTIFY_ANDROID_REQUESTED)
            requests.answer(Format.permissionResult(
                code: code, permissions: permissions, grants: grants, enabled: current?.enabled ?? true
            ) ?? .denied)
        }
        return true
    }

    func post(_ notification: Notification) -> Bool {
        guard probe?.status.isAllowed == true else { return false }
        let current = settings.withLock { $0 }
        let icon = Format.smallIcon(
            override: current.icon, application: call(RUNE_NOTIFY_ANDROID_APPLICATION_ICON),
            fallback: call(RUNE_NOTIFY_ANDROID_FALLBACK_ICON)
        )
        let body = [notification.subtitle, notification.body].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: "\n")
        let message = Post(
            id: notification.id, title: notification.title, body: body,
            icon: icon, sound: notification.isSoundEnabled && notification.urgency != .passive,
            requestCode: Format.requestCode(for: notification.id),
            channelName: Format.channelName(current.name),
            channel: Format.channelID(sound: notification.isSoundEnabled, urgency: notification.urgency),
            priority: Format.priority(sound: notification.isSoundEnabled, urgency: notification.urgency),
            group: notification.group,
            timeoutMS: NotificationExpiry.milliseconds(notification.expiresAfter),
            payload: Format.encodePayload(id: notification.id, info: notification.info)
        )
        guard let data = try? JSONEncoder().encode(message) else { return false }
        let avatar = Format.media(notification.avatar)
        let image = Format.media(notification.image)
        if avatar.isEmpty && image.isEmpty { return call(RUNE_NOTIFY_ANDROID_POST, data) == 1 }
        return data.withUnsafeBytes { message in
            avatar.withUnsafeBufferPointer { a in
                image.withUnsafeBufferPointer { b in
                    rune_notify_android_post_media(message.bindMemory(to: UInt8.self).baseAddress, message.count,
                                                   a.baseAddress, a.count, b.baseAddress, b.count) == 1
                }
            }
        }
    }

    func remove(ids: [String]) {
        guard !ids.isEmpty, let data = try? JSONEncoder().encode(ids) else { return }
        call(RUNE_NOTIFY_ANDROID_REMOVE, data)
    }

    func removeGroup(_ group: String) {
        guard !group.isEmpty else { return }
        call(RUNE_NOTIFY_ANDROID_REMOVE_GROUP, Data(group.utf8))
    }

    func delivered(_ completion: @escaping @Sendable ([DeliveredNotification]) -> Void) {
        var entries = [DeliveredNotification]()
        withUnsafeMutablePointer(to: &entries) { result in
            _ = rune_notify_android_list({ context, ptr, size in
                guard let ptr, let context,
                      let decoded = try? JSONDecoder().decode([DeliveredNotification].self,
                                                               from: Data(bytes: ptr, count: size)) else { return }
                context.assumingMemoryBound(to: [DeliveredNotification].self).pointee = decoded
            }, result)
        }
        completion(entries)
    }

    func setClickHandler(_ handler: NotificationClickInbox.Handler?) {
        inbox.setHandler(handler)
        if handler != nil { prepare() }
    }

    fileprivate func accept(_ tap: AndroidNotificationFormat.IntentTap) -> Bool {
        guard let (click, key) = tap.extract() else { return false }
        return inbox.receive(click, key: key)
    }

    func prepare() {
        let name = Format.channelName(settings.withLock { $0.name })
        call(RUNE_NOTIFY_ANDROID_PREPARE, Data(name.utf8))
        call(RUNE_NOTIFY_ANDROID_INTENT)
    }

    func register(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        settings.withLock { $0.name = identity.name }
        prepare()
        return .success(())
    }

    func adopt(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        register(identity)
    }

    func bringToFront() {
        // The PendingIntent is the system's authorized foreground transition.
    }

    fileprivate func setActivity(_ reference: UnsafeMutableRawPointer?) {
        call(RUNE_NOTIFY_ANDROID_ACTIVITY, object: reference)
    }
    fileprivate func handleIntent(_ intent: UnsafeMutableRawPointer) -> Bool {
        call(RUNE_NOTIFY_ANDROID_INTENT, object: intent) == 1
    }
    fileprivate func setSmallIcon(_ resourceID: Int32) {
        settings.withLock { $0.icon = resourceID }
    }
    fileprivate func setFocused(_ focused: Bool?) {
        settings.withLock { $0.focused = focused }
    }
}

public extension RuneNotify {
    /// Host hooks for custom Android activities. RuneActivity installs these
    /// automatically. Pass valid JNI references from the calling thread.
    enum Android {
        @discardableResult
        public static func initialize(javaVM: UnsafeMutableRawPointer, context: UnsafeMutableRawPointer) -> Bool {
            _ = NativeAndroidNotifications.shared
            return rune_notify_android_init(javaVM, context) == 1
        }

        public static func setActivity(_ activity: UnsafeMutableRawPointer?) {
            NativeAndroidNotifications.shared.setActivity(activity)
        }

        /// Supply a monochrome drawable resource, or zero for the app icon.
        public static func setSmallIcon(_ resourceID: Int32) {
            NativeAndroidNotifications.shared.setSmallIcon(resourceID)
        }

        public static func setAppFocused(_ focused: Bool?) {
            NativeAndroidNotifications.shared.setFocused(focused)
        }

        @discardableResult
        public static func onRequestPermissionsResult(
            _ requestCode: Int32, permissions: [String], grantResults: [Int32]
        ) -> Bool {
            NativeAndroidNotifications.shared.receivePermissionResult(
                requestCode, permissions: permissions, grants: grantResults
            )
        }

        @discardableResult
        public static func handleIntent(_ intent: UnsafeMutableRawPointer, recreated: Bool = false) -> Bool {
            !recreated && NativeAndroidNotifications.shared.handleIntent(intent)
        }

        @discardableResult
        public static func onTapPayload(_ payload: String, action: String? = nil, nonce: String? = nil) -> Bool {
            NativeAndroidNotifications.shared.accept(.init(payload: payload, action: action, nonce: nonce))
        }
    }
}
#endif
