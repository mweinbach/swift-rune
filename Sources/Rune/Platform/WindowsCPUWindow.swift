#if os(Windows)
import CRuneWin32
import CRuneGL
import Foundation

/// The worker owns its context and renderer until its native completion is published.
/// A window may close before the worker finishes. Destroying that context frees its GL objects.
private final class WindowsGPUPreparation: @unchecked Sendable {
    private let lock = NSLock()
    private var renderer: PortableGLRenderer?
    private var diagnostic: String?
    private var retired = false
    private var deferSoftware: Bool
    private var softwareDeferred = false
    private let latest: LatestGPUWarmFrame
    private var worker: OpenGLWarmup.Worker?
    let ticket: OpenGLWarmup.Ticket

    init?(latest: LatestGPUWarmFrame, deferSoftware: Bool) {
        guard let registration = OpenGLWarmup.shared.registerWorker() else { return nil }
        self.latest = latest
        self.deferSoftware = deferSoftware
        ticket = registration.ticket
        worker = registration
    }

    func finished() { lock.withLock { worker = nil } }

    func requireGPU() { lock.withLock { deferSoftware = false } }

    var deferred: Bool { lock.withLock { softwareDeferred } }

    /// Closing a single surface invalidates its own worker only. Other
    /// windows can continue to use the shared warmup service.
    func retire() {
        let obsolete = lock.withLock {
            retired = true
            defer { renderer = nil }
            return renderer
        }
        obsolete?.gpuTracker.markCleanDrop()
        obsolete?.abandon()
    }

    func build() -> Int32 {
        guard ticket.isCurrent, lock.withLock({ !retired }) else { return 0 }
        if let driver = rune_win_current_gl_renderer(),
           Win32CpuHandover.softwareRenderer(String(cString: driver)) {
            // If a CPU frame requested GPU while the thread was starting,
            // prepare this context. Otherwise avoid compiling software shaders.
            let skip = lock.withLock {
                softwareDeferred = deferSoftware
                return softwareDeferred
            }
            if skip { return 0 }
        }
        do {
            let candidate = try PortableGLRenderer.forSurface(resolve: rune_win_gl_proc, isGLES: false, signalStarting: false)
            try candidate.prepareFrameProgram()
            guard ticket.isCurrent else { candidate.close(); return 0 }
            if let snapshot = latest.take() { try candidate.warmWindowFrame(snapshot, cancelled: { !self.ticket.isCurrent }) }
            let accepted = lock.withLock {
                guard !retired else { return false }
                renderer = candidate
                return true
            }
            if !accepted { candidate.close() }
            return accepted ? 1 : 0
        } catch {
            lock.withLock { diagnostic = String(describing: error) }
            return 0
        }
    }

    func takeRenderer() -> PortableGLRenderer? {
        lock.withLock {
            defer { renderer = nil }
            return renderer
        }
    }

    var errorMessage: String? { lock.withLock { diagnostic } }

    deinit { renderer?.abandon() }
}

// Both callbacks run on the native WGL thread, including the release after a rejected context.
private func prepareWindowsGPU(_ pointer: UnsafeMutableRawPointer?) -> Int32 {
    guard let pointer else { return 0 }
    return Unmanaged<WindowsGPUPreparation>.fromOpaque(pointer).takeUnretainedValue().build()
}

private func releaseWindowsGPU(_ pointer: UnsafeMutableRawPointer?) {
    if let pointer { Unmanaged<WindowsGPUPreparation>.fromOpaque(pointer).takeRetainedValue().finished() }
}

@MainActor
final class WindowsCPUWindow {
    private let painter = CpuPainter(threads: CpuFirst.painterThreads)
    private var target = CpuBootTarget(width: 0, height: 0)
    private var upload = WindowsCPUUpload()
    var clock = WindowsCpuClock()
    private let mode: CpuFirst
    var only: Bool { mode == .only }
    var canReuseFrame: Bool { shownOnce && lastFrame == .exact && lastCopy.accepted }

    var cpuTier: RenderTier? {
        initialCpuRenderTier(mode, gpuFailed: isGpuPermanentlyFailed, handoverPossible: !softwareDeferred)
    }
    private var softwareDeferred = false
    private static let readySlots = (1...6).map { ("startup.gpu.ready.\($0).begin", "startup.gpu.ready.\($0).end") }
    private var job: WindowsGPUPreparation?
    private let latest = LatestGPUWarmFrame()
    private var attempts = 0
    private var retryAt: Double?
    private var readySince: Double?
    private var slotSince: Double?
    private var paused = false
    private var nudgeTime: Double?
    private var nudge: DispatchWorkItem?
    private var requiresGPU = false
    private let wake: Win32Wake
    private static var loggedOversizedDibWithoutGPU = false
    /// Outcome of the most recent CPU paint attempt (`handover::CpuLastFrame`, 258773639).
    private(set) var lastFrame: Win32CpuLastFrame = .none
    private(set) var lastCopy: WindowsCPUUpload.Outcome = .unchanged
    /// Whether a CPU frame has reached the window (`first_frame.ready()`).
    private var shownOnce = false

    var isGpuPermanentlyFailed: Bool { attempts >= 3 && job == nil }

    init(mode: CpuFirst, wake: Win32Wake, atlas: GlyphAtlas) {
        self.mode = mode
        self.wake = wake
        painter.attachMasks(to: atlas)
    }

    var idleStartOwed: Bool { !only && !softwareDeferred && attempts == 0 }

    var gpuJobOutcome: String {
        if job != nil { return requiresGPU ? "started_urgent" : "started" }
        if softwareDeferred { return "software_deferred" }
        if isGpuPermanentlyFailed { return "failed" }
        return retryAt == nil ? "skipped" : "failed_retry"
    }

    /// A completed worker owes the window a presentation even when the
    /// scene is unchanged or the top-level window is completely covered.
    func promotionDue(_ window: OpaquePointer) -> Bool {
        if let retryAt, retryAt <= ProcessInfo.processInfo.systemUptime { return true }
        return job != nil && rune_win_gpu_state(window) != 0
    }

    private func finishWaiting() {
        slotSince = nil
        readySince = nil
        nudgeTime = nil
        paused = false
        nudge?.cancel()
        nudge = nil
    }

    private func scheduleNudge(_ now: Double) {
        guard nudgeTime.map({ now >= $0 + Win32CpuHandover.nudgeEvery }) ?? true else { return }
        nudge?.cancel()
        nudgeTime = now
        let task = DispatchWorkItem { [weak wake] in wake?.post() }
        nudge = task
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Win32CpuHandover.nudgeEvery,
                                                       execute: task)
    }

    private func deferSoftwareGPU() {
        _ = latest.take()
        softwareDeferred = true
        LaunchMarks.mark("gpu.window.software_deferred")
    }

    private func offerWarmFrame(_ frame: RenderFrame) {
        LaunchMarks.timed(("startup.gpu.warm_copy.begin", "startup.gpu.warm_copy.end")) {
            latest.offer(frame)
        }
    }

    func startGPU(_ window: OpaquePointer, required: Bool = false, hardwareProbed: Bool = false) {
        if required {
            requiresGPU = true
            softwareDeferred = false
        }
        if let job {
            if required {
                job.requireGPU()
                rune_win_gpu_raise(window)
            }
            return
        }
        guard (!only || requiresGPU) && !softwareDeferred && attempts < 3 else { return }
        if let retryAt, ProcessInfo.processInfo.systemUptime < retryAt { return }
        let span = LaunchMarks.spanStart()
        defer {
            if let span {
                let step = required ? "startup.gpu.urgent_start" : "startup.gpu.start"
                LaunchMarks.spanEnd(span, (step + ".begin", step + ".end"))
                LaunchMarks.spanNote(step, gpuJobOutcome)
            }
        }
        retryAt = nil
        var deferSoftware = hardwareProbed && !requiresGPU
        var directWarpHwnd = false
        if !requiresGPU && !hardwareProbed {
            let plan = Win32CpuHandover.idlePlan(
                mode: mode, policy: GpuAdapterPicker.envPolicy(), readyAndDue: true
            ) {
                let value = rune_win_dxgi_has_hardware_adapter()
                return value < 0 ? nil : value > 0
            }
            directWarpHwnd = plan.directWarpHwnd
            switch plan.action {
            case .skip: return
            case .deferSoftware: deferSoftwareGPU(); return
            case .start(let shouldDefer): deferSoftware = shouldDefer
            }
        }
        guard let build = WindowsGPUPreparation(latest: latest, deferSoftware: deferSoftware) else { return }
        rune_win_direct_warp_hwnd(window, directWarpHwnd ? 1 : 0)
        attempts += 1
        readySince = nil
        job = build
        GpuEvents.starting()
        LaunchMarks.timed(("startup.gpu.spawn.begin", "startup.gpu.spawn.end")) {
            rune_win_gpu_start(window, requiresGPU ? 1 : 0, Unmanaged.passRetained(build).toOpaque(),
                               prepareWindowsGPU, releaseWindowsGPU)
            LaunchMarks.mark("gpu.window.start")
        }
    }

    /// Detach CPU residency before a GPU takeover. Until the device is
    /// ready, live-only updates can continue to reuse CPU cache entries.
    func prepareFrame<State>(_ runtime: Runtime<State>, window: OpaquePointer) {
        let ready = job != nil && rune_win_gpu_state(window) > 0
        if slotSince != nil && runtime.hasPendingInput {
            if !paused { LaunchMarks.mark("gpu.window.paused") }
            paused = true
            slotSince = ProcessInfo.processInfo.systemUptime
        }
        painter.registerTracker(ready ? nil : runtime.residentCacheTracker)
    }

    /// The native close revokes the worker's callback without waiting for
    /// the graphics driver. Also invalidate its Swift publication slot.
    func releaseHidden() {
        finishWaiting()
        painter.registerTracker(nil)
        job?.retire()
        job = nil
    }

    func giveBack(_ effect: WindowRestMachine.Effect) {
        if effect == .trimUnused { painter.trimUnused() }
        else { painter.giveBack(all: effect == .giveBackAll) }
    }

    func checkDrift(_ frame: RenderFrame) {
        guard CpuBootDriftMeter.isEnabled else { return }
        if Win32CpuHandover.shouldCountDrift(shownCopied: shownOnce, lastFrame: lastFrame) {
            CpuBootDriftMeter.sampleGL(target, frame: frame, resolve: rune_win_gl_proc)
        } else {
            RuneStandardIO.error(Win32CpuHandover.driftSkipMessage(lastFrame) + "\n")
        }
    }

    func takeGPU(_ window: OpaquePointer, frame: RenderFrame,
                 animating: Bool, inputPending: Bool) -> PortableGLRenderer? {
        if retryAt != nil { startGPU(window) }
        guard let job else { return nil }
        let state = rune_win_gpu_state(window)
        guard state != 0 else { return nil }
        let timing = LaunchMarks.nextSpan(Self.readySlots)
        let start = timing == nil ? nil : LaunchMarks.spanStart()
        defer { if let timing { LaunchMarks.spanEnd(start, timing) } }
        guard job.ticket.isCurrent else {
            finishWaiting()
            self.job = nil
            rune_win_gpu_abandon(window)
            attempts = max(0, attempts - 1)
            if !OpenGLWarmup.shared.status.isStopped { startGPU(window) }
            return nil
        }
        if job.deferred {
            // A request for GPU can race with a completed software skip.
            // In this case immediately re-open as an urgent job.
            self.job = nil
            attempts = max(0, attempts - 1)
            rune_win_gpu_abandon(window)
            if requiresGPU { startGPU(window, required: true) }
            else {
                deferSoftwareGPU()
                if !shownOnce { wake.post() }
            }
            return nil
        }
        let now = ProcessInfo.processInfo.systemUptime
        if slotSince == nil && Win32CpuHandover.shouldDeferQuietWait(ready: state > 0, animating: animating,
                                                  urgent: requiresGPU, now: now, readySince: readySince ?? now) {
            if readySince == nil {
                readySince = now
                LaunchMarks.mark("gpu.window.deferred")
                // Regular animation draws can promote sooner. Also wake on
                // the deadline if the CPU host has gone idle in the meantime.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Win32CpuHandover.quietWait) {
                    [weak wake] in wake?.post()
                }
            }
            return nil
        }
        if state > 0 {
            if let since = slotSince {
                let turn = Win32CpuHandover.waitingTurn(now: now, since: since,
                    nudged: nudgeTime, paused: paused, inputPending: inputPending)
                if turn == .fail {
                    failedGPU(window, reason: "The Windows GPU presentation surface did not become ready")
                    return nil
                }
                if paused {
                    if turn == .resume || requiresGPU || (!animating && !inputPending) {
                        paused = false
                        slotSince = now
                    } else {
                        scheduleNudge(now)
                        return nil
                    }
                }
            } else {
                slotSince = now
            }
            painter.registerTracker(nil)
            // The device may have become ready after prepareFrame. Never
            // populate a GPU cache from a CPU-elided layer marker pair.
            guard frame.elidedLayers.isEmpty else {
                wake.post()
                return nil
            }
        }
        guard state > 0, rune_win_make_current(window) != 0 else {
            failedGPU(window, reason: job.errorMessage ?? "Opening the Windows GPU context failed")
            return nil
        }
        let slot = rune_win_take_frame_slot(window)
        guard slot != 0 else {
            scheduleNudge(now)
            return nil
        }
        guard slot > 0, let renderer = job.takeRenderer() else {
            failedGPU(window, reason: "The Windows GPU presentation surface is unavailable")
            return nil
        }
        finishWaiting()
        return renderer
    }

    func failedGPU(_ window: OpaquePointer, reason: String) {
        finishWaiting()
        // Returning from an already-promoted window starts with one failed device.
        attempts = max(1, attempts)
        RuneStandardIO.error("Rune is keeping the Windows CPU renderer after GPU attempt \(attempts) of 3: \(reason)\n")
        job = nil
        rune_win_gpu_abandon(window)
        if attempts < 3 {
            retryAt = ProcessInfo.processInfo.systemUptime + 30
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) { [wake] in wake.post() }
        }
    }

    /// Only a complete CPU-painted scene replaces the pixels already on the window.
    func present<State>(_ frame: RenderFrame, runtime: Runtime<State>, to window: OpaquePointer) throws -> Bool {
        lastCopy = .unchanged
        let resized = target.width != frame.width || target.height != frame.height
        if resized {
            guard frame.width > 0, frame.height > 0,
                  !Win32LayeredOverlay.exceedsDibLimit((UInt32(clamping: frame.width), UInt32(clamping: frame.height))) else {
                lastFrame = .held
                if !isGpuPermanentlyFailed {
                    startGPU(window, required: true)
                }
                if isGpuPermanentlyFailed {
                    if !Self.loggedOversizedDibWithoutGPU {
                        Self.loggedOversizedDibWithoutGPU = true
                        RuneStandardIO.error("rune: \(frame.width) x \(frame.height) window exceeds CPU DIB cap with no usable GPU\n")
                    }
                }
                return false
            }
            target = CpuBootTarget(width: frame.width, height: frame.height)
            painter.forget()
        }
        if (!only || job != nil) && !isGpuPermanentlyFailed && !softwareDeferred { offerWarmFrame(frame) }
        let scene = CpuBootScene(frame: frame, smoothing: runtime.fontSmoothing,
                                 atlasResets: Int(clamping: runtime.textSystem.glyphAtlas.resets))
        let painted: CpuBootPainted
        let outcome: Win32CpuLastFrame
        do {
            painted = try painter.paint(scene, into: &target)
            outcome = .exact
        } catch let first as NeedsGpu {
            let state: CpuGpuState
            if let job {
                state = !job.deferred && rune_win_gpu_state(window) > 0 ? .handingOver : .building
            } else if isGpuPermanentlyFailed {
                state = .failed
            } else if softwareDeferred {
                state = .softwareDeferred
            } else {
                state = .waiting
            }
            var reason = scene.desktopReason(first)
            let policy = GpuAdapterPicker.envPolicy()
            let choice = Win32CpuHandover.needsGpuDecision(mode: mode, policy: policy, gpuState: state,
                                                          firstFrameReady: shownOnce, reason: reason) {
                let value = rune_win_dxgi_has_hardware_adapter()
                return value < 0 ? nil : value > 0
            }
            var decision = choice.policy
            var fallback: CpuBootPainted?
            if decision.paint == .paintDegraded {
                do {
                    fallback = try painter.paint(scene.degraded(), into: &target)
                    if choice.deferSoftwareNow { deferSoftwareGPU() }
                } catch let blocker as NeedsGpu {
                    reason = blocker
                    decision = mode.needsGpuPolicy(policy: policy, gpuState: state,
                                                   firstFrameReady: shownOnce, reason: reason)
                }
            }
            if state != .handingOver && (fallback == nil || decision.escalation == .gpuUnavailable ||
                decision.escalation == .escalateAllowSoftware) {
                runtime.reportNeedsGpu(reason, scene: scene, firstFrame: !shownOnce,
                                       waitsForGpu: state != .failed, escalation: decision.escalation)
            }
            switch decision.escalation {
            case .stayOnCpu, .gpuUnavailable: break
            case .probeHardwareOnly: startGPU(window, hardwareProbed: true)
            case .escalateAllowSoftware:
                if only || softwareDeferred { offerWarmFrame(frame) }
                startGPU(window, required: true)
            }
            guard let fallback else {
                lastFrame = .held
                return false
            }
            LaunchMarks.mark("cpu_first.degraded_paint")
            painted = fallback
            outcome = .degraded
        }
        runtime.cpuPaintOwners?.painted()
        let plan = painter.uploadPlan(painted, size: (UInt32(frame.width), UInt32(frame.height)))
        upload.prepare(visible: painted.rects, plan: plan)
        // Handovers and observers must see the final transfer before their
        // callback. The native side also keeps real exposes and resizes in
        // the painting turn, even if the scene itself was unchanged.
        let waitForPresentation = runtime.hasPendingAfterPresented || runtime.hasPendingFrameCaptures ||
            runtime.hasPendingSubtreeCaptures || runtime.hasPendingPresentConfirmations
        let allowAsync = shownOnce && !resized && !waitForPresentation &&
            (job == nil || rune_win_gpu_state(window) <= 0)
        let copied = upload.present(target, to: window, full: resized, allowAsync: allowAsync)
        lastCopy = WindowsCPUUpload.Outcome(rawValue: copied) ?? .unavailable
        if !lastCopy.accepted {
            lastFrame = .held
            painter.forget()
            // A failed GDI blit has already requested a full repaint. An
            // unavailable backing store needs a GPU target instead.
            if lastCopy == .unavailable { startGPU(window, required: true) }
            return false
        }
        if lastCopy.blitted { runtime.cpuPaintOwners?.didPresent() }
        runtime.recordPresentedDamageBounds(painted.rects)
        lastFrame = outcome
        shownOnce = true
        return true
    }
}
#endif
