import RuneRef
import Foundation

// MARK: - Per-runtime capture queues (`frame/capture.rs::CaptureQueue`, `runtime/subtree_capture.rs`)

/// Pending `Tx.captureFrame*` / `Tx.captureSubtree` requests, keyed by the requesting runtime's
/// identifier (`RuntimeIdScope.current` while a handler, `update`, or poll runs), plus finished
/// answers waiting to run their callbacks on the runtime's next frame.
internal enum CaptureRegistry {
    typealias FrameCallback = (_ stateBox: inout Any, _ result: Result<CapturedData, CaptureError>, _ tx: inout Tx) -> Bool
    typealias RawFrameCallback = @Sendable (Result<FramePixels, CaptureError>) -> Void
    typealias SubtreeCallback = (_ stateBox: inout Any, _ result: Result<Pixels, SubtreeCaptureError>, _ tx: inout Tx) -> Bool

    enum Request {
        case frame(rect: SIMD4<Float>?, kind: CaptureKind, invoke: FrameCallback)
        case subtree(key: String, invoke: SubtreeCallback)
    }

    /// A transaction may be copied while it is assembled. Latching either
    /// copy consumes the callback and releases its captured state.
    final class Slot {
        private var request: Request?
        init(_ request: Request) { self.request = request }

        func latch(in id: UInt64) {
            guard let request else { return }
            self.request = nil
            CaptureRegistry.latch(request, runtimeId: id)
        }
    }

    enum Answer {
        case frame(FrameCallback, Result<CapturedData, CaptureError>)
        case subtree(SubtreeCallback, Result<Pixels, SubtreeCaptureError>)
    }

    /// One runtime's queues (`HostState::frame_captures` + `subtree_captures`).
    struct Cancellations {
        var frames: [Answer] = []
        var observers: [UInt64: RawFrameCallback] = [:]
    }

    final class Host {
        /// A live host answers frame captures from its presented texture.
        var hosted = false
        var cancelling = false
        var pendingFrames: [PendingFrameCapture] = []
        var frameCallbacks: [(UInt64, FrameCallback)] = []
        var rawFrames: [UInt64: RawFrameCallback] = [:]
        var pendingSubtrees: [(UInt64, String)] = []
        var subtreeCallbacks: [(UInt64, SubtreeCallback)] = []
        var ready: [Answer] = []

        var isIdle: Bool {
            !hosted && !cancelling && pendingFrames.isEmpty && frameCallbacks.isEmpty && rawFrames.isEmpty && pendingSubtrees.isEmpty
                && subtreeCallbacks.isEmpty && ready.isEmpty
        }

        func takeCancellations(_ error: CaptureError) -> Cancellations {
            pendingFrames.removeAll()
            var batch = Cancellations()
            swap(&batch.observers, &rawFrames)
            if !ready.isEmpty {
                var keep: [Answer] = []
                for answer in ready {
                    switch answer {
                    case .frame: batch.frames.append(answer)
                    case .subtree: keep.append(answer)
                    }
                }
                ready = keep
            }
            for (_, callback) in frameCallbacks {
                batch.frames.append(.frame(callback, .failure(error)))
            }
            frameCallbacks.removeAll()
            return batch
        }

        func takeFrameCallback(_ id: UInt64) -> FrameCallback? {
            guard let i = frameCallbacks.firstIndex(where: { $0.0 == id }) else { return nil }
            return frameCallbacks.remove(at: i).1
        }

        func takeSubtreeCallback(_ id: UInt64) -> SubtreeCallback? {
            guard let i = subtreeCallbacks.firstIndex(where: { $0.0 == id }) else { return nil }
            return subtreeCallbacks.remove(at: i).1
        }
    }

    private static let lock = NSRecursiveLock()
    nonisolated(unsafe) private static var hosts: [UInt64: Host] = [:]

    static func withHost<R>(_ runtimeId: UInt64, create: Bool = true, _ body: (Host) -> R) -> R? {
        lock.lock()
        defer { lock.unlock() }
        let host: Host
        if let existing = hosts[runtimeId] {
            host = existing
        } else {
            guard create else { return nil }
            host = Host()
            hosts[runtimeId] = host
        }
        let result = body(host)
        if host.isIdle { hosts[runtimeId] = nil }
        return result
    }

    /// Registers one request for the runtime whose turn is running. Without one (a `Tx` built
    /// outside any runtime turn) the request is kept on the transaction under
    /// `runtimeActions["rune.captures"]` for a host to latch.
    static func enqueue(_ request: Request, into tx: inout Tx) {
        let slot = Slot(request)
        if let id = RuntimeIdScope.current { slot.latch(in: id) }
        var list = (tx.runtimeActions[orphanKey] as? [Slot]) ?? []
        list.append(slot)
        tx.runtimeActions[orphanKey] = list
    }

    static let orphanKey = "rune.captures"

    static func latch(_ request: Request, runtimeId: UInt64) {
        _ = withHost(runtimeId) { host in
            let id = HostCallbackID.next()
            switch request {
            case let .frame(rect, kind, invoke):
                host.pendingFrames.append(PendingFrameCapture(id: id, rect: rect, kind: kind))
                host.frameCallbacks.append((id, invoke))
            case let .subtree(key, invoke):
                host.pendingSubtrees.append((id, key))
                host.subtreeCallbacks.append((id, invoke))
            }
        }
    }
}

extension Runtime {
    // MARK: Frame capture queue (`RuntimeCore::{take_frame_captures, answer_frame_capture, ...}`)

    /// Marks whether a live host answers queued frame captures from its presented GPU texture
    /// (`set_subtree_capture_hosted` / host-owned `CaptureQueue`). Headless runtimes (the
    /// default) answer them on the CPU painter right after `renderFrame(at:)` builds.
    public func setCaptureHosted(_ hosted: Bool) {
        _ = CaptureRegistry.withHost(runtimeId, create: hosted) { $0.hosted = hosted }
    }

    /// Close the live surface queue before detaching a window. Completed
    /// answers still run first and callback-driven requeues are bounded.
    func closeFrameCaptureHost() {
        cancelFrameCaptures(.windowClosed)
        cancelAllSubtreeCaptures("window closed")
        setCaptureHosted(false)
    }

    /// The reference renderer bypasses renderFrame, so it delivers prior
    /// callbacks here and samples new requests from the final composition.
    func referenceCaptureFrame(at time: Double) -> RefScene {
        deliverCaptureAnswers(at: time)
        let scene = frame(at: time)
        fulfillPendingSubtreeCaptures()
        return scene
    }

    /// Whether any `Tx.captureFrame*` request waits for the next rendered frame.
    public var hasPendingFrameCaptures: Bool {
        CaptureRegistry.withHost(runtimeId, create: false) { !$0.pendingFrames.isEmpty } ?? false
    }

    /// A fresh CPU capture cannot sample live window cache textures.
    var requiresCompleteCaptureFrame: Bool {
        CaptureRegistry.withHost(runtimeId, create: false) { !$0.hosted && !$0.pendingFrames.isEmpty } ?? false
    }

    /// Whether any `Tx.captureSubtree` request waits to be captured after the next frame.
    public var hasPendingSubtreeCaptures: Bool {
        CaptureRegistry.withHost(runtimeId, create: false) { !$0.pendingSubtrees.isEmpty } ?? false
    }

    /// Takes every pending frame capture for a live host to execute (`take_frame_captures`).
    public func takeFrameCaptures() -> [PendingFrameCapture] {
        CaptureRegistry.withHost(runtimeId, create: false) { host in
            defer { host.pendingFrames.removeAll() }
            return host.pendingFrames
        } ?? []
    }

    /// An observer receives readback without entering an application update.
    /// Capturing an idle frame must leave its semantic revision unchanged.
    func captureRawFrame(_ rect: SIMD4<Float>?, _ receive: @escaping CaptureRegistry.RawFrameCallback) {
        _ = CaptureRegistry.withHost(runtimeId) { host in
            let id = HostCallbackID.next()
            host.pendingFrames.append(PendingFrameCapture(id: id, rect: rect))
            host.rawFrames[id] = receive
        }
    }

    /// Delivers a finished capture for `id`; its callback runs on the next frame. A late answer for
    /// a request that was already answered (e.g. cancelled) is ignored (`answer_frame_capture`).
    public func answerFrameCapture(id: UInt64, result: Result<FramePixels, CaptureError>) {
        answerCapturedData(id: id, result: result.map(CapturedData.srgb8))
    }

    public func answerLinearFrameCapture(id: UInt64, result: Result<LinearFramePixels, CaptureError>) {
        answerCapturedData(id: id, result: result.map(CapturedData.linearF32))
    }

    public func answerCapturedData(id: UInt64, result: Result<CapturedData, CaptureError>) {
        let observer: CaptureRegistry.RawFrameCallback? = CaptureRegistry.withHost(runtimeId, create: false) { host in
            if let cb = host.takeFrameCallback(id) { host.ready.append(.frame(cb, result)) }
            return host.rawFrames.removeValue(forKey: id)
        } ?? nil
        observer?(result.flatMap { $0.bytes() })
    }

    /// Deliver completed readbacks first. Each callback gets a separate
    /// transaction and may register more work. Bound teardown by callbacks,
    /// including when several new captures are queued per callback.
    public func cancelFrameCaptures(_ error: CaptureError) {
        let began = CaptureRegistry.withHost(runtimeId, create: false) { host in
            guard !host.cancelling else { return false }
            host.cancelling = true
            return true
        }
        guard began == true else { return }
        defer {
            _ = CaptureRegistry.withHost(runtimeId, create: false) { $0.cancelling = false }
        }

        func takeBatch() -> CaptureRegistry.Cancellations {
            CaptureRegistry.withHost(runtimeId, create: false) { $0.takeCancellations(error) }
                ?? CaptureRegistry.Cancellations()
        }
        var remaining = 64
        while remaining > 0 {
            let batch = takeBatch()
            if batch.frames.isEmpty && batch.observers.isEmpty { return }
            // Raw captures are the Swift instrumentation channel. Notify
            // waiters outside the registry lock, including on host teardown.
            for observer in batch.observers.values { observer(.failure(error)) }
            for answer in batch.frames.prefix(remaining) {
                runCaptureCallbacks([answer])
                remaining -= 1
            }
            if batch.frames.isEmpty { remaining -= 1 }
        }
        // A self-registering callback hit the teardown bound. Release its
        // captures outside the lock and preserve unrelated subtree answers.
        _ = takeBatch()
    }

    /// Cancels all pending unstarted subtree capture requests with `reason` (host teardown;
    /// `cancel_pending_subtree_captures`). Their callbacks run on the next frame.
    @discardableResult
    public func cancelPendingSubtreeCaptures(_ reason: String) -> Bool {
        CaptureRegistry.withHost(runtimeId, create: false) { host in
            let hadPending = !host.pendingSubtrees.isEmpty
            for (id, _) in host.pendingSubtrees {
                if let cb = host.takeSubtreeCallback(id) { host.ready.append(.subtree(cb, .failure(SubtreeCaptureError(reason)))) }
            }
            host.pendingSubtrees.removeAll()
            return hadPending
        } ?? false
    }

    // MARK: Frame hooks (called by `renderFrame(at:)`)

    /// Runs callbacks for captures answered since the last frame, before this frame steps
    /// (`Action::SubtreeCapture` / frame capture answers drained on the next frame).
    internal func deliverCaptureAnswers(at now: Double) {
        let ready: [CaptureRegistry.Answer] = CaptureRegistry.withHost(runtimeId, create: false) { host in
            defer { host.ready.removeAll() }
            return host.ready
        } ?? []
        guard !ready.isEmpty else { return }
        runCaptureCallbacks(ready, at: now)
    }

    /// On headless runtimes, answers pending frame captures from `frame` and every pending
    /// subtree capture on the CPU right after the frame builds, so their callbacks fire on the
    /// next frame (`fulfill_headless_subtree_captures`, headless frame capture).
    internal func fulfillCaptures(after frame: RenderFrame, gpuSubtrees: Bool = false) {
        let work: (frames: [PendingFrameCapture], subtrees: [(UInt64, String)])? = CaptureRegistry.withHost(runtimeId, create: false) { host in
            let frames = host.hosted ? [] : host.pendingFrames
            if !host.hosted { host.pendingFrames.removeAll() }
            let subtrees = gpuSubtrees ? [] : host.pendingSubtrees
            if !gpuSubtrees { host.pendingSubtrees.removeAll() }
            return (frames, subtrees)
        }
        guard let work, !work.frames.isEmpty || !work.subtrees.isEmpty else { return }
        if !work.frames.isEmpty {
            let painted = CapturePainting.paint(frame, clear: frame.clearColor, smoothing: fontSmoothing)
            let scale = max(pixelScale, 0.5)
            switch painted {
            case .success(let target):
                FrameCapture.captureCPUBufferData(
                    target.pixels, size: (UInt32(target.width), UInt32(target.height)),
                    stride: target.stride, scale: scale, requests: work.frames
                ) { id, result in answerCapturedData(id: id, result: result) }
            case .failure(let why):
                for req in work.frames {
                    answerCapturedData(id: req.id, result: .failure(.failed("frame requires GPU rendering (\(why))")))
                }
            }
        }
        answerSubtreeCaptures(work.subtrees)
    }

    /// The reference inspector builds a RefScene. Subtree captures use the
    /// same committed layout regardless of the renderer that drew the root.
    internal func fulfillPendingSubtreeCaptures(using painter: CpuPainter? = nil) {
        let subtrees = CaptureRegistry.withHost(runtimeId, create: false) { host in
            defer { host.pendingSubtrees.removeAll() }
            return host.pendingSubtrees
        }
        if let subtrees { answerSubtreeCaptures(subtrees, using: painter) }
    }

    internal var hasCaptureAnswers: Bool {
        CaptureRegistry.withHost(runtimeId, create: false) { !$0.ready.isEmpty } ?? false
    }

    private func answerSubtreeCaptures(_ subtrees: [(UInt64, String)], using painter: CpuPainter? = nil) {
        for (id, key) in subtrees {
            resolveSubtreeCapture(id, captureSubtreePixels(key, painter: painter))
        }
    }

    private func runCaptureCallbacks(_ answers: [CaptureRegistry.Answer], at now: Double? = nil) {
        update(at: now) { state, tx in
            var box: Any = state
            for answer in answers {
                switch answer {
                case let .frame(cb, result): _ = cb(&box, result, &tx)
                case let .subtree(cb, result): _ = cb(&box, result, &tx)
                }
            }
            if let typed = box as? State { state = typed }
        }
    }
}

/// CPU painting shared by frame and subtree capture (`cpu_boot::subtree::paint_subtree_pixels`).
internal enum CapturePainting {
    /// Paints `frame` over `clear` with the optional shared pool, stripping GPU-only
    /// modifiers when the reason is degradable (`Scene::degraded`).
    static func paint(_ frame: RenderFrame, clear: SIMD4<Float>, smoothing: FontSmoothing? = nil,
                      painter: CpuPainter? = nil) -> Result<CpuBootTarget, NeedsGpu> {
        let painter = painter ?? CpuPainter(threads: 1)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        var scene = CpuBootScene(frame: frame, lcd: false, smoothing: smoothing)
        scene.clear = clear
        do {
            try painter.capturePreparedSubtree(scene, into: &target)
            return .success(target)
        } catch let reason as NeedsGpu {
            guard reason.isDegradable else { return .failure(reason) }
            do {
                try painter.capturePreparedSubtree(scene.degraded(), into: &target)
                return .success(target)
            } catch let blocking as NeedsGpu {
                return .failure(blocking)
            } catch {
                return .failure(reason)
            }
        } catch {
            return .failure(.target)
        }
    }
}
