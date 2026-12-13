import Foundation

/// The browser receives the payload separately from the two optional binary
/// attachments. Ordered pairs keep repeated keys and the original UTF-8.
struct BrowserNotificationMessage: Encodable {
    let id: String
    let group: String?
    let title: String
    let body: String?
    let tag: String?
    let silent: Bool
    let requireInteraction: Bool
    let expiresAfter: UInt32?
    let info: [[String]]
    let iconType: String?
    let imageType: String?

    init(_ notification: Notification, iconType: String? = nil, imageType: String? = nil) {
        id = notification.id
        group = notification.group
        tag = group ?? (id.isEmpty ? nil : id)
        title = notification.title
        body = notification.body.isEmpty ? nil : notification.body
        silent = notification.sound == .none || notification.urgency == .low
        requireInteraction = notification.urgency == .timeSensitive || notification.urgency == .critical
        expiresAfter = NotificationExpiry.milliseconds(notification.expiresAfter).map { UInt32(clamping: $0) }
        info = notification.info.map { [$0.0, $0.1] }
        self.iconType = iconType
        self.imageType = imageType
    }

    static func permission(_ raw: Int32) -> NotificationPermission {
        switch raw {
        case 1: .allowed
        case 2: .denied
        case 3: .notDetermined
        default: .unavailable
        }
    }

    static func click(_ payload: Data) -> NotificationClick? {
        struct Response: Decodable {
            var id: String
            var info: [[String]]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: payload),
              response.info.allSatisfy({ $0.count == 2 }) else { return nil }
        return NotificationClick(id: response.id, info: response.info.map { ($0[0], $0[1]) })
    }
}
