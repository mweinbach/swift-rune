import Foundation
import Testing
@testable import Rune

/// Upstream 8a40d5952 (`runtime/commit/remount/tests.rs`, `runtime/tests/relayout.rs`): per-list
/// remount eligibility, direct `scrollXY` `virtualRows`, the debug-only fallback warning, and the
/// `FrameStats` commit-kind counters.
@Suite("Sync3355 runtime virtual: remount eligibility and FrameStats counters (8a40d5952)", .serialized, PerfWarningScope())
struct Sync3355RuntimeVirtualRemountTests {
    final class Counter: @unchecked Sendable {
        var views = 0
        var memoBuilds = 0
    }

    private struct Clock {
        var t: Double = 0
        mutating func next() -> Double {
            t += 1.0 / 120.0
            return t
        }
    }

    private func settle<S>(_ rt: Runtime<S>, _ clock: inout Clock, frames: Int = 90) {
        for _ in 0..<frames { _ = rt.frame(at: clock.next()) }
    }

    private func shown<S>(_ rt: Runtime<S>) -> [(String, [Int])] {
        rt.elements()
            .filter {
                $0.visible[2] > 0.0
                    && $0.visible[3] > 0.0
                    && !$0.path.contains("__v_")
                    && !(rt.virtualLists[$0.path] != nil && $0.fill.a == 0.0)
            }
            .sorted { $0.path < $1.path }
            .map { e in (e.path, e.rect.map { Int(($0 * 100.0).rounded()) }) }
    }

    private func expectShownMatch<S>(_ a: Runtime<S>, _ b: Runtime<S>, _ label: String) {
        let sa = shown(a)
        let sb = shown(b)
        #expect(sa.count == sb.count, "\(label): shown count \(sa.count) vs \(sb.count)")
        for (pa, pb) in zip(sa, sb) {
            #expect(pa.0 == pb.0 && pa.1 == pb.1, "\(label): \(pa) vs \(pb)")
        }
    }

    private func expectStatsSum<S>(_ rt: Runtime<S>, sourceLocation: SourceLocation = #_sourceLocation) {
        let s = rt.stats
        #expect(s.rebuilds + s.relayouts + s.remounts == s.commits,
                "rebuilds (\(s.rebuilds)) + relayouts (\(s.relayouts)) + remounts (\(s.remounts)) must equal commits (\(s.commits))",
                sourceLocation: sourceLocation)
    }

    private func wheel<S>(_ rt: Runtime<S>, x: Float, y: Float, dx: Float = 0, dy: Float, _ clock: inout Clock) {
        rt.wheel(WheelEvent(dx: dx, dy: dy), at: Vec2(x, y), now: clock.t)
        _ = rt.frame(at: clock.next())
    }

    /// The reference runtime runs `view` on every commit (`full.commit.set_reuse_scale(NAN)`).
    private func fullWheel<S>(_ rt: Runtime<S>, x: Float, y: Float, dx: Float = 0, dy: Float, _ clock: inout Clock) {
        rt.invalidate(at: clock.t)
        rt.wheel(WheelEvent(dx: dx, dy: dy), at: Vec2(x, y), now: clock.t)
        _ = rt.frame(at: clock.next())
    }

    // MARK: - FrameStats counters

    @Test("FrameStats counts rebuilds, relayouts and remounts exactly (frame_stats_counts_rebuilds_relayouts_and_remounts_exactly)")
    func frameStatsCountsCommitKinds() {
        struct App { var tick = 0; var readRow0 = false }
        let rt = Runtime<App>(state: App(), viewport: Vec2(400, 240), pixelScale: 1) { s, cx in
            if s.readRow0 { _ = cx.layout("r0") }
            let rows: El<App> = col().key("rows").wFull().growth()
                .virtualRows(300, 28, key: { _, i in "r\(i)" }) { a, i in
                    row().wFull().h(28).child(text("Row \(i) (\(a.tick))"))
                }
            return col().wFull().hFull().child(col().key("vp").wFull().hFull().scrollY(stickBottom: false).child(rows))
        }
        var clock = Clock()
        _ = rt.frame(at: 0)
        #expect(rt.stats.commits == 1)
        #expect(rt.stats.rebuilds == 1)
        #expect(rt.stats.relayouts == 0)
        #expect(rt.stats.remounts == 0)
        settle(rt, &clock)
        expectStatsSum(rt)

        // 1. A width-only resize lays the last tree out again.
        let (rb0, rl0, rm0) = (rt.stats.rebuilds, rt.stats.relayouts, rt.stats.remounts)
        rt.setViewport(Vec2(460, 240), pixelScale: 1)
        #expect(rt.nextCommitKind() == .relayout)
        _ = rt.frame(at: clock.next())
        #expect(rt.stats.rebuilds == rb0, "width resize must not rebuild")
        #expect(rt.stats.relayouts == rl0 + 1, "width resize must increment relayouts")
        #expect(rt.stats.remounts == rm0, "width resize must not count as remount")
        expectStatsSum(rt)

        // 2. A virtual scroll remounts.
        let (rb1, rl1, rm1) = (rt.stats.rebuilds, rt.stats.relayouts, rt.stats.remounts)
        for _ in 0..<25 { wheel(rt, x: 200, y: 120, dy: -100, &clock) }
        #expect(rt.stats.rebuilds == rb1, "virtual scroll must not rebuild")
        #expect(rt.stats.relayouts == rl1, "virtual scroll must not relayout")
        #expect(rt.stats.remounts > rm1, "virtual scroll must increment remounts")
        expectStatsSum(rt)

        // 3. A state change rebuilds.
        let (rb2, rl2, rm2) = (rt.stats.rebuilds, rt.stats.relayouts, rt.stats.remounts)
        rt.update(at: clock.t) { a, _ in
            a.tick += 1
            a.readRow0 = true
        }
        _ = rt.frame(at: clock.next())
        #expect(rt.stats.rebuilds == rb2 + 1, "state update must increment rebuilds")
        #expect(rt.stats.relayouts == rl2)
        #expect(rt.stats.remounts == rm2)
        expectStatsSum(rt)

        // 4. Scrolling back so r0's layout read flips makes the remount fall back to a rebuild.
        settle(rt, &clock, frames: 30)
        let rb3 = rt.stats.rebuilds
        for _ in 0..<30 { wheel(rt, x: 200, y: 120, dy: 200, &clock) }
        #expect(rt.stats.rebuilds > rb3, "layout read flip during scroll must count as rebuild")
        expectStatsSum(rt)
    }

    // MARK: - Direct scrollXY virtualRows

    @Test("scrollXY remounts virtual rows wrapped or placed directly in the viewport without running view (relayout.rs)")
    func scrollXYRemountsNestedAndDirectVirtualRows() {
        for nested in [true, false] {
            let counter = Counter()
            let rt = Runtime<Int>(state: 0, viewport: Vec2(400, 240), pixelScale: 1) { _, _ in
                counter.views += 1
                let rows: El<Int> = col().key("rows").w(900).shrink(0)
                    .virtualRows(400, 24, key: { _, i in "r\(i)" }) { _, i in
                        row().w(900).h(24).child(text("Row \(i)"))
                    }
                let content: El<Int> = nested ? col().w(900).shrink(0).child(rows) : rows
                return col().wFull().hFull().child(col().key("vp").size(400, 240).scrollXY().child(content))
            }
            var clock = Clock()
            _ = rt.frame(at: 0)
            _ = rt.frame(at: clock.next())
            rt.stateUnchangedSinceBuild = true
            #expect(rt.nextCommitKind() == .remount, "nested=\(nested)")
            #expect(rt.remountCheck() == .ready, "nested=\(nested)")

            let before = counter.views
            wheel(rt, x: 200, y: 120, dy: -900, &clock)
            settle(rt, &clock)
            #expect(counter.views == before, "vertical scroll of scrollXY virtual_rows (nested=\(nested)) must remount with zero view runs")
            #expect(rt.stats.remounts > 0, "nested=\(nested): must record remount commits")
            expectStatsSum(rt)
        }
    }

    @Test("A list straight in scrollXY and a sibling pane both remount with exact parity (direct_scroll_xy_and_sibling_pane_both_remount_with_exact_parity)")
    func directScrollXYAndSiblingPaneRemount() {
        func make(_ counter: Counter) -> Runtime<Int> {
            Runtime<Int>(state: 0, viewport: Vec2(700, 320), pixelScale: 1) { _, _ in
                counter.views += 1
                let tree: El<Int> = col().key("tree_rows").wFull().growth()
                    .virtualRows(2_000, 28, key: { _, i in "t\(i)" }) { _, i in
                        let w: Float = (30..<55).contains(i) ? 720 : 180
                        return row().w(w).h(28).child(text("Tree \(i)").key("lbl"))
                    }
                let paneA = col().key("tree_vp").w(260).hFull().scrollXY().child(tree)
                let details: El<Int> = col().key("detail_rows").wFull().growth()
                    .virtualRows(2_000, 28, key: { _, i in "d\(i)" }) { _, i in
                        row().wFull().h(28).child(text("Detail \(i)").key("lbl"))
                    }
                let paneB = col().key("detail_vp").grow(1).hFull().scrollY(stickBottom: false).child(details)
                return row().wFull().hFull().child(paneA).child(paneB)
            }
        }
        let counter = Counter()
        let rt = make(counter)
        let full = make(Counter())
        var clock = Clock()
        var fullClock = Clock()
        _ = rt.frame(at: 0)
        _ = full.frame(at: 0)
        settle(rt, &clock)
        settle(full, &fullClock)
        expectStatsSum(rt)

        // 1. Scroll pane B while pane A sits straight in scrollXY().
        let views0 = counter.views
        let rebuilds0 = rt.stats.rebuilds
        let remounts0 = rt.stats.remounts
        for step in 0..<30 {
            wheel(rt, x: 500, y: 160, dy: -110, &clock)
            fullWheel(full, x: 500, y: 160, dy: -110, &fullClock)
            expectShownMatch(rt, full, "pane B step \(step)")
        }
        #expect(counter.views == views0, "scrolling pane B must not run view")
        #expect(rt.stats.rebuilds == rebuilds0, "scrolling pane B must record zero rebuilds")
        #expect(rt.stats.remounts > remounts0, "scrolling pane B must record remount commits")
        expectStatsSum(rt)

        // 2. Scroll pane A (straight in scrollXY()) into and past its wide rows.
        let views1 = counter.views
        let rebuilds1 = rt.stats.rebuilds
        let remounts1 = rt.stats.remounts
        for step in 0..<25 {
            wheel(rt, x: 120, y: 160, dy: -60, &clock)
            fullWheel(full, x: 120, y: 160, dy: -60, &fullClock)
            expectShownMatch(rt, full, "pane A down step \(step)")
        }
        settle(rt, &clock, frames: 40)
        settle(full, &fullClock, frames: 40)
        for _ in 0..<15 {
            wheel(rt, x: 120, y: 160, dx: -80, dy: 0, &clock)
            fullWheel(full, x: 120, y: 160, dx: -80, dy: 0, &fullClock)
        }
        settle(rt, &clock, frames: 30)
        settle(full, &fullClock, frames: 30)
        let rtX = rt.scrollOffset(forKey: "tree_vp").x
        let fullX = full.scrollOffset(forKey: "tree_vp").x
        #expect(rtX > 10, "wide rows entering via remount must allow horizontal scroll (got \(rtX))")
        #expect(abs(rtX - fullX) < 0.5, "horizontal scroll offset parity: rt=\(rtX), full=\(fullX)")
        for step in 0..<60 {
            wheel(rt, x: 120, y: 160, dy: -120, &clock)
            fullWheel(full, x: 120, y: 160, dy: -120, &fullClock)
            expectShownMatch(rt, full, "pane A past-wide step \(step)")
        }
        settle(rt, &clock, frames: 40)
        settle(full, &fullClock, frames: 40)
        let rtXAfter = rt.scrollOffset(forKey: "tree_vp").x
        let fullXAfter = full.scrollOffset(forKey: "tree_vp").x
        #expect(rtXAfter < 1, "scroll.x must clamp back once wide rows unmount (got \(rtXAfter))")
        #expect(abs(rtXAfter - fullXAfter) < 0.5, "horizontal clamp parity: rt=\(rtXAfter), full=\(fullXAfter)")
        #expect(counter.views == views1, "scrolling direct scroll_xy virtual_rows must run 0 views")
        #expect(rt.stats.rebuilds == rebuilds1, "scrolling direct scroll_xy virtual_rows must record 0 rebuilds")
        #expect(rt.stats.remounts > remounts1, "scrolling direct scroll_xy virtual_rows must record remounts")
        expectStatsSum(rt)
    }

    @Test("A list beside a header in a multi-child scrollXY viewport remounts with exact parity")
    func multiChildScrollXYRemounts() {
        func make(_ counter: Counter) -> Runtime<Int> {
            Runtime<Int>(state: 0, viewport: Vec2(320, 240), pixelScale: 1) { _, _ in
                counter.views += 1
                let header: El<Int> = row().key("hdr").w(300).h(32).child(text("Header"))
                let rows: El<Int> = col().key("rows").wFull().growth()
                    .virtualRows(400, 28, key: { _, i in "r\(i)" }) { _, i in
                        row().w(i > 30 ? 640 : 240).h(28).child(text("Row \(i)"))
                    }
                return col().size(320, 240).child(col().key("vp").wFull().h(240).scrollXY().child(header).child(rows))
            }
        }
        let counter = Counter()
        let rt = make(counter)
        let full = make(Counter())
        var clock = Clock()
        var fullClock = Clock()
        _ = rt.frame(at: 0)
        _ = full.frame(at: 0)
        settle(rt, &clock)
        settle(full, &fullClock)
        let views0 = counter.views
        let remounts0 = rt.stats.remounts
        for step in 0..<30 {
            wheel(rt, x: 160, y: 120, dy: -100, &clock)
            fullWheel(full, x: 160, y: 120, dy: -100, &fullClock)
            expectShownMatch(rt, full, "multi-child step \(step)")
        }
        #expect(counter.views == views0, "multi-child scroll_xy virtual_rows must not rebuild view")
        #expect(rt.stats.remounts > remounts0)
        expectStatsSum(rt)
    }

    @Test("An untouched eager list in another pane does not force a scrolling list to rebuild")
    func untouchedEagerListDoesNotForceSiblingRebuild() {
        struct App { var tick = 0 }
        func make(_ counter: Counter) -> Runtime<App> {
            Runtime<App>(state: App(), viewport: Vec2(640, 260), pixelScale: 1) { s, _ in
                counter.views += 1
                let eagerRows: [El<App>] = (0..<40).map { i in
                    memo("eager-row-\(i)", UInt64(i)) {
                        counter.memoBuilds += 1
                        return row().wFull().h(32).child(text("Eager \(i)"))
                    }.key("e\(i)")
                }
                let eager: El<App> = col().key("eager_rows").wFull().growth().virtualize(32).children(eagerRows)
                let paneA = col().key("eager_vp").w(240).hFull().scrollY(stickBottom: false).child(eager)
                let indexed: El<App> = col().key("indexed_rows").wFull().growth()
                    .virtualRows(500, 28, key: { _, i in "b\(i)" }) { a, i in
                        row().wFull().h(28).child(text("Row \(i) (\(a.tick))"))
                    }
                let paneB = col().key("indexed_vp").grow(1).hFull().scrollY(stickBottom: false).child(indexed)
                return row().wFull().hFull().child(paneA).child(paneB)
            }
        }
        let counter = Counter()
        let rt = make(counter)
        let full = make(Counter())
        var clock = Clock()
        var fullClock = Clock()
        _ = rt.frame(at: 0)
        _ = full.frame(at: 0)
        settle(rt, &clock)
        settle(full, &fullClock)
        rt.update(at: clock.t) { _, tx in tx.scrollToInstant("eager_vp", x: 0, y: 700) }
        full.update(at: fullClock.t) { _, tx in tx.scrollToInstant("eager_vp", x: 0, y: 700) }
        settle(rt, &clock, frames: 10)
        settle(full, &fullClock, frames: 10)

        let views0 = counter.views
        let rebuilds0 = rt.stats.rebuilds
        let remounts0 = rt.stats.remounts
        let memos0 = counter.memoBuilds
        for step in 0..<30 {
            wheel(rt, x: 440, y: 130, dy: -100, &clock)
            fullWheel(full, x: 440, y: 130, dy: -100, &fullClock)
            expectShownMatch(rt, full, "isolated pane B step \(step)")
        }
        #expect(counter.views == views0, "untouched eager pane A must not force pane B to run view")
        #expect(rt.stats.rebuilds == rebuilds0, "untouched eager pane A must not force rebuilds")
        #expect(rt.stats.remounts > remounts0, "pane B scroll must record remount commits")

        rt.update(at: clock.t) { a, _ in a.tick += 1 }
        _ = rt.frame(at: clock.next())
        #expect(counter.memoBuilds == memos0, "pane A's memos must survive pane B's remount commits without eviction")
        expectStatsSum(rt)
    }

    // MARK: - Remount fallback warning

    @Test("A scroll-only fallback names the blocking list once; a small eager list stays quiet")
    func remountFallbackWarnsOnceAndEagerListStaysQuiet() {
        do {
            PerfWarn.resetForTesting()
            PerfWarn.testEnabledOverride = true
            // Every 40th row of the outer list holds a nested virtual list: a row like that
            // entering the window cannot be expanded by the retained-tree remount.
            let rt = Runtime<Int>(state: 0, viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
                let outer: El<Int> = col().key("outer_list").wFull().growth()
                    .virtualRows(400, 24, key: { _, i in "o\(i)" }) { _, i in
                        if i % 40 == 39 {
                            return col().key("inner").wFull().h(120).scrollY(stickBottom: false).child(
                                col().key("inner_rows").wFull()
                                    .virtualRows(50, 24, key: { _, j in "s\(j)" }) { _, j in row().wFull().h(24).child(text("Step \(j)")) }
                            )
                        }
                        return row().wFull().h(24).child(text("Row \(i)"))
                    }
                return col().size(400, 200).child(col().key("vp").wFull().h(200).scrollY(stickBottom: false).child(outer))
            }
            var clock = Clock()
            _ = rt.frame(at: 0)
            settle(rt, &clock, frames: 30)
            _ = PerfWarn.takeTestLog()
            let rebuilds0 = rt.stats.rebuilds
            for _ in 0..<40 { wheel(rt, x: 200, y: 100, dy: -100, &clock) }
            let log = PerfWarn.takeTestLog()
            let warns = log.filter { $0.contains("forced a full view rebuild") }
            #expect(rt.stats.rebuilds > rebuilds0, "an entering row with a nested list falls back to Rebuild")
            #expect(warns.count == 1, "expected exactly one fallback warning, got \(log)")
            #expect(warns.first?.contains("outer_list") == true, "\(warns)")
            if case .listBlocked(let path, let blocker) = rt.remountCheck() {
                #expect(path.contains("outer_list"))
                #expect(blocker == .enteringRowNestsVirtual)
            }
            expectStatsSum(rt)

            let eager = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
                let rows: [El<Int>] = (0..<50).map { i in row().key("r\(i)").wFull().h(24).child(text("R \(i)")) }
                return col().size(300, 200).child(
                    col().key("vp").wFull().h(200).scrollY(stickBottom: false).child(
                        col().key("small_eager").wFull().growth().virtualize(24).children(rows)
                    )
                )
            }
            var eagerClock = Clock()
            _ = eager.frame(at: 0)
            _ = PerfWarn.takeTestLog()
            for _ in 0..<15 { wheel(eager, x: 150, y: 100, dy: -80, &eagerClock) }
            let eagerLog = PerfWarn.takeTestLog()
            #expect(eagerLog.allSatisfy { !$0.contains("forced a full view rebuild") },
                    "small eager .virtualize(..) must not emit remount-fallback warning: \(eagerLog)")
        }
    }

    @Test("RemountBlocker reasons mirror upstream; eager virtualize stays silent")
    func remountBlockerWarnings() {
        #expect(RemountBlocker.eagerVirtualize.warning == nil)
        for blocker in RemountBlocker.allCases where blocker != .eagerVirtualize {
            #expect(blocker.warning?.isEmpty == false)
        }
        #expect(RemountBlocker.directInGrowth.warning?.contains("growth") == true)
        #expect(RemountBlocker.virtualItemsScrollX.warning?.contains("scrolls horizontally") == true)
    }
}
