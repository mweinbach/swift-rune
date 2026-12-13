import Foundation
import Testing
@testable import Rune

@Suite("Bounded OpenType feature and shaping caches")
struct ShaperCacheParityTests {
    @Test func tabsAndElementOverridesAreResolvedInOrder() {
        let cache = TextFeatureCache()
        let empty = cache.resolve("")
        #expect(empty.features.isEmpty)
        #expect(empty.ligated == [FontFeature("liga"), FontFeature("clig")])
        #expect(empty.tracked && !empty.stripped)
        #expect(cache.count == 0 && cache.bytes == 0)
        let a = cache.resolve("'tnum' 1")
        let cost = cache.bytes
        let b = cache.resolve("'tnum' 1")
        #expect(cache.count == 1 && cache.bytes == cost)
        #expect(a.features == b.features && a.features == [FontFeature("tnum")])
        #expect(a.ligated == [FontFeature("liga"), FontFeature("clig"), FontFeature("tnum")])
        #expect(a.tracked && !a.stripped)
        let untracked = cache.resolve("'trak' 0, 'ss01' 1")
        #expect(!untracked.tracked && untracked.stripped)
        #expect(untracked.features == [FontFeature("ss01")])
        let element = cache.resolve("'trak' 0, 'tnum' 0", [FontFeature("trak"), FontFeature("tnum")])
        #expect(element.tracked && element.stripped)
        #expect(element.features == [FontFeature("tnum")])
        #expect(element.ligated == nil)
    }

    @Test func malformedCSSStopsTheShaperAtTheFirstError() {
        let cache = TextFeatureCache()
        #expect(cache.resolve("'liga' 65536, 'tnum' 1").features.isEmpty)
        #expect(cache.resolve("'ss01' 1, 'liga' 65536, 'tnum' 1").features == [FontFeature("ss01")])
        // The public Swift authoring parser still recovers valid entries.
        #expect(SpanStyle.parseCSSFeatures("'liga' 65536, 'tnum' 1") == [FontFeature("tnum")])
        let style = TextStyle(size: 14).features("'ss02' 1, 'trak' 0, 'liga' 65536, 'tnum' 1")
        #expect(cache.shapingStyle(style).features == "'ss02' 1")
    }

    @Test func chargeIncludesDynamicKeysAndBypassesOversizedLists() {
        let cache = TextFeatureCache()
        let huge = (1...17).map { String(format: "'ss%02d' 1", $0) }.joined(separator: ", ")
        #expect(cache.resolve(huge).features.count == 17)
        #expect(cache.count == 0 && cache.bytes == 0)
        let padding = String(repeating: " ", count: 4096)
        #expect(cache.resolve(padding + "'kern' off").features == [FontFeature("kern", 0)])
        #expect(cache.count == 0 && cache.bytes == 0)
        for i in 0..<200 {
            let feature = "'ss01' " + String(i)
            #expect(cache.resolve(feature).features == [FontFeature("ss01", UInt16(i))])
            #expect(cache.bytes <= 4096 && cache.count <= 32)
        }
        #expect(cache.count > 0 && cache.bytes > 0)
        cache.clear()
        #expect(cache.count == 0 && cache.bytes == 0)
    }

    @Test func softTrimKeepsFeaturesWarmAndRestReleasesThem() {
        let system = TextSystem()
        let style = TextStyle(size: 14).features("'tnum' 1")
        let shaped = system.layoutRich("0123456789", style: style)
        system.endCommit()
        #expect(TextMemory.shaper.name == "rune.text.shaper")
        #expect(TextMemory.shaper.kind == .heap)
        #expect(TextMemory.shaper.bytes > 0)
        #expect(system.featureCache.count == 1)
        #expect(shaped.shaped.size.x > 0)
        system.trimUnused()
        #expect(system.featureCache.count == 1)
        system.rest()
        #expect(system.featureCache.count == 0 && system.featureCache.bytes == 0)
        _ = system.layoutRich("another", style: style)
        #expect(system.featureCache.count == 1)
        system.releaseHidden()
        #expect(system.featureCache.count == 0)
    }
}
