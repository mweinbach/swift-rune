import Foundation
#if canImport(Metal)
import Metal
#elseif canImport(CRuneOffscreenGL)
import CRuneGL
#endif

typealias SubtreeReadback = Result<Pixels, SubtreeCaptureError>

extension Runtime {
    func prepareSubtreeCaptureBounded(_ key: String, maxDimension: Int) -> Result<RenderFrame, SubtreeCaptureError> {
        prepareSubtreeCapture(key).flatMap { frame in
            let limit = max(1, maxDimension)
            guard frame.width <= limit && frame.height <= limit else {
                return .failure(SubtreeCaptureError(
                    "element \"\(key)\" (\(frame.width)x\(frame.height)) exceeds GPU max texture size \(limit)"))
            }
            return .success(frame)
        }
    }

    /// Resolve failures separately so a missing or oversized node does not
    /// prevent the other requests in the transaction from being rendered.
    func preparePendingSubtreeCaptures(maxDimension: Int) -> (prepared: [(UInt64, RenderFrame)], resolved: Bool) {
        let requests: [(UInt64, String)] = CaptureRegistry.withHost(runtimeId, create: false) { host in
            defer { host.pendingSubtrees.removeAll() }
            return host.pendingSubtrees
        } ?? []
        var captures: [(UInt64, RenderFrame)] = []
        captures.reserveCapacity(requests.count)
        for (id, key) in requests {
            switch prepareSubtreeCaptureBounded(key, maxDimension: maxDimension) {
            case .success(let frame): captures.append((id, frame))
            case .failure(let error): resolveSubtreeCapture(id, .failure(error))
            }
        }
        return (captures, captures.count != requests.count)
    }

    @discardableResult
    func resolveSubtreeCapture(_ id: UInt64, _ result: SubtreeReadback) -> Bool {
        CaptureRegistry.withHost(runtimeId, create: false) { host in
            guard let callback = host.takeSubtreeCallback(id) else { return false }
            host.ready.append(.subtree(callback, result))
            return true
        } ?? false
    }

    /// Also settle submitted requests on teardown. Their eventual GPU
    /// completions see a retired ID and cannot invoke a callback twice.
    func cancelAllSubtreeCaptures(_ reason: String) {
        _ = CaptureRegistry.withHost(runtimeId, create: false) { host in
            host.pendingSubtrees.removeAll()
            for (_, callback) in host.subtreeCallbacks {
                host.ready.append(.subtree(callback, .failure(SubtreeCaptureError(reason))))
            }
            host.subtreeCallbacks.removeAll()
        }
    }
}

#if canImport(Metal) || canImport(CRuneOffscreenGL)
private final class SubtreeAnswer<State>: @unchecked Sendable {
    weak var runtime: Runtime<State>?
    let id: UInt64

    init(runtime: Runtime<State>, id: UInt64) {
        self.runtime = runtime
        self.id = id
    }

    func resolve(_ pixels: SubtreeReadback) {
        guard let runtime, runtime.resolveSubtreeCapture(id, pixels) else { return }
        runtime.waker.wake()
    }
}
#endif

extension OffscreenGPURenderer {
    /// Draw one mounted subtree into a transparent target on this device.
    /// An independent set of attachments keeps the window's damage history
    /// and the caller's cached layers valid.
    public func captureSubtreePixels<State>(
        _ runtime: Runtime<State>, key: String
    ) -> Result<Pixels, SubtreeCaptureError> {
        #if canImport(Metal)
        return metal.captureSubtreePixels(runtime, key: key)
        #elseif canImport(CRuneOffscreenGL)
        do { try context.makeCurrent() }
        catch { return .failure(SubtreeCaptureError("GPU readback failed: \(error)")) }
        return gl.captureSubtreePixels(runtime, key: key)
        #else
        return .failure(SubtreeCaptureError("GPU subtree capture is unavailable"))
        #endif
    }
}


#if canImport(Metal)
/// Holds the private Metal attachments through command completion. No
/// mutable renderer state is touched on the driver's callback thread.
private final class MetalSubtreeReadback: @unchecked Sendable {
    let renderer: MetalRenderer
    let batch: MetalFrameCaptureBatch
    let tracker: GpuDeviceTracker

    init(_ renderer: MetalRenderer, batch: MetalFrameCaptureBatch, tracker: GpuDeviceTracker) {
        self.renderer = renderer
        self.batch = batch
        self.tracker = tracker
    }

    func pixels(_ buffer: MTLCommandBuffer) -> SubtreeReadback {
        if tracker.isLost { return .failure(.init("GPU device lost")) }
        guard buffer.status == .completed, let answer = batch.decode().first else {
            let detail = buffer.error.map { String(describing: $0) } ?? "command buffer did not complete"
            return .failure(.init("GPU readback failed: \(detail)"))
        }
        return answer.1.map { Pixels.fromRGBA(width: $0.width, height: $0.height, rgba: $0.rgba) }
            .mapError { SubtreeCaptureError("GPU readback failed: \($0)") }
    }
}

extension MetalRenderer {
    private func encodeSubtreeCapture(
        _ frame: RenderFrame, using child: MetalRenderer
    ) throws -> (MTLCommandBuffer, MetalSubtreeReadback) {
        guard !renderEngine.gpuLoss.isLost else { throw SubtreeCaptureError("GPU device lost") }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: frame.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb,
            width: frame.width, height: frame.height, mipmapped: false
        )
        desc.storageMode = .private
        desc.usage = [.renderTarget, .shaderRead]
        guard let target = device.makeTexture(descriptor: desc),
              let commands = commandQueue.makeCommandBuffer() else {
            throw SubtreeCaptureError("GPU subtree capture allocation failed")
        }
        try MetalTextureLimits.validate(frame, viewport: nil, on: device)
        try child.withSyncElementShaders {
            try child.encodeUI(frame: frame, into: target, commandBuffer: commands).get()
        }
        var failure: CaptureError?
        guard let batch = MetalFrameCaptureBatch.encode(
            commandBuffer: commands, texture: target, scale: 1,
            requests: [PendingFrameCapture(id: 0, rect: nil)], emit: { _, result in
                if case .failure(let error) = result { failure = error }
            }
        ) else { throw SubtreeCaptureError("GPU readback failed: \(failure?.description ?? "unknown error")") }
        let tracker = renderEngine.gpuLoss
        tracker.attach(to: commands)
        return (commands, MetalSubtreeReadback(child, batch: batch, tracker: tracker))
    }

    /// Isolated subtree readback for callers already holding a Metal renderer.
    public func captureSubtreePixels<State>(
        _ runtime: Runtime<State>, key: String
    ) -> Result<Pixels, SubtreeCaptureError> {
        let limit = Int(clamping: GpuDeviceLimits.metalTextureDimension(device))
        return runtime.prepareSubtreeCaptureBounded(key, maxDimension: limit).flatMap { frame in
            do {
                let (commands, result) = try encodeSubtreeCapture(frame, using: MetalRenderer(device: device))
                commands.commit()
                commands.waitUntilCompleted()
                return result.pixels(commands)
            } catch {
                return .failure(SubtreeCaptureError(String(describing: error)))
            }
        }
    }

    func submitSubtreeCaptures<State>(_ runtime: Runtime<State>, wait: Bool) {
        guard runtime.hasPendingSubtreeCaptures else { return }
        guard !renderEngine.gpuLoss.isLost else { runtime.cancelAllSubtreeCaptures("GPU device lost"); return }
        let limit = Int(clamping: GpuDeviceLimits.metalTextureDimension(device))
        let work = runtime.preparePendingSubtreeCaptures(maxDimension: limit)
        if work.resolved { runtime.waker.wake() }
        guard !work.prepared.isEmpty else { return }
        let renderer = Result { try MetalRenderer(device: device) }
        for (id, frame) in work.prepared {
            let reply = SubtreeAnswer(runtime: runtime, id: id)
            do {
                let (commands, result) = try encodeSubtreeCapture(frame, using: renderer.get())
                if wait {
                    commands.commit()
                    commands.waitUntilCompleted()
                    reply.resolve(result.pixels(commands))
                } else {
                    commands.addCompletedHandler { reply.resolve(result.pixels($0)) }
                    commands.commit()
                }
            } catch {
                reply.resolve(.failure(SubtreeCaptureError(String(describing: error))))
            }
        }
    }
}
#endif
