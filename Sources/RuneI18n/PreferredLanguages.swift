import Foundation

/// BCP 47 preference order shared by runtime windows and message catalogs.
public enum PreferredLanguages {
    public static func pushTag(_ output: inout [String], _ raw: String) {
        let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, !output.contains(where: { tagsEqual($0, tag) }) else { return }
        output.append(tag)
    }

    private static func tagsEqual(_ existing: String, _ raw: String, replacingUnderscores: Bool = false) -> Bool {
        func lower(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
        return existing.utf8.elementsEqual(raw.utf8) { lhs, rhs in
            lower(lhs) == lower(replacingUnderscores && rhs == 95 ? 45 : rhs)
        }
    }

    public static func parseBCP47TagList(_ tags: String) -> [String] {
        normalize(tags.split(separator: ","))
    }

    public static func mergeBCP47TagLists(_ primary: String, _ fallback: String) -> [String] {
        var result = parseBCP47TagList(primary)
        for tag in fallback.split(separator: ",") { pushTag(&result, String(tag)) }
        return result
    }

    public static func normalize<S: Sequence>(_ languages: S) -> [String] where S.Element: StringProtocol {
        var result: [String] = []
        result.reserveCapacity(languages.underestimatedCount)
        for raw in languages { pushTag(&result, String(raw)) }
        return result
    }

    /// Decode a Windows MULTI_SZ, including an unterminated final language.
    /// Nothing past the first empty UTF-16 segment belongs to this value.
    public static func parseWideMultiSZ(_ units: [UInt16]) -> [String] {
        var result: [String] = []
        var start = 0
        for index in units.indices where units[index] == 0 {
            if index == start { return result }
            pushTag(&result, String(decoding: units[start..<index], as: UTF16.self))
            start = index + 1
        }
        if start < units.count { pushTag(&result, String(decoding: units[start...], as: UTF16.self)) }
        return result
    }

    /// GNU LANGUAGE names preferred message languages in order. Then the
    /// locale variables supply fallbacks after codesets and modifiers drop.
    public static func posixLanguages(_ env: (String) -> String?) -> [String] {
        var result: [String] = []
        func append(_ raw: Substring) {
            let head = raw.prefix { $0 != "." && $0 != "@" }.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !head.isEmpty, head != "C", head != "POSIX",
                  !result.contains(where: { tagsEqual($0, head, replacingUnderscores: true) }) else { return }
            result.append(head.contains("_") ? head.replacingOccurrences(of: "_", with: "-") : head)
        }
        for value in (env("LANGUAGE") ?? "").split(separator: ":") { append(value) }
        for key in ["LC_ALL", "LC_MESSAGES", "LANG"] {
            if let value = env(key) { append(value[...]) }
        }
        return result
    }

    /// Browser and Android hosts supply their ordered preferences at startup
    /// and on language changes. CLI processes can still use locale variables.
    private final class Host: @unchecked Sendable {
        let lock = NSLock()
        var languages: [String]?
    }
    private static let android = Host()

    public static var androidLanguages: [String]? {
        android.lock.withLock { android.languages }
    }

    /// An explicit empty array is distinct from a host that has yet to
    /// deliver its first preferences. Only the latter uses the fallback.
    @discardableResult
    public static func setAndroidLanguages(_ languages: [String]) -> [String] {
        let normalized = normalize(languages)
        android.lock.withLock { android.languages = normalized }
        return normalized
    }

    @discardableResult
    public static func setAndroidLanguagesFromTags(_ tags: String) -> [String] {
        setAndroidLanguages(parseBCP47TagList(tags))
    }

    @discardableResult
    public static func setAndroidLanguagesMerged(_ appTags: String, _ systemTags: String) -> [String] {
        setAndroidLanguages(mergeBCP47TagLists(appTags, systemTags))
    }

    public static func clearAndroidLanguages() {
        android.lock.withLock { android.languages = nil }
    }

    static func androidLanguages(or fallback: () -> [String]) -> [String] {
        androidLanguages ?? fallback()
    }

    #if os(Android) || os(WASI)
    #if os(Android)
    private static let host = android
    #else
    private static let host = Host()
    #endif

    @_spi(RuneRuntime)
    public static func publish(_ languages: [String]) {
        let normalized = normalize(languages)
        host.lock.withLock { host.languages = normalized }
    }

    static var currentHostLanguages: [String]? { host.lock.withLock { host.languages } }
    #endif
}
