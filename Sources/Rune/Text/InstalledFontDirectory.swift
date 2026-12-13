import Foundation
import RunePerf
#if canImport(CoreText)
import CoreText
#endif
#if canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
import CRuneDesktopText
#endif

internal enum InstalledFontDirectory {
    struct Face: Sendable {
        var file: FontFileReference?
        var name: String
        var weight: UInt16
        var mono: Bool
        var italic: Bool
        var minimum: Float
        var maximum: Float
    }

    #if canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
    private final class Collector {
        var faces: [Face] = []
    }

    /// The callback is synchronous. Copy names and paths while the host owns
    /// them. Fontconfig lists only FcSetSystem, DirectWrite only system faces.
    private struct Index: Sendable {
        let faces: [Face]
        let byName: [String: [Int]]
        private let lease = TextMemory.fonts.track(0)

        init(_ faces: [Face]) {
            self.faces = faces
            byName = Dictionary(grouping: faces.indices, by: { faces[$0].name.lowercased() })
            var bytes = TextMemory.arrayBytes(faces) + TextLayoutLease.mapBytes(byName)
            for face in faces {
                bytes += TextMemory.stringBytes(face.name)
                if let file = face.file { bytes += TextMemory.stringBytes(file.path) }
            }
            for (name, indices) in byName {
                bytes += TextMemory.stringBytes(name) + TextMemory.arrayBytes(indices)
            }
            lease.set(Int64(bytes))
        }

        func defaultFace(in indices: [Int]) -> (file: FontFileReference, monospace: Bool)? {
            func score(_ id: Int) -> (Int, Int) {
                let face = faces[id]
                return (face.italic ? 1 : 0, abs(Int(face.weight) - 400))
            }
            for id in indices.sorted(by: { score($0) < score($1) }) {
                guard let file = faces[id].file else { continue }
                #if os(Linux)
                // Fontconfig can offer a legacy Type 1 file ahead of the
                // OpenType copy. Skip unreadable faces as fontique does.
                guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: file.path), options: .mappedIfSafe),
                      let data = isWOFF2(bytes) ? decodeIfWOFF2(bytes) : bytes,
                      let font = InstalledFontFace(data, index: file.face) else { continue }
                return (file, font.attributes.monospace)
                #else
                return (file, faces[id].mono)
                #endif
            }
            return nil
        }
    }
    private static let directory = WarmSlot<Index>()

    private static func readDirectory() -> Index {
        let collector = Collector()
        let context = Unmanaged.passUnretained(collector).toOpaque()
        rune_desktop_visit_installed_fonts(context) { context, family, path, index, weight, minimum, maximum, italic, mono in
            guard let context, let family, let name = String(validatingCString: family) else { return }
            let file = path.flatMap { String(validatingCString: $0) }.map {
                FontFileReference(path: $0, face: Int(clamping: index))
            }
            let face = Face(file: file, name: name, weight: InstalledFontsRegistry.clampWeight(weight),
                            mono: mono != 0, italic: italic != 0, minimum: minimum, maximum: maximum)
            Unmanaged<Collector>.fromOpaque(context).takeUnretainedValue().faces.append(face)
        }
        return Index(collector.faces)
    }

    static func installed() -> [InstalledFontsRegistry.RawFamily] {
        let index = directory.with(create: readDirectory) { $0 }
        #if os(Linux)
        // Fontconfig spacing describes the measured advances. The font picker
        // uses post.isFixedPitch or the OS/2 PANOSE of the family's default
        // face, even when another face has different spacing. As in fontique,
        // omit families whose font files cannot be opened as SFNT. Map each
        // default face temporarily without filling the shaping cache.
        return index.byName.values.compactMap { indices in
            guard let first = indices.first, let face = index.defaultFace(in: indices) else { return nil }
            var weights: [UInt16] = []
            for id in indices {
                let face = index.faces[id]
                weights.append(face.weight)
                InstalledFontsRegistry.pushWeightRange(into: &weights, min: face.minimum, max: face.maximum)
            }
            return .init(name: index.faces[first].name, monospace: face.monospace, weights: weights)
        }
        #else
        return index.faces.map { face in
            var weights = [face.weight]
            InstalledFontsRegistry.pushWeightRange(into: &weights, min: face.minimum, max: face.maximum)
            return .init(name: face.name, monospace: face.mono, weights: weights)
        }
        #endif
    }
    #endif

    static func trimIdle() {
        #if canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
        directory.evict()
        #endif
    }

    #if canImport(CoreText)
    /// Core Text hides the UI families from descriptor searches. Ask for a
    /// genuine platform UI font, then inspect the files beside its own.
    static func systemFacePaths(_ name: String) -> [String]? {
        var native = name
        for prefix in [".SF NS", ".SF UI", "System Font"] {
            if name.lowercased().hasPrefix(prefix.lowercased()) {
                let rest = name.dropFirst(prefix.count)
                native = prefix + rest.capitalized
                break
            }
        }
        guard let system = AppleSystemFontNames.systemFamily(native) else { return nil }
        guard let ui = CTFontCreateUIFontForLanguage(.system, 14, nil),
              let url = CTFontCopyAttribute(ui, kCTFontURLAttribute) as? URL else { return [] }
        if let suffix = system.suffix {
            // A font name is app input. It must never escape the Fonts folder.
            guard suffix.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else { return [] }
            let stem = url.deletingPathExtension().lastPathComponent
            return [suffix, suffix + "Italic"].compactMap { tail in
                let filename = AppleSystemFontNames.siblingFile(uiStem: stem, suffix: tail)
                let path = url.deletingLastPathComponent().appendingPathComponent(filename).path
                return FileManager.default.fileExists(atPath: path) ? path : nil
            }
        }
        var result = [url.path]
        if let italic = CTFontCreateCopyWithSymbolicTraits(ui, 0, nil, .traitItalic, .traitItalic),
           let second = CTFontCopyAttribute(italic, kCTFontURLAttribute) as? URL, second.path != url.path {
            result.append(second.path)
        }
        return result
    }

    static func appleFallback(_ font: CTFont, scalar: Unicode.Scalar, locale: String) -> String? {
        let name = CTFontCopyFamilyName(font) as String
        guard !AppleSystemFontNames.isLastResort(name) else { return nil }
        let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL
        if SystemFontFallbackRules.isCJK(scalar),
           AppleSystemFontNames.isPingFang(family: name, file: url?.path) {
            for candidate in AppleSystemFontNames.cjkCandidates(family: name, locale: locale) {
                guard let file = DefaultFontFaceCache.shared.resolve(candidate),
                      !AppleSystemFontNames.isPingFang(family: candidate, file: file.path),
                      let data = SystemFontFiles.shared.load(file.path),
                      let face = InstalledFontFace(data, index: file.face),
                      face.countMapped([scalar]) == 1 else { continue }
                return candidate
            }
        }
        // Hidden families have a real URL, but are absent from the public
        // descriptor list. Select the face in that file without scanning it.
        if let url, let face = SystemFontFiles.shared.bestFace(name, paths: [url.path]) {
            DefaultFontFaceCache.shared.insert(name, face)
        }
        return name
    }
    #endif

    static func defaultFace(_ name: String) -> FontFileReference? {
        #if canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
        let index = directory.with(create: readDirectory) { $0 }
        guard let indices = index.byName[name.lowercased()] else { return nil }
        return index.defaultFace(in: indices)?.file
        #elseif canImport(CoreText)
        if let paths = systemFacePaths(name) {
            return SystemFontFiles.shared.bestFace(name, paths: paths)
        }
        guard !AppleSystemFontNames.isHidden(name), !AppleSystemFontNames.isLastResort(name) else { return nil }
        let attrs: [CFString: Any] = [kCTFontFamilyNameAttribute: name]
        let query = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
        let descriptors = (CTFontDescriptorCreateMatchingFontDescriptors(query, nil) as? [CTFontDescriptor]) ?? []
        var paths = [String]()
        for d in descriptors {
            guard let url = CTFontDescriptorCopyAttribute(d, kCTFontURLAttribute) as? URL,
                  let matched = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String,
                  matched.caseInsensitiveCompare(name) == .orderedSame, !paths.contains(url.path) else { continue }
            paths.append(url.path)
        }
        return SystemFontFiles.shared.bestFace(name, paths: paths)
        #elseif os(Android)
        let family = AndroidFontConfig.systemDefault().resolveFamily(name)
        return SystemFontFiles.shared.bestFace(name, paths: family.map(\.path))
        #else
        return nil
        #endif
    }
}

public extension InstalledFamily {
    /// Number of input scalars mapped by this family's default face. Repeated
    /// scalars count repeatedly. A UTF-16 surrogate pair is one Unicode scalar.
    func coverage(_ chars: [Unicode.Scalar]) -> Int? { familyCoverage(name, chars) }
    func coverage(_ text: String) -> Int? { familyCoverage(name, text) }
    func maps(_ scalar: Unicode.Scalar) -> Bool? { familyMaps(name, scalar) }
}

/// Returns nil for an unknown or hidden family, disabled system fonts, or a
/// face without a usable Unicode character map. Never probes a fallback font.
public func familyCoverage(_ family: String, _ chars: [Unicode.Scalar]) -> Int? {
    #if os(WASI)
    return nil
    #else
    let name = family.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !name.hasPrefix("."), systemFontsEnabled(),
          let face = DefaultFontFaceCache.shared.resolve(name),
          let data = SystemFontFiles.shared.load(face.path),
          let font = InstalledFontFace(data, index: face.face) else { return nil }
    return font.countMapped(chars)
    #endif
}

public func familyCoverage(_ family: String, _ text: String) -> Int? {
    familyCoverage(family, Array(text.unicodeScalars))
}

public func familyMaps(_ family: String, _ scalar: Unicode.Scalar) -> Bool? {
    familyCoverage(family, [scalar]).map { $0 > 0 }
}
