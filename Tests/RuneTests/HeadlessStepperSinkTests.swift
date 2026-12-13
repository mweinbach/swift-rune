import Testing
@testable import Rune
#if canImport(CRuneOffscreenGL) && !canImport(Metal)
import CRuneGL
#endif

@Suite("Synchronous stepped capture", .serialized)
struct HeadlessStepperSinkTests {
    private struct State {
        var time: Double = 0
        var results: [Result<FramePixels, CaptureError>] = []
        var presented: [PresentedOutcome] = []
    }

    private func animation() -> App<State> {
        App<State>(size: Vec2(32, 24), state: .init()) { s, _ in
            el().sizeFull().fill(Color(r: min(1, Float(s.time * 2)), g: 0.25, b: 0.125, a: 1))
                .child(el().w(min(32, 8 + Float(s.time * 60))).h(8).fill(.white))
        }.poll { s, now, _ in
            guard now != s.time else { return false }
            s.time = now
            return true
        }
    }

    // Never accessed concurrently. The stepping thread verifies that each
    // callback has returned before it sees the next frame.
    private final class Recorder: FrameSink, @unchecked Sendable {
        enum Failure: Error { case write, finish }
        var frames: [CapturedFrame] = []
        var finishes = 0
        var failAt: Int?
        var failFinish = false

        func frame(_ frame: CapturedFrame) throws {
            frames.append(frame)
            if frame.index == failAt { throw Failure.write }
        }

        func finish() throws {
            finishes += 1
            if failFinish { throw Failure.finish }
        }
    }

    @Test func nativeAndExplicitPlansChooseConsistentReadbackFormats() throws {
        let normal = GpuSinkDriver.Destination(TestGpuFramePool(), pixelFormat: .srgbRGBA8)
        #expect(try normal.plan(srgbBlend: true).renderFormat == OFFSCREEN_FORMAT)
        #expect(try normal.plan(srgbBlend: false).renderFormat == OFFSCREEN_FORMAT_LINEAR)
        let wide = GpuSinkDriver.Destination(TestGpuFramePool(), pixelFormat: .linearRGBA16F)
        let widePlan = try wide.plan(srgbBlend: true)
        #expect(widePlan.renderFormat == .rgba16Float && widePlan.sinkFormat == .rgba16Float)
        #expect(!widePlan.needsHDRPass && !widePlan.srgbBlend)
        let bgra = GpuSinkDriver.Destination(TestGpuFramePool(.bgra8Unorm), pixelFormat: .linearRGBA16F)
        let explicit = try bgra.plan(srgbBlend: false)
        #expect(explicit.renderFormat == .bgra8Unorm && explicit.srgbBlend)
        let pq = GpuSinkDriver.Destination(TestGpuFramePool(encode: .pq(1_000)), pixelFormat: .linearRGBA16F)
        let encoded = try pq.plan(srgbBlend: true)
        #expect(encoded.renderFormat == .rgba16Float && encoded.sinkFormat == .rgb10a2Unorm)
        #expect(!encoded.srgbBlend && encoded.needsHDRPass)
        #expect(throws: ToolingError.self) {
            try animation().gpuFrameSink(TestGpuFramePool(.r8Unorm)).headlessStepper()
        }
        let packed: UInt32 = 1023 | (512 << 10) | (3 << 30)
        let raw: [UInt8] = [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: packed >> $0) }
        let pixel = LinearRGBAFrame.highDepth(width: 1, height: 1, raw: raw, format: .rgb10a2Unorm)
        #expect(pixel.rawBytes == raw && pixel.rgba == [1, 512.0 / 1_023, 0, 1])
        let alpha: UInt32 = 341 | (1 << 30)
        let mixed = [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: alpha >> $0) }
        let third = LinearRGBAFrame.highDepth(width: 1, height: 1, raw: mixed, format: .rgb10a2Unorm)
        #expect(third.rgba == [1, 0, 0, 1.0 / 3])
        #expect(CapturePixels.read32(third.rawBytes, 0) == 1023 | (1 << 30))
    }

    @Test func timestampValidationRejectsInvalidAndSentinelTicks() {
        func decode(_ start: UInt64, _ end: UInt64, period: Double = 1) -> Double? {
            HeadlessGpuTimer.milliseconds(begin: start, end: end, periodNs: period)
        }
        #expect(decode(1_000, 2_500, period: 100) == 0.15)
        #expect(decode(10, 10) == 0)
        #expect(decode(0, 0) == nil && decode(500, 400) == nil)
        #expect(decode(10, .max) == nil && decode(.max, .max) == nil)
        #expect(decode(10, 20, period: 0) == nil && decode(10, 20, period: .nan) == nil)
        #expect(decode(10, 20, period: -.infinity) == nil)
    }

    @Test func cpuDeliveryUsesOutputIndicesAndNeverPublishesIntermediateSteps() throws {
        let recorder = Recorder()
        do {
            let stepper = try animation().frameSink(recorder).gpuBackend(.software).headlessStepper(.init(fps: 24))
            stepper.setRecordHistory(true)
            let commands: [() throws -> PassTimings] = [
                { try stepper.stepBy(0.1) }, { try stepper.stepFrame() },
                { try stepper.seekToFrame(7) }, { try stepper.seekToTime(0.8) },
                { try stepper.seekToTime(stepper.timeS) },
            ]
            for (i, step) in commands.enumerated() {
                let timing = try step()
                let frame = try #require(recorder.frames.last)
                #expect(recorder.frames.count == i + 1 && frame.index == i)
                #expect(frame.timeS == timing.timeS)
                #expect(frame.width == 32 && frame.height == 24 && frame.scale == 1)
                #expect(try frame.rgba == stepper.readRGBABuffer().bytes)
            }
            try stepper.resize(Vec2(20, 10), scale: 2)
            let (image, _) = try stepper.stepAndReadRGBA()
            let last = try #require(recorder.frames.last)
            #expect(last.scale == 2 && last.width == 40 && last.height == 20)
            #expect(last.rgba == image.bytes && recorder.frames.count == 6)
        }
        #expect(recorder.finishes == 1)
        let unused = Recorder()
        let stepper = try animation().frameSink(unused).gpuBackend(.software).headlessStepper()
        try stepper.finish()
        #expect(unused.finishes == 0)
        #expect(throws: ToolingError.self) { try stepper.stepFrame() }
    }

    @Test func failedSinksAreTerminalAndFinishErrorsAreObservable() throws {
        let recorder = Recorder()
        recorder.failAt = 1
        let stepper = try animation().frameSink(recorder).gpuBackend(.software).headlessStepper()
        try stepper.stepFrame()
        #expect(throws: Recorder.Failure.write) { try stepper.stepFrame() }
        #expect(throws: ToolingError.self) { try stepper.seekToTime(2) }
        try stepper.finish()
        #expect(recorder.frames.map(\.index) == [0, 1] && recorder.finishes == 0)
        let late = Recorder()
        late.failFinish = true
        let finishing = try animation().frameSink(late).gpuBackend(.software).headlessStepper()
        try finishing.stepFrame()
        #expect(throws: Recorder.Failure.finish) { try finishing.finish() }
        try finishing.finish()
        #expect(late.finishes == 1)
    }

    private final class DrawUI: Compositor {
        func render(frame: CompositorFrame<State>) { frame.drawUI() }
    }

    @Test func compositorTimestampsCoverTheDrawAndCanBeDisabled() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let reference = try animation().headlessStepperWithGPU(renderer)
        let (image, normalTiming) = try reference.stepAndReadRGBA()
        let composed = try animation().compositor(DrawUI()).headlessStepperWithGPU(renderer)
        let (composited, timing) = try composed.stepAndReadRGBA()
        #expect(composited == image)
        let pass = try #require(timing.passes.first { $0.name == "compositor" })
        #expect(pass.passCount >= 1 && pass.gpuMs == timing.gpuMs)
        if let measured = timing.gpuMs { #expect(measured.isFinite && measured >= 0) }
        #if canImport(CRuneOffscreenGL) && !canImport(Metal)
        try renderer.context.makeCurrent()
        if let query = rune_gl_frame_timer_open(renderer.gl.resolver) {
            rune_gl_timer_close(query)
            #expect(normalTiming.gpuMs != nil && timing.gpuMs != nil)
        } else {
            #expect(normalTiming.gpuMs == nil && timing.gpuMs == nil)
        }
        #else
        #expect(normalTiming.gpuMs == normalTiming.passes.first?.gpuMs)
        #endif
        let disabled = try animation().compositor(DrawUI()).headlessStepperWithGPU(
            renderer, config: .init(gpuTimestamps: false))
        let off = try disabled.stepFrame()
        #expect(off.gpuMs == nil && off.passes.allSatisfy { $0.gpuMs == nil })
    }

    private func requestCapture(_ stepper: HeadlessStepper<State>) {
        stepper.update { _, tx in
            tx.captureFrame { (state: inout State, result, _) in state.results.append(result) }
            tx.afterPresented { (state: inout State, outcome, _) in state.presented.append(outcome) }
        }
    }

    @Test func gpuOnlyReadsBackOnlyAnExplicitCaptureAndCompanionsKeepTheirPixels() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let gpu = TestGpuFramePool()
        let stepper = try animation().gpuFrameSink(gpu).headlessStepperWithGPU(renderer)
        try stepper.stepFrame()
        #expect(gpu.requests.count == 1 && gpu.submitted == [0] && gpu.completed == gpu.requests)
        #expect(gpu.requests.first?.requiredUsage == .renderAttachment)
        #expect(throws: ToolingError.self) { try stepper.readRGBABuffer() }
        requestCapture(stepper)
        try stepper.stepFrame()
        try stepper.stepFrame()
        #expect(gpu.requests.map(\.needsCopySrc) == [false, true, false])
        let captured = try #require(stepper.state.results.first).get()
        #expect(captured.width == 32 && captured.height == 24)
        #expect(stepper.state.presented == [.presented(nil)])
        try stepper.finish()
        #expect(gpu.finishes == 1)

        for format: GpuTextureFormat in [.rgba16Float, .rgb10a2Unorm, .bgra8Unorm] {
            let gpu = TestGpuFramePool(format)
            gpu.read = true
            let cpu = Recorder()
            let combined = try animation().frameSink(cpu).gpuFrameSink(gpu).headlessStepperWithGPU(renderer)
            for i in 0..<3 {
                let (frame, _) = try combined.stepAndReadRGBA()
                let request = try #require(gpu.completed.last)
                #expect(request.index == i && request.needsCopySrc && request.format == format)
                #expect(cpu.frames.last?.rgba == frame.bytes)
                let linear = try combined.readLinearRGBABuffer()
                #expect(linear.format == format)
                #expect(gpu.pixels.last == linear.rawBytes)
            }
            try combined.finish()
            #expect(cpu.finishes == 1 && gpu.finishes == 1)
        }
    }

    @Test func droppingAttemptsBothSinksEvenWhenGpuFinishThrows() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        func run(_ cpu: Recorder, _ gpu: TestGpuFramePool, explicit: Bool) throws {
            gpu.failure = .finish
            let stepper = try animation().frameSink(cpu).gpuFrameSink(gpu).headlessStepperWithGPU(renderer)
            try stepper.stepFrame()
            if explicit {
                #expect(throws: TestGpuFramePool.Failure.finish) { try stepper.finish() }
            }
        }
        for explicit in [true, false] {
            let gpu = TestGpuFramePool(), cpu = Recorder()
            try run(cpu, gpu, explicit: explicit)
            #expect(gpu.finishes == 1)
            #expect(cpu.finishes == (explicit ? 0 : 1))
        }
    }

    @Test func sinkFailuresResolveCaptureAndPresentationBeforeReturning() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        for mode in [TestGpuFramePool.Failure.acquire, .beforeSubmit, .complete] {
            let gpu = TestGpuFramePool()
            gpu.failure = mode
            let stepper = try animation().gpuFrameSink(gpu).headlessStepperWithGPU(renderer)
            try stepper.stepFrame()
            requestCapture(stepper)
            #expect(throws: mode) { try stepper.stepFrame() }
            let result = try #require(stepper.state.results.first)
            #expect(stepper.state.results.count == 1)
            #expect(((try? result.get()) != nil) == (mode == .complete))
            #expect(stepper.state.presented == [mode == .complete ? .presented(nil) : .discarded])
            #expect(throws: ToolingError.self) { try stepper.stepFrame() }
            try stepper.finish()
            #expect(gpu.requests.count == 2 && gpu.finishes == 0)
        }
    }

    @Test func everyShutterEntryPointDeliversJustOneAveragedFrame() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let gpu = TestGpuFramePool(), cpu = Recorder()
        let config = HeadlessStepperConfig(fps: 30, shutter: .init(samples: 4, angle: 360))
        let stepper = try animation().frameSink(cpu).gpuFrameSink(gpu).headlessStepperWithGPU(renderer, config: config)
        for i in 0..<4 {
            let result: PassTimings
            switch i {
            case 0: result = try stepper.stepFrame()
            case 1: result = try stepper.stepBy(1.0 / 30)
            case 2: result = try stepper.seekToFrame(1)
            default: result = try stepper.seekToTime(1.0 / 30)
            }
            #expect((result.passes.first?.passCount ?? 0) >= 4)
            #expect(gpu.completed.count == i + 1 && cpu.frames.count == i + 1)
            let request = try #require(gpu.requests.last)
            #expect(request.requiredUsage.contains(.copyDst) && !request.needsCopySrc)
            #expect(request.index == i && request.timeS == result.timeS)
            #expect(try cpu.frames.last?.rgba == stepper.readRGBABuffer().bytes)
        }
        try stepper.finish()
        #expect(cpu.finishes == 1 && gpu.finishes == 1)
    }

    @Test func hdrTransferPreservesTheWorkingImageAndSkipsCopyOnTheBorrowedTarget() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let pool = TestGpuFramePool(encode: .pq(1_000))
        let stepper = try animation().gpuFrameSink(pool).headlessStepperWithGPU(renderer)
        try stepper.stepFrame()
        let request = try #require(pool.completed.first)
        #expect(request.format == .rgb10a2Unorm && request.color.transfer == .pq)
        #expect(request.requiredUsage == .renderAttachment)
        #expect(try stepper.readLinearRGBABuffer().format == .rgba16Float)
        #expect(try stepper.readRGBABuffer().bytes.count == 32 * 24 * 4)
    }
}
