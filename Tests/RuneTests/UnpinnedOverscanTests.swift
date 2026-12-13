import Testing
import RuneMotion
@testable import Rune

@Suite("Restored virtual viewports and deferred offscreen rows")
struct UnpinnedOverscanTests {
    private final class Runs {
        var views = 0
        var builds = 0
    }

    private func tabbed(edge: Float, noAnchor: Bool = false, runs: Runs) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(300, 300), pixelScale: 1) { tab, _ in
            runs.views += 1
            let rows: El<Int> = col().key("rows-\(tab)").wFull().growth()
                .virtualOverscan(0.5, edge).noScrollAnchor(noAnchor)
                .virtualRows(count: 100, estimatedRowHeight: 30, key: { _, i in "t\(tab)-r\(i)" }) { _, i in
                    memo("t\(tab)-r\(i)", deps: 0) {
                        runs.builds += 1
                        return el().wFull().h(30).bg(.white)
                    }
                }
            return col().key("scroll-\(tab)").size(300, 300).scrollY(stickBottom: true).child(rows)
        }
        rt.settleAll()
        for frame in 0...15 { _ = rt.frame(at: Double(frame) / 120) }
        rt.update(at: 0.2) { _, tx in tx.scrollKeyTo("t0-r40", at: 30) }
        for frame in 0...15 { _ = rt.frame(at: 0.2 + Double(frame) / 120) }
        return rt
    }

    private func park(_ rt: Runtime<Int>, at t: Double) {
        rt.update(at: t) { tab, tx in tab = 1; tx.settle() }
        for frame in 0...15 { _ = rt.frame(at: t + Double(frame) / 120) }
    }

    private func restore(_ rt: Runtime<Int>, row: Int, at t: Double) throws -> RuntimeVirtualListState {
        rt.update(at: t) { tab, tx in
            tab = 0
            tx.settleKeepScroll()
            tx.scrollKeyTo("t0-r\(row)", at: 30)
        }
        _ = rt.frame(at: t)
        let key = "t0-r\(row)"
        let item = try #require(rt.element(byKey: key))
        #expect(abs(item.rect[1] - 30) <= 0.5)
        let list = try #require(rt.virtualLists.values.first { $0.lastKeys.first == "t0-r0" })
        #expect(!rt.wasPinnedToBottom.contains(list.scrollPath))
        #expect(list.lastMountedRange.contains(row - 1))
        #expect(list.lastMountedRange.contains(row + 8))
        return list
    }

    @Test func restoringOnlyPaysForVisibleRowsAndASmallGuard() throws {
        for edge: Float in [0.25, 0] {
            let runs = Runs()
            let rt = tabbed(edge: edge, runs: runs)
            #expect(rt.scrollOffset(forKey: "scroll-0").y == 1170)
            park(rt, at: 0.4)
            let before = runs.views
            runs.builds = 0
            let first = try restore(rt, row: 40, at: 0.6)
            #expect(runs.views == before + 1)
            #expect(first.lastMountedRange.count <= 13)
            #expect(runs.builds <= 13)
            #expect(first.deferredOverscan && first.wantsMoreFrames)
            #expect(rt.animSources & ~AnimSource.virtualFill == 0)
            let visible = (39...48).map { rt.element(byKey: "t0-r\($0)")?.rect }
            #expect(visible.allSatisfy { $0 != nil })
            _ = rt.frame(at: 0.6 + 1.0 / 120.0)
            let next = try #require(rt.virtualLists.values.first { $0.lastKeys.first == "t0-r0" })
            #expect(next.lastMountedRange.count >= 18)
            #expect(!next.deferredOverscan && !next.wantsMoreFrames)
            #expect(rt.element(byKey: "t0-r40")?.rect[1] == 30)
            #expect(runs.views == before + 1)
            #expect(rt.scrollOffset(forKey: "scroll-0").y == 1170)
            #expect((39...48).map { rt.element(byKey: "t0-r\($0)")?.rect } == visible)
            #expect(!rt.lastVirtualFillWanted)
        }
    }

    @Test func uncoveredJumpMountsTheDestinationBeforeReturning() throws {
        let rt = tabbed(edge: 0.25, runs: Runs())
        park(rt, at: 0.4)
        _ = try restore(rt, row: 5, at: 0.6)
        #expect(rt.scrollOffset(forKey: "scroll-0").y == 120)
    }

    @Test func listsWithoutAnchoringPayForTheWholeGuardOnLanding() throws {
        let rt = tabbed(edge: 0, noAnchor: true, runs: Runs())
        park(rt, at: 0.4)
        let restored = try restore(rt, row: 40, at: 0.6)
        #expect(restored.lastMountedRange.count >= 18)
        #expect(!restored.deferredOverscan && !restored.wantsMoreFrames)
        #expect(!rt.lastVirtualFillWanted)
    }
}
