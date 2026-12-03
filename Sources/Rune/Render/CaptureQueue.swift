import Foundation

// MARK: - Per-runtime capture queues (`frame/capture.rs::CaptureQueue`, `runtime/subtree_capture.rs`)

/// Pending `Tx.captureFrame*` / `Tx.captureSubtree` requests, keyed by the requesting runtime's
/// identifier (`RuntimeIdScope.current` while a handler, `update`, or poll runs), plus finished
/// answers waiting to run their callbacks on the runtime's next frame.
internal enum CaptureRegistry {
    typealias FrameCallback = (_ stateBox: inout Any, _ result: Result<FramePixels, CaptureError>, _ tx: inout Tx) -> Bool
    typealias SubtreeCallback = (_ stateBox: inout Any, _ result: Result<Pixels, SubtreeCaptureError>, _ tx: inout Tx) -> Bool

    enum Request {
        case frame(rect: SIMD4<Float>?, invoke: FrameCallback)
        case subtree(key: String, invoke: SubtreeCallback)
    }

    enum Answer {
        case frame(FrameCallback, Result<FramePixels, CaptureError>)
        case subtree(SubtreeCallback, Result<Pixels, SubtreeCaptureError>)
    }

    /// One runtime's queues (`HostState::frame_captures` + `subtree_captures`).
    final class Host {
        /// A live host answers frame captures from its presented texture; headless runtimes
        /// answer them (and every subtree capture) on the CPU after each built frame.
        var hosted = false
        var nextId: UInt64 = 0
        var pendingFrames: [PendingFrameCapture] = []
        var frameCallbacks: [(UInt64, FrameCallback)] = []
        var pendingSubtrees: [(UInt64, String)] = []
        var subtreeCallbacks: [(UInt64, SubtreeCallback)] = []
        var ready: [Answer] = []

        var isIdle: Bool {
            !hosted && pendingFrames.isEmpty && frameCallbacks.isEmpty && pendingSubtrees.isEmpty
                && subtreeCallbacks.isEmpty && ready.isEmpty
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
        guard let rid = RuntimeIdScope.current else {
            var list = (tx.runtimeActions[orphanKey] as? [Request]) ?? []
            list.append(request)
            tx.runtimeActions[orphanKey] = list
            return
        }
        latch(request, runtimeId: rid)
    }

    static let orphanKey = "rune.captures"

    static func latch(_ request: Request, runtimeId: UInt64) {
        _ = withHost(runtimeId) { host in
            host.nextId &+= 1
            let id = host.nextId
            switch request {
            case let .frame(rect, invoke):
                host.pendingFrames.append(PendingFrameCapture(id: id, rect: rect))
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

    /// Whether any `Tx.captureFrame*` request waits for the next rendered frame.
    public var hasPendingFrameCaptures: Bool {
        CaptureRegistry.withHost(runtimeId, create: false) { !$0.pendingFrames.isEmpty } ?? false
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

    /// Delivers a finished capture for `id`; its callback runs on the next frame. A late answer for
    /// a request that was already answered (e.g. cancelled) is ignored (`answer_frame_capture`).
    public func answerFrameCapture(id: UInt64, result: Result<FramePixels, CaptureError>) {
        _ = CaptureRegistry.withHost(runtimeId, create: false) { host in
            if let cb = host.takeFrameCallback(id) { host.ready.append(.frame(cb, result)) }
        }
    }

    /// Answers every pending and in-flight frame capture with `error` immediately (window close
    /// or device loss; `cancel_frame_captures`). Callbacks that queue another capture while being
    /// cancelled are cancelled too, so a requeue loop terminates.
    public func cancelFrameCaptures(_ error: CaptureError) {
        for _ in 0..<8 {
            let callbacks: [CaptureRegistry.FrameCallback] = CaptureRegistry.withHost(runtimeId, create: false) { host in
                host.pendingFrames.removeAll()
                defer { host.frameCallbacks.removeAll() }
                return host.frameCallbacks.map(\.1)
            } ?? []
            if callbacks.isEmpty { return }
            runCaptureCallbacks(callbacks.map { .frame($0, .failure(error)) })
        }
        _ = CaptureRegistry.withHost(runtimeId, create: false) { host in
            host.pendingFrames.removeAll()
            host.frameCallbacks.removeAll()
        }
    }

    /// Cancels all pending unstarted subtree capture requests with `reason` (host teardown;
    /// `cancel_pending_subtree_captures`). Their callbacks run on the next frame.
    public func cancelPendingSubtreeCaptures(_ reason: String) {
        _ = CaptureRegistry.withHost(runtimeId, create: false) { host in
            for (id, _) in host.pendingSubtrees {
                if let cb = host.takeSubtreeCallback(id) { host.ready.append(.subtree(cb, .failure(SubtreeCaptureError(reason)))) }
            }
            host.pendingSubtrees.removeAll()
        }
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
    internal func fulfillCaptures(after frame: RenderFrame) {
        let work: (frames: [PendingFrameCapture], subtrees: [(UInt64, String)])? = CaptureRegistry.withHost(runtimeId, create: false) { host in
            let frames = host.hosted ? [] : host.pendingFrames
            if !host.hosted { host.pendingFrames.removeAll() }
            let subtrees = host.pendingSubtrees
            host.pendingSubtrees.removeAll()
            return (frames, subtrees)
        }
        guard let work, !work.frames.isEmpty || !work.subtrees.isEmpty else { return }
        if !work.frames.isEmpty {
            let painted = CapturePainting.paint(frame, clear: frame.clearColor)
            let scale = max(pixelScale, 0.5)
            for req in work.frames {
                let result: Result<FramePixels, CaptureError>
                switch painted {
                case .success(let target):
                    var answer: Result<FramePixels, CaptureError> = .failure(.emptyRect)
                    FrameCapture.captureCPUBuffer(target.pixels, size: (UInt32(target.width), UInt32(target.height)),
                                                  stride: target.stride, scale: scale, requests: [req]) { _, r in answer = r }
                    result = answer
                case .failure(let why):
                    result = .failure(.failed("frame requires GPU rendering (\(why))"))
                }
                answerFrameCapture(id: req.id, result: result)
            }
        }
        for (id, key) in work.subtrees {
            let result = captureSubtreePixels(key)
            _ = CaptureRegistry.withHost(runtimeId, create: false) { host in
                if let cb = host.takeSubtreeCallback(id) { host.ready.append(.subtree(cb, result)) }
            }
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
    /// Paints `frame` over `clear` with a single-threaded `CpuPainter`, stripping GPU-only
    /// modifiers when the reason is degradable (`Scene::degraded`).
    static func paint(_ frame: RenderFrame, clear: SIMD4<Float>, painter: CpuPainter? = nil) -> Result<CpuBootTarget, NeedsGpu> {
        let painter = painter ?? CpuPainter(threads: 1)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        var scene = CpuBootScene(frame: frame, lcd: false)
        scene.clear = clear
        do {
            _ = try painter.paint(scene, into: &target)
            return .success(target)
        } catch let reason as NeedsGpu {
            guard reason.isDegradable else { return .failure(reason) }
            var fallback = frame
            fallback.surfaces = []
            fallback.instances = degrade(frame.instances)
            var degraded = CpuBootScene(frame: fallback, lcd: false)
            degraded.clear = clear
            target = CpuBootTarget(width: frame.width, height: frame.height)
            do {
                _ = try painter.paint(degraded, into: &target)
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

    /// Strips GPU-only effects, backdrop blur, and layer blur/rotation (`#2611`).
    static func degrade(_ instances: [RenderInstance]) -> [RenderInstance] {
        var out: [RenderInstance] = []
        out.reserveCapacity(instances.count)
        for var inst in instances {
            let kind = inst.params.y
            if kind == KIND_EFFECT || kind == KIND_BACKDROP_BLUR { continue }
            if kind == KIND_LAYER {
                inst.params.z = 0
                inst.border.y = 0
            }
            out.append(inst)
        }
        return out
    }
}
