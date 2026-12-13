import Testing
import RuneMotion
@testable import Rune

@Suite("Frame-level runtime queries")
struct FrameQueryParityTests {
    @Test("The scene recorder and the channel collector enable tracing independently")
    func traceState() throws {
        let runtime = Runtime(state: (), viewport: Vec2(160, 80)) { _, _ in el().sizeFull() }
        #expect(!runtime.tracing())
        let buffer = SharedBuffer()
        let trace = MotionTrace(header: TraceHeader(launch: "queries", width: 160, height: 80, hz: 60, scale: 1),
                                sharedBuffer: buffer)
        runtime.setTrace(trace)
        #expect(runtime.tracing())
        #expect(runtime.traceChannels == nil)
        runtime.traceChannel("temperature", "level", 12.5)
        _ = runtime.frame(at: 0)
        let taken = runtime.takeTrace()
        #expect(taken != nil && !runtime.tracing())
        runtime.traceChannels = [:]
        #expect(runtime.tracing())
        runtime.traceChannel("x", kind: "position", value: 14.5)
        runtime.traceChannel("opacity", "level", 0.5)
        runtime.traceChannel("unrecognized", "missing", 1)
        #expect(runtime.traceChannels?["x"]?.value == 14.5)
        #expect(runtime.traceChannels?["x"]?.kind == .position)
        #expect(runtime.traceChannels?["opacity"]?.value == 0.5)
        #expect(runtime.traceChannels?["unrecognized"] == nil)
        runtime.traceChannels = nil
        #expect(!runtime.tracing())
    }

    @Test("A patch stays pending until a frame consumes it")
    func patch() {
        let hub = HotPatchHub()
        let runtime = Runtime(state: (), viewport: Vec2(140, 90)) { _, _ in el().sizeFull() }
        runtime.enableHotPatches(from: hub)
        _ = runtime.frame(at: 0)
        #expect(!runtime.patchPending)
        hub.patched()
        #expect(runtime.patchPending)
        _ = runtime.frame(at: 0.01)
        #expect(!runtime.patchPending)
        runtime.disableHotPatches()
        hub.patched()
        #expect(!runtime.patchPending)
    }

    @Test("Profiling lists visible loop paths in tree order")
    func visibleLoops() {
        let cycle = Cycle(period: 1, stops: [(0, 0.3), (0.5, 1), (1, 0.3)], fps: 10)
        let runtime = Runtime(state: (), viewport: Vec2(120, 80)) { _, _ in
            el().key("panel").sizeFull().clipSoft(0)
                .child(el().key("z").absolute(x: 4, y: 4).size(12, 12).bg(.white).looping(.cycle(cycle)))
                .child(el().key("hidden").absolute(x: 260, y: 4).size(12, 12).bg(.white).looping(.cycle(cycle)))
                .child(el().key("a").absolute(x: 38, y: 4).size(12, 12).bg(.white).looping(.cycle(cycle)))
        }
        _ = runtime.renderFrame(at: 0)
        let drawn = runtime.fpLoops()
        #expect(drawn.map { $0.split(separator: "/").last.map(String.init) } == ["@z", "@a"])
    }
}
