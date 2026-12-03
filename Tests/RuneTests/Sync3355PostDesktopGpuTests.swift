import Foundation
import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif

/// macOS host wiring for upstream `e698c68d8` (`App::with_gpu`), `a06ef8f49` / `ed5a47449`
/// (live-host `Tx::capture_frame` / subtree capture) and `73a372dd6` (compositor partial frames).
@Suite(.serialized)
struct Sync3355PostDesktopGpuTests {
    #if canImport(Metal)
    private func externalGpu() throws -> ExternalGpu? {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        return try ExternalGpu.tryFrom(device: device, commandQueue: queue).get()
    }

    // MARK: - App.withGpu (`e698c68d8`)

    @Test("A window renderer adopts the app-owned device, queue and key instead of the prewarmed one")
    func windowRendererAdoptsExternalGpu() throws {
        guard let gpu = try externalGpu() else { return }
        let renderer = try MetalRenderer.forWindow(externalGpu: gpu, preferredDevice: nil)
        #expect(renderer.device.registryID == gpu.device.registryID)
        #expect(renderer.commandQueue === gpu.commandQueue)
        #expect(renderer.deviceKey == gpu.key)
        #expect(renderer.gpuTracker === gpu.tracker)
        #expect(renderer.gpuHandle()?.key == gpu.key, "a compositor sees the app's own device")

        let fresh = try MetalRenderer.forWindow(externalGpu: nil, preferredDevice: gpu.device)
        #expect(fresh.deviceKey != gpu.key, "without withGpu the window opens its own device")
    }

    @Test("withGpu is carried by App, AppWindowSpec(app:) and AppWindowSpec.withGpu")
    func withGpuCarriedToWindowSpecs() throws {
        guard let gpu = try externalGpu() else { return }
        let app = App(title: "gpu", size: Vec2(40, 40), state: 0) { _, _ in el() }
        #expect(app.externalGpuValue == nil)
        let withGpu = app.withGpu(gpu)
        #expect(withGpu.externalGpuValue === gpu)
        #expect(AppWindowSpec(app: withGpu).externalGpu === gpu)
        let spec = AppWindowSpec(app: app)
        #expect(spec.externalGpu == nil)
        let respec = spec.withGpu(gpu)
        #expect(respec.externalGpu === gpu)
        #if os(macOS)
        #expect(respec.desktopBuilder?.externalGpuValue === gpu)
        #endif
    }

    @Test("Headless runs of an App.withGpu app render on its device; --cpu still picks the CPU")
    func headlessSelectsExternalGpu() throws {
        guard let gpu = try externalGpu() else { return }
        #expect(HeadlessExternalGpu.current == nil)
        let selected = try HeadlessExternalGpu.$current.withValue(gpu) {
            try OffscreenGPURenderer.selected(for: ToolingArgs())
        }
        let renderer = try #require(selected)
        #expect(renderer.deviceKey == gpu.key)
        #expect(renderer.metal.commandQueue === gpu.commandQueue)

        var cpu = ToolingArgs()
        cpu.forceCPU = true
        let none = try HeadlessExternalGpu.$current.withValue(gpu) { try OffscreenGPURenderer.selected(for: cpu) }
        #expect(none == nil)
    }

    // MARK: - Live-host frame capture (`a06ef8f49`, `ed5a47449`)

    struct CaptureState {
        var results: [Result<FramePixels, CaptureError>] = []
        var subtrees: [Result<Pixels, SubtreeCaptureError>] = []
    }

    private func captureRuntime() -> Runtime<CaptureState> {
        Runtime(state: CaptureState(), viewport: Vec2(8, 4), pixelScale: 1) { _, _ in
            el().wFull().hFull().bg(Color(r: 1, g: 0, b: 0, a: 1)).child(el().key("card").size(4, 4).bg(Color(r: 0, g: 0, b: 1, a: 1)))
        }
    }

    @Test("A hosted runtime leaves frame captures for the drawn texture, which answers them after the buffer completes")
    func hostedCaptureReadsBackTheDrawnTexture() throws {
        guard let gpu = try externalGpu() else { return }
        let renderer = try MetalRenderer(gpu: gpu)
        let rt = captureRuntime()
        defer { rt.setCaptureHosted(false) }
        #expect(FrameCaptureHosting.host(rt))
        rt.renderFrame(at: 0)

        rt.update { _, tx in
            tx.captureFrame { (s: inout CaptureState, r, _) in s.results.append(r) }
            tx.captureFrameRect(x: 100, y: 0, width: 4, height: 4) { (s: inout CaptureState, r, _) in s.results.append(r) }
        }
        let frame = renderer.frame(rt, at: 1.0 / 60.0)
        #expect(rt.hasPendingFrameCaptures, "hosted captures are not answered on the CPU")

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 8, height: 4, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        let texture = try #require(gpu.device.makeTexture(descriptor: desc))
        let buffer = try #require(renderer.commandQueue.makeCommandBuffer())
        let captures = renderer.takeHostedFrameCaptures(rt)
        #expect(captures.count == 2)
        #expect(!rt.hasPendingFrameCaptures)
        if case let .failure(error) = renderer.encodeUI(frame: frame, into: texture, commandBuffer: buffer) { throw error }
        let delivered = DispatchSemaphore(value: 0)
        renderer.encodeHostedFrameCaptures(captures, runtime: rt, texture: texture, commandBuffer: buffer) { work in
            work()
            delivered.signal()
        }
        buffer.commit()
        #expect(delivered.wait(timeout: .now() + 10) == .success)

        rt.renderFrame(at: 2.0 / 60.0)
        #expect(rt.state.results.count == 2)
        let emptyRect = rt.state.results.contains { if case .failure(.emptyRect) = $0 { true } else { false } }
        #expect(emptyRect, "an out-of-frame rect is answered immediately")
        let pixels = try #require(rt.state.results.compactMap { try? $0.get() }.first)
        #expect(pixels.width == 8 && pixels.height == 4)
        let right = (1 * 8 + 6) * 4
        #expect(pixels.rgba[right] > 240 && pixels.rgba[right + 2] < 15, "right half red")
        let left = (1 * 8 + 1) * 4
        #expect(pixels.rgba[left + 2] > 240 && pixels.rgba[left] < 15, "keyed card blue")
    }

    @Test("Closing a window answers pending frame and subtree captures and releases the hosted queue")
    func closeCancelsHostedCaptures() {
        let rt = captureRuntime()
        FrameCaptureHosting.host(rt)
        rt.renderFrame(at: 0)
        rt.update { _, tx in
            tx.captureFrame { (s: inout CaptureState, r, _) in s.results.append(r) }
        }
        rt.renderFrame(at: 1.0 / 60.0)
        #expect(rt.hasPendingFrameCaptures)

        FrameCaptureHosting.cancel(rt, .windowClosed)
        #expect(!rt.hasPendingFrameCaptures)
        #expect(rt.state.results.count == 1)
        if case .failure(let e) = rt.state.results.first { #expect(e == .windowClosed) } else { Issue.record("expected windowClosed") }
        let hosted = CaptureRegistry.withHost(rt.runtimeId, create: false) { $0.hosted } ?? false
        #expect(!hosted, "the closed window's queue is released")

        // Released: the next capture is answered on the CPU again (headless fallback).
        rt.update { _, tx in tx.captureFrame { (s: inout CaptureState, r, _) in s.results.append(r) } }
        rt.renderFrame(at: 2.0 / 60.0)
        rt.renderFrame(at: 3.0 / 60.0)
        #expect(rt.state.results.count == 2)
        #expect((try? rt.state.results[1].get()) != nil)
    }

    @Test("A failed readback answers every request deviceLost or failed")
    func completionAnswersMapFailures() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2, height: 2, mipmapped: false)
        desc.usage = [.shaderRead, .renderTarget]
        let tex = try #require(device.makeTexture(descriptor: desc))
        let cb = try #require(queue.makeCommandBuffer())
        let batch = try #require(MetalFrameCaptureBatch.encode(
            commandBuffer: cb, texture: tex, scale: 1,
            requests: [PendingFrameCapture(id: 7, rect: nil), PendingFrameCapture(id: 8, rect: SIMD4(0, 0, 1, 1))]) { _, _ in })
        cb.commit()
        cb.waitUntilCompleted()
        let lost = FrameCaptureHosting.completionAnswers(batch, completed: false, deviceLost: true, error: nil)
        #expect(lost.map(\.0) == [7, 8])
        #expect(lost.allSatisfy { if case .failure(.deviceLost) = $0.1 { true } else { false } })
        let failed = FrameCaptureHosting.completionAnswers(batch, completed: false, deviceLost: false, error: "boom")
        #expect(failed.allSatisfy { if case .failure(.failed("boom")) = $0.1 { true } else { false } })
        let ok = FrameCaptureHosting.completionAnswers(batch, completed: true, deviceLost: false, error: nil)
        #expect(ok.allSatisfy { (try? $0.1.get()) != nil })
    }
    #endif
}
