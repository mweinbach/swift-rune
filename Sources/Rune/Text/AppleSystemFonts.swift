import Foundation

// Apple system font names, Chinese fallback candidates, Core Text colour faces and `sbix`
// image formats (upstream 1271a38ee: `fonts/system_fonts/{apple_names,chinese}.rs`,
// `raster/color_glyph{,/faces,/sbix}.rs`). Swift draws through Core Text directly, so these
// are the pure rules the upstream loader and iOS emoji rasterizer apply, kept platform-neutral.

/// The names Apple's system fonts go by and the files they're in
/// (`fonts/system_fonts/apple_names.rs`). San Francisco's families are hidden (`.`-prefixed)
/// and differ per platform (`.SF NS` on macOS, `.SF UI` on iOS).
public enum AppleSystemFontNames {
    /// A face of the system UI font (`SystemFace`).
    public enum SystemFace: Equatable, Sendable {
        /// San Francisco, upright and italic.
        case ui
        /// SF Mono, upright and italic.
        case uiMono
        /// Another family in a file beside the UI font's, by what follows the UI family's name
        /// (`Rounded` for `.SF NS Rounded`).
        case uiSibling(String)

        /// What the face's file name adds to the UI font's (`Mono` in `SFNSMono.ttf`), or `nil`
        /// for the UI font itself.
        public var suffix: String? {
            switch self {
            case .ui: return nil
            case .uiMono: return "Mono"
            case .uiSibling(let rest): return rest.replacingOccurrences(of: " ", with: "")
            }
        }
    }

    /// The face of the system UI font that family `name` stands for (`system_family`):
    /// `System Font`, or the UI family's hidden name on either platform, alone or followed by
    /// another family's (`.SF NS Mono`, `.SF UI Rounded`).
    public static func systemFamily(_ name: String) -> SystemFace? {
        if name == "System Font" { return .ui }
        let rest: Substring
        if name.hasPrefix(".SF NS") {
            rest = name.dropFirst(".SF NS".count)
        } else if name.hasPrefix(".SF UI") {
            rest = name.dropFirst(".SF UI".count)
        } else {
            return nil
        }
        guard rest.first == " " else { return rest.isEmpty ? .ui : nil }
        let family = rest.dropFirst()
        if family == "Mono" { return .uiMono }
        return family.trimmingCharacters(in: .whitespaces).isEmpty ? nil : .uiSibling(String(family))
    }

    /// The file name of the UI font's sibling face (`sibling_file`): `uiStem` is the UI font's
    /// file name without extension (`SFNS` on macOS, `SFUI` on iOS).
    public static func siblingFile(uiStem: String, suffix: String) -> String {
        "\(uiStem)\(suffix).ttf"
    }

    /// Whether family `name` is hidden from the system's font lists (`is_hidden`).
    public static func isHidden(_ name: String) -> Bool {
        name.hasPrefix(".")
    }

    /// Whether `family` is CoreText's last-resort font (`is_last_resort`).
    public static func isLastResort(_ family: String) -> Bool {
        family.drop(while: { $0 == "." }) == "LastResort"
    }

    /// The files a fallback font of `family` adds (`fallback_files`): its own file, then the rest
    /// of its family's as `byName` matches them. A hidden family is never matched by name.
    public static func fallbackFiles(own: String?, family: String, byName: (String) -> [String]) -> [String] {
        var files: [String] = own.map { [$0] } ?? []
        if !isHidden(family) {
            for path in byName(family) where !files.contains(path) {
                files.append(path)
            }
        }
        return files
    }

    /// Whether a font is PingFang (`is_pingfang`), by its resolved family or its file's name
    /// (never a folder's): a system can answer a request for Heiti with PingFang.
    public static func isPingFang(family: String, file: String?) -> Bool {
        func named(_ s: String) -> Bool { s.lowercased().contains("pingfang") }
        if named(family) { return true }
        guard let file else { return false }
        return named((file as NSString).lastPathComponent)
    }

    /// The families to draw Chinese in where CoreText offers PingFang `family` for text in
    /// `locale` (`cjk_candidates`), most preferred first.
    public static func cjkCandidates(family: String, locale: String?) -> [String] {
        let traditional = family.contains("TC") || family.contains("HK") || family.contains("MO")
            || (locale.map { l in ["Hant", "TW", "HK", "MO"].contains(where: { l.contains($0) }) } ?? false)
        return traditional ? ["Heiti TC", "Heiti SC", "Hiragino Sans GB"] : ["Hiragino Sans GB", "Heiti SC", "Heiti TC"]
    }
}

/// What Chinese text falls back to on Apple platforms, worked out once and kept
/// (`fonts/system_fonts/chinese.rs::ChineseFallbacks`). `F` is a font of CoreText's cascade list.
public struct ChineseFallbacks<F> {
    /// The locales whose cascade is kept (`MAX_LOCALES`); a ninth replaces the oldest.
    public static var maxLocales: Int { 8 }
    /// The fonts kept of one cascade list (`MAX_CASCADE`).
    public static var maxCascade: Int { 64 }

    private var families: [(key: String, files: [String]?)] = []
    private var cascades: [(locale: String?, fonts: [F])] = []

    public init() {}

    /// Cached answer for `candidates` (`.some(nil)` when none matched), or `nil` if unresolved.
    public func cachedFamily(_ candidates: [String]) -> [String]?? {
        guard let key = candidates.first, let hit = families.first(where: { $0.key == key }) else { return nil }
        return .some(hit.files)
    }

    /// Stores the resolved files for `candidates`; a later store never overwrites the first.
    public mutating func storeFamily(_ candidates: [String], chosen: [String]?) {
        guard let key = candidates.first, !families.contains(where: { $0.key == key }) else { return }
        families.append((key, chosen))
    }

    /// The files of the first of `candidates` the system can draw Chinese in, resolved once.
    public mutating func family(_ candidates: [String], filesOf: (String) -> [String]) -> [String]? {
        guard let key = candidates.first else { return nil }
        if !families.contains(where: { $0.key == key }) {
            var chosen: [String]? = nil
            for name in candidates {
                let files = filesOf(name)
                if !files.isEmpty { chosen = files; break }
            }
            families.append((key, chosen))
        }
        return families.first(where: { $0.key == key })?.files
    }

    /// Cached cascade list for `locale`, if already built.
    public func cachedCascade(_ locale: String?) -> [F]? {
        cascades.first(where: { $0.locale == locale })?.fonts
    }

    /// Stores a newly built cascade list for `locale`, bounded to `maxCascade` fonts and
    /// `maxLocales` locales, and returns the stored list.
    @discardableResult
    public mutating func storeCascade(_ locale: String?, fonts: [F]) -> [F] {
        if let existing = cachedCascade(locale) { return existing }
        let kept = Array(fonts.prefix(Self.maxCascade))
        if cascades.count == Self.maxLocales { cascades.removeFirst() }
        cascades.append((locale, kept))
        return kept
    }

    /// The cascade list's fonts for `locale`: `build` lists them the first time only.
    public mutating func cascade(_ locale: String?, build: () -> [F]) -> [F] {
        if let fonts = cachedCascade(locale) { return fonts }
        return storeCascade(locale, fonts: build())
    }
}

/// The faces the platform text system opened to draw colour glyphs from
/// (`raster/color_glyph/faces.rs::Faces`): at most `maxFaces`, least recently used first; a face
/// that failed to open is kept as `nil` so it is asked once.
public struct ColorGlyphFaces<F> {
    /// `MAX_FACES`.
    public static var maxFaces: Int { 4 }

    private var faces: [(key: ColorGlyphFaceKey, face: F?)] = []

    public init() {}

    public var count: Int { faces.count }

    /// Only the face records belong to the cache. A platform handle can
    /// retain a shared or mapped font file of arbitrary size.
    public var heapBytes: Int { TextMemory.arrayBytes(faces) }

    public mutating func clear() {
        faces.removeAll(keepingCapacity: false)
    }

    /// The face of `key`: `open` makes it the first time only.
    public mutating func get(_ key: ColorGlyphFaceKey, open: () -> F?) -> F? {
        // An emoji run normally reuses the newest face. A failed open
        // has the same fast path and never forces a copy of the array.
        if let last = faces.last, last.key == key { return last.face }
        let entry: (key: ColorGlyphFaceKey, face: F?)
        if let at = faces.firstIndex(where: { $0.key == key }) {
            entry = faces.remove(at: at)
        } else {
            if faces.count == Self.maxFaces { faces.removeFirst() }
            entry = (key, open())
        }
        faces.append(entry)
        return entry.face
    }
}

/// A font blob's id and the face's index in it.
public struct ColorGlyphFaceKey: Hashable, Sendable {
    public var blob: UInt64
    public var index: UInt32
    public init(blob: UInt64, index: UInt32) {
        self.blob = blob
        self.index = index
    }
}

/// `sbix` image formats (`raster/color_glyph/sbix.rs`): whether a glyph's image is in a format
/// other than PNG (iOS Apple Color Emoji's `emjc`), which only Core Text draws.
public enum SbixTable {
    private static let png: [UInt8] = Array("png ".utf8)
    private static let dupe: [UInt8] = Array("dupe".utf8)

    private static func u32(_ t: [UInt8], _ at: Int) -> Int? {
        guard at >= 0, at <= t.count - 4 else { return nil }
        return Int(t[at]) << 24 | Int(t[at + 1]) << 16 | Int(t[at + 2]) << 8 | Int(t[at + 3])
    }

    private static func u16(_ t: [UInt8], _ at: Int) -> UInt16? {
        guard at >= 0, at <= t.count - 2 else { return nil }
        return UInt16(t[at]) << 8 | UInt16(t[at + 1])
    }

    private static func image(_ sbix: [UInt8], strike: Int, glyph: UInt16) -> (at: Int, tag: [UInt8])? {
        let offsets = strike + 4 + Int(glyph) * 4
        guard let start = u32(sbix, offsets), let end = u32(sbix, offsets + 4), end > start else { return nil }
        let at = strike + start
        guard at + 8 <= sbix.count else { return nil }
        return (at, Array(sbix[(at + 4)..<(at + 8)]))
    }

    /// Whether some strike of `sbix` holds an image for `glyph` in a format other than PNG
    /// (`foreign_image`). A `dupe` image is followed one step within its strike; a strike with
    /// no image for the glyph, or one cut short, counts for nothing.
    public static func foreignImage(_ sbix: [UInt8], glyph: UInt16) -> Bool {
        guard let strikes = u32(sbix, 4) else { return false }
        var i = 0
        while i < strikes {
            guard let strike = u32(sbix, 8 + i * 4) else { break }
            i += 1
            guard let (at, tag0) = image(sbix, strike: strike, glyph: glyph) else { continue }
            var tag = tag0
            if tag == dupe {
                guard let other = u16(sbix, at + 8), let (_, t) = image(sbix, strike: strike, glyph: other) else { continue }
                tag = t
            }
            if tag != png { return true }
        }
        return false
    }

    /// Premultiplied RGBA8 (as Core Graphics draws) to straight RGBA8 in place (`unpremultiply_rgba`).
    public static func unpremultiplyRGBA(_ data: inout [UInt8]) {
        var i = 0
        while i + 3 < data.count {
            let alpha = UInt32(data[i + 3])
            if alpha != 0 && alpha != 255 {
                for c in i..<(i + 3) {
                    data[c] = UInt8(min(255, (UInt32(data[c]) * 255 + alpha / 2) / alpha))
                }
            }
            i += 4
        }
    }
}
