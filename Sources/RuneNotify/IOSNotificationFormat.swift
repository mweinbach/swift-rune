import Foundation

/// Foundation-only formatting shared by the native iOS delegate and
/// cross-platform tests. UserNotifications does the actual presentation.
enum IOSNotificationFormat {
    static let actionsMax = 10
    static let dismissAction = "com.apple.UNNotificationDismissActionIdentifier"

    static func bundled(id: String?, path: String?) -> Bool {
        id?.isEmpty == false && path?.hasSuffix(".app") == true
    }

    static func clean(_ string: String) -> String {
        string.utf8.contains(0) ? string.replacingOccurrences(of: "\0", with: "") : string
    }

    static func clean(_ note: Notification) -> Notification {
        var output = note
        output.id = clean(note.id)
        output.title = clean(note.title)
        output.subtitle = note.subtitle.map(clean)
        output.body = clean(note.body)
        output.group = note.group.map(clean)
        output.info = note.info.map { (clean($0.0), clean($0.1)) }
        if case .named(let name) = note.sound { output.sound = .named(clean(name)) }
        output.categoryIdentifier = note.categoryIdentifier.map(clean) ?? categoryID(note.actions)
        output.actions = note.actions.prefix(actionsMax).map { action in
            switch action {
            case let .button(id, label): .button(id: clean(id), label: clean(label))
            case let .reply(id, placeholder, label):
                .reply(id: clean(id), placeholder: clean(placeholder), label: clean(label))
            }
        }
        return output
    }

    static func categoryID(_ actions: [NotificationAction]) -> String? {
        guard !actions.isEmpty else { return nil }
        return NotificationCategoryHasher.identifier(for: actions.prefix(actionsMax), buttonTag: "btn", replyTag: "rpl")
    }

    static func click(id: String, info: [(String, String)], action: String?, text: String?) -> NotificationClick? {
        guard action != dismissAction else { return nil }
        var values = info.sorted {
            $0.0.utf8.elementsEqual($1.0.utf8)
                ? $0.1.utf8.lexicographicallyPrecedes($1.1.utf8)
                : $0.0.utf8.lexicographicallyPrecedes($1.0.utf8)
        }
        if let action, !action.isEmpty, !action.hasPrefix("com.apple.UNNotification") {
            if let text { values.append((RuneNotifyConstants.inputPrefix + action, text)) }
            values.append((RuneNotifyConstants.actionKey, action))
        }
        return NotificationClick(id: id, info: values)
    }

    static func responseKey(id: String, action: String?, seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite else { return nil }
        let bits: UInt64 = seconds == 0 ? 0 : seconds.bitPattern
        return id + "\0" + (action ?? "") + "\0" + String(format: "%016llx", bits)
    }
}
