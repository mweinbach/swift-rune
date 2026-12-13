import Foundation
#if os(Windows) && canImport(WinSDK)
import WinSDK
#endif

/// Errors thrown by runtime catalog loading (`Catalog.loadJSON`, `Catalog.loadBlob`).
public enum I18nError: Error, Sendable, Equatable, CustomStringConvertible {
    case unknownLocale(Int)
    case invalidJSON(String)
    case invalidSpanTable(bytes: Int, keys: Int)

    public var description: String {
        switch self {
        case .unknownLocale(let index):
            return "no locale \(index)"
        case .invalidJSON(let message):
            return message
        case .invalidSpanTable(let bytes, let keys):
            return "the span table has \(bytes) bytes, the catalog has \(keys) keys"
        }
    }
}

/// Parsed BCP-47 locale tag (`language[-script][-region]`) plus optional picker metadata (`id`, `label`, `rtl`).
public struct LocaleInfo: Sendable, Hashable, Codable, CustomStringConvertible {
    /// The CLDR root locale (`und`), used when a catalog has no locales or a tag is invalid.
    public static let root = LocaleInfo(id: "und", tag: "und", label: "und", rtl: false)

    public var id: String
    public var language: String
    public var script: String?
    public var region: String?
    public var label: String
    public var rtl: Bool
    private var explicitTag: String?

    public init(language: String, script: String? = nil, region: String? = nil) {
        self.language = language.lowercased()
        self.script = script?.capitalized
        self.region = region?.uppercased()
        self.explicitTag = nil
        var computedTag = self.language
        if let s = self.script { computedTag += "-\(s)" }
        if let r = self.region { computedTag += "-\(r)" }
        self.id = computedTag
        self.label = computedTag
        self.rtl = Self.inferRTL(language: self.language, script: self.script)
    }

    public init(_ tag: String) {
        let parsed = Self.parseTag(tag)
        self.init(language: parsed.language, script: parsed.script, region: parsed.region)
    }

    /// Creates a `LocaleInfo` with explicit manifest metadata (`id`, BCP-47 `tag`, picker `label`, `rtl`).
    public init(id: String, tag: String, label: String, rtl: Bool) {
        let parsed = Self.parseTag(tag)
        self.id = id
        self.language = parsed.language
        self.script = parsed.script
        self.region = parsed.region
        self.label = label
        self.rtl = rtl
        self.explicitTag = tag
    }

    private static func parseTag(_ tag: String) -> (language: String, script: String?, region: String?) {
        let normalized = tag.replacingOccurrences(of: "_", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = normalized.split(separator: "-").map(String.init)
        guard let first = parts.first, !first.isEmpty else {
            return ("en", nil, nil)
        }
        let lang = first.lowercased()
        var script: String? = nil
        var region: String? = nil
        for part in parts.dropFirst() {
            // A 1-character singleton (e.g. -u-, -t-, -x-) starts a BCP-47 extension/private-use sequence.
            if part.count == 1 {
                break
            }
            if part.count == 4 && part.allSatisfy(\.isLetter) && script == nil {
                script = part.capitalized
            } else if (part.count == 2 && part.allSatisfy(\.isLetter)) || (part.count == 3 && part.allSatisfy(\.isNumber)), region == nil {
                region = part.uppercased()
            }
        }
        return (lang, script, region)
    }

    private static func inferRTL(language: String, script: String?) -> Bool {
        switch language {
        case "ar", "he", "iw", "fa", "ur", "yi", "ps", "dv", "ug", "sd", "ku":
            return script == nil || script == "Arab" || script == "Hebr" || script == "Thaa"
        default:
            return script == "Arab" || script == "Hebr" || script == "Thaa"
        }
    }

    public var tag: String {
        if let explicitTag { return explicitTag }
        var out = language
        if let script { out += "-\(script)" }
        if let region { out += "-\(region)" }
        return out
    }

    public var isRTL: Bool { rtl }

    public var description: String { tag }

    public static func == (lhs: LocaleInfo, rhs: LocaleInfo) -> Bool {
        lhs.language == rhs.language
            && lhs.script == rhs.script
            && lhs.region == rhs.region
            && lhs.id == rhs.id
            && lhs.label == rhs.label
            && lhs.rtl == rhs.rtl
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(language)
        hasher.combine(script)
        hasher.combine(region)
        hasher.combine(id)
        hasher.combine(label)
        hasher.combine(rtl)
    }
}

/// Returns the index in `supported` of the best matching locale for `preferred` (BCP-47 tags, most wanted first)
/// using CLDR likely-subtag script expansion and Norwegian (`no`/`nb`/`nn`) equivalence, or `nil` when none match.
public func negotiate(_ preferred: [String], supported: [String]) -> Int? {
    struct Match {
        let language: String
        let script: String
        let region: String?
        let rawLanguage: String
        let rawRegion: String?
    }
    func maximize(_ raw: String) -> Match? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        #if os(WASI) && RUNE_BROWSER_TEXT
        if let expanded = WebIntl.call(.maximize, trimmed) {
            let parts = expanded.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 5 else { return nil }
            return Match(language: parts[2], script: parts[3], region: parts[4].isEmpty ? nil : parts[4],
                         rawLanguage: parts[0], rawRegion: parts[1].isEmpty ? nil : parts[1])
        }
        #endif
        guard let canonical = LocaleFormats.validatedBCP47Tag(trimmed) else { return nil }
        let info = LocaleInfo(canonical)
        let maximal = LocaleInfo(Locale.Language(identifier: info.tag).maximalIdentifier)
        return Match(language: maximal.language,
                     script: info.script ?? likelyScript(for: info, maximal: maximal),
                     region: info.region ?? maximal.region,
                     rawLanguage: info.language, rawRegion: info.region)
    }

    let targets = supported.map(maximize)
    for pref in preferred {
        guard let source = maximize(pref) else { continue }
        var best: (index: Int, rank: Int)?
        for (index, candidate) in targets.enumerated() {
            guard let candidate, candidate.script == source.script else { continue }
            let rank: Int
            if candidate.language == source.language {
                if candidate.region != source.region { rank = 2 }
                else if candidate.rawLanguage != source.rawLanguage || candidate.rawRegion != source.rawRegion { rank = 1 }
                else { return index }
            } else if isNorwegian(source.language) && isNorwegian(candidate.language) {
                rank = 3
            } else { continue }
            if rank < (best?.rank ?? Int.max) { best = (index, rank) }
        }
        if let best { return best.index }
    }
    return nil
}

/// Negotiates the best supported locale from user preferences with fallback.
public func negotiateLocale(
    requested: [String],
    available: [String],
    default fallback: String = "en"
) -> String {
    if let idx = negotiate(requested, supported: available) {
        return available[idx]
    }
    return fallback
}

private func isNorwegian(_ lang: String) -> Bool {
    lang == "no" || lang == "nb" || lang == "nn"
}

private func likelyScript(for locale: LocaleInfo, maximal: LocaleInfo) -> String {
    switch locale.language {
    case "zh":
        switch locale.region {
        case "TW", "HK", "MO": return "Hant"
        default: return "Hans"
        }
    case "yue":
        switch locale.region {
        case "CN": return "Hans"
        default: return "Hant"
        }
    case "sr":
        switch locale.region {
        case "XK", "ME": return "Latn"
        default: return "Cyrl"
        }
    case "pa":
        switch locale.region {
        case "PK": return "Arab"
        default: return "Guru"
        }
    case "uz":
        switch locale.region {
        case "AF": return "Arab"
        default: return "Latn"
        }
    case "az":
        switch locale.region {
        case "IR": return "Arab"
        default: return "Latn"
        }
    case "kk", "ky":
        return locale.region == "CN" ? "Arab" : "Cyrl"
    case "ku":
        return (locale.region == "IQ" || locale.region == "IR") ? "Arab" : "Latn"
    case "mn":
        return locale.region == "CN" ? "Mong" : "Cyrl"
    case "sd":
        return locale.region == "IN" ? "Deva" : "Arab"
    case "tg":
        return locale.region == "PK" ? "Arab" : "Cyrl"
    case "ar", "fa", "ur", "ps", "ug":
        return "Arab"
    case "he", "iw", "yi":
        return "Hebr"
    case "ru", "uk", "be", "bg", "mk":
        return "Cyrl"
    case "ja": return "Jpan"
    case "ko": return "Kore"
    case "el": return "Grek"
    case "hi", "mr", "ne", "sa": return "Deva"
    case "th": return "Thai"
    case "hy": return "Armn"
    case "ka": return "Geor"
    case "bn", "as": return "Beng"
    case "ta": return "Taml"
    case "te": return "Telu"
    case "kn": return "Knda"
    case "ml": return "Mlym"
    case "gu": return "Gujr"
    case "or": return "Orya"
    case "si": return "Sinh"
    case "my": return "Mymr"
    case "km": return "Khmr"
    case "lo": return "Laoo"
    case "am", "ti": return "Ethi"
    case "dv": return "Thaa"
    default:
        return maximal.script ?? "Latn"
    }
}

/// Returns the OS's preferred languages as BCP-47 tags, most wanted first:
/// Windows' Preferred languages list (`HKCU\Control Panel\International\User Profile\Languages`,
/// falling back to `GetUserPreferredUILanguages`), Apple platforms' `Locale.preferredLanguages`,
/// and POSIX locale environment variables elsewhere (`posixLanguages`).
public func systemLanguages() -> [String] {
    #if os(Windows) && canImport(WinSDK)
    return windowsProfileLanguages() ?? windowsUILanguages()
    #elseif os(macOS) || os(iOS) || os(tvOS) || os(visionOS) || os(watchOS)
    return normalizeTags(Locale.preferredLanguages)
    #elseif os(Android)
    return PreferredLanguages.androidLanguages { posixLanguages { ProcessInfo.processInfo.environment[$0] } }
    #elseif os(WASI)
    if let languages = PreferredLanguages.currentHostLanguages { return languages }
    return posixLanguages { ProcessInfo.processInfo.environment[$0] }
    #else
    return posixLanguages { ProcessInfo.processInfo.environment[$0] }
    #endif
}

/// Parses POSIX locale environment variables (`LANGUAGE`, `LC_ALL`, `LC_MESSAGES`, `LANG`)
/// into deduplicated BCP-47 tags, stripping `.encoding` and `@variant` and ignoring `C` / `POSIX`.
public func posixLanguages(_ env: (String) -> String?) -> [String] {
    PreferredLanguages.posixLanguages(env)
}

internal func normalizeTags<S: Sequence>(_ tags: S) -> [String] where S.Element: StringProtocol {
    PreferredLanguages.normalize(tags)
}

internal func parseWideMultiSZ(_ units: [UInt16]) -> [String] {
    PreferredLanguages.parseWideMultiSZ(units)
}

#if os(Windows) && canImport(WinSDK)
/// Reads the Windows Preferred languages list (Settings -> Time & language -> Language & region)
/// directly from `HKCU\Control Panel\International\User Profile\Languages` (`REG_MULTI_SZ`)
/// to avoid WinRT activation cost during startup.
internal func windowsProfileLanguages() -> [String]? {
    let subkey = Array("Control Panel\\International\\User Profile".utf16) + [0]
    let valueName = Array("Languages".utf16) + [0]
    return subkey.withUnsafeBufferPointer { subkeyBuf in
        valueName.withUnsafeBufferPointer { valueBuf in
            var byteCount: DWORD = 0
            let probe = RegGetValueW(
                HKEY_CURRENT_USER,
                subkeyBuf.baseAddress,
                valueBuf.baseAddress,
                DWORD(RRF_RT_REG_MULTI_SZ),
                nil,
                nil,
                &byteCount
            )
            guard probe == LSTATUS(ERROR_SUCCESS), byteCount >= 2 else {
                return nil
            }
            var buffer = [UInt16](repeating: 0, count: Int(byteCount + 1) / 2)
            let status = buffer.withUnsafeMutableBytes { raw in
                RegGetValueW(
                    HKEY_CURRENT_USER,
                    subkeyBuf.baseAddress,
                    valueBuf.baseAddress,
                    DWORD(RRF_RT_REG_MULTI_SZ),
                    nil,
                    raw.baseAddress,
                    &byteCount
                )
            }
            guard status == LSTATUS(ERROR_SUCCESS) else {
                return nil
            }
            let written = min(Int(byteCount) / 2, buffer.count)
            let langs = parseWideMultiSZ(Array(buffer.prefix(written)))
            return langs.isEmpty ? nil : langs
        }
    }
}

internal func windowsUILanguages() -> [String] {
    var count: ULONG = 0
    var length: ULONG = 0
    guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, nil, &length).boolValue,
          length > 0 else {
        return []
    }
    var buffer = [UInt16](repeating: 0, count: Int(length))
    let ok = buffer.withUnsafeMutableBufferPointer { ptr in
        GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, ptr.baseAddress, &length).boolValue
    }
    guard ok else { return [] }
    let written = min(Int(length), buffer.count)
    return parseWideMultiSZ(Array(buffer.prefix(written)))
}
#endif

/// CLDR cardinal plural category.
public enum PluralCategory: String, Sendable, Hashable, Codable, CaseIterable {
    case zero
    case one
    case two
    case few
    case many
    case other

    /// Evaluates CLDR cardinal plural category for integer `count` in `locale`.
    public static func select(count: Int, locale: LocaleInfo) -> PluralCategory {
        select(count: UInt64(count.magnitude), locale: locale)
    }

    /// Evaluates CLDR cardinal plural category for unsigned integer `count` in `locale`.
    public static func select(count: UInt64, locale: LocaleInfo) -> PluralCategory {
        #if os(WASI) && RUNE_BROWSER_TEXT
        WebIntl.category(locale.tag, WebIntl.pluralOperand(count))
        #else
        CardinalOperands(count).category(locale)
        #endif
    }

    public static func select(count: FixedDecimal, locale: LocaleInfo) -> PluralCategory {
        #if os(WASI) && RUNE_BROWSER_TEXT
        WebIntl.category(locale.tag, count)
        #else
        CardinalOperands(count).category(locale)
        #endif
    }
}

/// CLDR plural selection, number formatting, and list formatting for one BCP 47 locale tag,
/// usable without a generated `Catalog`.
///
/// An empty or invalid tag falls back to the CLDR root locale (`und`).
public struct LocaleFormats: Sendable, Equatable, CustomDebugStringConvertible {
    /// Formatters for the CLDR root locale (`und`).
    public static let root = LocaleFormats(validatedTag: "und", localeInfo: .root)

    /// The canonical BCP-47 tag used by these formatters (`"und"` when initialized with an empty or invalid tag).
    public let tag: String
    private let localeInfo: LocaleInfo
    private let formatter = LocaleDecimalFormatter()

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.tag == rhs.tag }

    /// Formatters for the BCP-47 locale tag `tag`, falling back to the root locale (`und`) if
    /// `tag` is empty or invalid.
    public init(_ tag: String) {
        #if os(WASI) && RUNE_BROWSER_TEXT
        let canonical = WebIntl.call(.canonical, tag) ?? Self.validatedBCP47Tag(tag)
        #else
        let canonical = Self.validatedBCP47Tag(tag)
        #endif
        if let normalized = canonical {
            self.tag = normalized
            self.localeInfo = normalized == "und" ? .root : LocaleInfo(normalized)
        } else {
            self.tag = "und"
            self.localeInfo = .root
        }
    }

    private init(validatedTag: String, localeInfo: LocaleInfo) {
        self.tag = validatedTag
        self.localeInfo = localeInfo
    }

    public var debugDescription: String {
        "LocaleFormats(locale: \"\(tag)\")"
    }

    /// The CLDR cardinal plural category for `count` in this locale.
    public func plural(_ count: Int) -> PluralCategory {
        PluralCategory.select(count: count, locale: localeInfo)
    }

    /// The CLDR cardinal plural category for unsigned `count` in this locale.
    public func plural(_ count: UInt64) -> PluralCategory {
        PluralCategory.select(count: count, locale: localeInfo)
    }

    public func pluralI64(_ count: Int64) -> PluralCategory {
        plural(count.magnitude)
    }

    public func pluralDecimal(_ count: FixedDecimal) -> PluralCategory {
        PluralCategory.select(count: count, locale: localeInfo)
    }

    /// Localized digits, grouping and all written fraction digits.
    public func formatDecimal(_ value: FixedDecimal) -> String {
        #if os(WASI) && RUNE_BROWSER_TEXT
        WebIntl.call(.exact, tag, value.description, digits: value.fractionDigits) ?? WebIntl.root(value)
        #else
        formatter.render(value, tag: tag)
        #endif
    }

    public func integer(_ n: Int64) -> String {
        #if os(WASI) && RUNE_BROWSER_TEXT
        WebIntl.call(.integer, tag, String(n)) ?? WebIntl.root(FixedDecimal(n))
        #else
        formatDecimal(FixedDecimal(n))
        #endif
    }

    /// Rounds the shortest round-trip value half away from zero. Trailing
    /// fractional zeros are dropped only for this floating point API.
    public func decimal(_ n: Double, maxFraction: Int = 2) -> String {
        if n.isNaN { return "NaN" }
        guard n.isFinite else { return n.sign == .minus ? "-inf" : "inf" }
        #if os(WASI) && RUNE_BROWSER_TEXT
        let digits = min(100, max(0, maxFraction))
        if let result = WebIntl.call(.decimal, tag, String(n), digits: digits) { return result }
        guard let value = FixedDecimal(String(n)) else { return String(n) }
        return WebIntl.root(value.rounded(maxFraction: max(0, maxFraction)))
        #else
        let raw = n == 0 ? "0" : String(n)
        guard let value = FixedDecimal(raw) else { return raw }
        return formatDecimal(value.rounded(maxFraction: maxFraction))
        #endif
    }

    /// `items` joined as this locale's long conjunction list (`a, b, and c`, `a, b und c`).
    public func list(_ items: [String]) -> String {
        #if os(WASI) && RUNE_BROWSER_TEXT
        WebIntl.list(.list, tag, items)
        #else
        if items.isEmpty { return "" }
        return items.formatted(.list(type: .and).locale(Locale(identifier: tag)))
        #endif
    }

    /// `items` joined as this locale's long disjunction list (`a, b, or c`, `a, b oder c`).
    public func listOr(_ items: [String]) -> String {
        #if os(WASI) && RUNE_BROWSER_TEXT
        WebIntl.list(.listOr, tag, items)
        #else
        if items.isEmpty { return "" }
        return items.formatted(.list(type: .or).locale(Locale(identifier: tag)))
        #endif
    }

    private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    private static func isASCIIAlnum(_ b: UInt8) -> Bool {
        isASCIIAlpha(b) || isASCIIDigit(b)
    }

    fileprivate static func validatedBCP47Tag(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        let subtags = raw.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "_" })
        guard let first = subtags.first, !first.isEmpty else { return nil }

        // Language subtag: 2-3 or 5-8 ASCII letters ("und" is 3 letters).
        let firstBytes = first.utf8
        guard (firstBytes.count == 2 || firstBytes.count == 3 || (5...8).contains(firstBytes.count)),
              firstBytes.allSatisfy(isASCIIAlpha) else {
            return nil
        }

        enum Stage { case script, region, variant, ext, privateUse }
        var stage: Stage = .script
        var needExtValue = false

        for sub in subtags.dropFirst() {
            let bytes = sub.utf8
            guard !bytes.isEmpty, bytes.allSatisfy(isASCIIAlnum) else { return nil }
            let count = bytes.count

            if stage == .privateUse {
                guard (1...8).contains(count) else { return nil }
                needExtValue = false
                continue
            }

            if count == 1 {
                guard !needExtValue else { return nil }
                let singleton = bytes[bytes.startIndex]
                if singleton == 0x78 || singleton == 0x58 { // 'x' / 'X'
                    stage = .privateUse
                } else {
                    stage = .ext
                }
                needExtValue = true
                continue
            }

            if stage == .ext {
                guard (2...8).contains(count) else { return nil }
                needExtValue = false
                continue
            }

            if stage == .script, count == 4, bytes.allSatisfy(isASCIIAlpha) {
                stage = .region
                continue
            }
            if (stage == .script || stage == .region),
               ((count == 2 && bytes.allSatisfy(isASCIIAlpha)) || (count == 3 && bytes.allSatisfy(isASCIIDigit)))
            {
                stage = .variant
                continue
            }
            if (5...8).contains(count) || (count == 4 && isASCIIDigit(bytes[bytes.startIndex])) {
                stage = .variant
                continue
            }
            return nil
        }

        if needExtValue {
            return nil
        }
        return subtags.map(String.init).joined(separator: "-")
    }
}

/// One piece of a parsed `Template`: literal text or a placeholder argument name.
public enum TemplatePart: Sendable, Equatable {
    case text(String)
    case arg(String)
}

/// Pre-parsed `{{variable}}` interpolation template.
public struct Template: Sendable, Equatable {
    private enum Segment: Sendable, Equatable {
        case literal(String)
        case variable(String)
    }

    private let segments: [Segment]
    public let source: String

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.segments == rhs.segments }

    /// The template's literal runs and placeholder argument names in order.
    public var parts: [TemplatePart] {
        segments.map { seg in
            switch seg {
            case .literal(let s): return .text(s)
            case .variable(let name): return .arg(name)
            }
        }
    }

    /// Splits `source` into literal text runs and `{{name}}` placeholder argument parts.
    public static func parts(_ source: String) -> [TemplatePart] {
        Template(source).parts
    }

    public init(_ source: String) {
        self.source = source
        var out: [Segment] = []
        var pos = source.startIndex

        func appendLiteral(_ slice: Substring) {
            guard !slice.isEmpty else { return }
            let str = String(slice)
            if case .literal(let prev)? = out.last {
                out[out.count - 1] = .literal(prev + str)
            } else {
                out.append(.literal(str))
            }
        }

        while pos < source.endIndex {
            guard let openRange = source[pos...].range(of: "{{") else {
                appendLiteral(source[pos...])
                break
            }
            let open = openRange.lowerBound
            let inner = openRange.upperBound
            if let firstClose = source[inner...].firstIndex(of: "}"),
               firstClose > inner,
               source[firstClose...].hasPrefix("}}") {
                let name = source[inner..<firstClose].trimmingCharacters(in: .whitespaces)
                let afterClose = source.index(firstClose, offsetBy: 2)
                appendLiteral(source[pos..<open])
                out.append(.variable(name))
                pos = afterClose
            } else {
                let nextPos = source.index(after: open)
                appendLiteral(source[pos..<nextPos])
                pos = nextPos
            }
        }

        self.segments = out
    }

    public func render(_ args: [String: String] = [:]) -> String {
        render(args, fallback: nil)
    }

    /// Supply an implicit argument without copying or extending the caller's dictionary.
    func render(_ args: [String: String], fallback: (name: String, value: String)?) -> String {
        var result = ""
        result.reserveCapacity(source.utf8.count)
        for seg in segments {
            switch seg {
            case .literal(let s):
                result += s
            case .variable(let name):
                if let val = args[name] {
                    result += val
                } else if let fallback, fallback.name == name {
                    result += fallback.value
                }
            }
        }
        return result
    }
}

/// Message entry in a `Catalog`: either a single template or pluralized forms.
public enum CatalogEntry: Sendable, Equatable {
    case single(Template)
    case plural([PluralCategory: Template])
}

/// One locale's message blob: concatenated UTF-8 text plus little-endian `(start, len)` `u32` span pairs.
/// Supports both compile-time embedded blobs (`init(text:spans:)`) and lazy runtime loading (`later()`).
public final class Messages: @unchecked Sendable, Equatable {
    private enum Storage {
        case later
        case loaded(utf8: [UInt8], spans: [UInt8])
    }

    private let lock = NSLock()
    private var storage: Storage

    public init(text: String, spans: [UInt8]) {
        self.storage = .loaded(utf8: Array(text.utf8), spans: spans)
    }

    private init(storage: Storage) {
        self.storage = storage
    }

    /// Creates a deferred message slot to be filled at runtime via `Catalog.loadJSON(locale:json:)`.
    public static func later() -> Messages {
        Messages(storage: .later)
    }

    /// Returns whether messages are embedded or have already been loaded at runtime.
    public func present() -> Bool {
        lock.withLock {
            if case .loaded = storage { return true }
            return false
        }
    }

    /// Returns the message for key index `key`, or `nil` when absent, unloaded, or out of range.
    public func get(_ key: Int) -> String? {
        guard key >= 0 else { return nil }
        let snapshot: ([UInt8], [UInt8])? = lock.withLock {
            if case .loaded(let utf8, let spans) = storage {
                return (utf8, spans)
            }
            return nil
        }
        guard let (utf8, spans) = snapshot else { return nil }
        let (at, mulOverflow) = key.multipliedReportingOverflow(by: 8)
        guard !mulOverflow else { return nil }
        let (end, addOverflow) = at.addingReportingOverflow(8)
        guard !addOverflow, end <= spans.count else { return nil }
        let start = UInt32(spans[at])
            | (UInt32(spans[at + 1]) << 8)
            | (UInt32(spans[at + 2]) << 16)
            | (UInt32(spans[at + 3]) << 24)
        if start == UInt32.max {
            return nil
        }
        let len = UInt32(spans[at + 4])
            | (UInt32(spans[at + 5]) << 8)
            | (UInt32(spans[at + 6]) << 16)
            | (UInt32(spans[at + 7]) << 24)
        let (textEnd, endOverflow) = start.addingReportingOverflow(len)
        guard !endOverflow,
              let s = Int(exactly: start),
              let e = Int(exactly: textEnd),
              s >= 0,
              e <= utf8.count else {
            return nil
        }
        if s > 0 && s < utf8.count && (utf8[s] & 0xC0) == 0x80 {
            return nil
        }
        if e < utf8.count && (utf8[e] & 0xC0) == 0x80 {
            return nil
        }
        return String(decoding: utf8[s..<e], as: UTF8.self)
    }

    /// Only the winner allocates the final UTF-8 buffer. A losing closure
    /// and its captures are released after unlocking, before returning.
    @discardableResult
    internal func publishOnce(_ initializer: () -> (text: String, spans: [UInt8])) -> Bool {
        lock.withLock {
            guard case .later = storage else { return false }
            let blob = initializer()
            storage = .loaded(utf8: Array(blob.text.utf8), spans: blob.spans)
            return true
        }
    }

    public static func == (lhs: Messages, rhs: Messages) -> Bool {
        if lhs === rhs { return true }
        let l = lhs.lock.withLock { lhs.storage }
        let r = rhs.lock.withLock { rhs.storage }
        switch (l, r) {
        case (.later, .later):
            return true
        case (.loaded(let lu, let ls), .loaded(let ru, let rs)):
            return lu == ru && ls == rs
        default:
            return false
        }
    }
}

/// Translation catalog for a single locale or a multi-locale indexed blob bundle.
public struct Catalog: Sendable, Equatable {
    public var locale: LocaleInfo
    public var entries: [String: CatalogEntry]

    public let keys: [String]
    public let plurals: [String]
    public let pluralForms: [[UInt32]]
    public let locales: [LocaleInfo]
    public let messages: [Messages]
    private let fallbackChains: [[Int]]

    internal func fallbackChain(_ index: Int) -> [Int] {
        guard fallbackChains.indices.contains(index) else { return fallbackChains.first ?? [] }
        return fallbackChains[index]
    }

    public init(locale: LocaleInfo, entries: [String: CatalogEntry] = [:]) {
        self.locale = locale
        self.entries = entries
        self.keys = []
        self.plurals = []
        self.pluralForms = []
        self.locales = [locale]
        self.messages = []
        self.fallbackChains = [[0]]
    }

    /// Creates a multi-locale blob catalog matching upstream `rune_i18n::Catalog::new`.
    public init(
        keys: [String],
        plurals: [String],
        pluralForms: [[UInt32]],
        locales: [LocaleInfo],
        messages: [Messages]
    ) {
        self.locale = locales.first ?? .root
        self.entries = [:]
        self.keys = keys
        self.plurals = plurals
        self.pluralForms = pluralForms
        self.locales = locales
        self.messages = messages
        self.fallbackChains = LocaleFallback.chains(locales.map(\.tag))
    }

    /// Returns whether `locale`'s messages are embedded or already loaded at runtime.
    public func present(_ locale: Int) -> Bool {
        guard locale >= 0 && locale < messages.count else { return false }
        return messages[locale].present()
    }

    /// Fills a deferred runtime locale (`Messages.later()`) from a flat JSON object of `key -> message`.
    /// Unknown keys are ignored, missing keys walk parent locales and then locale 0, and missing RTL messages get LRI..PDI isolation.
    public func loadJSON(locale: Int, json: String) throws {
        guard locale >= 0 && locale < messages.count else {
            throw I18nError.unknownLocale(locale)
        }
        let target = messages[locale]
        if target.present() { return }
        guard let data = json.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = raw as? [String: Any] else {
            throw I18nError.invalidJSON("not a JSON object")
        }
        let (text, spans) = Catalog.blob(
            keys: keys,
            message: { dict[$0] as? String },
            isolate: { key in
                LocaleFallback.isolatedFallback(key, plurals: plurals, chain: fallbackChain(locale),
                    isRTL: { locales.indices.contains($0) && locales[$0].rtl }, message: { index, name in
                        if index == locale { return dict[name] as? String }
                        guard messages.indices.contains(index), let k = Catalog.find(keys, name: name) else { return nil }
                        return messages[index].get(k)
                    })
            }
        )
        target.publishOnce { (text, spans) }
    }

    /// Fills a locale the build left for run time (`Messages.later()`) from the blob the build
    /// wrote for it (`I18nCodegen.generateLater`: `<id>.txt` and `<id>.spans`), with nothing to
    /// parse. The blob must come from the same build as the program: its span table has one entry
    /// per key (`keys.count * 8` bytes), and one of another length is refused. A locale that is
    /// already present is left as it is.
    public func loadBlob(locale: Int, text: String, spans: [UInt8]) throws {
        guard locale >= 0 && locale < messages.count else {
            throw I18nError.unknownLocale(locale)
        }
        let target = messages[locale]
        if target.present() { return }
        let (expectedBytes, overflow) = keys.count.multipliedReportingOverflow(by: 8)
        if overflow || spans.count != expectedBytes {
            throw I18nError.invalidSpanTable(bytes: spans.count, keys: keys.count)
        }
        target.publishOnce { (text, spans) }
    }

    /// Binary search for `name` in UTF-8-byte-sorted `keys`.
    public static func find(_ keys: [String], name: String) -> Int? {
        var lo = 0
        var hi = keys.count
        let nameBytes = Array(name.utf8)
        while lo < hi {
            let mid = (lo + hi) / 2
            let midBytes = Array(keys[mid].utf8)
            if midBytes.lexicographicallyPrecedes(nameBytes) {
                lo = mid + 1
            } else if nameBytes.lexicographicallyPrecedes(midBytes) {
                hi = mid
            } else {
                return mid
            }
        }
        return nil
    }

    /// Builds the `(text, spans)` blob for `keys`, wrapping missing RTL messages with `\u{2066}...\u{2069}` when `isolate` returns a source string.
    public static func blob(
        keys: [String],
        message: (String) -> String?,
        isolate: ((String) -> String?)? = nil
    ) -> (String, [UInt8]) {
        var utf8Buf: [UInt8] = []
        var spans: [UInt8] = []
        spans.reserveCapacity(keys.count * 8)
        for key in keys {
            let own = message(key)
            let resolved: String?
            if let own {
                resolved = own
            } else if let isolate, let src = isolate(key) {
                resolved = "\u{2066}\(src)\u{2069}"
            } else {
                resolved = nil
            }
            let start: UInt32
            let len: UInt32
            if let msg = resolved {
                start = UInt32(utf8Buf.count)
                let bytes = Array(msg.utf8)
                len = UInt32(bytes.count)
                utf8Buf.append(contentsOf: bytes)
            } else {
                start = UInt32.max
                len = 0
            }
            spans.append(UInt8(truncatingIfNeeded: start))
            spans.append(UInt8(truncatingIfNeeded: start >> 8))
            spans.append(UInt8(truncatingIfNeeded: start >> 16))
            spans.append(UInt8(truncatingIfNeeded: start >> 24))
            spans.append(UInt8(truncatingIfNeeded: len))
            spans.append(UInt8(truncatingIfNeeded: len >> 8))
            spans.append(UInt8(truncatingIfNeeded: len >> 16))
            spans.append(UInt8(truncatingIfNeeded: len >> 24))
        }
        return (String(decoding: utf8Buf, as: UTF8.self), spans)
    }

    internal func pluralForms(for key: I18nPluralKey) -> [Int?] {
        let idx = key.index >= 0 ? key.index : (Catalog.find(plurals, name: key.rawValue) ?? -1)
        guard idx >= 0 && idx < pluralForms.count else {
            return Array(repeating: nil, count: 6)
        }
        let row = pluralForms[idx]
        return (0..<6).map { column in
            guard row.indices.contains(column), row[column] != .max else { return nil }
            return Int(exactly: row[column])
        }
    }

    internal func pluralName(for key: I18nPluralKey) -> String {
        if key.index >= 0 && key.index < plurals.count {
            return plurals[key.index]
        }
        return key.rawValue
    }

    /// Parses a JSON dictionary where values are either strings (`"Hello {{name}}"`)
    /// or plural objects (`{"one": "{{count}} item", "other": "{{count}} items"}`)
    /// or nested namespaces (`{"settings": {"title": "Settings"}}` -> `"settings.title"`).
    public static func fromJSON(locale: String, data: Data) throws -> Catalog {
        let raw = try JSONSerialization.jsonObject(with: data, options: [])
        guard let dict = raw as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        var entries: [String: CatalogEntry] = [:]
        flatten(dict: dict, prefix: "", into: &entries)
        return Catalog(locale: LocaleInfo(locale), entries: entries)
    }

    private static func flatten(dict: [String: Any], prefix: String, into entries: inout [String: CatalogEntry]) {
        let pluralKeys = Set(PluralCategory.allCases.map(\.rawValue))
        for (k, v) in dict {
            let fullKey = prefix.isEmpty ? k : "\(prefix).\(k)"
            if let str = v as? String {
                entries[fullKey] = .single(Template(str))
            } else if let sub = v as? [String: Any] {
                let keys = Set(sub.keys)
                if !keys.isEmpty && keys.isSubset(of: pluralKeys) && sub.values.allSatisfy({ $0 is String }) {
                    var forms: [PluralCategory: Template] = [:]
                    for (pk, pv) in sub {
                        if let cat = PluralCategory(rawValue: pk), let s = pv as? String {
                            forms[cat] = Template(s)
                        }
                    }
                    entries[fullKey] = .plural(forms)
                } else {
                    flatten(dict: sub, prefix: fullKey, into: &entries)
                }
            }
        }
    }
}

/// Multi-locale localization bundle with fallback resolution, plural selection, and `{{var}}` formatting.
public struct I18n: Sendable {
    /// Ordinary setter calls preserve Swift value semantics. localeController
    /// explicitly shares the active locale with an app or a worker thread.
    var localeCell: LocaleCell
    public var currentLocale: LocaleInfo { localeCell.read().locale }
    public var fallbackLocale: LocaleInfo
    public let catalog: Catalog?
    private var catalogs: [String: Catalog]
    private var localeOrder: [String]
    private var catalogTags: [String: String] = [:]
    private var currentIndex: Int { localeCell.read().index }
    /// Changes once per successful locale change, including changes by tag.
    public var localeRevision: UInt64 { localeCell.snapshot().revision }

    public init(
        locale: String = "en",
        fallback: String = "en",
        catalogs: [Catalog] = []
    ) {
        let current = LocaleInfo(locale)
        self.fallbackLocale = LocaleInfo(fallback)
        self.catalog = nil
        var map: [String: Catalog] = [:]
        var order: [String] = []
        for cat in catalogs {
            let tag = cat.locale.tag
            if map[tag] == nil {
                order.append(tag)
            }
            map[tag] = cat
        }
        self.catalogs = map
        for tag in order {
            if let key = LocaleFallback.tags(tag).first, catalogTags[key] == nil { catalogTags[key] = tag }
        }
        self.localeOrder = order
        self.localeCell = LocaleCell(order.firstIndex(of: current.tag) ?? 0, current)
    }

    /// Initializes a translator over a multi-locale blob `Catalog`, starting at locale index 0
    /// (falling back to the CLDR root locale `und` when the catalog lists no locales).
    public init(catalog: Catalog) {
        self.catalog = catalog
        let first = catalog.locales.first ?? .root
        self.localeCell = LocaleCell(0, first)
        self.fallbackLocale = first
        self.catalogs = [:]
        self.localeOrder = catalog.locales.map(\.tag)
    }

    /// Supported locales in catalog order.
    public var locales: [LocaleInfo] {
        if let catalog { return catalog.locales }
        return localeOrder.compactMap { catalogs[$0]?.locale }
    }

    /// Current locale index into `locales`.
    public var localeIndex: Int {
        currentIndex
    }

    /// Returns `LocaleInfo` for the current locale, falling back to the first locale or root (`und`).
    public func info() -> LocaleInfo {
        let current = localeCell.read()
        let all = locales
        if all.indices.contains(current.index) { return all[current.index] }
        if let first = all.first {
            return first
        }
        if catalog != nil {
            return .root
        }
        return current.locale
    }

    /// Returns the index in `locales` whose `id` matches `id`, or `nil`.
    public func findLocale(_ id: String) -> Int? {
        locales.firstIndex { $0.id == id }
    }

    public mutating func insert(_ catalog: Catalog) {
        if !isKnownUniquelyReferenced(&localeCell) { self = detached() }
        let tag = catalog.locale.tag
        if catalogs[tag] == nil {
            localeOrder.append(tag)
        }
        catalogs[tag] = catalog
        if let key = LocaleFallback.tags(tag).first, catalogTags[key] == nil { catalogTags[key] = tag }
    }

    private mutating func detachIfShared() {
        if !isKnownUniquelyReferenced(&localeCell) { self = detached() }
    }

    /// Signal new runtime messages without switching locales.
    public mutating func invalidate() {
        detachIfShared()
        localeCell.invalidate()
    }

    func target(_ tag: String) -> (Int, LocaleInfo)? {
        if let catalog {
            let idx = negotiate(requested: [tag])
            guard catalog.locales.indices.contains(idx) else { return nil }
            return (idx, catalog.locales[idx])
        }
        let best = negotiateLocale(
            requested: [tag],
            available: localeOrder,
            default: fallbackLocale.tag
        )
        return (localeOrder.firstIndex(of: best) ?? 0, catalogs[best]?.locale ?? LocaleInfo(best))
    }

    @discardableResult
    private mutating func setLocale(_ index: Int, _ locale: LocaleInfo) -> Bool {
        let value = localeCell.snapshot()
        guard value.index != index || value.locale.tag != locale.tag else { return false }
        detachIfShared()
        return localeCell.set(index, locale)
    }

    public mutating func setLocale(_ tag: String) {
        guard let (index, locale) = target(tag) else { return }
        setLocale(index, locale)
    }

    /// Selects a locale by index. Invalid and unchanged indices are no-ops.
    @discardableResult
    public mutating func setLocale(_ index: Int) -> Bool {
        let all = locales
        guard all.indices.contains(index) else { return false }
        return setLocale(index, all[index])
    }

    public var isRTL: Bool { currentLocale.isRTL }

    /// All catalog locale tags registered in this bundle.
    public var availableLocales: [String] {
        if let catalog {
            return catalog.locales.map(\.tag).sorted()
        }
        return Array(catalogs.keys).sorted()
    }

    /// Returns whether `key` exists in either the current or fallback locale chain.
    public func hasKey(_ key: String) -> Bool {
        if let catalog {
            return Catalog.find(catalog.keys, name: key) != nil
        }
        return lookup(key) != nil
    }

    /// Negotiates the best supported locale index from `preferred`, defaulting to `0` (source locale).
    public func negotiateIndex(_ preferred: [String]) -> Int {
        let tags = locales.map(\.tag)
        return RuneI18n.negotiate(preferred, supported: tags) ?? 0
    }

    private func negotiate(requested preferred: [String]) -> Int {
        negotiateIndex(preferred)
    }

    /// Negotiates the best supported locale from `preferred` without mutating `currentLocale`.
    public func negotiate(_ preferred: [String]) -> String {
        if let catalog {
            let tags = catalog.locales.map(\.tag)
            return negotiateLocale(requested: preferred, available: tags, default: fallbackLocale.tag)
        }
        return negotiateLocale(requested: preferred, available: localeOrder, default: fallbackLocale.tag)
    }

    private func activeFormats() -> LocaleFormats {
        localeCell.formatter(for: currentLocale)
    }

    /// Formats `n` with the current locale's digits and grouping (`1,234`, `1.234`).
    public func integer(_ n: Int64) -> String {
        activeFormats().integer(n)
    }

    /// Formats `n` rounded half away from zero to at most `maxFraction` fraction digits
    /// using the shortest round-trip decimal representation of `n`.
    public func decimal(_ n: Double, maxFraction: Int = 2) -> String {
        activeFormats().decimal(n, maxFraction: maxFraction)
    }

    /// Formats `items` as the current locale's long conjunction list (`a, b, and c`).
    public func list(_ items: [String]) -> String {
        activeFormats().list(items)
    }

    /// Formats `items` as the current locale's long disjunction list (`a, b, or c`, `a, b oder c`).
    public func listOr(_ items: [String]) -> String {
        activeFormats().listOr(items)
    }

    /// Formats `n` in compact notation (`1.2K`, `3.4M`, `5.6B`, `1.2T`) using the current locale's decimal separator.
    public func compact(_ n: Double, maxFraction: Int = 1) -> String {
        let sign = n < 0 ? "-" : ""
        let absVal = abs(n)
        let units: [(threshold: Double, suffix: String)] = [
            (1_000_000_000_000, "T"),
            (1_000_000_000, "B"),
            (1_000_000, "M"),
            (1_000, "K"),
        ]
        for (threshold, suffix) in units where absVal >= threshold {
            let scaled = absVal / threshold
            let formatted = decimal(scaled, maxFraction: maxFraction)
            return "\(sign)\(formatted)\(suffix)"
        }
        return decimal(n, maxFraction: maxFraction)
    }

    /// Formats integer `n` in compact notation (`1.2K`, `3.4M`, `5.6B`).
    public func compact(_ n: Int, maxFraction: Int = 1) -> String {
        compact(Double(n), maxFraction: maxFraction)
    }

    /// Returns the CLDR cardinal plural category for `count` in the current locale.
    public func pluralCategory(for count: Int) -> PluralCategory {
        activeFormats().plural(count)
    }

    /// Returns the CLDR cardinal plural category for unsigned `count` in the current locale.
    public func pluralCategory(for count: UInt64) -> PluralCategory {
        activeFormats().plural(count)
    }

    /// Strongly-typed message lookup using a generated `I18nKey`.
    public func text(_ key: I18nKey) -> String {
        if catalog != nil {
            return textIn(currentIndex, key)
        }
        return t(key.rawValue)
    }

    /// Looks up a typed `I18nKey` in an explicit locale index, falling back to the source locale (0).
    public func textIn(_ locale: Int, _ key: I18nKey) -> String {
        if let catalog {
            let keyIdx = key.index >= 0 ? key.index : (Catalog.find(catalog.keys, name: key.rawValue) ?? -1)
            if keyIdx >= 0, let msg = blobGet(catalog: catalog, locale: locale, keyIndex: keyIdx) {
                return msg
            }
            if keyIdx >= 0 && keyIdx < catalog.keys.count {
                return catalog.keys[keyIdx]
            }
            return key.rawValue
        }
        let all = locales
        let requested = all.indices.contains(locale) ? all[locale] : all.first ?? fallbackLocale
        for cat in dictionaryChain(from: requested) {
            if case .single(let tmpl)? = cat.entries[key.rawValue] { return tmpl.render([:]) }
        }
        return key.rawValue
    }

    /// Strongly-typed template formatting using a generated `I18nKey`.
    public func format(_ key: I18nKey, args: [String: String] = [:]) -> String {
        if catalog != nil {
            return Template(text(key)).render(args)
        }
        return t(key.rawValue, args: args)
    }

    /// Returns the raw template string of plural base `key` for `count`'s CLDR category in the current locale.
    public func pluralRaw(_ key: I18nPluralKey, count: Int) -> String {
        let current = localeCell.read()
        return pluralForm(key, category: PluralCategory.select(count: count, locale: current.locale), current: current)
    }

    public func pluralI64(_ key: I18nPluralKey, count: Int64) -> String {
        let current = localeCell.read()
        return pluralForm(key, category: CardinalOperands(count.magnitude).category(current.locale), current: current)
    }

    public func pluralDecimal(_ key: I18nPluralKey, count: FixedDecimal) -> String {
        let current = localeCell.read()
        return pluralForm(key, category: CardinalOperands(count).category(current.locale), current: current)
    }

    public func pluralCategoryI64(_ count: Int64) -> PluralCategory {
        activeFormats().pluralI64(count)
    }

    public func pluralCategoryDecimal(_ count: FixedDecimal) -> PluralCategory {
        activeFormats().pluralDecimal(count)
    }

    public func pluralCategory(for count: FixedDecimal) -> PluralCategory {
        pluralCategoryDecimal(count)
    }

    public func formatDecimal(_ value: FixedDecimal) -> String {
        activeFormats().formatDecimal(value)
    }

    /// Try the requested form and then "other" before moving to the next locale.
    public func pluralForm(_ key: I18nPluralKey, category: PluralCategory) -> String {
        pluralForm(key, category: category, current: localeCell.read())
    }

    /// Category and template always use the same snapshot, including while
    /// a controller switches a shared catalog on another thread.
    private func pluralForm(
        _ key: I18nPluralKey, category: PluralCategory, current: LocaleSnapshot
    ) -> String {
        if let catalog {
            let forms = catalog.pluralForms(for: key)
            let catIndex: (PluralCategory) -> Int = { cat in
                switch cat {
                case .zero: return 0
                case .one: return 1
                case .two: return 2
                case .few: return 3
                case .many: return 4
                case .other: return 5
                }
            }
            let requested = forms[catIndex(category)]
            let other = forms[catIndex(.other)]
            for i in catalog.fallbackChain(current.index) where catalog.messages.indices.contains(i) {
                let messages = catalog.messages[i]
                if let requested, let value = messages.get(requested) { return value }
                if let other, let value = messages.get(other) { return value }
            }
            return catalog.pluralName(for: key)
        }
        return pickPluralTemplate(key.rawValue, category: category, in: current.locale)?.source ?? key.rawValue
    }

    public func pluralFormat(_ key: I18nPluralKey, count: Int, args: [String: String] = [:]) -> String {
        pluralFormatI64(key, count: Int64(count), args: args)
    }

    public func pluralFormatI64(_ key: I18nPluralKey, count: Int64, args: [String: String] = [:]) -> String {
        renderPlural(key, operands: CardinalOperands(count.magnitude), count: String(count), args: args)
    }

    public func pluralFormatDecimal(
        _ key: I18nPluralKey, count: FixedDecimal, args: [String: String] = [:]
    ) -> String {
        renderPlural(key, operands: CardinalOperands(count), count: count.description, args: args)
    }

    private func renderPlural(
        _ key: I18nPluralKey, operands: CardinalOperands, count: String, args: [String: String]
    ) -> String {
        let current = localeCell.read()
        let category = operands.category(current.locale)
        let fallback = ("count", count)
        if catalog != nil {
            return Template(pluralForm(key, category: category, current: current)).render(args, fallback: fallback)
        }
        if let template = pickPluralTemplate(key.rawValue, category: category, in: current.locale) {
            return template.render(args, fallback: fallback)
        }
        for cat in dictionaryChain(from: current.locale) {
            if case .single(let template)? = cat.entries[key.rawValue] { return template.render(args, fallback: fallback) }
        }
        return key.rawValue
    }

    public func plural(_ key: I18nPluralKey, count: FixedDecimal, args: [String: String] = [:]) -> String {
        pluralFormatDecimal(key, count: count, args: args)
    }

    /// Strongly-typed plural formatting using a generated `I18nPluralKey`.
    public func plural(_ key: I18nPluralKey, count: Int, args: [String: String] = [:]) -> String {
        pluralFormat(key, count: count, args: args)
    }

    /// Looks up and formats `key` with optional named `args`.
    public func t(_ key: String, args: [String: String] = [:]) -> String {
        if let catalog {
            if let idx = Catalog.find(catalog.keys, name: key),
               let msg = blobGet(catalog: catalog, locale: currentIndex, keyIndex: idx) {
                return Template(msg).render(args)
            }
            return key
        }
        if let entry = lookup(key) {
            switch entry {
            case .single(let tmpl):
                return tmpl.render(args)
            case .plural(let forms):
                let tmpl = forms[.other] ?? forms.values.first
                return tmpl?.render(args) ?? key
            }
        }
        return key
    }

    /// Looks up and formats a pluralized message for `count`, automatically injecting `{{count}}`.
    public func plural(_ key: String, count: Int, args: [String: String] = [:]) -> String {
        pluralFormat(I18nPluralKey(key), count: count, args: args)
    }

    public func plural(_ key: String, count: FixedDecimal, args: [String: String] = [:]) -> String {
        pluralFormatDecimal(I18nPluralKey(key), count: count, args: args)
    }

    private func blobGet(catalog: Catalog, locale: Int, keyIndex: Int) -> String? {
        for index in catalog.fallbackChain(locale) where catalog.messages.indices.contains(index) {
            if let value = catalog.messages[index].get(keyIndex) { return value }
        }
        return nil
    }

    private func dictionaryChain(from locale: LocaleInfo) -> [Catalog] {
        let candidates = LocaleFallback.tags(locale.tag) + LocaleFallback.tags(fallbackLocale.tag)
        var result: [Catalog] = []
        for tag in candidates {
            if let match = catalogTags[tag],
               let cat = catalogs[match], !result.contains(where: { $0.locale.tag == match }) {
                result.append(cat)
            }
        }
        return result
    }

    private func pickPluralTemplate(_ key: String, category: PluralCategory, in locale: LocaleInfo) -> Template? {
        for cat in dictionaryChain(from: locale) {
            guard case .plural(let forms)? = cat.entries[key] else { continue }
            if let template = forms[category] ?? forms[.other] { return template }
        }
        return nil
    }

    private func lookup(_ key: String) -> CatalogEntry? {
        lookupWithLocale(key)?.1
    }

    private func lookupWithLocale(_ key: String) -> (LocaleInfo, CatalogEntry)? {
        for cat in dictionaryChain(from: currentLocale) {
            if let entry = cat.entries[key] { return (cat.locale, entry) }
        }
        return nil
    }
}

/// Strongly-typed message key (generated by `I18nCodegen` or constructed directly).
public struct I18nKey: Sendable, Hashable, Codable, RawRepresentable {
    public let rawValue: String
    public let index: Int

    public init(rawValue: String) {
        self.rawValue = rawValue
        self.index = -1
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
        self.index = -1
    }

    public init(rawValue: String, index: Int) {
        self.rawValue = rawValue
        self.index = index
    }

    public init(index: Int) {
        self.rawValue = ""
        self.index = index
    }

    /// Resolves `name` in sorted `keys`, trapping if missing.
    public static func named(_ keys: [String], _ name: String) -> I18nKey {
        guard let idx = Catalog.find(keys, name: name) else {
            preconditionFailure("unknown i18n key: \(name)")
        }
        return I18nKey(rawValue: name, index: idx)
    }

    public static func == (lhs: I18nKey, rhs: I18nKey) -> Bool {
        lhs.rawValue == rhs.rawValue
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Strongly-typed plural base key (generated by `I18nCodegen` or constructed directly).
public struct I18nPluralKey: Sendable, Hashable, Codable, RawRepresentable {
    public let rawValue: String
    public let index: Int

    public init(rawValue: String) {
        self.rawValue = rawValue
        self.index = -1
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
        self.index = -1
    }

    public init(rawValue: String, index: Int) {
        self.rawValue = rawValue
        self.index = index
    }

    public init(index: Int) {
        self.rawValue = ""
        self.index = index
    }

    /// Resolves `name` in sorted `plurals`, trapping if missing.
    public static func named(_ plurals: [String], _ name: String) -> I18nPluralKey {
        guard let idx = Catalog.find(plurals, name: name) else {
            preconditionFailure("unknown i18n plural key: \(name)")
        }
        return I18nPluralKey(rawValue: name, index: idx)
    }

    public static func == (lhs: I18nPluralKey, rhs: I18nPluralKey) -> Bool {
        lhs.rawValue == rhs.rawValue
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public typealias Key = I18nKey
public typealias PluralKey = I18nPluralKey
