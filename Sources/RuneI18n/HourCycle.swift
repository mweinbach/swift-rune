import Foundation

/// A system clock preference, independent of the language a view uses.
public enum HourCycle: UInt8, Hashable, Sendable, CaseIterable {
    case h24
    case h12

    public static let `default`: HourCycle = .h24
    public init() { self = .h24 }

    public var is24Hour: Bool { self == .h24 }
    public var is12Hour: Bool { self == .h12 }

    public static func fromIs24Hour(_ is24Hour: Bool) -> Self { is24Hour ? .h24 : .h12 }

    private static func parseQuotedHourFormat(_ pattern: String, allowK: Bool) -> Self? {
        var quoted = false
        for byte in pattern.utf8 {
            // Two consecutive quotes toggle twice with no intervening field.
            if byte == 39 { quoted.toggle(); continue }
            if quoted { continue }
            switch byte {
            case 72: return .h24 // H
            case 104: return .h12 // h
            case 107 where allowK: return .h24 // k
            case 75 where allowK: return .h12 // K
            default: continue
            }
        }
        return nil
    }

    public static func fromAppleFormatTemplate(_ pattern: String) -> Self? {
        parseQuotedHourFormat(pattern, allowK: true)
    }

    public static func fromWindowsTimeFormat(_ format: String) -> Self? {
        parseQuotedHourFormat(format, allowK: false)
    }

    public static func fromIntlHourCycle(_ value: String) -> Self? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "h23", "h24": .h24
        case "h11", "h12": .h12
        default: nil
        }
    }

    public static func fromIntlHour12(_ hour12: Bool) -> Self { hour12 ? .h12 : .h24 }

    public static func fromGnomeClockFormat(_ value: String) -> Self? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "24h": .h24
        case "12h": .h12
        default: nil
        }
    }

    private static let h12Regions: Set<String> = [
        "AU", "BD", "BZ", "CO", "CY", "DM", "EG", "FM", "GD", "GH", "GU", "GY", "HN", "IN", "JM",
        "JO", "KH", "KI", "KN", "KY", "LB", "LC", "LR", "MH", "MO", "MP", "MW", "MY", "NI", "NZ",
        "OM", "PA", "PG", "PH", "PK", "PR", "PW", "SA", "SB", "SD", "SG", "SL", "SO", "SV", "SY",
        "TC", "TT", "UM", "US", "VC", "VG", "VI", "WS", "YE",
    ]

    /// CLDR-compatible region fallback. A Unicode hc extension takes precedence.
    public static func fromLocaleTag(_ raw: String) -> Self? {
        let head = localeHead(raw)
        guard !head.isEmpty, head != "C", head != "POSIX" else { return nil }
        let parts = head.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "_" })
        if let u = parts.firstIndex(of: "U") {
            for i in (u + 1)..<parts.count {
                if parts[i].utf8.count == 1 { break }
                if parts[i] == "HC" {
                    if i + 1 < parts.count, let hour = fromIntlHourCycle(String(parts[i + 1])) { return hour }
                    break
                }
            }
        }
        for part in parts.dropFirst() {
            if part.utf8.count == 1 { break }
            guard part.utf8.count == 2, part.utf8.allSatisfy({ (65...90).contains($0) }) else { continue }
            if part == "CA" { return parts.first == "FR" ? .h24 : .h12 }
            return h12Regions.contains(String(part)) ? .h12 : .h24
        }
        return .h24
    }

    private static func localeHead(_ raw: String) -> String {
        String(raw.prefix(while: { $0 != "." && $0 != "@" }))
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    /// An explicit C locale also overrides all lower priority variables.
    public static func fromPOSIXEnv(_ read: (String) -> String?) -> Self? {
        for name in ["LC_ALL", "LC_TIME", "LANG"] {
            guard let raw = read(name) else { continue }
            let head = localeHead(raw)
            if head == "C" || head == "POSIX" { return nil }
            if let cycle = fromLocaleTag(raw) { return cycle }
        }
        return nil
    }

    #if os(WASI) && RUNE_BROWSER_TEXT
    package static func browserPreference() -> Self? {
        WebIntl.call(.hourCycle, "").flatMap(Self.fromIntlHourCycle)
    }
    #endif

    private final class AndroidStore: @unchecked Sendable {
        let lock = NSLock()
        var value: HourCycle?
    }

    private static let android = AndroidStore()

    public static var androidHourCycle: Self? { android.lock.withLock { android.value } }

    @discardableResult
    public static func setAndroidHourCycle(_ cycle: Self) -> Self {
        android.lock.withLock { android.value = cycle }
        return cycle
    }

    @discardableResult
    public static func setAndroidIs24Hour(_ is24Hour: Bool) -> Self {
        setAndroidHourCycle(fromIs24Hour(is24Hour))
    }

    public static func clearAndroidHourCycle() { android.lock.withLock { android.value = nil } }
}
