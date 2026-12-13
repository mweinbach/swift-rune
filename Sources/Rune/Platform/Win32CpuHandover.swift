// Windows CPU-first → GPU handover frame policy (`window/win32/handover.rs`, upstream 258773639).
//
// While a CPU-first window hands over to the GPU (`SurfaceMode::HandingOver`), the GPU already exists
// and draws the same frame into its uncommitted DirectComposition visual before committing within a
// frame or two. A `NeedsGpu` frame during that window keeps the previous CPU frame instead of
// flashing degraded pixels (such as blank compositor effect slots), and the drift count that compares
// the last CPU frame with the GPU's same frame only runs when the CPU painted that frame exactly.

/// Outcome of the most recent CPU `prepare_render` attempt (`handover::CpuLastFrame`, 258773639).
public enum Win32CpuLastFrame: Sendable, Equatable, Hashable {
    /// No frame painted yet.
    case none
    /// Painted the current frame exact (non-degraded).
    case exact
    /// Painted the current frame in degraded fallback mode (`Scene::degraded(true)`).
    case degraded
    /// Kept the previous frame (`KeepPreviousFrame`, `WaitForGpu`, or the DIB cap during
    /// handover): the DIB holds an earlier scene than the one the GPU drew.
    case held
}

/// How `prepare_render` handles a `NeedsGpu` error from `CpuPainter` (`handover::NeedsGpuFrameAction`).
public enum Win32NeedsGpuFrameAction: Sendable, Equatable, Hashable {
    /// Frame 1 stays cloaked until the GPU can draw it.
    case waitForGpu
    /// Mid-session degradable frames paint live without their GPU-only modifier.
    case paintDegraded
    /// Non-degradable features, and any `NeedsGpu` frame while handing over, keep the previous
    /// CPU frame until the GPU commits.
    case keepPreviousFrame
}

/// Pure Windows CPU-first handover policy (`window/win32/handover.rs`).
public enum Win32CpuHandover {
    /// A confirmed software-only adapter can paint a cosmetic first frame
    /// immediately. Unknown probe results leave hardware discovery enabled.
    static func needsGpuDecision(mode: CpuFirst, policy: GpuFallbackPolicy, gpuState: CpuGpuState,
                                 firstFrameReady: Bool, reason: NeedsGpu,
                                 probe: () -> Bool?) -> (policy: NeedsGpuPolicy, deferSoftwareNow: Bool) {
        let deferNow = reason.isCosmeticModifier && gpuState == .waiting &&
            mode == .auto && policy == .automatic && probe() == false
        let effective: CpuGpuState = deferNow ? .softwareDeferred : gpuState
        return (mode.needsGpuPolicy(policy: policy, gpuState: effective,
                                    firstFrameReady: firstFrameReady, reason: reason), deferNow)
    }

    public enum IdleHandover: Equatable, Sendable {
        case skip
        case deferSoftware
        case start(deferSoftware: Bool)
    }

    /// Keep the public start decision source-compatible. The host also
    /// needs a hint about the presentation path when only WARP is present.
    struct IdlePlan: Sendable, Equatable {
        let action: IdleHandover
        var directWarpHwnd = false
    }

    static func idlePlan(mode: CpuFirst, policy: GpuFallbackPolicy,
                         readyAndDue: Bool, probe: () -> Bool?) -> IdlePlan {
        guard mode.gpuOwed(readyAndDue: readyAndDue) else { return .init(action: .skip) }
        guard policy == .automatic && (mode == .auto || mode == .gpu) else {
            return .init(action: .start(deferSoftware: false))
        }
        let hardware = LaunchMarks.timed(("startup.dxgi_probe.begin", "startup.dxgi_probe.end"), probe)
        LaunchMarks.spanNote("startup.dxgi_probe",
            hardware.map { $0 ? "hardware" : "software_only" } ?? "unavailable")
        if mode == .gpu {
            return .init(action: .start(deferSoftware: false), directWarpHwnd: hardware == false)
        }
        return .init(action: hardware == false ? .deferSoftware : .start(deferSoftware: true))
    }

    /// A failed probe leaves classification to the actual prepared device.
    public static func idleHandover(mode: CpuFirst, policy: GpuFallbackPolicy,
                                    readyAndDue: Bool, probe: () -> Bool?) -> IdleHandover {
        idlePlan(mode: mode, policy: policy, readyAndDue: readyAndDue, probe: probe).action
    }

    /// An idle build may wait for the CPU entrance animation to settle, but
    /// only for one second from the first ready notification. A required
    /// feature always promotes immediately, including during this wait.
    static func shouldDeferQuietWait(ready: Bool, animating: Bool, urgent: Bool,
                                     now: Double, readySince: Double) -> Bool {
        ready && animating && !urgent && now < readySince + quietWait
    }

    static let quietWait: Double = 1

    static let nudgeEvery: Double = 0.1
    static let finishLimit: Double = 5

    enum WaitingTurn: Equatable, Sendable {
        case fail, resume, nudge, wait
    }

    /// The CPU still paints while WGL or DXGI waits for an uncommitted
    /// visual. User input pauses the timeout until that input is shown.
    static func waitingTurn(now: Double, since: Double, nudged: Double?, paused: Bool,
                            inputPending: Bool) -> WaitingTurn {
        if paused {
            if !inputPending && now >= since + quietWait { return .resume }
        } else if now >= since + finishLimit {
            return .fail
        }
        return now < (nudged ?? since) + nudgeEvery ? .wait : .nudge
    }

    static func softwareRenderer(_ name: String) -> Bool {
        name.lowercased().contains("gdi generic")
            || GpuFallbackChain.isSoftwareAdapter(backend: "gl", deviceType: .other, name: name)
    }

    /// How `prepare_render` handles a `NeedsGpu` error (`handover::needs_gpu_frame_action`).
    ///
    /// While handing over (`handingOver == true`) the GPU draws this same frame into its
    /// uncommitted visual, so even a degradable frame keeps the previous CPU frame (258773639).
    public static func needsGpuFrameAction(
        firstFrameReady: Bool,
        handingOver: Bool,
        reason: NeedsGpu
    ) -> Win32NeedsGpuFrameAction {
        if !firstFrameReady { return .waitForGpu }
        if reason.isDegradable && !handingOver { return .paintDegraded }
        return .keepPreviousFrame
    }

    /// What `prepare_render` records for a `NeedsGpu` frame handled with `action`.
    public static func lastFrame(after action: Win32NeedsGpuFrameAction, degradedPainted: Bool) -> Win32CpuLastFrame {
        switch action {
        case .paintDegraded: degradedPainted ? .degraded : .held
        case .waitForGpu, .keepPreviousFrame: .held
        }
    }

    /// Whether `hand_over_if_done` should count drift against the last CPU buffer
    /// (`handover::should_count_drift`): only when a CPU frame was copied to the window and painted
    /// the same scene exact (neither a degraded fallback nor an earlier held frame).
    public static func shouldCountDrift(shownCopied: Bool, lastFrame: Win32CpuLastFrame) -> Bool {
        shownCopied && lastFrame == .exact
    }

    /// Why no drift was counted when the GPU read back a frame (`handover/host.rs`).
    public static func driftSkipReason(_ lastFrame: Win32CpuLastFrame) -> String {
        switch lastFrame {
        case .held: "the CPU held its previous frame for the GPU"
        case .degraded: "the last CPU frame painted degraded"
        case .none, .exact: "the CPU showed no frame (the first needed the GPU)"
        }
    }

    /// The `cpu boot drift` log line for a readback with nothing to count (`handover/host.rs`).
    public static func driftSkipMessage(_ lastFrame: Win32CpuLastFrame) -> String {
        "rune: cpu boot drift: none to count, \(driftSkipReason(lastFrame))"
    }

    /// Whether a frame over the CPU DIB cap un-pauses a paused handover so the GPU keeps building
    /// (`cpu_frame.rs::prepare_render`, 258773639): the CPU can't paint it, so the GPU must.
    public static func dibCapResumesHandover(handingOver: Bool, paused: Bool) -> Bool {
        handingOver && paused
    }
}
