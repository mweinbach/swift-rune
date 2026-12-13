import Foundation

// MARK: - `Frame::request_redraw` (`crates/rune/src/compose.rs`, `9975c7b2e`)

/// One-shot follow-up frame requests made by `CompositorFrame.requestRedraw()` during
/// `Compositor.render(frame:)` (`FrameState::compositor_redraw`).
///
/// Keyed by the frame object: hosts (via `AnyCompositor`) take the request right after the render
/// returns and keep drawing exactly one more frame without `Compositor.isAnimating` staying true.
internal enum CompositorRedrawRequests {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var requested: Set<ObjectIdentifier> = []

    static func request(_ frame: AnyObject) {
        _ = lock.withLock { requested.insert(ObjectIdentifier(frame)) }
    }

    static func isRequested(_ frame: AnyObject) -> Bool {
        lock.withLock { requested.contains(ObjectIdentifier(frame)) }
    }

    /// Consumes the request for `frame` (`FrameState::take_compositor_redraw`).
    @discardableResult
    static func take(_ frame: AnyObject) -> Bool {
        lock.withLock { requested.remove(ObjectIdentifier(frame)) != nil }
    }
}

extension CompositorFrame {
    /// Schedules one follow-up frame without keeping `Compositor.isAnimating` true
    /// (`Frame::request_redraw`, `9975c7b2e`).
    ///
    /// Use this inside `Compositor.render(frame:)` when the compositor needs exactly one more frame
    /// (for example, to finish a chunk of work or show a newly prepared resource) and wants the
    /// window to return to idle automatically after that frame instead of tracking a one-shot flag
    /// in `isAnimating`. For work finishing later on a background thread, keep `isAnimating` false
    /// and wake the window once with `Waker.wake()`.
    public func requestRedraw() {
        CompositorRedrawRequests.request(self)
    }

    /// Whether `requestRedraw()` was called during this frame's render
    /// (`FrameState::compositor_redraw_requested`).
    public var redrawRequested: Bool {
        CompositorRedrawRequests.isRequested(self)
    }

    /// Consumes this frame's one-shot redraw request; hosts call it once after `render(frame:)`
    /// and OR the result into the compositor's animating state (`frame::compositor::render`).
    @discardableResult
    public func takeRedrawRequest() -> Bool {
        CompositorRedrawRequests.take(self)
    }
}

// MARK: - `Frame::effects_unchanged` (`crates/rune/src/compose.rs`, `73a372dd6`)

extension CompositorFrame {
    /// Every effect slot of this frame paints what it painted in the last (`Frame::effects_unchanged`).
    ///
    /// With `Compositor.partialFrames`, the renderer's armed draw then redraws only the regions
    /// that changed and calls the effect hook only for slots that reach one. Call it before
    /// drawing, on frames where nothing a slot shows changed (a slot that moved or resized is
    /// redrawn where it was and is: its instance changed). Without `partialFrames` it does nothing.
    public func effectsUnchanged() {
        guard isActiveFrame, uiDrawCount == 0 else { return }
        #if canImport(CRuneGL)
        if openGLRenderer?.compositorAllowsDamage == true { openGLRenderer?.compositorEffectsUnchanged = true }
        #endif
        #if canImport(Metal) && canImport(QuartzCore)
        renderer?.effectsUnchanged()
        #endif
    }
}

// MARK: - `rune::shutdown_gpu` (`crates/rune/src/render/warmup.rs`, `9975c7b2e`)

/// Cancels any in-flight GPU warm-up (`prewarmGpu`, `warmGpu`, or a window GPU handover) and waits
/// with a bounded timeout (`WarmMachine.shutdownTimeoutSeconds`) for its worker to exit cleanly
/// (`rune::shutdown_gpu`).
///
/// Normal exits through `AppHandle.quit` or `Tx.quit` already drain GPU warm-up. Call this before
/// calling `exit(_:)` directly so driver `atexit` destructors never tear down underneath an active
/// GPU init thread.
///
/// Returns `true` when all background GPU warm-up work finished cleanly (or none was running), and `false` if it did not finish within the timeout.
@discardableResult
public func shutdownGpu(timeout: TimeInterval = WarmMachine.shutdownTimeoutSeconds) -> Bool {
    shutdownGpuOutcome(timeout: timeout) == .drained
}

/// Standalone hosts need the outstanding count for their process-exit diagnostic.
func shutdownGpuOutcome(timeout: TimeInterval = WarmMachine.shutdownTimeoutSeconds) -> WarmMachine.ShutdownOutcome {
    let timeout = timeout.isFinite ? max(0, timeout) : WarmMachine.shutdownTimeoutSeconds
    #if canImport(Metal)
    return WarmGpuCoordinator.shared.shutdownPrewarm(timeout: timeout)
    #elseif ((os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL) || os(Android)) && canImport(CRuneGL)
    let deadline = Date(timeIntervalSinceNow: timeout)
    var remaining = 0
    #if os(Linux) || os(Windows)
    if case .timedOut(let count) = OpenGLWarmup.shared.shutdownOutcome(timeout: timeout) { remaining += count }
    #endif
    remaining += GLProgramCache.shared.remainingDrains(until: deadline)
    return remaining == 0 ? .drained : .timedOut(remaining: remaining)
    #else
    return .drained
    #endif
}
