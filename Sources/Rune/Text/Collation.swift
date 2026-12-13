import Foundation
#if os(macOS) || os(iOS)
import CoreFoundation
#elseif os(WASI) && RUNE_BROWSER_TEXT
import CRuneDesktopText
#elseif os(Windows)
import WinSDK
#endif

/// Natural name ordering in Rune's selected interface language (`text::compare_names`).
public enum RuneCollation: Sendable {
    private final class CachedOrder {
        var tag: String?
        var compare: ((String, String) -> ComparisonResult)?
    }
    public static func compareNames(
        _ a: String,
        _ b: String,
        languageTag: String? = nil
    ) -> ComparisonResult {
        let tag = languageTag ?? TextLanguageRegistry.currentLanguageTag()
        let cached = runeExecutionLocal(forKey: "rune.text.collation", create: CachedOrder.init)
        if let compare = cached.compare, tag == cached.tag { return compare(a, b) }
        let compare = nameOrder(languageTag: tag)
        cached.tag = tag
        cached.compare = compare
        return compare(a, b)
    }

    /// Captures the locale and working storage once for a synchronous sort.
    package static func nameOrder(languageTag: String?) -> (String, String) -> ComparisonResult {
        #if os(macOS) || os(iOS)
        let locale = languageTag.flatMap {
            CFLocaleCreate(nil, CFLocaleCreateCanonicalLocaleIdentifierFromString(nil, $0 as CFString))
        }
        let flags: CFStringCompareFlags = [.compareCaseInsensitive, .compareNumerically, .compareLocalized, .compareWidthInsensitive]
        return { a, b in
            let x = a as CFString
            let result = CFStringCompareWithOptionsAndLocale(x, b as CFString, CFRange(location: 0, length: CFStringGetLength(x)), flags, locale)
            switch result {
            case .compareLessThan: return .orderedAscending
            case .compareGreaterThan: return .orderedDescending
            default: return total(.orderedSame, a, b)
            }
        }
        #elseif os(Windows)
        let buffers = WindowsBuffers(languageTag: languageTag)
        return { a, b in total(buffers.compare(a, b), a, b) }
        #elseif os(Linux) && canImport(Glibc)
        let compare = UnixNameOrder.order(languageTag)
        return { a, b in total(compare(a, b), a, b) }
        #elseif os(WASI) && RUNE_BROWSER_TEXT
        let tag = languageTag ?? ""
        let lang = LatinCollation.Language(languageTag)
        return { a, b in
            let compared = a.withCString { lhs in
                b.withCString { rhs in
                    tag.withCString { locale in
                        rune_browser_compare_names(lhs, a.utf8.count, rhs, b.utf8.count, locale, tag.utf8.count)
                    }
                }
            }
            switch compared {
            case -1: return .orderedAscending
            case 1: return .orderedDescending
            case 0: return compareBytes(a.utf8, b.utf8)
            default: return total(LatinCollation.compare(a, b, language: lang), a, b)
            }
        }
        #else
        let lang = LatinCollation.Language(languageTag)
        return { a, b in total(LatinCollation.compare(a, b, language: lang), a, b) }
        #endif
    }

    private static func total(_ result: ComparisonResult, _ a: String, _ b: String) -> ComparisonResult {
        guard result == .orderedSame else { return result }
        return compareBytes(a.utf8, b.utf8)
    }

    private static func compareBytes(_ a: String.UTF8View, _ b: String.UTF8View) -> ComparisonResult {
        if a.elementsEqual(b) { return .orderedSame }
        return a.lexicographicallyPrecedes(b) ? .orderedAscending : .orderedDescending
    }

    #if os(Windows)
    private final class WindowsBuffers {
        let locale: [UInt16]?
        let fallback: LatinCollation.Language
        var left: [UInt16] = []
        var right: [UInt16] = []

        init(languageTag: String?) {
            locale = languageTag?.utf8.contains(0) == true ? nil : languageTag.map { Array($0.utf16) + [0] }
            fallback = LatinCollation.Language(languageTag)
        }

        func compare(_ a: String, _ b: String) -> ComparisonResult {
            left.removeAll(keepingCapacity: true)
            right.removeAll(keepingCapacity: true)
            left.append(contentsOf: a.utf16)
            right.append(contentsOf: b.utf16)
            guard let xCount = Int32(exactly: left.count), let yCount = Int32(exactly: right.count) else {
                return LatinCollation.compare(a, b, language: fallback)
            }
            // Keep nonnull storage for empty inputs. Explicit counts preserve embedded NULs.
            left.append(0)
            right.append(0)
            let flags = DWORD(LINGUISTIC_IGNORECASE | NORM_LINGUISTIC_CASING | SORT_DIGITSASNUMBERS)
            func compareIn(_ name: UnsafePointer<UInt16>?) -> Int32 {
                left.withUnsafeBufferPointer { x in
                    right.withUnsafeBufferPointer { y in
                        CompareStringEx(name, flags, x.baseAddress!, xCount, y.baseAddress!, yCount, nil, nil, 0)
                    }
                }
            }
            let result = locale.map { $0.withUnsafeBufferPointer { compareIn($0.baseAddress) } } ?? compareIn(nil)
            switch result {
            case CSTR_LESS_THAN: return .orderedAscending
            case CSTR_EQUAL: return .orderedSame
            case CSTR_GREATER_THAN: return .orderedDescending
            default: return LatinCollation.compare(a, b, language: fallback)
            }
        }
    }
    #endif

    /// Natural collation without the final byte tiebreak. Case, Latin
    /// canonical equivalents and leading zeroes in a digit run compare equal.
    public static func compareNamesNatural(_ a: String, _ b: String) -> ComparisonResult {
        LatinCollation.compare(a, b, language: .root)
    }

    public static func compareNamesNatural(
        _ a: String, _ b: String, languageTag: String?
    ) -> ComparisonResult {
        LatinCollation.compare(a, b, language: .init(languageTag))
    }
}

/// Sort names in the current interface language. Ties use the original
/// UTF-8 sequence to keep separate files in deterministic order.
public func compareNames(_ a: String, _ b: String) -> ComparisonResult {
    RuneCollation.compareNames(a, b)
}
