import Foundation

/// The notification center stores tags in UTF-16 and accepts up to five actions per toast.
enum WindowsToastContent {
    private static let identifierKey = "rune.id"
    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    /// Windows caps a toast's tag at 64 characters (UTF-16 code units in WinRT `HSTRING`).
    static let maxTagLength = 64

    /// Returns a Windows toast tag for `id`: `id` itself when non-empty, NUL-free, and at most 64
    /// UTF-16 code units (matching upstream `id.chars().count() <= 64` for all non-empty NUL-free
    /// BMP strings while staying within WinRT's `HSTRING` limit); otherwise the 16-hex-char
    /// Rust `DefaultHasher::new()` (SipHash-1-3 with zero keys) hash of `id`.
    static func tag(for id: String) -> String {
        if !id.isEmpty, id.utf16.count <= maxTagLength, !id.utf8.contains(0) { return id }
        return hex64(rustDefaultHash(id))
    }

    /// Computes Rust's `std::collections::hash_map::DefaultHasher::new()` (SipHash-1-3 with zero
    /// keys `k0 = 0, k1 = 0`) over `s` using `Hash for str` framing (UTF-8 bytes + `0xff`).
    static func rustDefaultHash(_ s: String) -> UInt64 {
        var bytes = Array(s.utf8)
        bytes.append(0xff)

        var v0: UInt64 = 0x736f6d6570736575
        var v1: UInt64 = 0x646f72616e646f6d
        var v2: UInt64 = 0x6c7967656e657261
        var v3: UInt64 = 0x7465646279746573

        @inline(__always)
        func rotl(_ x: UInt64, _ b: UInt64) -> UInt64 {
            (x << b) | (x >> (64 - b))
        }

        @inline(__always)
        func sipRound() {
            v0 &+= v1; v1 = rotl(v1, 13); v1 ^= v0; v0 = rotl(v0, 32)
            v2 &+= v3; v3 = rotl(v3, 16); v3 ^= v2
            v0 &+= v3; v3 = rotl(v3, 21); v3 ^= v0
            v2 &+= v1; v1 = rotl(v1, 17); v1 ^= v2; v2 = rotl(v2, 32)
        }

        var index = 0
        let count = bytes.count
        while index + 8 <= count {
            var m: UInt64 = 0
            for offset in 0..<8 {
                m |= UInt64(bytes[index + offset]) << UInt64(offset * 8)
            }
            v3 ^= m
            sipRound()
            v0 ^= m
            index += 8
        }

        var tail = UInt64(count & 0xff) << 56
        var offset = 0
        while index + offset < count {
            tail |= UInt64(bytes[index + offset]) << UInt64(offset * 8)
            offset += 1
        }
        v3 ^= tail
        sipRound()
        v0 ^= tail

        v2 ^= 0xff
        sipRound()
        sipRound()
        sipRound()
        return v0 ^ v1 ^ v2 ^ v3
    }

    private static func hex64(_ value: UInt64) -> String {
        let raw = String(value, radix: 16, uppercase: false)
        return raw.count < 16 ? String(repeating: "0", count: 16 - raw.count) + raw : raw
    }

    /// Maps WinRT `Windows.UI.Notifications.NotificationSetting` raw value to `NotificationPermission`.
    static func permission(fromNotificationSetting setting: Int32) -> NotificationPermission {
        NotificationPermission.fromWindowsNotificationSetting(setting)
    }

    static func validScheme(_ scheme: String) -> String? {
        guard (2...255).contains(scheme.utf8.count), let first = scheme.first, first.isASCII, first.isLetter,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        return scheme.lowercased()
    }

    /// Group keys are namespaced so an authored "rune" remains distinct
    /// from the default group used by notifications without a grouping key.
    static func group(for name: String?) -> String {
        guard let name, !name.isEmpty else { return "rune" }
        // WinRT counts UTF-16 units. Use the same bound as our toast tags,
        // including supplementary characters and embedded NUL handling.
        if name.utf16.count > maxTagLength - 2 || name.utf8.contains(0) {
            return "g:" + hex64(rustDefaultHash(name))
        }
        return "g:" + name
    }

    static func groupFromToast(_ raw: String) -> String? {
        guard !raw.isEmpty, raw != "rune" else { return nil }
        let name = raw.hasPrefix("g:") ? String(raw.dropFirst(2)) : raw
        return name.isEmpty ? nil : name
    }

    static func xml(_ notification: Notification, scheme: String?, background: Bool,
                    avatarURI: String? = nil, imageURI: String? = nil) -> String {
        let userInfo = notification.info.filter { $0.0 != identifierKey && $0.0 != RuneNotifyConstants.actionKey }
        let info = [(identifierKey, notification.id)] + userInfo
        var attributes = "launch=\"\(escape(query(info)))\""
        if let scheme {
            let url = "\(scheme)://notification/\(percent(notification.id))?\(query(userInfo))"
            attributes = "activationType=\"protocol\" launch=\"\(escape(url))\""
        }
        if notification.urgency == .timeSensitive || notification.urgency == .critical {
            attributes = "scenario=\"urgent\" " + attributes
        }
        var result = "<toast \(attributes)><visual><binding template=\"ToastGeneric\">"
        for text in [notification.title, notification.subtitle, notification.body].compactMap({ $0 }) where !text.isEmpty {
            result += "<text>\(escape(text))</text>"
        }
        if let avatarURI {
            result += "<image placement=\"appLogoOverride\" hint-crop=\"circle\" src=\"\(escape(avatarURI))\"/>"
        }
        if let imageURI {
            result += "<image placement=\"hero\" src=\"\(escape(imageURI))\"/>"
        }
        result += "</binding></visual>"
        var inputs = "", buttons = ""
        for action in notification.actions.prefix(5) {
            let label: String
            var hint = ""
            switch action {
            case .button(_, let name):
                label = name
            case .reply(let id, let placeholder, let name):
                label = name
                inputs += "<input id=\"\(escape(id))\" type=\"text\" placeHolderContent=\"\(escape(placeholder))\"/>"
                hint = " hint-inputId=\"\(escape(id))\""
            }
            let arguments = escape(query(info + [(RuneNotifyConstants.actionKey, action.id)]))
            let mode = background ? "background" : "foreground"
            buttons += "<action content=\"\(escape(label))\" arguments=\"\(arguments)\" activationType=\"\(mode)\"\(hint)/>"
        }
        if !buttons.isEmpty { result += "<actions>\(inputs)\(buttons)</actions>" }
        switch notification.urgency == .passive ? .none : notification.sound {
        case .none: result += "<audio silent=\"true\"/>"
        case .default: break
        case .named(let sound): result += "<audio src=\"\(escape(sound))\"/>"
        }
        return result + "</toast>"
    }

    static func click(arguments: String, inputs: [(String, String)]) -> NotificationClick? {
        // Protocol activation is delivered by the Windows shell via clickFromURL.
        var info = parseQuery(arguments)
        guard let index = info.firstIndex(where: { $0.0 == identifierKey }) else { return nil }
        let id = info.remove(at: index).1
        for (key, value) in inputs { info.append((RuneNotifyConstants.inputPrefix + key, value)) }
        return NotificationClick(id: id, info: info)
    }

    static func click(url: String, scheme: String?) -> NotificationClick? {
        guard let scheme else { return nil }
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let split = text.range(of: "://"), text[..<split.lowerBound].lowercased() == scheme else { return nil }
        let remainder = text[split.upperBound...]
        guard remainder.hasPrefix("notification/") else { return nil }
        let path = remainder.dropFirst("notification/".count)
        let separator = path.firstIndex(of: "?") ?? path.endIndex
        let raw = String(path[..<separator]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let info = separator == path.endIndex ? [] : parseQuery(String(path[path.index(after: separator)...]))
        return NotificationClick(id: raw.removingPercentEncoding ?? raw, info: info)
    }

    private static func query(_ pairs: [(String, String)]) -> String {
        pairs.map { percent($0.0) + "=" + percent($0.1) }.joined(separator: "&")
    }

    private static func parseQuery(_ query: String) -> [(String, String)] {
        func decode(_ value: Substring) -> String {
            let text = String(value).replacingOccurrences(of: "+", with: " ")
            return text.removingPercentEncoding ?? text
        }
        return query.split(separator: "&").map {
            let pair = $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (decode(pair[0]), pair.count > 1 ? decode(pair[1]) : "")
        }
    }

    private static func percent(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static func escape(_ value: String) -> String {
        var output = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\"": output += "&quot;"
            case "'": output += "&apos;"
            case "\n", "\r", "\t": output.unicodeScalars.append(scalar)
            default:
                if scalar.value >= 0x20 && scalar.value != 0xfffe && scalar.value != 0xffff {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output
    }
}
