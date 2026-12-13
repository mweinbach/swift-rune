import Testing
@testable import Rune

@Suite("Live-only scrollbar offsets on virtual viewports")
struct LiveScrollOffsetTests {
    private final class Reads {
        var builds = 0
        var x: Float?
    }

    private func viewport(windowRead: Bool) -> Runtime<Reads> {
        let rt = Runtime(state: Reads(), viewport: Vec2(400, 240)) { reads, cx in
            reads.builds += 1
            _ = cx.layoutWith("vp", token: "width") { $0[2] }
            if windowRead { reads.x = cx.windowLayout("r0")?[0] }
            let rows: El<Reads> = col().key("rows").w(900).shrink(0)
                .virtualRows(400, 24, key: { _, i in "r\(i)" }) { _, _ in
                    row().w(900).h(24)
                }
            return col().key("vp").size(400, 240).scrollXY().child(rows)
        }
        rt.checkLiveOnly(false)
        for i in 0..<12 { _ = rt.frame(at: Double(i) / 60) }
        return rt
    }

    @Test("A stable projection does not block a live scrollbar jump or rebuild the caller")
    func stableLayout() {
        let rt = viewport(windowRead: false)
        let first = rt.state.builds
        for step in 1...3 {
            rt.update(at: 0.25 + Double(step) / 60) { _, tx in
                tx.scrollBarTo("vp", x: 50 * Float(step), y: 0)
                tx.liveOnly()
            }
        }
        _ = rt.frame(at: 0.4)
        #expect(rt.state.builds == first)
        #expect(rt.scrollOffset64(forKey: "vp").x == 150)
        #expect(rt.pendingScrollOffsets.isEmpty)
        rt.update(at: 0.5) { _, tx in
            tx.scrollBarTo("vp", x: 150, y: 2_400)
            tx.liveOnly()
        }
        for i in 0..<4 { _ = rt.frame(at: 0.51 + Double(i) / 60) }
        #expect(rt.scrollOffset64(forKey: "vp").y == 2_400)
        #expect(rt.state.builds == first)
        #expect(rt.stats.remounts > 0)
        #expect(rt.find("r100") != nil)
    }

    @Test("A moved window-layout read still rebuilds after a live offset change")
    func movedLayout() throws {
        let rt = viewport(windowRead: true)
        let first = rt.state.builds
        let x = try #require(rt.state.x)
        rt.update(at: 0.3) { _, tx in
            tx.scrollToX("vp", 80)
            tx.liveOnly()
        }
        for i in 0..<3 { _ = rt.frame(at: 0.31 + Double(i) / 60) }
        #expect(rt.scrollOffset64(forKey: "vp").x == 80)
        #expect(rt.state.builds > first)
        #expect(rt.state.x == x - 80)
    }

    @Test("A live scroll that cannot use the immediate path must be drained")
    func pendingScroll() {
        let rt = viewport(windowRead: false)
        rt.update(at: 0.3) { _, tx in
            tx.scrollBarPage("vp", 1)
            tx.liveOnly()
        }
        _ = rt.frame(at: 0.31)
        #expect(rt.pendingScrollPages.isEmpty)
        #expect(rt.scrollOffset64(forKey: "vp").y == 216)
    }
}
