import Foundation
import RuneMotion
#if os(WASI) && RUNE_BROWSER_TEXT
import CRuneDesktopText
#endif

/// A per-canvas app session. A shared island is a normal Swift runtime
/// subscribed to the same state as the primary. Rendering, UI focus, wheel
/// state, atlases, media clocks and scheduling remain local to this canvas.
extension WebAppHost {
    func configureIslandOwner(_ owner: AppShared<State>, redrawKey: ((State) -> Int)? = nil) {
        if compositor == nil && runtime.playgroundHost == nil {
            runtime.webRedraw = WebRedrawFilter(key: redrawKey)
        }
        appShared = owner
        // A browser session never owns a desktop global shortcut backend,
        // including when this host runs inside a native test.
        webShortcuts = ShortcutGuard.attachWith(shared: owner, wake: runtime.waker, headless: false,
                                                connect: { _, _ in .failure(.unsupported) })
        runtime.linkPrimarySharedState(owner: owner, waker: runtime.waker)
    }

    func takePendingIslands() -> [PendingWebIsland] {
        var pending = canvasIslands
        canvasIslands.removeAll(keepingCapacity: true)
        guard let appShared else { return pending }
        for request in takeWebIslands(for: appShared) {
            let control = request.handle.inner
            let island = request.island
            let parent = self
            pending.append(PendingWebIsland(control: control, start: {
                if let reason = WebAppValidation.unsupportedReason(
                    compositor: parent.compositor != nil, playground: parent.runtime.playgroundHost != nil
                ) {
                    throw WebIslandError("cannot mount web island #\(control.canvasId): web shared-state islands do not support \(reason)")
                }
                return parent.startSibling(island)
            }, ownerClosing: {
                appShared.hasPendingClose || parent.wantsUnmount || parent.runtime.quitRequested
                    || parent.runtime.relaunchRequested || parent.runtime.closeWindowRequested
            }))
        }
        return pending
    }

    private func startSibling(_ island: WebIsland<State>) -> WebBrowserSession {
        let value = runtime.promoteToSharedState()
        let waker = Waker()
        let size = Vec2(InCanvas.dim(island.fallbackSize.x), InCanvas.dim(island.fallbackSize.y))
        let other = Runtime<State>(state: runtime.state, viewport: size, pixelScale: runtime.pixelScale,
                                   systemDark: runtime.systemDark, waker: waker,
                                   onKey: island.onKeyHandler, view: island.view)
        other.setWindowKey(island.canvasId)
        other.webRedraw = WebRedrawFilter(key: island.webRedrawKey)
        other.windowTitle = ""
        other.setWheelLine(runtime.wheelLine)
        other.setWheelGlide(runtime.wheelGlideEnabled)
        other.setWheelCurve(runtime.wheelCurve)
        other.setRevealFps(runtime.revealFps)
        other.turnScope = runtime.turnScope
        other.webModelAccess = runtime.webModelAccess
        other.linkSharedState(value, waker: waker)
        other.srgbBlend = runtime.srgbBlend
        other.motionNeedsCause = true
        other.onFocus = island.onFocusHandler
        other.onFocusExit = island.onFocusExitHandler
        other.fontSmoothing = runtime.fontSmoothing
        other.textDisplayPolicy = runtime.textDisplayPolicy
        var config = WebAppConfig(canvasId: island.canvasId, fitContentHeight: island.isFitContentHeight,
            transparent: island.isTransparent, clickThroughEmpty: island.isClickThroughEmpty,
            preserveHostFocus: island.preservesHostFocus)
        config.testIdAttribute = self.config.testIdAttribute
        config.webAutomation = self.config.webAutomation
        let host = WebAppHost(runtime: other, compositor: nil, config: config, requestedSize: size,
            followsSystemAppearance: followsSystemAppearance, forceReducedMotion: forceReducedMotion,
            cpuFirst: cpuFirst, gpuLossPolicy: gpuLossPolicy, mediaKeys: mediaKeysEnabled,
            onFrameDrawn: island.onFrameDrawnHandler)
        host.setKeepAwake(keepAwake.wanted)
        host.keepAwakeSource = { [other] in other.takeWindowKeepAwake() }
        host.canvasReady = island.onReadyHandler
        host.isInlineIsland = true
        return host.browserIslandSession()
    }

    func browserIslandSession() -> WebBrowserSession {
        #if os(WASI)
        runtime.waker.setCallback(appWakeGate.makeCallback {
            WASIEventLoop.wakeApp()
            return true
        })
        #if RUNE_BROWSER_TEXT
        for url in config.fontUrls { rune_browser_font_url(url, 0) }
        for url in config.lateFontUrls { WebApp.fontUrlNow(url) }
        #endif
        #endif
        return WebBrowserSession(self)
    }

    /// Latch deadlines against the initial clock, before the first drawable
    /// or asynchronous device setup. A false update can still schedule work.
    @discardableResult
    func drainStartupUpdates() -> Bool {
        guard let appShared, let webShortcuts else { return false }
        webShortcuts.drain()
        let applied = webShortcuts.withReceiving {
            let updates = appShared.takeStartupUpdates()
            for update in updates { _ = runtime.updateIf(at: runtime.currentTime, update) }
            return !updates.isEmpty
        }
        if applied { runtime.schedulePendingWakes(from: runtime.currentTime) }
        return applied
    }

    func takeWebAppUpdates(at now: Double) -> AppDrainedRequests<State>? {
        guard let appShared else { return nil }
        webShortcuts?.drain()
        let work = if let webShortcuts {
            webShortcuts.withReceiving { appShared.applyStateUpdates(to: runtime, at: now) }
        } else {
            appShared.applyStateUpdates(to: runtime, at: now)
        }
        if isInlineIsland, work.quit || work.relaunch || work.window == .close {
            wantsUnmount = true
        }
        return work
    }
}

extension TypedHostedWindowEntry {
    /// Inline independent windows have their own app state, request queue,
    /// policy, font list and renderer. A duplicate id fails this app only.
    @MainActor func pendingIsland(_ control: IslandControl) -> PendingWebIsland {
        let app = spec
        let window = handle
        let owner = app.appShared
        return PendingWebIsland(control: control, start: { [self] in
            try WebAppValidation.validateIslands(owner: owner,
                unsupportedWindowMode: app.windowless || app.onWindow != nil || app.onWindowReleased != nil,
                compositor: app.compositor != nil, playground: app.browserHasPlayground)
            guard !app.browserHasOverlays else {
                throw WebIslandError("attach web overlays to the primary app")
            }
            var config = app.browserConfig
            config.canvasId = control.canvasId
            config.fullViewport = false
            config.webDocument = false
            config.fitContentHeight = app.fitContentHeight
            config.transparent = app.options.transparent
            HeadlessRunner.registerFonts(app.appSpec.fonts)
            if let scheme = owner?.takeColorScheme() { setAppColorSchemeState(scheme) }
            #if DEBUG && os(WASI) && RUNE_BROWSER_TEXT
            if app.devStateHooks != nil, RuneWebReactor.enabled,
               let payload = WebDevState.takeStartupPayload(title: app.appSpec.title, canvasId: config.canvasId) {
                initialDevSnapshot = WebDevState.decodePayload(payload)
            }
            #endif
            let waker = Waker()
            let runtime = createRuntime(pixelScale: 1, systemDark: app.appSpec.dark ?? false,
                                        reducedMotion: false, waker: waker, browserSetup: app.appSpec.setup,
                                        browserStateSetup: app.appSpec.setupState)
            let host = WebAppHost(runtime: runtime, compositor: app.compositor, config: config,
                requestedSize: app.appSpec.size, followsSystemAppearance: app.appSpec.dark == nil,
                forceReducedMotion: false, cpuFirst: app.cpuFirst, gpuLossPolicy: app.gpuLossPolicy,
                mediaKeys: app.mediaKeys, onGpuFallback: app.onGpuFallback,
                onFrameDrawn: app.onFrameDrawn, reports: FrameReports.forSpec(app))
            host.devState = app.devStateHooks
            host.devStateTitle = app.appSpec.title
            if let owner {
                owner.connect(waker)
                owner.setVisible(true)
                host.configureIslandOwner(owner, redrawKey: app.webRedrawKey)
            }
            host.setKeepAwake(app.keepAwakeValue)
            host.keepAwakeSource = { [runtime] in runtime.takeWindowKeepAwake() }
            host.canvasReady = app.onReady
            host.canvasHandle = window
            host.isInlineIsland = true
            host.drainStartupUpdates()
            app.onCreated?(window)
            return host.browserIslandSession()
        }, reject: { message in
            owner?.setWindowError(message)
            window.markClosed(message)
            owner?.closeHost()
        }, closed: {
            window.markClosed()
            owner?.closeHost()
        }, ownerClosing: { owner?.hasPendingClose == true })
    }
}

extension WebIslandPage {
    @discardableResult
    func mount<State>(_ canvasId: String, app: App<State>, inline: Bool = false) throws -> IslandHandle {
        try WebAppValidation.validate(app)
        guard !app.hasAttachedOverlays else { throw WebIslandError("attach web overlays to the primary app") }
        let island = IslandHandle(canvasId: canvasId)
        let spec = AppWindowSpec.fromApp(canvasId, app).canvasId(canvasId)
        let root = AnyWindowSpec(spec)
        guard let host = root.nativeHostEntry as? any InCanvasHostable else {
            throw WebIslandError("browser window entry unavailable")
        }
        try enqueue(host.pendingIsland(island.inner), inline: inline)
        for child in RuneMultiWindow.flatten(app.childWindows) {
            if let entry = child.nativeHostEntry as? any InCanvasHostable, let pending = entry.canvasIsland {
                try enqueue(pending)
            }
        }
        return island
    }
}
