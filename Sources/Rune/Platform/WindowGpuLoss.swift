import Foundation

enum LostSurfaceAction: Sendable, Equatable {
    case healthy, recover, latchTerminal, recreateSurfaceSameDevice
}

func decideLostSurface(_ policy: GpuLossPolicy, latchFailed: Bool,
                       gpuLost: Bool, surfaceMissing: Bool) -> LostSurfaceAction {
    switch policy {
    case .recover: return gpuLost || surfaceMissing ? .recover : .healthy
    case .terminal:
        if latchFailed || gpuLost { return .latchTerminal }
        return surfaceMissing ? .recreateSurfaceSameDevice : .healthy
    }
}

enum HandoverFailureAction: Sendable, Equatable {
    case retryOrStayOnCpu(retry: Bool)
    case latchTerminal
}

func decideHandoverFailure(_ policy: GpuLossPolicy, tries: Int, maxTries: Int) -> HandoverFailureAction {
    policy == .terminal ? .latchTerminal : .retryOrStayOnCpu(retry: tries < maxTries)
}

/// A lost Wayland surface can have an outstanding frame callback that will
/// never fire. Recover at turn end only when retrying a visible GPU window.
func recoveryPaintEligible(wayland: Bool, life: WindowLife, recover: Bool, cpuDraws: Bool,
                           exiting: () -> Bool, due: () -> Bool, minimized: () -> Bool = { false }) -> Bool {
    wayland && life.isUncovered && recover && !cpuDraws && !exiting() && due() && !minimized()
}

enum LatchedWakeAction: Sendable, Equatable {
    case drainApp, closeOrHide, nonGpuShell, drop

    static func classify(_ request: WindowHandleRequest) -> Self {
        switch request {
        case .close, .hide: .closeOrHide
        case .focus, .setPosition, .setAlwaysOnTop, .setOuterFrame, .zoom, .center, .setTitle,
             .setTaskbar, .flash, .requestAttention, .opacity, .bindOpacity: .nonGpuShell
        case .open, .show, .minimize, .resize, .setFrame, .setClickThrough, .setTransparent: .drop
        }
    }
}

/// Host-owned GPU failure state. Hook delivery publishes the first reason
/// before waking the application's thread. Resource release is then gated
/// on returning the live texture to its presentation surface.
final class WindowGpuLoss {
    let policy: GpuLossPolicy
    let terminal: TerminalLoss
    private weak var tracker: GpuDeviceTracker?
    private var registration: GpuLossRegistration?

    init(policy: GpuLossPolicy) {
        self.policy = policy
        terminal = TerminalLoss(policy: policy)
    }

    var failed: Bool { terminal.isFailed }
    var reason: String? { terminal.reason }
    var recoverArmed: Bool { policy == .recover && registration?.active == true }

    func attach<State>(to tracker: GpuDeviceTracker?, shared: AppShared<State>?,
                       handle: WindowHandle, waker: Waker) {
        disconnect()
        self.tracker = tracker
        tracker?.installSurfaceErrorPolicy()
        if policy == .terminal, let shared {
            shared.setGpuLossPolicy(policy)
            if let latch = shared.gpuLossLatch { terminal.setLatch(latch) }
        }
        if let latch = terminal.latch {
            latch.rearm()
            terminal.connectWake { [weak shared, weak handle] reason in
                shared?.setWindowError(reason)
                handle?.setFailure(reason)
                waker.wake()
            }
            registration = tracker?.attachTerminalLatch(latch)
        } else {
            registration = tracker?.registerRecoverWake(waker)
        }
        if let tracker, !tracker.isLost { Diagnostic.resetCode(.gpuDeviceLost) }
    }

    func disconnect() {
        registration?.cancel()
        registration = nil
        terminal.disconnectWake()
        terminal.prepareCleanDrop()
        tracker = nil
    }

    func latch(_ kind: GpuFailureKind, reason: String) {
        terminal.record(tracker: tracker, kind: kind, reason: reason)
    }

    func pollLoss() -> Bool { terminal.sample(tracker: tracker) }
    func textureAcquired() { terminal.noteTextureAcquired() }

    /// True once, on the host thread where it is safe to tear down resources.
    func enterTeardown() -> Bool {
        guard failed, !terminal.hasEntered, terminal.lossNoticed() else { return false }
        return !terminal.enter()
    }

    func textureReleased() -> Bool {
        guard terminal.textureReleased(), failed else { return false }
        return !terminal.enter()
    }

    deinit { disconnect() }
}

extension Runtime {
    /// A terminal host remains closable on its last displayed frame. Its
    /// command queue can still be polled, but no request may wait forever
    /// for an input release, a present or an IME event from that surface.
    func windDownTerminalGpu(_ reason: String) {
        let now = currentTime
        setLiveVisible(false, at: now)
        cancelTimerFrame()
        cancelPopups()
        refuseFileDialog(reason, at: now)
        cancelShares(at: now)
        cancelUserPresence()
        cancelFrameCaptures(.deviceLost)
        cancelAllSubtreeCaptures(reason)
        discardPresentations()
        setKeyModifierState(KeyModifierState())
        cancelPointer(at: now)
        _ = pointerLockLost(at: now)
        _ = finishComposition(at: now)
        keysLost(at: now)
        releaseInputHold()
        setGpuResourcesHosted(false)
        setCaptureHosted(false)
    }

    /// The first attempt may already have consumed every upload. Requeue
    /// bitmap rows, analytic mask jobs and image slots, even when the next
    /// renderer happens to use exactly the same device and target format.
    func cpuTakesAtlasesBack() {
        resetShaderStatuses()
        let atlas = textSystem.glyphAtlas
        atlas.setBacking(.cpu)
        CpuBoot.attachText(atlas)
        invalidateDeviceAtlases()
        atlas.withOutlineStore { _ = $0.setBacking(.cpu) }
    }

    private func invalidateDeviceAtlases() {
        let atlas = textSystem.glyphAtlas
        let needsRepaint = !residentCacheTracker.isEmpty || atlas.withOutlineStore { !$0.hasFullCPUTexels }
        atlas.refillGPUMasks()
        atlas.invalidateOutlines()
        atlas.invalidate()
        imagePacker.invalidate()
        if needsRepaint {
            residentCacheTracker.replaceAll(with: [:])
            markNeedsCommit()
        }
    }

    /// Renderer resources can only be discarded after releasing the
    /// drawable. Keep a terminal validation error local to this window.
    func clearGpuLoss(_ renderer: (any PoseRenderer)?, handle: WindowHandle?, lostEpoch: UInt64?) {
        setRenderTier(nil)
        resetShaderStatuses()
        retainedPresentDeviceLost(renderer)
        discardPresentations()
        invalidateDeviceAtlases()
        setGpuResidency(nil)
        setGpuResourceUsage(nil)
        handle?.syncGpuSnapshots(nil, usage: nil)
        if let lostEpoch { purgeLostDeviceEpoch(lostEpoch) }
    }
}
