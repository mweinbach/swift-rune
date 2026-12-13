import RuneRender
import Testing

@MainActor
@Suite("GPU timing through the public renderer", .serialized)
struct RendererGpuTimerTests {
    @Test func queriesAreOptionalAndDrawCountersSurviveRealDeviceSubmission() throws {
        #if canImport(Metal) || os(Linux) || os(Windows)
        let renderer = try Renderer()
        let runtime = Runtime(state: (), viewport: Vec2(64, 48), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black).child(el().size(16, 32).bg(.white).radius(2))
        }
        let frame = try renderer.frame(runtime, at: 0)
        renderer.resetFrameDrawStats()
        let armed = renderer.beginGpuTimer(frameSeq: 71)
        #expect(armed == renderer.hasGpuTimer)
        _ = try renderer.renderOffscreen(frame)
        let measured = renderer.takeFrameDrawStats()
        #expect(measured.drawCalls > 0 && measured.renderPasses > 0)
        #expect(renderer.takeFrameDrawStats() == FrameDrawStats())
        var samples = Array(renderer.pollGpuTimer())
        #if os(Linux)
        // EGL readback completes preceding work. Query availability may
        // require another driver poll before it is visible to the CPU.
        for _ in 0..<8 where armed && samples.isEmpty {
            _ = try renderer.renderOffscreen(frame)
            samples += renderer.pollGpuTimer()
        }
        #expect(samples.map(\.frameSeq) == (armed ? [71] : []))
        #else
        #expect(samples.allSatisfy { $0.frameSeq == 71 })
        #endif
        renderer.abortGpuTimer()
        renderer.releaseGpuTimer()
        #expect(!renderer.hasGpuTimer && renderer.pollGpuTimer().isEmpty)
        renderer.resetFrameDrawStats()
        renderer.noteExtraDrawPass(passes: 2, draws: 3)
        #expect(renderer.takeFrameDrawStats() == FrameDrawStats(drawCalls: 3, renderPasses: 2))
        #endif
    }
}
