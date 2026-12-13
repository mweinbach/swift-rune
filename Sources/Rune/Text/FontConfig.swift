// Per-instance text configuration from rune-text/src/system/config.rs.
import Foundation

public struct FontConfig: Sendable {
    var data: [Data] = []
    var lazyData: [Data] = []
    var includeBundled: Bool?
    public private(set) var sans = "Inter"
    public private(set) var mono = "ui-monospace"
    public private(set) var systemFontsOverride: Bool?
    var emoji: String?
    var scripts: ScriptFallbackMap = [:]
    var familyFeatureDefaults: FamilyFeatureMap = [:]
    var languageTag: String?
    var provider: (any TextMeasurer)?
    public var hasMeasurer: Bool { provider != nil }

    public init() {}

    public func fonts(_ fonts: [Data]) -> Self {
        var copy = self
        copy.data.append(contentsOf: fonts)
        return copy
    }

    public func withFont(_ font: Data) -> Self { font.isEmpty ? self : fonts([font]) }
    public func withFont(_ font: [UInt8]) -> Self { withFont(Data(font)) }

    public func lazyPUAFonts(_ fonts: [Data]) -> Self {
        var copy = self
        copy.lazyData.append(contentsOf: fonts.filter { !$0.isEmpty })
        return copy
    }

    public func bundledFonts(_ enabled: Bool) -> Self {
        var copy = self
        copy.includeBundled = enabled
        return copy
    }

    public func families(sans: String, mono: String) -> Self {
        var copy = self
        copy.sans = sans
        copy.mono = mono
        return copy
    }

    public func families(_ sans: String, _ mono: String) -> Self { families(sans: sans, mono: mono) }

    public func systemFonts(_ enabled: Bool) -> Self {
        var copy = self
        copy.systemFontsOverride = enabled
        return copy
    }

    public func emojiFamily(_ family: String) -> Self {
        var copy = self
        copy.emoji = normalizeEmojiFamily(family)
        return copy
    }

    public func scriptFallback(_ script: ScriptTag, _ family: String) -> Self {
        var copy = self
        let names = parseScriptFamilies(family)
        copy.scripts[script] = names.isEmpty ? nil : names
        return copy
    }

    public func language(_ tag: String) -> Self {
        var copy = self
        copy.languageTag = TextLanguageRegistry.normalizeTag(tag)
        return copy
    }

    public func measurer(_ provider: any TextMeasurer) -> Self {
        var copy = self
        copy.provider = provider
        return copy
    }
}

/// Stable value captured for each native text line. Normal windows without
/// private faces skip it entirely. The ordered names are the final fallback
/// for an isolated collection with system fonts disabled.
struct LocalFontSelection: Sendable {
    var aliases = FamilyAliases()
    var faces: [String: [LocalFontFaces.Face]] = [:]
    var names = [String]()
    var pua = [String]()
    var onDemand = [String]()
    var preferredEmoji: String?
    var familyFeatureDefaults: FamilyFeatureMap = [:]
    var familyFeatureStamp: UInt64 = 0
    var hasSubsets: Bool { faces.values.contains { $0.count > 1 } }
    var system = true
    var pendingSystem = Set<String>()

    /// A persistent local selection owns family buckets, face records and
    /// aliases. Transient views built for shaping carry no separate lease.
    var heapBytes: Int {
        var bytes = TextLayoutLease.mapBytes(faces) + aliases.heapBytes
        bytes += TextMemory.stringsBytes(names) + TextMemory.stringsBytes(pua)
        for (name, family) in faces {
            bytes += TextMemory.stringBytes(name) + LocalFontFaces.faceBytes(family)
        }
        return bytes
    }

    mutating func add(_ data: Data) -> [String] {
        let accepted = LocalFontFaces.register(data)
        guard !accepted.isEmpty else { return [] }
        aliases.recordFontData(data)
        var added = [String]()
        for var face in accepted {
            face.source = InstalledFontFace(data, index: face.faceIndex)
            let key = face.name.lowercased()
            if faces[key] == nil { names.append(face.name) }
            if faces[key]?.contains(where: { $0.nativeName == face.nativeName }) != true {
                faces[key, default: []].append(face)
            }
            if !added.contains(face.name) { added.append(face.name) }
        }
        return added
    }

    mutating func merge(_ other: Self, replace: Bool = false) {
        aliases.merge(other.aliases)
        for name in other.names {
            let key = name.lowercased()
            if faces[key] == nil { names.append(name) }
            guard let incoming = other.faces[key] else { continue }
            if replace {
                faces[key]?.removeAll { existing in
                    incoming.contains(where: { $0.italic == existing.italic && $0.weight == existing.weight })
                }
            }
            for face in incoming where faces[key]?.contains(where: { $0.nativeName == face.nativeName }) != true {
                faces[key, default: []].append(face)
            }
        }
    }

    /// A CJK face in the sans slot still belongs in the monospace
    /// cascade. Otherwise an inline code run can lose every ideograph
    /// when it replaces its paragraph's primary family.
    func localCJKFamilies(sans: String, mono: String) -> [String] {
        let capable = names.filter { faces[$0.lowercased()]?.contains(where: \.coversCJK) == true }
        guard !capable.isEmpty else { return [] }
        func available(_ slot: String) -> [String] {
            FontFamily.candidates(in: slot).compactMap { name in
                let canonical = aliases.resolveName(name)
                return capable.first { $0.caseInsensitiveCompare(canonical) == .orderedSame }
            }
        }
        return SystemFontFallbackRules.syncCJKFallbacks(ownFamilies: capable,
            sans: available(sans), mono: available(mono), systemCJK: [], coversCJK: { _ in true })
    }

    func canonical(_ candidates: [String]) -> String? {
        for name in candidates {
            if let own = aliases.resolveCanonical(name), faces[own.lowercased()] != nil { return own }
        }
        return system ? nil : names.first
    }

    func nativeCandidates(
        _ stack: String, weight: Float, italic: Bool, includePUA: Bool = false, fallback: Bool = true
    ) -> [String] {
        var result = [String]()
        let requested = FontFamily.candidates(in: stack)
        var names = includePUA ? appendPUA(requested, pua) : requested
        if fallback { names.append(contentsOf: onDemand) }
        for name in names {
            let canonical = aliases.resolveName(name)
            if let available = faces[canonical.lowercased()], let match = closest(available, weight, italic) {
                // Independent subsets can deliberately share a family, weight
                // and style. Keep every matching face as a coverage fallback.
                for face in available where face.italic == match.italic && face.weight == match.weight
                    && !result.contains(face.nativeName) {
                    result.append(face.nativeName)
                }
            } else if system && !pendingSystem.contains(canonical.lowercased()) && !result.contains(canonical) {
                result.append(canonical)
            }
        }
        if fallback && !system && result.isEmpty, let first = self.names.first,
           let available = faces[first.lowercased()], let fallback = closest(available, weight, italic) {
            result.append(fallback.nativeName)
        }
        return result
    }

    /// Match the same weight, slant and same-family subsets used by
    /// nativeCandidates. A missing scalar must not be hidden by a cmap
    /// belonging to an unselected face of a different weight.
    func coverage(in stack: String, weight: Float, italic: Bool) -> FamilyCoverage {
        coverage(families: FontFamily.candidates(in: stack), weight: weight, italic: italic)
    }

    func coverage(families: [String], weight: Float, italic: Bool) -> FamilyCoverage {
        var selected = [LocalFontFaces.Face]()
        for candidate in families {
            let canonical = aliases.resolveName(candidate)
            guard let options = faces[canonical.lowercased()],
                  let match = closest(options, weight, italic) else { continue }
            for face in options where face.italic == match.italic && face.weight == match.weight
                && !selected.contains(where: { $0.nativeName == face.nativeName }) {
                selected.append(face)
            }
        }
        return FamilyCoverage(faces: selected)
    }

    private func closest(
        _ available: [LocalFontFaces.Face], _ weight: Float, _ italic: Bool
    ) -> LocalFontFaces.Face? {
        let requested = weight.isFinite ? min(1000, max(1, weight)) : 400
        func score(_ face: LocalFontFaces.Face) -> Float {
            let style: Float = face.italic == italic ? 0 : 4000
            if face.variable { return style }
            let target = face.weight
            // CSS Fonts searches 400...500 toward 500 first, then lighter,
            // then heavier than 500. Either side searches outward.
            let group: Float
            if requested < 400 { group = target <= requested ? 0 : 1 }
            else if requested > 500 { group = target >= requested ? 0 : 1 }
            else if target >= requested && target <= 500 { group = 0 }
            else { group = target < requested ? 1 : 2 }
            return style + group * 1000 + abs(target - requested)
        }
        return available.min { score($0) < score($1) }
    }
}

public extension TextSystem {
    static func withConfig(_ config: FontConfig) -> TextSystem { TextSystem(config: config) }

    @discardableResult
    func addStaticFontBytes(_ bytes: Data) -> [String] { addFontBytes(bytes) }

    @discardableResult
    func addFontBytes(_ bytes: [UInt8]) -> [String] { addFontBytes(Data(bytes)) }

    /// Free measurement calls made in this closure borrow this text system.
    func lend<R>(_ body: () throws -> R) rethrows -> R {
        try TextMeasure.withLentSystem(self, body)
    }
}
