import Rune
import RuneKit
import Testing

@MainActor
struct ToastCountdownClockTests {
    private struct Model {
        var timer: ToastTimer = .running(due: 4)
        var now: Double = 0
        var total: Double = 4
        var counter = 0
        var reduced = false
        var direction = Direction.ltr
    }

    private func runtime(_ model: Model, view: @escaping () -> Void = {}) -> Runtime<Model> {
        let kit = Kit.neutral(dark: true)
        return Runtime(state: model, viewport: Vec2(600, 400)) { state, cx in
            view()
            cx.reducedMotion(state.reduced)
            let card = Toast<Model>("saved", "Saved (\(state.counter))").width(200)
                .countdown(state.timer, totalSecs: state.total, now: state.now).build(kit)
            return col().wFull().hFull().dir(state.direction).child(ToastRegion<Model>().toast(card).build(kit))
        }
    }

    private func width(_ rt: Runtime<Model>) throws -> Float {
        try #require(rt.elements().first { $0.key == "progress-fill" && !$0.exiting }).visible[2]
    }

    @Test func countdownNeedsNoIntermediateViewBuilds() throws {
        var builds = 0
        let rt = runtime(Model()) { builds += 1 }
        _ = rt.frameStep(dt: 0)
        #expect(abs(try width(rt) - 200) < 0.5)
        for _ in 0..<128 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(abs(try width(rt) - 100) < 1)
        #expect(builds == 1)
        for _ in 0..<128 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(try width(rt) < 0.5)
        #expect(builds == 1)
        #expect(!rt.isAnimating)
    }

    @Test func unrelatedRebuildPreservesTheOriginalPhase() throws {
        var builds = 0
        let rt = runtime(Model()) { builds += 1 }
        _ = rt.frameStep(dt: 0)
        for _ in 0..<96 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(abs(try width(rt) - 125) < 1)
        rt.update { state, _ in state.counter += 1 }
        _ = rt.frameStep(dt: 0)
        #expect(builds == 2)
        #expect(abs(try width(rt) - 125) < 1)
        for _ in 0..<160 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(try width(rt) < 0.5)
        #expect(!rt.isAnimating)
    }

    @Test func changingNowWithoutChangingTheDeadlineCountsEachFrameOnce() throws {
        var builds = 0
        let rt = runtime(Model()) { builds += 1 }
        _ = rt.frameStep(dt: 0)
        for _ in 0..<64 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(abs(try width(rt) - 150) < 0.5)
        func rebuild() {
            rt.update { state, tx in
                state.now = tx.clock
                state.counter += 1
            }
        }
        rebuild()
        _ = rt.frameStep(dt: 0.5)
        #expect(abs(try width(rt) - 125) < 0.5)
        _ = rt.frameStep(dt: 0.5)
        #expect(builds == 2)
        #expect(abs(try width(rt) - 100) < 0.5)
        for _ in 0..<16 {
            rebuild()
            _ = rt.frameStep(dt: 1 / 16)
            let expected = Float(4 - rt.clock()) * 50
            #expect(abs(try width(rt) - expected) < 0.5)
        }
        let atThree = builds
        for _ in 0..<64 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(!rt.isAnimating)
        #expect(builds == atThree)
        #expect(try width(rt) < 0.5)
    }

    @Test func rightToLeftCountdownHoldsItsRightEdge() throws {
        var builds = 0
        let rt = runtime(Model(direction: .rtl)) { builds += 1 }
        _ = rt.frameStep(dt: 0)
        let track = try #require(rt.elements().first { $0.key == "progress" }).rect
        let right = track[0] + track[2]
        for _ in 0..<128 { _ = rt.frameStep(dt: 1 / 64) }
        let fill = try #require(rt.elements().first { $0.key == "progress-fill" }).visible
        #expect(abs(fill[2] - 100) < 1)
        #expect(abs(fill[0] + fill[2] - right) < 0.5)
        #expect(abs(fill[0] - (track[0] + 100)) < 1)
        #expect(builds == 1)
        for _ in 0..<128 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(try width(rt) < 0.5)
        #expect(!rt.isAnimating)
    }

    @Test func reducedMotionLandsTheFillAndKeepsPausedProgressVisible() throws {
        let rt = runtime(Model(reduced: true))
        _ = rt.frameStep(dt: 0)
        #expect(!rt.isAnimating && rt.wakeDeadline() == nil)
        #expect(try width(rt) < 0.5)
        rt.update { state, _ in state.timer = .paused(left: 2) }
        _ = rt.frameStep(dt: 0)
        #expect(!rt.isAnimating)
        #expect(abs(try width(rt) - 100) < 0.5)
    }

    @Test func expiredAndInvalidCountdownValuesRemainQuiet() throws {
        for model in [Model(now: 4), Model(now: 9), Model(total: 0), Model(total: -2), Model(total: .nan),
                      Model(now: .nan), Model(timer: .running(due: .infinity)),
                      Model(timer: .running(due: -.infinity)), Model(timer: .paused(left: .nan))] {
            let rt = runtime(model)
            _ = rt.frameStep(dt: 0)
            let fill = try #require(rt.elements().first { $0.key == "progress-fill" }).visible
            #expect(fill.allSatisfy { $0.isFinite })
            #expect(fill[2] < 0.5)
            #expect(!rt.isAnimating)
        }
    }

    @Test func clockGapConsumesTheDelayThenCountsDown() throws {
        let rt = runtime(Model(timer: .running(due: 6)))
        _ = rt.frameStep(dt: 0)
        _ = rt.frameAfterGap(1)
        #expect(abs(try width(rt) - 200) < 0.5)
        _ = rt.frameAfterGap(3)
        #expect(abs(try width(rt) - 100) < 1)
        _ = rt.frameAfterGap(3)
        #expect(try width(rt) < 0.5)
    }

    @Test(arguments: [false, true])
    func stallCatchesUpBeforeHoverOrDismissal(hover: Bool) throws {
        struct StackState {
            var stack = ToastStack<String>()
            var now = 0.0
        }
        let kit = Kit.neutral(dark: true)
        var builds = 0
        var initial = StackState()
        initial.stack.step(.shown(key: "saved", options: "Saved", secs: 4, now: 0))
        let rt = Runtime(state: initial, viewport: Vec2(600, 400)) { state, _ in
            builds += 1
            var region = ToastRegion<StackState>()
            for entry in state.stack.entries {
                let toast = Toast<StackState>(entry.key, entry.options).width(200)
                    .countdown(entry.timer, totalSecs: 4, now: state.now)
                    .onHoverChange { state, over, tx in
                        state.now = tx.clock
                        state.stack.step(over ? .pointerOver(now: tx.clock) : .pointerLeft(now: tx.clock))
                    }
                region = region.toast(toast.build(kit))
            }
            return col().wFull().hFull().child(region.build(kit))
        }
        func remaining() throws -> Float {
            try #require(rt.elements().first { $0.key == "progress-fill" && !$0.exiting }).visible[2]
        }
        _ = rt.frameStep(dt: 0)
        for _ in 0..<64 { _ = rt.frameStep(dt: 1 / 64) }
        #expect(abs(try remaining() - 150) < 0.5)
        _ = rt.frameAfterGap(1)
        #expect(builds == 1)
        #expect(abs(rt.clock() - 2) < 1e-9)
        let afterGap = try remaining()
        #expect(abs(afterGap - 100) < 0.5)
        if hover {
            let card = try #require(rt.elements().first { $0.key == "saved" }).rect
            rt.pointerMove(to: Vec2(card[0] + 10, card[1] + 10), at: rt.clock())
            _ = rt.frameStep(dt: 0)
            #expect(rt.state.stack.front?.timer == .paused(left: 2))
            #expect(abs(try remaining() - afterGap) < 0.5)
        } else {
            for _ in 0..<128 { _ = rt.frameStep(dt: 1 / 64) }
            #expect(try remaining() < 0.5)
            #expect(!rt.isAnimating && builds == 1)
        }
    }

    @Test func pauseDoesNotUseWallTimeAndAnotherDeadlineRestarts() throws {
        let rt = runtime(Model())
        _ = rt.frameStep(dt: 0)
        _ = rt.frameAfterGap(1)
        rt.update(at: 1) { state, _ in state.timer = .paused(left: 3) }
        _ = rt.frameStep(dt: 0)
        _ = rt.frameAfterGap(8)
        #expect(abs(try width(rt) - 150) < 0.5)
        rt.update(at: 9) { state, _ in state.timer = .running(due: 12); state.now = 9 }
        _ = rt.frameStep(dt: 0)
        _ = rt.frameAfterGap(1)
        #expect(abs(try width(rt) - 100) < 1)
        rt.update(at: 10) { state, _ in state.timer = .running(due: 13); state.now = 10 }
        _ = rt.frameStep(dt: 0)
        #expect(abs(try width(rt) - 150) < 0.5)
    }
}
