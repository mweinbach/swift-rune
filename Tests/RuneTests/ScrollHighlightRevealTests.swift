import Testing
@testable import Rune

@MainActor
@Suite
struct ScrollHighlightRevealTests {
    @Test func requestsRetainLiteralRowKeysAndIndependentOptions() {
        var tx = Tx()
        tx.scrollCenterUnlessVisibleIn("feed", "r/1")
        tx.scrollCenterUnlessVisibleInInstant("feed", "r/2")
        tx.scrollCenterHighlightIn("feed", "r/3", "hit")
        tx.scrollCenterHighlightInInstant("feed", "r/4", "hit")
        tx.scrollCenterHighlightUnlessVisibleIn("feed", "r/5", "hit")
        tx.scrollCenterHighlightUnlessVisibleInInstant("feed", "r/6", "hit")
        let requests = tx.requested().reveals()
        #expect(requests.allSatisfy { $0.scope == "feed" && $0.center })
        #expect(requests.map(\.key) == (1...6).map { "r/\($0)" })
        #expect(requests.map(\.animated) == [true, false, true, false, true, false])
        #expect(requests.map(\.unlessVisible) == [true, true, false, false, true, true])
        #expect(requests.map(\.highlight) == [nil, nil, "hit", "hit", "hit", "hit"])
    }

    private func feed() -> Runtime<Int> {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(320, 200)) { _, _ in
            var list: El<Int> = col().key("feed").wFull().hFull().scroll(stickBottom: false)
            for row in 0..<12 {
                let value: El<Int> = text("find \(row)")
                    .font(TextStyle(size: 14, weight: 400, lineHeight: 20))
                    .textHighlight(TextHighlight(0..<4, bg: .white, key: "hit"))
                let wrapper: El<Int> = col().key("wrapper").wFull().child(col().key("inner").wFull().child(value))
                list = list.child(col().key("file/\(row)").wFull().h(100).shrink(0)
                    .child(el().h(60)).child(wrapper))
            }
            return list
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func scopedCenterUsesDescendantThenFallsBackToItsRow() throws {
        let rt = feed()
        let viewport = try #require(rt.element(byKey: "feed")?.path)
        rt.update { _, tx in tx.scrollCenterHighlightInInstant("feed", "file/6", "hit") }
        _ = rt.frame(at: 0.1)
        let centered = try #require(rt.scrollOffsets[viewport]?.y)
        #expect(abs(centered - 570) < 2)
        rt.update { _, tx in tx.scrollCenterHighlightUnlessVisibleInInstant("feed", "file/6", "missing") }
        _ = rt.frame(at: 0.2)
        #expect(rt.scrollOffsets[viewport]?.y == centered)
        rt.update { _, tx in tx.scrollCenterHighlightInInstant("feed", "file/6", "missing") }
        _ = rt.frame(at: 0.3)
        let fallback = try #require(rt.scrollOffsets[viewport]?.y)
        #expect(abs(fallback - 550) < 2)
        rt.update { _, tx in tx.scrollCenterHighlightUnlessVisibleInInstant("feed", "file/6", "hit") }
        _ = rt.frame(at: 0.4)
        #expect(rt.scrollOffsets[viewport]?.y == fallback)
        rt.update { _, tx in tx.scrollCenterHighlightUnlessVisibleInInstant("feed", "file/8", "hit") }
        _ = rt.frame(at: 0.5)
        let next = try #require(rt.scrollOffsets[viewport]?.y)
        #expect(abs(next - 770) < 2)
    }

    @Test func visualBandAndKeyboardInsetChangeCentering() throws {
        let rt = feed()
        let viewport = try #require(rt.element(byKey: "feed")?.path)
        rt.setKeyboardInset(80)
        rt.update { _, tx in tx.scrollCenterHighlightInInstant("feed", "file/6", "hit") }
        _ = rt.frame(at: 0.1)
        let keyboard = try #require(rt.scrollOffsets[viewport]?.y)
        #expect(abs(keyboard - 610) < 2)
        rt.setVisualViewportY(60...200)
        rt.update { _, tx in tx.scrollCenterHighlightInInstant("feed", "file/6", "hit") }
        _ = rt.frame(at: 0.2)
        let panned = try #require(rt.scrollOffsets[viewport]?.y)
        #expect(abs(panned - 540) < 2)
        let outside = rt.visibleViewportBand(start: 210, height: 100)
        #expect(outside.inset == 0 && outside.height == 100)
    }

    @Test func unmountedVirtualRowCentersItsOwnMarkAfterMeasurement() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200)) { _, _ in
            let rows: El<Int> = col().key("rows").wFull().virtualRows(
                count: 90, estimatedRowHeight: 45, key: { _, index in "file/\(index)" }
            ) { _, index in
                var label: El<Int> = text("a\nb\nc\nd")
                    .font(TextStyle(size: 14, weight: 400, lineHeight: 20))
                if index == 71 { label = label.textHighlight(TextHighlight(6..<7, bg: .white, key: "mark")) }
                return col().wFull().py(10).child(col().key("wrapper").child(label))
            }
            return col().key("feed").wFull().hFull().scroll(stickBottom: false).child(rows)
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "mark") == nil)
        rt.update { _, tx in tx.scrollCenterHighlightUnlessVisibleInInstant("feed", "file/71", "mark") }
        _ = rt.frame(at: 0.1)
        let mark = try #require(rt.elements().first { $0.key == "mark" })
        #expect(abs(mark.rect[1] + mark.rect[3] / 2 - 100) < 2)
    }
}
