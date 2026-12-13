// crates/rune/src/window/spec.rs
extension AppWindowSpec {
    /// Resolve the current per-window overrides on the retained app. Both
    /// mapApp and native window creation must see the same settings, even
    /// after a chain of builders or edits to public Swift properties.
    internal func windowApp() -> App<State> {
        let spec = self
        let source = appSpec
        var app = spec.desktopBuilder ?? App(windowSpec: source, shared: spec.appShared)
        app.title = source.title
        app.makeState = source.makeState
        app.needsStateFactory = source.needsStateFactory
        app.devStateHooks = spec.devStateHooks
        app.view = source.view
        app.size = source.size
        app.minSize = source.minSize
        app.dark = source.dark
        app.srgbBlendEnabled = source.srgbBlend
        app.maxNativeMaterialsValue = spec.maxNativeMaterials
        app.gpuLossPolicyValue = spec.gpuLossPolicy
        app.cpuFirstMode = spec.cpuFirst
        app.wideColorEnabled = spec.wideColor
        app.wideColorBlendValue = spec.wideColorBlend
        app.wideColorDepthValue = spec.wideColorDepth
        app.systemChromeValue = spec.systemChrome
        app.inspectSocketEndpoint = source.inspectSocketEndpoint
        app.frameLatencyValue = spec.frameLatency
        app.textDisplayPolicyValue = spec.textDisplayPolicy
        app.sceneRegistry = source.sceneRegistry
        app.fontData = source.fonts
        app.fontFamilies = source.families
        app.familyFeatureDefaults = source.familyFeatureDefaults
        app.setupHook = source.setup
        app.setupStateHook = source.setupState
        app.pollHook = source.poll
        app.onClockChangeHook = source.onClockChange
        app.turnHooks = source.turnHooks
        app.onKeyHook = source.onKey
        app.specFileDrop = source.onFileDrop
        app.specFileDropPhase = source.onFileDropPhase
        app.mediaKeysEnabled = spec.mediaKeys
        app.keyboardDispatchMode = spec.keyboardDispatch
        app.pointerDispatchMode = spec.pointerDispatch
        app.windowOptionsValue = spec.options
        app.windowsWindowValue = spec.windowsWindow
        app.excludeFromCaptureValue = spec.excludeFromCaptureValue
        app.keepAwakeValue = spec.keepAwakeValue
        app.flashWaitValue = spec.flashWaitValue
        app.macosWindowValue = spec.macosWindow
        app.transientSpec = spec.transient
        app.placementConfig = spec.placementConfig
        app.onPlacementHook = spec.onPlacement
        app.onWindowGeometryHook = spec.onWindowGeometry
        app.onWindowGeometryUpdateHook = spec.onWindowGeometryUpdate
        app.resizeEdgesValue = spec.resizeEdgesValue
        app.resizeSyncMode = spec.resizeSync
        app.resizeAnchorValue = spec.resizeAnchorValue
        app.contentAspectRatioValue = spec.options.aspectRatio
        app.windowBackdropValue = spec.windowBackdrop
        app.colorSchemeValue = spec.colorScheme
        app.vsyncEnabled = spec.vsync
        app.ambientFpsValue = spec.ambientFpsValue
        app.unfocusedFpsValue = spec.unfocusedFpsValue
        app.compositorValue = spec.compositor
        app.chromeStyle = spec.chrome
        app.customTitlebar = spec.titlebar
        app.openAs = spec.openAs
        app.isOpenInactive = spec.openInactive
        app.keepsRunning = spec.keepRunning
        app.releasesGpuWhenClosed = spec.releasesGpuWhenClosed
        app.isWindowless = spec.windowless
        app.isFitContentHeight = spec.fitContentHeight
        app.onWindowHook = spec.onWindow
        app.onWindowReleasedHook = spec.onWindowReleased
        app.onReadyHook = spec.onReady
        app.onOpenFailedHook = spec.onOpenFailed
        app.onCloseHook = spec.onClose
        app.onQuitHook = spec.onQuit
        app.onQuitCleanupHook = spec.onQuitCleanupHook
        app.keepVisibleDuringQuitCleanupEnabled = spec.keepVisibleDuringQuitCleanupEnabled
        app.onCloseRequestHook = spec.onCloseRequest
        app.onQuitRequestHook = spec.onQuitRequest
        app.onQuitRequestWithReasonHook = spec.onQuitRequestWithReason
        app.onClipboardChangeHook = spec.onClipboardChange
        app.onPopupMenuHook = spec.onPopupMenu
        app.onFieldMenuHook = spec.onFieldMenu
        app.inWindowPopupMenusEnabled = spec.inWindowPopupMenusEnabled
        app.serviceHandlers = spec.serviceHandlers
        app.onActiveTrimHook = spec.onActiveTrim
        app.onRestHook = spec.onRest
        app.onMemoryWarningHook = spec.onMemoryWarning
        app.trimHeapAtRestEnabled = spec.trimHeapAtRest
        app.trimCHeapAtRestEnabled = spec.trimCHeapAtRest
        app.onReopenHook = spec.onReopen
        app.onShareHook = spec.onShareHook
        app.onOpenUrlHook = spec.onOpenUrl
        app.savedStateHooks = spec.savedStateHooks
        app.onFrameEncodedHook = spec.onFrameEncoded
        app.onFrameDrawnHook = spec.frameDrawnUpdate
        app.onFramePresentedHook = spec.onFramePresented
        app.onFrameStageHook = spec.onFrameStage
        app.onFrameStageGate = spec.onFrameStageGate
        app.onFrameObservationHook = spec.onFrameObservation
        app.onFrameObservationGate = spec.onFrameObservationGate
        app.onFrameLandedHook = spec.onFrameLanded
        app.onWindowKeyHook = spec.onWindowKey
        app.onWindowFocusHook = spec.onWindowFocus
        app.onWindowEventHook = spec.onWindowEvent
        app.pointerMapHook = spec.pointerMap
        app.initialKeymap = spec.initialKeymap
        app.onEdrHeadroomHook = spec.onEdrHeadroom
        app.onFrameInspectHook = spec.onFrameDrawn
        app.menuItems = spec.menuItems
        app.appIdValue = spec.appId
        app.gpuMemoryPolicyValue = gpuMemoryPolicy
        app.prewarmEffectsValue = prewarmEffects
        app.prewarmShaderSpecs = prewarmShaderSpecs
        app.onPowerHook = onPower
        app.onOpenFilesHook = onOpenFiles
        app.onGpuFallbackHook = onGpuFallback
        app.childWindows = childWindows
        app.runOptions.arguments = args
        app.playgroundStateFactory = source.playgroundStateFactory
        app.frameSinkHook = source.frameSink
        app.gpuFrameSinkHook = source.gpuFrameSink
        app.settleStateHook = source.settleState
        app.settleTimeout = source.settleTimeout
        app.strictKeysOverride = source.strictKeys
        app.webCanvasID = browserConfig.canvasId
        #if canImport(Metal)
        app.externalGpuValue = externalGpu
        #endif
        return app
    }

    /// Configure the window's underlying App without replacing its identity,
    /// queued handle work or Swift-specific file drop and creation callbacks.
    public func mapApp(_ transform: (App<State>) -> App<State>) -> Self {
        let app = transform(windowApp())
        var copy = Self(app: app, key: key, onCreated: onCreated)
        copy.pendingOpenIdentity = pendingOpenIdentity
        copy.appSpec.onFileDrop = appSpec.onFileDrop
        copy.appSpec.onFileDropPhase = appSpec.onFileDropPhase
        copy.headlessOverlay = headlessOverlay
        return copy
    }

    public func initState(_ make: @escaping () -> State) -> Self {
        mapApp { $0.initState(make) }
    }

    public func state(_ state: State) -> Self {
        mapApp { $0.withState(state) }
    }

    public func srgbBlend(_ enabled: Bool) -> Self { mapApp { $0.srgbBlend(enabled) } }
    public func fontSmoothing(_ mode: FontSmoothing) -> Self { mapApp { $0.fontSmoothing(mode) } }
    public func wheelGlide(_ enabled: Bool) -> Self { mapApp { $0.wheelGlide(enabled) } }
    public func wheelCurve(_ curve: WheelCurve) -> Self { mapApp { $0.wheelCurve(curve) } }
    public func wheelLine(_ points: Float) -> Self { mapApp { $0.wheelLine(points) } }
    public func trackpadMomentum(_ enabled: Bool) -> Self { mapApp { $0.trackpadMomentum(enabled) } }
    public func revealFps(_ fps: Float) -> Self { mapApp { $0.revealFps(fps) } }
    public func floatOnOpen(_ enabled: Bool = true) -> Self { mapApp { $0.floatOnOpen(enabled) } }
    public func modifierKeys(_ enabled: Bool = true) -> Self { mapApp { $0.modifierKeys(enabled) } }
    public func tabVisitsControls(_ enabled: Bool) -> Self { mapApp { $0.tabVisitsControls(enabled) } }

    public func onFocus(_ hook: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        mapApp { $0.onFocus(hook) }
    }
    public func onModifiers(_ hook: @escaping (inout State, Mods, inout Tx) -> Void) -> Self {
        mapApp { $0.onModifiers(hook) }
    }
    public func onURLChange(_ hook: @escaping UrlChangeHandler<State>) -> Self {
        mapApp { $0.onURLChange(hook) }
    }

    public func onUrlChange(_ hook: @escaping UrlChangeHandler<State>) -> Self {
        onURLChange(hook)
    }

    public func confirmLeave(_ enabled: Bool) -> Self {
        mapApp { $0.confirmLeave(enabled) }
    }

    public func onNetworkChange(_ hook: @escaping NetworkChangeHandler<State>) -> Self {
        mapApp { $0.onNetworkChange(hook) }
    }
    public func onClockChange(_ hook: @escaping ClockChangeHandler<State>) -> Self {
        mapApp { $0.onClockChange(hook) }
    }
    public func onBackGesture(_ hook: @escaping BackGestureHandler<State>) -> Self {
        mapApp { $0.onBackGesture(hook) }
    }
    public func onVisibility(_ hook: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        mapApp { $0.onVisibility(hook) }
    }
    public func onFileDrag(_ hook: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        mapApp { $0.onFileDrag(hook) }
    }
    public func onIme(_ hook: @escaping (inout State, Ime, inout Tx) -> Bool) -> Self {
        mapApp { $0.onIme(hook) }
    }
    public func onClose(_ hook: @escaping (inout State, inout Tx) -> Bool) -> Self {
        mapApp { $0.onClose(hook) }
    }
    public func onOpenArgs(_ hook: @escaping (inout State, LaunchArgs, inout Tx) -> Void) -> Self {
        mapApp { $0.onOpenArgs(hook) }
    }
    public func onSpotlightOpen(_ hook: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        mapApp { $0.onSpotlightOpen(hook) }
    }
    public func onDisplayClose(_ hook: @escaping () -> Void) -> Self { mapApp { $0.onDisplayClose(hook) } }
    public func onDisplays(_ hook: @escaping (inout State, [DisplayEvent], inout Tx) -> Void) -> Self {
        mapApp { $0.onDisplays(hook) }
    }
    public func onFrameDrawn(_ hook: @escaping (inout State, FrameEncoded, inout Tx) -> Void) -> Self {
        mapApp { $0.onFrameDrawn(hook) }
    }
    public func layoutSeed(_ seed: LayoutSeed?, keep: @escaping (LayoutSeed) -> Void) -> Self {
        mapApp { $0.layoutSeed(seed, keep: keep) }
    }
    public func compositor<C: Compositor>(_ compositor: C) -> Self where C.State == State {
        mapApp { $0.compositor(compositor) }
    }
    public func compositor(_ compositor: RuneCompositor) -> Self { mapApp { $0.compositor(compositor) } }
    public func devStats(_ summary: @escaping () -> String) -> Self { mapApp { $0.devStats(summary) } }
    public func devStats(_ receiver: @escaping (SurfaceStats) -> Void) -> Self { mapApp { $0.devStats(receiver) } }
    public func playground(_ host: PlaygroundHost<State>) -> Self { mapApp { $0.playground(host) } }
}
