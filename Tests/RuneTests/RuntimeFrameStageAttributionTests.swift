import Testing
@testable import Rune

@Suite("Runtime frame stage attribution")
struct RuntimeFrameStageAttributionTests {
    private func frame<State>(_ runtime: Runtime<State>, seq: UInt64, at time: Double) -> [FrameStage] {
        var events: [FrameStageEvent] = []
        let observer = HostObservability(.init(onFrameStage: { events.append($0) }))
        observer.withScopedStages(seq: seq) {
            FrameStageEmitter.withStage(.runtime) { _ = runtime.frame(at: time) }
        }
        var stack: [FrameStage] = []
        var stages: [FrameStage] = []
        for event in events {
            #expect(event.seq == seq)
            if event.boundary == .begin {
                stack.append(event.stage)
                stages.append(event.stage)
            } else {
                let top = stack.popLast()
                #expect(top == event.stage)
            }
        }
        #expect(stack.isEmpty)
        #expect(stages.first == .runtime)
        return stages
    }

    @Test func nestedWorkDoesNotReportIdleInput() {
        let rt = Runtime(state: 0, viewport: Vec2(160, 120), pixelScale: 1) { count, _ in
            el().key("btn").size(80, 30).onPress { $0 += 1 }.child(text("count \(count)"))
        }
        _ = frame(rt, seq: 0, at: 0)
        let idle = frame(rt, seq: 1, at: 1.0 / 60)
        #expect(!idle.contains(.input))
        #expect(idle.contains(.motion))
        rt.pointerMove(to: Vec2(10, 10), at: 0.02)
        rt.pointerDown(at: Vec2(10, 10), at: 0.02)
        rt.pointerUp(at: Vec2(10, 10), at: 0.02)
        let active = frame(rt, seq: 2, at: 2.0 / 60)
        #expect(rt.state == 1)
        for expected in [FrameStage.runtime, .input, .commit, .motion] {
            #expect(active.contains(expected))
        }
    }

    @Test func liveSizesAreTimedWithoutRebuildingTheView() {
        let width = Live<Float>(32)
        let rt = Runtime(state: width, viewport: Vec2(160, 120), pixelScale: 1) { live, _ in
            row().sizeFull().child(el().key("pane").hFull().liveWidth(live))
        }
        _ = frame(rt, seq: 0, at: 0)
        let views = rt.viewCommitCount
        width.set(90)
        let active = frame(rt, seq: 1, at: 0.01)
        #expect(active.contains(.layout))
        #expect(!active.contains(.input))
        #expect(rt.viewCommitCount == views)
        #expect(rt.element(byKey: "pane")?.rect[2] == 90)
    }
}
