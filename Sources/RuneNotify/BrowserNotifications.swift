#if os(WASI) && RUNE_BROWSER_TEXT
import CRuneNotify
import Foundation

/// Scoped to a single browser reactor. Asynchronous completions use tokens so
/// permission requests and service worker enumerations can finish out of order.
final class BrowserNotifications: NotificationBackend {
    static let shared = BrowserNotifications()
    private let inbox = NotificationClickInbox()
    private typealias Delivery = @Sendable ([DeliveredNotification]) -> Void
    private struct Callbacks {
        var watch: NotificationPermissionHandler?
        var requests: [UInt32: NotificationPermissionHandler] = [:]
        var deliveries: [UInt32: Delivery] = [:]
        var next: UInt32 = 0

        mutating func token() -> UInt32 {
            repeat { next &+= 1 } while next == 0 || deliveries[next] != nil || requests[next] != nil
            return next
        }
    }
    private let callbacks = NotifyLock(initialState: Callbacks())

    // Values shared with rune-web-notifications.mjs.
    private enum Op: Int32 {
        case available, focused, front, permission, request, post, remove, removeGroup, delivered
    }

    @discardableResult
    private func call(
        _ op: Op, token: UInt32 = 0, payload: Data = Data(),
        icon: [UInt8] = [], image: [UInt8] = []
    ) -> Int32 {
        payload.withUnsafeBytes { raw in
            icon.withUnsafeBufferPointer { a in
                image.withUnsafeBufferPointer { b in
                    rune_browser_notifications(
                        op.rawValue, token, raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                        a.baseAddress, a.count, b.baseAddress, b.count
                    )
                }
            }
        }
    }

    var isAvailable: Bool { call(.available) == 1 }
    var isAppFocused: Bool { call(.focused) == 1 }
    func bringToFront() { call(.front) }
    func setClickHandler(_ handler: NotificationClickInbox.Handler?) { inbox.setHandler(handler) }
    func setPermissionChangeHandler(_ handler: NotificationPermissionHandler?) {
        callbacks.withLock { $0.watch = handler }
    }

    func permission(_ completion: @escaping NotificationPermissionHandler) {
        completion(BrowserNotificationMessage.permission(call(.permission)))
    }

    func requestPermission(_ completion: @escaping NotificationPermissionHandler) {
        let token = callbacks.withLock {
            let token = $0.token()
            $0.requests[token] = completion
            return token
        }
        if call(.request, token: token) != 1 {
            let handler = callbacks.withLock { $0.requests.removeValue(forKey: token) }
            handler?(.unavailable)
        }
    }

    func delivered(_ completion: @escaping @Sendable ([DeliveredNotification]) -> Void) {
        let token = callbacks.withLock {
            let token = $0.token()
            $0.deliveries[token] = completion
            return token
        }
        if call(.delivered, token: token) != 1 {
            let handler = callbacks.withLock { $0.deliveries.removeValue(forKey: token) }
            handler?([])
        }
    }

    func post(_ notification: Notification) -> Bool {
        guard call(.permission) == 1 else { return false }
        let icon = notification.avatar?.inMemory()
        let image = notification.image?.inMemory()
        let message = BrowserNotificationMessage(notification, iconType: icon?.format.mime, imageType: image?.format.mime)
        guard let payload = try? JSONEncoder().encode(message) else { return false }
        return call(.post, payload: payload, icon: icon?.bytes ?? [], image: image?.bytes ?? []) == 1
    }

    func remove(ids: [String]) {
        guard !ids.isEmpty, let payload = try? JSONEncoder().encode(ids) else { return }
        call(.remove, payload: payload)
    }

    func removeGroup(_ group: String) {
        guard !group.isEmpty, let payload = try? JSONEncoder().encode(group) else { return }
        call(.removeGroup, payload: payload)
    }

    /// The browser owns the response until this synchronous call returns.
    /// Always copy and consume its token before invoking arbitrary user code.
    fileprivate func receive(_ kind: Int32, token: UInt32, status: Int32, count: Int32) {
        switch kind {
        case 0:
            let state = BrowserNotificationMessage.permission(status)
            let (observer, callback) = callbacks.withLock {
                (count != 0 ? $0.watch : nil, $0.requests.removeValue(forKey: token))
            }
            if callback != nil { observer?(state) }
            callback?(state)
        case 1:
            let handler = callbacks.withLock { $0.deliveries.removeValue(forKey: token) }
            guard let handler else { return }
            let list = read(count).flatMap { try? JSONDecoder().decode([DeliveredNotification].self, from: $0) }
            handler(list ?? [])
        case 2:
            if let click = read(count).flatMap(BrowserNotificationMessage.click) {
                _ = inbox.receive(click, key: nil)
            }
        default:
            break
        }
    }

    private func read(_ count: Int32) -> Data? {
        guard count > 0, count <= 64 * 1024 * 1024 else { return nil }
        var data = Data(count: Int(count))
        let copied = data.withUnsafeMutableBytes {
            rune_browser_notifications_read($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        return copied == 1 ? data : nil
    }
}

@_cdecl("rune_notify_web_event")
public func runeNotifyWebEvent(_ kind: Int32, _ token: UInt32, _ status: Int32, _ count: Int32) {
    BrowserNotifications.shared.receive(kind, token: token, status: status, count: count)
}
#endif
