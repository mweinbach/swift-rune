import RuneMotion
import Testing
@testable import Rune

@Suite("Visible row reporting after virtual jumps")
struct VisibleRowJumpTests {
    private struct State {
        var reports = [Range<Int>]()
        var sections = [Int]()
    }

    private enum Layout { case shortTail, headers, uniform }

    private func make(_ layout: Layout) -> Runtime<State> {
        let vp = Vec2(layout == .headers ? 400 : 300, layout == .uniform ? 200 : 420)
        let rt = Runtime(state: State(), viewport: vp, pixelScale: layout == .headers ? 2 : 1) { _, _ in
            let size = layout == .shortTail ? 100 : layout == .headers ? 126 : 200
            let estimate: Float = layout == .shortTail ? 40 : 20
            let rows: El<State> = col().key("rows").wFull().growth()
                .virtualRows(size, estimate, key: { _, i in "r\(i)" }) { _, i in
                    el().wFull().h(layout == .headers && i % 21 == 0 ? 44 : 20)
                }
                .virtualRowsVersion(0)
                .onVisibleRows { state, range in
                    state.reports.append(range)
                    let section = range.lowerBound / 21
                    if layout == .headers, state.sections.last != section {
                        state.sections.append(section)
                        return true
                    }
                    return false
                }
            return col().key("scroll").size(vp.x, vp.y).scrollY(stickBottom: false).child(rows)
        }
        rt.setWheelGlide(false)
        settle(rt)
        return rt
    }

    private func settle(_ rt: Runtime<State>) {
        for _ in 0..<240 {
            _ = rt.frame(at: rt.currentTime + 1.0 / 60)
            if !rt.isAnimating && !rt.hasPendingCommit { return }
        }
        Issue.record("Virtual viewport failed to settle")
    }

    @Test(arguments: [false, true])
    func clampedTailSkipsEveryUnmeasuredLanding(keyTo: Bool) {
        let rt = make(.shortTail)
        #expect(rt.state.reports == [0..<21])
        rt.update { _, tx in
            if keyTo { tx.scrollKeyTo("r85", at: 0) }
            else { tx.scrollIntoView("r99"); tx.scrollIntoView("r85") }
        }
        settle(rt)
        #expect(rt.state.reports.last == 79..<100)
        #expect(rt.state.reports.allSatisfy { $0.lowerBound <= 79 })
    }

    @Test func tallHeaderAboveOverscanKeepsSectionAtTheTopAfterReportCommit() throws {
        let rt = make(.headers)
        #expect(rt.state.sections == [0])
        rt.update { _, tx in tx.scrollIntoView("r125"); tx.scrollIntoView("r105") }
        settle(rt)
        let header = try #require(rt.element(byKey: "r105"))
        #expect(abs(header.rect[1]) < 0.5)
        #expect(rt.state.sections == [0, 5])
        #expect(rt.state.reports == [0..<20, 105..<125])
    }

    @Test func deferUntilTheNewWindowIsMeasured() throws {
        let rt = make(.uniform)
        let path = try #require(rt.flatNodes.first { $0.key == "scroll" }?.path)
        #expect(rt.state.reports == [0..<10])
        rt.scrollOffsets[path] = Vec2(0, 3_000)
        #expect(!rt.reportVirtualVisibleRows())
        #expect(rt.state.reports == [0..<10])
        _ = rt.frame(at: rt.currentTime + 1.0 / 60)
        #expect(rt.state.reports == [0..<10, 150..<160])
    }

    @Test func jumpCancelsStaleReportsAndAllowsReturningToTheSameRange() throws {
        let rt = make(.uniform)
        let path = try #require(rt.flatNodes.first { $0.key == "scroll" }?.path)
        rt.scrollOffsets[path] = Vec2(0, 40)
        #expect(rt.reportVirtualVisibleRows())
        #expect(rt.virtualLists.values.first?.reportedVisibleRange == 2..<12)
        rt.wheelXY(150, 100, dx: 0, dy: -2960, at: rt.currentTime + 0.001)
        _ = rt.frame(at: rt.currentTime + 1.0 / 60)
        #expect(rt.state.reports == [0..<10, 150..<160])
        settle(rt)
        rt.scrollOffsets[path] = Vec2(0, 3040)
        #expect(rt.reportVirtualVisibleRows())
        rt.scrollOffsets[path] = .zero
        #expect(!rt.reportVirtualVisibleRows())
        #expect(rt.virtualLists.values.first?.reportedVisibleRange == nil)
        rt.scrollOffsets[path] = Vec2(0, 3040)
        _ = rt.frame(at: rt.currentTime + 1.0 / 60)
        #expect(rt.state.reports == [0..<10, 150..<160, 152..<162])
    }
}
