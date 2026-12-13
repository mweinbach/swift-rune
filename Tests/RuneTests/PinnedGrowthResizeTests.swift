import RuneMotion
import Testing
@testable import Rune

@Suite("Pinned growth through animated row replacement")
struct PinnedGrowthResizeTests {
    private struct Feed {
        var keys: [String]
        var pinned = true
        var reports: [Bool] = []
    }

    private func makeRuntime(virtual: Bool, count: Int, toggle: Bool) -> Runtime<Feed> {
        let keys = (0..<count).map { "r\($0)" }
        return Runtime(state: Feed(keys: keys), viewport: Vec2(300, 600), pixelScale: 1) { state, _ in
            var rows: El<Feed> = col().key("rows").wFull().growth()
            if virtual {
                rows = rows.virtualRows(
                    count: state.keys.count, estimatedRowHeight: 60,
                    key: { feed, i in feed.keys[i] }, build: { _, _ in el().wFull().h(60) }
                )
            } else {
                rows = rows.children(state.keys.map { el().key($0).wFull().h(60) })
            }
            return col().wFull().hFull().child(
                col().key("scroll").wFull().h(400).scrollY(stickBottom: state.pinned)
                    .onAtBottom { feed, pinned in
                        feed.reports.append(pinned)
                        if toggle { feed.pinned = pinned }
                    }
                    .child(rows)
            )
        }
    }

    private func stabilize(_ rt: Runtime<Feed>) throws {
        _ = rt.frame(at: 0)
        for _ in 0..<240 where rt.isAnimating { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
        let offset = try #require(rt.scrollOffsetF64(forKey: "scroll"))
        let extent = try #require(rt.scrollMaxF64(forKey: "scroll"))
        let initial = Double(rt.state.keys.count * 60 - 400)
        #expect(offset == SIMD2(0, initial))
        #expect(extent == offset)
        let pinned = rt.scrollPinned(forKey: "scroll")
        #expect(pinned == true)
        rt.state.reports.removeAll(keepingCapacity: true)
    }

    private func checkPin(_ rt: Runtime<Feed>, shrinking: Bool = false) throws {
        let target = Double(rt.state.keys.count * 60 - 400)
        var previous: Double = 3200
        var issues: [String] = []
        for frame in 0..<90 {
            _ = rt.frame(at: rt.currentTime + 1.0 / 60)
            let offset = try #require(rt.scrollOffsetF64(forKey: "scroll")).y
            let limit = try #require(rt.scrollMaxF64(forKey: "scroll")).y
            let pinned = rt.scrollPinned(forKey: "scroll")
            if abs(limit - offset) > 0.5 || pinned != true || !rt.state.pinned {
                issues.append("frame \(frame) detached at \(offset) of \(limit)")
            }
            if shrinking && limit > previous + 1e-4 {
                issues.append("frame \(frame) max rose from \(previous) to \(limit)")
            }
            previous = limit
        }
        let reports = rt.state.reports
        #expect(issues.isEmpty, "\(issues.prefix(3))")
        #expect(reports.isEmpty)
        let offset = try #require(rt.scrollOffsetF64(forKey: "scroll")).y
        #expect(abs(offset - target) < 0.05)
        #expect(abs(previous - target) < 0.05)
    }

    @Test(arguments: [false, true])
    func staysPinnedThroughShrinkAppendAndReplacement(virtual: Bool) throws {
        let rt = makeRuntime(virtual: virtual, count: 60, toggle: false)
        try stabilize(rt)
        rt.update { state, _ in state.keys.removeLast(10) }
        try checkPin(rt, shrinking: true)
        rt.update { state, _ in state.keys += (50..<55).map { "r\($0)" } }
        try checkPin(rt)
        rt.update { state, _ in
            state.keys.removeLast(2)
            state.keys += (0..<4).map { "new\($0)" }
        }
        try checkPin(rt)
        rt.wheel(WheelEvent(dy: 180), at: Vec2(150, 200), now: rt.currentTime)
        for _ in 0..<30 { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
        let offset = try #require(rt.scrollOffsetF64(forKey: "scroll")).y
        let limit = try #require(rt.scrollMaxF64(forKey: "scroll")).y
        let reports = rt.state.reports
        let pinned = rt.scrollPinned(forKey: "scroll")
        #expect(pinned == false)
        #expect(offset < limit - 10)
        #expect(reports == [false])
    }

    @Test func chatFeedbackStaysPinnedWhenDroppingMoreThanAMountedWindow() throws {
        let rt = makeRuntime(virtual: true, count: 120, toggle: true)
        try stabilize(rt)
        rt.update { state, _ in state.keys.removeLast(50) }
        try checkPin(rt)
    }
}
