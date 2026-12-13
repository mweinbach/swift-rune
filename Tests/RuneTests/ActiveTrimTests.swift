import Foundation
import Testing
@testable import Rune

@Suite("Sustained desktop drawing")
struct ActiveTrimTests {
    @Test func sustainedAnimationTrimsEveryThirtySecondsWithoutAnIdleWake() {
        var machine = WindowRestMachine()
        machine.step(.drew(now: 0, lowMemory: false))
        var trims: [Double] = []
        for frame in 1...(120 * 95) {
            let now = Double(frame) / 120
            let effects = machine.step(.woke(now: now))
            if !effects.isEmpty {
                #expect(effects == [.trimUnused])
                trims.append(now)
            }
            machine.step(.drew(now: now, lowMemory: false))
        }
        #expect(trims == [30, 60, 90])
        #expect(machine.deadline == 105)
        #expect(machine.softDeadline == 120)
        #expect(machine.step(.woke(now: 105)) == [.giveBackUnused])
        #expect(machine.deadline == nil)
        #expect(machine.softDeadline == nil)
        #expect(machine.step(.woke(now: 180)).isEmpty)
        #expect(machine.step(.unseen) == [.giveBackAll])
        #expect(machine.step(.unseen).isEmpty)
    }

    @Test func idleDeadlineWinsAndHidingStartsANewActivePeriod() {
        var machine = WindowRestMachine()
        machine.step(.drew(now: 0, lowMemory: false))
        machine.step(.drew(now: 20, lowMemory: false))
        #expect(machine.deadline == machine.softDeadline)
        #expect(machine.step(.woke(now: 30)) == [.giveBackUnused])
        machine.step(.drew(now: 31, lowMemory: true))
        #expect(machine.deadline == 32)
        #expect(machine.softDeadline == 61)
        #expect(machine.step(.unseen) == [.giveBackAll])
        machine.step(.drew(now: 32, lowMemory: false))
        #expect(machine.softDeadline == 62)
        #expect(machine.step(.woke(now: 62)) == [.giveBackUnused])
        #expect(machine.state == .idle)
    }

    @Test func lateActiveWakeConsumesOneTrimAndResetsTheMinimumGap() {
        var machine = WindowRestMachine()
        machine.step(.drew(now: 0, lowMemory: false))
        machine.step(.drew(now: 101, lowMemory: false))
        #expect(machine.step(.woke(now: 103)) == [.trimUnused])
        #expect(machine.step(.woke(now: 103)).isEmpty)
        #expect(machine.softDeadline == 133)
        #expect(machine.deadline == 111)
        machine.step(.drew(now: 130, lowMemory: false))
        #expect(machine.step(.woke(now: 132.999)).isEmpty)
        #expect(machine.step(.woke(now: 133)) == [.trimUnused])
    }

    @Test func coalescedTimerObservesSoftTrimBetweenIdleCallbacks() {
        var timer = WindowRestTimer()
        #expect(timer.step(.drew(now: 0, lowMemory: false)).1 == .arm(10))
        for now in [9.0, 18, 27] {
            _ = timer.step(.drew(now: now, lowMemory: false))
            #expect(timer.step(.woke(now: now + 1)).0 == nil)
        }
        let soft = timer.step(.drew(now: 30, lowMemory: false))
        #expect(soft.0 == .trimUnused)
        #expect(soft.1 == .keep)
        #expect(timer.step(.drew(now: 31, lowMemory: true)).1 == .arm(32))
        #expect(timer.step(.woke(now: 32)).0 == .giveBackUnused)
    }

    private struct Counter {
        var active = 0
        var rested = 0
    }

    @Test func windowSpecsReplaceAndClearActiveTrimIndependentlyOfRest() {
        let app = App(state: Counter()) { _, _ in el().sizeFull() }
            .onRest { state, _ in state.rested += 1; return false }
            .onActiveTrim { state, _ in state.active += 1; return false }
            .onActiveTrim { state, _ in state.active += 2; return false }
        let spec = AppWindowSpec.fromApp("window", app)
        let replaced = spec.onActiveTrim { state, _ in state.active += 3; return true }
        let cleared = replaced.clearOnActiveTrim()
        var state = Counter()
        let runtime = app.makeRuntime(viewport: Vec2(4, 4))
        runtime.update(at: 0) { _, tx in
            #expect(spec.onActiveTrim?(&state, &tx) == false)
            #expect(replaced.onActiveTrim?(&state, &tx) == true)
            #expect(cleared.onActiveTrim == nil)
            #expect(cleared.onRest?(&state, &tx) == false)
        }
        #expect(state.active == 5)
        #expect(state.rested == 1)
        #expect(app.clearOnActiveTrim().onActiveTrimHook == nil)
        #expect(app.clearOnActiveTrim().onRestHook != nil)
    }

    @Test func callbackInvalidatesOnlyWhenDirtyAndDoesNotRunRestHooks() {
        let app = App(state: Counter()) { _, _ in el().sizeFull() }
            .onActiveTrim { state, _ in state.active += 1; return state.active == 2 }
            .onRest { state, _ in state.rested += 1; return false }
        let runtime = app.makeRuntime(viewport: Vec2(20, 20))
        _ = runtime.frame(at: 0)
        let commits = runtime.viewCommitCount
        #expect(!runtime.trimWhileDrawing(at: 30))
        #expect(runtime.state.active == 1 && runtime.state.rested == 0)
        #expect(!runtime.hasExternalDirtyCommit)
        _ = runtime.frame(at: 30.1)
        #expect(runtime.viewCommitCount == commits)
        #expect(runtime.trimWhileDrawing(at: 60))
        #expect(runtime.hasExternalDirtyCommit)
        _ = runtime.frame(at: 60.1)
        #expect(runtime.viewCommitCount == commits + 1)
        runtime.rest(at: 71)
        #expect(runtime.state.active == 2 && runtime.state.rested == 1)
    }

    @Test func activeLayerBudgetsScaleWithTargetFormat() {
        #expect(LayerPoolLimits.warmSpareBytes(bytesPerPixel: 4) == 1_048_576)
        #expect(LayerPoolLimits.warmSpareBytes(bytesPerPixel: 8) == 2_097_152)
        #expect(LayerPoolLimits.warmSpareBytes(bytesPerPixel: .max) == .max)
        #expect(LayerPoolLimits.warmSpareTargets == 4)
        let policy = SparePolicy.forDeviceType(.integratedGpu)
        #expect(policy.maxTargets == 6 && policy.excessTrimGraceFrames == 16)
        #expect(policy.maxBytesForBpp(4) == 2 << 20)
        #expect(policy.maxBytesForBpp(8) == 4 << 20)
        #expect(SparePolicy.forDeviceType(.discreteGpu) == .standard)
        #expect(LayerPoolLimits.spareTrimGraceFrames == 120)
        #expect(LayerPoolLimits.retainedTrimGraceFrames == 4)
        #expect(LayerPoolLimits.activeTrimReleaseFrames == 16)
    }
}
