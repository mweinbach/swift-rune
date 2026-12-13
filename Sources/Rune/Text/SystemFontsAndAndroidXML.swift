// Port of upstream `crates/rune-text/src/fonts/system_fonts/`:
// - `switch.rs`: `RUNE_SYSTEM_FONTS=off` / `setSystemFonts(_:)` / `systemFontsEnabled()` (#2425 / 022d773c1)
// - `installed.rs`: `InstalledFamily` & `installedFamilies()` (#1977 / 4d8df909f)
// - `android.rs` + `android/xml.rs`: pure-Swift Android `font_fallback.xml` / `fonts.xml` parser (ebcdb4612)
// - `warm.rs` + `worker.rs`: `WarmSlot<T>`, `OnDemandFontWorker<T>`, `prewarmSystemFonts()` (#2660 / #2679 / cdc8a1325)
// - `core_text.rs`, `fontconfig.rs`, `synthetic_bold.rs`: `.LastResort` skip (#1508), Linux symbol fallbacks, per-line synthetic bold cache (#1621)

import Foundation
#if canImport(CoreText)
import CoreText
#endif

// MARK: - 1. System Fonts Switch (`fonts/system_fonts/switch.rs`)

public enum SystemFontsSwitch: Sendable {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        // 0 = undecided, 1 = on, 2 = off
        var value: UInt8 = 0
    }

    private static let state = State()

    /// Whether a `RUNE_SYSTEM_FONTS` env value disables system font loading.
    public static func isDisabledEnvValue(_ value: String?) -> Bool {
        guard let value else { return false }
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "off", "0", "false", "no":
            return true
        default:
            return false
        }
    }

    /// Turns system font lookup on or off for the whole process (`rune_text::set_system_fonts`).
    public static func setEnabled(_ enabled: Bool) {
        state.lock.withLock {
            state.value = enabled ? 1 : 2
        }
    }

    /// Whether system fonts may load (`rune_text::system_fonts_enabled`).
    public static func isEnabled() -> Bool {
        state.lock.withLock {
            if state.value == 1 { return true }
            if state.value == 2 { return false }
            let enabled = !isDisabledEnvValue(ProcessInfo.processInfo.environment["RUNE_SYSTEM_FONTS"])
            state.value = enabled ? 1 : 2
            return enabled
        }
    }
}

/// Top-level convenience mirror of `rune_text::set_system_fonts` (`switch.rs`).
public func setSystemFonts(_ enabled: Bool) {
    SystemFontsSwitch.setEnabled(enabled)
}

/// Top-level convenience mirror of `rune_text::system_fonts_enabled` (`switch.rs`).
public func systemFontsEnabled() -> Bool {
    SystemFontsSwitch.isEnabled()
}

// MARK: - 2. Installed System Font Families (`fonts/system_fonts/installed.rs`)

/// A public font family installed on the current system (`rune_text::InstalledFamily`).
public struct InstalledFamily: Sendable, Equatable, Hashable {
    public let name: String
    public let monospace: Bool
    public let weights: [UInt16]

    public init(name: String, monospace: Bool, weights: [UInt16]) {
        self.name = name
        self.monospace = monospace
        self.weights = weights
    }
}

public enum InstalledFontsRegistry: Sendable {
    public struct RawFamily: Sendable {
        public var name: String
        public var monospace: Bool
        public var weights: [UInt16]

        public init(name: String, monospace: Bool, weights: [UInt16]) {
            self.name = name
            self.monospace = monospace
            self.weights = weights
        }
    }

    /// Clamps an OpenType/CSS numeric weight into `100...900`, defaulting non-finite values to `400`.
    public static func clampWeight(_ weight: Float) -> UInt16 {
        guard weight.isFinite else { return 400 }
        return UInt16(min(max(weight.rounded(), 100.0), 900.0))
    }

    /// Appends every hundred-step weight (`100...900`) covered by variable `wght` axis range `[minW, maxW]`.
    public static func pushWeightRange(into weights: inout [UInt16], min minW: Float, max maxW: Float) {
        guard minW.isFinite, maxW.isFinite, maxW > minW else { return }
        var step: UInt16 = 100
        while step <= 900 {
            let w = Float(step)
            if w >= minW && w <= maxW {
                weights.append(step)
            }
            step += 100
        }
    }

    /// Maps CoreText normalized `kCTFontWeightTrait` (`-1.0...1.0`) to nearest CSS weight (`100...900`).
    public static func appleWeightTraitToCSS(_ traitWeight: Double) -> UInt16 {
        guard traitWeight.isFinite else { return 400 }
        let stops: [(Double, UInt16)] = [
            (-0.80, 100),
            (-0.60, 200),
            (-0.40, 300),
            (0.00, 400),
            (0.23, 500),
            (0.30, 600),
            (0.40, 700),
            (0.56, 800),
            (0.62, 900),
        ]
        var bestWeight: UInt16 = 400
        var bestDist = Double.infinity
        for (stop, css) in stops {
            let d = abs(traitWeight - stop)
            if d < bestDist {
                bestDist = d
                bestWeight = css
            }
        }
        return bestWeight
    }

    /// Filters hidden (`.`-prefixed) and blank names, merges case-insensitive duplicates, clamps and
    /// deduplicates weights, and sorts case-insensitively with lexicographic tie-breaking (`installed::finalize`).
    public static func finalize(_ raw: [RawFamily]) -> [InstalledFamily] {
        var merged: [String: (name: String, monospace: Bool, weights: [UInt16])] = [:]
        for item in raw {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.hasPrefix(".") else { continue }
            let key = name.lowercased()
            if var existing = merged[key] {
                existing.monospace = existing.monospace || item.monospace
                existing.weights.append(contentsOf: item.weights)
                merged[key] = existing
            } else {
                merged[key] = (name, item.monospace, item.weights)
            }
        }

        var out: [InstalledFamily] = []
        out.reserveCapacity(merged.count)
        for (_, entry) in merged {
            var weights = entry.weights.map { UInt16(min(max(Int($0), 100), 900)) }
            if weights.isEmpty { weights = [400] }
            weights = Array(Set(weights)).sorted()
            out.append(InstalledFamily(name: entry.name, monospace: entry.monospace, weights: weights))
        }
        out.sort { a, b in
            let la = a.name.lowercased()
            let lb = b.name.lowercased()
            if la != lb { return la < lb }
            return a.name < b.name
        }
        return out
    }

    private static let cachedFamilies: [InstalledFamily] = {
        guard systemFontsEnabled() else { return [] }
        let families = finalize(collectPlatformFamilies())
        let names = Set(families.lazy.filter(\.monospace).map { $0.name.lowercased() })
        var bytes = TextMemory.arrayBytes(families) + names.capacity * MemoryLayout<String>.stride
        for family in families {
            bytes += TextMemory.stringBytes(family.name) + TextMemory.arrayBytes(family.weights)
        }
        for name in names { bytes += TextMemory.stringBytes(name) }
        fixedPitch.lock.withLock {
            fixedPitch.names = names
            fixedPitch.lease.set(Int64(bytes))
        }
        return families
    }()

    /// Every public font family installed on the current system, lazily queried once per process.
    public static func installedFamilies() -> [InstalledFamily] {
        guard systemFontsEnabled() else { return [] }
        return cachedFamilies
    }

    private final class PitchLookup: @unchecked Sendable {
        let lock = NSLock()
        let lease = TextMemory.fonts.track(0)
        var names = Set<String>()
    }
    private static let fixedPitch = PitchLookup()

    internal static func isMonospace(_ name: String) -> Bool {
        // Never wait for an entire collection scan on the shaping thread.
        fixedPitch.lock.withLock { fixedPitch.names.contains(name.lowercased()) }
    }

    private static func collectPlatformFamilies() -> [RawFamily] {
        #if canImport(CoreText)
        let cfNames = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        var raw: [RawFamily] = []
        raw.reserveCapacity(cfNames.count)
        for name in cfNames {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("."),
                  trimmed.lowercased() != "lastresort" else {
                continue
            }
            let attrs: [CFString: Any] = [kCTFontFamilyNameAttribute: trimmed]
            let desc = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
            let matches = (CTFontDescriptorCreateMatchingFontDescriptors(desc, nil) as? [CTFontDescriptor]) ?? []
            var monospace = false
            var weights: [UInt16] = []
            for m in matches {
                if let traits = CTFontDescriptorCopyAttribute(m, kCTFontTraitsAttribute) as? [CFString: Any] {
                    if let symbolic = traits[kCTFontSymbolicTrait] as? UInt32,
                       (symbolic & CTFontSymbolicTraits.traitMonoSpace.rawValue) != 0 {
                        monospace = true
                    }
                    if let w = traits[kCTFontWeightTrait] as? Double {
                        weights.append(appleWeightTraitToCSS(w))
                    }
                }
            }
            raw.append(RawFamily(name: trimmed, monospace: monospace, weights: weights))
        }
        return raw
        #elseif canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
        return InstalledFontDirectory.installed()
        #elseif os(Android)
        return AndroidFontConfig.systemDefault().installedRawFamilies()
        #else
        return []
        #endif
    }
}

/// Top-level convenience mirror of `rune_text::installed_families` (`installed.rs`).
public func installedFamilies() -> [InstalledFamily] {
    InstalledFontsRegistry.installedFamilies()
}

// MARK: - 3. Android XML Font Config (`fonts/system_fonts/android.rs` + `android/xml.rs`)

public enum AndroidFontConfigXML: Sendable {
    public enum FamilyVariant: Int, Sendable, Equatable, Comparable {
        case `default` = 0
        case compact = 1
        case elegant = 2

        public static func < (lhs: FamilyVariant, rhs: FamilyVariant) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public struct LangTag: Sendable, Equatable, Hashable {
        public var lang: String
        public var script: String?
        public var region: String?

        public init(lang: String, script: String? = nil, region: String? = nil) {
            self.lang = lang
            self.script = script
            self.region = region
        }

        public static func parse(_ raw: String) -> LangTag? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let parts = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).filter { !$0.isEmpty }
            guard let first = parts.first else { return nil }
            let lang = String(first).lowercased()
            var script: String? = nil
            var region: String? = nil
            for part in parts.dropFirst() {
                let lower = String(part).lowercased()
                if script == nil && lower.count == 4 && lower.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 }) {
                    script = lower
                } else if region == nil && (
                    (lower.count == 2 && lower.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 })) ||
                    (lower.count == 3 && lower.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }))
                ) {
                    region = lower
                }
            }
            return LangTag(lang: lang, script: script, region: region)
        }

        public var effectiveScript: String? {
            if let script { return script }
            switch lang {
            case "ar", "fa", "ur", "ps": return "arab"
            case "he", "iw", "yi": return "hebr"
            case "hi", "mr", "ne", "sa": return "deva"
            case "bn", "as": return "beng"
            case "ta": return "taml"
            case "te": return "telu"
            case "kn": return "knda"
            case "ml": return "mlym"
            case "gu": return "gujr"
            case "pa": return "guru"
            case "th": return "thai"
            case "lo": return "laoo"
            case "my": return "mymr"
            case "km": return "khmr"
            case "ka": return "geor"
            case "hy": return "armn"
            case "el": return "grek"
            case "ru", "uk", "bg", "sr", "be", "mk": return "cyrl"
            case "ko": return "kore"
            case "ja": return "jpan"
            case "zh":
                if region == "tw" || region == "hk" || region == "mo" { return "hant" }
                return "hans"
            default:
                return nil
            }
        }
    }

    public struct XmlFont: Sendable, Equatable {
        public var path: String
        public var fileName: String
        public var baseStem: String
        public var weight: UInt16
        public var italic: Bool
        public var index: UInt32
        public var fallbackFor: String?
        public var wghtAxisValues: [UInt16]

        public init(
            path: String,
            fileName: String,
            baseStem: String,
            weight: UInt16 = 400,
            italic: Bool = false,
            index: UInt32 = 0,
            fallbackFor: String? = nil,
            wghtAxisValues: [UInt16] = []
        ) {
            self.path = path
            self.fileName = fileName
            self.baseStem = baseStem
            self.weight = weight
            self.italic = italic
            self.index = index
            self.fallbackFor = fallbackFor
            self.wghtAxisValues = wghtAxisValues
        }
    }

    public struct XmlFamily: Sendable, Equatable {
        public var name: String?
        public var langs: [LangTag]
        public var variant: FamilyVariant
        public var fonts: [XmlFont]

        public init(name: String? = nil, langs: [LangTag] = [], variant: FamilyVariant = .default, fonts: [XmlFont] = []) {
            self.name = name
            self.langs = langs
            self.variant = variant
            self.fonts = fonts
        }
    }

    public struct XmlAlias: Sendable, Equatable {
        public var name: String
        public var to: String
        public var weight: UInt16?

        public init(name: String, to: String, weight: UInt16? = nil) {
            self.name = name
            self.to = to
            self.weight = weight
        }
    }

    /// Decodes standard XML entities (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&#N;`, `&#xH;`).
    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        out.reserveCapacity(s.count)
        var idx = s.startIndex
        while idx < s.endIndex {
            guard let amp = s[idx...].firstIndex(of: "&") else {
                out.append(contentsOf: s[idx...])
                break
            }
            out.append(contentsOf: s[idx..<amp])
            let afterAmp = s.index(after: amp)
            if let semi = s[afterAmp...].firstIndex(of: ";") {
                let entity = String(s[afterAmp..<semi])
                let decoded: Character?
                switch entity {
                case "amp": decoded = "&"
                case "lt": decoded = "<"
                case "gt": decoded = ">"
                case "quot": decoded = "\""
                case "apos": decoded = "'"
                default:
                    if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
                       let code = UInt32(entity.dropFirst(2), radix: 16),
                       let scalar = Unicode.Scalar(code) {
                        decoded = Character(scalar)
                    } else if entity.hasPrefix("#"),
                              let code = UInt32(entity.dropFirst(), radix: 10),
                              let scalar = Unicode.Scalar(code) {
                        decoded = Character(scalar)
                    } else {
                        decoded = nil
                    }
                }
                if let ch = decoded {
                    out.append(ch)
                    idx = s.index(after: semi)
                    continue
                }
            }
            out.append("&")
            idx = afterAmp
        }
        return out
    }

    /// Parses Android's `font_fallback.xml` (Android 15+) or `fonts.xml` (Android 5+) `<familyset>`.
    public static func parse(
        xml: String,
        resolvePath: (String) -> String? = { "/system/fonts/\($0)" }
    ) -> (families: [XmlFamily], aliases: [XmlAlias]) {
        var families: [XmlFamily] = []
        var aliases: [XmlAlias] = []

        var curFamily: XmlFamily? = nil
        var curFont: XmlFont? = nil
        var curFontText = ""
        var inFont = false

        var i = xml.startIndex
        while i < xml.endIndex {
            guard let lt = xml[i...].firstIndex(of: "<") else {
                if inFont { curFontText.append(contentsOf: xml[i...]) }
                break
            }
            if inFont {
                curFontText.append(contentsOf: xml[i..<lt])
            }
            i = lt
            let rem = xml[i...]
            if rem.hasPrefix("<!--") {
                if let end = rem.range(of: "-->")?.upperBound { i = end; continue }
                break
            }
            if rem.hasPrefix("<?") {
                if let end = rem.range(of: "?>")?.upperBound { i = end; continue }
                break
            }
            if rem.hasPrefix("<!") {
                if let gt = rem.firstIndex(of: ">") { i = xml.index(after: gt); continue }
                break
            }
            guard let gt = rem.firstIndex(of: ">") else { break }
            let rawTag = String(xml[xml.index(after: i)..<gt]).trimmingCharacters(in: .whitespacesAndNewlines)
            i = xml.index(after: gt)
            guard !rawTag.isEmpty else { continue }

            if rawTag.hasPrefix("/") {
                let endName = rawTag.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if endName == "font", var font = curFont {
                    let fileName = decodeEntities(curFontText).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !fileName.isEmpty, let resolved = resolvePath(fileName) {
                        font.fileName = fileName
                        font.path = resolved
                        font.baseStem = baseStem(of: fileName)
                        curFamily?.fonts.append(font)
                    }
                    curFont = nil
                    curFontText = ""
                    inFont = false
                } else if endName == "family", let fam = curFamily {
                    if !fam.fonts.isEmpty {
                        families.append(fam)
                    }
                    curFamily = nil
                }
                continue
            }

            let selfClosing = rawTag.hasSuffix("/")
            let cleanedTag = selfClosing ? String(rawTag.dropLast()) : rawTag
            let name = cleanedTag.split(whereSeparator: { $0.isWhitespace }).first.map { String($0).lowercased() } ?? ""
            let attrs = parseTagAttrs(cleanedTag)

            switch name {
            case "family":
                let famName = attrs["name"].flatMap { $0.isEmpty ? nil : $0 }
                let langRaw = attrs["lang"] ?? ""
                let langs = langRaw
                    .split(whereSeparator: { $0 == "," || $0 == " " })
                    .compactMap { LangTag.parse(String($0)) }
                let variant: FamilyVariant
                switch attrs["variant"]?.lowercased() {
                case "compact": variant = .compact
                case "elegant": variant = .elegant
                default: variant = .default
                }
                if !selfClosing {
                    curFamily = XmlFamily(name: famName, langs: langs, variant: variant, fonts: [])
                }

            case "font":
                let weight = attrs["weight"].flatMap { UInt16($0) } ?? 400
                let italic = attrs["style"]?.lowercased() == "italic"
                let index = attrs["index"].flatMap { UInt32($0) } ?? 0
                let fallbackFor = attrs["fallbackFor"].flatMap { $0.isEmpty ? nil : $0 }
                if selfClosing {
                    // Android 15 `font_fallback.xml` may carry `file="..."` on self-closing tags.
                    if let fileName = attrs["file"], !fileName.isEmpty, let resolved = resolvePath(fileName) {
                        let f = XmlFont(
                            path: resolved,
                            fileName: fileName,
                            baseStem: baseStem(of: fileName),
                            weight: weight,
                            italic: italic,
                            index: index,
                            fallbackFor: fallbackFor
                        )
                        curFamily?.fonts.append(f)
                    }
                } else {
                    curFont = XmlFont(
                        path: "",
                        fileName: "",
                        baseStem: "",
                        weight: weight,
                        italic: italic,
                        index: index,
                        fallbackFor: fallbackFor
                    )
                    curFontText = ""
                    inFont = true
                }

            case "axis":
                if inFont, attrs["tag"] == "wght",
                   let val = attrs["stylevalue"].flatMap({ Float($0) }) {
                    let clamped = InstalledFontsRegistry.clampWeight(val)
                    curFont?.wghtAxisValues.append(clamped)
                }

            case "alias":
                if let aliasName = attrs["name"], !aliasName.isEmpty,
                   let to = attrs["to"], !to.isEmpty {
                    let weight = attrs["weight"].flatMap { UInt16($0) }
                    aliases.append(XmlAlias(name: aliasName, to: to, weight: weight))
                }

            default:
                break
            }
        }

        return (families, aliases)
    }

    private static func baseStem(of fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        if let dash = base.firstIndex(of: "-") {
            return String(base[..<dash])
        }
        return base
    }

    private static func parseTagAttrs(_ tag: String) -> [String: String] {
        var attrs: [String: String] = [:]
        guard let firstSpace = tag.firstIndex(where: { $0.isWhitespace }) else { return attrs }
        var cur = firstSpace
        while cur < tag.endIndex {
            while cur < tag.endIndex && tag[cur].isWhitespace { cur = tag.index(after: cur) }
            guard cur < tag.endIndex else { break }
            let nameStart = cur
            while cur < tag.endIndex && !tag[cur].isWhitespace && tag[cur] != "=" { cur = tag.index(after: cur) }
            let name = String(tag[nameStart..<cur])
            while cur < tag.endIndex && tag[cur].isWhitespace { cur = tag.index(after: cur) }
            guard cur < tag.endIndex, tag[cur] == "=" else { break }
            cur = tag.index(after: cur)
            while cur < tag.endIndex && tag[cur].isWhitespace { cur = tag.index(after: cur) }
            guard cur < tag.endIndex, tag[cur] == "\"" || tag[cur] == "'" else { break }
            let q = tag[cur]
            cur = tag.index(after: cur)
            let valStart = cur
            while cur < tag.endIndex && tag[cur] != q { cur = tag.index(after: cur) }
            guard cur < tag.endIndex else { break }
            attrs[name] = decodeEntities(String(tag[valStart..<cur]))
            cur = tag.index(after: cur)
        }
        return attrs
    }
}

/// Parsed Android font configuration with named family lookup, alias resolution, and language fallback.
public struct AndroidFontConfig: Sendable {
    public static let systemConfigPaths = ["/system/etc/font_fallback.xml", "/system/etc/fonts.xml"]
    public static let systemFontDirs = ["/system/fonts", "/product/fonts", "/system_ext/fonts"]
    public static let maxXMLBytes = 4 * 1024 * 1024

    public let families: [AndroidFontConfigXML.XmlFamily]
    public let aliases: [AndroidFontConfigXML.XmlAlias]
    private let namedIndex: [String: [Int]]
    private let aliasIndex: [String: Int]

    public init(families: [AndroidFontConfigXML.XmlFamily], aliases: [AndroidFontConfigXML.XmlAlias]) {
        self.families = families
        self.aliases = aliases
        var nIdx: [String: [Int]] = [:]
        for (i, fam) in families.enumerated() {
            if let name = fam.name {
                nIdx[name.lowercased(), default: []].append(i)
            }
        }
        var aIdx: [String: Int] = [:]
        for (i, al) in aliases.enumerated() {
            let key = al.name.lowercased()
            if aIdx[key] == nil { aIdx[key] = i }
        }
        self.namedIndex = nIdx
        self.aliasIndex = aIdx
    }

    public static func parse(
        xml: String,
        resolvePath: (String) -> String? = { "/system/fonts/\($0)" }
    ) -> AndroidFontConfig {
        let parsed = AndroidFontConfigXML.parse(xml: xml, resolvePath: resolvePath)
        return AndroidFontConfig(families: parsed.families, aliases: parsed.aliases)
    }

    public static func load(configPaths: [String] = systemConfigPaths, fontDirs: [String] = systemFontDirs) -> AndroidFontConfig {
        let fm = FileManager.default
        for path in configPaths {
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? Int, size > 0, size <= maxXMLBytes,
                  let xml = try? String(contentsOfFile: path, encoding: .utf8) else {
                continue
            }
            let cfg = parse(xml: xml) { fileName in
                if fileName.hasPrefix("/") {
                    return fm.fileExists(atPath: fileName) ? fileName : nil
                }
                for dir in fontDirs {
                    let candidate = (dir as NSString).appendingPathComponent(fileName)
                    if fm.fileExists(atPath: candidate) { return candidate }
                }
                return nil
            }
            if !cfg.families.isEmpty { return cfg }
        }
        return AndroidFontConfig(families: [], aliases: [])
    }

    public static func systemDefault() -> AndroidFontConfig {
        guard systemFontsEnabled() else { return AndroidFontConfig(families: [], aliases: []) }
        return load()
    }

    /// Resolves a family or alias name (following up to 8 alias hops with cycle protection).
    public func resolveFamily(_ name: String) -> [AndroidFontConfigXML.XmlFont] {
        var current = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var targetWeight: UInt16? = nil
        var seen: Set<String> = []
        for _ in 0..<8 {
            guard seen.insert(current).inserted else { break }
            if let indices = namedIndex[current] {
                let all = indices.flatMap { families[$0].fonts }
                if let w = targetWeight {
                    let filtered = all.filter { $0.weight == w || $0.wghtAxisValues.contains(w) }
                    return filtered.isEmpty ? all : filtered
                }
                return all
            }
            if let ai = aliasIndex[current] {
                let al = aliases[ai]
                if targetWeight == nil { targetWeight = al.weight }
                current = al.to.lowercased()
            } else {
                break
            }
        }
        return []
    }

    /// Returns fallback font file paths matching a BCP-47 language tag (or script).
    public func fallbackPaths(forLanguage tag: String) -> [String] {
        guard let want = AndroidFontConfigXML.LangTag.parse(tag) else { return [] }
        let wantScript = want.effectiveScript
        var ranked: [(score: Int, variant: AndroidFontConfigXML.FamilyVariant, paths: [String])] = []
        for fam in families where !fam.langs.isEmpty {
            var best = 0
            for l in fam.langs {
                if l.lang == want.lang {
                    if want.region != nil && l.region == want.region {
                        best = max(best, 4)
                    } else if wantScript != nil && l.effectiveScript == wantScript {
                        best = max(best, 3)
                    } else {
                        best = max(best, 2)
                    }
                } else if let ws = wantScript, l.effectiveScript == ws {
                    best = max(best, 1)
                }
            }
            if best > 0 {
                ranked.append((best, fam.variant, fam.fonts.map(\.path)))
            }
        }
        ranked.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.variant < b.variant
        }
        var out: [String] = []
        var seen: Set<String> = []
        for r in ranked {
            for p in r.paths where seen.insert(p).inserted {
                out.append(p)
            }
        }
        return out
    }

    /// Converts named Android families into `InstalledFontsRegistry.RawFamily` entries.
    public func installedRawFamilies() -> [InstalledFontsRegistry.RawFamily] {
        var out: [InstalledFontsRegistry.RawFamily] = []
        for fam in families {
            guard let name = fam.name else { continue }
            var weights: [UInt16] = []
            for font in fam.fonts {
                weights.append(font.weight)
                weights.append(contentsOf: font.wghtAxisValues)
            }
            let lower = name.lowercased()
            let mono = lower.contains("mono") || lower.contains("courier") || lower == "monospace"
            out.append(InstalledFontsRegistry.RawFamily(name: name, monospace: mono, weights: weights))
        }
        return out
    }
}

// MARK: - 4. Async System Font Prewarm & On-Demand Worker (`warm.rs`, `worker.rs`, `async_load.rs`)

/// Process-wide lazily initialized `T` with idempotent background prewarming (`warm.rs`, upstream #2660/#2679).
public final class WarmSlot<T: Sendable>: @unchecked Sendable {
    private let access = NSLock()
    private var value: T?
    // Keep scheduling and presence checks independent of the slow loader.
    // While both locks are held, access is always acquired first.
    private let state = NSLock()
    private var started = false
    private var warming = false
    private var deferredEviction = false
    private var present = false

    public init() {}

    public var isInitialized: Bool { state.withLock { present } }

    /// The collection initializer and all mutations share one critical section.
    public func with<R>(create: () -> T, _ body: (inout T) -> R) -> R {
        access.lock()
        defer { access.unlock() }
        if value == nil {
            value = create()
            state.withLock { present = true }
        }
        return body(&value!)
    }

    /// Idle trimming skips active callers. During a prewarm, the worker
    /// assumes responsibility for evicting the value and updating its gauge.
    @discardableResult
    public func evict(_ onEvict: () -> Void = {}) -> Bool {
        let canTry = state.withLock {
            if warming { deferredEviction = true; return false }
            return present
        }
        guard canTry, access.try() else { return false }
        defer { access.unlock() }
        let drop = state.withLock {
            if warming { deferredEviction = true; return false }
            guard present else { return false }
            present = false
            return true
        }
        guard drop else { return false }
        value = nil
        onEvict()
        return true
    }

    /// Starts one background initializer. Follow-up work runs on the same
    /// worker outside the collection lock, allowing ordinary queries through.
    public func prewarm(
        name: String = "rune-font-warm",
        enabled: @escaping @Sendable () -> Bool = systemFontsEnabled,
        create: @escaping @Sendable () -> T,
        after: (@Sendable () -> Void)? = nil,
        onEvict: (@Sendable () -> Void)? = nil
    ) {
        guard enabled() else { return }
        let shouldStart = state.withLock {
            guard !started else { return false }
            started = true
            warming = true
            return true
        }
        guard shouldStart else { return }
        let run: @Sendable () -> Void = { [self] in
            let active = enabled()
            if active {
                with(create: create) { _ in }
                if enabled() { after?() }
            }
            access.withLock {
                let drop = state.withLock {
                    if !active { started = false }
                    warming = false
                    defer { deferredEviction = false }
                    guard deferredEviction, present else { return false }
                    present = false
                    return true
                }
                if drop {
                    value = nil
                    onEvict?()
                }
            }
        }
        #if !os(WASI)
        let thread = Thread(block: run)
        thread.name = name
        thread.start()
        #else
        run()
        #endif
    }
}

#if !os(WASI) && canImport(CRuneDesktopText) && (os(Windows) || os(Linux) || os(Android) || canImport(Darwin))
import CRuneDesktopText

private final class FontWorkerStart: Sendable {
    let entry: @Sendable () -> Void
    init(_ entry: @escaping @Sendable () -> Void) { self.entry = entry }
}

private func startFontWorker(_ name: String, _ entry: @escaping @Sendable () -> Void) -> Bool {
    let box = Unmanaged.passRetained(FontWorkerStart {
        Thread.current.name = name
        entry()
    })
    let started = rune_font_start_worker({ opaque in
        guard let opaque else { return }
        Unmanaged<FontWorkerStart>.fromOpaque(opaque).takeRetainedValue().entry()
    }, box.toOpaque())
    if started == 0 { box.release() }
    return started != 0
}
#elseif !os(WASI)
private func startFontWorker(_ name: String, _ entry: @escaping @Sendable () -> Void) -> Bool {
    let worker = Thread(block: entry)
    worker.name = name
    worker.start()
    return true
}
#endif

/// A serial font lookup worker that exits as soon as its queue drains.
/// No job is acknowledged until a worker can service it.
public final class OnDemandFontWorker<Job: Sendable>: @unchecked Sendable {
    typealias Start = @Sendable (String, @escaping @Sendable () -> Void) -> Bool
    private struct Work {
        let job: Job
        let run: @Sendable (Job) throws -> Void
        let onAbort: @Sendable (Job) -> Void
    }

    private let name: String
    private let lock = NSLock()
    private var jobs = QueueDeque<Work>()
    private var running = false
    private var completedCount = 0
    private let start: Start

    public convenience init(name: String = "rune-font-worker") {
        #if os(WASI)
        self.init(name: name) { _, _ in false }
        #else
        self.init(name: name, start: startFontWorker)
        #endif
    }

    /// A successful start must run the entry asynchronously.
    init(name: String, start: @escaping Start) {
        self.name = name
        self.start = start
    }

    public var isRunning: Bool { lock.withLock { running } }
    public var completedJobs: Int { lock.withLock { completedCount } }

    @discardableResult
    public func enqueue(_ job: Job, run: @escaping @Sendable (Job) -> Void) -> Bool {
        enqueue(job, run: run, onAbort: { _ in })
    }

    @discardableResult
    func enqueue(_ job: Job, run: @escaping @Sendable (Job) throws -> Void,
                 onAbort: @escaping @Sendable (Job) -> Void) -> Bool {
        let work = Work(job: job, run: run, onAbort: onAbort)
        lock.lock()
        if running {
            jobs.pushBack(work)
            lock.unlock()
            return true
        }
        #if !os(WASI)
        // Serialize startup with concurrent enqueues so no caller observes
        // a running worker if native thread creation is rejected.
        guard start(name, { self.drain() }) else {
            lock.unlock()
            return false
        }
        #endif
        running = true
        jobs.pushBack(work)
        lock.unlock()
        #if os(WASI)
        drain()
        #endif
        return true
    }

    private func drain() {
        while let item = lock.withLock({ () -> Work? in
            if let item = jobs.popFront() { return item }
            running = false
            return nil
        }) {
            do {
                try item.run(item.job)
                lock.withLock { completedCount += 1 }
            } catch {
                item.onAbort(item.job)
                #if !os(WASI)
                var abandoned = QueueDeque<Work>()
                lock.withLock {
                    if !jobs.isEmpty, start(name, { self.drain() }) { return }
                    running = false
                    swap(&abandoned, &jobs)
                }
                // A failed replacement must notify every waiter. Aborts
                // are free to enqueue more work, so call them unlocked.
                while let item = abandoned.popFront() { item.onAbort(item.job) }
                return
                #endif
            }
        }
    }
}

/// Starts warming platform system fonts off the UI thread (`rune_text::prewarm_system_fonts`, upstream #2660/#2679).
/// Safe to call multiple times; respects `setSystemFonts(false)` / `RUNE_SYSTEM_FONTS=off`.
public func prewarmSystemFonts() {
    SystemFontPrewarm.prewarm()
}

public enum SystemFontPrewarm: Sendable {
    private static let slot = WarmSlot<Bool>()

    public static func prewarm() {
        slot.prewarm(
            name: "rune-system-fonts-prewarm",
            enabled: systemFontsEnabled,
            create: {
                _ = InstalledFontsRegistry.installedFamilies()
                return true
            },
            after: { AsyncSystemFonts.preloadCommonFallbacks() },
            onEvict: { InstalledFontDirectory.trimIdle() }
        )
    }

    internal static func trimIdle() {
        // The published, compact list of names survives rest. The heavier
        // per-face lookup index is rebuilt only if a new path is requested.
        if !slot.evict({ InstalledFontDirectory.trimIdle() }) && !slot.isInitialized {
            InstalledFontDirectory.trimIdle()
        }
    }

    public static var isWarmed: Bool {
        slot.isInitialized
    }
}

// MARK: - 5. Platform Fallback Rules & Per-Line Synthetic Bold Cache (`core_text.rs`, `fontconfig.rs`, `synthetic_bold.rs`)

public enum SystemFontFallbackRules: Sendable {
    /// Matches `LINUX_SYMBOL_FAMILIES` in rune-text, including both Noto package spellings.
    public static let linuxSymbolFallbacks: [String] = [
        "DejaVu Sans",
        "Noto Sans",
        "Noto Sans Symbols 2",
        "Noto Sans Symbols2",
        "Noto Sans Symbols",
        "DejaVu Sans Mono",
        "Noto Color Emoji",
    ]

    /// CoreText fallback filter (`core_text.rs`, upstream #1508 / `a033821cb`):
    /// skips the base system font, `.LastResort` (so uncovered characters never box later symbols),
    /// and duplicate families before scanning CoreText face descriptors.
    public static func shouldSkipCoreTextFallback(family: String, baseName: String, seen: Set<String>) -> Bool {
        if family == baseName || seen.contains(family) { return true }
        let stripped = family.drop(while: { $0 == "." })
        if stripped == "LastResort" { return true }
        return false
    }

    /// Returns whether a font face should be skipped when matching `targetWeight` (used for DirectWrite
    /// ASCII weight matching `e6f47804b` and active-font coverage check `9c2e2a31d`).
    public static func bestWeightMatchIndex(weights: [UInt16], target: Float) -> Int? {
        guard !weights.isEmpty else { return nil }
        let want = InstalledFontsRegistry.clampWeight(target)
        var bestIdx = 0
        var bestDist = Int.max
        for (i, w) in weights.enumerated() {
            let d = abs(Int(w) - Int(want))
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        return bestIdx
    }

    /// Extracts distinct non-Common/Inherited/Unknown ISO 15924 4-letter script tags for `scalars`
    /// (`fonts/system_fonts/coverage.rs::script_tags`, deduped from `android.rs` and `fontconfig.rs`
    /// in upstream `b765b9ad2`).
    public static func scriptTags(for scalars: [Unicode.Scalar]) -> [String] {
        var scripts: [String] = []
        for s in scalars {
            guard let tag = scriptTag(for: s) else { continue }
            if !scripts.contains(tag) {
                scripts.append(tag)
            }
        }
        return scripts
    }

    /// Maps a Unicode scalar to its ISO 15924 script tag, returning `nil` for Common, Inherited,
    /// or Unknown scalars.
    public static func scriptTag(for scalar: Unicode.Scalar) -> String? {
        let v = scalar.value
        switch v {
        case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x00D6, 0x00D8...0x00F6, 0x00F8...0x024F, 0x1E00...0x1EFF:
            return "Latn"
        case 0x0370...0x03FF, 0x1F00...0x1FFF:
            return "Grek"
        case 0x0400...0x052F, 0x2DE0...0x2DFF, 0xA640...0xA69F:
            return "Cyrl"
        case 0x0531...0x058F:
            return "Armn"
        case 0x0590...0x05FF:
            return "Hebr"
        case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF:
            return "Arab"
        case 0x0900...0x097F:
            return "Deva"
        case 0x0980...0x09FF:
            return "Beng"
        case 0x0A00...0x0A7F:
            return "Guru"
        case 0x0A80...0x0AFF:
            return "Gujr"
        case 0x0B00...0x0B7F:
            return "Orya"
        case 0x0B80...0x0BFF:
            return "Taml"
        case 0x0C00...0x0C7F:
            return "Telu"
        case 0x0C80...0x0CFF:
            return "Knda"
        case 0x0D00...0x0D7F:
            return "Mlym"
        case 0x0D80...0x0DFF:
            return "Sinh"
        case 0x0E00...0x0E7F:
            return "Thai"
        case 0x0E80...0x0EFF:
            return "Laoo"
        case 0x0F00...0x0FFF:
            return "Tibt"
        case 0x1000...0x109F:
            return "Mymr"
        case 0x10A0...0x10FF, 0x2D00...0x2D2F:
            return "Geor"
        case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF:
            return "Hang"
        case 0x1200...0x137F:
            return "Ethi"
        case 0x1780...0x17FF:
            return "Khmr"
        case 0x3040...0x309F:
            return "Hira"
        case 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F:
            return "Kana"
        case 0x2E80...0x2FDF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF:
            return "Hani"
        default:
            return nil
        }
    }

    /// True when `scalar` is a CJK ideograph, kana, hangul, or CJK symbol/punctuation
    /// (`fonts/system_fonts/coverage.rs::is_cjk`).
    public static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        switch v {
        case 0x1100...0x11FF,
             0x2E80...0x303F,
             0x3040...0x30FF,
             0x3130...0x31FF,
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xAC00...0xD7AF,
             0xF900...0xFAFF,
             0xFE30...0xFE4F,
             0xFF00...0xFFEF,
             0x20000...0x323AF:
            return true
        default:
            return false
        }
    }
}

/// Tracks loaded system CJK fonts and their character coverage so CJK characters already covered
/// by loaded system CJK fonts skip redundant platform fallback lookups while uncovered characters
/// (e.g. Simplified Chinese absent from a loaded Japanese font) are still looked up once
/// (`crates/rune-text/src/fonts/system_fonts/coverage.rs`, upstream `60ee12143` / `#3017`).
public struct CJKFallbackCoverageState: Sendable {
    /// Loaded system CJK family IDs -> set of Unicode scalars covered by each loaded font.
    private var familyCoverage: [UInt64: Set<Unicode.Scalar>] = [:]
    /// Ordered list of loaded system CJK family IDs (`fallbacks.system_cjk`).
    public private(set) var systemCJKFamilies: [UInt64] = []
    /// Locales whose system CJK fonts have already been loaded (`fallbacks.cjk`).
    public private(set) var loadedLocales: [String?] = []
    /// Scalars for which a platform fallback lookup has been requested (`fallbacks.asked`).
    public private(set) var asked: Set<Unicode.Scalar> = []

    public init() {}

    /// Registers a system CJK family's glyph coverage and appends it to `systemCJKFamilies`.
    public mutating func registerLoadedSystemCJK(familyID: UInt64, coveredScalars: Set<Unicode.Scalar>) {
        familyCoverage[familyID, default: []].formUnion(coveredScalars)
        if !systemCJKFamilies.contains(familyID) {
            systemCJKFamilies.append(familyID)
        }
    }

    /// Marks `locale` as having had its system CJK fonts loaded.
    public mutating func markLocaleLoaded(_ locale: String?) {
        if !loadedLocales.contains(locale) {
            loadedLocales.append(locale)
        }
    }

    /// True if any loaded system CJK family covers `scalar`.
    public func isCoveredByLoadedSystemCJK(_ scalar: Unicode.Scalar) -> Bool {
        for id in systemCJKFamilies {
            if familyCoverage[id]?.contains(scalar) == true {
                return true
            }
        }
        return false
    }

    /// Scans `text` for CJK characters absent from `primaryCovered` (when provided).
    /// When `locale` already has its system CJK fonts loaded, skips characters covered by
    /// `systemCJKFamilies` (upstream `60ee12143`) and records only truly uncovered characters in
    /// `asked` (at most once per scalar), returning the newly requested scalars.
    @discardableResult
    public mutating func collectCJKFallbackRequests(
        in text: String,
        locale: String?,
        primaryCovered: ((Unicode.Scalar) -> Bool)? = nil
    ) -> [Unicode.Scalar] {
        var cjkMore: [Unicode.Scalar] = []
        let localeLoaded = loadedLocales.contains(locale)
        for scalar in text.unicodeScalars {
            guard SystemFontFallbackRules.isCJK(scalar) else { continue }
            if let primaryCovered, primaryCovered(scalar) { continue }
            if !localeLoaded {
                continue
            }
            if !asked.contains(scalar) && !cjkMore.contains(scalar) {
                if !isCoveredByLoadedSystemCJK(scalar) {
                    cjkMore.append(scalar)
                }
            }
        }
        for scalar in cjkMore {
            asked.insert(scalar)
        }
        return cjkMore
    }

    /// Resets per-epoch fallback coverage tracking.
    public mutating func reset() {
        familyCoverage.removeAll(keepingCapacity: false)
        systemCJKFamilies.removeAll(keepingCapacity: false)
        loadedLocales.removeAll(keepingCapacity: false)
        asked.removeAll(keepingCapacity: false)
    }
}

/// Flattened O(log N) / O(1) per-line synthetic-bold lookup (`raster/synthetic_bold.rs`, upstream #1621).
public struct SyntheticBoldMap: Sendable, Equatable {
    private let map: SpanMap<Bool>

    public init(_ ranges: [(Range<Int>, Bool)]) {
        self.map = SpanMap(ranges)
    }

    public var isEmpty: Bool { map.isEmpty }

    public func isBold(at byte: Int) -> Bool {
        map.value(at: byte) ?? false
    }

    public func isBold(at byte: Int, cursor: inout Int) -> Bool {
        map.value(at: byte, cursor: &cursor) ?? false
    }
}
