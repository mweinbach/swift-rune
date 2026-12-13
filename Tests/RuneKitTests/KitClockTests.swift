import Testing
import Rune
@testable import RuneKit

@Suite("System and theme clock preferences")
struct KitClockTests {
    @Test func kitsCanInheritOrPinAClock() {
        let environment = KitEnv(dark: false)
        #expect(environment.hourCycle == .h24)
        let morning = environment.hourCycle(.h12)
        let kit = Kit.neutral(dark: false)
        let shared: Rune.HourCycle = RuneKit.HourCycle.h12
        #expect(shared == .h12)
        #expect(RuneKit.HourCycle.allCases == [.h24, .h12])
        #expect(kit.hourCycle() == .h24)
        #expect(kit.withHourCycle(.h12).hourCycle() == .h12)
        #expect(kit.hourCycle() == .h24)
        let neutral = KitTheme.neutral()
        #expect(neutral.kit(morning).hourCycle() == .h12)
        #expect(neutral.kit(environment).hourCycle() == .h24)
        #expect(neutral.kit(morning).hourCycle() == .h12)
        let fixed = KitTheme.fixed(kit)
        #expect(fixed.kit(morning) == kit)
        #expect(fixed.kit(environment) == kit)
        let pinned = KitTheme { _ in kit.withHourCycle(.h12) }
        #expect(pinned.kit(environment).hourCycle() == .h12)
        #expect(pinned.withTextScale(1.25).kit(environment).hourCycle() == .h12)
        var builds = 0
        let adaptive = KitTheme { _ in builds += 1; return kit }
        #expect(adaptive.kit(morning).hourCycle() == .h12)
        #expect(adaptive.kit(environment).hourCycle() == .h24)
        #expect(adaptive.kit(morning).hourCycle() == .h12)
        #expect(builds == 2)
    }

    private struct Model {
        var auto = TimeFieldState(.hm(15, 30))
        var fixed = TimeFieldState(.hm(15, 30))
        var when = DateTimeFieldState(DateTimeValue(DateValue(2025, 12, 16)!, TimeValue.hm(15, 30)!))
        #if !RuneKitCoreOnly || RuneKitWheelPicker
        var wheel = TimeWheelState(.hm(15, 30)!)
        #endif
    }

    @Test func clockChangesRebuildThemedControlsButLeaveExplicitChoicesAlone() {
        let rt = Runtime(state: Model(), viewport: .init(500, 880)) { state, cx in
            let kit = cx.kit()
            return col().gap(8)
                .child(TimeField(state.auto, \Model.auto).key("auto").build(kit))
                .child(TimeField(state.fixed, \Model.fixed).key("fixed").hourCycle(.h24).build(kit))
                .child(TimeField<Model>(state.fixed).key("headless").build())
                .child(DateTimeField(state.when, \Model.when).key("when").build(kit))
                .child(DateTimeField<Model>(state.when).key("fixed-when").hour12(true).build(kit))
                #if !RuneKitCoreOnly || RuneKitWheelPicker
                .child(TimeWheel(state.wheel, \Model.wheel).key("auto-wheel").build(kit))
                .child(TimeWheel<Model>(state.wheel).key("pinned-wheel").hour12(false).build(kit))
                #endif
        }
        for (index, cycle) in [Rune.HourCycle.h12, .h24, .h12].enumerated() {
            rt.setSystemHourCycle(cycle)
            rt.frame(at: Double(index) / 60)
            #expect((rt.element(byKey: "auto-period") != nil) == cycle.is12Hour)
            #expect(rt.element(byKey: "fixed-period") == nil)
            #expect(rt.element(byKey: "headless-period") == nil)
            #expect((rt.element(byKey: "when-period") != nil) == cycle.is12Hour)
            #expect(rt.element(byKey: "fixed-when-period") != nil)
            #if !RuneKitCoreOnly || RuneKitWheelPicker
            #expect((rt.element(byKey: "auto-wheel-period") != nil) == cycle.is12Hour)
            #expect(rt.element(byKey: "pinned-wheel-period") == nil)
            #endif
            #expect(rt.state.auto.value == .hm(15, 30))
            #if !RuneKitCoreOnly || RuneKitWheelPicker
            #expect(rt.state.wheel.value == .hm(15, 30))
            #endif
        }
    }
}
