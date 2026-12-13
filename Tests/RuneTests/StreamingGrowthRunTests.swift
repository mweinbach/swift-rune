import RuneMotion
import Testing
@testable import Rune

@Suite("Growth stacks hand off streaming rows")
struct StreamingGrowthRunTests {
    private let dt = 1.0 / 120

    private func track<State>(_ rt: Runtime<State>, _ key: String) throws -> GrowTrack {
        let node = try #require(rt.flatNodes.first { $0.key == key })
        return try #require(rt.growthRows[(node.el.foldGlideSpec == nil ? "growth:" : "fold:") + node.path]?.track)
    }

    @Test func linkedRunKeepsFeatherAcrossRowSeamsFromAZeroTimeMount() throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(240, 220), pixelScale: 2) { mounted, _ in
            var stack: El<Bool> = col().key("rows").wFull().growth()
                .child(el().key("head").wFull().h(40).bg(.white))
            if mounted {
                for k in 0..<3 {
                    stack = stack.child(el().key("hunk-\(k)").wFull().h(30).bg(.white)
                        .foldGlide(Spring(duration: 0.26, bounce: 0)).foldFeather(10))
                }
            }
            return col().sizeFull().scrollY(stickBottom: true).child(stack)
        }
        rt.poll = { mounted, t, tx in
            guard t >= 0.10 else {
                if t == 0 { tx.wakeAfter(0.10) }
                return false
            }
            if mounted { return false }
            mounted = true
            tx.growVisibleTail("rows")
            return true
        }
        _ = rt.frame(at: 0)
        for _ in 0..<29 where !rt.state { _ = rt.frame(at: rt.currentTime + dt) }
        let mounted = rt.state
        try #require(mounted)
        let ids = try (0..<3).map { k in try #require(rt.flatNodes.firstIndex { $0.key == "hunk-\(k)" }) }
        let linked = rt.growthStacks.values.contains { !$0.runs.isEmpty }
        #expect(linked)
        var previous: [Float] = [0, 0, 0]
        var crossed = [false, false, false]
        for _ in 0..<90 {
            _ = rt.frame(at: rt.currentTime + dt)
            let tracks = try (0..<3).map { try track(rt, "hunk-\($0)") }
            let hs = tracks.map(\.h)
            let total = hs.reduce(0, +)
            for k in 0..<3 where previous[k] <= 1e-4 && hs[k] > 1e-4 && hs[k] < 29.9 {
                crossed[k] = true
                let mask = tracks[k].mask
                let feather = rt.growthFeather(ids[k])
                #expect(mask > 0.5 && feather > 1, "row \(k) lost feather at \(hs), masks \(tracks.map(\.mask))")
            }
            if (0.5..<88).contains(total) && hs.contains(where: { $0 > 1e-4 && $0 < 29.999 }) {
                let activeMask = tracks.map(\.mask).max() ?? 0
                #expect(activeMask > 0.1, "active mask \(activeMask) at \(hs)")
            }
            previous = hs
        }
        #expect(crossed == [true, true, true])
    }

    @Test func newFoldRowsWaitForAnUnfinishedStream() throws {
        for count in [1, 3] {
            let rt = Runtime<Int>(state: 0, viewport: Vec2(360, 320), pixelScale: 2) { stage, _ in
                var stack: El<Int> = col().key("rows").wFull().growth()
                    .child(el().key("prompt").wFull().h(42).bg(.white))
                if stage >= 1 {
                    stack = stack.child(el().key("commentary").wFull().h(48).bg(.white).streaming(stage == 1))
                }
                if stage >= 2 {
                    for i in 0..<count {
                        stack = stack.child(el().key("tool-\(i)").wFull().h(36).bg(.white)
                            .foldGlide(Spring(duration: 0.22, bounce: 0)).foldFeather(10))
                    }
                }
                return col().sizeFull().scrollY(stickBottom: true).child(stack)
            }
            _ = rt.frame(at: 0)
            rt.update { s, tx in s = 1; tx.growVisibleTail("rows") }
            _ = rt.frame(at: dt)
            _ = rt.frame(at: dt * 2)
            rt.update { s, tx in s = 2; tx.growVisibleTail("rows") }
            _ = rt.frame(at: dt * 2)
            let before = try track(rt, "commentary")
            #expect(before.h < 36)
            #expect(before.superseded)
            var held = false
            for _ in 0..<90 {
                _ = rt.frame(at: rt.currentTime + dt)
                let text = try track(rt, "commentary")
                if text.h + 1 < 48 {
                    held = true
                    #expect(text.superseded)
                    for i in 0..<count {
                        let tool = try track(rt, "tool-\(i)")
                        #expect(tool.h <= 1e-4)
                    }
                }
            }
            #expect(held)
            let after = try track(rt, "commentary")
            #expect(!after.superseded)
            #expect(after.h == 48)
            for i in 0..<count {
                let tool = try track(rt, "tool-\(i)")
                #expect(tool.h == 36)
            }
        }
    }

    @Test func lastStreamingRowLandsWithoutASuccessorOrSpeedSpike() throws {
        struct Model {
            var height: Float = 48
            var streaming = true
        }
        let rt = Runtime<Model>(state: .init(), viewport: Vec2(360, 320), pixelScale: 2) { s, _ in
            var edge = StreamEdge.feather
            edge.shrink = 240
            edge.lineLag = false
            edge.trail = 18
            edge.accel = 1100
            let stack: El<Model> = col().key("rows").wFull().growth(GrowthSpec(edge: edge))
                .child(el().key("prompt").wFull().h(42).bg(.white))
                .child(el().key("commentary").wFull().h(s.height).bg(.white).streaming(s.streaming))
            return col().sizeFull().scrollY(stickBottom: true).child(stack)
        }
        _ = rt.frame(at: 0)
        var previous: Float = 0
        for wrap in 1...6 {
            rt.update { s, tx in
                s.height = 48 + Float(wrap) * 22.4
                tx.growVisibleTail("rows")
            }
            for _ in 0..<14 {
                let h = try track(rt, "commentary").h
                _ = rt.frame(at: rt.currentTime + dt)
                previous = (try track(rt, "commentary").h - h) * 120
            }
        }
        rt.update { s, _ in s.streaming = false }
        var peak: Float = 0
        for _ in 0..<120 {
            let prev = try track(rt, "commentary")
            if !prev.moving { break }
            _ = rt.frame(at: rt.currentTime + dt)
            let next = try track(rt, "commentary")
            #expect(!next.superseded)
            peak = max(peak, (next.h - prev.h) * 120)
        }
        let landed = try track(rt, "commentary")
        #expect(!landed.moving)
        #expect(peak <= previous + 12)
    }

    @Test func edgeNeverRetreatsOverVisibleTextEvenWhenTheLineLagChanges() {
        var edge = StreamEdge.feather
        edge.floor = 12
        var row = RuntimeGrowthEntry(track: .settled(80), edge: edge, spring: Growth.spring,
                                     foldLimit: .infinity, naturalHeight: 100)
        row.track.setKind(streaming: true, whole: false, glide: nil)
        row.track.retarget(95)
        row.track.mask = 8
        row.prepareFeather(rewrapping: false)
        #expect(row.featherDepth == 8)
        #expect(row.featherTop == 72)
        row.track.h = 82
        row.track.mask = 20
        row.prepareFeather(rewrapping: true)
        #expect(row.featherDepth == 10)
        #expect(row.featherTop == 72)
        row.track.h = 90
        row.track.mask = 3
        row.prepareFeather(rewrapping: true)
        #expect(row.featherDepth == 12)
        #expect(row.featherTop == 78)
        row.track.linearEdge = true
        #expect(row.signedFeather == 12, "a live tail takes its full mask immediately but retains a smooth edge")
        row.edge.overflow = true
        row.prepareFeather(rewrapping: true)
        #expect(row.signedFeather == nil)
        #expect(row.featherTop == nil)
    }
}
