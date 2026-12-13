import Foundation
import RuneMotion
import RuneRef

#if os(macOS)
import AppKit
import QuartzCore

/// macOS AppKit + Metal application host called by `RuneApp.run(spec)`.
public enum MacOSApp {
    @MainActor
    public static func run<State>(_ spec: AppSpec<State>, parsed: ToolingArgs) throws {
        var wrapped = App<State>(
            title: spec.title,
            size: spec.size,
            minSize: spec.minSize,
            dark: spec.dark,
            state: spec.makeState(),
            view: spec.view
        )
        wrapped.sceneRegistry = spec.sceneRegistry
        wrapped.fontData = spec.fonts
        wrapped.fontFamilies = spec.families
        wrapped.familyFeatureDefaults = spec.familyFeatureDefaults
        wrapped.setupHook = spec.setup
        wrapped.setupStateHook = spec.setupState
        wrapped.pollHook = spec.poll
        wrapped.onClockChangeHook = spec.onClockChange
        wrapped.turnHooks = spec.turnHooks
        wrapped.onKeyHook = spec.onKey
        wrapped.srgbBlendEnabled = spec.srgbBlend
        wrapped.maxNativeMaterialsValue = spec.maxNativeMaterials
        try run(wrapped, parsed: parsed, onFileDrop: spec.onFileDrop, onFileDropPhase: spec.onFileDropPhase)
    }

    @MainActor
    public static func run<State>(_ appBuilder: App<State>, parsed: ToolingArgs) throws {
        try run(appBuilder, parsed: parsed, onFileDrop: appBuilder.specFileDrop,
                onFileDropPhase: appBuilder.specFileDropPhase)
    }

    @MainActor
    private static func run<State>(
        _ appBuilder: App<State>,
        parsed: ToolingArgs,
        onFileDrop: ((inout State, [URL], inout Tx) -> Void)?,
        onFileDropPhase: ((inout State, FileDropPhase, inout Tx) -> Void)?
    ) throws {
        ReadySignal.runStarts()
        RelaunchController.waitForPrevious()
        WarmGpuCoordinator.shared.reopenPrewarm()
        defer { RuneStartup.shutdownWindowGPU() }
        defer { Clipboard.shutdownNative() }
        let launch = DesktopLaunchConfig(app: appBuilder)
        let activation = launch.activation(inspectBackground: parsed.inspectBackground && parsed.inspectSocket != nil)
        let startup = try MacOSLaunch(config: launch, activation: activation)
        defer { startup.finish() }
        DesktopPointerHub.shared.begin()
        defer { DesktopPointerHub.shared.shutdown() }
        if launch.prewarm {
            MacCPUWindow.prewarmIfNeeded(mode: appBuilder.cpuFirstMode, policy: appBuilder.gpuLossPolicyValue,
                                        externalGPU: appBuilder.externalGpuValue)
        }
        MediaPlaybackGate.enable()
        let windowScript = try WindowScriptPlayback.open(parsed, key: "main")
        HeadlessRunner.registerFonts(appBuilder.fontData)

        var initTx = Tx()
        // `App::into_parts` (`da870c76f`): `sceneHover`/`sceneFocus` apply after the first layout.
        var (initialState, initialSceneSetup, sceneWindows) = withSceneSetupWindows { () -> State in
            var s = PerfLaunch.initialize(appBuilder.makeState)
            if let sceneName = parsed.sceneName, let applyScene = appBuilder.sceneRegistry[sceneName] {
                applyScene(&s, &initTx)
            }
            return s
        }
        // Desktop dev-restart handoff (`App.devState`, `RUNE_DEV_STATE_FILE`, `51014376e`):
        // consumed once right after `init`, before `setup` and the first `view`.
        let devStatePath = DevStateDesktopHandoff.begin(
            hooks: appBuilder.devStateHooks,
            windowKey: appBuilder.title,
            state: &initialState
        )

        let requestedSize = parsed.viewportOverride ?? appBuilder.size
        // `RUNE_OPEN_INACTIVE`: a tool's launch (an accessibility probe, a capture) leaves the
        // user's focus and keyboard where they are, as `App::open_inactive` does (#962).
        let openInactive = activation.inactive || appBuilder.macosWindowValue.nonactivatingPanel
        let app = try startup.application()
        if let scheme = appBuilder.sharedHandle.shared.takeColorScheme() {
            setAppColorSchemeState(scheme)
            MacOSAppearanceBridge.applyApp(scheme, to: app)
        }
        let inspector = try MacOSInspectionHost.start(parsed, accessory: launch.accessory)
        defer { inspector?.shutdown() }
        ServiceInbox.shared.prepare(appBuilder.serviceMessages, glue: MacOSServices.shared)
        defer { ServiceInbox.shared.shutdown(glue: MacOSServices.shared) }
        app.setActivationPolicy(activation.activationPolicy)
        RuneDefaultMacMenus.prepareLaunch(app, activation: activation, standard: appBuilder.usesStandardMenus)
        defer { RuneDefaultMacMenus.cancelLaunch() }

        let respectSystemAppearance = (parsed.darkOverride == nil && appBuilder.dark == nil)
        let sysDark: Bool = {
            if let d = parsed.darkOverride { return d }
            if let d = appBuilder.dark { return d }
            return MacOSAppearanceBridge.systemDark(app)
        }()

        let waker = Waker()
        let runtime = Runtime<State>(
            state: initialState,
            viewport: requestedSize,
            pixelScale: Float(NSScreen.main?.backingScaleFactor ?? 2.0),
            systemDark: sysDark,
            reducedMotion: parsed.reducedMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            waker: waker,
            onKey: appBuilder.onKeyHook,
            view: appBuilder.view
        )
        runtime.seedWindowAppearance(appBuilder.colorSchemeValue, override: parsed.darkOverride)
        if parsed.allowsAsyncSystemFallbacks { runtime.enableAsyncSystemFallbacks() }
        runtime.setMediaKeys(appBuilder.mediaKeysEnabled)
        runtime.setInputDispatch(keyboard: appBuilder.keyboardDispatchMode, pointer: appBuilder.pointerDispatchMode)
        if let strictKeys = appBuilder.strictKeysOverride { runtime.setStrictKeys(strictKeys) }
        runtime.configureDesktopWindow(appBuilder, key: "main", resizeEdges: appBuilder.resizeEdgesValue,
            borderless: appBuilder.windowOptionsValue.borderless || appBuilder.chromeStyle.borderless)
        runtime.windowTitle = appBuilder.title
        runtime.registeredScenes = appBuilder.sceneRegistry
        runtime.mergeSceneSetup(initialSceneSetup)
        runtime.recordEvents = false
        runtime.urlOpener.headless = false
        runtime.srgbBlend = WindowSurfaceFormat.metal(wideColor: appBuilder.wideColorEnabled,
            blend: appBuilder.wideColorBlendValue, srgbBlend: appBuilder.srgbBlendEnabled)
            .effectiveSrgbBlend(appBuilder.srgbBlendEnabled)
        runtime.fontSmoothing = parsed.fontSmoothing ?? appBuilder.fontSmoothingMode
        runtime.setWheelLine(appBuilder.wheelLinePoints)
        runtime.setWheelGlide(appBuilder.wheelGlideEnabled)
        runtime.setWheelCurve(appBuilder.wheelCurveSetting)
        runtime.textDisplayPolicy = parsed.applyingTextDisplayOverrides(to: appBuilder.textDisplayPolicyValue)
        if let explicitDisplay = appBuilder.displayRenderingInfoValue {
            _ = runtime.setDisplayRenderingInfo(explicitDisplay)
        }
        runtime.poll = appBuilder.pollHook
        runtime.onWindowEvent = appBuilder.onWindowEventHook
        runtime.installPointerMap(appBuilder.pointerMapHook)
        if let keymap = appBuilder.initialKeymap { runtime.setKeymap(keymap) }
        runtime.onEdrHeadroom = appBuilder.onEdrHeadroomHook
        runtime.edrHasCompositor = appBuilder.compositorValue != nil
        runtime.edrWideColor = appBuilder.wideColorEnabled
        runtime.setMaxNativeMaterials(appBuilder.maxNativeMaterialsValue)
        runtime.gpuLossPolicy = appBuilder.gpuLossPolicyValue
        runtime.onKeyCapture = appBuilder.onKeyCaptureHook
        runtime.onKeyUpCapture = appBuilder.onKeyUpCaptureHook
        runtime.installPopupMenus(from: appBuilder)
        runtime.onFocus = appBuilder.onFocusHook
        runtime.onModifiers = appBuilder.onModifiersHook
        runtime.onVisibility = appBuilder.onVisibilityHook
        runtime.onNetworkChange = appBuilder.onNetworkChangeHook
        runtime.setOnClockChange(appBuilder.onClockChangeHook)
        runtime.onBackGesture = appBuilder.onBackGestureHook
        runtime.onMagicTap = appBuilder.onMagicTapHook
        runtime.onIme = appBuilder.onImeHook
        runtime.onClose = appBuilder.onCloseHook
        runtime.onRest = appBuilder.onRestHook
        runtime.onMemoryWarning = appBuilder.onMemoryWarningHook
        runtime.onActiveTrim = appBuilder.onActiveTrimHook
        runtime.trimHeapAtRest = appBuilder.trimHeapAtRestEnabled
        runtime.trimCHeapAtRest = appBuilder.trimCHeapAtRestEnabled
        runtime.onClipboardChange = appBuilder.onClipboardChangeHook
        runtime.serviceHandlers = appBuilder.serviceHandlers
        runtime.onQuit = appBuilder.onQuitHook
        runtime.turnScope = appBuilder.turnScopeHook
        runtime.motionNeedsCause = true
        runtime.turnHooks = appBuilder.turnHooks
        runtime.setSharedWindowSettings(appBuilder)
        runtime.sharedWindowOwner = appBuilder.sharedHandle.shared
        runtime.mergeSceneWindows(sceneWindows, owner: appBuilder.sharedHandle.shared)
        runtime.onReopen = appBuilder.onReopenHook
        runtime.configurePanicRecovery(appBuilder.panicRecoveryConfig)
        runtime.onShare = appBuilder.onShareHook
        runtime.onOpenUrl = appBuilder.onOpenUrlHook
        runtime.onAppFileDrop = onFileDrop
        runtime.onFileDrop = onFileDropPhase
        runtime.tabVisitsControls = appBuilder.tabVisitsControlsEnabled
        runtime.nativeHelp = true
        runtime.takesDragOutAfterFrame = true
        runtime.fitHeight = appBuilder.isFitContentHeight
        runtime.fitWindowState.anchor = appBuilder.windowOptionsValue.resizeAnchor
        runtime.fitWindowState.centering.setCenterOnFirstFit(appBuilder.creationPlacement == .centered)
        runtime.setSupportedWindowBackdrops(MacOSBackdropBridge.supportedBackdrops)
        _ = runtime.syncHostSystemPreferences(forceReducedMotion: parsed.reducedMotion)
        runtime.applyTx(initTx, at: 0.0, markDirtyIfNotLiveOnly: false)
        if let pg = appBuilder.playgroundHost {
            runtime.playgroundHost = pg
        }
        _ = try PlaygroundAttach.attach(
            runtime: runtime,
            host: appBuilder.playgroundHost,
            registry: appBuilder.sceneRegistry,
            makeState: appBuilder.playgroundStateFactory ?? appBuilder.makeState,
            appId: RuneAppIdentity.appId ?? appBuilder.title,
            open: parsed.playgroundName,
            openRequested: parsed.hasPlayground,
            variant: parsed.playgroundVariant,
            stageSize: parsed.stageSize,
            windowed: true, queueLaunch: true
        )

        let reports = FrameReports.forApp(appBuilder, windowKey: runtime.windowKey)
        let meter = SurfaceMeter(name: runtime.windowKey ?? "main")

        let opts = appBuilder.windowOptionsValue
        let initiallyHidden = appBuilder.isWindowless || !opts.visible
        let launcher = appBuilder.macosWindowValue.launcher
        let appMin = appBuilder.minSize.map { ($0.x, $0.y) }
        let hostMin = appBuilder.isFitContentHeight ? opts.fitMinSize(appMin: appMin) : appMin
        let (minSize, maxSize) = opts.sizeLimits(appMin: hostMin)
        let vp = runtime.initialContentSize(limits: (minSize, maxSize))
        let window = RuneMacWindowConfig.makeWindow(
            title: appBuilder.title, size: vp, minSize: hostMin.map { Vec2($0.0, $0.1) },
            chrome: appBuilder.chromeStyle, titlebar: appBuilder.customTitlebar,
            options: opts, macos: appBuilder.macosWindowValue.withPortableExclude(appBuilder.excludeFromCaptureValue),
            openAs: .normal, placement: appBuilder.placementConfig,
            restorationFullScreen: appBuilder.openAs.fullScreens
        )
        runtime.attachDocument(appBuilder.macosWindowValue, title: appBuilder.title, to: window)
        let windowTheme = runtime.windowAppearance.override ?? appBuilder.colorSchemeValue
        if windowTheme != .system {
            MacOSAppearanceBridge.applyWindow(windowTheme, to: window)
        }
        MacOSMetalLayerSurface.applyWindowColorSpace(
            window: window,
            colorSpace: appBuilder.macosWindowValue.colorSpace,
            wideColor: appBuilder.wideColorEnabled
        )
        let aspectRatioWatch = MacOSAspectRatio(window: window)
        if let ratio = appBuilder.contentAspectRatioValue { aspectRatioWatch.set(ratio) }
        let backdrop = appBuilder.windowBackdropValue.resolvingFallback(appBuilder.windowOptionsValue.windowBackdrop)
        if backdrop.isActive {
            let appliedBackdrop = MacOSBackdropBridge.apply(backdrop, to: window)
            runtime.setWindowBackdrop(appliedBackdrop)
        }
        // `App.withGpu` (`e698c68d8`): render on the app's device, never the prewarmed one.
        var renderer: MetalRenderer?
        do {
            renderer = try MacCPUWindow.renderer(mode: appBuilder.cpuFirstMode, policy: appBuilder.gpuLossPolicyValue,
                                                 externalGPU: appBuilder.externalGpuValue,
                                                 screen: window.screen)
        } catch {
            let spec = AppWindowSpec(app: appBuilder)
            appBuilder.sharedHandle.shared.gpuLossLatch?.recordFailure(kind: .initFailed, message: error.localizedDescription)
            let host = TypedHostedWindowEntry(spec: spec, handle: WindowHandle(key: spec.key), secondary: false)
            host.finishCreation(error: error.localizedDescription, dynamic: false, runtimeObj: runtime)
            throw error
        }
        if let renderer {
            let adapter = DisplayGpuAdapter(backend: .metal, device: renderer.device.name)
            runtime.installGpuTier(adapter)
            adapter.reportIfRequested()
        } else {
            runtime.installCpuTier(.softwareCpu)
        }
        let contentSize = window.contentRect(forFrameRect: window.frame).size
        let viewport = Vec2(Float(contentSize.width), Float(contentSize.height))
        if vp != viewport || runtime.pixelScale != Float(MacOSWindowOrigin.backingScale(of: window)) {
            runtime.setViewport(viewport, pixelScale: Float(MacOSWindowOrigin.backingScale(of: window)))
        }
        if appBuilder.displayRenderingInfoValue == nil, let initialScreen = window.screen ?? NSScreen.main {
            _ = runtime.setDisplayRenderingInfo(DesktopDisplays.renderingInfo(forScreen: initialScreen))
        }

        let appShared = appBuilder.sharedHandle.shared
        runtime.watchClipboardChanges(shared: appShared)
        runtime.listenForServices(shared: appShared, glue: MacOSServices.shared)
        ServiceInbox.shared.settle(glue: MacOSServices.shared)
        defer {
            runtime.clipboardSubscription = nil
            runtime.serviceListening = nil
        }
        let queueFrame: @MainActor @Sendable (WindowFrameRequest) -> Void = { [weak runtime] request in
            runtime?.queueWindowHandleFrame(request)
            waker.wake()
        }
        let queueEffect: @MainActor @Sendable (WindowHandleRequest) -> Void = { [weak runtime, weak window] request in
            guard let runtime else { return }
            runtime.receiveWindowEffect(request, at: runtime.currentTime, painting: window?.isVisible == true)
            waker.wake()
        }
        let setTitle: @MainActor @Sendable (String) -> Void = { [weak window, weak runtime] title in
            runtime?.windowTitle = title
            window?.title = title
        }
        let explicitOrigin = appBuilder.placementConfig.visibleMacOSBounds(
            options: opts, fallback: vp, fullScreen: appBuilder.openAs.fullScreens
        ).position
        let taskbar = MacTaskbar()
        let attention = runtime.windowEffects.userAttention
        defer {
            attention.apply(nil, to: window)
            taskbar.close()
        }
        let windowHandle = WindowHandle(
            title: appBuilder.title,
            windowKey: runtime.windowKey,
            isVisible: !initiallyHidden && !launcher,
            position: explicitOrigin.map { _ in
                let pos = MacOSWindowOrigin.physicalTopLeft(of: window.frame, scale: MacOSWindowOrigin.backingScale(of: window))
                return Vec2(Float(pos.0), Float(pos.1))
            },
            onClose: { [weak window] in Task { @MainActor in MacOSWindowLifecycle.close(window) } },
            onMinimize: { [weak window] in Task { @MainActor in RuneMacWindowConfig.minimize(window, launcher: launcher) } },
            onFocus: { [weak window, weak inspector] in
                Task { @MainActor in
                    guard let window, inspector?.backgroundLocked != true else { return }
                    if launcher, let view = RuneMetalHostView<State>.installed(in: window) {
                        view.orderWindow { [weak window] in window?.makeKeyAndOrderFront(nil) }
                    } else { window.makeKeyAndOrderFront(nil) }
                }
            },
            onShow: { appShared.requestShow() },
            onHide: { appShared.requestHide() },
            onSetTitle: { title in Task { @MainActor in setTitle(title) } },
            onSetPosition: { [weak window] pt in
                Task { @MainActor in
                    if let window { RuneMetalHostView<State>.installed(in: window)?.cancelFirstFitCentering() }
                    MacOSWindowOrigin.setPosition(of: window, x: CGFloat(pt.x), y: CGFloat(pt.y))
                }
            },
            onFrame: { request in Task { @MainActor in queueFrame(request) } },
            onOuterFrame: { [weak window] position, size in
                Task { @MainActor in
                    guard let window else { return }
                    if let view = RuneMetalHostView<State>.installed(in: window) {
                        view.setOuterFrame(position, size: size)
                    } else {
                        RuneMacWindowConfig.setOuterFrame(position, size: size, on: window)
                    }
                }
            },
            onZoom: { [weak window] in
                Task { @MainActor in
                    guard let window else { return }
                    if let view = RuneMetalHostView<State>.installed(in: window) {
                        view.zoomWindow()
                    } else {
                        RuneMacWindowConfig.zoom(window)
                    }
                }
            },
            onOpacity: { request in Task { @MainActor in queueEffect(.opacity(request)) } },
            onBindOpacity: { binding in Task { @MainActor in queueEffect(.bindOpacity(binding)) } },
            onTransparent: { on in Task { @MainActor in queueEffect(.setTransparent(on)) } },
            onClickThrough: { on in Task { @MainActor in queueEffect(.setClickThrough(on)) } },
            onAttention: { [weak attention, weak window] kind in
                Task { @MainActor in attention?.apply(kind, to: window) }
            },
            onTaskbar: { [weak taskbar] state in Task { @MainActor in taskbar?.set(state) } },
            onPlace: { [weak window, weak inspector] req in
                Task { @MainActor in
                    guard let w = window else { return }
                    if let sz = req.size {
                        w.setContentSize(NSSize(width: CGFloat(sz.x), height: CGFloat(sz.y)))
                    }
                    if let pos = req.position {
                        RuneMetalHostView<State>.installed(in: w)?.cancelFirstFitCentering()
                        MacOSWindowOrigin.setPosition(of: w, x: CGFloat(pos.x), y: CGFloat(pos.y))
                    }
                    let order: @MainActor () -> Void = { [weak w, weak inspector] in
                        if req.activate && inspector?.backgroundLocked != true {
                            NSApplication.shared.activate(ignoringOtherApps: true)
                            w?.makeKeyAndOrderFront(nil)
                        } else {
                            w?.orderFront(nil)
                        }
                    }
                    if let view = RuneMetalHostView<State>.installed(in: w) { view.orderWindow(order) }
                    else { order() }
                }
            }
        )

        appShared.bindMinimizedWindow(windowHandle)
        if window.windowNumber > 0 { windowHandle.setWindowNumber(UInt32(window.windowNumber)) }
        windowHandle.attachPlacementProvider(RuneMacWindowConfig.placementProvider(for: window))
        runtime.attachGpuWindowHandle(windowHandle)
        defer {
            windowHandle.markClosed()
            appShared.closeHost()
            windowHandle.unbind()
        }
        DisplayQueueRegistry.shared.reopenForRun()

        AppMenuBridge.attach(appBuilder.menuItems, to: appShared)
        runtime.setHasNativeMenubar(AppMenuBridge.hasApplicationMenubar(appShared))
        defer {
            runtime.setHasNativeMenubar(false)
            AppMenuBridge.markRunning(appShared, running: false, headless: false)
            RuneNativeMenuHost.shared.clear()
        }
        let shortcutGuard = ShortcutGuard.attach(shared: appShared, wake: waker, headless: false)
        defer { shortcutGuard.close() }

        let nativeTrace: NativeWindowTrace?
        do {
            nativeTrace = try NativeWindowTrace(args: parsed, recordsDrawables: renderer != nil)
            appShared.setWindowError(nil)
        } catch {
            let host = TypedHostedWindowEntry(spec: AppWindowSpec(app: appBuilder), handle: windowHandle, secondary: false)
            host.finishCreation(error: error.localizedDescription, dynamic: false, runtimeObj: runtime)
            throw error
        }
        let hostView = RuneMetalHostView(
            frame: NSRect(x: 0, y: 0, width: CGFloat(viewport.x), height: CGFloat(viewport.y)),
            runtime: runtime,
            renderer: renderer,
            timeScale: parsed.timeScale,
            respectSystemAppearance: respectSystemAppearance,
            compositor: appBuilder.compositorValue,
            appShared: appShared,
            shortcutGuard: shortcutGuard,
            reports: reports,
            nativeTrace: nativeTrace,
            surfaceMeter: meter,
            devStatsReceiver: appBuilder.devStatsReceiver,
            windowHandle: windowHandle,
            minWindowSize: minSize,
            maxWindowSize: maxSize,
            onReady: appBuilder.onReadyHook,
            launcher: launcher,
            releaseGpuWhenClosed: appBuilder.releasesGpuWhenClosed,
            externalGpu: appBuilder.externalGpuValue,
            chrome: appBuilder.chromeStyle,
            titlebar: (appBuilder.chromeStyle.borderless || opts.borderless) ? nil : appBuilder.customTitlebar,
            colorSpace: appBuilder.macosWindowValue.colorSpace,
            wideColor: appBuilder.wideColorEnabled,
            optionsTransparent: appBuilder.windowOptionsValue.transparent,
            vsync: appBuilder.vsyncEnabled,
            frameLatency: UInt8(clamping: appBuilder.frameLatencyValue ?? 2),
            resizeAnchor: appBuilder.resizeAnchorValue,
            acceptsFirstMouseFlag: appBuilder.macosWindowValue.effectiveAcceptsFirstMouse,
            ambientFps: appBuilder.ambientFpsValue,
            unfocusedFps: appBuilder.unfocusedFpsValue,
            onPlacement: appBuilder.onPlacementHook,
            onWindowGeometry: appBuilder.onWindowGeometryHook,
            onWindowGeometryUpdate: appBuilder.onWindowGeometryUpdateHook,
            onPower: appBuilder.onPowerHook,
            onDisplays: appBuilder.onDisplaysHook,
            followScreenDisplayInfo: appBuilder.displayRenderingInfoValue == nil
        )

        hostView.windowFrameDriver.aspectRatio = aspectRatioWatch
        hostView.windowEffects.bindConcealment(windowHandle, window: window)
        if let windowScript {
            hostView.windowScript = MacWindowScript(windowScript) { [weak hostView, weak runtime] script in
                guard let hostView, let runtime, !hostView.terminalGpuFailure else { return }
                if script.pump(in: runtime, reports: reports) { hostView.requestRender() }
            }
        }
        hostView.inspector = inspector
        hostView.inspection = inspector?.attach(key: "main", runtime: runtime, shared: appShared,
                                               options: opts, window: window, compositor: appBuilder.compositorValue,
                                               externalGpu: appBuilder.externalGpuValue) { [weak hostView] in
            hostView?.requestRender()
        }

        RuneMacWindowConfig.bindExtended(
            handle: windowHandle,
            to: window,
            aspectRatio: aspectRatioWatch,
            onHideNow: { [weak hostView, weak appShared] in
                hostView?.didHideWindowNow()
                windowHandle.updateVisibility(false)
                appShared?.setVisible(false)
            },
            onResizeAnchorChanged: { [weak hostView] anchor in
                hostView?.updateResizeAnchor(anchor)
            },
            onSizeLimitsChanged: { [weak hostView] limits in hostView?.updateWindowLimits(limits) },
            onBackdropChanged: { [weak hostView] backdrop in
                hostView?.applyBackdropFromHandle(backdrop)
            },
            onSystemChromeChanged: { [weak runtime] chrome in _ = runtime?.setSystemChrome(chrome) },
            onColorSchemeChanged: { [weak runtime] scheme in
                runtime?.setColorScheme(scheme)
                return runtime?.windowAppearance.override ?? scheme
            }
        )

        // `App.keepAwake` / `Tx.setKeepAwake` / `WindowHandle.setKeepAwake` (`38695c064`).
        MacKeepAwakeWindowHost.attach(window: window, handle: windowHandle, runtime: runtime, requested: appBuilder.keepAwakeValue, reason: appBuilder.title)

        let powerHook: ((PowerEvent) -> Void)? = appBuilder.onPowerHook.map { _ in
            { [weak hostView] event in hostView?.deliverPowerEvent(event) }
        }

        // Display hot-plug / layout watcher (`App.onDisplays`, `#2618`, `#2799`).
        let macDisplayWatch: MacDisplayWatch?
        if appBuilder.onDisplaysHook != nil {
            hostView.seedDisplayWatch((try? DesktopDisplays.connected()) ?? [])
            let watch = MacDisplayWatch { [weak hostView] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        hostView?.deliverDisplayChange()
                    }
                }
            }
            hostView.attachDisplayWatch(watch)
            macDisplayWatch = watch
        } else {
            macDisplayWatch = nil
        }
        defer { macDisplayWatch?.stop() }

        let lifecycle = MacOSWindowLifecycle()
        defer { lifecycle.shutdown() }
        var peerOptions = appBuilder.runOptions
        peerOptions.accessory = launch.accessory
        let peers = RuneMultiWindowHost(attachedTo: runtime, lifecycle: lifecycle,
            inspector: inspector, options: peerOptions, parsed: parsed,
            primaryDisplayClose: appBuilder.onDisplayCloseHook)
        defer { peers.finishAttachedWindows() }
        lifecycle.add(
            window, runtime: runtime, main: true,
            keepRunning: appBuilder.keepsRunning || appBuilder.isWindowless,
            onPower: powerHook,
            onCloseRequest: appBuilder.onCloseRequestHook,
            onQuitRequest: appBuilder.effectiveOnQuitRequestHook,
            cleanup: appBuilder.onQuitCleanupHook,
            keepVisible: appBuilder.keepVisibleDuringQuitCleanupEnabled,
            hide: { [weak window, weak hostView] in
                window?.orderOut(nil)
                hostView?.didHideWindowNow()
                windowHandle.updateVisibility(false)
                appShared.setVisible(false)
            },
            cancel: { [weak hostView] in hostView?.cancelActiveModals() },
            activate: { [weak window, weak hostView] in
                guard let hostView, hostView.inspection?.backgroundLocked != true else { return }
                hostView.orderWindow { [weak window] in
                    guard let window else { return }
                    if window.isMiniaturized { window.deminiaturize(nil) }
                    window.makeKeyAndOrderFront(nil)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
            },
            redraw: { [weak hostView] in hostView?.requestRender() },
            now: { [weak hostView] in hostView?.currentElapsedTime() ?? 0 }
        )

        let windowlessDriver = MacOSWindowlessDriver<State>(
            window: window, initiallyHidden: initiallyHidden && !launcher,
            startAt: CACurrentMediaTime(),
            timeScale: parsed.timeScale,
            shared: appBuilder.sharedHandle.shared,
            runtime: runtime,
            shortcutGuard: shortcutGuard,
            applyHiddenShell: { [weak window] in
                runtime.applyMacShellRequests(to: window, launcher: launcher)
            },
            applyPendingFrame: { [weak hostView] in
                guard let hostView else { return }
                hostView.applyWindowFrameRequest(at: hostView.currentElapsedTime())
            },
            onShowWindow: { [weak window, weak hostView] focus in
                guard let window, let hostView else { return }
                windowHandle.updateVisibility(true)
                RuneMacWindowConfig.rejoinSpaces(window)
                if !focus || openInactive || hostView.inspection?.backgroundLocked == true {
                    // Unfocused (`App::open_inactive`, `RUNE_OPEN_INACTIVE`): ordered front without
                    // becoming key or activating the app (`platform/macos.rs` `show_without_focus`).
                    window.orderFrontRegardless()
                } else {
                    window.makeKeyAndOrderFront(nil)
                    window.makeFirstResponder(hostView)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
                if appBuilder.openAs.isMaximized {
                    window.zoom(nil)
                    hostView.noteZoomCompleted()
                }
                if appBuilder.openAs.isFullScreen {
                    window.toggleFullScreen(nil)
                }
                hostView.requestRender()
            }
        )

        let shortcutBridge = MacOSHostShortcutBridge()
        if appBuilder.globalShortcuts.isEmpty {
            shortcutBridge.sync(registry: runtime.shortcutRegistry)
        }
        let clockObserver = ClockChangeObserver { [weak runtime, weak hostView] kind in
            runtime?.notifyClockChange(kind)
            NativeOverlayClock.notify(kind)
            hostView?.requestRender()
        }
        let systemObserver = MacOSSystemObserver { [weak runtime, weak hostView] in
            guard let runtime else { return }
            // Scroller style, system colours, or the workspace's accessibility display options
            // (`NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification`): reduced motion,
            // reduced transparency, contrast theme, Increase Contrast, languages & text scale (#980, #2053, #2575, #2576).
            _ = runtime.syncHostSystemPreferences(forceReducedMotion: parsed.reducedMotion)
            runtime.markNeedsCommit()
            hostView?.requestRender()
        }

        var windowHooks = WindowHooks(
            onWindow: appBuilder.onWindowHook,
            onWindowReleased: appBuilder.onWindowReleasedHook,
            onReady: appBuilder.onReadyHook
        )
        let releaseWindowHookOnce: @MainActor () -> Void = {
            windowHooks.release(windowHandle, hasWindow: true)
        }
        // The view owns the graphics lease across the run loop. Keeping
        // the initial renderer in this stack frame would prevent release.
        renderer = nil
        hostView.releasedWindow = releaseWindowHookOnce
        hostView.reopenedWindow = { windowHooks.announce(windowHandle) }
        // Unbundled executables hand secondary launches over the Unix socket (`App.onOpenArgs`).
        let openArgsListening = IncomingArgsInbox.shared.startSingleWindow(
            hook: appBuilder.onOpenArgsHook, shared: appBuilder.sharedHandle.shared)
        let delegate = RuneAppDelegate(
            keepRunning: appBuilder.keepsRunning || appBuilder.isWindowless,
            onFocusChange: { [weak hostView] focused in
                guard let hostView, hostView.shouldProceedWithFocusChange(focused) else { return }
                // `WindowEvent::Focused(focused)`, gained or lost: re-read accessibility & locale settings.
                _ = runtime.syncHostSystemPreferences(forceReducedMotion: parsed.reducedMotion)
                hostView.observeWindowInput(.focused(focused))
                hostView.setWindowFocused(focused)
                reports?.host?.reportFocus(focused)
                if !focused { reports?.clearInput() }
                runtime.dispatchFocus(focused, at: hostView.currentElapsedTime())
                if focused {
                    RuneStandardMenuRouter.setActiveKeyDispatcher { [weak hostView] in
                        { ev in
                            hostView?.dispatchNativeKeyEvent(ev) ?? false
                        }
                    }
                }
                hostView.requestRender()
            },
            onShouldClose: { [weak window] in
                guard let window else { return true }
                hostView.observeWindowInput(.closeRequested)
                return MacOSWindowLifecycle.shouldClose(window, user: true)
            },
            onClose: {
                if !launch.accessory && !appBuilder.keepsRunning && !appBuilder.isWindowless {
                    lifecycle.closingLastPrimary(window)
                }
                releaseWindowHookOnce()
                // `close.rs` `frame_capture_cancel(WindowClosed)` (`a06ef8f49`, `ed5a47449`).
                FrameCaptureHosting.cancel(runtime, .windowClosed)
                runtime.discardPresentations()
                runtime.presentShutdown()
                hostView.cancelPreparedText()
                hostView.windowScript = nil
                hostView.stopTimer()
                hostView.cancelActiveModals()
                windowHandle.updateVisibility(false)
                appBuilder.sharedHandle.shared.setVisible(false)
                if !(appBuilder.keepsRunning || appBuilder.isWindowless) && NSApplication.shared.windows.filter(\.isVisible).count <= 1 {
                    let after: QuitAfter = runtime.relaunchRequested ? .relaunch : .exit
                    _ = QuitLifecycle.send(.start(ending: false, after: after))
                }
            },
            onTerminate: {
                clockObserver.invalidate()
                _ = systemObserver
                _ = aspectRatioWatch
                openArgsListening?.cancel()
                macDisplayWatch?.stop()
                runtime.detachNetworkWatch()
                lifecycle.willTerminate()
                releaseWindowHookOnce()
                peers.finishAttachedWindows()
                runtime.interactionFlush()
                RuneStartup.started { try nativeTrace?.finish() }
                shortcutGuard.close()
                shortcutBridge.clear()
                windowlessDriver.stop()
                hostView.windowScript = nil
                hostView.stopTimer()
                hostView.cancelActiveModals()
                QuitLifecycle.runQuitHooksIfOwed()
                hostView.cancelPreparedText()
                ReadySignal.clear()
                if let fastHook = QuitLifecycle.activeFastExitHook() {
                    QuitLifecycle.endFast(fastHook)
                }
                // NSApplication.terminate can exit before run() unwinds.
                Clipboard.shutdownNative()
                RuneStartup.shutdownWindowGPU(terminating: true)
            },
            onReopen: {
                let primary = NativeReopen.Session(
                    candidate: {
                        guard !windowHandle.isClosed, !hostView.terminalGpuFailure else { return nil }
                        let minimized = window.isMiniaturized
                        return DesktopReopenCandidate(
                            reopenable: !appBuilder.macosWindowValue.nonactivatingPanel,
                            visible: !minimized && (window.isVisible || (NSApp.isHidden && appShared.isVisible)),
                            minimized: minimized, hiddenAt: appShared.reopenHiddenAt, main: true
                        )
                    },
                    notify: { visible in
                        let handled = runtime.dispatchReopen(hasVisibleWindows: visible, at: hostView.currentElapsedTime())
                        if handled { hostView.requestRender() }
                        return handled
                    },
                    applyPending: { hostView.applyReopenRequests() },
                    reopen: { appShared.requestOpen() }
                )
                return NativeReopen.send([primary] + peers.reopenSessions())
            },
            onOpenUrl: { url in
                runtime.dispatchOpenUrl(url, at: hostView.currentElapsedTime())
            },
            onOpenFiles: { urls in
                guard !urls.isEmpty else { return }
                if let onOpenFiles = appBuilder.onOpenFilesHook {
                    runtime.update(at: hostView.currentElapsedTime()) { state, tx in
                        onOpenFiles(&state, urls, &tx)
                    }
                    hostView.requestRender()
                } else {
                    IncomingFilesInbox.shared.receive(urls)
                }
            },
            onZoom: { [weak hostView] in
                hostView?.noteZoomCompleted()
            }
        )
        app.delegate = delegate
        AppIconRegistry.observeLaunch()
        JumpListStore.installDockMenuIfReady()
        MacOSQuitHook.install()
        window.delegate = delegate
        RuneMaterialHost.install(hostView, in: window)
        RuneWindowShape.applyCorners(to: window, options: appBuilder.macosWindowValue, transparent: opts.transparent, borderless: opts.borderless || appBuilder.chromeStyle.borderless)
        RuneDragRegions.ownWindowDragging(window: window, chrome: appBuilder.chromeStyle)
        if explicitOrigin == nil { window.center() }
        hostView.attachChromeSync()

        appBuilder.sharedHandle.shared.setWaker(waker)
        appBuilder.sharedHandle.shared.setVisible(!initiallyHidden && !launcher)
        windowHooks.announce(windowHandle)
        hostView.announceCreatedGeometry()

        RuneStandardMenuRouter.setActiveKeyDispatcher { [weak hostView] in
            { [weak hostView] ev in
                hostView?.dispatchNativeKeyEvent(ev) ?? false
            }
        }

        let appWakeGate = WakeGate()
        waker.setCallback(appWakeGate.makeCallback { [weak hostView, weak windowlessDriver, weak peers, appWakeGate] in
            DispatchQueue.main.async {
                appWakeGate.clear()
                MainActor.assumeIsolated {
                    if let driver = windowlessDriver, !driver.isWindowShown {
                        driver.pump(offscreenHost: hostView)
                    } else {
                        hostView?.serviceAppWake()
                    }
                    peers?.drainOpenedWindows()
                }
            }
            return true
        })
        runtime.attachNetworkWatch()
        let ((), setupSceneSetup, setupWindows) = withSceneSetupWindows {
            runtime.runInitialSetup(appBuilder.nativeStateSetup, then: appBuilder.nativeSetup, waker: waker)
        }
        runtime.mergeSceneSetup(setupSceneSetup)
        runtime.mergeSceneWindows(setupWindows, owner: appShared)

        // Launch-time restorable state (`MacWindowOptions.restorableState`, `067559462`): restore
        // AppKit's archived Space onto the still-hidden window, then re-apply explicit bounds.
        if let restorable = appBuilder.macosWindowValue.restorableState,
           MacOSRestorableStatePlan.defersInitialShow(
               nonactivatingPanel: appBuilder.macosWindowValue.nonactivatingPanel,
               hasRestorableState: appBuilder.macosWindowValue.hasRestorableState
           ) {
            MacOSRestorableState.restore(window: window, bytes: restorable)
        }

        hostView.launcherReveal?.prepare()
        if initiallyHidden { hostView.finishWindowSetup(presented: false) }
        if initiallyHidden && !launcher {
            ReadySignal.ready()
            windowlessDriver.start()
        } else if !initiallyHidden {
            // First window shows in `applicationDidFinishLaunching:` by default (`657ec3e90`);
            // `RUNE_WINDOW_BEFORE_LAUNCH` opts back into showing before `NSApplication.run()`.
            let beforeFinishLaunching = MacOSLaunchPolicy.shouldInitBeforeFinishLaunchingCurrentProcess(
                accessory: launch.accessory
            )
            MacOSLaunchShowGate.shared.schedule(beforeFinishLaunching: beforeFinishLaunching) { [weak window, weak hostView] in
                guard let window, let hostView else { return }
                hostView.orderWindow { [weak window, weak hostView] in
                    guard let window, let hostView else { return }
                    if openInactive || hostView.inspection?.backgroundLocked == true {
                        // Unfocused (`App::open_inactive`, `RUNE_OPEN_INACTIVE`): ordered front without
                        // becoming key or activating the app (`platform/macos.rs` `show_without_focus`).
                        window.orderFrontRegardless()
                    } else {
                        window.makeKeyAndOrderFront(nil)
                        window.makeFirstResponder(hostView)
                        if !activation.inactive {
                            app.activate(ignoringOtherApps: true)
                        }
                    }
                    if appBuilder.openAs.isMaximized {
                        window.zoom(nil)
                        hostView.noteZoomCompleted()
                    }
                    if appBuilder.openAs.isFullScreen {
                        window.toggleFullScreen(nil)
                    }
                }
                hostView.finishInitialOrder()
            }
        }

        let showPeersBeforeLaunch = MacOSLaunchPolicy.shouldInitBeforeFinishLaunchingCurrentProcess(
            accessory: launch.accessory
        )
        MacOSLaunchShowGate.shared.schedule(beforeFinishLaunching: showPeersBeforeLaunch) { [weak peers] in
            peers?.drainOpenedWindows()
        }
        let devStateBridge = devStatePath.flatMap { path in
            appBuilder.devStateHooks.map { hooks in
                MacOSDevStateHost.start(path: path, key: appBuilder.title, hooks: hooks, runtime: runtime)
            }
        }
        let overlays = appBuilder.createAttachedOverlays()
        if NSRunningApplication.current.isFinishedLaunching { RuneDefaultMacMenus.finishLaunch() }
        withExtendedLifetime((delegate, overlays, devStateBridge)) {
            app.run()
        }
        devStateBridge?.finish()
        runtime.interactionFlush()
        try nativeTrace?.finish()
        windowlessDriver.stop()
        QuitLifecycle.finishOrderlyExit()
    }
}

@MainActor
private final class RuneAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, RuneDockJumpReceiver {
    private let keepRunning: Bool
    private let onFocusChange: (Bool) -> Void
    private let onShouldClose: () -> Bool
    private let onClose: () -> Void
    private let onTerminate: () -> Void
    private let onReopen: () -> Bool
    private let onOpenUrl: (String) -> Void
    private let onOpenFiles: ([URL]) -> Void
    private let onZoom: () -> Void

    init(
        keepRunning: Bool = false,
        onFocusChange: @escaping (Bool) -> Void,
        onShouldClose: @escaping () -> Bool = { true },
        onClose: @escaping () -> Void,
        onTerminate: @escaping () -> Void = {},
        onReopen: @escaping () -> Bool = { false },
        onOpenUrl: @escaping (String) -> Void = { _ in },
        onOpenFiles: @escaping ([URL]) -> Void = { _ in },
        onZoom: @escaping () -> Void = {}
    ) {
        self.keepRunning = keepRunning
        self.onFocusChange = onFocusChange
        self.onShouldClose = onShouldClose
        self.onClose = onClose
        self.onTerminate = onTerminate
        self.onReopen = onReopen
        self.onOpenUrl = onOpenUrl
        self.onOpenFiles = onOpenFiles
        self.onZoom = onZoom
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AppIconRegistry.finishLaunch()
        MacOSLaunchShowGate.shared.fire()
        RuneDefaultMacMenus.finishLaunch()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !keepRunning
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !MacOSWindowLifecycle.suppressReopen else { return false }
        return DesktopReopen.appKitHandles(sent: onReopen(), appKitSeesVisible: flag)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        var fileURLs: [URL] = []
        for url in urls {
            if url.isFileURL {
                fileURLs.append(url)
            } else {
                onOpenUrl(url.absoluteString)
            }
        }
        if !fileURLs.isEmpty {
            onOpenFiles(fileURLs)
        }
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        if !urls.isEmpty {
            onOpenFiles(urls)
        }
        sender.reply(toOpenOrPrint: .success)
    }

    func openDockArgument(_ argument: String) {
        if let fileURL = IncomingFilesInbox.fileURL(fromURI: argument) {
            onOpenFiles([fileURL])
        } else {
            onOpenUrl(argument)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onShouldClose()
    }

    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        onZoom()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MacOSWindowLifecycle.applicationShouldTerminate()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        Spell.refreshUserReplacements()
        onFocusChange(true)
    }

    func windowDidResignKey(_ notification: Notification) {
        onFocusChange(false)
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

final class MacScreenDisplayObserver: @unchecked Sendable {
    private let lock = NSLock()
    private let center: NotificationCenter
    private var tokens: [NSObjectProtocol] = []

    init(
        window: NSWindow,
        center: NotificationCenter = .default,
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        self.center = center
        let dispatch: @Sendable (Notification) -> Void = { _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { onChange() }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { onChange() }
                }
            }
        }
        let screenToken = center.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: window,
            queue: nil,
            using: dispatch
        )
        let paramsToken = center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil,
            using: dispatch
        )
        lock.withLock { tokens = [screenToken, paramsToken] }
    }

    func stop() {
        let removed: [NSObjectProtocol] = lock.withLock {
            let current = tokens
            tokens.removeAll()
            return current
        }
        for token in removed {
            center.removeObserver(token)
        }
    }

    deinit {
        stop()
    }
}

@MainActor
internal final class RuneMetalHostView<State>: NSView, @MainActor NSTextInputClient, MacWindowInputView {
    weak var inspector: MacOSInspectionHost?
    var inspection: InspectionWindow?
    var windowScript: MacWindowScript?
    private let runtime: Runtime<State>
    private var renderer: MetalRenderer?
    private var cpuWindow: MacCPUWindow?
    private var contentLayer: CALayer { layer ?? metalLayer }
    private let gpuLoss: WindowGpuLoss
    private let gpuRecovery = MetalWindowRecovery()
    private var graphics = HiddenWindowGraphics()
    private var drainingFailedGpu = false
    var terminalGpuFailure: Bool { gpuLoss.failed || gpuRecovery.failed }
    private lazy var metalLayer = CAMetalLayer()
    private let dotCycleLayers = DotCycleLayers()
    private let nativeViewHost = MacNativeViews()
    private var launchDrawables = MacOSLaunchDrawables()
    private var drawableUsage = MetalDrawableUsage()
    private var settledFrame: DesktopRestingFrame?
    private var surfaceRevisions = PresentedSurfaceRevisions()
    private let startTime = CACurrentMediaTime()
    private let timeScale: Double
    private var systemAppearanceWatch: MacSystemAppearanceWatch?
    private let compositor: AnyCompositor<State>?
    private let appShared: AppShared<State>?
    private let shortcutGuard: ShortcutGuard?
    private let reports: FrameReports<State>?
    private let nativeTrace: NativeWindowTrace?
    private let loopActivity: AppleSurfaceLoopObserver?
    private let surfaceMeter: SurfaceMeter?
    private let devStatsReceiver: ((SurfaceStats) -> Void)?
    private let windowHandle: WindowHandle?
    private let onReady: ((WindowHandle) -> Void)?
    private(set) var didFireReady: Bool = false
    private var markedFirstIME = false
    private var didRunOnReady: Bool = false
    private let chromeStyle: Chrome
    private let customTitlebar: Titlebar?
    private let launcher: Bool
    private let releaseGpuWhenClosed: Bool
    private let externalGpu: ExternalGpu?
    fileprivate var releasedWindow: (@MainActor () -> Void)?
    fileprivate var reopenedWindow: (@MainActor () -> Void)?
    private var chromeWatch: WindowChromeWatch?
    /// Whether the shown window can draw, and what covering it runs (`window/sight.rs`, #995).
    private var coverDriver = CoveredWindowDriver()
    private var coverWatch: WindowCoverWatch?
    private var lastFrameTime: Double = 0.0
    private lazy var displayLinkDriver: MacOSDisplayLinkDriver = {
        let driver = MacOSDisplayLinkDriver { [weak self] in self?.renderTick() }
        if let traceLog = self.nativeTrace?.presents { driver.presentationLog = traceLog }
        driver.deadlineWoke = { [weak self] in self?.surfaceMeter?.noteDeadlineWake() }
        return driver
    }()
    private var textIdleObserver: AppleTextIdleObserver?
    private var trackingAreaRef: NSTrackingArea?
    private var didSignalReady = false
    private let popupPresenter = MacOSPopupMenuPresenter()
    private let fileDialogPresenter = MacOSFileDialogPresenter()
    private let dragOutCoordinator = MacOSDragOutCoordinator()
    private let nativeDropDestination = MacOSDropDestination()
    private var materialHost: RuneMaterialHost?
    private var pressure: MemoryPressureWatch.Subscription?
    private lazy var windowRest = AppleWindowRest(activeTrim: { [weak self] in
        guard let self else { return }
        let delivery = runtime.trimForWindowRest(.trimUnused, at: nowSeconds())
        defer { flushRest(delivery) }
        guard let renderer else { cpuWindow?.trimUnused(); return }
        renderer.trimUnused()
        runtime.publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtime.runtimeId))
    }) { [weak self] all in
        guard let self else { return }
        finishRest(runtime.trimForWindowRest(all ? .giveBackAll : .giveBackUnused, at: nowSeconds(), launcher: launcher))
    }

    private func finishRest(_ delivery: WindowRestDelivery) {
        let all = delivery.effect == .giveBackAll
        defer { flushRest(delivery) }
        guard let renderer else { cpuWindow?.giveBack(all: all); return }
        renderer.giveBackForWindowRest(all: all)
        runtime.publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtime.runtimeId))
    }

    private func handlePressure() {
        guard !terminalGpuFailure, pressure?.takeWarning() == true else { return }
        let all = window?.isVisible != true || window?.isMiniaturized == true || !coverDriver.canDraw
        finishRest(runtime.memoryWarning(all: all, launcher: launcher, at: nowSeconds()))
    }

    private var launchSetup = MacOSWindowSetup()
    private var installedAccessibility: MacOSAccessibilityHost?

    /// A direct AX query can arrive before order-in. Publish the adapter
    /// before registering it since an active reader can call us synchronously.
    private var accessibilityHost: MacOSAccessibilityHost {
        if let installedAccessibility { return installedAccessibility }
        let accessibilityHost = MacOSAccessibilityHost()
        installedAccessibility = accessibilityHost
        accessibilityHost.onReaderDeadlineChanged = { [weak self] in self?.requestRender() }
        accessibilityHost.onActivate = { [weak self] in
            guard let self else { return }
            let readerRuntime = self.runtime
            readerRuntime.accessibilityActivity.hostTimeScale = self.timeScale > 0 ? self.timeScale : 1
            readerRuntime.setAccessibilityActive(true)
            if readerRuntime.commitCount == 0 || !self.coverDriver.canDraw {
                self.coverDriver.step(readerRuntime, at: self.nowSeconds())
            }
            self.syncAccessibilityTree()
        }
        accessibilityHost.onDeactivate = { [weak self] in
            guard let self else { return }
            self.a11yFollowUp = false
            self.runtime.setAccessibilityActive(false)
            self.requestRender()
        }
        accessibilityHost.registerApplicationAccessibility()
        return accessibilityHost
    }

    fileprivate func finishWindowSetup(presented: Bool) {
        let work = launchSetup.advance(presented: presented)
        // Commit before menus, IME and ready handlers, even during
        // applicationDidFinishLaunching when isFinishedLaunching is true.
        if work.flush { CATransaction.flush() }
        if work.install {
            _ = accessibilityHost
            registerForDraggedTypes(MacOSDropReader.draggedTypes)
        }
    }

    fileprivate func finishInitialOrder() {
        if launchSetup.awaitsPresentation, !launcher, let window,
           window.isVisible && !window.isMiniaturized && !(window is NSPanel) {
            requestRender()
        }
        finishWindowSetup(presented: false)
    }
    private let inputContextHost = MacOSInputContextHost()
    override var inputContext: NSTextInputContext? {
        inputContextHost.expose(textInputBridge) { super.inputContext }
    }

    private lazy var textInputBridge: MacOSTextInputBridge = MacOSTextInputBridge { [weak self] imeEvent in
        guard let self, !self.interceptWindowInput(MacWindowEvent.ime(imeEvent)) else { return }
        let dispatched = self.arrived(.keyPress, nil, immediate: imeEvent.dispatchesImmediately) {
            self.runtime.dispatchImeEvent(imeEvent, recordReleaseGuard: self.textInputBridge.isTrackingKeyEvent, at: self.nowSeconds())
        }
        if dispatched {
            self.requestRender()
        }
    }

    var windowInputTarget: (any MacWindowInputTarget)? { runtime }

    func windowInputTime() -> Double { nowSeconds() }

    func synchronizeWindowInput(shell: Bool) -> Bool {
        let focused = window?.isKeyWindow ?? false
        _ = pointerGrab.sync(runtime: runtime, focused: focused, setGrab: MacOSPointerGrab.apply)
        windowCursor.sync(runtime, focused: focused, on: self)
        return shell && runtime.applyMacShellRequests(to: window, launcher: launcher)
    }

    private let windowPlacementDelivery = WindowPlacementDelivery()

    private let windowCursor = MacWindowCursor()
    private var pointerGrab = WindowPointerGrab()
    /// The accessibility tree must go out again although no commit changed it: held announcer
    /// words, or a client that just attached (`A11yTree::held` / `full`, #980).
    private var a11yFollowUp = false
    fileprivate let windowFrameDriver = MacOSWindowFrameDriver()
    fileprivate let windowEffects = MacWindowEffects()
    private var originWatch: MacOSWindowOriginWatch?
    private let minWindowSize: (Float, Float)
    private let maxWindowSize: (Float, Float)?
    private var appliedMenuRevision: UInt64 = 0
    private let fnKeyMonitor = FnKeyMonitor()
    private let mediaKeyMonitor = MacMediaKeyMonitor()
    internal let secureInputClaim = SecureInputClaim(touchOS: true)
    private let macColorSpace: MacColorSpace
    private let optionsTransparent: Bool
    private var windowBackground = MacWindowBackground.Sync()
    private let wideColor: Bool
    private let vsyncEnabled: Bool
    private let frameLatency: UInt8
    private var resizeAnchor: ResizeAnchor
    private let acceptsFirstMouseFlag: Bool
    private var hiddenDrawableState: HiddenDrawableState = .full
    private let hiddenRefresh = HiddenFrameRefresh()
    private var configuredDrawable: (UInt32, UInt32)?
    private var targetExtent: WindowDrawableExtent {
        WindowDrawableExtent(view: self, renderer: renderer, current: configuredDrawable)
    }
    fileprivate lazy var launcherReveal: MacLauncher? = {
        guard launcher else { return nil }
        return MacLauncher(redraw: { [weak self] in self?.requestRender() }) { [weak self] reason in
            guard let self, !self.terminalGpuFailure else { return }
            self.windowHandle?.setFailure(reason)
            self.appShared?.setWindowError(reason)
        }
    }()

    fileprivate func orderWindow(_ order: @escaping @MainActor () -> Void) {
        guard let launcherReveal else {
            RuneMacWindowConfig.rejoinSpaces(window)
            if window?.isVisible == false { displayLinkDriver.showShadow(in: window) }
            order()
            return
        }
        guard !terminalGpuFailure else { return }
        hiddenRefresh.reset()
        applyWindowFrameRequest(at: nowSeconds())
        if window?.isVisible == false { windowHandle?.updateVisibility(false) }
        launcherReveal.reveal(in: self, extent: targetExtent, stale: runtime.launcherFrameStale) { [weak self] in
            guard let self, !self.terminalGpuFailure else { return }
            self.runtime.setLiveVisible(true, at: self.nowSeconds())
            self.windowHandle?.updateVisibility(true)
            self.appShared?.setVisible(true)
            RuneMacWindowConfig.rejoinSpaces(self.window)
            self.displayLinkDriver.showShadow(in: self.window)
            order()
        }
    }

    private func submittedFrame(width: Int, height: Int) {
        if !didFireReady, RuneDefaultMacMenus.submittedFirstFrame(in: window) { syncNativeMenus() }
        func ready() {
            guard !didFireReady else { return }
            didFireReady = true
            ReadySignal.ready()
            windowHandle?.setReady(true)
            runOnReadyOnce()
        }
        guard let launcherReveal else { ready(); return }
        launcherReveal.submitted(extent: targetExtent, width: width, height: height, stale: runtime.launcherFrameStale, ready: ready)
    }
    private var loopFrame = LoopFrame()
    private var zoomPressGuard = MacOSZoomPressGuard()
    private var displayWatch = DisplayWatch()
    private weak var macDisplayWatch: MacDisplayWatch?
    private var screenDisplayObserver: MacScreenDisplayObserver?
    private let followScreenDisplayInfo: Bool
    private let onPlacement: ((inout State, WindowPlacement, inout Tx) -> Bool)?
    private let onWindowGeometry: ((WindowGeometry) -> Void)?
    private let onWindowGeometryUpdate: ((inout State, WindowGeometry, inout Tx) -> Bool)?
    private let onPower: ((inout State, PowerEvent, inout Tx) -> Void)?
    private let onDisplays: ((inout State, [DisplayEvent], inout Tx) -> Void)?

    init(
        frame: NSRect,
        runtime: Runtime<State>,
        renderer: MetalRenderer?,
        timeScale: Double,
        respectSystemAppearance: Bool,
        compositor: AnyCompositor<State>? = nil,
        appShared: AppShared<State>? = nil,
        shortcutGuard: ShortcutGuard? = nil,
        reports: FrameReports<State>? = nil,
        nativeTrace: NativeWindowTrace? = nil,
        surfaceMeter: SurfaceMeter? = nil,
        devStatsReceiver: ((SurfaceStats) -> Void)? = nil,
        windowHandle: WindowHandle? = nil,
        minWindowSize: (Float, Float) = (WindowOptions.defaultMinSize.x, WindowOptions.defaultMinSize.y),
        maxWindowSize: (Float, Float)? = nil,
        onReady: ((WindowHandle) -> Void)? = nil,
        launcher: Bool = false,
        releaseGpuWhenClosed: Bool = false,
        externalGpu: ExternalGpu? = nil,
        chrome: Chrome = .standard,
        titlebar: Titlebar? = nil,
        colorSpace: MacColorSpace = .srgb,
        wideColor: Bool = false,
        optionsTransparent: Bool = false,
        vsync: Bool = true,
        frameLatency: UInt8 = 2,
        resizeAnchor: ResizeAnchor = .topLeft,
        acceptsFirstMouseFlag: Bool = false,
        ambientFps: Float? = nil,
        unfocusedFps: Float? = nil,
        onPlacement: ((inout State, WindowPlacement, inout Tx) -> Bool)? = nil,
        onWindowGeometry: ((WindowGeometry) -> Void)? = nil,
        onWindowGeometryUpdate: ((inout State, WindowGeometry, inout Tx) -> Bool)? = nil,
        onPower: ((inout State, PowerEvent, inout Tx) -> Void)? = nil,
        onDisplays: ((inout State, [DisplayEvent], inout Tx) -> Void)? = nil,
        followScreenDisplayInfo: Bool = true
    ) {
        self.launcher = launcher
        self.releaseGpuWhenClosed = releaseGpuWhenClosed
        self.externalGpu = externalGpu
        self.chromeStyle = chrome
        self.customTitlebar = titlebar
        self.runtime = runtime
        self.renderer = renderer
        let gpuLoss = WindowGpuLoss(policy: runtime.gpuLossPolicy)
        gpuLoss.attach(to: renderer?.gpuTracker, shared: appShared,
                       handle: windowHandle ?? WindowHandle(key: "main"), waker: runtime.waker)
        self.gpuLoss = gpuLoss
        self.timeScale = timeScale
        self.compositor = compositor
        self.appShared = appShared
        self.shortcutGuard = shortcutGuard
        self.reports = reports
        self.nativeTrace = nativeTrace
        self.surfaceMeter = surfaceMeter
        self.loopActivity = surfaceMeter.map(AppleSurfaceLoopObserver.init)
        if let surfaceMeter {
            runtime.surfaceMeter = surfaceMeter
            windowHandle?.attachSurfaceMeter(surfaceMeter)
        }
        self.devStatsReceiver = devStatsReceiver
        self.windowHandle = windowHandle
        self.minWindowSize = minWindowSize
        self.maxWindowSize = maxWindowSize
        self.onReady = onReady
        self.macColorSpace = colorSpace
        self.optionsTransparent = optionsTransparent
        self.wideColor = wideColor
        self.vsyncEnabled = vsync
        self.frameLatency = frameLatency
        self.resizeAnchor = resizeAnchor
        self.acceptsFirstMouseFlag = acceptsFirstMouseFlag
        self.onPlacement = onPlacement
        self.onWindowGeometry = onWindowGeometry
        self.onWindowGeometryUpdate = onWindowGeometryUpdate
        self.onPower = onPower
        self.onDisplays = onDisplays
        self.followScreenDisplayInfo = followScreenDisplayInfo
        super.init(frame: frame)
        pressure = MemoryPressureWatch.Subscription(waker: Waker { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.handlePressure() }
        })
        if respectSystemAppearance {
            systemAppearanceWatch = MacSystemAppearanceWatch { [weak self] dark in
                guard let self else { return }
                self.runtime.systemDark = dark
                self.requestRender()
            }
        }
        if ambientFps != nil || unfocusedFps != nil {
            displayLinkDriver.setFrameRates(ambient: ambientFps, unfocused: unfocusedFps, focused: runtime.windowFocused)
        }
        self.wantsLayer = true
        if let renderer {
            metalLayer.device = renderer.device
            metalLayer.pixelFormat = wideColor ? .rgba16Float : (runtime.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb)
            metalLayer.framebufferOnly = true
            metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
            self.layer = metalLayer
            MacOSMetalLayerSurface.pinContents(
                metalLayer,
                colorSpace: colorSpace,
                wideColor: wideColor,
                wideColorBlend: runtime.srgbBlend ? .srgb : .linear,
                wideColorDepth: runtime.wideColorDepth(),
                anchor: resizeAnchor
            )
            MacOSMetalLayerSurface.configurePresent(
                metalLayer,
                vsync: vsync,
                frameLatency: frameLatency
            )
            // Cap drawables at 2 for launch AFTER `configurePresent` sets the steady-state count (2 for latency 1, 3 for latency 2).
            launchDrawables.cap(metalLayer)
        } else {
            cpuWindow = MacCPUWindow.install(in: self, colorSpace: colorSpace, anchor: resizeAnchor)
            cpuWindow?.prepareFrame(runtime)
        }
        if runtime.boundClipboard == nil {
            runtime.useClipboard(.shared)
        }
        if AppKitAccessibilityActivation.assistiveClientActive { _ = accessibilityHost }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    var activatingMouseEvent: Int?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        activatingMouseEvent = acceptsFirstMouseFlag ? event?.eventNumber : nil
        return acceptsFirstMouseFlag
    }

    /// Focus prologue matching `92b3a6cbb`: updates secure input before any early return, and
    /// stops the focus event when a launcher's first frame has not been notified yet or a stale
    /// focus-loss arrives for an already-key panel.
    func shouldProceedWithFocusChange(_ focused: Bool) -> Bool {
        let stale = !focused && (window?.isKeyWindow == true)
        if !stale {
            runtime.syncSecureInput(secureInputClaim, windowFocused: focused)
        }
        if launcher && !didFireReady { return false }
        if stale { return false }
        return true
    }

    func setWindowFocused(_ focused: Bool) {
        runtime.releaseInputHold()
        displayLinkDriver.setWindowFocused(focused)
        if let renderer, renderer.onWindowFocus(focused) {
            runtime.publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtime.runtimeId))
        }
        _ = pointerGrab.sync(runtime: runtime, focused: focused, setGrab: MacOSPointerGrab.apply)
        windowCursor.sync(runtime, focused: focused, on: self)
    }

    func updateResizeAnchor(_ anchor: ResizeAnchor) {
        resizeAnchor = anchor
        runtime.setFitResizeAnchor(anchor)
        if let cpuWindow { cpuWindow.frames.setAnchor(anchor); return }
        MacOSMetalLayerSurface.pinContents(
            metalLayer,
            colorSpace: macColorSpace,
            wideColor: wideColor,
            wideColorBlend: runtime.srgbBlend ? .srgb : .linear,
            wideColorDepth: runtime.wideColorDepth(),
            anchor: anchor
        )
    }

    func updateWindowLimits(_ limits: WindowSizeLimits) {
        if let window { windowFrameDriver.setLimits(limits, window: window) }
    }

    /// Transparent windows put the material host and the drawing view
    /// side by side in a common content view.
    static func installed(in window: NSWindow) -> RuneMetalHostView<State>? {
        guard let content = window.contentView else { return nil }
        if let direct = content as? RuneMetalHostView<State> { return direct }
        return content.subviews.first { $0 is RuneMetalHostView<State> } as? RuneMetalHostView<State>
    }

    func cancelFirstFitCentering() { runtime.cancelFirstFitCentering() }

    func setOuterFrame(_ position: (Double, Double), size: (Float, Float)) {
        guard let window else { return }
        runtime.cancelFirstFitCentering()
        _ = runtime.takeWindowFrameRequest()
        windowFrameDriver.supersedeFrameMove(window: window)
        RuneMacWindowConfig.setOuterFrame(position, size: size, on: window)
        reportPlacementAndGeometryIfChanged()
        requestRender()
    }

    func zoomWindow() {
        guard let window, RuneMacWindowConfig.zoom(window, beforeZoom: {
            windowFrameDriver.supersedeFrameMove(window: window)
        }) else { return }
        syncWindowChrome()
        reportPlacementAndGeometryIfChanged()
        requestRender()
    }

    func didHideWindowNow() {
        runtime.windowEffects.userAttention.apply(nil, to: window)
        displayLinkDriver.hideShadow()
        windowEffects.didHide(window)
        windowCursor.reset(in: self)
        launcherReveal?.hide()
        if launcher { runtime.setLiveVisible(false, at: nowSeconds()) }
        hiddenRefresh.reset()
        windowRest.step(.unseen)
        displayLinkDriver.coverAnswered(visible: false)
        if releaseGpuWhenClosed && !launcher {
            releaseClosedGraphics()
        } else {
            if !launcher && !ImageResidency.gpuBudgetActive() { runtime.dropImages() }
            shrinkHiddenDrawable()
        }
    }

    private func releaseClosedGraphics() {
        guard !terminalGpuFailure, graphics.hide() else { return }
        settledFrame = nil
        releasedWindow?()
        gpuLoss.disconnect()
        FrameCaptureHosting.cancel(runtime, .windowClosed)
        runtime.clearGpuLoss(renderer, handle: windowHandle, lostEpoch: nil)
        runtime.setGpuResourcesHosted(false)
        cpuWindow?.giveBack(all: true)
        if let renderer {
            MacOSMetalLayerSurface.shrinkForHide(layer: metalLayer, state: &hiddenDrawableState)
            LiveMetalSurfaces.attach(nil, to: self)
            renderer.releaseDamageRetained()
            compositor?.releaseGpu()
            renderer.detachGpu()
            self.renderer = nil
            metalLayer.device = nil
        }
        runtime.releaseHidden()
    }

    private func reopenGraphics() -> Bool {
        guard graphics.released else { return true }
        if cpuWindow != nil {
            graphics.show()
            reopenedWindow?()
            announceCreatedGeometry()
            runtime.markNeedsCommit(settle: true)
            return true
        }
        return !gpuRecovery.reopen(window: window, key: windowHandle?.key, externalGpu: externalGpu, install: { fresh in
            renderer = fresh
            runtime.installGpuTier(DisplayGpuAdapter(backend: .metal, device: fresh.device.name))
            LiveMetalSurfaces.attach(fresh, to: self)
            metalLayer.device = fresh.device
            gpuLoss.attach(to: fresh.gpuTracker, shared: appShared,
                           handle: windowHandle ?? WindowHandle(key: "main"), waker: runtime.waker)
            runtime.setGpuResourcesHosted(true)
            FrameCaptureHosting.host(runtime)
            graphics.show()
            restoreHiddenDrawable()
            runtime.markNeedsCommit(settle: true)
            windowHandle?.setFailure(nil)
            appShared?.setWindowError(nil)
            reopenedWindow?()
            announceCreatedGeometry()
        }, retry: { [weak self] in self?.requestRender() }, failed: { reason in
            stopTerminalInput(reason)
            windowHandle?.setFailure(reason)
            appShared?.setWindowError(reason)
            windowHandle?.updateVisibility(false)
            appShared?.setVisible(false)
            window?.orderOut(nil)
        })
    }

    private func shrinkHiddenDrawable() {
        settledFrame = nil
        guard HiddenDrawableState.shouldShrinkWindow(launcher: launcher, releaseGpu: false) else { return }
        if let cpuWindow { cpuWindow.frames.forget(); return }
        MacOSMetalLayerSurface.shrinkForHide(layer: metalLayer, state: &hiddenDrawableState)
    }

    private func restoreHiddenDrawable() {
        guard !graphics.released, cpuWindow == nil, hiddenDrawableState == .shrunk else { return }
        let target = targetExtent
        guard !target.occluded else { return }
        let size = target.layerSize
        if MacOSMetalLayerSurface.restoreOnWake(layer: metalLayer, state: &hiddenDrawableState, size: size) {
            configuredDrawable = target.pixels
            displayLinkDriver.surfaceConfigured()
            surfaceMeter?.configured()
        }
    }

    func applyBackdropFromHandle(_ backdrop: WindowBackdrop) {
        if let window {
            windowEffects.backdropChanged(backdrop, runtime: runtime, window: window, layer: contentLayer)
        }
        requestRender()
    }

    func deliverPowerEvent(_ event: PowerEvent) {
        guard let onPower else { return }
        runtime.update(at: nowSeconds()) { state, tx in
            onPower(&state, event, &tx)
        }
        requestRender()
    }

    func seedDisplayWatch(_ initial: [DisplayInfo]) {
        _ = displayWatch.seedFromFirstRead(initial: nil, firstRead: initial)
    }

    func attachDisplayWatch(_ watch: MacDisplayWatch) {
        macDisplayWatch = watch
    }

    func noteZoomCompleted(at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        zoomPressGuard.markZoomCompleted(at: timestamp)
    }

    func deliverDisplayChange() {
        // Clear `queued` immediately before sampling displays so any screen change arriving
        // during `DesktopDisplays.connected()` re-arms a fresh delivery (`display_watch.rs`).
        macDisplayWatch?.clearQueued()
        guard let onDisplays, let current = try? DesktopDisplays.connected() else { return }
        let events = displayWatch.applySnapshot(current)
        guard !events.isEmpty else { return }
        runtime.update(at: nowSeconds()) { state, tx in
            onDisplays(&state, events, &tx)
        }
        requestRender()
    }

    private var geometryAnnounced = false

    fileprivate func announceCreatedGeometry() {
        geometryAnnounced = true
        windowPlacementDelivery.resetGeometry()
        syncWindowChrome()
        reportPlacementAndGeometryIfChanged()
    }

    private func reportPlacementAndGeometryIfChanged() {
        guard geometryAnnounced, let window else { return }
        windowPlacementDelivery.report(runtime: runtime, onPlacement: onPlacement, onGeometry: onWindowGeometry,
                                       onGeometryUpdate: onWindowGeometryUpdate, observeNativeEvents: true) { RuneMacWindowConfig.placement(of: window) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef {
            removeTrackingArea(old)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncGeometryAndRender()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDisplayRenderingInfo(requestRedraw: false)
        syncGeometryAndRender()
    }

    private func syncDisplayRenderingInfo(requestRedraw: Bool = true) {
        guard followScreenDisplayInfo, let screen = window?.screen ?? NSScreen.main else { return }
        let info = DesktopDisplays.renderingInfo(forScreen: screen)
        if runtime.setDisplayRenderingInfo(info), requestRedraw {
            requestRender()
        }
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        displayLinkDriver.cancelPreparedFrame()
        windowFrameDriver.userStartedResizing(window: window)
        materialHost?.setLiveResizing(true, mode: MaterialMode.launchMode)
        if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: false, live: true, host: materialHost, layer: metalLayer) }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        // AppKit may lower NSWindow.inLiveResize after notifying the view.
        windowCursor.flush(runtime, on: self)
        DispatchQueue.main.async { [weak self] in
            if let self { self.windowCursor.flush(self.runtime, on: self) }
        }
        materialHost?.setLiveResizing(false, mode: MaterialMode.launchMode)
        if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: windowFrameDriver.isMoving, live: false, host: materialHost, layer: metalLayer) }
    }

    private func syncGeometryAndRender() {
        runtime.releaseInputHold()
        let target = targetExtent
        launcherReveal?.resized(in: self, to: target)
        guard !target.occluded else { return }
        configuredDrawable = target.pixels
        let scale = CGFloat(target.scale)
        let size = target.layerSize
        if let cpuWindow {
            if contentLayer.contentsScale != scale || size.width != CGFloat(cpuWindow.frames.target.width)
                || size.height != CGFloat(cpuWindow.frames.target.height) {
                cpuWindow.frames.forget()
                surfaceMeter?.configured()
            }
            contentLayer.contentsScale = scale
            cpuWindow.frames.setScale(Double(scale))
        } else {
            if metalLayer.contentsScale != scale || metalLayer.drawableSize != size {
                displayLinkDriver.cancelPreparedFrame()
                displayLinkDriver.redrawShadow()
                hiddenDrawableState.step(.configured)
                displayLinkDriver.surfaceConfigured()
                if size.width > 0 && size.height > 0 { surfaceMeter?.configured() }
            }
            metalLayer.contentsScale = scale
            metalLayer.drawableSize = size
        }
        let newVP = target.logical
        if windowFrameDriver.isMoving || windowFrameDriver.takeJumpIfMatching(viewport: newVP) {
            runtime.stepViewport(newVP, pixelScale: Float(scale))
        } else {
            runtime.setViewport(newVP, pixelScale: Float(scale))
        }
        // Resized / ScaleFactorChanged re-sync the chrome (`window/events.rs`).
        syncWindowChrome()
        reportPlacementAndGeometryIfChanged()
        renderTick()
    }

    /// `window/chrome.rs::sync_chrome` for this window's `App::chrome` and `App::titlebar`.
    fileprivate func syncWindowChrome() {
        guard let w = window else { return }
        runtime.syncWindowChrome(
            window: w,
            chrome: chromeStyle,
            titlebar: customTitlebar,
            fullScreenState: chromeWatch?.fullScreenState
        )
    }

    /// Syncs the chrome now and again on full screen and uncovering (`window/sight.rs`).
    fileprivate func attachChromeSync() {
        guard let w = window else { return }
        chromeWatch = WindowChromeWatch(window: w) { [weak self] _ in
            self?.settledFrame = nil
            self?.loopFrame.touched()
            self?.syncWindowChrome()
            self?.reportPlacementAndGeometryIfChanged()
            self?.requestRender()
        }
        syncWindowChrome()
        coverWatch = WindowCoverWatch(window: w) { [weak self] occluded in
            self?.coverChanged(occluded: occluded)
        }
    }

    /// The window was covered or uncovered, minimising included (`Host::set_cover`).
    private func coverChanged(occluded: Bool) {
        runtime.releaseInputHold()
        observeWindowInput(.occluded(occluded))
        displayLinkDriver.coverAnswered(visible: window?.isVisible == true)
        settledFrame = nil
        if occluded, let window {
            windowEffects.occlude(runtime, window: window, layer: contentLayer, handle: windowHandle, at: nowSeconds())
        }
        let launchRedraw = !occluded && displayLinkDriver.launchUncovered()
        switch coverDriver.setOccluded(occluded, runtime: runtime, at: nowSeconds()) {
        case .rest:
            surfaceMeter?.setPacing(.idle)
            windowRest.step(.unseen)
            shrinkHiddenDrawable()
            sleepUntilRuntimeWake()
        case .redraw:
            restoreHiddenDrawable()
            requestRender()
        case .none:
            if !occluded {
                restoreHiddenDrawable()
                if launchRedraw { requestRender() }
                else if !displayLinkDriver.isRunning { sleepUntilRuntimeWake() }
            }
        }
    }

    /// A wake, due timer or redraw for a shown window that can't draw (`covered_step`): `poll`,
    /// due timers and queued input run, and while an assistive client reads the window what
    /// changed builds at once for it (`Runtime::covered_wake`); nothing draws or moves.
    private func coveredTick(at t: Double) {
        stopTimer()
        let committed = coverDriver.step(runtime, at: t)
        // `on_ready` starts an app's live work, so it can't wait on a drawable: the first frame
        // skipped for being off screen runs it; the window isn't ready until it draws
        // (`FirstFrame::skipped`).
        runOnReadyOnce()
        // What the step asked of the shell goes out now (`self.shell(event_loop)`).
        if runtime.applyMacShellRequests(to: window, launcher: launcher) { return }
        applyWindowFrameRequest(at: t)
        pumpPlatformActions()
        // The reader gets the tree the covered step committed, held words or an attaching
        // reader's follow-up, and words said since the last update, as a drawn frame's stamp.
        syncPlatformBridges(treeCommitted: committed)
        sleepUntilRuntimeWake()
    }

    /// `App::on_ready`, once per window: at its first drawn frame or first covered one.
    private func runOnReadyOnce() {
        guard !didRunOnReady else { return }
        finishWindowSetup(presented: false)
        didRunOnReady = true
        if let wh = windowHandle {
            if let number = window?.windowNumber, number > 0 { wh.setWindowNumber(UInt32(number)) }
            onReady?(wh)
        }
    }

    /// A `Tx.setWindowFrame` the runtime holds goes to the window (`window/frame.rs`).
    fileprivate func applyWindowFrameRequest(at t: Double) {
        guard let w = window else { return }
        windowEffects.step(runtime, window: w, layer: contentLayer, handle: windowHandle,
                           at: t, canDraw: coverDriver.canDraw)
        windowFrameDriver.syncOptions(window: w, from: runtime, anchor: updateResizeAnchor)
        guard let frameReq = runtime.takeWindowFrameRequest(), frameReq.hasFrameChange else { return }
        let scale = Float(MacOSWindowOrigin.backingScale(of: w))
        windowFrameDriver.applyRequest(
            frameReq,
            window: w,
            now: t,
            minSize: windowFrameDriver.limits?.min ?? minWindowSize,
            maxSize: windowFrameDriver.limits.map(\.max) ?? maxWindowSize,
            scale: scale,
            painting: w.isVisible && !w.isMiniaturized && coverDriver.canDraw,
            anchor: resizeAnchor
        ) { [weak self] vp, sc in
            self?.runtime.stepViewport(vp, pixelScale: sc)
        }
    }

    func stopTimer() {
        displayLinkDriver.stop()
        if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: false, live: inLiveResize, host: materialHost, layer: metalLayer) }
        if let w = window {
            windowFrameDriver.landFrame(window: w)
        }
    }

    fileprivate func cancelPreparedText() {
        windowCursor.reset(in: self)
        windowRest.cancel()
        textIdleObserver = nil
        runtime.cancelPreparedText()
    }

    private func flushRest(_ delivery: WindowRestDelivery) {
        delivery.flush(
            shell: {
                guard !runtime.applyMacShellRequests(to: window, launcher: launcher) else { return }
                applyWindowFrameRequest(at: nowSeconds())
                pumpPlatformActions()
            },
            publish: {
                let shown = window?.isVisible == true && windowHandle?.isClosed != true
                appShared?.setVisible(shown)
                windowHandle?.updateVisibility(shown, minimized: window?.isMiniaturized == true)
            },
            ended: { windowHandle?.isClosed == true || QuitLifecycle.isQuitting || QuitCleanupRegistry.shared.hasPendingQuit },
            frameRequested: { coverDriver.canDraw && displayLinkDriver.isRunning },
            schedule: { scheduleRestWake() }
        )
    }

    private func scheduleRestWake() {
        if window?.isVisible == true || window?.isMiniaturized == true {
            sleepUntilRuntimeWake()
            return
        }
        let deadline = runtime.windowWakeDeadline(covered: true)
        guard inspection?.clock.mode != .virtual else { return }
        windowRest.scheduleHiddenWake(until: deadline, now: nowSeconds(), timeScale: timeScale) { [weak self] in
            guard let self, windowHandle?.isClosed != true, window?.isVisible != true else { return }
            let clock = nowSeconds()
            _ = runtime.drainHiddenProducer(at: clock, launcher: launcher)
            flushRest(WindowRestDelivery(effect: .giveBackAll, ranHook: true, wake: (runtime, clock)))
        }
    }

    private func sleepUntilRuntimeWake(afterPacedFrame: Bool = false) {
        guard let window, window.isVisible || window.isMiniaturized else { stopTimer(); return }
        if windowFrameDriver.isMoving {
            if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: false, live: inLiveResize, host: materialHost, layer: metalLayer) }
        }
        windowFrameDriver.landFrame(window: window)
        let deadline = inspection?.clock.mode == .virtual ? nil : runtime.windowWakeDeadline(covered: !coverDriver.canDraw)
        displayLinkDriver.sleep(until: deadline, now: nowSeconds(), timeScale: timeScale, afterPacedFrame: afterPacedFrame)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        systemAppearanceWatch?.refresh()
    }

    @_disfavoredOverload
    func requestRender() { requestRender(file: #fileID, line: #line) }

    func requestRender(file: StaticString = #fileID, line: UInt = #line) {
        LiveFrameLog.current?.asked(file: file, line: line)
        renderTick()
    }

    private func nowSeconds() -> Double {
        let wall = CACurrentMediaTime()
        let elapsed = (wall - startTime) * timeScale
        return inspection?.nativeTime(elapsed, at: wall, scale: timeScale) ?? elapsed
    }

    internal func currentElapsedTime() -> Double {
        nowSeconds()
    }

    fileprivate func applyReopenRequests() {
        let requests = drainAppUpdates(at: nowSeconds())
        guard requests?.quit != true, requests?.relaunch != true, requests?.window != .close else { return }
        _ = runtime.applyMacShellRequests(to: window, launcher: launcher)
    }

    private func drainAppUpdates(at t: Double) -> AppDrainedRequests<State>? {
        shortcutGuard?.drain()
        _ = runtime.takeHoldFrame()
        let drained: AppDrainedRequests<State>? = if let appShared {
            if let shortcutGuard {
                shortcutGuard.withReceiving {
                    appShared.applyStateUpdates(to: runtime, at: t)
                }
            } else {
                appShared.applyStateUpdates(to: runtime, at: t)
            }
        } else {
            nil
        }
        if let drained {
            if !drained.orderedUpdates.isEmpty {
                runtime.armInputHold(canHold: canHoldInputFrame && drained.pollOnly && !runtime.isAnimating &&
                    compositor?.isAnimating != true)
            } else if !drained.isEmpty {
                runtime.releaseInputHold()
            }
            if drained.hotDidDrain {
                settledFrame = nil
                displayLinkDriver.markUrgent()
                cancelActiveModals()
            }
            applyDrainedRequests(drained)
        }
        return drained
    }

    fileprivate func prepareOffscreenInput(at t: Double) {
        runtime.prepareOffscreenInput(compositor, at: t)
    }

    fileprivate func offscreenWake(shell: () -> Void) -> OffscreenUpdate? {
        guard !handleGpuLoss(), let renderer else { return nil }
        return runtime.runOffscreenTurn(
            compositor, gpu: OffscreenGPU(renderer),
            invalidate: {
                settledFrame = nil
                renderer.invalidateDamage()
            }, applyShell: shell
        )
    }

    /// The display link can be parked or waiting for a drawable. A native app
    /// wake must still run compositor work on the window thread.
    private func finishColdTrim(framed: Bool) {
        guard !graphics.released, !terminalGpuFailure else { return }
        runtime.finishWindowColdTrim(framed: framed) {
            guard let renderer else { cpuWindow?.trimUnused(); return }
            renderer.trimSpareToWarm()
            runtime.publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtime.runtimeId))
        }
    }

    fileprivate func serviceAppWake() {
        let log = LiveFrameLog.current
        let began = log == nil ? 0 : RuneExecutionContext.uptimeNanoseconds
        defer { log?.wake(start: began) }
        if handleGpuLoss() { return }
        guard compositor != nil, renderer != nil else { renderTick(origin: .app); return }
        let t = nowSeconds()
        prepareOffscreenInput(at: t)
        let requests = drainAppUpdates(at: t)
        if requests?.quit == true || requests?.relaunch == true || requests?.window == .close { return }
        var closing = false
        let update = offscreenWake {
            closing = runtime.applyMacShellRequests(to: window, launcher: launcher)
            if !closing { applyWindowFrameRequest(at: t) }
        }
        guard !closing else { return }
        defer { finishColdTrim(framed: false) }
        if update == nil, let requests,
           runtime.keepResting(after: requests, at: t, compositorAnimating: compositor?.isAnimating == true) {
            if runtime.applyMacShellRequests(to: window, launcher: launcher) { return }
            applyWindowFrameRequest(at: t)
            pumpPlatformActions()
            sleepUntilRuntimeWake()
            return
        }
        if update?.redraw != false || runtime.isStale || runtime.windowEffects.hasWork
            || runtime.isAnimating || compositor?.isAnimating == true {
            requestRender()
        } else {
            sleepUntilRuntimeWake()
        }
    }

    private func stopTerminalInput(_ reason: String) {
        displayLinkDriver.stop()
        launcherReveal?.hide()
        runtime.windDownTerminalGpu(reason)
        reports?.clearInput()
        runtime.syncSecureInput(secureInputClaim, windowFocused: false)
        _ = pointerGrab.sync(runtime: runtime, focused: false, setGrab: MacOSPointerGrab.apply)
        textInputBridge.sync(imeText: nil, caretScreenRect: .zero, cancelExisting: true, in: self)
        inputContextHost.sync(false, in: self, bridge: textInputBridge)
        windowCursor.reset(in: self)
    }

    private func dropFailedRenderer() {
        if gpuLoss.failed { stopTerminalInput(gpuLoss.reason ?? "The window's GPU is unavailable") }
        settledFrame = nil
        hiddenRefresh.reset()
        stopTimer()
        FrameCaptureHosting.cancel(runtime, .deviceLost)
        guard let renderer else { cpuWindow?.close(); return }
        runtime.clearGpuLoss(renderer, handle: windowHandle,
                             lostEpoch: renderer.gpuTracker.isLost ? renderer.deviceKey.rawValue : nil)
        renderer.releaseDamageRetained()
        compositor?.releaseGpu()
        renderer.detachGpu()
    }

    private func handleGpuLoss() -> Bool {
        if drainingFailedGpu { return true }
        if gpuLoss.policy == .recover && !gpuRecovery.failed {
            guard let current = renderer, current.gpuTracker.isLost else { return false }
            guard !gpuLoss.terminal.hasLiveTexture else { return true }
            drainingFailedGpu = true
            defer { drainingFailedGpu = false }
            return gpuRecovery.suspend(
                current, window: window, key: windowHandle?.key ?? "main",
                release: {
                    gpuLoss.disconnect()
                    dropFailedRenderer()
                    displayLinkDriver.surfaceConfigured()
                },
                install: { fresh in
                    renderer = fresh
                    runtime.installGpuTier(DisplayGpuAdapter(backend: .metal, device: fresh.device.name))
                    LiveMetalSurfaces.attach(fresh, to: self)
                    metalLayer.device = fresh.device
                    gpuLoss.attach(to: fresh.gpuTracker, shared: appShared,
                                   handle: windowHandle ?? WindowHandle(key: "main"), waker: runtime.waker)
                    runtime.markNeedsCommit(settle: true)
                    FrameCaptureHosting.host(runtime)
                    windowHandle?.setFailure(nil)
                    appShared?.setWindowError(nil)
                    surfaceMeter?.configured()
                },
                retry: { [weak self] in self?.requestRender() },
                failed: { reason in
                    stopTerminalInput(reason)
                    windowHandle?.setFailure(reason)
                    appShared?.setWindowError(reason)
                    windowHandle?.updateVisibility(false)
                    appShared?.setVisible(false)
                    window?.orderOut(nil)
                }
            )
        }
        guard gpuRecovery.failed || gpuLoss.pollLoss() else { return false }
        drainingFailedGpu = true
        defer { drainingFailedGpu = false }
        if gpuLoss.enterTeardown() { dropFailedRenderer() }
        let t = nowSeconds()
        _ = drainAppUpdates(at: t)
        _ = runtime.pollHidden()
        _ = runtime.applyMacShellRequests(to: window, launcher: launcher)
        return true
    }

    private func renderTick(origin: DesktopFrameWake = .redraw) {
        graphics.beginFrame()
        defer { if graphics.endFrame() { releaseClosedGraphics() } }
        if handleGpuLoss() { return }
        renderer?.releaseTimerIfUnobserved(reports?.obsFastPathTarget != nil)
        windowCursor.flush(runtime, on: self)
        guard bounds.width > 0 && bounds.height > 0 else { return }
        guard nativeTrace?.reachedLimit != true else { return }
        if let window, window.isVisible, coverDriver.canDraw {
            if displayLinkDriver.nativelyOccluded(window) {
                coverChanged(occluded: true)
            } else {
                restoreHiddenDrawable()
            }
        }
        let paced = window?.isVisible == true && coverDriver.canDraw && !inLiveResize
        let fromDisplayTick = origin == .redraw && paced && displayLinkDriver.canCompareTick
        let opportunity = displayLinkDriver.beginFrame(in: self, paced: paced && cpuWindow == nil)
        guard let targetTimestamp = opportunity.target else { return }
        var feedbackReady = false
        defer {
            runtime.flushWindowHaptics(play: feedbackReady && coverDriver.canDraw && window?.isVisible == true)
            finishColdTrim(framed: true)
        }
        defer { displayLinkDriver.endFrame() }
        let wall = targetTimestamp ?? CACurrentMediaTime()
        let elapsed = max(lastFrameTime, (wall - startTime) * timeScale)
        let t = inspection?.nativeTime(elapsed, at: wall, scale: timeScale, frame: coverDriver.canDraw) ?? elapsed
        runtime.flushMacEdr(window, at: t)
        let dt = Float(max(0.0, t - lastFrameTime))
        lastFrameTime = t

        applyWindowFrameRequest(at: t)
        let movingFrame = windowFrameDriver.isMoving
        if movingFrame {
            if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: true, live: inLiveResize, host: materialHost, layer: metalLayer) }
        }
        var finishingAfterPreparation = false
        func finishWindowMotion() {
            if movingFrame && !windowFrameDriver.isMoving {
                if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: false, live: inLiveResize, host: materialHost, layer: metalLayer) }
            }
        }
        defer { if !finishingAfterPreparation { finishWindowMotion() } }
        if let w = window {
            let scale = Float(MacOSWindowOrigin.backingScale(of: w))
            _ = windowFrameDriver.step(window: w, now: t, scale: scale, resting: runtime.windowResting) { [weak self] vp, sc in
                self?.runtime.stepViewport(vp, pixelScale: sc)
            }
        }
        runtime.windowResting = !(inLiveResize || windowFrameDriver.isMoving || runtime.windowEffects.hasWork)

        // A shader compiler wake can change pixels without changing
        // instance bytes or the set of published model values.
        if origin == .app || !canHoldInputFrame || !runtime.windowResting {
            runtime.releaseInputHold()
        }
        if renderer?.takeAsyncPipelineRefresh() == true {
            settledFrame = nil
            runtime.releaseInputHold()
        }
        let appWake = QuietAppWake(
            producerOnly: origin == .app && compositor == nil,
            rested: settledFrame != nil && paced && runtime.windowResting && !displayLinkDriver.slotBusy,
            clean: origin == .app && runtime.quietAppEligible)
        let wasShown = window?.isVisible == true || window?.isMiniaturized == true
        let requests = drainAppUpdates(at: t)
        if canHoldInputFrame, let delay = runtime.inputHoldRemaining(at: RuneExecutionContext.hostUptime) {
            let now = nowSeconds()
            displayLinkDriver.sleep(until: now + delay * timeScale, now: now, timeScale: timeScale)
            return
        }
        let quietTick = fromDisplayTick && targetTimestamp != nil && runtime.windowResting &&
            compositor == nil && requests?.pollOnly != false && runtime.quietTickEligible &&
            nativeTrace == nil && inspection == nil && settledFrame?.comparable == true &&
            materialHost?.requiresSync(mode: .launchMode) != true
        let wake = appWake.admit(displayLinkDriver.isDeadlineTick ? .timer : (quietTick ? .displayTick : origin),
                                  pollOnly: requests?.pollOnly != false, pending: false,
                                  clean: appWake.armed && runtime.quietAppEligible,
                                  urgent: opportunity == .urgentNow)
        syncNativeMenus()
        var producer: (work: WakeWork, polled: Bool)?
        if origin == .app, !displayLinkDriver.isDeadlineTick, opportunity != .urgentNow, didFireReady,
           inspection == nil, nativeTrace == nil, !displayLinkDriver.presumesShown,
           materialHost?.requiresSync(mode: .launchMode) != true, launcherReveal?.preparing != true {
            let quiet = requests.map {
                runtime.keepResting(after: $0, at: t, compositorAnimating: compositor?.isAnimating == true)
            } ?? false
            let facts = WakeFacts(window: window != nil, launcher: launcher,
                                  visible: window?.isVisible == true || window?.isMiniaturized == true,
                                  wasShown: wasShown, changed: requests?.changedByUpdates == true ||
                                    requests?.hotDidDrain == true || runtime.launcherFrameStale || runtime.hiddenFrameUrgent,
                                  quiet: quiet, covered: !coverDriver.canDraw)
            producer = WakeWork.forProducer(facts, source: runtime, at: t) { false }
            if producer?.work == .nothing {
                if runtime.applyMacShellRequests(to: window, launcher: launcher) { return }
                applyWindowFrameRequest(at: t)
                pumpPlatformActions()
                sleepUntilRuntimeWake()
                return
            }
        }
        let hiddenLauncher = launcher && window?.isVisible == false && window?.isMiniaturized == false
        if !hiddenRefresh.admit(hidden: hiddenLauncher, urgent: !didFireReady || runtime.hiddenFrameUrgent || launcherReveal?.preparing == true,
                                wake: { [weak self] in self?.requestRender() }) {
            if producer?.polled != true { _ = runtime.pollHidden() }
            if runtime.applyMacShellRequests(to: window, launcher: launcher) { return }
            applyWindowFrameRequest(at: t)
            pumpPlatformActions()
            stopTimer()
            return
        }
        if producer?.work == .coveredFrame || (!coverDriver.canDraw && !hiddenLauncher) {
            surfaceMeter?.setPacing(.idle)
            surfaceMeter?.skipped()
            coveredTick(at: t)
            return
        }
        if graphics.released {
            guard window?.isVisible == true else { coveredTick(at: t); return }
            guard reopenGraphics() else { return }
        }
        var closedDuringPoll = false
        if runtime.pollWindowWake(
            at: t, wake: wake, blocked: !paced || inspection != nil || nativeTrace != nil ||
                displayLinkDriver.presumesShown || materialHost?.requiresSync(mode: .launchMode) == true,
            resting: settledFrame != nil && runtime.windowResting && !displayLinkDriver.slotBusy && opportunity != .urgentNow,
            compositorAnimating: { compositor?.isAnimating == true },
            flushShell: {
                closedDuringPoll = runtime.applyMacShellRequests(to: window, launcher: launcher)
                return !closedDuringPoll && window?.isVisible == true && coverDriver.canDraw
            }
        ) == false {
            if closedDuringPoll || runtime.applyMacShellRequests(to: window, launcher: launcher) { return }
            applyWindowFrameRequest(at: t)
            pumpPlatformActions()
            sleepUntilRuntimeWake()
            return
        }

        let materialMode = MaterialMode.launchMode
        if renderer != nil {
            runtime.nativeMaterials = window?.isOpaque == false && materialMode != .fallback
        }

        let commitsBefore = runtime.viewCommitCount
        let updateStart = CACurrentMediaTime()
        let attempt = FrameRedraw(reports, runtime: runtime, liveWindow: true)
        nativeTrace?.begin(runtime, now: updateStart,
                           refreshHz: displayLinkDriver.refreshHz)
        guard let renderer else {
            guard let cpuWindow else { return }
            attempt?.latchInput()
            let result = cpuWindow.draw(
                runtime, in: self, nativeViews: nativeViewHost,
                materialHost: { RuneMaterialHost.forCPU(&self.materialHost, active: $0, in: self) },
                at: t, started: updateStart,
                force: !didFireReady || windowFrameDriver.isMoving || launcherReveal?.preparing == true || inspection != nil ||
                    nativeTrace != nil || runtime.hasPendingAfterPresented,
                reports: reports, compositor: compositor, timing: attempt
            ) {
                windowBackground.update(window, runtime: runtime, transparent: optionsTransparent,
                                        colorSpace: macColorSpace, wideColor: wideColor)
                if runtime.takeTitlebarChanged(), window != nil {
                    syncWindowChrome()
                    DispatchQueue.main.async { [weak self] in self?.requestRender() }
                }
                if runtime.applyMacShellRequests(to: window, launcher: launcher) { return true }
                applyWindowFrameRequest(at: t)
                return false
            }
            let frozen = inspection?.clock.mode == .virtual
            func needsNextCPUFrame() -> Bool {
                !frozen && (runtime.windowHasFrameWork || nativeTrace?.keepsDrawing == true ||
                    (timeScale > 0 && (runtime.isAnimating || windowFrameDriver.isMoving || runtime.windowEffects.hasWork)))
            }
            surfaceMeter?.redraw(paced: inLiveResize || displayLinkDriver.isDeadlineTick)
            var retry = false
            let accessibilityOutcome: FrameOutcome
            switch result {
            case .closed: return
            case .blocked:
                accessibilityOutcome = .skipped
                surfaceMeter?.skipped()
                retry = true
            case .unchanged:
                accessibilityOutcome = .unchanged
                feedbackReady = !hiddenLauncher
                surfaceMeter?.skipped()
            case .submitted(let submitted):
                accessibilityOutcome = .drawn
                finishWindowSetup(presented: true)
                feedbackReady = !hiddenLauncher
                hiddenRefresh.submitted(hidden: hiddenLauncher)
                nativeTrace?.submitted(runtime, at: submitted, started: updateStart, target: nil, sequence: nil,
                                       continuous: needsNextCPUFrame(), hz: 1 / MacCPUWindow.frameInterval(in: self))
                if !hiddenLauncher {
                    _ = surfaceMeter?.presented()
                    windowRest.step(.drew(now: ProcessInfo.processInfo.systemUptime, lowMemory: MemoryPressureWatch.shared.lowMemory))
                }
                windowScript?.drewFrame()
                if !hiddenLauncher { LaunchMarks.framePresented() }
                inspector?.presented(inspection)
                if textIdleObserver == nil { textIdleObserver = AppleTextIdleObserver(runtime: runtime) }
                submittedFrame(width: cpuWindow.frames.target.width, height: cpuWindow.frames.target.height)
                if nativeTrace?.reachedLimit == true {
                    stopTimer()
                    DispatchQueue.main.async {
                        RuneStartup.started { try self.nativeTrace?.finish() }
                        NSApplication.shared.terminate(nil)
                    }
                    return
                }
            }
            pumpPlatformActions()
            syncPlatformBridges(treeCommitted: runtime.viewCommitCount != commitsBefore, outcome: accessibilityOutcome)
            let pacing = MacCPUPacing.next(hidden: hiddenLauncher, idle: !retry && !needsNextCPUFrame(),
                                           traceFrames: nativeTrace?.keepsDrawing == true)
            if pacing == .backoff {
                displayLinkDriver.sleep(until: MacCPUWindow.frameInterval(in: self), now: 0, timeScale: 1)
                surfaceMeter?.setPacing(.unpaced)
            } else {
                if hiddenLauncher && window?.isVisible != true { stopTimer() } else { sleepUntilRuntimeWake() }
                surfaceMeter?.setPacing(.idle)
            }
            if let devStatsReceiver, let surfaceMeter { devStatsReceiver(surfaceMeter.currentStats()) }
            return
        }
        renderer.matchWindowLayers(wide: wideColor)
        runtime.serviceGpuResources(renderer, at: t)
        runtime.nativeDotCycles = inspection == nil && nativeTrace == nil && compositor?.drawsOwnContent != true
            && materialMode != .unsynced
        attempt?.latchInput()
        let holdShapes = (displayLinkDriver.isDeadlineTick || quietTick) && settledFrame?.comparable == true &&
            runtime.canHoldPassiveShapes
        var renderFrame = FrameStageEmitter.withStage(.runtime) {
            let gate = LoopGate(hidden: window?.isVisible != true, liveResize: inLiveResize,
                                tracing: nativeTrace != nil || inspection != nil, frameMoving: windowFrameDriver.isMoving,
                                compositorAnimating: compositor?.isAnimating == true,
                                nativeBlocking: displayLinkDriver.presumesShown ||
                                    materialHost?.requiresSync(mode: materialMode) == true)
            return runtime.retainedHostFrame(
                renderer, at: t, refreshHz: displayLinkDriver.refreshHz, gate: gate,
                compositorDrawsOwn: compositor?.drawsOwnContent == true, hasAlpha: !metalLayer.isOpaque
            ) {
                if holdShapes {
                    return runtime.holdPassiveShapes { renderer.frame(runtime, at: t, asynchronousSubtrees: true) }
                }
                return renderer.frame(runtime, at: t, asynchronousSubtrees: true)
            }
        }
        runtime.nativeDotCycles = false
        windowBackground.update(window, runtime: runtime, transparent: optionsTransparent,
                                colorSpace: macColorSpace, wideColor: wideColor,
                                nativeMaterials: runtime.nativeMaterials && !renderFrame.materials.isEmpty)
        let blendReady = displayLinkDriver.applyBlend(
            metalLayer, srgbBlend: renderFrame.srgbBlend, wideColor: wideColor, meter: surfaceMeter,
            depth: runtime.wideColorDepth())
        var dotDraws = runtime.hostDotCycles
        if runtime.hasPendingGpuResourceReads && runtime.serviceGpuResources(renderer, at: t) {
            runtime.waker.wake()
        }
        if !metalLayer.isOpaque { renderFrame.clearColor = .zero }
        // A new `Cx::set_titlebar` / `Cx::titlebar_height` moves the traffic lights and the band
        // (`window/lifecycle.rs` `take_titlebar_changed`); changed insets re-run the view next.
        if runtime.takeTitlebarChanged(), window != nil {
            syncWindowChrome()
            DispatchQueue.main.async { [weak self] in self?.requestRender() }
        }


        if runtime.applyMacShellRequests(to: window, launcher: launcher) { return }

        applyWindowFrameRequest(at: t)
        func needsFrame() -> Bool {
            runtime.windowHasFrameWork || nativeTrace?.keepsDrawing == true ||
                (timeScale > 0 && (runtime.isAnimating || compositor?.isAnimating == true || windowFrameDriver.isMoving || runtime.windowEffects.hasWork))
        }
        let frozen = inspection?.clock.mode == .virtual
        let needsNext = !frozen && needsFrame()
        let wakeAt = needsNext || frozen ? nil : runtime.windowWakeDeadline(covered: false)
        let timerWantsFrame = paced && timeScale > 0 && WindowPacingConstants.timerWantsFrame(
            wakeDue: wakeAt,
            nextFrame: t + timeScale / displayLinkDriver.refreshHz,
            timeScale: timeScale
        )
        let continuous = needsNext || timerWantsFrame
        _ = loopFrame.onlyLoops()
        _ = AppIconRegistry.settle(isLaunching: false)
        let materialsResting = materialHost?.canRest(draws: renderFrame.materials, scale: metalLayer.contentsScale,
                                                     mode: materialMode)
            ?? (!runtime.nativeMaterials || renderFrame.materials.isEmpty)
        let canRest = nativeViewHost.matches(runtime, in: self, scale: Float(metalLayer.contentsScale))
            && dotCycleLayers.matches(dotDraws, in: metalLayer, color: .init(colorSpace: macColorSpace, wideColor: wideColor)) && inspection?.redraw != true
            && !continuous && paced && materialsResting && nativeTrace == nil &&
            compositor?.isAnimating != true &&
            !runtime.hasPendingFrameCaptures && !runtime.hasPendingAfterPresented &&
            runtime.retainedHostSubmission == nil
        let surfaceIdentity = PresentedSurface(
            swap: surfaceMeter?.totalsSnapshot().configures ?? 0, hasAlpha: !metalLayer.isOpaque,
            corners: Float(metalLayer.cornerRadius), format: UInt64(metalLayer.pixelFormat.rawValue),
            alphaMode: metalLayer.isOpaque ? .opaque : .premultiplied)
        var restingFrame = canRest ? runtime.snapshotForRest(renderFrame, surface: surfaceIdentity, composed: compositor != nil) : nil
        surfaceMeter?.redraw(paced: targetTimestamp != nil || displayLinkDriver.isDeadlineTick)
        let quietStepped = wake != .redraw && !displayLinkDriver.presumesShown &&
            settledFrame != nil && surfaceIdentity.swap != 0 &&
            nativeTrace == nil && inspection == nil && runtime.retainedHostSubmission == nil
        if blendReady, quietStepped, let restingFrame, restingFrame.unchanged(since: settledFrame),
           runtime.canReuseWindowFrame(renderFrame, wake: wake) {
            restingFrame.restoreUnchangedUpload(since: settledFrame)
            feedbackReady = !hiddenLauncher
            attempt?.unchanged(presentsAt: targetTimestamp)
            attempt?.end()
            pumpPlatformActions(frame: renderFrame)
            syncPlatformBridges(treeCommitted: runtime.viewCommitCount != commitsBefore, outcome: .unchanged)
            if wake == .displayTick { displayLinkDriver.unclaimPacing() }
            sleepUntilRuntimeWake(afterPacedFrame: wake == .displayTick)
            surfaceMeter?.setPacing(displayLinkDriver.pacing)
            return
        }
        settledFrame = nil

        if holdShapes, let promoted = runtime.promotePassiveShapes(renderer) {
            renderFrame = promoted
            if !metalLayer.isOpaque { renderFrame.clearColor = .zero }
            if canRest { restingFrame = runtime.snapshotForRest(renderFrame, surface: surfaceIdentity, composed: compositor != nil) }
        }
        var committed = runtime.viewCommitCount != commitsBefore
        var liveLatch = PostAcquireLive()
        let preAcquireStep = max(0, CACurrentMediaTime() - updateStart)
        finishingAfterPreparation = true
        attempt?.suspend()
        displayLinkDriver.finishPreparation(onCancel: {
            self.runtime.abortRetainedHostDraw()
            attempt?.skipped(.surface)
            attempt?.end()
            finishWindowMotion()
        }) { [self] in
            attempt?.resume()
            defer { if runtime.retainedHostSubmission != nil { runtime.abortRetainedHostDraw() } }
            defer { attempt?.end() }
            defer { finishWindowMotion() }
            guard !paced || (window?.isVisible == true && coverDriver.canDraw) else {
                attempt?.skipped(.covered)
                return
            }
            guard bounds.width > 0, bounds.height > 0,
                  metalLayer.drawableSize.width > 0, metalLayer.drawableSize.height > 0 else {
                _ = surfaceMeter?.skipped()
                attempt?.skipped(.covered)
                return
            }
            var presentationToken: UInt64?
            var transactional = false
            let inheritedTransaction = RuneMaterialHost.prepareForDrawable(
                host: &materialHost, draws: renderFrame.materials, in: self, layer: metalLayer,
                scale: metalLayer.contentsScale, mode: materialMode, limit: runtime.maxNativeMaterials,
                moving: movingFrame, launch: launchSetup.awaitsPresentation || displayLinkDriver.presumesShown)
            defer {
                RuneMaterialHost.finishDrawable(host: materialHost, layer: metalLayer,
                                                mode: materialMode, inherited: inheritedTransaction)
            }
            let (acquisition, missed, acquiredAt) = displayLinkDriver.acquirePreparedDrawable(
                from: metalLayer, target: targetTimestamp, urgent: opportunity == .urgentNow,
                wideColor: wideColor, blendReady: blendReady, meter: surfaceMeter,
                depth: { runtime.wideColorDepth() },
                usage: &drawableUsage, loss: gpuLoss, frame: { renderFrame },
                demand: { DrawableReadDemand(runtime, compositor: compositor) }, refresh: {
                    guard quietStepped else { return false }
                    liveLatch.acquired()
                    if let refreshed = liveLatch.latch(quietStepped: true, refresh: {
                        runtime.nativeDotCycles = materialMode != .unsynced && compositor?.drawsOwnContent != true
                        defer { runtime.nativeDotCycles = false }
                        return runtime.latchPostAcquireLive(renderer)
                    }) {
                        renderFrame = refreshed
                        if !metalLayer.isOpaque { renderFrame.clearColor = .zero }
                        dotDraws = runtime.hostDotCycles
                        committed = runtime.viewCommitCount != commitsBefore
                        restingFrame = nil
                        return true
                    }
                    return false
                }, discardLostRenderer: { dropFailedRenderer() })
            let acquiredDrawable = acquisition?.drawable
            defer {
                if acquiredDrawable != nil, gpuLoss.textureReleased() { dropFailedRenderer() }
            }
            let encodeStart = CACurrentMediaTime()
            let updateTiming = WindowDrawTiming(postAcquire: acquiredAt, syncAt: encodeStart,
                                                quietStep: preAcquireStep)
            surfaceRevisions.capture(renderFrame.surfaces)
            let updateMs = updateTiming.updateMs
            let drawCount = acquiredDrawable.flatMap { drawable in
                let compositorActivity = renderFrame.compositorActivity(compositor)
                renderer.beginFrameTelemetry(attempt, width: renderFrame.width, height: renderFrame.height,
                                             forcedWhole: compositorActivity.wholeReason,
                                             meta: renderer.gpuFrameMeta(layer: metalLayer))
                presentationToken = runtime.watchPresentation(drawable, reports: reports, log: displayLinkDriver.presentationLogForSubmission)
                let encoding = FrameStageEmitter.enter(.encode)
                defer { encoding.end() }
                return RuneMaterialHost.present(host: &materialHost, draws: renderFrame.materials, in: self, layer: metalLayer,
                                         scale: metalLayer.contentsScale, mode: materialMode) { synced in
                    nativeViewHost.present(runtime, in: self, layer: metalLayer,
                                           synchronized: synced) { withViews in
                        dotCycleLayers.present(dotDraws, in: metalLayer, at: t, synchronized: withViews,
                                               color: .init(colorSpace: macColorSpace, wideColor: wideColor)) { synchronized in
                            transactional = synchronized
                            return renderer.present(frame: renderFrame, drawable: drawable, compositor: compositor,
                                             runtime: runtime, dt: dt, updateMilliseconds: updateMs, synchronized: synchronized,
                                             hostsCaptures: true, waitForGPU: launcherReveal?.waitsForGPU == true ||
                                                 (!didFireReady && MacLauncher.forceGPUWait),
                                             firstFrame: !didFireReady, activity: compositorActivity)
                        }
                    }
                }
            }
            if let drawCount {
                finishWindowSetup(presented: true)
                feedbackReady = !hiddenLauncher
                let submitted = CACurrentMediaTime()
                hiddenRefresh.submitted(hidden: hiddenLauncher)
                gpuRecovery.presented()
                runtime.submittedDrawable(presentationToken, frameSeq: reports?.nextSeq, presentsAt: targetTimestamp)
                attempt?.finish(runtime, renderer: renderer, moving: windowFrameDriver.isMoving)
                runtime.interactionSubmitted(at: submitted, target: targetTimestamp)
                let newerSurface = surfaceRevisions.advanced(renderFrame.surfaces)
                if newerSurface { requestRender() }
                settledFrame = newerSurface || self.renderer?.asyncPipelinesPending == true ? nil
                    : restingFrame?.submitted(runtime, compositorAnimating: compositor?.isAnimating == true)
                if settledFrame != nil && !runtime.wheelGestureActive() { renderer.trimUnusedSurfaces() }
                nativeTrace?.submitted(runtime, at: submitted, started: updateStart, target: targetTimestamp,
                                       sequence: presentationToken, continuous: continuous)
                displayLinkDriver.submitted(at: submitted, sequence: presentationToken, target: targetTimestamp,
                                            cpuWork: updateMs / 1000 + max(0, submitted - encodeStart),
                                            transactional: transactional)
                drawableUsage.presented()
                launchDrawables.submitted(to: metalLayer, visible: window?.isVisible == true, idle: !continuous, at: submitted)
                windowRest.step(.drew(now: ProcessInfo.processInfo.systemUptime, lowMemory: MemoryPressureWatch.shared.lowMemory))
                _ = surfaceMeter?.presented()
                windowScript?.drewFrame()
                if !hiddenLauncher { LaunchMarks.framePresented() }
                inspector?.presented(inspection)
                if textIdleObserver == nil { textIdleObserver = AppleTextIdleObserver(runtime: runtime) }
                submittedFrame(width: renderFrame.width, height: renderFrame.height)
                reports?.presented(renderFrame, at: t, started: updateTiming.started, updateMs: updateMs, drawCount: drawCount,
                                   committed: committed, runtime: runtime, compositor: compositor,
                                   target: targetTimestamp, refreshHz: displayLinkDriver.refreshHz, submitted: submitted)
                if nativeTrace?.reachedLimit == true {
                    stopTimer()
                    // Leave the view on screen until Metal has reported its final drawables.
                    DispatchQueue.main.async {
                        RuneStartup.started { try self.nativeTrace?.finish() }
                        NSApplication.shared.terminate(nil)
                    }
                    return
                }
            } else {
                acquisition?.lease.release()
                settledFrame = nil
                if let missed, let surfaceMeter {
                    recordSurfaceMiss(missed, meter: surfaceMeter, skipOccludedFailure: true,
                                      timeout: displayLinkDriver.slotBusy ? .slotBusy : .nextDrawableNil)
                }
                if let missed { attempt?.missed(missed.surfaceMissed) }
                else { attempt?.skipped(.surface) }
            }
            pumpPlatformActions(frame: renderFrame)
            syncPlatformBridges(treeCommitted: runtime.viewCommitCount != commitsBefore,
                                outcome: drawCount != nil ? .drawn : .skipped)

            // Frame observers and platform callbacks can change the runtime after the draw.
            if hiddenLauncher && window?.isVisible != true && drawCount != nil {
                stopTimer()
            } else if !frozen && (continuous || drawCount == nil || needsFrame()) {
                displayLinkDriver.start(in: self)
            } else {
                sleepUntilRuntimeWake(afterPacedFrame: paced && coverDriver.canDraw && drawCount != nil)
            }
            surfaceMeter?.setPacing(displayLinkDriver.pacing)
            if let devStatsReceiver, let surfaceMeter { devStatsReceiver(surfaceMeter.currentStats()) }
        }
    }

    internal func syncPlatformBridges(treeCommitted: Bool, outcome: FrameOutcome? = nil) {
        let focused = window?.isKeyWindow ?? true
        let imeAllowed = runtime.hasImeTarget && !runtime.hasSecureFocus && focused
        let cancelIme = runtime.consumeImeReset()
        let caretRect = MacOSHostViewHelper.caretScreenRect(caret: runtime.focusedCaretRect(), in: self)
        textInputBridge.sync(
            imeText: imeAllowed ? runtime.focusedImeSnapshot() : nil,
            caretScreenRect: caretRect,
            cancelExisting: cancelIme,
            in: self
        )
        inputContextHost.sync(imeAllowed, in: self, bridge: textInputBridge, caretRect: caretRect)
        if didFireReady && !markedFirstIME {
            markedFirstIME = true
            LaunchMarks.mark("frame.first.ime")
        }
        runtime.syncSecureInput(secureInputClaim, windowFocused: window?.isKeyWindow ?? false)

        _ = pointerGrab.sync(runtime: runtime, focused: focused, setGrab: MacOSPointerGrab.apply)
        windowCursor.sync(runtime, focused: focused, on: self, includeHelp: true)
        if installedAccessibility?.isActivated == true {
            syncAccessibilityTree(force: treeCommitted || a11yFollowUp, outcome: outcome)
        }
    }

    private lazy var accessibilityCallbacks = MacOSAccessibilityCallbacks(onSelectText: { [weak self] id, range in
            MacOSHostViewHelper.dispatchAccessibilityRequest { [weak self] in
                guard let self else { return }
                if self.runtime.accessibilitySelectText(id, range: range, at: self.nowSeconds()) { self.requestRender() }
            }
        }, onSetValue: { [weak self] id, value in
            MacOSHostViewHelper.dispatchAccessibilitySetValue(id, value: value) { id, value in
                guard let self else { return }
                if self.runtime.accessibilityAction(id, .setValue, value: value, at: self.nowSeconds()) {
                    self.requestRender()
                }
            }
        }, onAction: { [weak self] id, action in
            MacOSHostViewHelper.dispatchAccessibilityAction(id, action: action) { id, action in
                guard let self else { return }
                if self.runtime.performAccessibilityAction(id, action: action, at: self.nowSeconds()) {
                    self.requestRender()
                }
            }
        })

    private func syncAccessibilityTree(force: Bool = true, outcome: FrameOutcome? = nil) {
        let owed = a11yFollowUp
        a11yFollowUp = false
        let held = runtime.desktopAccessibilityTurn(
            outcome, reports: reports, windowMoving: windowFrameDriver.isMoving, owed: owed
        ) {
            accessibilityHost.synchronize(runtime, in: self, force: force, callbacks: accessibilityCallbacks)
        }
        if held { scheduleAccessibilityFollowUp() }
    }

    /// Recent announcer words held on activation: the runtime stays dirty and the tree
    /// goes out again on the next frame (`a11y_update`'s `self.dirty = true`).
    private func scheduleAccessibilityFollowUp() {
        a11yFollowUp = true
        runtime.markNeedsCommit()
        DispatchQueue.main.async { [weak self] in self?.requestRender() }
    }

    private func syncNativeMenus() {
        guard let appShared, !RuneDefaultMacMenus.isWaitingForBar else { return }
        let snap = AppMenuBridge.snapshot(for: appShared)
        guard snap.revision != appliedMenuRevision else { return }
        appliedMenuRevision = snap.revision
        if snap.items.isEmpty {
            RuneNativeMenuHost.shared.clear()
            return
        }
        do {
            let revision = snap.revision
            try RuneNativeMenuHost.shared.apply(items: snap.items) { [weak self] itemId in
                guard let self, let shared = self.appShared,
                      AppMenuBridge.fireIfCurrent(id: itemId, revision: revision, for: shared) else { return }
                self.requestRender()
            }
        } catch let err as MenuError {
            AppMenuBridge.recordError(err, for: appShared)
        } catch {
            AppMenuBridge.recordError(.unsupported, for: appShared)
        }
    }

    private func applyDrainedRequests(_ req: AppDrainedRequests<State>) {
        req.applyAppKitRequests(to: window)
        if req.quit || req.relaunch {
            MacOSWindowLifecycle.requestQuit(req.relaunch ? .relaunch : .exit)
            return
        }
        switch req.window {
        case .close:
            MacOSWindowLifecycle.close(window)
            return
        case .open, .show:
            guard !terminalGpuFailure else { return }
            if window?.isVisible == false {
                guard runtime.pollHiddenBeforeShow(at: nowSeconds(), applyShell: {
                    !runtime.applyMacShellRequests(to: window, launcher: launcher)
                }) else { return }
            }
            let focus = req.window == .open
            orderWindow { [weak self] in
                if focus, self?.inspection?.backgroundLocked != true,
                   self?.window?.styleMask.contains(.nonactivatingPanel) != true {
                    if self?.window?.isMiniaturized == true { self?.window?.deminiaturize(nil) }
                    self?.window?.makeKeyAndOrderFront(nil)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                } else {
                    self?.window?.orderFront(nil)
                }
                self?.windowHandle?.updateVisibility(true)
                self?.appShared?.setVisible(true)
            }
        case .hide:
            window?.orderOut(nil)
            didHideWindowNow()
            windowHandle?.updateVisibility(false)
            appShared?.setVisible(false)
        case .none: break
        }
        switch req.activation {
        case .activate:
            guard req.window != .open, inspection?.backgroundLocked != true else { return }
            orderWindow { [weak self] in
                NSApplication.shared.activate(ignoringOtherApps: true)
                self?.window?.makeKeyAndOrderFront(nil)
            }
        case .focus:
            guard req.window != .open, window?.isVisible == true, inspection?.backgroundLocked != true else { return }
            orderWindow { [weak self] in self?.window?.makeKeyAndOrderFront(nil) }
        case .minimize:
            _ = runtime.minimizeStep(.asked)
        case .none:
            break
        }
    }

    private func localPoint(for event: NSEvent) -> Vec2 {
        let p = convert(event.locationInWindow, from: nil)
        return runtime.inputPoint(fromWindow: Vec2(Float(p.x), Float(p.y)))
    }

    private var canHoldInputFrame: Bool {
        didFireReady && window?.isVisible == true && coverDriver.canDraw && !inLiveResize &&
            !windowFrameDriver.isMoving && !displayLinkDriver.slotBusy && inspection == nil && timeScale > 0
    }

    private func finishInputEdge(_ edge: NativeInputEdge) {
        let input: any ImmediateInputRuntime = runtime
        guard input.dispatchImmediate(edge, at: nowSeconds(), compositing: compositor?.isAnimating == true,
                                      canHold: canHoldInputFrame)
        else { return }
        settledFrame = nil
        if input.takeUrgentFrame() { displayLinkDriver.markUrgent() }
        if window?.isVisible == true { syncPlatformBridges(treeCommitted: true) }
        if !synchronizeWindowInput(shell: true) { pumpPlatformActions() }
    }

    private func mods(for event: NSEvent) -> Mods {
        MacOSKeyMapper.mods(for: event)
    }

    /// Dispatches `body` as the platform input `event` of `kind` (else AppKit's current event
    /// when it is that kind), inside the scope holding when it arrived (`input::time::arrived`).
    @discardableResult
    private func arrived<R>(_ kind: HostInputKind, _ event: NSEvent?, immediate: Bool = true, _ body: () -> R) -> R {
        if immediate { runtime.beginNativeInput() }
        defer {
            if immediate, let edge = NativeInputEdge(kind, event: event) {
                finishInputEdge(edge)
            }
        }
        // A synchronous input handler can change the scene or its interaction report before submission.
        displayLinkDriver.cancelPreparedFrame()
        displayLinkDriver.input(event)
        let timestamp = MacOSInputEvents.timestamp(kind, event)
        reports?.noteInputNow()
        if kind == .keyPress || kind == .keyRelease {
            let repeated = event?.type == .keyDown && event?.isARepeat == true
            reports?.host?.reportKey(pressed: kind == .keyPress, isRepeat: repeated,
                                     hasFocus: runtime.windowFocused, inputTime: timestamp)
        }
        return runtime.hostInput(kind, eventTimestamp: timestamp, body)
    }

    override func mouseEntered(with event: NSEvent) {
        windowCursor.reassert(on: self)
        if !interceptWindowInput(event) { super.mouseEntered(with: event) }
    }

    private func routeCoveredAppDrag(_ event: NSEvent, point: Vec2, release: Bool) -> Bool {
        guard runtime.ownsActiveAppDrag, let window else { return false }
        let position = window.convertPoint(toScreen: event.locationInWindow)
        let source = AppDragDestination.cocoa(
            slot: 0, runtime: runtime, window: window, position: position, now: nowSeconds(),
            prepare: { [weak self] in self?.displayLinkDriver.cancelPreparedFrame() },
            redraw: {} // The caller drives renderTick after every mouse event.
        )
        return !CrossWindowAppDragRouting.route(
            source: source, point: point, release: release, top: AppDragDestination.cocoaTopWindow(at: position),
            peers: [], focus: AppDragFocusOrder()
        ).sourceHandlesEvent
    }

    private func movePointer(_ event: NSEvent) {
        let point = localPoint(for: event)
        let active = runtime.ownsActiveAppDrag
        if !active || !routeCoveredAppDrag(event, point: point, release: false) {
            arrived(.pointer, event) {
                let t = nowSeconds()
                if runtime.wantsRawPointerMotion {
                    runtime.pointerMotion(dx: Float(event.deltaX), dy: Float(event.deltaY), at: t)
                }
                guard let mapped = mappedInputPoint(event) else {
                    _ = runtime.observePointerLeave(at: t)
                    return
                }
                runtime.pointerMove(to: mapped, mods: mods(for: event), at: t)
            }
            if !active { _ = routeCoveredAppDrag(event, point: point, release: false) }
        }
        renderTick()
    }

    override func mouseMoved(with event: NSEvent) {
        windowCursor.reassert(on: self)
        if !interceptWindowInput(event) { movePointer(event) }
    }

    override func mouseExited(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.pointer, event) {
            let t = nowSeconds()
            if !runtime.clearCrossWindowAppDragHover(at: t) {
                if runtime.hasPointerMap() { _ = runtime.observePointerLeave(at: t) }
                else { runtime.pointerExit(at: t) }
            }
        }
        renderTick()
    }

    override func mouseDragged(with event: NSEvent) {
        if !interceptWindowInput(event) { movePointer(event) }
    }

    override func rightMouseDragged(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.pointer, event) {
            let t = nowSeconds()
            if runtime.wantsRawPointerMotion {
                runtime.pointerMotion(dx: Float(event.deltaX), dy: Float(event.deltaY), at: t)
            }
            guard let mapped = mappedInputPoint(event) else {
                _ = runtime.observePointerLeave(at: t)
                return
            }
            runtime.pointerMove(to: mapped, mods: mods(for: event), at: t)
        }
        renderTick()
    }

    override func otherMouseDragged(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.pointer, event) {
            let t = nowSeconds()
            if runtime.wantsRawPointerMotion {
                runtime.pointerMotion(dx: Float(event.deltaX), dy: Float(event.deltaY), at: t)
            }
            guard let mapped = mappedInputPoint(event) else {
                _ = runtime.observePointerLeave(at: t)
                return
            }
            runtime.pointerMove(to: mapped, mods: mods(for: event), at: t)
        }
        renderTick()
    }

    override func mouseDown(with event: NSEvent) {
        textInputBridge.finishMarkedText(on: event, in: self)
        if interceptWindowInput(event) { return }
        if zoomPressGuard.shouldDropPress(eventTimestamp: event.timestamp) {
            return
        }
        displayLinkDriver.markUrgent()
        withMouseActivation(event) {
            arrived(.pointer, event) { dispatchMacButton(event, at: mappedInputPoint(event), button: .primary, pressed: true) }
        }
        handleWindowDrag(event)
        renderTick()
    }

    override func mouseUp(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        let point = localPoint(for: event)
        if !routeCoveredAppDrag(event, point: point, release: true) {
            arrived(.pointer, event) { dispatchMacButton(event, at: mappedInputPoint(event), button: .primary, pressed: false) }
        }
        renderTick()
    }

    override func rightMouseDown(with event: NSEvent) {
        textInputBridge.finishMarkedText(on: event, in: self)
        if interceptWindowInput(event) { return }
        displayLinkDriver.markUrgent()
        withMouseActivation(event) {
            arrived(.pointer, event) { dispatchMacButton(event, at: mappedInputPoint(event), button: .secondary, pressed: true) }
        }
        renderTick()
    }

    override func rightMouseUp(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.pointer, event) { dispatchMacButton(event, at: mappedInputPoint(event), button: .secondary, pressed: false) }
        renderTick()
    }

    override func otherMouseDown(with event: NSEvent) {
        textInputBridge.finishMarkedText(on: event, in: self)
        if interceptWindowInput(event) { return }
        displayLinkDriver.markUrgent()
        withMouseActivation(event) {
            arrived(.pointer, event) {
                dispatchMacButton(event, at: mappedInputPoint(event),
                                  button: .fromAppKit(buttonNumber: event.buttonNumber), pressed: true)
            }
        }
        renderTick()
    }

    override func otherMouseUp(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.pointer, event) {
            dispatchMacButton(event, at: mappedInputPoint(event),
                              button: .fromAppKit(buttonNumber: event.buttonNumber), pressed: false)
        }
        renderTick()
    }

    internal static func gesturePhase(from phase: NSEvent.Phase) -> GesturePhase {
        if phase.contains(.began) || phase.contains(.mayBegin) { return .began }
        if phase.contains(.ended) { return .ended }
        if phase.contains(.cancelled) { return .cancelled }
        return .changed
    }

    @discardableResult
    internal func dispatchMagnify(delta: Float, at pt: Vec2, phase: GesturePhase) -> Bool {
        let handled = arrived(.magnify, nil) { runtime.magnify(MagnifyEvent(delta: delta, x: pt.x, y: pt.y, phase: phase), at: pt, now: nowSeconds()) }
        renderTick()
        return handled
    }

    @discardableResult
    internal func dispatchRotate(degrees: Float, at pt: Vec2, phase: GesturePhase) -> Bool {
        let handled = arrived(.rotate, nil) { runtime.rotate(RotateEvent(degrees: degrees, x: pt.x, y: pt.y, phase: phase), at: pt, now: nowSeconds()) }
        renderTick()
        return handled
    }

    @discardableResult
    internal func dispatchSmartMagnify(at pt: Vec2) -> Bool {
        let handled = arrived(.smartMagnify, nil) { runtime.smartMagnify(at: pt, now: nowSeconds()) }
        renderTick()
        return handled
    }

    override func magnify(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        guard let point = mappedInputPoint(event) else { return }
        _ = dispatchMagnify(
            delta: Float(event.magnification),
            at: point,
            phase: Self.gesturePhase(from: event.phase)
        )
    }

    override func rotate(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        // NSEvent.rotation and RotateEvent.degrees are both positive counterclockwise.
        guard let point = mappedInputPoint(event) else { return }
        _ = dispatchRotate(
            degrees: Float(event.rotation),
            at: point,
            phase: Self.gesturePhase(from: event.phase)
        )
    }

    override func smartMagnify(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        guard let point = mappedInputPoint(event) else { return }
        _ = dispatchSmartMagnify(at: point)
    }

    override func scrollWheel(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        let wev = WheelDistance.appKitEvent(event)
        if let point = mappedInputPoint(event) {
            arrived(.wheel, event) { runtime.appKitWheel(wev, at: point, now: nowSeconds()) }
        } else {
            guard wev.phase != .changed else { return }
            arrived(.wheel, event) {
                _ = runtime.unmappedWheel(wev.phase, cancelled: wev.cancelled, now: nowSeconds())
            }
        }
        renderTick()
    }

    private func makeKeyEvent(from event: NSEvent) -> KeyEvent? {
        let focused = window?.isKeyWindow ?? true
        let optionAsAlt = runtime.hasImeTarget && focused && runtime.effectiveImeOptionAsAltMode.matches(event.modifierFlags)
        return MacOSKeyMapper.makeKeyEvent(from: event, optionAsAlt: optionAsAlt)
    }

    @discardableResult
    func dispatchKeyEvent(_ ev: KeyEvent, isRepeat: Bool = false, from nsEvent: NSEvent? = nil,
                          editingCommands: KeyCommands = KeyCommands()) -> Bool {
        let handled = arrived(.keyPress, nsEvent) {
            MacOSClipboardSync.dispatchKeyWithSync(ev, runtime: runtime, raw: nsEvent.map { MacWindowEvent.rawKey($0) }, editingCommands: editingCommands,
                                                  isRepeat: isRepeat, at: nowSeconds())
        }
        if !handled, MacLookup.isLookupChord(ev, isRepeat: isRepeat),
           MacLookup.present(in: self, runtime: runtime) {
            renderTick()
            return true
        }
        renderTick()
        return handled
    }

    @discardableResult
    func dispatchNativeKeyEvent(_ event: NSEvent) -> Bool {
        if interceptWindowInput(event) { return true }
        guard let kev = makeKeyEvent(from: event) else { return false }
        return dispatchKeyEvent(kev, isRepeat: event.isARepeat, from: event)
    }

    override func quickLook(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        MacLookup.present(in: self, runtime: runtime, event: event)
    }

    override func keyDown(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        if dragOutCoordinator.consumeEscape(event) { return }
        displayLinkDriver.markUrgent()
        syncKeyModifierState(event)
        let focused = window?.isKeyWindow ?? true
        let imeAllowed = runtime.hasImeTarget && !runtime.hasSecureFocus && focused
        inputContextHost.sync(imeAllowed, in: self, bridge: textInputBridge)
        let optionAsAlt = imeAllowed && runtime.effectiveImeOptionAsAltMode.matches(event.modifierFlags)
        if imeAllowed {
            let imeResult = arrived(.keyPress, event, immediate: false) { textInputBridge.processKeyDown(event, in: self, optionAsAlt: optionAsAlt) }
            if imeResult == .handledByIME {
                let followUp = textInputBridge.editingCommands
                if !followUp.cmds.isEmpty {
                    arrived(.keyPress, event) {
                        _ = windowInputTarget?.dispatchEditCommands(followUp, at: nowSeconds())
                    }
                }
                renderTick()
                return
            }
        }
        let commands = imeAllowed ? textInputBridge.editingCommands : KeyCommands()
        guard let kev = makeKeyEvent(from: event) else {
            arrived(.keyPress, event) { _ = dispatchWindowPhysical(event, editingCommands: commands) }
            requestRender()
            return
        }
        dispatchKeyEvent(kev, isRepeat: event.isARepeat, from: event, editingCommands: commands)
    }

    override func keyUp(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        if dragOutCoordinator.consumeEscape(event) { return }
        syncKeyModifierState(event)
        if runtime.hasImeTarget && !runtime.hasSecureFocus && textInputBridge.suppressesKeyUp {
            return
        }
        let kev = makeKeyEvent(from: event)
        _ = arrived(.keyRelease, event) {
            dispatchWindowPhysical(event, fallback: kev) ?? kev.map { runtime.keyUp($0, at: nowSeconds()) } ?? false
        }
        renderTick()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        LiveMetalSurfaces.attach(renderer, to: self)
        if launcher && window?.isVisible == false { runtime.setLiveVisible(false, at: nowSeconds()) }
        if window == nil { nativeViewHost.detach() }
        runtime.setGpuResourcesHosted(window != nil && renderer != nil)
        originWatch = MacOSWindowOriginWatch(window: window) { [weak self] origin in
            guard let self else { return }
            if runtime.updateMacOSOrigin(origin) { runtime.waker.wake() }
            reportPlacementAndGeometryIfChanged()
            if installedAccessibility?.isActivated == true { syncAccessibilityTree(force: false) }
        }
        if let window {
            contentLayer.isOpaque = window.isOpaque
            _ = fnKeyMonitor.start(on: window)
            mediaKeyMonitor.start(on: window, enabled: { [weak self] in self?.runtime.mediaKeysEnabled == true }) { [weak self] key, mods in
                guard let self else { return }
                self.runtime.beginNativeInput()
                if self.runtime.dispatchMediaKey(key, mods: mods, at: self.nowSeconds()) {
                    self.finishInputEdge(.keyboard)
                    self.renderTick()
                }
            }
            runtime.seedMacEdr(window)
            screenDisplayObserver = MacScreenDisplayObserver(window: window) { [weak self] in
                guard let self else { return }
                self.runtime.noteMacEdrChange(self.window)
                self.syncDisplayRenderingInfo(requestRedraw: true)
            }
            syncDisplayRenderingInfo(requestRedraw: false)
        } else {
            textIdleObserver = nil
            stopTimer()
            mediaKeyMonitor.stop()
            fnKeyMonitor.stop()
            screenDisplayObserver = nil
        }
    }

    override func flagsChanged(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.keyRelease, event) { dispatchFlagsChanged(event) }
        renderTick()
    }

    /// Caps Lock for `Tx.keyModifierState()` on every AppKit key / modifier-flags event
    /// (`39ebfbf6f`, winit `event_mods` `CAPS_LOCK`).
    private func syncKeyModifierState(_ event: NSEvent) {
        runtime.setKeyModifierState(HostKeyModifierState.appKit(modifierFlags: event.modifierFlags.rawValue))
    }

    private func dispatchFlagsChanged(_ event: NSEvent) {
        syncKeyModifierState(event)
        let now = nowSeconds()
        let current = mods(for: event)
        runtime.dispatchModifiers(current, at: now)
        _ = dispatchWindowModifier(.modifiers(current), at: now)
        let fnTransitions = fnKeyMonitor.take()
        for pressed in fnTransitions {
            if !dispatchWindowModifier(.key(key: .fn, mods: current, pressed: pressed, repeat: false), at: now) {
                _ = runtime.keyDown(KeyEvent(key: .modifier(.fn, pressed: pressed), mods: current), at: now)
            }
        }
        if event.keyCode == FnKeyMonitor.keyCodeFn && !fnTransitions.isEmpty { return }
        if let input = MacWindowEvent.rawKey(event).physicalInput, dispatchWindowModifier(input, at: now) { return }
        if let mapped = MacOSKeyMapper.modifierKeyEvent(keyCode: event.keyCode, flags: event.modifierFlags) {
            _ = runtime.keyDown(mapped.event, at: now)
        }
    }

    // MARK: - NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        textInputBridge.insertText(string, replacementRange: replacementRange)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        textInputBridge.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    func unmarkText() {
        textInputBridge.unmarkText()
    }

    func selectedRange() -> NSRange {
        textInputBridge.selectedRange()
    }

    func markedRange() -> NSRange {
        textInputBridge.markedRange()
    }

    func hasMarkedText() -> Bool {
        textInputBridge.hasMarkedText()
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        textInputBridge.attributedSubstring(forProposedRange: range, actualRange: actualRange)
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        textInputBridge.validAttributesForMarkedText()
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        textInputBridge.firstRect(forCharacterRange: range, actualRange: actualRange)
    }

    func characterIndex(for point: NSPoint) -> Int {
        textInputBridge.characterIndex(for: point)
    }

    override func doCommand(by selector: Selector) {
        textInputBridge.doCommand(by: selector)
    }

    // MARK: - NSAccessibility

    nonisolated override func isAccessibilityElement() -> Bool {
        false
    }

    nonisolated override func accessibilityChildren() -> [Any]? {
        guard Thread.isMainThread else { return MacOSHostViewHelper.superclassAccessibilityChildren(of: self) }
        return MainActor.assumeIsolated {
            MacOSUnsafeSendableBox(accessibilityHost.accessibilityChildren())
        }.value
    }

    nonisolated override var accessibilityFocusedUIElement: Any? {
        guard Thread.isMainThread else { return super.accessibilityFocusedUIElement }
        return MainActor.assumeIsolated {
            MacOSUnsafeSendableBox(accessibilityHost.accessibilityFocusedUIElement())
        }.value
    }

    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard Thread.isMainThread else { return super.accessibilityHitTest(point) }
        return MainActor.assumeIsolated {
            MacOSUnsafeSendableBox(accessibilityHost.accessibilityHitTest(point, in: self))
        }.value ?? super.accessibilityHitTest(point)
    }

    // MARK: - Standard Menu Bar Responder Selectors (native_menu/standard_macos.rs)

    @objc func undo(_ sender: Any?) { routeStandardAction("undo:") }
    @objc func redo(_ sender: Any?) { routeStandardAction("redo:") }
    @objc func cut(_ sender: Any?) { routeStandardAction("cut:") }
    @objc func copy(_ sender: Any?) { routeStandardAction("copy:") }
    @objc func paste(_ sender: Any?) { routeStandardAction("paste:") }
    override func selectAll(_ sender: Any?) { routeStandardAction("selectAll:") }
    @objc func performMiniaturize(_ sender: Any?) { routeStandardAction("performMiniaturize:") }
    @objc func performClose(_ sender: Any?) { routeStandardAction("performClose:") }

    private func routeStandardAction(_ selector: String) {
        RuneStandardMenuRouter.performStandardAction(
            selector: selector,
            window: window,
            dispatchKeyEvent: { [weak self] ev in self?.dispatchKeyEvent(ev) ?? false },
            dispatchNativeEvent: { [weak self] ev in self?.dispatchNativeKeyEvent(ev) ?? false }
        )
    }

    func cancelActiveModals() {
        popupPresenter.cancel()
        fileDialogPresenter.cancel()
        runtime.cancelPopups()
        runtime.cancelFileDialogs(at: nowSeconds())
        runtime.cancelShares(at: nowSeconds())
        runtime.cancelUserPresence()
    }

    private func pumpPlatformActions(frame: RenderFrame? = nil) {
        // 1. Outbound OS drag session
        if let dragStart = runtime.takeDragOut() {
            let snapshot = renderer?.dragSnapshot(dragStart, frame: frame, scale: Float(metalLayer.contentsScale))
            dragOutCoordinator.start(dragStart, in: self, snapshot: snapshot) { [weak self] outcome in
                guard let self else { return }
                self.runtime.queueDragEnd(path: dragStart.path, outcome)
                self.requestRender()
            }
        }
        // 2. Native popup menu queue
        if inspection == nil && !popupPresenter.isPresenting {
            while let taken = runtime.takePopup() {
                switch taken {
                case .failure:
                    continue
                case .success(let show):
                    popupPresenter.present(show, in: self) { [weak self] picked in
                        guard let self else { return }
                        try? self.runtime.resolvePopup(picked)
                        self.requestRender()
                    }
                    break
                }
                break
            }
        }
        // 3. Async non-blocking file dialog sheet
        runtime.applyAppKitFullScreen(window)
        if inspection == nil {
            runtime.flushDesktopLinksAndPaths()
            runtime.pumpShare(in: self)
            runtime.refuseUserPresence()
        }
        if inspection == nil && !fileDialogPresenter.isPresenting, let pending = runtime.takeHostedFileDialog() {
            fileDialogPresenter.presentHosted(pending, in: self.window) { [weak self] result in
                guard let self else { return }
                self.runtime.answerHostedFileDialog(pending, result)
                self.requestRender()
            }
        }
    }

    // MARK: - NSDraggingDestination (File Drop)

    private func dragPoint(from sender: NSDraggingInfo) -> Vec2 {
        let p = convert(sender.draggingLocation, from: nil)
        return runtime.inputPoint(fromWindow: Vec2(Float(p.x), Float(p.y)))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = nativeDropDestination.hover(sender, target: runtime, at: dragPoint(from: sender), now: nowSeconds(), entering: true)
        renderTick()
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = nativeDropDestination.hover(sender, target: runtime, at: dragPoint(from: sender), now: nowSeconds(), entering: false)
        renderTick()
        return operation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        nativeDropDestination.leave(runtime, now: nowSeconds())
        renderTick()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        nativeDropDestination.ready
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        nativeDropDestination.drop(sender, target: runtime, at: dragPoint(from: sender),
                                   now: { [weak self] in self?.nowSeconds() ?? 0 },
                                   changed: { [weak self] in self?.renderTick() })
    }


}

extension Runtime {
    /// Output from a handler or app update reaches the shell even when the window has no drawable.
    @MainActor
    func applyMacShellRequests(to window: NSWindow?, launcher: Bool) -> Bool {
        if let request = takeWindowAttentionRequest() {
            windowEffects.userAttention.apply(request.attention, to: window)
        }
        if let window, let scheme = takeColorScheme() {
            MacOSAppearanceBridge.applyWindow(windowAppearance.override ?? scheme, to: window)
        }
        if let window { syncDocument(on: window) }
        MacOSWindowLifecycle.submitFocus(takeFocusWindow())
        switch takeNativeShellAction() {
        case .quit(let after):
            MacOSWindowLifecycle.requestQuit(after)
            return true
        case .programmaticClose:
            MacOSWindowLifecycle.close(window)
            return true
        case .userClose:
            window?.performClose(nil)
            return true
        case .minimize:
            RuneMacWindowConfig.minimize(window, launcher: launcher)
            return false
        case .none: return false
        }
    }
}

@MainActor
private final class MacOSWindowlessDriver<State> {
    var isWindowShown: Bool
    private let startAt: CFTimeInterval
    private let timeScale: Double
    private let shared: AppShared<State>
    private let runtime: Runtime<State>
    private let shortcutGuard: ShortcutGuard?
    private weak var window: NSWindow?
    private let onShowWindow: @MainActor (Bool) -> Void
    private let applyHiddenShell: @MainActor () -> Bool
    private let applyPendingFrame: @MainActor () -> Void
    private var timer: Timer?

    init(
        window: NSWindow,
        initiallyHidden: Bool,
        startAt: CFTimeInterval,
        timeScale: Double,
        shared: AppShared<State>,
        runtime: Runtime<State>,
        shortcutGuard: ShortcutGuard? = nil,
        applyHiddenShell: @escaping @MainActor () -> Bool,
        applyPendingFrame: @escaping @MainActor () -> Void,
        onShowWindow: @escaping @MainActor (Bool) -> Void
    ) {
        self.window = window
        self.isWindowShown = !initiallyHidden
        self.startAt = startAt
        self.timeScale = timeScale
        self.shared = shared
        self.runtime = runtime
        self.shortcutGuard = shortcutGuard
        self.onShowWindow = onShowWindow
        self.applyHiddenShell = applyHiddenShell
        self.applyPendingFrame = applyPendingFrame
    }

    func start() {
        pump()
        guard !isWindowShown else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pump()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func pump(offscreenHost: RuneMetalHostView<State>? = nil) {
        guard !isWindowShown else { return }
        _ = MainQueueDispatcher.shared.drain()
        let now = (CACurrentMediaTime() - startAt) * timeScale
        offscreenHost?.prepareOffscreenInput(at: now)
        shortcutGuard?.drain()
        let req = if let shortcutGuard {
            shortcutGuard.withReceiving {
                shared.applyStateUpdates(to: runtime, at: now)
            }
        } else {
            shared.applyStateUpdates(to: runtime, at: now)
        }
        if req.quit || req.relaunch {
            MacOSWindowLifecycle.requestQuit(req.relaunch ? .relaunch : .exit)
            return
        }
        req.applyAppKitRequests(to: window)
        if req.showsWindow {
            guard runtime.pollHiddenBeforeShow(at: now, applyShell: { !applyHiddenShell() }) else { return }
        }
        if req.activation == .minimize { _ = runtime.minimizeStep(.asked) }
        switch req.window {
        case .open, .show:
            isWindowShown = true
            timer?.invalidate()
            timer = nil
            shared.setVisible(true)
            onShowWindow(req.window == .open || req.activation == .activate)
            if offscreenHost?.offscreenWake(shell: { _ = applyHiddenShell() })?.redraw == true {
                offscreenHost?.requestRender()
            }
            return
        default:
            break
        }
        func pollAndApply() {
            if !runtime.keepResting(after: req, at: now) { _ = runtime.pollHidden(at: now) }
            if !applyHiddenShell(), runtime.hasPendingWindowFrame || runtime.windowEffects.hasWork
                || runtime.sync2921.pendingWindowBackdrop != nil { applyPendingFrame() }
        }
        if offscreenHost?.offscreenWake(shell: pollAndApply) == nil { pollAndApply() }
    }
}
#endif
