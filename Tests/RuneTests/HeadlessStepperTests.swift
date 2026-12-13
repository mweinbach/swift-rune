import Foundation
import Testing
@testable import Rune

@Suite("Headless stepping, raw pixels and timing export")
struct HeadlessStepperTests {
    private func animation() -> App<Double> {
        App<Double>(size: Vec2(16, 12), state: 0) { t, _ in
            el().sizeFull().bg(Color(r: Float(t), g: 0.25, b: 0, a: 1))
                .child(memo("badge", deps: true) { el().size(2, 2).bg(.white) })
        }.poll { state, now, _ in
            guard state != now else { return false }
            state = now
            return true
        }.gpuBackend(.software)
    }

    @Test func deterministicFrameAndTimeSeeks() throws {
        let config = HeadlessStepperConfig(fps: 30)
        let stepped = try animation().headlessStepper(config)
        let byFrame = try animation().headlessStepper(config)
        let byTime = try animation().headlessStepper(config)
        #expect(throws: ToolingError.self) { try stepped.readRGBABuffer() }
        let (first, start) = try stepped.stepAndReadRGBA()
        #expect(start.frameIndex == 0 && start.timeS == 0)
        #expect(start.instanceCount > 0)
        #expect(start.cacheCounts.memoMisses > 0)
        let frames = try stepped.stepFrames(6)
        #expect(frames.map(\.frameIndex) == [1, 2, 3, 4, 5, 6])
        #expect(frames.contains { $0.cacheCounts.memoHits > 0 })
        let final = try stepped.readRGBABuffer()
        #expect(first != final)
        try byFrame.seekToFrame(6)
        try byTime.seekToTime(0.2)
        #expect(byFrame.frameIndex == 6 && byTime.frameIndex == 6)
        #expect(try byFrame.readRGBABuffer() == final)
        #expect(try byTime.readRGBABuffer() == final)
        #expect(throws: ToolingError.self) { try byFrame.seekToFrame(5) }
        #expect(throws: ToolingError.self) { try byTime.seekToTime(0.1) }
        try byTime.seekToTime(0.21)
        #expect(byTime.frameIndex == 7)
        try byTime.stepBy(0.5)
        try byTime.stepFrame()
        #expect(abs(byTime.timeS - (0.71 + 1.0 / 30)) < 1e-9)
        #expect(byTime.state == byTime.timeS)
    }

    @Test func readbackTracksScaleResizeAndTransparentAlpha() throws {
        let app = App<Void>(size: Vec2(8, 6), state: ()) { _, _ in
            el().sizeFull().bg(Color(r: 1, g: 0, b: 0, a: 0.5))
        }.gpuBackend(.software)
        let stepper = try app.headlessStepper(.init(scale: 2, transparent: true))
        let (rgba, _) = try stepper.stepAndReadRGBA()
        #expect(rgba.width == 16 && rgba.height == 12)
        #expect(rgba.expectedByteLen == 16 * 12 * 4)
        #expect(rgba.row(1)?.count == 64)
        #expect(rgba.row(-1) == nil && rgba.row(12) == nil)
        #expect(rgba.pixel(x: 8, y: 6) == SIMD4(255, 0, 0, 128))
        #expect(rgba.pixel(x: 16, y: 6) == nil)
        #expect(try stepper.readRGBABuffer() == rgba)
        let linear = try stepper.readLinearRGBABuffer()
        #expect(linear.rawBytes == rgba.bytes)
        #expect(linear.pixel(x: 8, y: 6) == SIMD4<Float>(1, 0, 0, 128.0 / 255))
        try stepper.resize(Vec2(20, 10), scale: 1)
        #expect(throws: ToolingError.self) { try stepper.readRGBABuffer() }
        let (next, _) = try stepper.stepAndReadRGBA()
        #expect(next.bytes.count == 20 * 10 * 4)
        #expect(rgba.bytes.count == 16 * 12 * 4)
    }

    @Test func halfFloatKeepsExtendedRange() throws {
        let app = App<Void>(size: Vec2(8, 8), state: ()) { _, _ in
            el().sizeFull().bg(.p3(1, 0, 0))
        }.gpuBackend(.software)
        let stepper = try app.headlessStepper(.init(pixelFormat: .linearRGBA16F))
        let (frame, _) = try stepper.stepAndReadRGBA()
        #expect(frame.pixel(x: 4, y: 4) == SIMD4(255, 0, 0, 255))
        let linear = try stepper.readLinearRGBABuffer()
        #expect(linear.format == .rgba16Float)
        #expect(linear.rawBytes.count == 8 * 8 * 8)
        let pixel = try #require(linear.pixel(x: 4, y: 4))
        #expect(pixel.x > 1.1 && pixel.y < -0.02 && pixel.w == 1)
    }

    @Test func alphaIsRemovedExactlyOnceWhenAnOpaqueRootChanges() throws {
        let app = App<Bool>(size: Vec2(8, 8), state: true) { opaque, _ in
            el().sizeFull().bg(Color(r: 0.25, g: 0, b: 0, a: opaque ? 1 : 0.5))
        }
        let config = HeadlessStepperConfig(transparent: true)
        func check(_ stepper: HeadlessStepper<Bool>) throws {
            try stepper.stepFrame()
            stepper.update { state, tx in state = false; tx.instant() }
            let (frame, _) = try stepper.stepAndReadRGBA()
            let pixel = try #require(frame.pixel(x: 4, y: 4))
            // Linear 0.25 encodes to sRGB 137 before rounding at the framebuffer.
            #expect(abs(Int(pixel.x) - 137) <= 3)
            #expect(abs(Int(pixel.w) - 128) <= 1)
        }
        try check(app.gpuBackend(.software).headlessStepper(config))
        if let renderer = try? OffscreenGPURenderer() {
            try check(app.headlessStepperWithGPU(renderer, config: config))
        }
    }

    @Test func sceneLayoutSharedUpdatesAndHooks() throws {
        struct State {
            var measured: Float = 0
            var fromScene = false
            var ready = false
        }
        var readyCount = 0
        var checks = 0
        var encoded = 0
        var stages: [FrameStage] = []
        let app = App<State>(size: Vec2(16, 10), state: State()) { state, _ in
            el().key("root").sizeFull()
                .bg(state.measured == 16 && state.ready && state.fromScene ? .white : .black)
                .onLayout { state, rect in state.measured = rect[2] }
        }.gpuBackend(.software)
            .scene("initial") { state, _ in state.fromScene = true }
            .onReady { _ in readyCount += 1 }
            .onFrameEncoded { _ in encoded += 1 }
            .onFrameStage { stages.append($0.stage) }
        let handle = app.handle()
        let stepper = try app.settleReady {
            checks += 1
            if checks == 1 { handle.update { state, tx in state.ready = true; tx.instant() } }
            return checks >= 2
        }.headlessStepper(.init(scene: "initial", runOnReady: true))
        let (frame, timing) = try stepper.stepAndReadRGBA()
        #expect(timing.settled)
        #expect(stepper.state.fromScene)
        #expect(stepper.state.measured == 16 && stepper.state.ready)
        #expect(frame.pixel(x: 4, y: 4) == SIMD4(255, 255, 255, 255))
        stepper.update { state, tx in state.ready = false; tx.instant() }
        let (next, _) = try stepper.stepAndReadRGBA()
        #expect(next.pixel(x: 4, y: 4) == SIMD4(0, 0, 0, 255))
        #expect(readyCount == 1 && encoded == 2)
        #expect(stages.contains(.runtime) && stages.contains(.encode) && stages.contains(.paint))
        let timeout = try animation().settleReady { false }.headlessStepper(.init(settleTimeoutSeconds: 0))
        #expect(try !timeout.stepFrame().settled)
        let predicate = try animation().settleReady(timeout: 0) { $0 > 0 }.headlessStepper()
        #expect(try !predicate.stepFrame().settled)
        #expect(try predicate.stepFrame().settled)
    }

    @Test func historyAndTimingSchema() throws {
        let stepper = try animation().headlessStepper()
        #expect(stepper.exportTimingsJSON() == "[]")
        stepper.setRecordHistory(true)
        let frames = try stepper.stepFrames(3)
        #expect(stepper.timingsHistory == frames)
        let json = try JSONSerialization.jsonObject(with: Data(stepper.exportTimingsJSON().utf8))
        let array = try #require(json as? [[String: Any]])
        #expect(array.count == 3)
        #expect(array[2]["frame_index"] as? Int == 2)
        #expect(array[2]["gpu_ms"] is NSNull)
        let passes = try #require(array[2]["passes"] as? [[String: Any]])
        #expect(passes[0]["name"] as? String == "frame")
        #expect(passes[0]["gpu_ms"] is NSNull)
        stepper.clearTimingsHistory()
        #expect(stepper.exportTimingsJSON() == PassTimings.exportSeriesJSON([frames[2]]))
        var bad = PassTimings()
        bad.updateMs = .nan
        bad.paintMs = -.infinity
        bad.gpuMs = -1
        let sanitized = try JSONSerialization.jsonObject(with: Data(bad.toJSON(pretty: true).utf8))
        let values = try #require(sanitized as? [String: Any])
        #expect(values["gpu_ms"] as? Int == 0)
        #expect(values["update_ms"] as? Int == 0)
        #expect(values["paint_ms"] as? Int == 0)
        let series = PassTimings.exportSeriesJSONValue([frames[2], bad, frames[0]])
        #expect(series.count == 3)
        #expect(series[0]["frame_index"] as? UInt64 == 2)
        #expect(series[0]["gpu_ms"] is NSNull)
        #expect(series[1]["gpu_ms"] as? Double == 0)
        #expect(series[1]["update_ms"] as? Double == 0)
        #expect(series[1]["paint_ms"] as? Double == 0)
        #expect(series[2]["frame_index"] as? UInt64 == 0)
        #expect(JSONSerialization.isValidJSONObject(series))
        #expect(PassTimings.exportSeriesJSONValue([]).isEmpty)
    }

    @Test func invalidInputsAndShortBuffers() throws {
        #expect(throws: ToolingError.self) { try HeadlessStepperConfig(scale: .nan).validate() }
        #expect(throws: ToolingError.self) { try HeadlessStepperConfig(fps: 0).validate() }
        #expect(throws: ToolingError.self) { try HeadlessStepperConfig(size: .zero).validate() }
        #expect(throws: ToolingError.self) { try animation().headlessStepper(.init(scene: "missing")) }
        let short = RGBAFrame(width: Int.max, height: Int.max, bytes: [1, 2])
        #expect(short.pixel(x: 0, y: 0) == nil && short.row(0) == nil)
        #expect(short.expectedByteLen == Int.max)
        #expect(short.toLinearF32().isEmpty)
    }

    @Test func settleChecksEachCapturedFrame() throws {
        var checks = 0
        let app = animation().settleReady { checks += 1; return true }
        let args = try ToolingArgs.parseChecked(["--frames", "3", "--start", "0.2", "--scale", "1", "--settle"])
        _ = try HeadlessRunner.run(app, args: args)
        #expect(checks == 3)
        #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked(["--settle"]) }
    }

    @Test func idleStopHonorsEventsAndWritesClipSummary() throws {
        let clip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: clip) }
        let recorder = Recorder()
        let app = App<Int>(size: Vec2(16, 12), state: 0) { _, _ in el().sizeFull().bg(.white) }
            .gpuBackend(.software).settleReady { $0 == 0 }.frameSink(recorder)
        let args = try ToolingArgs.parseChecked([
            "--script", #"[{"type":"mark","t":0.4,"name":"event"}]"#,
            "--clip-out", clip.path, "--fps", "10", "--until-idle", "0.2", "--max-duration", "2", "--settle",
        ])
        let output = try HeadlessRunner.run(app, args: args)
        let data = try JSONSerialization.jsonObject(with: Data(contentsOf: clip))
        let metadata = try #require(data as? [String: Any])
        let idle = try #require(metadata["idleAtFrame"] as? Int)
        #expect(idle >= 4)
        #expect(output.frameCount == idle + 3)
        #expect(metadata["framesWritten"] as? Int == recorder.frames.count)
        #expect((metadata["settle"] as? [String: Any])?["frames"] as? Int == output.frameCount)
        #expect((metadata["marks"] as? [[String: Any]])?.first?["frame"] as? Int == 4)
    }

    @Test func seekableVideoUsesIndependentOutputRate() throws {
        let args = try ToolingArgs.parseChecked(["--fps", "120", "--video-fps", "30", "--seekable", "--video", "clip.mp4"])
        #expect(args.fps == 120 && args.videoRate == 30)
        for ext in ["mp4", "webm"] {
            let flags = try ToolingVideoEncoder.ffmpegArgs(
                outputPath: "clip." + ext, width: 16, height: 12, fps: args.videoRate, seekable: args.seekable
            )
            let gop = try #require(flags.firstIndex(of: "-g"))
            #expect(flags[gop + 1] == "1")
        }
        #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked(["--video-fps", "60"]) }
    }

    @Test func maxDurationBoundsRangeAndKeepsRequestedCheckpoints() throws {
        let args = try ToolingArgs.parseChecked(["--fps", "10", "--frames", "30", "--max-duration", "0.25"])
        #expect(try HeadlessRunner.run(animation(), args: args).frameCount == 3)
        let excluded = try ToolingArgs.parseChecked(["--fps", "10", "--at", "0.3", "--max-duration", "0.25"])
        #expect(throws: ToolingError.self) { try HeadlessRunner.run(animation(), args: excluded) }
        for flags in [["--until-idle", "-1"], ["--max-duration", "0"], ["--max-duration", "nan"]] {
            #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked(flags) }
        }
    }

    private final class Recorder: FrameSink, @unchecked Sendable {
        enum Failure: Error { case stopped }
        private let lock = NSLock()
        private var captured: [CapturedFrame] = []
        private var finished = 0
        private let stopAt: Int?

        init(stopAt: Int? = nil) { self.stopAt = stopAt }
        var frames: [CapturedFrame] { lock.withLock { captured } }
        var finishes: Int { lock.withLock { finished } }

        func frame(_ frame: CapturedFrame) throws {
            lock.withLock { captured.append(frame) }
            if frame.index == stopAt { throw Failure.stopped }
        }

        func finish() { lock.withLock { finished += 1 } }
    }

    @Test func streamingFramesRespectRangeAndStopOnFailure() throws {
        let args = try ToolingArgs.parseChecked([
            "--frames", "3", "--start", "0.2", "--fps", "10", "--scale", "1", "--every", "2",
        ])
        let recorder = Recorder()
        _ = try HeadlessRunner.run(animation().frameSink(recorder), args: args)
        #expect(recorder.finishes == 1)
        #expect(recorder.frames.map(\.index) == [0, 1, 2])
        for frame in recorder.frames {
            #expect(abs(frame.timeS - Double(frame.index + 2) / 10) < 1e-9)
            #expect(frame.width == 16 && frame.height == 12 && frame.scale == 1)
            #expect(frame.rgba.count == 16 * 12 * 4)
        }

        let failing = Recorder(stopAt: 1)
        #expect(throws: Recorder.Failure.self) {
            try HeadlessRunner.run(animation().frameSink(failing), args: args)
        }
        #expect(failing.frames.map(\.index) == [0, 1])
        #expect(failing.finishes == 0)
        let empty = Recorder()
        _ = try HeadlessRunner.run(animation().frameSink(empty), args: ToolingArgs.parseChecked(["--frames", "0"]))
        #expect(empty.frames.isEmpty && empty.finishes == 0)
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @Test func desktopStreamsCompositedFramesAtSelectedTimes() throws {
        let recorder = Recorder()
        let app = animation().frameSink(recorder)
        let args = try ToolingArgs.parseChecked([
            "--force-cpu", "--frames", "2", "--start", "0.5", "--fps", "4", "--scale", "1",
        ])
        let desktop = VirtualDesktop(displays: [
            VirtualDisplay(id: 1, frame: [0, 0, 32, 24], scale: 1, primary: true),
        ])
        let output = try VirtualDesk.runHeadlessDesktop(
            members: [DesktopWindow(app: app, scale: 1)], args: args, options: app.runOptions, desktop: desktop,
            backdropRGBA: [UInt8](repeating: 0, count: 32 * 24 * 4), width: 32, height: 24
        )
        #expect(recorder.frames.map(\.index) == [0, 1])
        #expect(recorder.frames.map(\.timeS) == [0.5, 0.75])
        #expect(recorder.frames.last?.rgba == output.finalFrame.rgba)
        #expect(recorder.frames.first?.width == 32 && recorder.frames.first?.height == 24)
        #expect(recorder.finishes == 1)
    }
    #endif

    @Test func selectedWindowScopesScriptKeys() throws {
        let app = App<Int>(size: Vec2(32, 24), state: 0) { _, _ in
            el().key("main-only").sizeFull()
        }.scene("popout") { _, _ in
            RuneMultiWindow.openWindow(AppWindowSpec(key: "popout", app:
                AppSpec(size: Vec2(16, 12), state: 0) { _, _ in el().key("child-only").sizeFull() }))
        }
        let flags = ["--force-cpu", "--scene", "popout", "--window", "popout", "--script"]
        let hit = flags + [#"[{"t":0.05,"type":"tap","key":"child-only"}]"#]
        let miss = flags + [#"[{"t":0.05,"type":"tap","key":"main-only"}]"#]
        _ = try HeadlessRunner.run(app, args: ToolingArgs.parseChecked(hit))
        #expect(throws: ToolingError.self) {
            try HeadlessRunner.run(app, args: ToolingArgs.parseChecked(miss))
        }
    }

    @Test func wheelScriptPreservesExplicitTimesAndMomentum() throws {
        let events = try HeadlessRunner.parseScript(jsonData: Data("""
        [{"t":0.1,"type":"wheel","dy":-2,"momentum":true,"notch":true,"time":0.06}]
        """.utf8))
        guard case .wheel(let wheel) = events.last?.action else {
            Issue.record("Expected a wheel event")
            return
        }
        #expect(wheel.time == 0.06 && wheel.momentum && wheel.notch)
        let rt = Runtime(state: [WheelEvent](), viewport: Vec2(16, 12), pixelScale: 1, view: { _, _ in
            el().sizeFull().onWheel { heard, event, _ in heard.append(event); return true }
        })
        _ = rt.frame(at: 0)
        rt.wheelEvent(wheel.at(4, 4), now: 0.1)
        rt.wheelEvent(wheel.at(4, 4).time(nil), now: 0.2)
        rt.wheelEvent(wheel.at(4, 4).time(.nan), now: 0.3)
        #expect(rt.state.map(\.time) == [0.06, 0.2, 0.3])
        #expect(rt.state.allSatisfy { $0.momentum })
        for field in [#""time":-1"#, #""time":true"#, #""momentum":1"#] {
            let json = #"[{"type":"wheel","t":0,\#(field)}]"#
            #expect(throws: ToolingError.self) { try HeadlessRunner.parseScript(jsonData: Data(json.utf8)) }
        }
    }
}
