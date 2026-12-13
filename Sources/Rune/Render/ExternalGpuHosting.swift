import Foundation
#if canImport(Metal)
import Metal
#endif

// MARK: - Host wiring for `App.withGpu` (`e698c68d8`) and live GPU frame capture (`a06ef8f49`, `ed5a47449`)

#if canImport(Metal)
/// The app-owned GPU a headless run (`--snap`, `--tree`, `--script`, `--desktop`) renders on,
/// scoped to `HeadlessRunner.run(_ app:)` (`WindowPool::take_initial_gpu`, `e698c68d8`).
enum HeadlessExternalGpu {
    @TaskLocal static var current: ExternalGpu?
}

extension MetalRenderer {
    /// The renderer a native window opens with: the app-owned `ExternalGpu` when `App.withGpu` set
    /// one (skipping prewarmed-device takeover, `host/create/gpu.rs` `initial_gpu`), else the
    /// prewarmed device or a new one on `preferredDevice`.
    static func forWindow(externalGpu: ExternalGpu?, preferredDevice: @autoclosure () -> MTLDevice?) throws -> MetalRenderer {
        let renderer: MetalRenderer
        if let gpu = externalGpu {
            if gpu.isLost {
                throw ExternalGpuError("the provided GPU device was lost before the window opened")
            }
            renderer = try MetalRenderer(gpu: gpu)
        } else {
            renderer = try adoptPrewarmedOrCreate(for: preferredDevice())
        }
        #if os(macOS)
        renderer.renderEngine.outlineText.asyncSubpixel = true
        #endif
        return renderer
    }
}

/// A live macOS host's side of `Tx.captureFrame*` / `Tx.captureSubtree` (`window/host` +
/// `frame/capture.rs::CaptureClient`): it answers frame captures from the presented drawable
/// instead of the CPU painter, and cancels them on close or device loss.
enum FrameCaptureHosting {
    /// Marks `runtime` as hosted once, so `renderFrame(at:)` leaves its frame captures for the
    /// presented texture. Returns `true` (the runtime is hosted after the call).
    @discardableResult
    static func host<State>(_ runtime: Runtime<State>) -> Bool {
        let hosted = CaptureRegistry.withHost(runtime.runtimeId, create: false) { $0.hosted } ?? false
        if !hosted { runtime.setCaptureHosted(true) }
        return true
    }

    /// Answers every pending and in-flight capture of a closing window (`close.rs`
    /// `frame_capture_cancel(WindowClosed)`), or of a lost device (`gpu_loss.rs`, `.deviceLost`),
    /// and releases the runtime's hosted queue.
    static func cancel<State>(_ runtime: Runtime<State>, _ error: CaptureError) {
        runtime.cancelFrameCaptures(error)
        runtime.cancelAllSubtreeCaptures(error == .deviceLost ? "GPU device lost" : "window closed")
        runtime.setCaptureHosted(false)
    }

    /// Answers a finished readback (`GpuCaptureBatch::decode_mapped` / `fail`).
    static func completionAnswers(
        _ batch: MetalFrameCaptureBatch, completed: Bool, deviceLost: Bool, error: String?
    ) -> [(UInt64, Result<CapturedData, CaptureError>)] {
        if completed { return batch.decodeData() }
        let reason: CaptureError = deviceLost ? .deviceLost : .failed(error ?? "the capture command buffer failed")
        return batch.ids.map { ($0, .failure(reason)) }
    }
}

private final class CaptureAnswerSink<State>: @unchecked Sendable {
    weak var runtime: Runtime<State>?
    init(_ runtime: Runtime<State>) { self.runtime = runtime }

    func answer(_ answers: [(UInt64, Result<CapturedData, CaptureError>)]) {
        guard let runtime, !answers.isEmpty else { return }
        for (id, result) in answers { runtime.answerCapturedData(id: id, result: result) }
        runtime.waker.wake()
    }
}

extension MetalRenderer {
    /// Takes `runtime`'s pending frame captures for a frame drawn into `texture` (`take_frame_captures`).
    /// On a lost device they are answered `.deviceLost` instead.
    func takeHostedFrameCaptures<State>(_ runtime: Runtime<State>) -> [PendingFrameCapture] {
        guard runtime.hasPendingFrameCaptures else { return [] }
        if renderEngine.gpuLoss.isLost {
            runtime.cancelFrameCaptures(.deviceLost)
            return []
        }
        return runtime.takeFrameCaptures()
    }

    /// Encodes one readback of `texture` for `requests` after the frame's draw in `commandBuffer`
    /// (`encode_gpu_captures`) and answers them once the buffer completes, hopping through
    /// `deliver` (the main queue for a window host). Call before committing `commandBuffer`.
    func encodeHostedFrameCaptures<State>(
        _ requests: [PendingFrameCapture], runtime: Runtime<State>, texture: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        deliver: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { work in DispatchQueue.main.async(execute: work) }
    ) {
        guard !requests.isEmpty else { return }
        let sink = CaptureAnswerSink(runtime)
        var immediate: [(UInt64, Result<CapturedData, CaptureError>)] = []
        let batch = MetalFrameCaptureBatch.encodeData(
            commandBuffer: commandBuffer, texture: texture, scale: max(runtime.pixelScale, 0.5),
            srgbBlend: runtime.srgbBlend, requests: requests, emit: { immediate.append(($0, $1)) }
        )
        sink.answer(immediate)
        guard let batch else { return }
        let tracker = renderEngine.gpuLoss
        commandBuffer.addCompletedHandler { buffer in
            let answers = FrameCaptureHosting.completionAnswers(
                batch, completed: buffer.status == .completed, deviceLost: tracker.isLost,
                error: buffer.error.map { "\($0)" })
            deliver { sink.answer(answers) }
        }
    }

    /// Answers `requests` with `error` when their frame could not be drawn.
    func failHostedFrameCaptures<State>(_ requests: [PendingFrameCapture], runtime: Runtime<State>, _ error: CaptureError) {
        guard !requests.isEmpty else { return }
        CaptureAnswerSink(runtime).answer(requests.map { ($0.id, .failure(error)) })
    }
}
#endif
