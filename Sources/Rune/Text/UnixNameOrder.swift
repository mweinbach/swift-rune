#if os(Linux) && canImport(Glibc)
import Foundation
import Glibc

/// The host supplies Unicode collation data. Resolve ICU once without
/// pinning the ABI to any particular distribution or versioned soname.
private struct ICUCollation {
    typealias Open = @convention(c) (UnsafePointer<CChar>?, UnsafeMutablePointer<Int32>) -> OpaquePointer?
    typealias Close = @convention(c) (OpaquePointer) -> Void
    typealias SetAttribute = @convention(c) (OpaquePointer, Int32, Int32, UnsafeMutablePointer<Int32>) -> Void
    typealias Compare = @convention(c) (
        OpaquePointer, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, Int32, UnsafeMutablePointer<Int32>
    ) -> Int32

    let open: Open
    let close: Close
    let set: SetAttribute
    let compare: Compare

    static let shared: Self? = {
        for major in (58...85).reversed() {
            if let api = load("libicui18n.so.\(major)", suffix: "_\(major)") { return api }
        }
        return load("libicui18n.so", suffix: "")
    }()

    private static func load(_ name: String, suffix: String) -> Self? {
        guard let handle = dlopen(name, RTLD_NOW | RTLD_LOCAL) else { return nil }
        guard let open = dlsym(handle, "ucol_open" + suffix),
              let close = dlsym(handle, "ucol_close" + suffix),
              let set = dlsym(handle, "ucol_setAttribute" + suffix),
              let cmp = dlsym(handle, "ucol_strcollUTF8" + suffix) else {
            dlclose(handle)
            return nil
        }
        // The successful handle remains open for the process lifetime.
        return Self(open: unsafeBitCast(open, to: Open.self),
                    close: unsafeBitCast(close, to: Close.self),
                    set: unsafeBitCast(set, to: SetAttribute.self),
                    compare: unsafeBitCast(cmp, to: Compare.self))
    }
}

private final class ICUNameOrder {
    private let raw: OpaquePointer
    private let api: ICUCollation

    init?(_ id: String?) {
        guard let api = ICUCollation.shared else { return nil }
        var status: Int32 = 0
        let handle: OpaquePointer?
        if let id { handle = id.withCString { api.open($0, &status) } }
        else { handle = api.open(nil, &status) }
        guard let handle else { return nil }
        guard status <= 0 else { api.close(handle); return nil }
        self.raw = handle
        self.api = api
        // Stable UColAttribute constants. UCOL_SECONDARY ignores case
        // and keeps accent differences, UCOL_NUMERIC_COLLATION sorts runs.
        status = 0
        api.set(handle, 5, 1, &status)
        api.set(handle, 7, 17, &status)
        guard status <= 0, compare("a", "Z") == .orderedAscending,
              compare("é", "z") == .orderedAscending else { return nil }
    }

    deinit { api.close(raw) }

    func compare(_ a: String, _ b: String) -> ComparisonResult? {
        guard let n = Int32(exactly: a.utf8.count), let m = Int32(exactly: b.utf8.count) else { return nil }
        var status: Int32 = 0
        let order = a.withCString { x in
            b.withCString { y in api.compare(raw, x, n, y, m, &status) }
        }
        guard status <= 0 else { return nil }
        return order < 0 ? .orderedAscending : order > 0 ? .orderedDescending : .orderedSame
    }
}

/// A private locale_t never affects the process-wide locale. Keep the two
/// lowercase buffers with their thread-local comparator for the whole sort.
private final class POSIXNameOrder {
    private let raw: locale_t
    private let turkish: Bool
    private var lhs: [CChar] = []
    private var rhs: [CChar] = []

    init?(id: String, turkish: Bool) {
        guard let loc = newlocale(1 << LC_COLLATE, id, nil) else { return nil }
        self.raw = loc
        self.turkish = turkish
        guard strcoll_l("a", "Z", loc) < 0 && strcoll_l("é", "z", loc) < 0 else { return nil }
    }

    deinit { freelocale(raw) }

    private typealias Scalars = Substring.UnicodeScalarView

    private func chunk(_ s: inout Scalars, digit: Bool) -> Scalars {
        let end = s.firstIndex { ($0 >= "0" && $0 <= "9") != digit } ?? s.endIndex
        defer { s = s[end...] }
        return s[..<end]
    }

    private func compareText(_ a: Scalars, _ b: Scalars) -> ComparisonResult {
        // Keep empty segments around embedded NULs. strcoll_l itself can
        // only compare one NUL-terminated string per call.
        var x = a, y = b
        while true {
            let i = x.firstIndex(of: "\0") ?? x.endIndex
            let j = y.firstIndex(of: "\0") ?? y.endIndex
            UnixNameOrder.lowercase(x[..<i], into: &lhs, turkish: turkish)
            UnixNameOrder.lowercase(y[..<j], into: &rhs, turkish: turkish)
            let r = strcoll_l(lhs, rhs, raw)
            if r != 0 { return r < 0 ? .orderedAscending : .orderedDescending }
            if i == x.endIndex { return j == y.endIndex ? .orderedSame : .orderedAscending }
            if j == y.endIndex { return .orderedDescending }
            x = x[x.index(after: i)...]
            y = y[y.index(after: j)...]
        }
    }

    func compare(_ a: String, _ b: String) -> ComparisonResult {
        var x = a.unicodeScalars[...], y = b.unicodeScalars[...]
        while let head = x.first, let other = y.first {
            let number = head >= "0" && head <= "9"
            if number != (other >= "0" && other <= "9") {
                return number ? .orderedAscending : .orderedDescending
            }
            let a = chunk(&x, digit: number), b = chunk(&y, digit: number)
            let order = number ? LatinCollation.compareDigits(a, b) : compareText(a, b)
            if order != .orderedSame { return order }
        }
        return x.isEmpty ? (y.isEmpty ? .orderedSame : .orderedAscending) : .orderedDescending
    }
}

enum UnixNameOrder {
    private static let defaultRegions = [
        "ar": "EG", "az": "AZ", "bg": "BG", "bs": "BA", "ca": "ES", "cs": "CZ", "da": "DK",
        "de": "DE", "el": "GR", "en": "US", "es": "ES", "et": "EE", "fi": "FI", "fr": "FR",
        "he": "IL", "hi": "IN", "hr": "HR", "hu": "HU", "id": "ID", "is": "IS", "it": "IT",
        "ja": "JP", "ko": "KR", "lt": "LT", "lv": "LV", "nb": "NO", "no": "NO", "nl": "NL",
        "nn": "NO", "pl": "PL", "pt": "PT", "ro": "RO", "ru": "RU", "sk": "SK", "sl": "SI",
        "sr": "RS", "sv": "SE", "th": "TH", "tr": "TR", "uk": "UA", "vi": "VN", "zh": "CN",
    ]

    private static func asciiAlpha(_ c: UInt8) -> Bool { (97...122).contains(c | 32) }

    static func icuIdentifier(_ tag: String) -> String? {
        guard !tag.isEmpty, tag.utf8.allSatisfy({
            asciiAlpha($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        return tag.replacingOccurrences(of: "-", with: "_")
    }

    static func posixLanguage(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = String(trimmed.prefix { $0 != "." && $0 != "@" })
        guard base.uppercased() != "C", base.uppercased() != "POSIX", icuIdentifier(base) != nil else { return nil }
        return base.replacingOccurrences(of: "_", with: "-")
    }

    static func candidates(for tag: String) -> [String] {
        let parts = tag.split { $0 == "-" || $0 == "_" }
        guard let first = parts.first, first.utf8.allSatisfy(asciiAlpha) else { return [] }
        let region = parts.dropFirst().first { $0.utf8.count == 2 && $0.utf8.allSatisfy(asciiAlpha) }?.uppercased()
        let lang = first.lowercased()
        var result: [String] = []
        for country in [region, defaultRegions[lang], ""] {
            guard let country else { continue }
            let prefix = country.isEmpty ? lang : "\(lang)_\(country)"
            for suffix in [".UTF-8", ".utf8"] where !result.contains(prefix + suffix) {
                result.append(prefix + suffix)
            }
        }
        return result
    }

    static func lowercase(_ input: Substring.UnicodeScalarView, into out: inout [CChar], turkish: Bool) {
        out.removeAll(keepingCapacity: true)
        var text = input
        while let c = text.first {
            text = text.dropFirst()
            if turkish && (c == "I" || c == "İ") {
                if c == "I" && text.first != "\u{0307}" {
                    out.append(CChar(bitPattern: 0xC4))
                    out.append(CChar(bitPattern: 0xB1))
                } else {
                    if c == "I" { text = text.dropFirst() }
                    out.append(105)
                }
            } else if c.isASCII {
                let v = UInt8(c.value)
                out.append(CChar((65...90).contains(v) ? v + 32 : v))
            } else {
                for byte in c.properties.lowercaseMapping.utf8 { out.append(CChar(bitPattern: byte)) }
            }
        }
        out.append(0)
    }

    static func order(_ tag: String?) -> (String, String) -> ComparisonResult {
        let lang = LatinCollation.Language(tag)
        let icu: ICUNameOrder?
        if let tag { icu = icuIdentifier(tag).flatMap { ICUNameOrder($0) } }
        else { icu = ICUNameOrder(nil) ?? ICUNameOrder("") }
        if let icu {
            return { a, b in icu.compare(a, b) ?? LatinCollation.compare(a, b, language: lang) }
        }
        let envTag = tag ?? ["LC_ALL", "LC_COLLATE", "LANG"].lazy.compactMap { (key: String) -> String? in
            getenv(key).flatMap { posixLanguage(String(cString: $0)) }
        }.first
        let turkish = LatinCollation.Language(envTag) == .turkish
        for id in tag.map(candidates(for:)) ?? [""] {
            if let order = POSIXNameOrder(id: id, turkish: turkish) { return order.compare }
        }
        return { LatinCollation.compare($0, $1, language: lang) }
    }
}
#endif
