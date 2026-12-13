import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Viewport geometry past 320 million points")
struct RebasedVirtualGeometryTests {
    private let base = 320_000_000.0

    private static func height(_ index: Int, tail: Float = 32) -> Float {
        index < 10_000 ? 32_000 : tail
    }

    private func settle<S>(_ rt: Runtime<S>, at time: Double) {
        for tick in 0..<12 {
            rt.frame(at: time + Double(tick) / 60)
            if !rt.hasPendingCommit && !rt.isAnimating { return }
        }
    }

    @Test func bottomStopDetachesAtTheExactWideOffset() throws {
        let rt = Runtime(state: 5, viewport: Vec2(240, 120)) { count, _ in
            let list: El<Int> = col().key("rows").wFull().growth().instantChanges().virtualOverscan(0)
                .virtualRowsVersion(count)
                .virtualRows(count: 10_000 + count, estimatedRowHeight: 32,
                    key: { _, i in i == 10_002 ? "stop" : "r\(i)" }) { _, i in
                        el().wFull().h(Self.height(i))
                    }
                .virtualRowHeights { _, i in Self.height(i) }.virtualRowHeightsVersion(count)
            return col().key("scroll").sizeFull().scrollY(stickBottom: true)
                .stickBottomStopAt("stop", 12).child(list)
        }
        settle(rt, at: 0)
        #expect(rt.virtualLists.values.first?.isRebased == true)
        rt.update(at: 1) { count, _ in count = 18 }
        settle(rt, at: 1)
        #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == base + 52)
        #expect(rt.scrollPinned(forKey: "scroll") == false)
        let stop = try #require(rt.elements().first { $0.key == "stop" })
        #expect(abs(stop.rect[1] - 12) < 0.5)
    }

    @Test func layoutReadAnchorAndTypingStayInTheVisibleRow() throws {
        struct App {
            var edit = TextEdit("hello")
            var read: [Float]?
        }
        let rt = Runtime(state: App(), viewport: Vec2(240, 160)) { _, _ in
            let list: El<App> = col().key("rows").wFull().growth().instantChanges().virtualOverscan(0)
                .virtualRowsVersion(1)
                .virtualRows(count: 10_020, estimatedRowHeight: 32, key: { _, i in "r\(i)" }) { _, i in
                    if i == 10_001 {
                        return col().wFull().h(Self.height(i)).child(textInput(key: "field", \App.edit).wFull().h(24))
                    }
                    return el().wFull().h(Self.height(i))
                }
                .virtualRowHeights { _, i in Self.height(i) }.virtualRowHeightsVersion(1)
            return col().sizeFull()
                .child(col().key("scroll").size(240, 160).scrollY().child(list))
                .child(el().key("tip").size(40, 16).bg(.white).anchored("r10001", side: .bottom, align: .start, gap: 4))
        }
        settle(rt, at: 0)
        rt.update(at: 1) { _, tx in tx.scrollToYF64("scroll", base + 5) }
        settle(rt, at: 1)
        #expect(rt.virtualLists.values.first?.isRebased == true)
        rt.update(at: 2) { _, tx in
            tx.focus("field")
            tx.readLayout("r10001") { (app: inout App, rect, _) in app.read = rect }
        }
        settle(rt, at: 2)
        #expect(rt.keyDown(KeyEvent(key: .backspace), at: 3))
        settle(rt, at: 3)
        #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == base + 5)
        let read = try #require(rt.state.read)
        #expect(abs(read[1] - 27) < 0.5)
        let tip = try #require(rt.elements().first { $0.key == "tip" })
        #expect(abs(tip.rect[1] - 63) < 0.5)
        let caret = try #require(rt.elements().first { $0.key == "field" }?.caret)
        #expect((25...59).contains(caret[1]))
    }

    @Test func snapTargetsRemainLocalToTheirMountedRows() {
        let rt = Runtime(state: (), viewport: Vec2(240, 160)) { _, _ in
            let list: El<Void> = col().key("rows").wFull().growth().instantChanges().virtualOverscan(0)
                .virtualRowsVersion(1)
                .virtualRows(count: 10_020, estimatedRowHeight: 40, key: { _, i in "r\(i)" }) { _, i in
                    let row: El<Void> = el().wFull().h(Self.height(i, tail: 40))
                    return i < 10_000 ? row : row.scrollSnapAlign(.start)
                }
                .virtualRowHeights { _, i in Self.height(i, tail: 40) }.virtualRowHeightsVersion(1)
            return col().key("scroll").sizeFull().scrollY().scrollSnapType(.yMandatory).child(list)
        }
        settle(rt, at: 0)
        rt.update(at: 1) { _, tx in tx.scrollToYF64("scroll", base) }
        settle(rt, at: 1)
        #expect(rt.virtualLists.values.first?.isRebased == true)
        rt.update(at: 2) { _, tx in tx.scrollToYF64("scroll", base + 48) }
        settle(rt, at: 2)
        #expect(rt.scrollOffsetF64(forKey: "scroll")?.y == base + 40)
    }

    @Test func pageKeysMoveABrowsingCaretWithoutLargeOffsetDrift() throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 160)) { _, _ in
            let list: El<Void> = col().key("rows").wFull().growth().instantChanges().virtualOverscan(0)
                .virtualRowsVersion(1)
                .virtualRows(count: 10_020, estimatedRowHeight: 32, key: { _, i in "r\(i)" }) { _, i in
                    let row: El<Void> = col().wFull().h(Self.height(i))
                    return i < 10_000 ? row : row.child(text("row \(i) alpha beta gamma").key("t\(i)").selectable())
                }
                .virtualRowHeights { _, i in Self.height(i) }.virtualRowHeightsVersion(1)
            return col().key("scroll").sizeFull().scrollY().selectionGroup().caretBrowsing().child(list)
        }
        settle(rt, at: 0)
        rt.update(at: 1) { _, tx in tx.scrollToYF64("scroll", base) }
        settle(rt, at: 1)
        rt.pointerMove(to: Vec2(24, 10), at: 1.3)
        rt.pointerDown(at: Vec2(24, 10), at: 1.31)
        rt.pointerUp(at: Vec2(24, 10), at: 1.32)
        settle(rt, at: 1.35)
        #expect(rt.elements().first { $0.key == "t10000" }?.caret != nil)
        #expect(rt.keyDown(KeyEvent(key: .pageDown), at: 2))
        settle(rt, at: 2)
        let down = try #require(rt.scrollOffsetF64(forKey: "scroll")?.y)
        #expect(down >= base + 25 && down <= base + 200)
        #expect(rt.keyDown(KeyEvent(key: .pageUp), at: 3))
        settle(rt, at: 3)
        let up = try #require(rt.scrollOffsetF64(forKey: "scroll")?.y)
        #expect(abs(up - base) <= 25)
    }

    @Test func visibleInsertedRowsKeepTheirPresenceAnimation() throws {
        let rt = Runtime(state: false, viewport: Vec2(240, 160)) { inserted, _ in
            let list: El<Bool> = col().key("rows").wFull().growth().virtualOverscan(0)
                .virtualRowsVersion(inserted)
                .virtualRows(count: 10_020 + (inserted ? 1 : 0), estimatedRowHeight: 32, key: { state, i in
                    if state && i == 10_001 { return "fresh" }
                    return "r\(state && i > 10_001 ? i - 1 : i)"
                }) { inserted, i in
                    let row: El<Bool> = el().wFull().h(Self.height(i)).bg(.white)
                    if !inserted || i != 10_001 { return row }
                    let spring = Spring(duration: 0.6, bounce: 0)
                    return row.transition(.opacity.springs(SpringPair(enter: spring, exit: spring)))
                }
                .virtualRowHeights { _, i in Self.height(i) }.virtualRowHeightsVersion(inserted)
            return col().key("scroll").sizeFull().scrollY().child(list)
        }
        settle(rt, at: 0)
        rt.update(at: 1) { _, tx in tx.scrollToYF64("scroll", base) }
        settle(rt, at: 1)
        rt.update(at: 2) { inserted, tx in inserted = true; tx.animated() }
        rt.frame(at: 2)
        let fresh = try #require(rt.flatNodes.first { $0.key == "fresh" })
        #expect(rt.scene.phase(fresh.nodeId) == .entering)
    }
}
