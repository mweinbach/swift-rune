import Testing
@testable import Rune

@Suite("Shaping scratch ownership and rebreaks")
struct ShapeBufferReuseTests {
    @Test func activeShapingPublishesScratchBeforeCommitAndTrimCannotBeUndoneByABorrow() {
        #expect(TextMemory.shaper.name == "rune.text.shaper" && TextMemory.shaper.kind == .heap)
        let system = TextSystem()
        let cache = system.featureCache
        let spans = [TextSpan("Cold ", weight: 700), TextSpan("measurement", monospace: true)]
        func shape() {
            _ = system.layoutKeyed(text: "Cold measurement", spans: spans, style: TextStyle(size: 14),
                                   maxWidth: 220, pixelScale: 1, emitGlyphs: false, keep: .cached)
        }
        #expect(cache.scratchGaugeBytes == 0)
        shape()
        let cold = cache.scratchGaugeBytes
        #expect(cold > 0 && TextMemory.shaper.bytes >= cold)
        shape()
        #expect(cache.scratchGaugeBytes == cold)
        cache.withShapeScratch(true) { buffers in
            buffers?.cuts.reserveCapacity(100)
            cache.dropShapeScratch()
        }
        #expect(cache.scratchGaugeBytes == 0 && cache.shapeScratchID == nil)
        cache.withShapeScratch(true) { buffers in buffers?.cuts.reserveCapacity(100) }
        #expect(cache.scratchGaugeBytes >= 100 * MemoryLayout<Int>.stride)
        cache.clear()
        #expect(cache.scratchGaugeBytes == 0)
        #expect(TextMemory.shaper.bytes >= 0)
    }

    // rune-text/layout/shaper_tests.rs
    @Test func scratchIsReusedByColdShapesAndSkippedByRebreaksAndSecrets() throws {
        let system = TextSystem()
        let cache = system.featureCache
        let style = TextStyle(size: 14, weight: 400, wrap: .wrap)
        func layout(_ text: String, spans: [TextSpan]? = nil, width: Float? = nil, keep: TextKeep = .cached) -> TextLayoutBox {
            var style = style
            if let first = spans?.first { style.noWrapRanges = [0..<first.text.utf8.count] }
            return system.layoutKeyed(text: text, spans: spans, style: style, maxWidth: width, pixelScale: 1,
                                      emitGlyphs: false, keep: keep)
        }
        #expect(cache.shapeScratchID == nil && cache.shapeScratchCapacity == 0)
        let first = [TextSpan("Streaming", weight: 700), TextSpan("\u{200B} token’s 🔥 with bold and "),
                     TextSpan("mono", monospace: true)]
        _ = layout(first.map(\.text).joined(), spans: first, width: 240)
        let identity = try #require(cache.shapeScratchID)
        #expect(cache.shapeScratchCapacity > 0)
        #expect(cache.scratchReuses == 0)
        let second = [TextSpan("Next", italic: true), TextSpan("\u{200B} update — 1️⃣ and more text")]
        _ = layout(second.map(\.text).joined(), spans: second, width: 240)
        #expect(cache.shapeScratchID == identity)
        #expect(cache.scratchReuses == 1)

        let plain = "Re-break fast path skips scratch allocation on width changes"
        let held = layout(plain)
        system.endCommit()
        system.trimUnused()
        #expect(cache.shapeScratchID == nil && cache.shapeScratchCapacity == 0)
        let before = system.rebrokenCount
        let wide = layout(plain, width: 2000)
        #expect(wide.shaped.lineCount == 1 && wide.maxWidth == 2000)
        #expect(cache.shapeScratchID == nil)
        let narrow = layout(plain, width: 80)
        #expect(narrow.shaped.lineCount > 1 && narrow.maxWidth == 80)
        #expect(system.rebrokenCount == before + 1)
        #expect(cache.shapeScratchID == nil)
        #expect(held.maxWidth == nil && held.shaped.lineCount == 1)
        #expect(wide.maxWidth == 2000 && wide.shaped.lineCount == 1)

        _ = layout("Fresh text — 🔥 after trim")
        #expect(cache.shapeScratchID != nil && cache.shapeScratchCapacity > 0)
        system.endCommit()
        system.rest()
        #expect(cache.shapeScratchID == nil && cache.shapeScratchCapacity == 0)
        _ = layout("Secret\u{200B} 🔥 passphrase", width: 200, keep: .secret)
        #expect(cache.shapeScratchID == nil)
        let rebuilt = layout("Post-rest 🔥 layout check", width: 300)
        #expect(rebuilt.shaped.lineCount == 1)
        let afterRest = try #require(cache.shapeScratchID)
        let reused = cache.scratchReuses
        _ = layout("Another secret", width: 200, keep: .secret)
        #expect(cache.shapeScratchID == afterRest)
        #expect(cache.scratchReuses == reused)
        system.releaseHidden()
        #expect(cache.shapeScratchID == nil && cache.shapeScratchCapacity == 0)
    }

    @Test func overlappingBorrowsAndExceptionalDocumentsAreBounded() {
        let cache = TextFeatureCache()
        let length = 12_000
        cache.withShapeScratch(true) { first in
            first?.cuts = Array(0..<length)
            cache.withShapeScratch(true) { other in
                #expect(first !== other)
                #expect(other?.cuts.isEmpty == true)
                other?.cuts = Array(0..<length)
            }
            #expect(first?.cuts.count == length)
            #expect(cache.shapeScratchCapacity == 0)
        }
        #expect(cache.shapeScratchCapacity == 0)
        cache.withShapeScratch(true) { first in
            first?.cuts.append(1)
            cache.dropShapeScratch()
        }
        #expect(cache.shapeScratchID == nil)
    }

    @Test func spanAndCutStorageSurvivesReuseButReleasesThePriorContents() {
        let cache = TextFeatureCache()
        let input = [TextSpan("abcdef")]
        for _ in 0..<2 {
            cache.withShapeScratch(true) { scratch in
                #expect(scratch?.spans.isEmpty == true)
                #expect(scratch?.resolved.isEmpty == true)
                let entries = TextShapeScratch.index(input, scratch: scratch)
                #expect(entries.first?.utf8Range == 0..<6)
                let styles = [SpanStyle(0, 6).family(.mono)]
                let segments = ShapeStyles.segments(text: "abcdef", spanStyles: styles, scriptRuns: [],
                                                    extraCuts: [4, 2, 4, 2], scratch: scratch)
                #expect(segments.map(\.range) == [0..<2, 2..<4, 4..<6])
            }
        }
        #expect(cache.scratchReuses == 1 && cache.shapeScratchCapacity > 0)
    }
}
