import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch)
import Dispatch
#endif

@Suite("Headless script waits and realtime cadence", .serialized)
struct HeadlessClockTests {
    @Test func existingOffscreenKeysSkipAllPumps() throws {
        let runtime = Runtime(state: false, viewport: Vec2(100, 50), pixelScale: 1) { _, _ in
            col().sizeFull().scroll()
                .child(el().size(100, 200).shrink(0))
                .child(el().size(100, 20).key("hidden").shrink(0))
        }
        _ = runtime.frame(at: 0)
        var pumped = false
        let waited = try HeadlessRunner.awaitKey("hidden", seconds: 1, wake: HeadlessWakeSignal(),
                                                mounted: { runtime.find("hidden") != nil }) {
            pumped = true
            return false
        }
        #expect(!waited && !pumped)
        #expect(throws: ToolingError.self) { try runtime.findShown("hidden") }
    }

    @Test func zeroDeadlinePumpsOnceAndReturnsUsefulErrors() throws {
        var pumps = 0
        #expect(throws: ToolingError.invalidArgument(#"script: no element with key "never" after 0 s"#)) {
            try HeadlessRunner.awaitKey("never", seconds: 0, wake: HeadlessWakeSignal(), mounted: { false }) {
                pumps += 1
                return true
            }
        }
        #expect(pumps == 1)
        // A quit during the wait ends it immediately without masking the exit.
        let stopped = try HeadlessRunner.awaitKey("never", seconds: 0, wake: HeadlessWakeSignal(),
                                                 mounted: { false }) { false }
        #expect(stopped)
    }

    @Test func waitPumpsMountWithoutAdvancingClock() throws {
        final class State { var times: [Double] = []; var pressed = false }
        for pooled in [false, true] {
            let state = State()
            let app = App<State>(size: Vec2(120, 60), state: state) { state, _ in
                el().sizeFull().key(state.times.count > 2 ? "button" : "waiting")
                    .onPress { state, _ in state.pressed = true }
            }.gpuBackend(.software).poll { state, t, _ in
                state.times.append(t)
                return state.times.count == 3
            }
            let args = try ToolingArgs.parseChecked(["--at", "0.2", "--fps", "10", "--scale", "1",
                "--script", #"[{"type":"tap","t":0,"key":"button","wait_s":1}]"#])
            if pooled {
                _ = try HeadlessWindows.runPool([AnyWindowSpec(AppWindowSpec.fromApp("main", app))],
                    args: args) { ToolingError.invalidArgument("missing") }
            } else {
                _ = try HeadlessRunner.run(app, args: args)
            }
            #expect(state.pressed)
            #expect(state.times.prefix(3) == [0, 0, 0])
            #expect(state.times.last == 0.2)
        }
    }

    #if canImport(Dispatch) && !os(WASI)
    @Test func asyncMountDrainsHandleAtTheStoppedTime() throws {
        final class Model { var ready = false; var pressedAt: Double? }
        let model = Model()
        let base = App<Model>(size: Vec2(120, 60), state: model) { state, _ in
            el().sizeFull().key(state.ready ? "later" : "waiting")
                .onPress { state, tx in state.pressedAt = tx.t() }
        }.gpuBackend(.software)
        let handle = base.handle()
        var launched = false
        let app = base.poll { _, _, _ in
            if !launched {
                launched = true
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(16)) {
                    handle.update { state, _ in state.ready = true }
                }
            }
            return false
        }
        let args = try ToolingArgs.parseChecked(["--at", "0.2", "--fps", "10", "--scale", "1",
            "--script", #"[{"type":"tap","t":0,"key":"later","wait_s":2}]"#])
        let result = try HeadlessRunner.run(app, args: args)
        #expect(model.pressedAt == 0)
        let tree = try #require(JSONSerialization.jsonObject(with: result.treeJSON) as? [String: Any])
        #expect(tree["t"] as? Double == 0.2)
    }

    @Test func realtimeWakeKeepsOriginalDeadline() {
        let wake = HeadlessWakeSignal()
        let start = RuneExecutionContext.hostUptime
        wake.notify()
        var times: [Double] = []
        let reached = wake.waitRealtime(until: 0.15, since: start) { tick in
            times.append(tick)
            if times.count < 4 {
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(8)) { wake.notify() }
            }
            return true
        }
        #expect(reached && times.count == 4)
        #expect((times.first ?? 1) < 0.05)
        #expect((times.last ?? 1) < 0.13)
        #expect(RuneExecutionContext.hostUptime - start >= 0.15)
        // A deadline already reached must leave a pending notification untouched.
        wake.notify()
        let passed = wake.waitRealtime(until: 0, since: start) { _ in false }
        #expect(passed && wake.wait(timeout: 0))
    }

    @Test func realtimeTicksUseAnAbsoluteOrigin() {
        let wake = HeadlessWakeSignal()
        let origin = RuneExecutionContext.hostUptime
        var ends: [Double] = []
        for index in 1...4 {
            wake.notify()
            let deadline = 0.04 * Double(index)
            wake.waitRealtime(until: deadline, since: origin) { _ in true }
            ends.append(RuneExecutionContext.hostUptime - origin)
        }
        for (index, elapsed) in ends.enumerated() {
            #expect(elapsed >= 0.04 * Double(index + 1))
        }
        #expect((ends.last ?? 1) < 0.3)
    }

    @Test func realtimeUpdateIfArrivesBetweenFrames() throws {
        final class Model {
            var received: Double?
            var sent: Double?
            var ticks: [Double] = []
            var painted = false
        }
        let model = Model()
        let base = App<Model>(size: Vec2(80, 80), state: model) { state, _ in
            if state.received != nil { state.painted = true }
            return el().sizeFull().bg(.white)
        }.gpuBackend(.software).poll { state, _, _ in
            state.ticks.append(RuneExecutionContext.hostUptime)
            return false
        }
        let handle = base.handle()
        let app = base.onReady { _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(10)) {
                let start = RuneExecutionContext.hostUptime
                handle.updateIf { state, _ in
                    state.received = RuneExecutionContext.hostUptime
                    state.sent = start
                    return true
                }
            }
        }
        let args = try ToolingArgs.parseChecked(["--realtime", "--fps", "2", "--at", "1", "--scale", "1"])
        _ = try HeadlessRunner.run(app, args: args)
        try #require(model.ticks.count == 3)
        let received = try #require(model.received)
        let sent = try #require(model.sent)
        #expect(model.painted)
        #expect(received - sent < 0.15)
        #expect(received + 0.1 <= model.ticks[2])
        #expect(model.ticks[2] - model.ticks[0] >= 0.98)
    }
    #endif
}
