// Port of upstream `crates/rune-text/src/fonts/aliases.rs` (commit e642c7d9e, #2941):
// Localized and alternate OpenType `name`-table family-name aliases (IDs 16, 21, and 1)
// plus unambiguous platform-resolved aliases, with canonical family names taking precedence.

import Foundation

/// Maps lowercase localized or alternate family names to the canonical family name registered
/// in the font collection (`rune_text::fonts::aliases::FamilyAliases`).
public struct FamilyAliases: Sendable, Equatable {
    private var canonicalByLower: [String: String] = [:]
    private var byLower: [String: String] = [:]

    var heapBytes: Int {
        func table(_ names: [String: String]) -> Int {
            names.reduce(TextLayoutLease.mapBytes(names)) { bytes, pair in
                bytes + TextMemory.stringBytes(pair.key) + TextMemory.stringBytes(pair.value)
            }
        }
        return table(canonicalByLower) + table(byLower)
    }

    public init() {}

    public var isEmpty: Bool {
        byLower.isEmpty && canonicalByLower.isEmpty
    }

    /// Number of non-canonical alias entries currently indexed.
    public var aliasCount: Int {
        byLower.count
    }

    /// Records every face contained in an SFNT (`.ttf`/`.otf`) or TrueType Collection (`.ttc`)
    /// binary blob, indexing localized names from OpenType `name` table IDs 16, 21, and 1.
    /// Returns the list of canonical family names discovered across the blob's faces.
    @discardableResult
    public mutating func recordFontData(_ data: Data) -> [String] {
        guard let data = decodeIfWOFF2(data) else { return [] }
        let faces = Self.extractFaces(from: data)
        var canonicals: [String] = []
        canonicals.reserveCapacity(faces.count)
        for face in faces {
            let canonical = face.canonical
            let canonicalLower = canonical.lowercased()
            if canonicalByLower[canonicalLower] == nil {
                canonicalByLower[canonicalLower] = canonical
            }
            if !canonicals.contains(canonical) {
                canonicals.append(canonical)
            }
            recordExtractedFace(face, canonical: canonical, canonicalLower: canonicalLower)
        }
        return canonicals
    }

    /// Records localized names for face `faceIndex` inside `data`, aliasing them to `canonical`.
    public mutating func recordFaceNames(data: Data, faceIndex: Int = 0, canonical: String) {
        let trimmedCanonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCanonical.isEmpty else { return }
        let canonicalLower = trimmedCanonical.lowercased()
        if canonicalByLower[canonicalLower] == nil {
            canonicalByLower[canonicalLower] = trimmedCanonical
        }
        guard let data = decodeIfWOFF2(data),
              let face = Self.extractFace(from: data, index: faceIndex) else { return }
        recordExtractedFace(face, canonical: trimmedCanonical, canonicalLower: canonicalLower)
    }

    /// Records `requested` as an alias for the sole canonical family in `addedCanonicalFamilies`
    /// when `requested` does not already resolve directly or through an existing alias
    /// (for platform-level aliases such as fontconfig or Android `<alias>` rules).
    @discardableResult
    public mutating func recordRequested(_ requested: String, addedCanonicalFamilies: [String]) -> Bool {
        let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, resolveCanonical(trimmed) == nil else { return false }
        var unique: [String] = []
        for fam in addedCanonicalFamilies where !fam.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !unique.contains(where: { $0.lowercased() == fam.lowercased() }) {
                unique.append(fam)
            }
        }
        guard unique.count == 1 else { return false }
        let canonical = unique[0]
        let canonicalLower = canonical.lowercased()
        if canonicalByLower[canonicalLower] == nil {
            canonicalByLower[canonicalLower] = canonical
        }
        return insert(alias: trimmed, canonical: canonical, canonicalLower: canonicalLower)
    }

    /// Resolves `name` to a registered canonical family name (checking direct canonical names first,
    /// then localized/alternate aliases), or `nil` when `name` is unknown.
    public func resolveCanonical(_ name: String) -> String? {
        let key = name.lowercased()
        if let canonical = canonicalByLower[key] {
            return canonical
        }
        return byLower[key]
    }

    /// Returns the canonical name registered for `name` when `name` is an alias not directly
    /// registered as a canonical family, or `name` itself otherwise.
    public func resolveName(_ name: String) -> String {
        let key = name.lowercased()
        if let canonical = canonicalByLower[key] {
            return canonical
        }
        return byLower[key] ?? name
    }

    /// Rewrites any aliased family names in `candidates` to their canonical names.
    public func resolveCandidates(_ candidates: [String]) -> [String] {
        guard !byLower.isEmpty || !canonicalByLower.isEmpty else { return candidates }
        return candidates.map { resolveName($0) }
    }

    /// Merges `other` on top of `self` (used when layering thread-scoped font overrides over
    /// process-wide registered fonts). Canonical names in `other` always win over aliases in `self`.
    public mutating func merge(_ other: FamilyAliases) {
        for (k, v) in other.canonicalByLower {
            canonicalByLower[k] = v
        }
        for (k, v) in other.byLower where canonicalByLower[k] == nil {
            byLower[k] = v
        }
    }

    private mutating func recordExtractedFace(
        _ face: ExtractedFaceNames,
        canonical: String,
        canonicalLower: String
    ) {
        let hasTypographic = !face.typographicNames.isEmpty
        for name in face.typographicNames {
            _ = insert(alias: name, canonical: canonical, canonicalLower: canonicalLower)
        }
        for name in face.wwsNames {
            _ = insert(alias: name, canonical: canonical, canonicalLower: canonicalLower)
        }
        // Legacy ID 1: always read when ID 16 is absent (matching `fontique`'s family selection),
        // and also on base faces whose ID 1 carries the canonical family name without a subfamily
        // suffix (for fonts that set ID 16 only in English and put localized names in ID 1).
        let includeID1 = !hasTypographic || face.familyNames.contains { $0.lowercased() == canonicalLower }
        if includeID1 {
            for name in face.familyNames {
                _ = insert(alias: name, canonical: canonical, canonicalLower: canonicalLower)
            }
        }
    }

    @discardableResult
    private mutating func insert(alias: String, canonical: String, canonicalLower: String) -> Bool {
        let key = alias.lowercased()
        if key.isEmpty || key == canonicalLower || byLower[key] != nil {
            return false
        }
        byLower[key] = canonical
        return true
    }

    // MARK: - OpenType SFNT / TTC `name` Table Parser

    private struct NameEntry {
        var platformID: UInt16
        var encodingID: UInt16
        var languageID: UInt16
        var value: String
    }

    private struct ExtractedFaceNames {
        var canonical: String
        var typographicNames: [String]
        var wwsNames: [String]
        var familyNames: [String]
    }

    private static let nameIDFamily: UInt16 = 1
    private static let nameIDTypographicFamily: UInt16 = 16
    private static let nameIDWWSFamily: UInt16 = 21

    private static func extractFaces(from data: Data) -> [ExtractedFaceNames] {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes.count >= 12 else { return [] }
            let tag = readUInt32BE(bytes, at: 0)
            if tag == 0x74746366 /* 'ttcf' */ {
                guard bytes.count >= 16 else { return [] }
                let count = Int(clamping: readUInt32BE(bytes, at: 8))
                guard count > 0, count <= 1024 else { return [] }
                let (headerEnd, of) = 12.addingReportingOverflow(count * 4)
                guard !of, headerEnd <= bytes.count else { return [] }
                var faces: [ExtractedFaceNames] = []
                faces.reserveCapacity(count)
                for i in 0..<count {
                    let faceOffset = Int(clamping: readUInt32BE(bytes, at: 12 + i * 4))
                    if let parsed = parseFace(bytes, faceOffset: faceOffset) {
                        faces.append(parsed)
                    }
                }
                return faces
            } else {
                if let parsed = parseFace(bytes, faceOffset: 0) {
                    return [parsed]
                }
                return []
            }
        }
    }

    static func canonicalFamily(in data: Data, index: Int) -> String? {
        extractFace(from: data, index: index)?.canonical
    }

    private static func extractFace(from data: Data, index: Int) -> ExtractedFaceNames? {
        guard index >= 0 else { return nil }
        return data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes.count >= 12 else { return nil }
            let tag = readUInt32BE(bytes, at: 0)
            if tag == 0x74746366 /* 'ttcf' */ {
                guard bytes.count >= 16 else { return nil }
                let count = Int(clamping: readUInt32BE(bytes, at: 8))
                guard count <= 1024, index < count else { return nil }
                let (recEnd, of) = 12.addingReportingOverflow((index + 1) * 4)
                guard !of, recEnd <= bytes.count else { return nil }
                let faceOffset = Int(clamping: readUInt32BE(bytes, at: 12 + index * 4))
                return parseFace(bytes, faceOffset: faceOffset)
            } else {
                guard index == 0 else { return nil }
                return parseFace(bytes, faceOffset: 0)
            }
        }
    }

    private static func parseFace(_ bytes: UnsafeBufferPointer<UInt8>, faceOffset: Int) -> ExtractedFaceNames? {
        guard faceOffset >= 0, faceOffset <= bytes.count - 12 else { return nil }
        let sfntVersion = readUInt32BE(bytes, at: faceOffset)
        guard sfntVersion == 0x0001_0000 || sfntVersion == 0x4F54_544F /* 'OTTO' */
            || sfntVersion == 0x7472_7565 /* 'true' */ || sfntVersion == 0x7479_7031 /* 'typ1' */ else {
            return nil
        }
        let numTables = Int(readUInt16BE(bytes, at: faceOffset + 4))
        guard numTables > 0, numTables <= 512 else { return nil }
        let (dirBytes, mulOF) = numTables.multipliedReportingOverflow(by: 16)
        guard !mulOF else { return nil }
        let (dirEnd, addOF) = (faceOffset + 12).addingReportingOverflow(dirBytes)
        guard !addOF, dirEnd <= bytes.count else { return nil }

        var nameOffset = 0
        var nameLength = 0
        var foundName = false
        for i in 0..<numTables {
            let rec = faceOffset + 12 + i * 16
            if readUInt32BE(bytes, at: rec) == 0x6E61_6D65 /* 'name' */ {
                nameOffset = Int(clamping: readUInt32BE(bytes, at: rec + 8))
                nameLength = Int(clamping: readUInt32BE(bytes, at: rec + 12))
                foundName = true
                break
            }
        }
        guard foundName, nameLength >= 6, nameOffset >= 0 else { return nil }
        let (nameEnd, endOF) = nameOffset.addingReportingOverflow(nameLength)
        guard !endOF, nameEnd <= bytes.count else { return nil }

        let format = readUInt16BE(bytes, at: nameOffset)
        guard format == 0 || format == 1 else { return nil }
        let count = Int(readUInt16BE(bytes, at: nameOffset + 2))
        let storageOffset = Int(readUInt16BE(bytes, at: nameOffset + 4))
        guard storageOffset <= nameLength else { return nil }
        let (recordsBytes, rMulOF) = count.multipliedReportingOverflow(by: 12)
        guard !rMulOF, 6 + recordsBytes <= nameLength else { return nil }

        var id16: [NameEntry] = []
        var id21: [NameEntry] = []
        var id1: [NameEntry] = []

        for i in 0..<count {
            let rec = nameOffset + 6 + i * 12
            let platformID = readUInt16BE(bytes, at: rec)
            let encodingID = readUInt16BE(bytes, at: rec + 2)
            let languageID = readUInt16BE(bytes, at: rec + 4)
            let nameID = readUInt16BE(bytes, at: rec + 6)
            guard nameID == nameIDFamily || nameID == nameIDTypographicFamily || nameID == nameIDWWSFamily else {
                continue
            }
            let strLen = Int(readUInt16BE(bytes, at: rec + 8))
            let strOff = Int(readUInt16BE(bytes, at: rec + 10))
            guard strLen > 0 else { continue }
            let (relStart, sOF) = storageOffset.addingReportingOverflow(strOff)
            guard !sOF else { continue }
            let (relEnd, eOF) = relStart.addingReportingOverflow(strLen)
            guard !eOF, relEnd <= nameLength else { continue }
            guard let decoded = decodeNameString(
                bytes,
                start: nameOffset + relStart,
                length: strLen,
                platformID: platformID,
                encodingID: encodingID
            ) else { continue }
            guard !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let entry = NameEntry(
                platformID: platformID,
                encodingID: encodingID,
                languageID: languageID,
                value: decoded
            )
            switch nameID {
            case nameIDTypographicFamily: id16.append(entry)
            case nameIDWWSFamily: id21.append(entry)
            case nameIDFamily: id1.append(entry)
            default: break
            }
        }

        // Canonical family name matches `fontique`: English-or-first ID 16, else English-or-first ID 1.
        guard let canonical = selectCanonical(id16) ?? selectCanonical(id1) else {
            return nil
        }
        return ExtractedFaceNames(
            canonical: canonical,
            typographicNames: id16.map(\.value),
            wwsNames: id21.map(\.value),
            familyNames: id1.map(\.value)
        )
    }

    private static func selectCanonical(_ entries: [NameEntry]) -> String? {
        guard !entries.isEmpty else { return nil }
        // Prefer Windows en-US (platform 3, lang 0x0409) or English primary lang (lang & 0xFF == 0x09)
        if let hit = entries.first(where: { $0.platformID == 3 && $0.languageID == 0x0409 }) {
            return hit.value
        }
        if let hit = entries.first(where: { $0.platformID == 3 && ($0.languageID & 0x00FF) == 0x0009 }) {
            return hit.value
        }
        // Then Mac English (platform 1, lang 0) or Unicode platform 0
        if let hit = entries.first(where: { $0.platformID == 1 && $0.languageID == 0 }) {
            return hit.value
        }
        if let hit = entries.first(where: { $0.platformID == 0 }) {
            return hit.value
        }
        return entries.first?.value
    }

    private static func decodeNameString(
        _ bytes: UnsafeBufferPointer<UInt8>,
        start: Int,
        length: Int,
        platformID: UInt16,
        encodingID: UInt16
    ) -> String? {
        // Unicode (platform 0) or Windows UTF-16BE (platform 3, encoding 0/1/10)
        if platformID == 0 || (platformID == 3 && (encodingID == 0 || encodingID == 1 || encodingID == 10)) {
            guard length % 2 == 0 else { return nil }
            let unitCount = length / 2
            var units: [UInt16] = []
            units.reserveCapacity(unitCount)
            for i in 0..<unitCount {
                let p = start + i * 2
                units.append((UInt16(bytes[p]) << 8) | UInt16(bytes[p + 1]))
            }
            return String(decoding: units, as: UTF16.self)
        }
        // Macintosh Roman (platform 1, encoding 0)
        if platformID == 1 && encodingID == 0 {
            var scalars = String.UnicodeScalarView()
            scalars.reserveCapacity(length)
            for i in 0..<length {
                let b = bytes[start + i]
                if b < 0x80 {
                    scalars.append(UnicodeScalar(UInt32(b))!)
                } else {
                    scalars.append(macRomanHigh[Int(b - 0x80)])
                }
            }
            return String(scalars)
        }
        return nil
    }

    private static let macRomanHigh: [UnicodeScalar] = [
        "\u{00C4}", "\u{00C5}", "\u{00C7}", "\u{00C9}", "\u{00D1}", "\u{00D6}", "\u{00DC}", "\u{00E1}",
        "\u{00E0}", "\u{00E2}", "\u{00E4}", "\u{00E3}", "\u{00E5}", "\u{00E7}", "\u{00E9}", "\u{00E8}",
        "\u{00EA}", "\u{00EB}", "\u{00ED}", "\u{00EC}", "\u{00EE}", "\u{00EF}", "\u{00F1}", "\u{00F3}",
        "\u{00F2}", "\u{00F4}", "\u{00F6}", "\u{00F5}", "\u{00FA}", "\u{00F9}", "\u{00FB}", "\u{00FC}",
        "\u{2020}", "\u{00B0}", "\u{00A2}", "\u{00A3}", "\u{00A7}", "\u{2022}", "\u{00B6}", "\u{00DF}",
        "\u{00AE}", "\u{00A9}", "\u{2122}", "\u{00B4}", "\u{00A8}", "\u{2260}", "\u{00C6}", "\u{00D8}",
        "\u{221E}", "\u{00B1}", "\u{2264}", "\u{2265}", "\u{00A5}", "\u{00B5}", "\u{2202}", "\u{2211}",
        "\u{220F}", "\u{03C0}", "\u{222B}", "\u{00AA}", "\u{00BA}", "\u{03A9}", "\u{00E6}", "\u{00F8}",
        "\u{00BF}", "\u{00A1}", "\u{00AC}", "\u{221A}", "\u{0192}", "\u{2248}", "\u{2206}", "\u{00AB}",
        "\u{00BB}", "\u{2026}", "\u{00A0}", "\u{00C0}", "\u{00C3}", "\u{00D5}", "\u{0152}", "\u{0153}",
        "\u{2013}", "\u{2014}", "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}", "\u{00F7}", "\u{25CA}",
        "\u{00FF}", "\u{0178}", "\u{2044}", "\u{20AC}", "\u{2039}", "\u{203A}", "\u{FB01}", "\u{FB02}",
        "\u{2021}", "\u{00B7}", "\u{201A}", "\u{201E}", "\u{2030}", "\u{00C2}", "\u{00CA}", "\u{00C1}",
        "\u{00CB}", "\u{00C8}", "\u{00CD}", "\u{00CE}", "\u{00CF}", "\u{00CC}", "\u{00D3}", "\u{00D4}",
        "\u{F8FF}", "\u{00D2}", "\u{00DA}", "\u{00DB}", "\u{00D9}", "\u{0131}", "\u{02C6}", "\u{02DC}",
        "\u{00AF}", "\u{02D8}", "\u{02D9}", "\u{02DA}", "\u{00B8}", "\u{02DD}", "\u{02DB}", "\u{02C7}",
    ]

    @inline(__always)
    private static func readUInt16BE(_ b: UnsafeBufferPointer<UInt8>, at offset: Int) -> UInt16 {
        (UInt16(b[offset]) << 8) | UInt16(b[offset + 1])
    }

    @inline(__always)
    private static func readUInt32BE(_ b: UnsafeBufferPointer<UInt8>, at offset: Int) -> UInt32 {
        (UInt32(b[offset]) << 24)
            | (UInt32(b[offset + 1]) << 16)
            | (UInt32(b[offset + 2]) << 8)
            | UInt32(b[offset + 3])
    }
}

/// Process-wide localized font family alias table populated whenever fonts are registered.
public enum FamilyAliasesRegistry: Sendable {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        private let lease = TextMemory.fonts.track(0)
        var aliases = FamilyAliases() {
            didSet { lease.set(Int64(aliases.heapBytes)) }
        }
    }

    private static let storage = Storage()

    @discardableResult
    public static func recordFontData(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        return storage.lock.withLock {
            storage.aliases.recordFontData(data)
        }
    }

    @discardableResult
    public static func recordRequested(_ requested: String, addedCanonicalFamilies: [String]) -> Bool {
        storage.lock.withLock {
            storage.aliases.recordRequested(requested, addedCanonicalFamilies: addedCanonicalFamilies)
        }
    }

    public static func resolveName(_ name: String) -> String {
        storage.lock.withLock {
            storage.aliases.resolveName(name)
        }
    }

    public static func resolveCanonical(_ name: String) -> String? {
        storage.lock.withLock {
            storage.aliases.resolveCanonical(name)
        }
    }

    public static func resolveCandidates(_ candidates: [String]) -> [String] {
        storage.lock.withLock {
            storage.aliases.resolveCandidates(candidates)
        }
    }

    public static func snapshot() -> FamilyAliases {
        storage.lock.withLock { storage.aliases }
    }
}
