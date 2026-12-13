// crates/rune/src/runtime/tests/essential_loops.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Essential loops in reduced motion")
struct EssentialLoopRuntimeTests {
    private static let cycle = Cycle(period: 1, stops: [(0, 0.25), (0.5, 1), (1, 0.25)], still: 0.45, fps: 30)
    private static func spinner<S>(_ essential: Bool) -> El<S> {
        let dots = [DotCycleDot(x: 2, y: 2, size: 4, radius: 2, still: 0.55, cycle: cycle),
                    DotCycleDot(x: 9, y: 2, size: 4, radius: 2, still: 0.8)]
        return el().key("spinner").size(16, 16)
            .dotCycle(DotCycle(view: 16, color: .white, fps: 30, dots: dots).essential(essential))
    }

    private func check<S>(_ runtime: Runtime<S>, count: Int, dt: Double = 1 / 30,
                          at source: SourceLocation = #_sourceLocation) throws {
        for _ in 0..<count {
            let forecast = try runtime.loopStepCheckedHeadless(dt: dt).get()
            #expect(forecast.count == 0 && forecast.worst < 1e-4, sourceLocation: source)
        }
    }

    @Test func dotCycleWakesUnderReducedMotionAndAgreesWithUnrestrictedFrames() throws {
        func make(_ essential: Bool, _ reduced: Bool) -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(80, 60), reducedMotion: reduced) { _, _ in
                Self.spinner(essential)
            }
        }
        let paused = make(false, true)
        let held = paused.renderFrame(at: 0)
        #expect(paused.dotPaint.waking == 0)
        #expect(paused.nextWakeDeadline(after: 0) == nil)
        if case let .failure(error) = paused.loopStepCheckedHeadless(dt: 1 / 30) {
            #expect(error.reason == "no loop")
        } else { Issue.record("A held dot cycle cannot step") }
        #expect(paused.renderFrame(at: 0.1).instances == held.instances)

        let essential = make(true, true), unrestricted = make(false, false), ordinary = make(true, false)
        let first = essential.renderFrame(at: 0)
        let wake = try #require(essential.nextWakeDeadline(after: 0))
        #expect(abs(wake - 1 / 30) < 1e-6)
        #expect(!essential.isAnimating && essential.dotPaint.waking == 1)
        #expect(unrestricted.renderFrame(at: 0).instances == first.instances)
        #expect(ordinary.renderFrame(at: 0).instances == first.instances)
        try check(essential, count: 12)
        let moved = essential.renderFrame(at: essential.currentTime)
        #expect(moved.instances != first.instances)
        #expect(unrestricted.renderFrame(at: essential.currentTime).instances == moved.instances)
        #expect(ordinary.renderFrame(at: essential.currentTime).instances == moved.instances)
        #expect(essential.viewCommitCount == 1)
    }

    @Test func heldTracksDoNotBlockAVisibleCycleOrSpinnerEvenWhenRemoved() throws {
        let runtime = Runtime(state: true, viewport: Vec2(180, 140), reducedMotion: true) { held, _ in
            var scale: El<Bool> = el().key("pulse").size(22, 20).bg(.white)
            var slide: El<Bool> = el().key("bar").size(32, 8).bg(.white)
            if held {
                scale = scale.looping(.scale(period: 1, low: 0.5, high: 1))
                slide = slide.looping(.slide(period: 1.4, from: .zero, to: Vec2(2, 0)))
            }
            let cycling: El<Bool> = el().size(15, 15).bg(.white).a11yHidden()
                .looping(.cycle(Self.cycle).essential())
            return col().size(180, 140).child(Self.spinner(true)).child(cycling)
                .child(scale).child(el().size(100, 8).clipSoft(0).child(slide))
        }
        _ = runtime.renderFrame(at: 0)
        let initial = try #require(runtime.element(byKey: "bar")).rect
        #expect(runtime.cyclePaint.recordedLoopCount == 1)
        try check(runtime, count: 8)
        #expect(runtime.element(byKey: "bar")?.rect == initial)
        runtime.update { held, _ in held = false }
        _ = runtime.renderFrame(at: runtime.currentTime)
        let rest = try #require(runtime.element(byKey: "bar")).rect
        #expect(rest != initial && rest[0] == 0)
        try check(runtime, count: 8)
        #expect(runtime.element(byKey: "bar")?.rect == rest)
    }

    @Test func finiteSlideLandsOnSettleOrAtItsEnd() throws {
        func make(_ essential: Bool) -> Runtime<Int> {
            Runtime(state: 0, viewport: Vec2(120, 40), reducedMotion: true) { value, _ in
                let spec = LoopSpec.slide(period: 0.5, from: Vec2(-1, 0), to: Vec2(3, 0))
                    .easing(.linear).essential(essential)
                let bar: El<Int> = el().key("bar").size(25, 8).bg(.white).looping(spec).loopTimes(2)
                return col().size(120, 40).child(el().size(100, 8).clipSoft(0).child(bar))
                    .child(el().size(Float(4 + value), 4))
            }
        }
        func x(_ runtime: Runtime<Int>, _ time: Double) throws -> Float {
            _ = runtime.renderFrame(at: time)
            return try #require(runtime.element(byKey: "bar")).rect[0]
        }
        let held = make(false), kept = make(true), settled = make(true)
        #expect(try abs(x(held, 0) - 75) < 0.05)
        #expect(!held.isAnimating)
        for runtime in [kept, settled] {
            #expect(try abs(x(runtime, 0) + 25) < 0.05)
            #expect(try abs(x(runtime, 0.25) - 25) < 0.05)
        }
        kept.update { value, _ in value += 1 }
        #expect(try abs(x(kept, 0.5) + 25) < 0.05)
        #expect(try abs(x(kept, 0.75) - 25) < 0.05)
        #expect(try abs(x(kept, 1) - 75) < 0.05)
        settled.update { value, tx in value += 1; tx.settle() }
        #expect(try abs(x(settled, 0.25) - 75) < 0.05)
        for runtime in [held, kept, settled] {
            #expect(!runtime.isAnimating && runtime.nextWakeDeadline(after: runtime.currentTime) == nil)
            #expect(runtime.element(byKey: "bar")?.loopPhase == 1)
        }
    }

    @Test func slidingWindowNeedsBothTracksToRun() throws {
        for pair in [(true, true), (true, false), (false, true), (false, false)] {
            let runtime = Runtime(state: pair, viewport: Vec2(180, 80), reducedMotion: true) { value, _ in
                let window = LoopSpec.slide(period: 1.2, from: .zero, to: Vec2(1, 0)).easing(.linear)
                let counter = LoopSpec.slide(period: 1.2, from: .zero, to: Vec2(-1, 0)).easing(.linear)
                let copy: El<(Bool, Bool)> = el().key("counter").size(80, 24).looping(counter.essential(value.1))
                    .child(el().key("label").size(80, 24).bg(.white))
                return el().size(180, 80).child(el().key("window").absolute(x: 10, y: 10).size(80, 24)
                    .clipFade(left: 12, right: 12).looping(window.essential(value.0)).child(copy))
            }
            _ = runtime.renderFrame(at: 0)
            let label = try #require(runtime.element(byKey: "label")).rect[0]
            let window = try #require(runtime.element(byKey: "window")).rect[0]
            if pair.0 && pair.1 {
                try check(runtime, count: 10, dt: 1 / 60)
                let now = try #require(runtime.element(byKey: "window")).rect[0]
                let fixed = try #require(runtime.element(byKey: "label")).rect[0]
                #expect(now > window + 1 && abs(fixed - label) < 0.01)
            } else {
                if case .success = runtime.loopStepCheckedHeadless(dt: 1 / 60) {
                    Issue.record("A window with a held half cannot step as a pair")
                }
                #expect(runtime.isAnimating == (pair.0 || pair.1))
            }
        }
    }
}
