import Testing
@testable import Rune
@testable import RuneKit
import RuneMotion

@MainActor
@Suite
struct FeedbackRateTests {
    @Test func compactDotsAndSwiftInspectionShareLayoutAndCadence() throws {
        let kit = Kit.neutral(dark: false)
        let template = Spinner<Int>().color(.white)
        let standard = template.build(kit)
        let leaf = template.compact().build(kit)
        let spec = try #require(leaf.dotCycleSpec)
        #expect(spec.view == 16 && spec.color == .white && spec.dots.count == 25)
        #expect(spec.hasAnimatedDots && spec.effectiveFps == 30 && spec.frameInterval() == 1.0 / 30)
        #expect(standard.children.count == 25 && leaf.children.isEmpty)
        #expect(standard.dotCycleSpec == nil)
        for (dot, sample) in zip(spec.dots, RadarGrid.dots) {
            #expect(dot.x == sample.x && dot.y == sample.y && dot.size == sample.size)
            #expect(dot.still == sample.stillOpacity && dot.cycle == sample.cycle)
        }
        let changed = leaf.dotCycle(.init(view: 32, color: .black, fps: 0, dots: []))
        #expect(leaf.dotCycleSpec == spec)
        #expect(changed.dotCycleSpec?.hasAnimatedDots == false)
        #expect(changed.dotCycleSpec?.frameInterval() == nil)
        for (asked, expected) in [(Float.nan, 0), (.infinity, 0), (-1, 0), (0.5, 1), (60, 60)] {
            let compact = try #require(template.fps(asked).compact().build(kit).dotCycleSpec)
            #expect(compact.effectiveFps == Float(expected))
            guard case .opacityCycle(let cycle) = template.fps(asked).build(kit).children.first?.loopingSpec?.kind else {
                Issue.record("A moving dot should expose its cycle")
                continue
            }
            #expect(cycle.fps == compact.effectiveFps)
        }
    }

    @Test func animatedDefaultsAndExplicitRatesScheduleExactDoubleIntervals() throws {
        let kit = Kit.neutral(dark: false)
        func host(_ rate: Float?) -> WebAppHost<Bool> {
            WebAppHost(spec: AppSpec(title: "Radar", size: Vec2(60, 60), state: false) { _, _ in
                let spinner = Spinner<Bool>()
                return (rate.map { spinner.fps($0) } ?? spinner).build(kit)
            })
        }
        for rate: Float? in [nil, 15, 24, 60] {
            let mounted = host(rate)
            let session = WebBrowserSession(mounted)
            let frame = try session.renderFrame(at: 0)
            #expect(frame != nil)
            let expected = 1.0 / Double(rate ?? 30)
            #expect(mounted.runtime.motionWakeDeadline() == expected)
            let early = try session.renderFrame(at: expected / 3)
            #expect(early == nil)
            let tick = try session.renderFrame(at: expected)
            #expect(tick != nil)
            #expect(mounted.runtime.motionWakeDeadline() == expected * 2)
        }
        let display = host(Cycle.displayRate)
        _ = try display.renderGPUFrame(at: 0)
        #expect(display.runtime.motionWakeDeadline() == nil)
        #expect(display.runtime.isAnimating)
    }

    @Test func loaderPeriodAndPausedArc() throws {
        let kit = Kit.neutral(dark: true)
        let loader = Loader<Int>().period(1.5).fps(45).paused()
        let arc = try #require(loader.build(kit).children.last)
        #expect(arc.loopingSpec == LoopSpec.rotation(period: 1.5).fps(45))
        #expect(arc.elTimeScale == 0)
        let resumed = try #require(loader.paused(false).period(.nan).fps(0).build(kit).children.last)
        #expect(resumed.elTimeScale == 1)
        #expect(resumed.loopingSpec == LoopSpec.rotation(period: 0.9).fps(0))
    }

    @Test func skeletonPulseAndShapes() throws {
        let kit = Kit.neutral(dark: false)
        let skeleton = Skeleton<Int>().width(200).lines(3)
        let stack = skeleton.build(kit)
        #expect(stack.isA11yHidden && stack.children.count == 3)
        #expect(stack.children.allSatisfy { $0.isA11yHidden })
        guard case .opacityCycle(let pulse) = stack.children.first?.loopingSpec?.kind else {
            Issue.record("Skeleton bars should share a pulse")
            return
        }
        #expect(pulse.fps == 30 && pulse.period == 2 && pulse.still == 1)
        #expect(pulse.sample(at: 0) == 1 && pulse.sample(at: 1) == 0.5)
        #expect(skeleton.lines(0).build(kit).children.isEmpty)
        let rt = Runtime(state: 0, viewport: Vec2(260, 200)) { _, _ in
            col().itemsStart().child(stack).child(skeleton.circle(32).build(kit).key("photo"))
        }
        _ = rt.frame(at: 0)
        let first = try #require(rt.element(byKey: "line-0"))
        let last = try #require(rt.element(byKey: "line-2"))
        let photo = try #require(rt.element(byKey: "photo"))
        #expect(first.rect[2] == 200 && first.rect[3] == 14)
        #expect(abs(last.rect[2] - 120) < 0.01 && last.rect[1] - first.rect[1] == 44)
        #expect(photo.rect[2] == 32 && photo.rect[3] == 32)
    }

    @Test func customValueTextForDeterminateAndUnknownWork() throws {
        let kit = Kit.neutral(dark: false)
        let rt = Runtime(state: 0, viewport: Vec2(240, 240)) { _, _ in
            col()
                .child(Progress<Int>(value: 0.325).valueText("13 of 40").showValue().build(kit, key: "items"))
                .child(Progress<Int>(value: nil).valueText("Scanning").showValue().build(kit, key: "loading"))
                .child(ProgressCircle<Int>(value: .nan).valueText("Waiting").build(kit, key: "circle"))
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "items")?.a11yValue == "13 of 40")
        #expect(rt.element(byKey: "items-value")?.text == "13 of 40")
        #expect(rt.element(byKey: "loading")?.a11yValue == "Scanning")
        #expect(rt.element(byKey: "loading-value")?.text == "Scanning")
        #expect(rt.element(byKey: "circle")?.a11yValue == "Waiting")
    }
}
