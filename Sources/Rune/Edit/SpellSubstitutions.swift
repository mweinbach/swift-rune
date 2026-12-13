import Foundation
#if os(macOS)
import AppKit
#endif

/// The system's typing preferences. Individual fields may override these settings.
public struct SystemSubstitutionPrefs: Hashable, Sendable {
    public var smartQuotes: Bool
    public var smartDashes: Bool
    public var textReplacement: Bool

    public init(smartQuotes: Bool = false, smartDashes: Bool = false, textReplacement: Bool = false) {
        self.smartQuotes = smartQuotes
        self.smartDashes = smartDashes
        self.textReplacement = textReplacement
    }
}

public enum Spell {
    @TaskLocal private static var testReplacements: [UserTextReplacement]?
    @TaskLocal private static var testPrefs: SystemSubstitutionPrefs?
    @TaskLocal private static var testQuotes: QuoteStyle?

    /// Install a deterministic list while executing a synchronous test or headless scene.
    public static func withTestReplacements<Result>(
        _ replacements: [UserTextReplacement], _ body: () throws -> Result
    ) rethrows -> Result {
        try $testReplacements.withValue(replacements, operation: body)
    }

    public static func withTestSubstitutionPrefs<Result>(
        _ prefs: SystemSubstitutionPrefs, _ body: () throws -> Result
    ) rethrows -> Result {
        try $testPrefs.withValue(prefs, operation: body)
    }

    public static func withTestQuotes<Result>(_ quotes: QuoteStyle, _ body: () throws -> Result) rethrows -> Result {
        try $testQuotes.withValue(quotes, operation: body)
    }

    public static func systemSubstitutionPrefs() -> SystemSubstitutionPrefs {
        if let testPrefs { return testPrefs }
        #if os(macOS)
        return SystemSubstitutionPrefs(
            smartQuotes: NSSpellChecker.isAutomaticQuoteSubstitutionEnabled,
            smartDashes: NSSpellChecker.isAutomaticDashSubstitutionEnabled,
            textReplacement: NSSpellChecker.isAutomaticTextReplacementEnabled)
        #else
        return .init()
        #endif
    }

    public static func userQuotes(_ language: String) -> QuoteStyle? {
        if let testQuotes { return testQuotes }
        #if os(macOS)
        let quotes = NSSpellChecker.shared.userQuotesArray(forLanguage: language)
        guard quotes.count >= 4 else { return nil }
        return .fromQuad(quotes)
        #else
        return nil
        #endif
    }

    /// Dictionary defaults carry the user's disabled entries. A stale entry
    /// in NSSpellChecker must not re-enable one of these shortcuts.
    static func mergeReplacementPairs(defaults: [Any], checker: [UserTextReplacement]) -> [UserTextReplacement] {
        var seen = Set<Data>(), disabled = Set<Data>()
        var result: [UserTextReplacement] = []
        for entry in defaults {
            guard let dict = entry as? [String: Any], let key = dict["replace"] as? String,
                  !key.isEmpty, let replacement = dict["with"] as? String else { continue }
            let enabled: Bool
            switch dict["on"] {
            case let number as NSNumber: enabled = number.boolValue
            case let value as String: enabled = !["0", "NO", "no", "false", "FALSE"].contains(value)
            default: enabled = true
            }
            let bytes = Data(key.utf8)
            guard enabled else { disabled.insert(bytes); continue }
            guard !key.utf8.elementsEqual(replacement.utf8), seen.insert(bytes).inserted else { continue }
            result.append(.init(replace: key, with: replacement))
        }
        for pair in checker {
            let bytes = Data(pair.replace.utf8)
            guard !bytes.isEmpty, !pair.replace.utf8.elementsEqual(pair.with.utf8),
                  !disabled.contains(bytes), seen.insert(bytes).inserted else { continue }
            result.append(pair)
        }
        return result
    }

    #if os(macOS)
    private static let cacheKey = "dev.rune.spell.userReplacements"
    #endif

    public static func userReplacements() -> [UserTextReplacement] {
        if let testReplacements { return testReplacements }
        #if os(macOS)
        let thread = Thread.current.threadDictionary
        if let cached = thread[cacheKey] as? [UserTextReplacement] { return cached }
        let defaults = UserDefaults.standard.array(forKey: "NSUserDictionaryReplacementItems") ?? []
        let checker = NSSpellChecker.shared.userReplacementsDictionary.map {
            UserTextReplacement(replace: $0.key, with: $0.value)
        }
        let pairs = mergeReplacementPairs(defaults: defaults, checker: checker)
        thread[cacheKey] = pairs
        return pairs
        #else
        return []
        #endif
    }

    public static func refreshUserReplacements() {
        #if os(macOS)
        Thread.current.threadDictionary.removeObject(forKey: cacheKey)
        #endif
    }
}
