import RuneMotion
import Testing
@testable import Rune

@Suite("Growth row holds and reveal timing")
struct RuntimeGrowthHoldTests {
    private let dt = 1.0 / 120

    private func top<State>(_ rt: Runtime<State>, _ key: String) throws -> Float {
        try #require(rt.elements().first { $0.key == key && !$0.exiting }).rect[1]
    }

    private func entryFor<State>(_ rt: Runtime<State>, _ key: String) throws -> RuntimeGrowthEntry {
        let node = try #require(rt.flatNodes.first { $0.key == key })
        return try #require(rt.growthRows[(node.el.foldGlideSpec == nil ? "growth:" : "fold:") + node.path])
    }

    @Test func groupedFoldsReleaseMissingMembersAndHandOffVelocityOnlyMidFlight() throws {
        let glide = FoldGlide(spring: Spring(duration: 0.26, bounce: 0), feather: 10)
        func folded(_ height: Float, to target: Float) -> RuntimeGrowthEntry {
            var track = GrowTrack.settled(height)
            track.setKind(streaming: false, whole: false, glide: (glide, .infinity))
            track.retarget(target)
            return RuntimeGrowthEntry(track: track, edge: .feather, spring: Growth.spring, foldLimit: .infinity)
        }
        var stream = GrowTrack.settled(10)
        stream.setKind(streaming: true, whole: false, glide: nil)
        stream.retarget(80)
        stream.setKind(streaming: false, whole: false, glide: nil)
        var opening = ["a": folded(0, to: 30), "b": folded(0, to: 30), "c": folded(0, to: 30)]
        opening["stream"] = RuntimeGrowthEntry(track: stream, edge: .feather, spring: Growth.spring, foldLimit: .infinity)
        let group = try #require(RuntimeGrowthRun.link(keys: ["a", "b"], grows: opening))
        var stack = RuntimeGrowthStackState(width: 100, order: ["b", "stream"], runs: [group])
        let result = Runtime<Int>.stepGrowthRuns(stack: &stack, grows: &opening, by: GrowthSteps(duration: 1 / 60),
                                                 spring: Growth.spring, edge: .feather)
        #expect(result.held.isEmpty)
        #expect((opening["a"]?.track.h ?? 0) > 0)
        var linked = try #require(RuntimeGrowthRun.link(keys: ["a", "b", "c"], grows: opening))
        opening.removeValue(forKey: "b")
        let kept = linked.commit(order: ["a", "c"], grows: &opening)
        #expect(!kept)

        var closing = ["a": folded(30, to: 0), "b": folded(30, to: 0)]
        var close = try #require(RuntimeGrowthRun.link(keys: ["a", "b"], grows: closing))
        for step in GrowthSteps(duration: 0.05) {
            _ = close.step(by: step, spring: Growth.spring, edge: .feather, grows: &closing)
        }
        closing["a"]?.track.retarget(30)
        let partial = try #require(closing["b"]?.track.h)
        #expect(partial > 0.5 && partial < 29.5)
        let continued = close.commit(order: ["a", "b"], grows: &closing)
        #expect(!continued)
        #expect(closing["a"]?.track.v == 0)
        #expect((closing["b"]?.track.v ?? 0) < -1)
    }

    @Test func pendingShorterHeightKeepsTimerWithoutReservingNewSpace() {
        let track = GrowTrack.settled(45)
        var stack = RuntimeGrowthStackState(width: 240, widthHold: .rewrap(at: 1), pendingHeights: ["tail": 39])
        #expect(!stack.rowGrowing("tail", track))
        stack.pendingHeights["tail"] = 46
        #expect(stack.rowGrowing("tail", track))
    }

    @Test func streamingRewrapHoldsTheShownHeightUntilTheRowCloses() throws {
        struct Document {
            var natural: Float = 48
            var streaming = true
        }
        let rt = Runtime(state: Document(), viewport: Vec2(240, 500)) { doc, _ in
            col().key("stack").w(240).growth()
                .child(col().key("row").wFull().streaming(doc.streaming)
                    .child(el().wFull().h(doc.natural)))
                .child(el().key("after").wFull().h(12))
        }
        func step() { _ = rt.frame(at: rt.currentTime + dt) }
        _ = rt.frame(at: 0)
        rt.update { doc, tx in tx.instant(); doc.natural = 180 }
        for _ in 0..<16 { step() }
        let before = try entryFor(rt, "row").track.h
        #expect(before > 48 && before < 180)
        rt.update { doc, tx in tx.instant(); doc.natural = 42 }
        for _ in 0..<10 {
            step()
            let held = try entryFor(rt, "row")
            #expect(held.naturalHeight == 42)
            #expect(held.track.h >= before - 0.01)
            let shown = try #require(rt.elements().first { $0.key == "row" && !$0.exiting })
            #expect(abs(shown.rect[3] - held.track.h) < 0.02)
            let below = try top(rt, "after")
            #expect(abs(below - shown.rect[1] - held.track.h) < 0.02)
        }
        rt.update { doc, _ in doc.streaming = false }
        step()
        for _ in 0..<240 where rt.isAnimating { step() }
        let finalY = try top(rt, "after")
        #expect(!rt.isAnimating)
        #expect(abs(finalY - 42) < 0.02)
    }

    @Test func clockSleepAndSteppedRestReturnToTheSameTrajectory() throws {
        func primed() -> Runtime<Float> {
            let rt = Runtime<Float>(state: 24, viewport: Vec2(240, 600)) { h, _ in
                col().w(240).growth().child(el().key("row").wFull().h(h).streaming(true))
            }
            _ = rt.frame(at: 0)
            for index in 0..<72 {
                if index.isMultiple(of: 6) { rt.update { h, _ in h += 18 } }
                _ = rt.frame(at: rt.currentTime + dt)
            }
            for _ in 0..<240 where rt.isAnimating { _ = rt.frame(at: rt.currentTime + dt) }
            #expect(!rt.isAnimating)
            return rt
        }

        let stepped = primed()
        let sleeping = primed()
        let direct = primed()
        let original = try entryFor(sleeping, "row").track.rate
        #expect(original > 30)
        for _ in 0..<72 {
            _ = stepped.frame(at: stepped.currentTime + dt)
            #expect(!stepped.isAnimating)
        }
        let decayed = try entryFor(stepped, "row").track.rate
        #expect(decayed < original * 0.45)
        stepped.update { h, _ in h += 20 }
        _ = stepped.frame(at: stepped.currentTime + dt)
        sleeping.update { h, _ in h += 20 }
        _ = FrameClock.advanceBy(sleeping, gap: 0.6 + dt)
        let baseline = try entryFor(stepped, "row").track
        let resumed = try entryFor(sleeping, "row").track
        #expect(abs(resumed.rate - baseline.rate) < 1e-3)
        #expect(abs(resumed.rawRate - baseline.rawRate) < 1e-3)
        #expect(abs(resumed.h - baseline.h) < 1e-3)
        #expect(abs(resumed.v - baseline.v) < 1e-2)
        direct.update { h, _ in h += 20 }
        _ = direct.frame(at: direct.currentTime + 0.6)
        let directRate = try entryFor(direct, "row").track.rate
        #expect(directRate < original * 0.65)
    }

    @Test func wordRevealKeepsAnUnfinishedLineSoftWithoutCoveringPriorText() throws {
        let rt = Runtime<String>(state: "first line of streaming text", viewport: Vec2(240, 400)) { body, _ in
            col().w(240).growth().child(
                col().key("msg").wFull().streaming(true).child(text(body).key("t").wFull().wrapText().reveal(wordFade: 2.5))
            )
        }
        _ = rt.frame(at: 0)
        func burst(_ text: String, floor: Float) throws -> (Float, Bool) {
            rt.update { body, _ in body += text }
            var peak: Float = 0
            var fadeAlone = false
            for frame in 0..<360 {
                if frame > 0 && !rt.isAnimating && rt.nextWakeDeadline == nil { break }
                let nextTime = rt.isAnimating ? rt.currentTime + dt : max(rt.currentTime + dt, rt.nextWakeDeadline ?? 0)
                _ = rt.frame(at: nextTime)
                let entry = try entryFor(rt, "msg")
                let track = entry.track
                #expect(entry.naturalHeight > track.target + 1)
                #expect(track.h - entry.featherDepth >= floor - 0.5)
                peak = max(peak, entry.featherDepth)
                if !track.moving && track.mask <= 0.01 && rt.wordRevealStore.fading && entry.featherDepth > 1 {
                    fadeAlone = true
                }
            }
            #expect(!rt.isAnimating && rt.nextWakeDeadline == nil)
            let settled = try entryFor(rt, "msg")
            #expect(settled.featherDepth == StreamEdge.feather.floor)
            return (peak, fadeAlone)
        }
        _ = try burst(" wraps onto line two\nhi", floor: 0)
        let landed = try entryFor(rt, "msg")
        #expect(landed.naturalHeight > landed.track.target + 5)
        #expect((landed.featherTop ?? 0) >= landed.track.h - 0.5)
        let (peak, fadeAlone) = try burst(" three words", floor: landed.track.h)
        #expect(peak > 1 && fadeAlone)
    }

    @Test(arguments: [1, 2, 3])
    func tailShrinkWaitsForIndividualAndGroupedFoldsEvenWhenWidthHoldExpires(_ mode: Int) throws {
        let deferred = mode == 3
        let count = mode == 2 ? 2 : 1
        let height: Float = deferred ? 300 : 48
        let rt = Runtime<Int>(state: 0, viewport: Vec2(deferred ? 480 : 360, 320), pixelScale: 2) { stage, _ in
            var stack: El<Int> = col().key("rows").wFull().growth()
                .child(el().key("prompt").wFull().h(42).bg(.white))
            if stage >= 1 {
                stack = stack.child(el().key("commentary").wFull().h(height).bg(.white).streaming(stage == 1))
            }
            if stage >= 2 {
                for i in 0..<count {
                    stack = stack.child(el().key("tool-\(i)").wFull().h(36).bg(.white)
                        .foldGlide(Spring(duration: 0.22, bounce: 0)).foldFeather(10))
                }
            }
            stack = stack.child(el().key("tail").wFull().h(stage >= (deferred ? 3 : 2) ? 39 : 45).bg(.white)
                .foldGlide(Spring(duration: 0.34, bounce: 0)))
            if deferred {
                return row().sizeFull()
                    .child(col().grow(1).shrink().hFull().scrollY(stickBottom: true).child(stack))
                    .child(el().key("side").w(stage == 3 ? 0 : 120).hFull())
            }
            return col().sizeFull().scrollY(stickBottom: true).child(stack)
        }
        _ = rt.frame(at: 0)
        rt.update { stage, tx in stage = 1; tx.growVisibleTail("rows") }
        _ = rt.frame(at: dt)
        _ = rt.frame(at: 2 * dt)
        rt.update { stage, tx in stage = 2; tx.growVisibleTail("rows") }
        _ = rt.frame(at: 2 * dt)
        if deferred {
            rt.update { stage, _ in stage = 3 }
            _ = rt.frame(at: 2 * dt)
        }
        let stackPath = try #require(rt.flatNodes.first { $0.key == "rows" }?.path)
        let tailPath = try #require(rt.flatNodes.first { $0.key == "tail" }?.path)
        if count == 2 {
            #expect(rt.growthStacks[stackPath]?.runs.isEmpty == false)
        }
        if deferred {
            #expect(rt.growthStacks[stackPath]?.pendingHeights["fold:" + tailPath] == 39)
        }
        let initial = try entryFor(rt, "tail").track
        #expect(initial.h == 45 && initial.target == (deferred ? 45 : 39))
        var observedHold = false
        for _ in 0..<240 {
            _ = rt.frame(at: rt.currentTime + dt)
            let commentary = try entryFor(rt, "commentary").track
            if commentary.h + 1 < height {
                let tail = try entryFor(rt, "tail").track
                if tail.target == 39 { observedHold = true }
                #expect(tail.h == 45)
                for i in 0..<count {
                    let tool = try entryFor(rt, "tool-\(i)").track
                    #expect(tool.h <= 1e-4)
                }
            } else if !rt.isAnimating { break }
        }
        #expect(observedHold)
        let tail = try entryFor(rt, "tail").track
        #expect(tail.h == 39)
        let commentary = try entryFor(rt, "commentary").track
        #expect(commentary.h == height)
        for i in 0..<count {
            let tool = try entryFor(rt, "tool-\(i)").track
            #expect(tool.h == 36)
        }
    }
}
