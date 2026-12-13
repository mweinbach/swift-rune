/// Numeric notification identifiers belong to the unique D-Bus owner that
/// issued them. A daemon restart invalidates every outstanding replacement.
struct LinuxNotificationServerID: Hashable, Sendable {
    var owner: String
    var number: UInt32
}

struct LinuxFdoShown: Sendable {
    typealias Server = LinuxNotificationServerID

    private struct Entry: Sendable {
        var notification: Notification
        var server: Server
        var token: String?
    }
    private var entries: [Entry] = []
    private let capacity: Int

    init(capacity: Int = 256) { self.capacity = max(0, capacity) }

    func server(for id: String) -> Server? {
        entries.last { $0.notification.id.utf8.elementsEqual(id.utf8) }?.server
    }

    mutating func record(_ notification: Notification, server: Server) {
        guard capacity > 0 else { return }
        entries.removeAll {
            $0.notification.id.utf8.elementsEqual(notification.id.utf8) || (server.number != 0 && $0.server == server)
        }
        if entries.count >= capacity { entries.removeFirst() }
        // Only the title, grouping key and action payload are needed after
        // D-Bus submission. Never pin the potentially multi-megabyte images.
        var tracked = notification
        tracked.avatar = nil
        tracked.image = nil
        entries.append(Entry(notification: tracked, server: server))
    }

    func delivered() -> [DeliveredNotification] {
        entries.map { DeliveredNotification($0.notification) }
    }

    func groupMembers(_ group: String) -> [(id: String, server: Server)] {
        guard !group.isEmpty else { return [] }
        return entries.compactMap {
            $0.notification.group?.utf8.elementsEqual(group.utf8) == true ? ($0.notification.id, $0.server) : nil
        }
    }

    mutating func remove(_ server: Server) {
        entries.removeAll { $0.server == server }
    }

    mutating func forget(owner: String) {
        entries.removeAll { $0.server.owner == owner }
    }

    mutating func setToken(_ token: String, for server: Server) {
        guard let index = entries.lastIndex(where: { $0.server == server }) else { return }
        entries[index].token = token
    }

    mutating func takeClick(server: Server, key: String, reply: String? = nil) -> NotificationClick? {
        guard let index = entries.lastIndex(where: { $0.server == server }) else { return nil }
        let entry = entries[index]
        let notification = entry.notification
        var info = notification.info
        if let reply {
            guard let action = notification.actions.first(where: {
                if case .reply = $0 { return true }
                return false
            }) else { return nil }
            info.append((RuneNotifyConstants.inputPrefix + action.id, reply))
            info.append((RuneNotifyConstants.actionKey, action.id))
        } else if key != "default" {
            // The native backend encodes indexes, preserving action IDs that
            // collide with the daemon's reserved "default" action.
            guard key.hasPrefix("rune-"), let i = Int(key.dropFirst(5)),
                  notification.actions.indices.contains(i),
                  case let .button(id, _) = notification.actions[i] else { return nil }
            info.append((RuneNotifyConstants.actionKey, id))
        }
        entries[index].token = nil
        if let token = entry.token, !token.isEmpty {
            info.append((RuneNotifyConstants.activationTokenKey, token))
        }
        return NotificationClick(id: notification.id, info: info)
    }
}
