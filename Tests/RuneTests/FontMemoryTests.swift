import Foundation
import Testing
@testable import Rune

@Suite("Font and dynamic icon memory accounting")
struct FontMemoryTests {
    private func font(_ name: String) throws -> Data {
        try Data(contentsOf: #require(DefaultFonts.fontURL(named: name)))
    }

    @Test func privateSelectionsChargeOnlyMetadata() throws {
        #expect(TextMemory.fonts.name == "rune.text.fonts")
        #expect(TextMemory.fonts.kind == .heap)
        let config = FontConfig().families("Inter", "Inter").systemFonts(false)
        let bundled = TextSystem(config: config)
        #expect(bundled.fontsGaugeBytes > 0)
        // The Swift bundle includes Plex. Start with Inter alone so that
        // adding the monospaced face really changes the collection.
        let inter = try font("Inter-Regular")
        let plex = try font("IBMPlexMono-Regular")
        let local = TextSystem(config: config.withFont(inter))
        let before = local.fontsGaugeBytes
        #expect(before > 0 && before < inter.count)
        #expect(!local.addFontBytes(plex).isEmpty)
        let after = local.fontsGaugeBytes
        #expect(after > before && after - before < plex.count)
        #expect(local.addFontBytes(Data()).isEmpty)
        #expect(local.fontsGaugeBytes == after)
        #expect(TextMemory.fonts.bytes >= after)
    }

    @Test func sharedFamiliesAreReportedOnceAndWindowAdditionsStayPrivate() throws {
        let inter = try font("Inter-Regular")
        let plex = try font("IBMPlexMono-Regular")
        try FontFamiliesRegistry.withFonts([inter], sans: "Inter", mono: "Inter") {
            let set = try #require(FontFamiliesRegistry.threadOverride?.fontSet)
            let shared = set.fontsGaugeBytes
            #expect(shared > 0 && shared < inter.count)
            let first = TextSystem()
            let second = TextSystem()
            #expect(first.fontsGaugeBytes == 0 && second.fontsGaugeBytes == 0)
            #expect(first.localFontSelection?.names == ["Inter"])
            #expect(second.localFontSelection?.names == ["Inter"])
            #expect(set.fontsGaugeBytes == shared)
            #expect(!first.addFontBytes(plex).isEmpty)
            #expect(first.fontsGaugeBytes > 0 && first.fontsGaugeBytes < plex.count)
            #expect(second.fontsGaugeBytes == 0)
            #expect(set.fontsGaugeBytes == shared)
            #expect(TextMemory.fonts.bytes >= shared + first.fontsGaugeBytes)
        }
    }

    @Test func fileMetadataExcludesMappingsAndFollowsIdleTrim() {
        let files = SystemFontFiles(maxEntries: 128, maxBytes: 128 * 1024 * 1024)
        let large = Data(repeating: 42, count: 256 * 1024)
        files.insert("first.ttf", large)
        let first = files.heapBytes
        #expect(first > 0 && first < large.count)
        #expect(files.mappedFileBytes == large.count)
        let other = SystemFontFiles()
        other.insert("first.ttf", Data([1]))
        #expect(other.heapBytes == first)
        for i in 0..<96 { files.insert("face_\(i).ttf", i.isMultiple(of: 2) ? nil : large) }
        let burst = files.heapBytes
        #expect(burst > first && burst < files.mappedFileBytes)
        files.trimIdle(maxEntries: 0)
        #expect(files.count == 0 && files.mappedFileBytes == 0)
        #expect(files.heapBytes < burst)
        let trimmed = files.heapBytes
        files.trimIdle(maxEntries: 0)
        #expect(files.heapBytes == trimmed)
    }

    @Test func systemListsBelongToTheWindowWhichResolvedThem() {
        let local = TextSystem(config: FontConfig().bundledFonts(false))
        let other = TextSystem(config: FontConfig().bundledFonts(false))
        let before = local.fontsGaugeBytes
        let unchanged = other.fontsGaugeBytes
        let stack = "Custom script family, Custom symbols, sans-serif"
        #expect(local.asyncSystemFonts.needsNames(stack))
        let populated = local.fontsGaugeBytes
        #expect(populated >= before + stack.utf8.count)
        #expect(!local.asyncSystemFonts.needsNames(stack))
        #expect(local.fontsGaugeBytes == populated)
        #expect(other.fontsGaugeBytes == unchanged)
    }

    @Test func trackedFontTablesFollowCacheLifetime() throws {
        let cache = TrakCache()
        let inter = try font("Inter-Regular")
        #expect(cache.heapBytes == 0)
        _ = cache.trak(forFontData: inter)
        let one = cache.heapBytes
        #expect(one > 0 && one < inter.count)
        _ = cache.trak(forFontData: inter)
        #expect(cache.heapBytes == one)
        for index in 1...80 { _ = cache.trak(forFontData: inter, index: index) }
        #expect(cache.heapBytes > one)
        cache.rest()
        #expect(cache.heapBytes == 0)
    }

    @Test func colorFaceHitsAndMissesReleaseTheirRecordsOnClear() {
        var cache = ColorGlyphFaces<Int>()
        let key = ColorGlyphFaceKey(blob: 9, index: 1)
        let failure = ColorGlyphFaceKey(blob: 9, index: 2)
        var opens = 0
        #expect(cache.get(key) { opens += 1; return 44 } == 44)
        #expect(cache.get(key) { opens += 1; return 99 } == 44)
        #expect(cache.get(failure) { opens += 1; return nil } == nil)
        #expect(cache.get(failure) { opens += 1; return 88 } == nil)
        #expect(opens == 2 && cache.count == 2)
        #expect(cache.heapBytes >= 2 * MemoryLayout<(ColorGlyphFaceKey, Int?)>.stride)
        let retained = cache
        cache.clear()
        #expect(cache.heapBytes == 0 && cache.count == 0)
        #expect(retained.count == 2 && retained.heapBytes > 0)
        #expect(cache.get(failure) { opens += 1; return 88 } == 88)
        #expect(opens == 3)
    }

    @Test func dynamicIconsHaveAnIndependentHeapGauge() throws {
        #expect(TextMemory.dynamicIcons.name == "rune.text.dynamic_icons")
        #expect(TextMemory.dynamicIcons.kind == .heap)
        #expect(TextMemory.dynamicIcons !== TextMemory.caches)
        let cache = DynamicIconCache(limits: .init(maxEntries: 64, shrinkMinCapacity: 0))
        for index in 0..<64 {
            _ = try cache.registerParts("tool-\(index)", view: 16, body: #"<path d="M2 8l4 4 8-8"/>"#)
        }
        #expect(cache.gaugeBytes >= cache.bytes && cache.bytes > 0)
        #expect(TextMemory.dynamicIcons.bytes >= cache.gaugeBytes)
        cache.clear()
        #expect(cache.gaugeBytes == 0)
    }
}
