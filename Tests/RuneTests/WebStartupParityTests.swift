import Testing
@testable import Rune

@MainActor @Suite("Browser CPU-first startup")
struct WebStartupParityTests {
    @Test func probeFailureTracksFramesAndBoundsContinuousDrawing() {
        let host = WebAppHost(spec: AppSpec(state: 0) { _, _ in el().sizeFull() })
        let session = WebBrowserSession(host)
        let step = session.gpuStartup
        #expect(step(0, 7, 0) == 0) // FirstPresented
        #expect(step(3, 7, 2) == -2) // AskWebGPU
        #expect(step(2, 7, 1_000) == -1)
        #expect(abs(step(5, 7, 1_025) - 225) < 0.001)
        #expect(step(2, 7, 1_240) == -1)
        #expect(abs(step(3, 7, 1_250) - 240) < 0.001)
        #expect(step(2, 7, 2_980) == -1)
        #expect(abs(step(3, 7, 2_990) - 10) < 0.001)
        #expect(step(3, 7, 3_000) == -3)
        #expect(step(3, 7, 3_002) == -1)
        #expect(host.gpuStartup == .done)
    }

    @Test func quietFallbackStillYieldsAndUrgentWorkSkipsQuiet() {
        var seq = Seq()
        var phase = WebGpuStartup.idle
        #expect(phase.browserStep(0, capabilities: 7, at: 10, seq: &seq) == 0)
        #expect(phase.browserStep(3, capabilities: 7, at: 10, seq: &seq) == -2)
        #expect(phase.browserStep(5, capabilities: 7, at: 500, seq: &seq) == 0)
        #expect(phase.browserStep(3, capabilities: 7, at: 501, seq: &seq) == -3)

        phase = .idle
        #expect(phase.browserStep(0, capabilities: 4, at: 0, seq: &seq) == 250)
        #expect(phase.browserStep(1, capabilities: 4, at: 5, seq: &seq) == 0)
        #expect(phase.browserStep(3, capabilities: 4, at: 6, seq: &seq) == -3)

        phase = .idle
        #expect(phase.browserStep(0, capabilities: 5, at: 0, seq: &seq) == 250)
        #expect(phase.browserStep(3, capabilities: 5, at: 250, seq: &seq) == -2)
        #expect(phase.browserStep(2, capabilities: 5, at: 255, seq: &seq) == -1)
        #expect(phase.browserStep(1, capabilities: 5, at: 260, seq: &seq) == -1)
        #expect(phase.browserStep(5, capabilities: 5, at: 265, seq: &seq) == 0)
        #expect(phase.browserStep(3, capabilities: 5, at: 266, seq: &seq) == -3)
    }

    @Test func noWebGLBackendReportsFailureOnceAndSuccessfulProbesAreTerminal() {
        for probeSucceeded in [true, false] {
            var phase = WebGpuStartup.idle
            var seq = Seq()
            #expect(phase.browserStep(1, capabilities: 1, at: 0, seq: &seq) == 0)
            #expect(phase.browserStep(3, capabilities: 1, at: 1, seq: &seq) == -2)
            let resolved = phase.browserStep(probeSucceeded ? 4 : 5, capabilities: 1, at: 20, seq: &seq)
            #expect(resolved == (probeSucceeded ? -1 : -4))
            #expect(phase == .done)
            #expect(phase.browserStep(5, capabilities: 1, at: 22, seq: &seq) == -1)
        }
    }

    @Test func setupBorrowsWindowTextForAppAndSpecAndRestoresThePreviousLender() {
        let thread = ThreadTextMeasurer.current
        let previous = thread.lent
        var observed: TextSystem?
        let spec = AppSpec(state: 0, setup: { _ in observed = ThreadTextMeasurer.current.lent }) { _, _ in
            el().sizeFull()
        }
        let first = WebAppHost(spec: spec)
        #expect(observed === first.runtime.textSystem)
        #expect(thread.lent === previous)
        let app = App(title: "Setup", size: Vec2(50, 50), state: 1) { _, _ in
            el().sizeFull()
        }.setup { _ in observed = ThreadTextMeasurer.current.lent }
        let second = WebAppHost(app: app)
        #expect(observed === second.runtime.textSystem)
        #expect(observed !== first.runtime.textSystem)
        #expect(thread.lent === previous)
    }

    @Test func livePollMovesPresentExactlyOnceWithoutRecommitting() throws {
        final class Model {
            let offset = Live<Vec2>(.zero)
            var nextX: Float?
        }
        let model = Model()
        let spec = AppSpec(size: Vec2(160, 40), state: model, poll: { state, _, tx in
            if let x = state.nextX {
                state.nextX = nil
                state.offset.set(Vec2(x, 0))
                tx.wakeAfter(0.04)
            }
            return false
        }) { state, _ in
            el().sizeFull().child(el().key("bar").size(12, 8).bg(.white).liveOffset(state.offset.binding))
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        var drawn = 0
        host.onFrameDrawn = { _ in drawn += 1 }
        _ = try host.renderGPUFrame(at: 0)
        session.finishGPU(true)
        let commits = host.runtime.viewCommitCount
        #expect(drawn == 1)
        for tick in 1...5 {
            model.nextX = Float(tick) * 8
            let frame = try host.renderGPUFrame(at: Double(tick) * 0.04, allowCycle: true)
            #expect(!session.presentation.skipped)
            #expect(frame.instances.contains { $0.rect.x == Float(tick) * 8 })
            session.finishGPU(true)
            #expect(!host.runtime.livePending)
            #expect(drawn == tick + 1)
            #expect(host.runtime.viewCommitCount == commits)
        }
        for tick in 7...9 {
            _ = try host.renderGPUFrame(at: Double(tick) * 0.04, allowCycle: true)
            #expect(session.presentation.skipped)
            #expect(drawn == 6)
        }
    }

    @Test func notifyOnlyCompletedFramesWithPresentedElements() throws {
        var states: [Int] = []
        var keyed: [Bool] = []
        let app = App(title: "Completed", size: Vec2(120, 40), state: 10) { counter, _ in
            el().key("shape").size(Float(counter), 18).bg(.white)
        }.onFrameDrawn { runtime in
            states.append(runtime.state)
            keyed.append(runtime.elements().contains { $0.key == "shape" })
        }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        _ = try session.cpuFrame(at: 0, force: true)
        #expect(states == [10])
        _ = try session.renderFrame(at: 0.1, force: true)
        #expect(states == [10])
        session.finishGPU(false)
        #expect(states == [10])
        _ = try session.renderFrame(at: 0.2, force: true)
        session.finishGPU(true)
        #expect(states == [10, 10])
        let unchanged = try session.renderFrame(at: 0.3)
        #expect(unchanged == nil)
        session.finishGPU(true)
        #expect(states == [10, 10])
        host.runtime.update(at: 0.4) { value, _ in value = 42 }
        session.requestPaint()
        _ = try session.renderFrame(at: 0.4)
        session.finishGPU(true)
        #expect(states == [10, 10, 42])
        #expect(keyed == [true, true, true])
    }
}
