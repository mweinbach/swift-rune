import Testing
@testable import Rune

@Suite("Highlight reads on projected inline text")
struct ProjectedInlineHighlightsTests {
    private struct State {
        var batch: HighlightLayoutBatch?
        var active = "partial"
    }

    @Test func concealedPrefixAndPartialInlineMarksShareTheReplacementSlot() throws {
        let rt = Runtime(state: State(), viewport: Vec2(360, 110), pixelScale: 2) { state, _ in
            let label: El<State> = text("hidden|Ctrl+Enter now").key("body").w(340).h(50)
                .textAlign(.center)
                .inline(at: 7, slot: InlineBox(width: 105, height: 22, align: .textCenter),
                        child: el().key("chip").bg(.black))
                .conceal([0..<7]).replaceRange(7..<17, "\u{2060}")
                .textHighlights([
                    TextHighlight(0..<6, bg: .white, key: "hidden"),
                    TextHighlight(7..<17, bg: .white, key: "full"),
                    TextHighlight(12..<16, bg: .white, key: state.active),
                    TextHighlight(18..<21, bg: .white, key: "after"),
                ])
            return col().key("vp").size(360, 110).scrollY().child(label)
        }
        _ = rt.frame(at: 0)
        let before = try #require(rt.elements().first { $0.key == "chip" })
        #expect(!rt.elements().contains { $0.key == "hidden" })
        rt.update(at: 0.1) { state, tx in
            state.active = "current"
            let query = HighlightLayoutQuery("vp", keys: ["full", "current", "hidden", "after"])
                .previousKey("partial")
            tx.readHighlightsAfterLayoutWith(query) { (state: inout State, batch, tx) in
                state.batch = batch
                tx.liveOnly()
            }
        }
        _ = rt.frame(at: 0.1)
        let batch = try #require(rt.state.batch)
        #expect(batch.previousAnchor?.range == 12..<16)
        #expect(batch.matchedPrevious == 1)
        let full = try #require(batch.highlights[0])
        let partial = try #require(batch.highlights[1])
        #expect(full.range == 7..<17)
        #expect(partial.range == 12..<16)
        #expect(full.windowRect == partial.windowRect)
        #expect(abs(full.windowRect[0] - before.rect[0]) < 0.5)
        #expect(abs(full.windowRect[2] - before.rect[2]) < 0.5)
        #expect(batch.highlights[2] == nil)
        let after = try #require(batch.highlights[3])
        #expect(after.windowRect[0] >= before.rect[0] + before.rect[2])
        #expect(rt.elements().first { $0.key == "current" }?.text == "Ente")
    }

    @Test func elidedStaticReplacementsDoNotLeakTheirInlineGeometry() throws {
        let rt = Runtime(state: State(), viewport: Vec2(160, 100), pixelScale: 2) { _, _ in
            let line: El<State> = text("A long leading sentence followed by Ctrl")
                .w(80).truncate()
                .inline(at: 36, slot: InlineBox(width: 52, height: 16), child: el().bg(.white))
                .replaceRange(36..<40, "\u{2060}")
                .textHighlight(TextHighlight(36..<40, bg: .black, key: "cut"))
            return col().key("vp").size(160, 100).scrollY().child(line)
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            tx.readHighlightsAfterLayout("vp", keys: ["cut"]) { (state: inout State, batch, _) in
                state.batch = batch
            }
        }
        _ = rt.frame(at: 0.1)
        let batch = try #require(rt.state.batch)
        #expect(batch.highlights.first! == nil)
        #expect(!rt.elements().contains { $0.key == "cut" })
    }

    @Test func directionalMarkersKeepEveryChildAnchoredToItsReplacement() throws {
        let box = InlineBox(width: 52, height: 20)
        let line: El<Void> = text("abc def ghi")
            .inline(at: 0, slot: box, child: el().key("first"))
            .inline(at: 4, slot: box, child: el().key("second"))
            .inline(at: 8, slot: box, child: el().key("third"))
            .replaceRanges([(0..<3, "\u{2060}"), (4..<7, "\u{2060}"), (8..<11, "\u{2060}")])
            .isolate(0..<3, .ltr).isolate(4..<7, .rtl).isolate(8..<11, .ltr)
            .applyingIsolates()
        let slots = try #require(line._cold?.inlineBoxes)
        let ranges = try #require(line.replacementsOverride?.list)
        #expect(slots.map(\.offset) == [3, 13, 23])
        #expect(slots.map(\.offset) == ranges.map(\.range.lowerBound))
        let resolved = ElDisplayResolver.resolveText(el: line, rawText: line.plainText, isSecure: false)
        for slot in resolved.style.inlineBoxSpacers {
            #expect(resolved.displayedText.utf8.dropFirst(slot.offset).starts(with: "\u{2060}".utf8))
        }
    }
}
