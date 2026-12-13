import Testing
@testable import Rune

@MainActor
@Suite("Live layout dimensions")
struct LiveSizeTests {
    final class Probe: @unchecked Sendable {
        var calls = 0
        var observed: Float = 0
        var presses = 0
        let width = Live<Float>(112)
        let height = Live<Float>(60)
    }

    private func rect<S>(_ rt: Runtime<S>, _ key: String) throws -> [Float] {
        try #require(rt.element(byKey: key)?.rect)
    }

    private func pane<S>(_ width: Float, live: Probe? = nil) -> El<S> {
        var box: El<S> = col().key("body").w(width).p(6)
            .child(text("Wrapping text for a splitter pane with room to spare").key("text").wFull().wrap(.wrap))
        if let live { box = box.liveWidth(live.width) }
        return row().sizeFull().itemsStart().gap(7)
            .child(box).child(text("tail").key("tail"))
    }

    @Test func draggingMatchesFreshLayoutWithoutViewReentry() throws {
        let probe = Probe()
        let rt = Runtime(state: probe, viewport: Vec2(500, 300), pixelScale: 2) { s, _ in
            s.calls += 1
            return pane(99, live: s)
        }
        _ = rt.frame(at: 0)
        let commits = rt.commitCount
        var t = 0.0
        for width: Float in [112, 160, 240.5, 67.25, 310, 112] {
            t += 0.01
            probe.width.set(width)
            _ = rt.frame(at: t)
            let fresh = Runtime(state: width, viewport: Vec2(500, 300), pixelScale: 2) { w, _ in pane(w) }
            _ = fresh.frame(at: 0)
            for key in ["body", "text", "tail"] {
                let reference = try rect(fresh, key)
                #expect(try rect(rt, key) == reference, "\(width), \(key)")
            }
            #expect(rt.commitCount == commits)
            #expect(probe.calls == 1)
        }
        #expect(rt.liveLayoutGeneration == 5)
        let before = try rect(rt, "tail")
        rt.update { _, tx in tx.instant() }
        _ = rt.frame(at: 1)
        #expect(try rect(rt, "tail") == before)
    }

    @Test func controlsFollowBothAxesAndClampSaturatedSamples() throws {
        let p = Probe()
        let rt = Runtime(state: p, viewport: Vec2(500, 160), pixelScale: 1) { s, _ in
            s.calls += 1
            return col().sizeFull().itemsStart().child(
                row().key("box").size(30, 30).liveWidth(s.width).liveHeight(s.height)
                    .onClick { state, tx in state.presses += 1; tx.liveOnly() }
            )
        }
        _ = rt.frame(at: 0)
        let commits = rt.commitCount
        #expect(try rect(rt, "box") == [0, 0, 112, 60])
        rt.update { s, tx in
            s.width.set(240)
            s.height.set(90)
            tx.liveOnly()
        }
        _ = rt.frame(at: 0.1)
        #expect(try rect(rt, "box") == [0, 0, 240, 90])
        // Live floats reject NaN and saturate infinities. The dimension
        // binding then clamps negative finite values to zero.
        #expect(!p.width.set(.nan))
        #expect(!p.height.set(.nan))
        _ = rt.frame(at: 0.11)
        #expect(try rect(rt, "box") == [0, 0, 240, 90])
        #expect(rt.commitCount == commits)
        let point = Vec2(175, 76)
        rt.pointerDown(at: point, at: 0.12)
        rt.pointerUp(at: point, at: 0.14)
        #expect(p.presses == 1)
        // Clicking also updates window focus and can commit independently.
        _ = rt.frame(at: 0.2)
        let afterClick = rt.commitCount
        #expect(p.height.set(-.infinity))
        p.width.set(-16)
        _ = rt.frame(at: 0.3)
        #expect(try rect(rt, "box") == [0, 0, 0, 0])
        #expect(rt.commitCount == afterClick)
        #expect(sanitizedLiveSize(Float.greatestFiniteMagnitude) == 1_000_000)
        #expect(sanitizedLiveSize(-0)?.sign == .plus)
        #expect(sanitizedLiveSize(.nan) == nil)
    }

    @Test func springAndTweenLandWithoutSmoothingTwice() throws {
        let p = Probe()
        let tween = Tween<Float>.linear(from: 40, to: 120, duration: 1)
        let rt = Runtime(state: p, viewport: Vec2(640, 240), pixelScale: 1) { s, _ in
            s.calls += 1
            return col().sizeFull().itemsStart()
                .child(row().key("top").size(20, 20).liveWidth(s.width.smooth(.snappy)).liveHeight(tween))
                .child(text("next").key("next"))
        }
        _ = rt.frame(at: 0)
        let commits = rt.commitCount
        #expect(try rect(rt, "top") == [0, 0, 112, 40])
        p.width.set(300)
        _ = rt.frame(at: 0.04)
        let w = try rect(rt, "top")[2]
        #expect(w > 112 && w < 300)
        _ = rt.frame(at: 0.5)
        #expect(try rect(rt, "top")[3] == 80)
        #expect(try rect(rt, "next")[1] == 80)
        p.width.snap(177)
        _ = rt.frame(at: 0.52)
        #expect(try rect(rt, "top")[2] == 177)
        _ = rt.frame(at: 1.5)
        #expect(try rect(rt, "top") == [0, 0, 177, 120])
        #expect(rt.commitCount == commits)
        #expect(p.calls == 1)
    }
}
