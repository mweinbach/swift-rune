// crates/rune/tests/public_api/virtual_rows_overscan.rs
import Rune
import Testing

@Suite("Public virtual row windows")
struct PublicVirtualOverscanTests {
    private struct Scenario {
        var overscan: (Float, Float)?
        var tick = 0
    }

    private func rows<S>(_ rt: Runtime<S>) -> [Int] {
        rt.elements().compactMap { element in
            guard let key = element.key, key.first == "r" else { return nil }
            return Int(key.dropFirst())
        }.sorted()
    }

    private func rest<S>(_ rt: Runtime<S>, _ t: inout Double) {
        for _ in 0..<120 {
            t += 1.0 / 120
            _ = rt.renderFrame(at: t)
            if !rt.isAnimating && !rt.isStale && rt.pollWakeDeadline() == nil { return }
        }
        Issue.record("Virtual list did not become idle after 120 frames")
    }

    @Test func instantJumpUsesTheSameBudgetAsTheRustTable() {
        // Keep one element per row so this checks public ranges without
        // repeatedly shaping the eight columns of the performance fixture.
        func jump(_ overscan: (Float, Float)?) -> [Int] {
            let rt = Runtime(state: 10_000, viewport: Vec2(1100, 700), pixelScale: 2) { count, _ in
                var list: El<Int> = col().key("rows").wFull().growth()
                    .virtualRows(count, 22, key: { _, i in "r\(i)" }) { _, _ in el().h(22).wFull() }
                    .virtualRowsVersion(count)
                if let overscan { list = list.virtualOverscan(overscan.0, overscan.1) }
                return col().sizeFull()
                    .child(col().key("table").wFull().h(600).scrollY(stickBottom: false).child(list))
            }
            var t = 0.0
            rest(rt, &t)
            rt.update(at: t) { _, tx in tx.scrollToInstant("table", x: 0, y: 5000 * 22) }
            rest(rt, &t)
            let n = rt.stats.commits
            rest(rt, &t)
            #expect(rt.stats.commits == n)
            return rows(rt)
        }
        let byDefault = jump(nil)
        #expect(byDefault == Array(4949...5078))
        #expect(jump((2, 1.75)) == byDefault)
        #expect(jump((0.5, 0.25)) == Array(4987...5040))
        #expect(jump((0, 0)) == Array(5000...5027))
    }

    @Test func changingOverscanOnTheMemoRootRetainsTheBuilder() {
        final class Counts { var builds = 0 }
        let counts = Counts()
        let rt = Runtime(state: Scenario(), viewport: Vec2(300, 200)) { s, _ in
            var list: El<Scenario> = memo("vlist", 0) {
                counts.builds += 1
                return col().wFull().growth().virtualRows(500, 20, key: { _, i in "r\(i)" }) { _, _ in
                    el().h(20)
                }
            }
            if let (o, e) = s.overscan { list = list.virtualOverscan(o, e) }
            return col().sizeFull().child(text("tick \(s.tick)").h(0))
                .child(col().key("scroll").wFull().h(200).scrollY(stickBottom: false).child(list))
        }
        var t = 0.0
        rest(rt, &t)
        rt.update(at: t) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 2000) }
        rest(rt, &t)
        #expect(rows(rt).count >= 45)
        rt.update(at: t) { s, _ in s.overscan = (0.5, 0.25); s.tick += 1 }
        rest(rt, &t)
        #expect((18...24).contains(rows(rt).count))
        rt.update(at: t) { s, _ in s.overscan = (0, 0); s.tick += 1 }
        rest(rt, &t)
        #expect((9...12).contains(rows(rt).count))
        #expect(counts.builds == 1)
    }

    @Test func eagerRowsAlsoRespectOverscan() {
        func measure(_ overscan: (Float, Float)?) -> Int {
            let rt = Runtime(state: (), viewport: Vec2(300, 200)) { _, _ in
                var list: El<Void> = col().key("rows").wFull().growth().virtualize(20)
                    .children((0..<200).map { el().key("r\($0)").h(20) })
                if let (o, e) = overscan { list = list.virtualOverscan(o, e) }
                return col().key("scroll").sizeFull().scrollY(stickBottom: false).child(list)
            }
            var t = 0.0
            rest(rt, &t)
            rt.update(at: t) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 2000) }
            rest(rt, &t)
            return rows(rt).count
        }
        #expect(measure(nil) >= 45)
        #expect((18...24).contains(measure((0.5, 0.25))))
    }

    @Test func degenerateMarginsBecomeIdleWithoutExtraCommits() {
        let cases: [(Float, Float, Float)] = [
            (0, 0, 0), (0, 0, 6), (0.5, 0.5, 0), (0.5, 5, 0), (-1, -2, 0),
            (.nan, 0.25, 0), (0.5, .nan, 0), (.infinity, 0.25, 0), (0.5, .infinity, 0),
            (-.infinity, -.infinity, 0), (50, 50, 0)
        ]
        for (o, e, gap) in cases {
            let rt = Runtime(state: (), viewport: Vec2(300, 200)) { _, _ in
                let list: El<Void> = col().key("rows").wFull().gap(gap).growth()
                    .virtualRows(500, 20, key: { _, i in "r\(i)" }) { _, _ in el().h(20) }
                    .virtualOverscan(o, e)
                return col().key("scroll").sizeFull().scrollY(stickBottom: false).child(list)
            }
            var t = 0.0
            _ = rt.renderFrame(at: t)
            rt.update(at: t) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 2000) }
            rest(rt, &t)
            let count = rt.stats.commits
            for _ in 0..<5 { rest(rt, &t) }
            #expect(rt.stats.commits == count)
        }
    }
}
