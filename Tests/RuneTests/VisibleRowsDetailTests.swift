import Testing
import RuneMotion
@testable import Rune

@Suite("Virtual list visible item ranges")
struct VisibleRowsDetailTests {
    private struct ObserverState {
        var legacy = 0..<0
        var fully = [Range<Int>]()
        var detail = VisibleRows()
        var reports = 0
    }

    private func make(height: Float = 200, rowHeight: Float = 56, count: Int = 50,
                      sticky: Bool = false, section: Bool = false, pinned: Bool = false,
                      inset: Vec2 = .zero, erased: Bool = false, commit: Bool = false) -> Runtime<ObserverState> {
        let rt = Runtime(state: ObserverState(), viewport: Vec2(300, height)) { _, _ in
            var rows: El<ObserverState> = col().key("rows").wFull().growth()
            rows = rows.virtualRows(count, rowHeight, key: { _, i in "r\(i)" }) { _, i in
                if section && (i == 0 || i == 25) { return el().wFull().h(32).stickyTop() }
                return el().wFull().h(rowHeight)
            }.virtualRowsVersion(0)
            if section { rows = rows.virtualStickyHeaders([0, 25]) }
            rows = rows.visibleRowsInset(inset.x, inset.y).visibleRowsInset(.nan, 10)
                .onVisibleRows { s, range in s.legacy = range; return false }
            let full = { (s: inout ObserverState, range: Range<Int>) -> Bool in
                s.fully.append(range)
                return false
            }
            let detail = { (s: inout ObserverState, report: VisibleRows) -> Bool in
                s.detail = report
                s.reports += 1
                return commit
            }
            if erased {
                rows = rows.onFullyVisibleRowsHandler(VisibleRowsHandler(full))
                    .onVisibleRowsDetailHandler(VisibleRowsDetailHandler(detail))
            } else {
                rows = rows.onFullyVisibleRows(full).onVisibleRowsDetail(detail)
            }
            var viewport: El<ObserverState> = col().key("scroll").size(300, height).scrollY(stickBottom: pinned)
            if sticky { viewport = viewport.child(el().key("hdr").wFull().h(32).stickyTop()) }
            return viewport.child(rows)
        }
        rt.setWheelGlide(false)
        for i in 0...14 { _ = rt.frame(at: Double(i) / 60) }
        return rt
    }

    private func scroll(_ rt: Runtime<ObserverState>, by dy: Float) {
        rt.wheelXY(150, 50, dx: 0, dy: -dy, at: rt.currentTime + 0.001)
        _ = rt.frame(at: rt.currentTime + 1.0 / 60)
    }

    @Test func partialRowsAndIndependentDelivery() {
        let rt = make()
        #expect(rt.state.legacy == 0..<4)
        #expect(rt.state.detail == VisibleRows(overlapping: 0..<4, fullyVisible: 0..<3))
        let commits = rt.commitCount
        scroll(rt, by: 4)
        #expect(rt.state.detail == VisibleRows(overlapping: 0..<4, fullyVisible: 1..<3))
        #expect(rt.commitCount == commits)
        scroll(rt, by: 20)
        #expect(rt.state.detail == VisibleRows(overlapping: 0..<4, fullyVisible: 1..<4))
        let full = rt.state.fully
        scroll(rt, by: 1)
        #expect(rt.state.legacy == 0..<5)
        #expect(rt.state.detail == VisibleRows(overlapping: 0..<5, fullyVisible: 1..<4))
        #expect(rt.state.fully == full)
    }

    @Test(arguments: [false, true])
    func stuckSiblingCoverUsesMaximumOfExplicitAndStickyInsets(custom: Bool) {
        let rt = make(sticky: true, inset: Vec2(custom ? 32 : 0, 0))
        #expect(rt.state.detail == VisibleRows(overlapping: 0..<3, fullyVisible: 0..<3))
        scroll(rt, by: 52)
        #expect(rt.state.legacy == 0..<4)
        #expect(rt.state.detail == VisibleRows(overlapping: 0..<4, fullyVisible: 1..<3))
        scroll(rt, by: 4)
        #expect(rt.state.legacy == 0..<4)
        #expect(rt.state.detail == VisibleRows(overlapping: 1..<4, fullyVisible: 1..<4))
    }

    @Test func mountedSectionHeader() {
        let rt = make(section: true)
        #expect(rt.state.detail == VisibleRows(overlapping: 0..<4, fullyVisible: 0..<4))
        scroll(rt, by: 52)
        #expect(rt.state.detail == VisibleRows(overlapping: 1..<5, fullyVisible: 2..<4))
        scroll(rt, by: 4)
        #expect(rt.state.detail == VisibleRows(overlapping: 2..<5, fullyVisible: 2..<5))
    }

    @Test func pinnedViewportIncludesHeaderInScrollSpace() {
        let rt = make(count: 20, sticky: true, pinned: true)
        #expect(rt.state.detail == VisibleRows(overlapping: 17..<20, fullyVisible: 17..<20))
        scroll(rt, by: -4)
        #expect(rt.state.detail == VisibleRows(overlapping: 16..<20, fullyVisible: 17..<19))
    }

    @Test(arguments: [false, true])
    func explicitInsetsAndErasedHandlers(erased: Bool) {
        let rt = make(inset: Vec2(32, 24), erased: erased)
        #expect(rt.state.detail == VisibleRows(overlapping: 0..<4, fullyVisible: 1..<3))
        #expect(rt.state.fully.last == 1..<3)
        scroll(rt, by: 56)
        #expect(rt.state.detail == VisibleRows(overlapping: 1..<5, fullyVisible: 2..<4))
        #expect(rt.state.fully.last == 2..<4)
    }

    @Test func horizontalInsetUsesWidthAndGridReportsItemIndices() {
        let strip = Runtime<VisibleRows>(state: VisibleRows(), viewport: Vec2(200, 50)) { _, _ in
            row().key("scroll").size(200, 50).scrollX().child(
                row().key("cols").hFull()
                    .virtualCols(50, 56, key: { _, i in "c\(i)" }) { _, _ in el().size(56, 50) }
                    .visibleRowsInset(32, 24)
                    .onVisibleRowsDetail { $0 = $1; return false }
            )
        }
        let grid = Runtime<VisibleRows>(state: VisibleRows(), viewport: Vec2(240, 200)) { _, _ in
            col().key("scroll").size(240, 200).scrollY(stickBottom: false).child(
                col().key("grid").wFull()
                    .virtualGrid(count: 50, cellSize: (80, 56), key: { _, i in "g\(i)" }) { _, _ in el().size(80, 56) }
                    .virtualGridCols(3)
                    .visibleRowsInset(32, 24)
                    .onVisibleRowsDetail { $0 = $1; return false }
            )
        }
        for i in 0..<10 {
            _ = strip.frame(at: Double(i) / 60)
            _ = grid.frame(at: Double(i) / 60)
        }
        #expect(strip.state == VisibleRows(overlapping: 0..<4, fullyVisible: 1..<3))
        #expect(grid.state == VisibleRows(overlapping: 0..<12, fullyVisible: 3..<9))
    }

    @Test func tallRowAndCompletelyCoveredViewport() {
        let rt = make(height: 120, rowHeight: 300)
        #expect(rt.state.detail == VisibleRows(overlapping: 0..<1))
        scroll(rt, by: 20)
        #expect(rt.state.fully == [0..<0])
        #expect(rt.state.reports == 1)
        let covered = make(inset: Vec2(120, 80))
        #expect(covered.state.detail == VisibleRows())
        #expect(covered.state.fully == [0..<0])
        #expect(covered.state.reports == 1)
    }

    @Test func rawRubberBandPreservesClippingWhileLegacyRangeIsClamped() throws {
        let rt = make(height: 100, rowHeight: 50)
        let list = try #require(rt.virtualLists.values.first)
        let prefix = list.computeOffsets(estimated: 50).prefix
        #expect(list.visibleRange(offset: -20, viewport: 100, prefix: prefix, count: 50) == 0..<2)
        let report = list.visibleRowsWithInset(scroll: -20, pinned: false, prefix: prefix, leading: 0, trailing: 0)
        #expect(report == VisibleRows(overlapping: 0..<2, fullyVisible: 0..<1))
        let fractional = list.visibleRowsWithInset(scroll: 0.75, pinned: false, prefix: prefix, leading: -10, trailing: 0)
        #expect(fractional == VisibleRows(overlapping: 0..<3, fullyVisible: 0..<2))
    }

    @Test(arguments: [false, true])
    func jumpsReportOnlyTheMeasuredLandingWithinTheFrame(commit: Bool) {
        let rt = make(count: 1_000, commit: commit)
        let reports = rt.state.reports
        let views = rt.presentViewCommits()
        _ = rt.updateIf { _, tx in
            tx.scrollToInstant("scroll", x: 0, y: 5600)
            return false
        }
        _ = rt.frame(at: rt.currentTime + 1.0 / 60)
        #expect(rt.state.detail == VisibleRows(overlapping: 100..<104, fullyVisible: 100..<103))
        #expect(rt.state.reports == reports + 1)
        #expect(rt.presentViewCommits() - views == (commit ? 1 : 0))
    }
}
