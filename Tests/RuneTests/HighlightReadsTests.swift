import Testing
@testable import Rune

@Suite("Post-layout text highlight reads")
struct HighlightReadsTests {
    private struct Model {
        var key = "hit"
        var end = 5
        var value: HighlightLayoutBatch?
        var calls = 0
    }

    private func runtime() -> Runtime<Model> {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(220, 140), pixelScale: 1) { s, _ in
            let t: El<Model> = text("alpha beta gamma").key("body").wFull().h(40)
                .textHighlights([TextHighlight(0..<s.end, bg: .white, key: s.key),
                                 TextHighlight(6..<10, bg: .white, key: "dup"),
                                 TextHighlight(11..<16, bg: .white, key: "dup")])
            let foot: El<Model> = text("foot").key("footer").wFull().h(40)
                .textHighlight(TextHighlight(0..<4, bg: .white, key: "bottom"))
            let viewport: El<Model> = col().key("reader").size(220, 120).scrollY()
                .child(t).child(el().wFull().h(500)).child(foot)
            return col().wFull().hFull().child(el().h(20)).child(viewport)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func postScrollResultsIncludeOffscreenLinesAndDuplicateKeys() throws {
        let rt = runtime()
        rt.update { _, tx in
            tx.scrollToInstant("reader", x: 0, y: 300)
            tx.readHighlightsAfterLayout("reader", keys: ["hit", "bottom", "dup", "dup", "missing", ""]) {
                (state: inout Model, batch, tx) in
                state.value = batch
                state.calls += 1
                tx.liveOnly()
            }
        }
        #expect(rt.state.value == nil)
        _ = rt.frame(at: 1)
        let batch = try #require(rt.state.value)
        #expect(batch.viewportRect == [0, 20, 220, 120])
        #expect(batch.scrollOffset == Vec2(0, 300))
        #expect(batch.scrollMax == Vec2(0, 460))
        #expect(batch.highlights.count == 6)
        let head = try #require(batch.highlights[0])
        let tail = try #require(batch.highlights[1])
        #expect(head.bottom < 0)
        #expect(tail.top > 120)
        #expect(head.windowRect[1] == head.top + 20)
        #expect(head.viewportRect[1] == head.top)
        #expect(batch.contentRect(head)[1] == head.top + 300)
        #expect(batch.windowLines(head) == [head.windowRect])
        #expect(batch.highlights[2] == batch.highlights[3])
        #expect(batch.highlights[2]?.lines.count == 2)
        #expect(batch.highlights[4] == nil)
        #expect(batch.highlights[5] == nil)
        _ = rt.frame(at: 1.01)
        #expect(rt.state.calls == 1)
    }

    @Test func previousAnchorSurvivesRekeyAndEndpointChanges() throws {
        let rt = runtime()
        rt.update { s, tx in
            s.key = "replacement"
            s.end = 8
            let query = HighlightLayoutQuery("reader", keys: ["dup", "replacement", "hit"]).previousKey("hit")
            tx.readHighlightsAfterLayoutWith(query) { (s: inout Model, batch, _) in s.value = batch }
        }
        _ = rt.frame(at: 1)
        let result = try #require(rt.state.value)
        let anchor = try #require(result.previousAnchor)
        let current = try #require(result.highlights[1])
        #expect(result.matchedPrevious == 1)
        #expect(anchor.range == 0..<5)
        #expect(current.range == 0..<8)
        #expect(current.matchesAnchor(anchor))
        #expect(result.highlights[2] == nil)
        #expect(rt.hasPendingCommit)
    }

    @Test func readOnlyUpdateWakesWithoutRebuildingAndCallbacksAreDeferred() throws {
        let rt = runtime()
        let commits = rt.commitCount
        let stale = rt.updateIf { _, tx in
            tx.readHighlightsAfterLayoutErased("reader", keys: ["body/hit"]) { access, batch, tx in
                access.downcast(Model.self) { state in
                    state.value = batch
                    state.calls += 1
                }
                tx.liveOnly()
                tx.readHighlightsAfterLayout("missing", keys: ["missing"]) { (s: inout Model, batch, tx) in
                    s.value = batch
                    s.calls += 1
                    tx.liveOnly()
                }
            }
            return false
        }
        #expect(stale)
        _ = rt.frame(at: 1)
        #expect(rt.state.calls == 1)
        #expect(rt.state.value?.highlights[0] != nil)
        #expect(rt.commitCount == commits)
        _ = rt.frame(at: 2)
        #expect(rt.state.calls == 2)
        let missing = try #require(rt.state.value)
        #expect(missing.viewportRect == nil)
        #expect(missing.highlights == [nil])
        #expect(rt.commitCount == commits)
    }

    @Test func scopedWrappedMarksUseWindowAndViewportCoordinates() throws {
        let phrase = "This long phrase wraps across several lines in the narrow text area."
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            func pane(_ key: String) -> El<Model> {
                let label: El<Model> = text(phrase).wFull().wrapText().key("title")
                    .textHighlight(TextHighlight(0..<phrase.utf8.count, bg: .white, key: "match"))
                return col().size(150, 200).key(key).scrollY().child(label)
            }
            return row().wFull().hFull().child(pane("left")).child(pane("right"))
        }
        _ = rt.frame(at: 0)
        let q = HighlightLayoutQuery("right", keys: ["title/match", "left/title/match", "match"])
        let batch = rt.resolveHighlightLayout(q)
        let layout = try #require(batch.highlights[0])
        #expect(layout.lines.count >= 2)
        #expect(batch.highlights[1] == nil)
        #expect(batch.highlights[2] == layout)
        #expect(layout.windowRect[0] == layout.viewportRect[0] + 150)
        let low = try #require(layout.lines.map { $0[1] }.min())
        let high = try #require(layout.lines.map { $0[1] + $0[3] }.max())
        #expect(layout.top == low)
        #expect(layout.bottom == high)
    }

    @Test func fullyElidedAndEmptyMarksDoNotParticipate() throws {
        let content = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda"
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(90, 150), pixelScale: 1) { _, _ in
            let label: El<Model> = text(content).key("line").wFull().h(40).truncate()
                .textHighlights([TextHighlight(0..<2, bg: .white, key: "head"),
                                 TextHighlight(2..<2, bg: .white, key: "empty"),
                                 TextHighlight((content.utf8.count - 5)..<content.utf8.count, bg: .white, key: "tail")])
            return col().key("reader").wFull().hFull().scrollY().child(label)
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            let q = HighlightLayoutQuery("reader", keys: ["tail", "empty", "head"]).previousKey("tail")
            tx.readHighlightsAfterLayoutWith(q) { (state: inout Model, batch, _) in state.value = batch }
        }
        _ = rt.frame(at: 1)
        let batch = try #require(rt.state.value)
        #expect(batch.previousAnchor == nil)
        #expect(batch.highlights[0] == nil)
        #expect(batch.highlights[1] == nil)
        #expect(batch.highlights[2] != nil)
    }
}
