import Foundation
import Testing
@testable import Rune

/// Mirrors the texture pool in tooling/headless/gpu_sink_tests.rs. A sink
/// may sample the completed images by opting in to its own COPY_SRC usage.
final class TestGpuFramePool: GpuFrameSink, @unchecked Sendable {
    enum Failure: Error, Equatable { case acquire, beforeSubmit, complete, finish }
    let wanted: GpuTextureFormat?
    let transfer: CaptureEncode
    var read = false
    var omitCopy = false
    var failure: Failure?
    private var pool = [GpuFrameTexture]()
    private var lent = [Int: ObjectIdentifier]()
    private(set) var requests = [GpuFrameRequest]()
    private(set) var submitted = [Int]()
    private(set) var completed = [GpuFrameRequest]()
    private(set) var pixels = [[UInt8]]()
    private(set) var allocated = 0
    private(set) var reused = 0
    private(set) var finishes = 0

    init(_ format: GpuTextureFormat? = nil, encode: CaptureEncode = .native) {
        self.wanted = format
        self.transfer = encode
    }

    func format() -> GpuTextureFormat? { wanted }
    func encode() -> CaptureEncode { transfer }

    func acquire(_ device: GpuFrameDevice, request: GpuFrameRequest) throws -> GpuFrameTexture {
        requests.append(request)
        if failure == .acquire && request.index == 1 { throw Failure.acquire }
        let texture: GpuFrameTexture
        if let i = pool.firstIndex(where: { $0.width == request.width && $0.height == request.height
            && $0.format == request.format && $0.usage.isSuperset(of: request.requiredUsage) }) {
            texture = pool.remove(at: i)
            reused += 1
        } else {
            if omitCopy {
                texture = try device.makeTexture(width: request.width, height: request.height,
                                                 format: request.format, usage: .renderAttachment)
            } else {
                texture = try device.makeTexture(request, extraUsage: read ? .copySrc : [])
            }
            allocated += 1
        }
        #expect(!lent.values.contains(ObjectIdentifier(texture)))
        lent[request.index] = ObjectIdentifier(texture)
        return texture
    }

    func beforeSubmit(_ encoder: GpuFrameCommands, request: GpuFrameRequest) throws {
        #expect(lent[request.index] == ObjectIdentifier(encoder.target))
        if failure == .beforeSubmit && request.index == 1 { throw Failure.beforeSubmit }
        submitted.append(request.index)
    }

    func onComplete(_ frame: CapturedGpuFrame) throws {
        if failure == .complete && frame.index == 1 { throw Failure.complete }
        let owner = lent.removeValue(forKey: frame.index)
        #expect(owner == ObjectIdentifier(frame.texture))
        #expect(frame.width == frame.texture.width && frame.height == frame.texture.height)
        #expect(frame.format == frame.texture.format && frame.scale > 0)
        completed.append(frame.request)
        if read { pixels.append(try frame.texture.readRaw()) }
        pool.append(frame.intoTexture())
    }

    func finish() throws {
        #expect(lent.isEmpty)
        finishes += 1
        pool.removeAll()
        if failure == .finish { throw Failure.finish }
    }
}

final class CompanionFrameSink: FrameSink, @unchecked Sendable {
    private let lock = NSLock()
    private var captured = [CapturedFrame]()
    private var count = 0
    var frames: [CapturedFrame] { lock.withLock { captured } }
    var finishes: Int { lock.withLock { count } }

    func frame(_ frame: CapturedFrame) { lock.withLock { captured.append(frame) } }
    func finish() { lock.withLock { count += 1 } }
}

@Suite("Headless GPU frame sinks", .serialized)
struct GpuFrameSinkTests {
    private func app(_ sink: TestGpuFramePool) -> App<Int> {
        App<Int>(size: Vec2(32, 20), state: 0) { step, _ in
            let color: Color = switch step % 3 {
            case 0: Color(r: 1, g: 0.25, b: 0, a: 1)
            case 1: Color(r: 0, g: 1, b: 0.25, a: 1)
            default: .p3(1, 0, 0)
            }
            return el().sizeFull().bg(color)
        }.poll { step, _, _ in
            step += 1
            return true
        }.gpuFrameSink(sink)
    }

    @Test @MainActor func pooledTargetsHaveOrderedFencesWithoutImposingReadback() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        for format: GpuTextureFormat? in [nil, .rgb10a2Unorm, .rgba16Float] {
            let sink = TestGpuFramePool(format)
            try app(sink).tryRun(arguments: ["--start", "0.1", "--frames", "6", "--fps", "10",
                                               "--scale", "1", "--size", "32x20"])
            #expect(sink.finishes == 1)
            #expect(sink.requests.count == 6)
            #expect(sink.submitted == Array(0..<6))
            #expect(sink.completed == sink.requests)
            #expect(sink.allocated <= 3 && sink.reused >= 3)
            for (i, request) in sink.requests.enumerated() {
                #expect(request.index == i)
                #expect(request.width == 32 && request.height == 20)
                #expect(request.scale == 1 && request.format == (format ?? OFFSCREEN_FORMAT))
                #expect(!request.needsCopySrc && request.requiredUsage == .renderAttachment)
                let transfer: SurfaceTransfer = format == nil ? .srgb : .linear
                #expect(request.color == SurfaceColorInfo(matrix: .bt709, transfer: transfer, gamut: .srgb))
                #expect(abs(request.timeS - Double(i + 1) * 0.1) < 1e-9)
            }
        }
    }

    @Test func nativeFloatingPointCompanionReadsThreeFrames() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let sink = TestGpuFramePool(.rgba16Float)
        let cpu = CompanionFrameSink()
        let args = try ToolingArgs.parseChecked(["--frames", "3", "--fps", "10", "--scale", "1", "--size", "16x12"])
        _ = try HeadlessRunner.run(app(sink).frameSink(cpu), args: args)
        #expect(sink.completed.map(\.index) == [0, 1, 2])
        #expect(sink.requests.allSatisfy { $0.needsCopySrc })
        #expect(cpu.frames.count == 3 && cpu.finishes == 1)
        #expect(cpu.frames.allSatisfy { $0.rgba.count == 16 * 12 * 4 })
    }

    @Test @MainActor func zeroFramesAndInvalidTextureRequests() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let empty = TestGpuFramePool(.rgba16Float)
        try app(empty).tryRun(arguments: ["--frames", "0", "--size", "16x12"])
        #expect(empty.requests.isEmpty && empty.finishes == 0)
        for (sink, expected) in [
            (TestGpuFramePool(.r8Unorm), "unsupported GpuFrameSink texture format"),
            (TestGpuFramePool(), "missing required usage"),
            (TestGpuFramePool(.rgba8Unorm, encode: .pq(1_000)), "rgb10a2Unorm or rgba16Float"),
        ] {
            sink.omitCopy = true
            do {
                try app(sink).onCapturedFrame { _ in }.tryRun(arguments: ["--frames", "1", "--size", "16x12"])
                Issue.record("Accepted \(expected)")
            } catch {
                #expect(String(describing: error).contains(expected))
            }
            #expect(sink.finishes == 0)
        }
    }

    @Test func callbackErrorsAbortWithoutFinishingTheStream() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        for failure in [TestGpuFramePool.Failure.acquire, .beforeSubmit, .complete, .finish] {
            let sink = TestGpuFramePool()
            sink.failure = failure
            let args = try ToolingArgs.parseChecked(["--frames", "4", "--fps", "10", "--scale", "1", "--size", "16x12"])
            #expect(throws: failure) { try HeadlessRunner.run(app(sink), args: args) }
            #expect(sink.finishes == (failure == .finish ? 1 : 0))
        }
    }

    @Test func pooledWindowRebindPreservesTheSinkAndUsesTheSelectedViewport() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let sink = TestGpuFramePool(.rgba16Float)
        sink.read = true
        let red = App<Void>(size: Vec2(16, 8), state: ()) { _, _ in
            el().sizeFull().bg(Color(r: 2, g: 0, b: 0, a: 1))
        }
        let second = App<Int>(size: Vec2(24, 16), state: 1) { _, _ in
            el().sizeFull().bg(Color(r: 0, g: 4, b: 0, a: 1))
        }.onClose { _, _ in
            RuneMultiWindow.openWindow(AppWindowSpec.fromApp("capture", red))
            return true
        }
        let first = red.gpuFrameSink(sink).onClose { _, _ in
            RuneMultiWindow.openWindow(AppWindowSpec.fromApp("capture", second))
            return true
        }
        // The window action redirects input. A replacement under the same
        // --window key is what actually rebinds the capture surface.
        let script = #"[{"t":0.1,"window":"capture","close_request":true},{"t":0.2,"window":"capture","close_request":true}]"#
        let args = try ToolingArgs.parseChecked(["--frames", "3", "--fps", "10", "--scale", "1",
                                                 "--window", "capture", "--script", script])
        let result = try RuneMultiWindow.runHeadless([
            AppWindowSpec.fromApp("main", red).boxed(), AppWindowSpec.fromApp("capture", first).boxed()
        ], args: args)
        #expect(result.frameCount == 3)
        #expect(sink.finishes == 1 && sink.reused == 1)
        #expect(sink.completed.map(\.width) == [16, 24, 16])
        #expect(sink.completed.map(\.height) == [8, 16, 8])
        #expect(sink.completed.map(\.index) == [0, 1, 2])
        #expect(sink.completed.allSatisfy { !$0.needsCopySrc })
        let pixels = sink.pixels.map { CapturePixels.unpackHalf($0, 0) }
        #expect(pixels == [SIMD4(2, 0, 0, 1), SIMD4(0, 4, 0, 1), SIMD4(2, 0, 0, 1)])
    }

    @Test func shutterUploadsOneResolvedSamplePerTexture() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let sink = TestGpuFramePool(.rgba16Float)
        sink.read = true
        let bar = App<Float>(size: Vec2(32, 8), state: -1) { x, _ in
            el().sizeFull().bg(.black).child(el().key("bar").absolute(x: x, y: 0).size(1, 8).bg(.white))
        }.poll { x, now, _ in
            let next = Float((now * 240).rounded(.down))
            guard x != next else { return false }
            x = next
            return true
        }.gpuFrameSink(sink)
        let args = try ToolingArgs.parseChecked(["--frames", "2", "--fps", "30", "--scale", "1", "--shutter", "8:360"])
        _ = try HeadlessRunner.run(bar, args: args)
        #expect(sink.completed.map(\.index) == [0, 1])
        #expect(sink.requests.allSatisfy { $0.requiredUsage == [.renderAttachment, .copyDst] })
        for (index, bytes) in sink.pixels.enumerated() {
            for x in 0..<32 {
                let px = CapturePixels.unpackHalf(bytes, (4 * 32 + x) * 8)
                #expect(abs(px.x - (x / 8 == index ? 0.125 : 0)) < 0.01 && px.w == 1)
            }
        }
    }

    @Test func inputOverlayIsDrawnOnceIntoTheLentTarget() throws {
        guard (try? OffscreenGPURenderer()) != nil else { return }
        let sink = TestGpuFramePool()
        sink.read = true
        let app = App<Void>(size: Vec2(160, 70), state: ()) { _, _ in el().sizeFull().bg(.black).key("root") }
        let script = #"[{"type":"key","name":"Escape","t":0}]"#
        let args = try ToolingArgs.parseChecked(["--frames", "1", "--scale", "1", "--keys", "top-left",
                                                 "--script", script, "--keys-theme", "light"])
        let output = try HeadlessRunner.run(app.gpuFrameSink(sink), args: args)
        let first = try #require(sink.pixels.first)
        #expect(first == output.finalFrame.rgba)
        #expect(output.finalFrame.pixel(x: 29, y: 40).x > 150)
        #expect(!String(decoding: output.treeJSON, as: UTF8.self).contains("cap-0"))
        #expect(sink.requests.first?.requiredUsage == .renderAttachment)
    }
}
