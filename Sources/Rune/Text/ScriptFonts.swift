import Foundation

// Per-script fallback font registration and Unicode script-run routing
// (`rune_text::fonts::script_fonts`, upstream `2bc25b066`, #3228).
//
// Apps map ISO 15924 script tags (such as `"Hebr"`, `"Arab"`, `"Deva"`, `"Hani"`, `"Hira"`,
// `"Grek"`, `"Syrc"`, `"Ethi"`, or `"Zmth"`) to bundled or installed font families. During
// shaping, a script's registered fallback families are tried after the run's own families and
// before the OS system fallbacks, keeping Latin/body text untouched while giving pointed,
// vocalized, CJK, or math runs the exact face the app chose.

// MARK: - ScriptTag

/// Normalized ISO 15924 4-byte script tag: Title Case ASCII such as `"Hebr"`, `"Arab"`, `"Hani"`,
/// `"Deva"`, `"Grek"`, `"Syrc"`, `"Ethi"`, or `"Zmth"` (`rune_text::ScriptTag`).
///
/// ```swift
/// ScriptTag("hebr").rawValue == "Hebr"
/// ScriptTag.parse("ARAB") == ScriptTag("Arab")
/// ```
public struct ScriptTag: Sendable, Hashable, Comparable, CustomStringConvertible, ExpressibleByStringLiteral {
    /// The canonical 4-character tag.
    public let rawValue: String

    /// Builds a normalized tag from 4 ASCII bytes: first uppercase, rest lowercase
    /// (`ScriptTag::new`). Shorter input is space-padded; longer input keeps its first 4 bytes.
    public init(bytes: [UInt8]) {
        var b = Array(bytes.prefix(4))
        while b.count < 4 { b.append(0x20) }
        func upper(_ c: UInt8) -> UInt8 { (c >= 0x61 && c <= 0x7A) ? c - 0x20 : c }
        func lower(_ c: UInt8) -> UInt8 { (c >= 0x41 && c <= 0x5A) ? c + 0x20 : c }
        rawValue = String(decoding: [upper(b[0]), lower(b[1]), lower(b[2]), lower(b[3])], as: UTF8.self)
    }

    /// Builds a normalized tag from a 4-letter string (see `init(bytes:)`).
    public init(_ tag: String) { self.init(bytes: Array(tag.utf8)) }

    public init(stringLiteral value: String) { self.init(value) }

    /// Parses a 4-letter ASCII ISO 15924 tag (case-insensitive), returning `nil` for any other
    /// length or non-alphabetic bytes (`ScriptTag::parse`).
    public static func parse(_ tag: String) -> ScriptTag? {
        let bytes = Array(tag.utf8)
        guard bytes.count == 4, bytes.allSatisfy({ ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) }) else { return nil }
        return ScriptTag(bytes: bytes)
    }

    /// The canonical 4-byte tag (`ScriptTag::as_bytes`).
    public var asBytes: [UInt8] { Array(rawValue.utf8) }

    public var description: String { rawValue }

    public static func < (lhs: ScriptTag, rhs: ScriptTag) -> Bool { lhs.asBytes.lexicographicallyPrecedes(rhs.asBytes) }

    /// Mathematical alphanumerics (`Zmth`), routed ahead of system math fallbacks.
    public static let math: ScriptTag = "Zmth"
}

/// Canonical per-script fallback map: ISO 15924 tag -> ordered, deduplicated family names
/// (`ScriptFallbackMap`).
public typealias ScriptFallbackMap = [ScriptTag: [String]]

/// Parses a single family name or comma-separated CSS family list into deduplicated non-empty
/// family names (`parse_script_families`). CSS generic keywords (`serif`, `monospace`, ...) are
/// dropped; names with spaces, digits, or leading dots need no quotes.
public func parseScriptFamilies(_ list: String) -> [String] {
    var out: [String] = []
    for name in FontFamily.candidates(in: list) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ScriptFontsRegistry.cssGenerics.contains(trimmed.lowercased()) else { continue }
        if !out.contains(trimmed) { out.append(trimmed) }
    }
    return out
}

/// Builds a normalized `ScriptFallbackMap` from `(script, familyOrCSSList)` pairs
/// (`build_script_map`). Duplicate script entries append their families in order (deduplicated);
/// empty family strings are ignored.
public func buildScriptMap(_ entries: [(ScriptTag, String)]) -> ScriptFallbackMap {
    var map: ScriptFallbackMap = [:]
    for (script, family) in entries {
        let names = parseScriptFamilies(family)
        guard !names.isEmpty else { continue }
        var slot = map[script] ?? []
        for name in names where !slot.contains(name) { slot.append(name) }
        map[script] = slot
    }
    return map
}

// MARK: - Process-wide chosen script fonts

/// Process-wide per-script fallback map chosen via `setScriptFonts`, `Runtime.setScriptFallback`,
/// or `chooseScriptFallback` (Rust's per-thread `CHOSEN_SCRIPTS`). Every `TextSystem` follows it on
/// its next layout; changes advance `fontEpoch()`.
public enum ScriptFontsRegistry {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var epoch: UInt64 = 0
        var map: ScriptFallbackMap = [:]
    }

    private static let storage = Storage()

    static let cssGenerics: Set<String> = [
        "serif", "sans-serif", "monospace", "cursive", "fantasy", "system-ui",
        "ui-serif", "ui-sans-serif", "ui-monospace", "ui-rounded", "emoji", "math", "fangsong",
    ]

    /// The chosen map's change counter (`chosen_epoch`).
    public static var epoch: UInt64 { storage.lock.withLock { storage.epoch } }

    /// The chosen epoch and map (`chosen_snapshot`).
    public static func snapshot() -> (epoch: UInt64, map: ScriptFallbackMap) {
        storage.lock.withLock { (storage.epoch, storage.map) }
    }

    /// Replaces the chosen map when it differs (`choose_script_fallbacks`). Returns `true` on change.
    @discardableResult
    public static func choose(_ map: ScriptFallbackMap) -> Bool {
        let changed: Bool = storage.lock.withLock {
            guard storage.map != map else { return false }
            storage.map = map
            storage.epoch &+= 1
            return true
        }
        if changed { FontFamiliesRegistry.noteScriptFallbacks(map) }
        return changed
    }

    /// Updates or clears (`family` nil or empty) one script's family list (`choose_script_fallback`).
    @discardableResult
    public static func choose(_ script: ScriptTag, family: String?) -> Bool {
        let names = family.map(parseScriptFamilies) ?? []
        let changed: Bool = storage.lock.withLock {
            if names.isEmpty {
                guard storage.map.removeValue(forKey: script) != nil else { return false }
            } else {
                guard storage.map[script] != names else { return false }
                storage.map[script] = names
            }
            storage.epoch &+= 1
            return true
        }
        if changed { FontFamiliesRegistry.noteScriptFallbacks(snapshot().map) }
        return changed
    }
}

/// Sets the per-script fallback fonts for every text system (`rune_text::set_script_fonts`), and
/// advances `fontEpoch()`. Each entry maps an ISO 15924 script tag to a family name or
/// comma-separated CSS family list. Passing no entries clears all registered script fallbacks.
///
/// ```swift
/// setScriptFonts([("Hebr", "SBL Hebrew"), ("Arab", "Scheherazade New")])
/// clearScriptFonts()
/// ```
public func setScriptFonts(_ entries: [(ScriptTag, String)]) {
    ScriptFontsRegistry.choose(buildScriptMap(entries))
}

/// Clears all per-script fallback fonts set via `setScriptFonts` (`rune_text::clear_script_fonts`).
public func clearScriptFonts() {
    ScriptFontsRegistry.choose([:])
}

/// Updates or clears a single script's process-wide fallback family list (`choose_script_fallback`).
public func chooseScriptFallback(_ script: ScriptTag, family: String?) {
    ScriptFontsRegistry.choose(script, family: family)
}

/// Replaces the process-wide per-script fallback map when it differs (`choose_script_fallbacks`).
public func chooseScriptFallbacks(_ map: ScriptFallbackMap) {
    ScriptFontsRegistry.choose(map)
}

// MARK: - TextSystem per-script fallbacks

/// A text system's per-script fallback families and the chosen epoch it last followed
/// (`TextSystem::script_fallbacks` / `script_fonts_epoch`).
final class ScriptFallbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var map: ScriptFallbackMap = [:]
    private var followed: UInt64 = 0
    private var measuring = false

    /// A measurement shaper follows the family snapshot that selected
    /// its faces, even while the process-wide script defaults change.
    func useMeasurementMap(_ map: ScriptFallbackMap) {
        lock.withLock {
            self.map = map
            measuring = true
        }
    }

    var snapshot: ScriptFallbackMap { lock.withLock { map } }
    var followedEpoch: UInt64 { lock.withLock { followed } }

    /// Applies `update` to the map; returns whether it changed.
    func mutate(_ update: (inout ScriptFallbackMap) -> Bool) -> Bool {
        lock.withLock { update(&map) }
    }

    /// Follows the process-wide chosen map when its epoch moved; returns whether the map changed.
    func follow() -> Bool {
        let epoch = ScriptFontsRegistry.epoch
        let stale = lock.withLock { !measuring && followed != epoch }
        guard stale else { return false }
        let (e, chosen) = ScriptFontsRegistry.snapshot()
        return lock.withLock {
            followed = e
            guard map != chosen else { return false }
            map = chosen
            return true
        }
    }
}

public extension TextSystem {
    /// Sets (or clears, when `family` is empty/whitespace) the fallback font family or
    /// comma-separated CSS family list for ISO 15924 `script` on this text system
    /// (`TextSystem::set_script_fallback`). Drops shaped layouts only when the mapping changes;
    /// returns `false` when unchanged.
    @discardableResult
    func setScriptFallback(_ script: ScriptTag, _ family: String) -> Bool {
        followScriptFonts()
        let names = parseScriptFamilies(family)
        let changed = scriptFallbacks.mutate { map in
            if names.isEmpty { return map.removeValue(forKey: script) != nil }
            guard map[script] != names else { return false }
            map[script] = names
            return true
        }
        if changed {
            if !isIsolated { FontFamiliesRegistry.noteScriptFallbacks(scriptFallbacks.snapshot) }
            dropShapedLayouts()
        }
        return changed
    }

    /// Appends `family` (or a comma-separated CSS list, deduplicated) to the fallback list for
    /// `script` without removing earlier fallbacks (`TextSystem::add_script_fallback`). Returns
    /// `true` if any new family was added.
    @discardableResult
    func addScriptFallback(_ script: ScriptTag, _ family: String) -> Bool {
        followScriptFonts()
        let names = parseScriptFamilies(family)
        guard !names.isEmpty else { return false }
        let changed = scriptFallbacks.mutate { map in
            var slot = map[script] ?? []
            let before = slot.count
            for n in names where !slot.contains(n) { slot.append(n) }
            guard slot.count != before else { return false }
            map[script] = slot
            return true
        }
        if changed {
            if !isIsolated { FontFamiliesRegistry.noteScriptFallbacks(scriptFallbacks.snapshot) }
            dropShapedLayouts()
        }
        return changed
    }

    /// Removes any registered fallback families for `script` (`TextSystem::clear_script_fallback`).
    /// Returns `true` if an entry was removed.
    @discardableResult
    func clearScriptFallback(_ script: ScriptTag) -> Bool {
        followScriptFonts()
        let changed = scriptFallbacks.mutate { $0.removeValue(forKey: script) != nil }
        if changed {
            if !isIsolated { FontFamiliesRegistry.noteScriptFallbacks(scriptFallbacks.snapshot) }
            dropShapedLayouts()
        }
        return changed
    }

    /// Replaces this text system's entire per-script fallback map with `entries`
    /// (`TextSystem::set_script_fallbacks`). Returns `true` iff the map changed.
    @discardableResult
    func setScriptFallbacks(_ entries: [(ScriptTag, String)]) -> Bool {
        setScriptFallbackMap(buildScriptMap(entries))
    }

    @discardableResult
    internal func setScriptFallbackMap(_ next: ScriptFallbackMap) -> Bool {
        followScriptFonts()
        let changed = scriptFallbacks.mutate { map in
            guard map != next else { return false }
            map = next
            return true
        }
        if changed {
            if !isIsolated { FontFamiliesRegistry.noteScriptFallbacks(scriptFallbacks.snapshot) }
            dropShapedLayouts()
        }
        return changed
    }

    /// Registered fallback family names for `script` on this text system (empty if none;
    /// `TextSystem::script_fallback`).
    func scriptFallback(_ script: ScriptTag) -> [String] {
        followScriptFonts()
        return scriptFallbacks.snapshot[script] ?? []
    }

    /// All registered per-script fallback mappings on this text system (`script_fallbacks_map`).
    var scriptFallbacksMap: ScriptFallbackMap {
        followScriptFonts()
        return scriptFallbacks.snapshot
    }
}

extension TextSystem {
    /// Whether the process-wide chosen script map changed since this text system last followed it
    /// (`TextSystem::script_fonts_behind`).
    var scriptFontsBehind: Bool { ScriptFontsRegistry.epoch != scriptFallbacks.followedEpoch }

    /// Follows any change made via `setScriptFonts` / `chooseScriptFallback` since this text system
    /// last checked; returns `true` when its map changed (`TextSystem::follow_script_fonts`).
    @discardableResult
    func followScriptFonts() -> Bool {
        guard !isIsolated, scriptFallbacks.follow() else { return false }
        dropShapedLayouts()
        return true
    }
}

// MARK: - Unicode script resolution

/// The Unicode `Script` property class of a scalar: a concrete ISO 15924 script, or one of the
/// special values that join neighbouring runs (UAX #24).
enum UnicodeScriptClass: Equatable {
    case common
    case inherited
    case unknown
    case script(ScriptTag)
}

enum UnicodeScripts {
    /// `(lo, hi, tag)` ranges for concrete scripts, sorted by `lo`. Characters outside these ranges
    /// resolve by general category: marks are `Inherited`, unassigned/private use `Unknown`, the
    /// rest `Common`.
    private static let ranges: [(UInt32, UInt32, String)] = [
        (0x0041, 0x005A, "Latn"), (0x0061, 0x007A, "Latn"), (0x00AA, 0x00AA, "Latn"), (0x00BA, 0x00BA, "Latn"),
        (0x00C0, 0x00D6, "Latn"), (0x00D8, 0x00F6, "Latn"), (0x00F8, 0x02B8, "Latn"), (0x02E0, 0x02E4, "Latn"),
        (0x02EA, 0x02EB, "Bopo"),
        (0x0370, 0x0373, "Grek"), (0x0375, 0x0377, "Grek"), (0x037A, 0x037D, "Grek"), (0x037F, 0x037F, "Grek"),
        (0x0384, 0x0384, "Grek"), (0x0386, 0x0386, "Grek"), (0x0388, 0x03E1, "Grek"), (0x03E2, 0x03EF, "Copt"),
        (0x03F0, 0x03FF, "Grek"), (0x0400, 0x0482, "Cyrl"), (0x0487, 0x052F, "Cyrl"),
        (0x0531, 0x0588, "Armn"), (0x058A, 0x058F, "Armn"), (0x0591, 0x05FF, "Hebr"),
        (0x0600, 0x0604, "Arab"), (0x0606, 0x060B, "Arab"), (0x060D, 0x061A, "Arab"), (0x061C, 0x061E, "Arab"),
        (0x0620, 0x063F, "Arab"), (0x0641, 0x064A, "Arab"), (0x0656, 0x066F, "Arab"), (0x0671, 0x06DC, "Arab"),
        (0x06DE, 0x06FF, "Arab"), (0x0700, 0x074F, "Syrc"), (0x0750, 0x077F, "Arab"), (0x0780, 0x07BF, "Thaa"),
        (0x07C0, 0x07FF, "Nkoo"), (0x0800, 0x083F, "Samr"), (0x0840, 0x085F, "Mand"), (0x0860, 0x086F, "Syrc"),
        (0x0870, 0x08E1, "Arab"), (0x08E3, 0x08FF, "Arab"),
        (0x0900, 0x0950, "Deva"), (0x0955, 0x0963, "Deva"), (0x0966, 0x097F, "Deva"), (0x0980, 0x09FF, "Beng"),
        (0x0A00, 0x0A7F, "Guru"), (0x0A80, 0x0AFF, "Gujr"), (0x0B00, 0x0B7F, "Orya"), (0x0B80, 0x0BFF, "Taml"),
        (0x0C00, 0x0C7F, "Telu"), (0x0C80, 0x0CFF, "Knda"), (0x0D00, 0x0D7F, "Mlym"), (0x0D80, 0x0DFF, "Sinh"),
        (0x0E01, 0x0E3A, "Thai"), (0x0E40, 0x0E5B, "Thai"), (0x0E80, 0x0EFF, "Laoo"), (0x0F00, 0x0FD4, "Tibt"),
        (0x0FD9, 0x0FDA, "Tibt"), (0x1000, 0x109F, "Mymr"), (0x10A0, 0x10FA, "Geor"), (0x10FC, 0x10FF, "Geor"),
        (0x1100, 0x11FF, "Hang"), (0x1200, 0x139F, "Ethi"), (0x13A0, 0x13FF, "Cher"), (0x1400, 0x167F, "Cans"),
        (0x1680, 0x169F, "Ogam"), (0x16A0, 0x16EA, "Runr"), (0x16EE, 0x16F8, "Runr"), (0x1700, 0x171F, "Tglg"),
        (0x1780, 0x17FF, "Khmr"), (0x1800, 0x1801, "Mong"), (0x1804, 0x1804, "Mong"), (0x1806, 0x18AF, "Mong"),
        (0x18B0, 0x18FF, "Cans"), (0x19E0, 0x19FF, "Khmr"), (0x1C80, 0x1C88, "Cyrl"), (0x1C90, 0x1CBF, "Geor"),
        (0x1D00, 0x1D25, "Latn"), (0x1D26, 0x1D2A, "Grek"), (0x1D2B, 0x1D2B, "Cyrl"), (0x1D2C, 0x1D5C, "Latn"),
        (0x1D5D, 0x1D61, "Grek"), (0x1D62, 0x1D65, "Latn"), (0x1D66, 0x1D6A, "Grek"), (0x1D6B, 0x1D77, "Latn"),
        (0x1D78, 0x1D78, "Cyrl"), (0x1D79, 0x1DBE, "Latn"), (0x1DBF, 0x1DBF, "Grek"), (0x1E00, 0x1EFF, "Latn"),
        (0x1F00, 0x1FFE, "Grek"), (0x2071, 0x2071, "Latn"), (0x207F, 0x207F, "Latn"), (0x2090, 0x209C, "Latn"),
        (0x2126, 0x2126, "Grek"), (0x212A, 0x212B, "Latn"), (0x2132, 0x2132, "Latn"), (0x214E, 0x214E, "Latn"),
        (0x2160, 0x2188, "Latn"), (0x2800, 0x28FF, "Brai"), (0x2C00, 0x2C5F, "Glag"), (0x2C60, 0x2C7F, "Latn"),
        (0x2C80, 0x2CFF, "Copt"), (0x2D00, 0x2D2F, "Geor"), (0x2D30, 0x2D7F, "Tfng"), (0x2D80, 0x2DDF, "Ethi"),
        (0x2DE0, 0x2DFF, "Cyrl"), (0x2E80, 0x2E99, "Hani"), (0x2E9B, 0x2EF3, "Hani"), (0x2F00, 0x2FD5, "Hani"),
        (0x3005, 0x3005, "Hani"), (0x3007, 0x3007, "Hani"), (0x3021, 0x3029, "Hani"), (0x3038, 0x303B, "Hani"),
        (0x3041, 0x3096, "Hira"), (0x309D, 0x309F, "Hira"), (0x30A1, 0x30FA, "Kana"), (0x30FD, 0x30FF, "Kana"),
        (0x3105, 0x312F, "Bopo"), (0x3131, 0x318E, "Hang"), (0x31A0, 0x31BF, "Bopo"), (0x31F0, 0x31FF, "Kana"),
        (0x3200, 0x321E, "Hang"), (0x3260, 0x327E, "Hang"), (0x32D0, 0x32FE, "Kana"), (0x3300, 0x3357, "Kana"),
        (0x3400, 0x4DBF, "Hani"), (0x4E00, 0x9FFF, "Hani"), (0xA000, 0xA4CF, "Yiii"), (0xA500, 0xA63F, "Vaii"),
        (0xA640, 0xA66F, "Cyrl"), (0xA674, 0xA67D, "Cyrl"), (0xA67F, 0xA69F, "Cyrl"), (0xA6A0, 0xA6FF, "Bamu"),
        (0xA722, 0xA787, "Latn"), (0xA78B, 0xA7FF, "Latn"), (0xA8E0, 0xA8FF, "Deva"), (0xA960, 0xA97F, "Hang"),
        (0xA9E0, 0xA9FF, "Mymr"), (0xAA60, 0xAA7F, "Mymr"), (0xAB00, 0xAB2F, "Ethi"), (0xAB30, 0xAB5A, "Latn"),
        (0xAB5C, 0xAB64, "Latn"), (0xAB65, 0xAB65, "Grek"), (0xAB70, 0xABBF, "Cher"), (0xAC00, 0xD7FF, "Hang"),
        (0xF900, 0xFA6D, "Hani"), (0xFA70, 0xFAD9, "Hani"), (0xFB00, 0xFB06, "Latn"), (0xFB13, 0xFB17, "Armn"),
        (0xFB1D, 0xFB4F, "Hebr"), (0xFB50, 0xFD3D, "Arab"), (0xFD40, 0xFDFF, "Arab"), (0xFE70, 0xFEFC, "Arab"),
        (0xFF21, 0xFF3A, "Latn"), (0xFF41, 0xFF5A, "Latn"), (0xFF66, 0xFF6F, "Kana"), (0xFF71, 0xFF9D, "Kana"),
        (0xFFA0, 0xFFDC, "Hang"), (0x10140, 0x1018E, "Grek"), (0x1B000, 0x1B000, "Kana"), (0x1B001, 0x1B11F, "Hira"),
        (0x1EE00, 0x1EEFF, "Arab"), (0x1F200, 0x1F200, "Hira"), (0x20000, 0x2A6DF, "Hani"), (0x2A700, 0x2EBEF, "Hani"),
        (0x2F800, 0x2FA1F, "Hani"), (0x30000, 0x323AF, "Hani"),
    ]

    /// `Inherited` scalars inside otherwise script-specific blocks.
    private static let inheritedRanges: [(UInt32, UInt32)] = [
        (0x0300, 0x036F), (0x0485, 0x0486), (0x064B, 0x0655), (0x0670, 0x0670), (0x0951, 0x0954),
        (0x1AB0, 0x1AFF), (0x1DC0, 0x1DFF), (0x200C, 0x200D), (0x20D0, 0x20FF), (0x302A, 0x302D),
        (0x3099, 0x309A), (0xFE00, 0xFE0F), (0xFE20, 0xFE2D), (0xE0100, 0xE01EF),
    ]

    /// `Script_Extensions` for `Common`/`Inherited` scalars used by script-specific text.
    private static let extensions: [(UInt32, UInt32, [String])] = {
        let cjk = ["Bopo", "Hang", "Hani", "Hira", "Kana", "Yiii"]
        let kana = ["Hira", "Kana"]
        let indic = ["Beng", "Deva", "Gran", "Gujr", "Guru", "Knda", "Mlym", "Orya", "Sinh", "Taml", "Telu"]
        let arabic = ["Arab", "Nkoo", "Rohg", "Syrc", "Thaa", "Yezi"]
        return [
            (0x0342, 0x0342, ["Grek"]), (0x0345, 0x0345, ["Grek"]), (0x0363, 0x036F, ["Latn"]),
            (0x0483, 0x0484, ["Cyrl", "Perm"]), (0x0485, 0x0486, ["Cyrl", "Latn"]), (0x0589, 0x0589, ["Armn", "Geor"]),
            (0x060C, 0x060C, arabic), (0x061B, 0x061B, arabic), (0x061F, 0x061F, ["Adlm"] + arabic),
            (0x0640, 0x0640, ["Adlm", "Arab", "Mand", "Mani", "Phlp", "Rohg", "Sogd", "Syrc"]),
            (0x064B, 0x0655, ["Arab", "Syrc"]), (0x0670, 0x0670, ["Arab", "Syrc"]),
            (0x0951, 0x0954, indic), (0x0964, 0x0965, indic), (0x0966, 0x096F, ["Deva", "Dogr", "Kthi", "Mahj"]),
            (0x10FB, 0x10FB, ["Geor", "Latn"]), (0x1802, 0x1803, ["Mong", "Phag"]), (0x1805, 0x1805, ["Mong", "Phag"]),
            (0x3001, 0x3003, cjk), (0x3006, 0x3006, ["Hani"]), (0x3008, 0x3011, cjk), (0x3013, 0x301F, cjk),
            (0x302A, 0x302D, ["Bopo", "Hani"]), (0x3030, 0x3030, ["Bopo", "Hang", "Hani", "Hira", "Kana"]),
            (0x3031, 0x3035, kana), (0x3037, 0x3037, cjk), (0x303C, 0x303D, ["Hani", "Hira", "Kana"]),
            (0x3099, 0x309C, kana), (0x30A0, 0x30A0, kana), (0x30FB, 0x30FB, cjk), (0x30FC, 0x30FC, kana),
            (0xFF61, 0xFF65, cjk), (0xFF70, 0xFF70, kana), (0xFF9E, 0xFF9F, kana),
        ]
    }()

    private static func find<T>(_ table: [(UInt32, UInt32, T)], _ v: UInt32) -> T? {
        var lo = 0
        var hi = table.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if table[mid].1 < v { lo = mid + 1 } else { hi = mid }
        }
        guard lo < table.count, table[lo].0 <= v, v <= table[lo].1 else { return nil }
        return table[lo].2
    }

    /// The Unicode `Script` class of `scalar` (ICU4X `CodePointMapData<Script>` subset).
    static func script(of scalar: Unicode.Scalar) -> UnicodeScriptClass {
        let v = scalar.value
        if v == 0x200C || v == 0x200D { return .common }
        if inheritedRanges.contains(where: { $0.0 <= v && v <= $0.1 }) { return .inherited }
        if let tag = find(ranges, v) { return .script(ScriptTag(tag)) }
        switch scalar.properties.generalCategory {
        case .unassigned, .privateUse, .surrogate:
            return .unknown
        case .nonspacingMark, .enclosingMark:
            return .inherited
        default:
            return .common
        }
    }

    /// The `Script_Extensions` of a `Common`/`Inherited` scalar (empty when none known).
    static func extensions(of scalar: Unicode.Scalar) -> [ScriptTag] {
        (find(extensions, scalar.value) ?? []).map { ScriptTag($0) }
    }

    /// Whether `scalar` is a mathematical alphanumeric (`fallback::is_math_alphanumeric`): the
    /// Mathematical Alphanumeric Symbols block and the letterlike symbols that fill its holes.
    static func isMathAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1D400...0x1D7FF: true
        case 0x2102, 0x210A...0x2113, 0x2115, 0x2119...0x211D, 0x2124, 0x2128,
             0x212C, 0x212D, 0x212F...0x2131, 0x2133, 0x2134, 0x2145...0x2149: true
        default: false
        }
    }

    /// Formal operators use the math family. Ordinary comparisons and
    /// arithmetic stay in the surrounding prose face.
    static func isMathOperator(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2202, 0x2206, 0x220F, 0x2211, 0x2212, 0x2219, 0x221A, 0x221E,
             0x222B, 0x2248, 0x2260, 0x2264, 0x2265: false
        case 0x2200...0x22FF, 0x2308...0x230B, 0x27C0...0x27EF,
             0x2980...0x29FF, 0x2A00...0x2AFF: true
        default: false
        }
    }

    static func isMathSymbol(_ scalar: Unicode.Scalar) -> Bool {
        isMathAlphanumeric(scalar) || isMathOperator(scalar)
    }
}

/// The registered script tag for `scalar` when `registered` holds an entry covering its primary
/// script, or `Zmth` for mathematical symbols (`char_script_tag`).
func charScriptTag(_ scalar: Unicode.Scalar, registered: ScriptFallbackMap) -> ScriptTag? {
    guard !registered.isEmpty else { return nil }
    if registered[.math] != nil, UnicodeScripts.isMathSymbol(scalar) { return .math }
    guard case .script(let tag) = UnicodeScripts.script(of: scalar) else { return nil }
    return registered[tag] != nil ? tag : nil
}

/// Contiguous UTF-8 byte ranges of `text` whose script has registered fallback families in
/// `registered` (`script_runs`).
///
/// Follows UAX #24 script resolution so combining marks (`Inherited`: Hebrew niqqud, Arabic
/// harakat, Greek polytonic diacritics), joiners (ZWNJ/ZWJ), and `Common` characters whose
/// `Script_Extensions` include the active script stay in the same run as their base letters.
func scriptRuns(_ text: String, registered: ScriptFallbackMap) -> [(range: Range<Int>, tag: ScriptTag)] {
    guard !registered.isEmpty, !text.isEmpty else { return [] }
    if registered[ScriptTag("Latn")] == nil, text.utf8.allSatisfy({ $0 < 0x80 }) { return [] }
    let hasMath = registered[.math] != nil
    var out: [(range: Range<Int>, tag: ScriptTag)] = []
    // The active run's script (nil script = `Zmth` run) and tag.
    var active: (script: ScriptTag?, tag: ScriptTag)? = nil
    func push(_ range: Range<Int>, _ tag: ScriptTag) {
        if let last = out.last, last.tag == tag, last.range.upperBound == range.lowerBound {
            out[out.count - 1].range = last.range.lowerBound..<range.upperBound
        } else {
            out.append((range, tag))
        }
    }
    var i = 0
    for scalar in text.unicodeScalars {
        let start = i
        let end = i + scalar.utf8.count
        i = end
        if hasMath, UnicodeScripts.isMathSymbol(scalar) {
            active = (nil, .math)
            push(start..<end, .math)
            continue
        }
        switch UnicodeScripts.script(of: scalar) {
        case .inherited:
            if let a = active { push(start..<end, a.tag) }
        case .common:
            if scalar.value == 0x200C || scalar.value == 0x200D {
                if let a = active { push(start..<end, a.tag) }
                continue
            }
            let exts = UnicodeScripts.extensions(of: scalar)
            if let a = active, let s = a.script, exts.contains(s) {
                push(start..<end, a.tag)
                continue
            }
            // Script-specific punctuation (Arabic comma, CJK brackets) mapping to a registered script.
            if let tag = exts.first(where: { registered[$0] != nil }) {
                push(start..<end, tag)
            } else {
                active = nil
            }
        case .unknown:
            active = nil
        case .script(let tag):
            if registered[tag] != nil {
                active = (tag, tag)
                push(start..<end, tag)
            } else {
                active = nil
            }
        }
    }
    return out
}
