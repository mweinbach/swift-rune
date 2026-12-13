#if os(Linux)
import CRuneLinux
import Foundation

/// A window borrows the desktop's display until its worker has released
/// the offscreen context. A worker never presents or sends protocol events.
private final class LinuxGPUPreparation: @unchecked Sendable {
    enum Result {
        case ready(PortableGLRenderer, OpaquePointer)
        case deferred
        case restart
        case superseded
        case failed(String)
    }

    private let condition = NSCondition()
    private var result: Result?
    private let ticket: OpenGLWarmup.Ticket?
    private var pick: LinuxCpuHandover.PickState
    private let latest: LatestGPUWarmFrame

    init(window: OpaquePointer, deferSoftware: Bool, wake: Waker, latest: LatestGPUWarmFrame) {
        self.latest = latest
        pick = .pending(deferSoftware: deferSoftware)
        let registration = OpenGLWarmup.shared.registerWorker()
        ticket = registration?.ticket
        guard let worker = registration else {
            result = .superseded
            return
        }
        let address = UInt(bitPattern: window)
        DispatchQueue.global(qos: .userInitiated).async { [self, worker] in
            defer { withExtendedLifetime(worker) {} }
            let outcome = prepare(window: OpaquePointer(bitPattern: address)!, hardwareOnly: deferSoftware)
            condition.lock()
            result = outcome
            condition.broadcast()
            condition.unlock()
            wake.wake()
        }
    }

    func requireGPU() {
        condition.lock()
        _ = LinuxCpuHandover.stepPick(state: &pick, event: .needsGpu)
        condition.unlock()
    }

    private func prepare(window: OpaquePointer, hardwareOnly: Bool) -> Result {
        guard let ticket, ticket.isCurrent else { return .superseded }
        var message = [CChar](repeating: 0, count: 1024)
        let capacity = message.count
        guard let gpu = rune_linux_prepare_gpu(window, &message, capacity) else {
            return .failed(Self.diagnostic(message))
        }
        guard ticket.isCurrent else {
            rune_linux_gpu_release(gpu)
            return .superseded
        }
        // GL exposes the actual adapter only once a context is current.
        // A software context from a hardware-only build is discarded before
        // any shader compilation. A racing demand is handled by take().
        let software = rune_linux_gpu_is_software(gpu)
        let noHardware = hardwareOnly && software
        condition.lock()
        let action = LinuxCpuHandover.stepPick(state: &pick,
            event: noHardware ? .noHardwareAdapter : .adapterFound(software: software))
        condition.unlock()
        if noHardware || action.contains(.skipWarmFrame) {
            rune_linux_gpu_release(gpu)
            return .deferred
        }
        do {
            let renderer = try PortableGLRenderer.forSurface(resolve: rune_linux_gpu_proc, isGLES: false, signalStarting: false)
            do {
                try renderer.prepareFrameProgram()
                if ticket.isCurrent, let snapshot = latest.take() { try renderer.warmWindowFrame(snapshot, cancelled: { !ticket.isCurrent }) }
            } catch {
                renderer.close()
                throw error
            }
            rune_linux_gpu_warmed(gpu)
            return .ready(renderer, gpu)
        } catch {
            rune_linux_gpu_release(gpu)
            return .failed(String(describing: error))
        }
    }

    static func diagnostic(_ bytes: [CChar]) -> String {
        let text = String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return text.isEmpty ? "OpenGL startup failed" : text
    }

    func take(wait: Bool = false) -> Result? {
        condition.lock()
        defer { condition.unlock() }
        while wait && result == nil { condition.wait() }
        guard let outcome = result else { return nil }
        result = nil
        guard ticket?.isCurrent == true else {
            if case let .ready(renderer, gpu) = outcome {
                renderer.gpuTracker.markCleanDrop()
                renderer.abandon()
                rune_linux_gpu_release(gpu)
            }
            return .superseded
        }
        if case .deferred = outcome,
           LinuxCpuHandover.stepPick(state: &pick, event: .ready).contains(.restartForWarmFrame) {
            return .restart
        }
        return outcome
    }
}

/// Record live adapters without retaining their windows or GL contexts.
/// A software adapter does not suppress automatic CPU startup.
final class LinuxGPUWindowLease: @unchecked Sendable {
    private final class Live: @unchecked Sendable {
        let lock = NSLock()
        var hardware = 0
        var software = 0
    }
    private static let live = Live()
    private let software: Bool

    static var deviceType: GpuDeviceType? {
        live.lock.withLock {
            if live.hardware > 0 { return .other }
            if live.software > 0 { return .cpu }
            return nil
        }
    }

    init(_ adapter: DisplayGpuAdapter) {
        software = renderTierForAdapter(adapter.tierCandidate, driver: adapter.version ?? "").isSoftwareGpu
        Self.live.lock.withLock {
            if software { Self.live.software += 1 } else { Self.live.hardware += 1 }
        }
    }

    deinit {
        Self.live.lock.withLock {
            if software { Self.live.software -= 1 } else { Self.live.hardware -= 1 }
        }
    }
}

struct LinuxGPUStartupError: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
    var kind: GpuFailureKind = .initFailed
}

final class LinuxCPUWindow {
    private let painter = CpuPainter(threads: CpuFirst.painterThreads)
    private var target = CpuBootTarget(width: 0, height: 0)
    private let window: OpaquePointer
    private let mode: CpuFirst
    private let policy: GpuFallbackPolicy
    private let lossPolicy: GpuLossPolicy
    private let wake: Waker
    private let key: String
    private(set) var cpuRetired = false
    private var job: LinuxGPUPreparation?
    private let latest = LatestGPUWarmFrame()
    private var required = false
    private var probingFirstFrame = false
    private var shownOnce = false
    private var radius: Float = 0
    private var lastOpaque = true
    private var owed = true
    private(set) var phase: LinuxCpuHandover.JobPhase
    private(set) var rects: [[UInt32]] = []

    var canReuseFrame: Bool { shownOnce && !owed && !cpuRetired && phase.cpuDraws }

    var cpuTier: RenderTier? {
        initialCpuRenderTier(mode, gpuFailed: phase == .failed, handoverPossible: phase != .softwareDeferred)
    }

    init(window: OpaquePointer, mode: CpuFirst, policy: GpuFallbackPolicy,
         lossPolicy: GpuLossPolicy, wake: Waker, atlas: GlyphAtlas, fallback: Bool = false, key: String = "main") {
        self.window = window
        self.mode = mode
        self.policy = policy
        self.lossPolicy = lossPolicy
        self.key = key
        self.wake = wake
        phase = fallback ? .failed : .waiting(tries: 0, retryAt: nil)
        painter.attachMasks(to: atlas)
    }

    static func opens<State>(_ app: App<State>, visible: Bool, mode: CpuFirst,
                             environment: [String: String], requireGPU: Bool) -> Bool {
        guard app.gpuLossPolicyValue != .terminal, visible && !requireGPU && app.compositorValue == nil && app.fontSmoothingMode != .slug
            && app.srgbBlendEnabled else { return false }
        let policy = GpuAdapterPicker.envPolicy(env: environment)
        return mode.opensOnCPU(policy: policy, transparent: app.windowOptionsValue.transparent,
                               hasGPU: false, poolGPU: LinuxGPUWindowLease.deviceType)
            && GpuBackendPolicy.defaulted(env: environment["RUNE_GPU_BACKEND"], chosen: app.gpuBackendPreference)
    }

    func startGPU(required: Bool = false, probe: Bool = false) {
        if required {
            probingFirstFrame = false
            self.required = true
            job?.requireGPU()
            if phase == .softwareDeferred { phase = .waiting(tries: 0, retryAt: nil) }
        }
        if probe && !shownOnce && !self.required { probingFirstFrame = true }
        guard case let .waiting(tries, retryAt) = phase, job == nil,
              self.required || mode.gpuOwed(readyAndDue: shownOnce || probingFirstFrame) else { return }
        let wall = ProcessInfo.processInfo.systemUptime
        guard retryAt.map({ wall >= $0 }) ?? true else { return }
        let deferSoftware = !self.required && LinuxCpuHandover.defersSoftware(
            mode: mode, policy: policy == .automatic ? .automatic : .pinned)
        phase = .building(tries: tries + 1, since: wall, slowLogged: false)
        GpuEvents.starting()
        if retryAt != nil { LaunchMarks.mark("gpu.window.retry") }
        LaunchMarks.mark("gpu.window.start")
        job = LinuxGPUPreparation(window: window, deferSoftware: deferSoftware, wake: wake, latest: latest)
    }

    /// An explicit-sync Wayland surface cannot go back to shared-memory
    /// buffers. Wait for the new GL worker before painting such a surface.
    func reopen(canPaintCPU: Bool) {
        cpuRetired = !canPaintCPU
        startGPU(required: cpuRetired)
    }

    func close() {
        painter.registerTracker(nil)
        if let job, case let .ready(renderer, gpu)? = job.take(wait: true) {
            renderer.gpuTracker.markCleanDrop()
            renderer.abandon()
            rune_linux_gpu_release(gpu)
        }
        job = nil
    }

    /// The host has no pixels to re-send after an exposure until the first
    /// GPU frame. Producer wakes, timers and input must still reach Runtime.
    var awaitingFirstGPUFrame: Bool {
        if !shownOnce && (required || probingFirstFrame), case .building = phase { return true }
        return false
    }

    func exposed() { owed = true }

    func canSubmit(_ life: WindowLife, mapped: Bool) -> Bool {
        if mapped && shownOnce && !owed { owed = rune_linux_cpu_repaint_owed(window, false) }
        return !LinuxCpuHandover.frameCovered(life, minimized: !mapped, owed: owed)
    }

    func giveBack(_ effect: WindowRestMachine.Effect) {
        if effect == .trimUnused { painter.trimUnused() }
        else {
            painter.giveBack(all: effect == .giveBackAll)
            if effect == .giveBackAll {
                target = CpuBootTarget(width: 0, height: 0)
                rune_linux_trim_cpu_frames(window)
                owed = true
            }
        }
    }

    private func failure(_ reason: String, tries: UInt8, kind: GpuFailureKind = .initFailed) throws {
        phase = .failed
        guard case .retryOrStayOnCpu(let retry) = decideHandoverFailure(
            lossPolicy, tries: Int(tries), maxTries: Int(LinuxCpuHandover.maxTries)
        ), retry || (!cpuRetired && (shownOnce || probingFirstFrame)) else {
            throw LinuxGPUStartupError(description: reason, kind: kind)
        }
        if retry {
            // A retired explicit-sync surface cannot send a CPU buffer.
            // Use the short surface backoff while its last image stays put.
            let delay = cpuRetired ? SurfaceRetries.backoff * Double(max(1, tries)) : LinuxCpuHandover.retryAfter
            phase = .waiting(tries: tries, retryAt: ProcessInfo.processInfo.systemUptime + delay)
            Diagnostic.emit(.gpu, .error, .gpuSurfaceReplaceRetry, window: key, message: reason)
        } else {
            Diagnostic.emit(.gpu, .degraded, .gpuSoftwareFallback, window: key, message: reason)
        }
        RuneStandardIO.error("Rune kept the Linux CPU frame after GPU attempt \(tries) of \(LinuxCpuHandover.maxTries). \(reason)\n")
        owed = true
        wake.wake()
    }

    func recover(_ error: any Error, atlas: GlyphAtlas) throws {
        let handing = phase
        cpuRetired = !rune_linux_revive_cpu(window)
        painter.attachMasks(to: atlas)
        painter.forget()
        owed = true
        required = true
        if case let .handing(tries) = handing {
            try failure(String(describing: error), tries: tries, kind: .surfaceFailed)
        } else {
            // The device had already presented. Start a new worker, but
            // resume shared-memory uploads only where the compositor allows.
            phase = .waiting(tries: 0, retryAt: nil)
            startGPU(required: true)
        }
    }

    /// Called before constructing the next frame. No resident marker
    /// generated by the CPU can reach an empty GPU cache on this transition.
    func takeGPU(vsync: Bool, atlas: GlyphAtlas) throws -> PortableGLRenderer? {
        let now = ProcessInfo.processInfo.systemUptime
        switch LinuxCpuHandover.watchStep(phase: &phase, now: now, firstFrameDrawn: shownOnce || required || probingFirstFrame, gpuLost: false) {
        case .startRetry: startGPU()
        case .markBuildSlow: RuneStandardIO.error("Rune is still preparing OpenGL for this window\n")
        default: break
        }
        guard case let .building(tries, _, _) = phase, let result = job?.take() else { return nil }
        job = nil
        LaunchMarks.mark("gpu.window.ready")
        switch result {
        case .superseded:
            if OpenGLWarmup.shared.status.isStopped {
                phase = .failed
            } else {
                phase = .waiting(tries: tries == 0 ? 0 : tries - 1, retryAt: nil)
                startGPU()
            }
        case .restart:
            phase = .waiting(tries: 0, retryAt: nil)
            startGPU(required: true)
        case .deferred:
            probingFirstFrame = false
            _ = latest.take()
            LaunchMarks.mark("gpu.window.software_deferred")
            phase = .softwareDeferred
        case .failed(let reason):
            try failure(reason, tries: tries)
        case let .ready(renderer, gpu):
            guard !renderer.gpuTracker.isLost else {
                renderer.abandon()
                rune_linux_gpu_release(gpu)
                try failure(renderer.gpuTracker.lossReason ?? "GPU lost before handover", tries: tries)
                return nil
            }
            var message = [CChar](repeating: 0, count: 1024)
            let capacity = message.count
            phase.switchToGPU()
            LaunchMarks.mark("gpu.window.switched")
            guard rune_linux_take_gpu(window, gpu, vsync, &message, capacity) else {
                renderer.gpuTracker.markCleanDrop()
                renderer.abandon()
                let reason = LinuxGPUPreparation.diagnostic(message)
                cpuRetired = !rune_linux_revive_cpu(window)
                try failure(reason, tries: tries, kind: .surfaceFailed)
                return nil
            }
            cpuRetired = true
            painter.registerTracker(nil)
            atlas.fillMasks(on: nil)
            return renderer
        }
        return nil
    }

    func checkDrift(_ frame: RenderFrame) {
        guard CpuBootDriftMeter.isEnabled, shownOnce, !owed else { return }
        guard target.width == frame.width, target.height == frame.height else {
            RuneStandardIO.error("Rune CPU boot drift skipped because the window changed size at handover\n")
            return
        }
        CpuBootDriftMeter.sampleGL(target, frame: frame, resolve: rune_linux_gl_proc)
    }

    func didHandOver() {
        phase = .gpu
        rune_linux_trim_cpu_frames(window)
    }

    func prepareFrame<State>(_ runtime: Runtime<State>) {
        painter.registerTracker(runtime.residentCacheTracker)
    }

    enum Paint { case changed, unchanged, waiting, busy }

    func paint<State>(_ frame: RenderFrame, runtime: Runtime<State>, radius: Float) throws -> Paint {
        guard phase.cpuDraws, !cpuRetired else { return .waiting }
        guard frame.width > 0, frame.height > 0,
              let width = UInt32(exactly: frame.width), let height = UInt32(exactly: frame.height),
              LinuxCpuHandover.x11FrameLength(width: width, height: height) != nil else {
            if phase == .failed && !shownOnce {
                throw LinuxGPUStartupError(description: "The CPU frame exceeds the buffer limit and a GPU is unavailable")
            }
            startGPU(required: true)
            return .waiting
        }
        if (mode == .auto || mode == .gpu) && phase != .softwareDeferred && phase != .failed || job != nil {
            latest.offer(frame)
        }
        let opaque = !runtime.windowEffects.transparent && radius <= 0
        if target.width != frame.width || target.height != frame.height {
            target = CpuBootTarget(width: frame.width, height: frame.height)
            painter.forget()
            owed = true
        }
        if self.radius != radius || lastOpaque != opaque {
            self.radius = radius
            lastOpaque = opaque
            owed = true
        }
        var scene = CpuBootScene(frame: frame, smoothing: runtime.fontSmoothing,
                                 atlasResets: Int(clamping: runtime.textSystem.glyphAtlas.resets))
        if !opaque { scene.lcd = false }
        let painted: CpuBootPainted
        do {
            painted = try painter.paint(scene, into: &target)
        } catch let first as NeedsGpu {
            var reason = scene.desktopReason(first)
            let state: CpuGpuState = switch phase {
            case .waiting: .waiting
            case .building: .building
            case .softwareDeferred: .softwareDeferred
            case .failed: .failed
            case .handing, .gpu: .handingOver
            }
            var decision = mode.needsGpuPolicy(policy: policy, gpuState: state,
                                               firstFrameReady: shownOnce, reason: reason)
            var fallback: CpuBootPainted?
            if decision.paint == .paintDegraded {
                do {
                    fallback = try painter.paint(scene.degraded(), into: &target)
                } catch let blocker as NeedsGpu {
                    reason = blocker
                    decision = mode.needsGpuPolicy(policy: policy, gpuState: state,
                                                   firstFrameReady: shownOnce, reason: reason)
                }
            }
            if fallback == nil || decision.escalation == .gpuUnavailable ||
                decision.escalation == .escalateAllowSoftware {
                runtime.reportNeedsGpu(reason, scene: scene, firstFrame: !shownOnce,
                                       waitsForGpu: state != .failed, escalation: decision.escalation)
            }
            switch decision.escalation {
            case .stayOnCpu, .gpuUnavailable: break
            case .probeHardwareOnly: startGPU(probe: true)
            case .escalateAllowSoftware:
                if mode == .only || state == .softwareDeferred { latest.offer(frame) }
                startGPU(required: true)
            }
            guard let fallback else {
                if state == .failed && !shownOnce {
                    throw LinuxGPUStartupError(description: "Cannot render the first frame without a GPU (\(reason.name))")
                }
                return .waiting
            }
            LaunchMarks.mark("cpu_first.degraded_paint")
            painted = fallback
        }
        runtime.cpuPaintOwners?.painted()
        // A failed asynchronous X11 transfer still needs a full repaint
        // when this frame produced no new damage.
        if !owed && painted.rects.isEmpty { owed = rune_linux_cpu_repaint_owed(window, true) }
        rects = owed ? [[0, 0, width, height]] : painted.rects
        if rects.isEmpty { return .unchanged }
        if !rune_linux_cpu_available(window, Int32(width), Int32(height), opaque) {
            owed = true
            return .busy
        }
        return .changed
    }

    func present(mask: (inout CpuBootTarget, [[UInt32]]) -> Void) -> Bool {
        guard phase.cpuDraws, !cpuRetired else { return false }
        var copy = target
        // A different Wayland slot may need older damage too. Mask
        // both corner arcs on the copy without touching retained pixels.
        if radius > 0 { mask(&copy, []) }
        let edges = rects.flatMap { $0 }
        let sent = copy.pixels.withUnsafeBufferPointer { pixels in
            edges.withUnsafeBufferPointer { edges in
                rune_linux_cpu_present(window, pixels.baseAddress, Int32(copy.width), Int32(copy.height),
                                       Int32(copy.stride), edges.baseAddress, UInt32(rects.count), lastOpaque)
            }
        }
        owed = sent != 1
        if sent < 0 { startGPU(required: true) }
        if sent == 1 {
            shownOnce = true
            probingFirstFrame = false
            startGPU()
        }
        return sent == 1
    }
}
#endif
