#if canImport(CRuneOffscreenGL) && canImport(CRuneGL)
import CRuneGL
import Foundation

/// Uses the window's GL context and a private set of renderer attachments.
/// A readback owns only a PBO and a fence after the copy has been encoded.
/// The queue is polled on the context thread, including after an app wake.
final class GLSubtreeReadbackQueue {
    private struct Ticket {
        let buffer: OpaquePointer
        let fence: UnsafeMutableRawPointer
        let width: Int
        let height: Int
        let resolve: (SubtreeReadback) -> Void
    }

    private var pending: [Ticket] = []
    private var renderer: PortableGLRenderer?
    private var pass: OpaquePointer?
    var isEmpty: Bool { pending.isEmpty }

    private static func message(_ bytes: [CChar]) -> SubtreeCaptureError {
        let utf8 = bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return SubtreeCaptureError("GPU readback failed: " + String(decoding: utf8, as: UTF8.self))
    }

    private func activate(_ source: PortableGLRenderer) throws -> (PortableGLRenderer, OpaquePointer) {
        if let renderer, let pass { return (renderer, pass) }
        var error = [CChar](repeating: 0, count: 512)
        guard let pass = rune_gl_pass_open(source.resolver, &error, 512) else { throw Self.message(error) }
        do {
            let child = try source.newSubtreeRenderer()
            renderer = child
            self.pass = pass
            return (child, pass)
        } catch {
            rune_gl_pass_close(pass)
            throw error
        }
    }

    func submit(_ frame: RenderFrame, on source: PortableGLRenderer,
                resolve: @escaping (SubtreeReadback) -> Void) {
        do { try copy(frame, on: source, resolve: resolve) }
        catch let error as SubtreeCaptureError { resolve(.failure(error)) }
        catch { resolve(.failure(SubtreeCaptureError("GPU readback failed: \(error)"))) }
    }

    private func copy(_ frame: RenderFrame, on source: PortableGLRenderer,
                      resolve: @escaping (SubtreeReadback) -> Void) throws {
        guard frame.width > 0, frame.height > 0 else { throw SubtreeCaptureError("subtree capture has zero size") }
        let limit = Int(clamping: source.gpuLimits.maxTextureDimension2D)
        guard frame.width <= limit, frame.height <= limit,
              frame.width <= Int(MAX_SUBTREE_CAPTURE_DIM), frame.height <= Int(MAX_SUBTREE_CAPTURE_DIM),
              UInt64(frame.width) * UInt64(frame.height) * 4 <= MAX_SUBTREE_CAPTURE_BYTES else {
            throw SubtreeCaptureError("subtree capture (\(frame.width)x\(frame.height)) exceeds GPU max texture size \(limit)")
        }
        guard !source.gpuTracker.isLost, let parent = source.handle else { throw SubtreeCaptureError("GPU device lost") }
        let previous = rune_gl_draw_framebuffer(parent)
        defer { rune_gl_bind_draw_framebuffer(parent, previous) }
        let (child, pass) = try activate(source)
        // Inherit each submission's working precision even when the queue
        // reuses its child. An SDR intermediate in a high-precision parent
        // rounds faint, premultiplied coverage before the display pass.
        if child.layerPrecision != source.layerPrecision {
            child.setLayerPrecision(source.layerPrecision)
        }
        guard let handle = child.handle else { throw SubtreeCaptureError("GPU device lost") }
        var error = [CChar](repeating: 0, count: 512)
        let w = Int32(frame.width), h = Int32(frame.height)
        var target = RuneGLPassTarget()
        guard rune_gl_pass_target(pass, RuneGLPassRGBA8, w, h, 0, &target, &error, 512) != 0 else {
            throw Self.message(error)
        }
        defer { rune_gl_pass_delete_target(pass, &target) }
        rune_gl_pass_bind_target(pass, target)
        // Draw through the desktop display pass into an RGBA8 attachment.
        // That pass converts both blend spaces to straight sRGB. The raw
        // texture-copy mode would instead leave linear premultiplied values.
        try child.withSyncElementShaders { try child.draw(frame) }
        guard let buffer = rune_gl_readback_open(pass, w, h, RuneGLPassRGBA8, &error, 512) else {
            throw Self.message(error)
        }
        guard rune_gl_readback_copy(pass, buffer, target, &error, 512) != 0 else {
            rune_gl_readback_close(pass, buffer)
            throw Self.message(error)
        }
        guard let fence = rune_gl_submit_fence(handle) else {
            rune_gl_readback_close(pass, buffer)
            throw SubtreeCaptureError("GPU readback fence allocation failed")
        }
        pending.append(Ticket(buffer: buffer, fence: fence, width: frame.width, height: frame.height, resolve: resolve))
    }

    private func read(_ request: Ticket, pass: OpaquePointer) -> SubtreeReadback {
        let width = request.width, height = request.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var error = [CChar](repeating: 0, count: 512)
        let copied = rgba.withUnsafeMutableBytes { raw in
            rune_gl_readback_take(pass, request.buffer, raw.baseAddress, raw.count, &error, 512)
        }
        guard copied != 0 else { return .failure(Self.message(error)) }
        return .success(Pixels.fromRGBA(width: UInt32(width), height: UInt32(height), rgba: rgba))
    }

    @discardableResult
    func poll(lost: Bool, wait: Bool = false) -> Bool {
        guard !isEmpty else { return false }
        guard !lost, let handle = renderer?.handle, let pass else {
            close(current: false, reason: "GPU device lost")
            return false
        }
        // A single GL command stream completes fences in submission order.
        var ready = 0
        for request in pending {
            let status = rune_gl_surface_wait(handle, request.fence, wait ? 1 : 0)
            if status == 0 && !wait { break }
            let pixels: SubtreeReadback = status == 1 ? read(request, pass: pass)
                : .failure(SubtreeCaptureError("GPU readback failed"))
            rune_gl_surface_fence_free(handle, request.fence)
            rune_gl_readback_close(pass, request.buffer)
            ready += 1
            request.resolve(pixels)
        }
        if ready > 0 { pending.removeFirst(ready) }
        return !isEmpty
    }

    func close(current: Bool, reason: String) {
        let requests = pending
        pending = []
        for request in requests {
            if current, let handle = renderer?.handle { rune_gl_surface_fence_free(handle, request.fence) }
            rune_gl_readback_close(current ? pass : nil, request.buffer)
        }
        if current { renderer?.close() } else { renderer?.abandon() }
        if let pass {
            if current { rune_gl_pass_close(pass) } else { rune_gl_pass_abandon(pass) }
        }
        renderer = nil
        pass = nil
        for request in requests { request.resolve(.failure(SubtreeCaptureError(reason))) }
    }
}

extension PortableGLRenderer {
    func captureSubtreePixels<State>(_ runtime: Runtime<State>, key: String) -> SubtreeReadback {
        let maxDimension = Int(clamping: gpuLimits.maxTextureDimension2D)
        return runtime.prepareSubtreeCaptureBounded(key, maxDimension: maxDimension).flatMap { frame in
            var answer: SubtreeReadback = .failure(SubtreeCaptureError("GPU readback did not finish"))
            let queue = GLSubtreeReadbackQueue()
            defer { queue.close(current: !gpuTracker.isLost, reason: "GPU device lost") }
            queue.submit(frame, on: self) { answer = $0 }
            queue.poll(lost: gpuTracker.isLost, wait: true)
            return answer
        }
    }

    var hasSubtreeReadbacks: Bool { subtreeReadbacks?.isEmpty == false }

    func submitSubtreeCaptures<State>(_ runtime: Runtime<State>, wait: Bool) {
        guard runtime.hasPendingSubtreeCaptures else { return }
        guard !gpuTracker.isLost else { runtime.cancelAllSubtreeCaptures("GPU device lost"); return }
        let work = runtime.preparePendingSubtreeCaptures(maxDimension: Int(clamping: gpuLimits.maxTextureDimension2D))
        if work.resolved { runtime.waker.wake() }
        guard !work.prepared.isEmpty else { return }
        let queue = subtreeReadbacks ?? GLSubtreeReadbackQueue()
        subtreeReadbacks = queue
        for (id, frame) in work.prepared {
            queue.submit(frame, on: self) { [weak runtime] result in
                guard let runtime, runtime.resolveSubtreeCapture(id, result) else { return }
                runtime.waker.wake()
            }
        }
        pollSubtreeReadbacks(wait: wait)
    }

    @discardableResult
    func pollSubtreeReadbacks(wait: Bool = false) -> Bool {
        guard let queue = subtreeReadbacks else { return false }
        if queue.poll(lost: gpuTracker.isLost, wait: wait) { return true }
        queue.close(current: !gpuTracker.isLost, reason: "GPU device lost")
        subtreeReadbacks = nil
        return false
    }

    func finishSubtreeReadbacks(current: Bool, reason: String) {
        subtreeReadbacks?.close(current: current, reason: reason)
        subtreeReadbacks = nil
    }
}
#endif
