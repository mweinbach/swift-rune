import Foundation
import Testing
@testable import Rune

@Suite("Installed family cmap and fallback caches")
struct InstalledFontCoverageTests {
    private func words(_ values: UInt16...) -> [UInt8] {
        values.flatMap { value in withUnsafeBytes(of: value.bigEndian) { Array($0) } }
    }

    private func longs(_ values: UInt32...) -> [UInt8] {
        values.flatMap { value in withUnsafeBytes(of: value.bigEndian) { Array($0) } }
    }

    private func cmap4() -> [UInt8] {
        // A maps through delta to glyph 1. B and C map through the glyph array,
        // with a zero entry for B. End code ffff is the required sentinel.
        let table = words(4, 44, 0, 6, 4, 1, 2, 65, 67, 65535, 0, 65, 66, 65535,
                          0xffc0, 1, 1, 0, 4, 0, 0, 5)
        return longs(1, 0x00030001, 12) + table
    }

    private func cmap12() -> [UInt8] {
        longs(1, 0x0003000a, 12, 0x000c0000, 40, 0, 2,
              88, 90, 0, 0x1f681, 0x1f681, 9)
    }

    private func collection() -> Data {
        let a = cmap4(), b = cmap12()
        let header = longs(0x74746366, 0x00010000, 2, 20, 48)
        func face(_ offset: Int, _ count: Int) -> [UInt8] {
            longs(0x00010000, 0x00010010, 0, 0x636d6170, 0, UInt32(offset), UInt32(count))
        }
        var result = Data(header)
        result.append(contentsOf: face(76, a.count))
        result.append(contentsOf: face(76 + a.count, b.count))
        result.append(contentsOf: a)
        result.append(contentsOf: b)
        return result
    }

    @Test func unicodeCmapsRespectCollectionIndexAndNotdef() throws {
        let data = collection()
        #expect(InstalledFontFace.count(data) == 2)
        let first = try #require(InstalledFontFace(data, index: 0))
        let second = try #require(InstalledFontFace(data, index: 1))
        #expect(first.countMapped(Array("AABC".unicodeScalars)) == 3)
        #expect(first.countMapped(["A", "X", "🚁"]) == 1)
        #expect(first.countMapped(["B", "🚁"]) == 0)
        #expect(second.countMapped(["X", "Y", "Z", "🚁"]) == 3)
        #expect(second.countMapped(["A", "B", "C", "X"]) == 0)
        #expect(second.countMapped([]) == 0)
        #expect(InstalledFontFace(data, index: 2) == nil)
        #expect(InstalledFontFace(data, index: -1) == nil)
    }

    @Test func malformedTablesAreBounded() {
        let source = collection()
        for size in 0..<source.count {
            let data = source.prefix(size)
            #expect(InstalledFontFace(data, index: 1) == nil)
        }
        for index in source.indices {
            var data = source
            data[index] = 0xff
            for face in 0..<2 {
                _ = InstalledFontFace(data, index: face)?.countMapped(["A", "B", "🚁"])
            }
        }
        var invalid = source
        invalid.replaceSubrange(12..<16, with: longs(UInt32.max))
        #expect(InstalledFontFace(invalid, index: 0) == nil)
        invalid = source
        invalid.replaceSubrange(84..<88, with: longs(UInt32.max))
        #expect(InstalledFontFace(invalid, index: 0)?.countMapped(["A"]) == nil)
    }

    @Test func fileAndDirectoryBudgetsIncludeFailures() {
        let cache = SystemFontFiles(maxEntries: 3, maxBytes: 32)
        cache.insert("x", Data([1, 2]))
        cache.insert("y", nil)
        cache.insert("z", Data(repeating: 3, count: 5))
        #expect(cache.mappedFileBytes == 7)
        #expect(cache.cached("y") != nil)
        #expect(cache.cached("y")?.value == nil)
        let retained = cache.cached("x")?.value
        cache.insert("w", Data([4]))
        #expect(cache.count == 3)
        #expect(cache.cached("x") == nil)
        #expect(retained == Data([1, 2]))
        #expect(cache.mappedFileBytes == 6)
        cache.trimIdle(maxEntries: 2, maxBytes: 3)
        #expect(cache.count == 1)
        #expect(cache.cached("w")?.value == Data([4]))
        cache.insert("oversized", Data(repeating: 0, count: 32))
        #expect(cache.cached("oversized") == nil)
        let faces = DefaultFontFaceCache(maxEntries: 2, maxBytes: 14)
        faces.insert("a", FontFileReference(path: "one", face: 0))
        faces.insert("b", nil)
        #expect(faces.cached("A")?.value?.path == "one")
        faces.insert("c", FontFileReference(path: "three", face: 0))
        #expect(faces.count == 2)
        #expect(faces.cached("A") == nil)
        #expect(faces.bytes == 7)
        faces.insert("long-name", FontFileReference(path: "oversized", face: 0))
        #expect(faces.count == 2)
    }

    #if !os(WASI)
    @Test func bundledNamesSelectRegularFaceAndMonoMetadata() throws {
        let regular = try #require(DefaultFonts.fontURL(named: "Inter-Regular")).path
        let medium = try #require(DefaultFonts.fontURL(named: "Inter-SemiBold")).path
        let mono = try #require(DefaultFonts.fontURL(named: "IBMPlexMono-Regular")).path
        let files = SystemFontFiles()
        let inter = try #require(files.bestFace("inter", paths: [mono, medium, regular]))
        #expect(inter == FontFileReference(path: regular, face: 0))
        let fixed = try #require(files.bestFace("IBM Plex Mono", paths: [medium, mono]))
        #expect(fixed.path == mono)
        let data = try #require(files.load(mono))
        let face = try #require(InstalledFontFace(data, index: 0))
        #expect(face.attributes.monospace)
        #expect(face.attributes.weight == 400)
        #expect(face.countMapped(Array("abcdefghijklmnopqrstuvwxyz".unicodeScalars)) == 26)
        #expect(files.count == 3)
    }
    #endif

    #if os(Linux) && canImport(CRuneDesktopText)
    @Test func fontPickerUsesTheDefaultFacesFixedPitchFlag() throws {
        guard systemFontsEnabled() else { return }
        let families = installedFamilies()
        for family in families {
            let file = try #require(InstalledFontDirectory.defaultFace(family.name))
            let bytes = try Data(contentsOf: URL(fileURLWithPath: file.path), options: .mappedIfSafe)
            let data = try isWOFF2(bytes) ? #require(decodeIfWOFF2(bytes)) : bytes
            let face = try #require(InstalledFontFace(data, index: file.face))
            #expect(family.monospace == face.attributes.monospace, "Fixed pitch for \(family.name)")
        }
    }
    #endif

    @Test func installedFamilyQueriesReflectTheDefaultFace() throws {
        #expect(familyCoverage("   ", "") == nil)
        #expect(familyCoverage("missing-Rune-test-font", "A") == nil)
        #expect(familyMaps("missing-Rune-test-font", "a") == nil)
        #if os(Linux) || os(Windows) || canImport(CoreText)
        guard systemFontsEnabled() else { return }
        let names = installedFamilies()
        #expect(!names.isEmpty)
        #expect(names.allSatisfy { !$0.weights.isEmpty && $0.weights == Array(Set($0.weights)).sorted() })
        let latin = try #require(names.first { $0.maps("A") == true })
        #expect(latin.coverage([]) == 0)
        #expect(latin.coverage("AAA") == 3)
        #expect(familyMaps(latin.name.uppercased(), "A") == true)
        #expect(latin.coverage(["A", "\u{10FFFF}"]) == 1)
        #expect(names.contains { $0.monospace })
        #endif
    }
}
