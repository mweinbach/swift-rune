import Foundation
import RuneMotion

/// All windows on one canvas share a browser device and timeline. Each keeps
/// its own strongly typed runtime, input state and GPU atlas generations.
@MainActor internal protocol InCanvasChild: AnyObject {
    var dark: Bool { get }
    var wantsRedraw: Bool { get }
    var livePending: Bool { get }
    var deadline: Double? { get }
    var cursor: Cursor { get }
    var autoscrollActive: Bool { get }
    func setAutoscrollEnabled(_ enabled: Bool)
    func setContent(_ rect: MotionRect, scale: Float)
    func environment(dark: Bool, reducedMotion: Bool)
    func visibility(_ visible: Bool)
    func trim(_ effect: WindowRestMachine.Effect, at now: Double) -> Bool
    func focus(_ focused: Bool)
    func leave()
    func cancel()
    func pointer(_ phase: TouchPhase, point: Vec2, button: PointerButton, pointerType: String,
                 mods: Mods, telemetry: PointerTelemetry?, at now: Double, isMac: Bool)
    func wheel(_ event: WheelEvent, point: Vec2, at now: Double)
    func key(code: String, key: String, mods: Mods, at now: Double) -> Bool
    func accepts(_ local: Vec2) -> Bool
    func hitRegions() -> [MotionRect]?
    func outsidePress(_ button: PointerButton) -> Bool
    func draw(at now: Double, srgbBlend: Bool, gpu: Bool, outlineGliding: Bool?) throws -> RenderFrame
    func submitted()
    func changes(canvas: Vec2, pointer: Vec2?, scale: Float, at now: Double) -> InCanvas.Changes
    func title(_ value: String)
    func colorScheme(_ value: ColorScheme)
    func systemChrome(_ value: SystemChrome)
    func landed()
    func canClose(requested: Bool) -> Bool
    func stop()
    func releaseAfterDeviceLoss(_ reason: String)
    func resetShaderStatuses()
    func reportShaderStatus(_ hash: UInt64, _ status: ShaderStatus)
    @MainActor func session() -> WebBrowserSession
}

@MainActor internal final class InCanvasClient<State>: InCanvasChild {
    let host: WebAppHost<State>
    private let shared: AppShared<State>?
    private let closeRequest: ((inout State, inout Tx) -> CloseResponse)?
    private let overlay: OverlayHandle<State>?
    private var overlayRegions: [MotionRect] = []
    @MainActor private var mountedSession: WebBrowserSession?

    init(host: WebAppHost<State>, shared: AppShared<State>? = nil,
         closeRequest: ((inout State, inout Tx) -> CloseResponse)? = nil,
         overlay: OverlayHandle<State>? = nil) {
        self.host = host
        self.shared = shared
        self.closeRequest = closeRequest
        self.overlay = overlay
        host.canvasParentOwned = true
        host.runtime.canvasParentOwned = true
        // Install field, popup and clipboard bridges before the first input.
        mountedSession = WebBrowserSession(host)
    }

    @MainActor func session() -> WebBrowserSession {
        if let mountedSession { return mountedSession }
        let session = WebBrowserSession(host)
        mountedSession = session
        return session
    }

    private var runtime: Runtime<State> { host.runtime }
    func resetShaderStatuses() { runtime.resetShaderStatuses() }
    func reportShaderStatus(_ hash: UInt64, _ status: ShaderStatus) {
        _ = runtime.syncShaderStatusesFrom { _, report in report(hash, status) }
    }
    func releaseAfterDeviceLoss(_ reason: String) {
        if let overlay { _ = overlay.pollTerminalGpuLoss() }
        shared?.setWindowError(reason)
        host.enterTerminalGpuLoss(reason)
        mountedSession?.discardGPUCache()
    }
    var dark: Bool { runtime.surfaceDark() }
    var livePending: Bool { runtime.livePending }
    var wantsRedraw: Bool {
        runtime.hasPendingInput || runtime.isAnimating || runtime.livePending || runtime.hasPendingCommit || runtime.isStale
            || host.compositor?.isAnimating == true || runtime.hasAfterPresentedAnswers
    }
    var deadline: Double? {
        [overlay?.wakeDeadline, runtime.wakeDeadline(), runtime.retainedPresentWakeDeadline].compactMap { $0 }.min()
    }
    var cursor: Cursor { runtime.currentCursor() }
    var autoscrollActive: Bool { runtime.autoscrollActive }
    func setAutoscrollEnabled(_ enabled: Bool) { runtime.setAutoscrollEnabled(enabled) }

    func setContent(_ rect: MotionRect, scale: Float) {
        _ = runtime.setWindowOrigin(Vec2(rect.x, rect.y))
        if runtime.viewport != rect.size || runtime.pixelScale != scale {
            _ = host.resize(cssSize: (rect.width, rect.height), reportedPixels: (0, 0), scale: scale)
            runtime.setViewport(rect.size, pixelScale: scale)
        }
    }

    func environment(dark: Bool, reducedMotion: Bool) {
        if host.followsSystemAppearance { runtime.systemDark = dark }
        runtime.reducedMotion = reducedMotion
    }

    func trim(_ effect: WindowRestMachine.Effect, at now: Double) -> Bool {
        if effect == .giveBackAll { return host.stepBrowserRest(.unseen, at: now) }
        return host.applyBrowserRest(effect, at: now)
    }

    func visibility(_ visible: Bool) {
        runtime.setLiveVisible(visible)
        if visible {
            host.browserPacing.reveal()
            runtime.markNeedsCommit()
        } else {
            host.enterCoveredCanvas(at: runtime.currentTime)
            host.clearTouchHandles()
            leave()
            cancel()
            runtime.cancelPopups()
            runtime.cancelAfterPresented()
            runtime.cancelFileDialogs(at: runtime.currentTime)
            runtime.cancelShares(at: runtime.currentTime)
        }
    }

    func focus(_ focused: Bool) {
        if !focused { host.clearTouchHandles() }
        if let overlay {
            overlay.deliverNativeFocus(focused, at: runtime.currentTime)
            return
        }
        guard runtime.windowFocused != focused else { return }
        if !focused { _ = runtime.keysLost(at: runtime.currentTime) }
        runtime.windowFocus(focused, at: runtime.currentTime)
    }

    func leave() { runtime.pointerLeave(at: runtime.currentTime) }
    func cancel() { runtime.cancelPointer(at: runtime.currentTime) }

    func pointer(_ phase: TouchPhase, point: Vec2, button: PointerButton, pointerType: String,
                 mods: Mods, telemetry: PointerTelemetry?, at now: Double, isMac: Bool) {
        runtime.dispatchModifiers(mods, at: now)
        host.handlePointer(phase, x: point.x, y: point.y, button: button, pointerType: pointerType, pointerID: telemetry?.id,
                           telemetry: telemetry, mods: mods, at: now, isMac: isMac)
    }

    func wheel(_ event: WheelEvent, point: Vec2, at now: Double) {
        guard let mapped = runtime.mapWindowPoint(point) else { return }
        runtime.wheelFromWindow(event, at: mapped, now: now)
    }

    func key(code: String, key: String, mods: Mods, at now: Double) -> Bool {
        host.handleKeyDown(code: code, key: key, mods: mods, at: now)
    }

    func hitRegions() -> [MotionRect]? {
        guard let overlay else { return nil }
        switch overlay.options.input.resolved(interactive: overlay.options.interactive) {
        case .none: return []
        case .regions: return overlayRegions
        case .all, .legacy: return nil
        }
    }

    func accepts(_ local: Vec2) -> Bool {
        hitRegions()?.contains(where: { InCanvas.contains($0, local) }) ?? true
    }

    func outsidePress(_ button: PointerButton) -> Bool { overlay?.deliverOutsidePress(button) ?? false }

    func draw(at now: Double, srgbBlend: Bool, gpu: Bool, outlineGliding: Bool?) throws -> RenderFrame {
        runtime.srgbBlend = srgbBlend
        if gpu, let outlineGliding { runtime.setOutlineGliding(outlineGliding) }
        runtime.setRendererKind(gpu ? .gpu : .cpu)
        runtime.residentCacheTracker.clear()
        if let overlay {
            let frame = try overlay.canvasFrame(at: now) { try host.renderGPUFrame(at: now, stagingCPU: true) }
            overlayRegions = runtime.overlayInteractiveRegions()
            return frame
        }
        return try host.renderGPUFrame(at: now, stagingCPU: true)
    }

    func submitted() {
        let submitted = host.submitStagedCanvas()
        if overlay != nil { runtime.deliverAfterPresentedAnswers(at: runtime.currentTime) }
        runtime.recordPresentedDamageWhole("whole")
        host.finishDrawnCanvas(submitted: submitted)
    }

    func changes(canvas: Vec2, pointer: Vec2?, scale: Float, at now: Double) -> InCanvas.Changes {
        var result = InCanvas.Changes()
        result.take(shared?.applyStateUpdates(to: runtime, at: now))
        result.focus = runtime.takeFocusWindow()
        result.opened = runtime.takePendingSharedWindows()
        if let overlay {
            result.overlay = overlay.canvasChanges(canvas: canvas, pointer: pointer, scale: scale, at: now)
            return result
        }
        if let anchor = runtime.takeResizeAnchor() {
            result.commands.append(.extended(.setResizeAnchor(anchor)))
        }
        if let limits = runtime.takeWindowSizeLimits() {
            result.commands.append(.extended(.setSizeLimits(.init(min: limits.min, max: limits.max))))
        }
        if let aspect = runtime.takeWindowAspectRatio() {
            result.commands.append(.extended(aspect.map { .setAspectRatio(width: $0.0, height: $0.1) } ?? .clearAspectRatio))
        }
        if let frame = runtime.takeWindowFrameRequest() { result.commands.append(.handle(.setFrame(frame))) }
        if runtime.takeTitlebarAction() == .drag { result.commands.append(.drag) }
        let requested = runtime.takeUserCloseRequest()
        if runtime.quitRequested || runtime.relaunchRequested {
            result.quit = true
            runtime.clearShellRequests()
        } else if runtime.closeWindowRequested {
            runtime.clearShellRequests()
            result.commands.append(.handle(.close))
        } else if requested { result.commands.append(.userClose) }
        runtime.refuseUserPresence()
        return result
    }

    func title(_ value: String) { runtime.windowTitle = value }
    func colorScheme(_ value: ColorScheme) { _ = runtime.setColorScheme(value) }
    func systemChrome(_ value: SystemChrome) { runtime.setSystemChrome(value) }
    func landed() { runtime.noteHeadlessFrameLanded() }

    func canClose(requested: Bool) -> Bool {
        if requested, let closeRequest {
            var decision: CloseResponse = .close
            runtime.update(at: runtime.currentTime) { s, tx in decision = closeRequest(&s, &tx) }
            guard decision == .close || runtime.closeWindowRequested else { return false }
        }
        runtime.clearShellRequests()
        let allowed = runtime.dispatchClose(at: runtime.currentTime)
        runtime.clearShellRequests()
        return allowed
    }

    func stop() {
        if let overlay { overlay.close() }
        runtime.cancelPointer(at: runtime.currentTime)
        runtime.cancelPopups()
        runtime.cancelAfterPresented()
        runtime.cancelFileDialogs(at: runtime.currentTime)
        runtime.cancelShares(at: runtime.currentTime)
        runtime.cancelUserPresence()
        runtime.unlinkSharedState()
        runtime.presentShutdown()
        runtime.waker.setCallback {}
    }
}
