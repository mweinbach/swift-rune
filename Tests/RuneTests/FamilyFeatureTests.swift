// rune-text/src/fonts/family_features_tests.rs
// rune/src/runtime/tests/span_styles.rs
import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Family-specific OpenType features", .serialized)
struct FamilyFeatureTests {
    @Test func normalizationAndCacheKeys() {
        #expect(normalizeFamilyFeatureKey("  ' Inter ' ") == "inter")
        #expect(normalizeFamilyFeatureKey("\"ТЕСТ\"") == "тест")
        #expect(normalizeFamilyFeatureKey("  \"  \"") == nil)
        #expect(normalizeFamilyFeatureKey("Unclosed'") == "unclosed'")
        let parsed = buildFamilyFeatureMap([
            ("Inter", "kern=0"), (" ", "'zero' 0"), ("IBM Plex Mono", "'tnum' 1"),
            ("'Inter'", "ss01=0,'zero' 1, 'ss01' on"), ("ibm plex mono", "")
        ])
        #expect(parsed == ["inter": [FontFeature("ss01"), FontFeature("zero")]])
        #expect(normalizeFeatureList([FontFeature("short"), FontFeature("ss01"), FontFeature("SS01"),
                                      FontFeature("ss01", 0)]) == [FontFeature("ss01", 0), FontFeature("SS01")])
        #expect(mixFamilyFeatures(123456, [:]) == 123456)
        #expect(mixFamilyFeatures(123456, parsed) != 123456)
        var more = parsed
        more["ibm plex mono"] = [FontFeature("zero", 0)]
        let reversed = FamilyFeatureMap(uniqueKeysWithValues: more.reversed().map { ($0.key, $0.value) })
        #expect(mixFamilyFeatures(123456, reversed) == mixFamilyFeatures(123456, more))
        #expect(mixFamilyFeatures(123456, parsed) != mixFamilyFeatures(123456, more))
        #if _pointerBitWidth(_64)
        // Generated from KeyHasher and family_features_map_hash at e2efa0e02.
        #expect(familyFeaturesMapHash(parsed) == 0x6983ab70160e9ea2)
        #expect(mixFamilyFeatures(123456, parsed) == 0x2935553f72385330)
        #expect(mixFamilyFeatures(123456, more) == 0x98d492bed3f6241a)
        more["ééé 東京 абвд"] = [FontFeature("liga", 0), FontFeature("trak"), FontFeature("cv01", 42)]
        #expect(mixFamilyFeatures(123456, more) == 0xcf277bd4f45c9705)
        #endif
    }

    @Test func changesAffectTextAndLazyASCIICachesOnlyOnEffectiveUpdate() {
        let plain = TextStyle(size: 16)
        let system = TextSystem(config: FontConfig().systemFonts(false).families("Inter", "Inter"))
        let epoch = system.textEpoch, fontEpoch = system.currentFontEpoch
        let before = system.paragraphStyleKey(plain, scale: 1)
        _ = system.asciiLine(style: plain, scale: 1)
        #expect(system.familyFeaturesHash == 0)
        #expect(system.setFamilyFeatures("Inter", "'ss01' 1, 'zero' 1"))
        let enabled = system.textEpoch
        #expect(epoch != enabled)
        #expect(fontEpoch != system.currentFontEpoch)
        #expect(system.familyFeaturesHash != 0)
        #expect(!system.setFamilyFeatures("  INTER ", "ss01=1,zero=1"))
        #expect(system.textEpoch == enabled)
        #expect(!system.clearFamilyFeatures("garbage"))
        #expect(system.paragraphStyleKey(plain, scale: 1) != before)
        _ = system.asciiLine(style: plain, scale: 1)
        #expect(system.paragraphState.lock.withLock { system.paragraphState.ascii[before] == nil })
        #expect(system.clearFamilyFeatures("Inter"))
        #expect(system.textEpoch != enabled)
        #expect(system.familyFeaturesHash == 0)
    }

    @Test func threadChoicesAreScopedAndDoNotAffectIsolatedCollections() {
        let outer = FamilyFeaturesRegistry.chosen
        withFontFamilies(sans: "Inter", mono: "IBM Plex Mono") {
            clearFamilyFeatures()
            let start = FontFamiliesRegistry.currentEpoch()
            let follower = TextSystem()
            let isolated = TextSystem(config: FontConfig().familyFeatures("Inter", "'ss02' 1"))
            setFamilyFeatures("Inter", "'ss01' 1")
            #expect(FontFamiliesRegistry.currentEpoch() != start)
            #expect(follower.followFamilyFeatures())
            #expect(follower.familyFeatures("inter") == [FontFeature("ss01")])
            #expect(!follower.followFamilyFeatures())
            #expect(!isolated.followFamilyFeatures())
            #expect(isolated.familyFeatures("Inter") == [FontFeature("ss02")])
            withFontFamilies(sans: "Inter", mono: "Inter") {
                setFamilyFeatures("Inter", "'zero' 1")
                #expect(follower.followFamilyFeatures())
                #expect(follower.familyFeatures("inter") == [FontFeature("zero")])
            }
            setAllFamilyFeatures([("IBM Plex Mono", "tnum=1")])
            #expect(follower.followFamilyFeatures())
            #expect(follower.familyFeatures("Inter").isEmpty)
            #expect(follower.familyFeatures("IBM Plex Mono") == [FontFeature("tnum")])
            clearFamilyFeatures()
            #expect(follower.followFamilyFeatures())
            #expect(follower.familyFeaturesMap.isEmpty)
        }
        #expect(FamilyFeaturesRegistry.chosen.map == outer.map)
        #expect(FamilyFeaturesRegistry.chosen.epoch == outer.epoch)
    }

    @Test func opticalFallbackScaleAppliesOnlyToUnrequestedFamilies() throws {
        #expect(OpticalFontScale.sanitize(.infinity) == nil)
        #expect(OpticalFontScale.sanitize(.nan) == nil)
        #expect(OpticalFontScale.sanitize(0) == nil)
        #expect(OpticalFontScale.sanitize(1.0005) == nil)
        #expect(OpticalFontScale.sanitize(0.1) == 0.5)
        #expect(OpticalFontScale.sanitize(9) == 2.5)
        var faces = LocalFontSelection()
        faces.familyFeatureDefaults = buildFamilyFeatureMap([("Inter", "'zero' 1, 'ss01' 1")])
        let settings = try #require(ResolvedFamilySettings(selection: faces, stack: "'Inter', System",
            base: "ss01=0", scales: ["inter": 0.75, "system": 1.12, "nirmala ui": 1.25]))
        #expect(settings.settings(for: "Inter").1 == 1)
        #expect(settings.settings(for: "System").1 == 1)
        #expect(settings.settings(for: "Nirmala UI").1 == 1.25)
        #expect(settings.settings(for: "Nirmala UI").0 == nil)
        #expect(settings.settings(for: "Inter").0 == "zero=1,ss01=0")
    }

    @Test func mergedTransactionsPreserveFamilyUpdateOrder() {
        var first = Tx()
        first.setFamilyFeatures("Inter", "zero")
        first.setFamilyFeatures(" ", "ss01")
        var second = Tx()
        second.clearFamilyFeatures("INTER")
        second.setFamilyFeatureList("IBM Plex Mono", [FontFeature("liga", 0), FontFeature("liga")])
        first.merge(second)
        #expect(first.familyFeatureUpdates.map(\.key) == ["inter", "inter", "ibm plex mono"])
        #expect(first.familyFeatureUpdates.map(\.features) == [[FontFeature("zero")], [], [FontFeature("liga")]])
    }

    #if os(macOS) || os(iOS) || os(Linux) || os(Windows)
    private func mask(_ rt: Runtime<Int>, _ key: String, _ byte: Int) throws -> [UInt8] {
        let node = try #require(rt.flatNodes.first { $0.key == key })
        let box = try #require(rt.nodeTextLayouts[node.nodeId]?.box)
        let shaped = rt.textSystem.glyphsForCommittedLabel(box).shaped
        let glyph = try #require(shaped.glyphs.first { $0.utf8Offset == byte })
        // A split run may have a larger transparent gutter. Compare
        // every column from first to last ink, retaining internal gaps.
        let mask = try #require(rt.textSystem.glyphAtlas.readback(glyph, recover: true))
        let columns = (0..<mask.width).map { x in
            stride(from: x, to: mask.pixels.count, by: mask.width).map { mask.pixels[$0] }
        }
        let hasInk: ([UInt8]) -> Bool = { $0.contains { $0 != 0 } }
        let first = try #require(columns.firstIndex(where: hasInk))
        let last = try #require(columns.lastIndex(where: hasInk))
        return columns[first...last].flatMap { $0 }
    }

    @Test func runtimeRebuildsMemosOnFamilyChangesAndSpansOverrideOnlyTheirTags() throws {
        final class Counter { var builds = 0 }
        let count = Counter()
        try withFontFamilies(sans: "Inter", mono: "IBM Plex Mono") {
            clearFamilyFeatures()
            let font = TextStyle(size: 20)
            let app = App(title: "FamilyFeaturesTest", state: 0) { _, _ in
                memo("memo-ff", deps: 1) {
                    count.builds += 1
                    return col().children([
                        // Keep the comparison glyph first. Changing the width
                        // of "3" also changes the next glyph's subpixel phase.
                        text("03").key("t").font(font),
                        text("03").key("override").font(font).spanFeature(1..<2, "ss01", 0),
                        text("03").key("plain").font(font.features("'ss01' 0, 'zero' 0"))
                    ])
                }
            }.families(["Inter", "IBM Plex Mono"]).familyFeatures("Inter", "'ss01' 1, 'zero' 1")
            let rt = app.headlessRuntime(size: Vec2(320, 120))
            #expect(rt.familyFeatures("Inter") == [FontFeature("ss01"), FontFeature("zero")])
            _ = rt.frame(at: 0)
            #expect(count.builds == 1)
            #expect(try mask(rt, "t", 1) != mask(rt, "override", 1))
            #expect(try mask(rt, "t", 0) == mask(rt, "override", 0))
            #expect(try mask(rt, "t", 0) != mask(rt, "plain", 0))
            #expect(rt.updateIf(at: 0.016) { _, tx in
                tx.setFontFamilies("IBM Plex Mono", "IBM Plex Mono")
                return false
            })
            _ = rt.frame(at: 0.016)
            #expect(count.builds == 2)
            let mono = try mask(rt, "t", 0)
            #expect(try mono == mask(rt, "plain", 0))
            #expect(rt.updateIf(at: 0.032) { _, tx in
                tx.setFamilyFeatures("IBM Plex Mono", "'zero' 1")
                return false
            })
            _ = rt.frame(at: 0.032)
            #expect(count.builds == 3)
            #expect(try mask(rt, "t", 0) != mono)
            rt.clearFamilyFeatures("IBM Plex Mono")
            _ = rt.frame(at: 0.048)
            #expect(count.builds == 4)
            #expect(try mask(rt, "t", 0) == mono)
        }
    }
    #endif
}
