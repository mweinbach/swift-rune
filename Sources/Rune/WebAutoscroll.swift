import Foundation

public extension WebMath {
    /// Desktop Chromium and Firefox platforms whose middle button pans the
    /// closest scrollable viewport. Structured hints override legacy strings.
    static func webAutoscrollEnabled(
        userAgentDataPlatform: String, platform: String, userAgent: String, mobile: Bool
    ) -> Bool {
        guard !mobile else { return false }
        func normalized(_ raw: String) -> String {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(decoding: text.utf8.map { byte in
                byte >= 65 && byte <= 90 ? byte + 32 : byte
            }, as: UTF8.self)
        }
        func supported(_ value: String) -> Bool {
            value.hasPrefix("win") ||
                ["windows", "linux", "chrome os", "chromeos", "chromium os", "cros"].contains { value.contains($0) }
        }
        func handheld(_ value: String) -> Bool {
            ["android", "iphone", "ipad", "ipod", "windows phone", "wince"].contains { value.contains($0) }
        }
        let hints = normalized(userAgentDataPlatform)
        if !hints.isEmpty && hints != "unknown" {
            return !handheld(hints) && !hints.contains("mac") && !hints.contains("ios") && supported(hints)
        }
        let legacy = normalized(platform), ua = normalized(userAgent)
        guard !handheld(legacy), !handheld(ua), !legacy.contains("mac"), !legacy.contains("ios"),
              !ua.contains("macintosh"), !ua.contains("mac os") else { return false }
        if !legacy.isEmpty { return supported(legacy) }
        return ["windows", "cros", "chromeos", "linux"].contains { ua.contains($0) }
    }

    static func webAutoscrollEnabled(fromHint hint: String) -> Bool {
        var fields = hint.split(separator: "\u{1f}", maxSplits: 4, omittingEmptySubsequences: false).makeIterator()
        let structured = String(fields.next() ?? "")
        let legacy = String(fields.next() ?? "")
        let agent = String(fields.next() ?? "")
        return webAutoscrollEnabled(userAgentDataPlatform: structured, platform: legacy,
                                    userAgent: agent, mobile: fields.next() == "1")
    }
}
