import Foundation

#if os(Android)
import CRuneAndroid
#endif

extension Runtime {
    /// The down and sub-slop phases can wake the UI before a pan actually starts.
    var touchGestureActive: Bool {
        if case .twoFinger = sync2921.touchMultiPhase { return true }
        if sync2921.activeEdgeDrag?.started == true || activeDrag?.movedBeyondSlop == true ||
            longPress.active != nil || activeDragOut != nil { return true }
        switch slice2State.touchFinger?.mode {
        case .pan, .drag, .selectDrag: return true
        default: return false
        }
    }
}

/// One presentation history per attached Android page. A candidate is only
/// promoted by the EGL swap callback. A skipped or failed swap cannot install it.
@MainActor
final class AndroidFrameAdmission {
    private var presented: SettledWindowFrame?
    private var pending: SettledWindowFrame?
    private(set) var skipped = false

    #if os(Android)
    let performance = AndroidPerfHint()
    #endif

    func reset() {
        pending = nil
        presented = nil
        skipped = false
        #if os(Android)
        performance.suspend()
        #endif
    }

    func swapped() {
        guard !skipped else { return }
        presented = pending
        pending = nil
    }

    /// Called after the normal runtime step, so input and delayed work are
    /// delivered even when their final paint matches the displayed pixels.
    func unchanged<State>(
        frame: RenderFrame, runtime: Runtime<State>, surface: PresentedSurface,
        surfacePresented: Bool, hasCompositor: Bool, gpuLost: Bool,
        stepAnimating: Bool, asyncPipelinesPending: Bool, shaderStatusesChanged: Bool
    ) -> Bool {
        skipped = false
        pending = nil
        guard !hasCompositor, !gpuLost, !stepAnimating, !asyncPipelinesPending,
              !shaderStatusesChanged, !runtime.isStale, !runtime.hasPullVideoSurface,
              !runtime.hasUncompositedRetainedFrame, !runtime.hasBusyRetainedLayers,
              !runtime.hasDirtyVersionedShape(), !runtime.companions.coldTrim,
              let current = runtime.restingWindowFrame(frame, surface: surface) else {
            presented = nil
            return false
        }
        if AndroidSurfaceGuard.canSkipUnchangedBeforeAcquire(surfacePresented: surfacePresented, hasCompositor: hasCompositor, gpuLost: gpuLost),
           current == presented {
            current.restoreUnchangedUpload(since: presented)
            skipped = true
            return true
        }
        // A failed acquisition or swap must redraw before any further skips.
        pending = current
        presented = nil
        return false
    }

    #if canImport(CRuneGL)
    /// EGL acquires its next back buffer lazily. Keep all calls that write
    /// that buffer, submit GPU timing queries, or answer captures after the gate.
    func render<State>(on renderer: PortableGLRenderer, runtime: Runtime<State>,
                       compositor: AnyCompositor<State>?, at time: Double,
                       displayHz: () -> Float = { 0 }) throws {
        runtime.setCaptureHosted(true)
        renderer.setFrameWake(runtime.waker)
        let start = ProcessInfo.processInfo.systemUptime
        #if os(Android)
        performance.start(at: start, displayHz: displayHz)
        let wasPresented = rune_android_frame_can_skip() != 0
        let swap = UInt64(UInt(bitPattern: rune_android_frame_window()))
        #else
        let wasPresented = presented != nil
        let swap: UInt64 = renderer.compositorDeviceKey.rawValue
        #endif
        let frame = renderer.frame(runtime, at: time)
        let updateMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let refreshed = renderer.takeElementShaderRefresh()
        let statusesChanged = runtime.syncShaderStatusesFrom(renderer.syncElementShaderStatuses)
        let surface = PresentedSurface(swap: swap, hasAlpha: runtime.windowEffects.transparent)
        if unchanged(frame: frame, runtime: runtime, surface: surface, surfacePresented: wasPresented,
                     hasCompositor: compositor != nil, gpuLost: renderer.gpuTracker.isLostOrTerminalFailed,
                     stepAnimating: runtime.isAnimating, asyncPipelinesPending: renderer.asyncPipelinesPending,
                     shaderStatusesChanged: refreshed || statusesChanged) {
            #if os(Android)
            rune_android_frame_unchanged()
            #endif
            return
        }

        let activity = frame.compositorActivity(compositor)
        func draw() throws {
            try renderer.draw(frame, compositor: compositor, runtime: runtime, at: time,
                              updateMilliseconds: updateMS, activity: activity)
        }
        do {
            #if os(Android)
            try performance.timeGPU(on: renderer, draw)
            performance.complete(since: start)
            #else
            try draw()
            #endif
        } catch {
            pending = nil
            throw error
        }
        if renderer.asyncPipelinesPending || renderer.gpuTracker.isLostOrTerminalFailed { pending = nil }
        runtime.capturePresentedGL(frame, resolve: renderer.resolver)
        runtime.recordPresentedDamage(activity.presentedDamage(renderer.presentedDamageRects()))
    }
    #endif
}
