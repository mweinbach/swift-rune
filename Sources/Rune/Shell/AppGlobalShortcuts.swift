import Foundation
#if os(macOS)
import AppKit
#endif

/// Stored global shortcut declaration attached to an `App` (`App::global_shortcut`).
public struct AppGlobalShortcutEntry<State> {
    public var id: String
    public var accelerator: String
    public var label: String
    public var handler: @Sendable (inout State, inout Tx) -> Void

    public init(
        id: String = "",
        accelerator: String,
        label: String = "",
        handler: @escaping @Sendable (inout State, inout Tx) -> Void
    ) {
        self.id = id
        self.accelerator = accelerator
        self.label = label
        self.handler = handler
    }
}

/// Shared configuration helpers linking `App` builders, `ShortcutRegistry`, and `AppWindowSpec` runtimes.
internal enum AppRuntimeConfigurer {
    static func configureShortcuts<State>(
        runtime: Runtime<State>,
        entries: [AppGlobalShortcutEntry<State>],
        allowUnmodified: Bool,
        sharedHandle: AppHandle<State>
    ) {
        guard !entries.isEmpty || allowUnmodified else { return }
        let registry = runtime.shortcutRegistry ?? ShortcutRegistry()
        registry.allowUnmodifiedGlobal = allowUnmodified
        for (idx, entry) in entries.enumerated() {
            let entryId = entry.id.isEmpty ? "app-global-\(idx)-\(entry.accelerator)" : entry.id
            let handler = entry.handler
            _ = registry.register(
                id: entryId,
                accelerator: entry.accelerator,
                scope: .global,
                label: entry.label,
                allowUnmodified: allowUnmodified
            ) {
                sharedHandle.shared.enqueueUpdate(handler)
                sharedHandle.shared.wake()
            }
        }
        runtime.shortcutRegistry = registry
    }

    static func configure<State>(app: App<State>, into runtime: Runtime<State>) {
        runtime.windowTitle = app.title
        runtime.setMaxNativeMaterials(app.maxNativeMaterialsValue)
        runtime.gpuLossPolicy = app.gpuLossPolicyValue
        runtime.setMediaKeys(app.mediaKeysEnabled)
        runtime.trimHeapAtRest = app.trimHeapAtRestEnabled
        runtime.trimCHeapAtRest = app.trimCHeapAtRestEnabled
        if let strict = app.strictKeysOverride { runtime.setStrictKeys(strict) }
        runtime.srgbBlend = app.srgbBlendEnabled
        runtime.fontSmoothing = app.fontSmoothingMode
        runtime.textDisplayPolicy = app.textDisplayPolicyValue
        if let info = app.displayRenderingInfoValue {
            _ = runtime.setDisplayRenderingInfo(info)
        }
        runtime.poll = app.pollHook
        runtime.onWindowEvent = app.onWindowEventHook
        runtime.installPointerMap(app.pointerMapHook)
        if let keymap = app.initialKeymap { runtime.setKeymap(keymap) }
        runtime.onEdrHeadroom = app.onEdrHeadroomHook
        runtime.edrHasCompositor = app.compositorValue != nil
        runtime.edrWideColor = app.wideColorEnabled
        runtime.onKeyCapture = app.onKeyCaptureHook
        runtime.onKeyUpCapture = app.onKeyUpCaptureHook
        runtime.installPopupMenus(from: app)
        runtime.onFocus = app.onFocusHook
        runtime.onFocusExit = app.onFocusExitHook
        runtime.onModifiers = app.onModifiersHook
        runtime.onVisibility = app.onVisibilityHook
        runtime.onNetworkChange = app.onNetworkChangeHook
        runtime.setOnClockChange(app.onClockChangeHook)
        runtime.onURLChange = app.onURLChangeHook
        runtime.webPage.confirmLeave = app.confirmLeaveEnabled
        runtime.onBackGesture = app.onBackGestureHook
        runtime.onMagicTap = app.onMagicTapHook
        runtime.onFileDrag = app.onFileDragHook
        runtime.setModifierKeys(app.sendsModifierKeys)
        runtime.onIme = app.onImeHook
        runtime.onClose = app.onCloseHook
        runtime.onRest = app.onRestHook
        runtime.onMemoryWarning = app.onMemoryWarningHook
        runtime.onClipboardChange = app.onClipboardChangeHook
        runtime.onFrameLanded = app.onFrameLandedHook
        runtime.serviceHandlers = app.serviceHandlers
        runtime.onActiveTrim = app.onActiveTrimHook
        runtime.onQuit = app.onQuitHook
        runtime.turnScope = app.turnScopeHook
        runtime.turnHooks = app.turnHooks
        runtime.setSharedWindowSettings(app)
        runtime.configurePanicRecovery(app.panicRecoveryConfig)
        runtime.onReopen = app.onReopenHook
        runtime.onShare = app.onShareHook
        runtime.onOpenUrl = app.onOpenUrlHook
        runtime.tabVisitsControls = app.tabVisitsControlsEnabled
        runtime.fitHeight = app.isFitContentHeight
        runtime.fitWindowState.anchor = app.windowOptionsValue.resizeAnchor
        configureShortcuts(
            runtime: runtime,
            entries: app.globalShortcuts,
            allowUnmodified: app.allowUnmodifiedShortcutsEnabled,
            sharedHandle: app.sharedHandle
        )
    }
}

extension App {
    /// Registers a system-wide shortcut that updates `State` via `AppHandle` (`App::global_shortcut`).
    public func globalShortcut(
        _ accelerator: String,
        label: String = "",
        handler: @escaping @Sendable (inout State, inout Tx) -> Void
    ) -> App<State> {
        var copy = self
        let parsed = Result { try ParsedShortcut.parseOn(accelerator) }
            .mapError { err -> ShortcutError in
                (err as? ShortcutError) ?? .invalidAccelerator(accelerator)
            }
        copy.sharedHandle.shared.shortcuts.enqueuePending(parsed, handler: handler)
        copy.globalShortcuts.append(AppGlobalShortcutEntry(
            accelerator: accelerator,
            label: label,
            handler: handler
        ))
        return copy
    }

    /// Convenience overload ignoring `Tx` (`App::global_shortcut`).
    public func globalShortcut(
        _ accelerator: String,
        label: String = "",
        handler: @escaping @Sendable (inout State) -> Void
    ) -> App<State> {
        globalShortcut(accelerator, label: label) { state, _ in
            handler(&state)
        }
    }

    /// Allows unmodified single-key global accelerators when registering shortcuts (`App::allow_unmodified_shortcuts`).
    public func allowUnmodifiedShortcuts(_ allow: Bool = true) -> App<State> {
        var copy = self
        copy.sharedHandle.shared.shortcuts.setAllowUnmodified(allow)
        copy.allowUnmodifiedShortcutsEnabled = allow
        return copy
    }

    /// On the web, mount into this canvas from the embedding document.
    public func canvasId(_ id: String) -> App<State> {
        var copy = self
        copy.webCanvasID = id
        return copy
    }

    /// Size the selected canvas to the browser window. Content-height and document modes take precedence.
    public func fullViewport(_ enabled: Bool = true) -> App<State> {
        var copy = self
        copy.usesFullViewport = enabled
        return copy
    }

    /// Opts the web target into document flow height sizing (`App::web_document`).
    public func webDocument(_ enabled: Bool = true) -> App<State> {
        var copy = self
        copy.isWebDocument = enabled
        return copy
    }

    /// Let pointer events over empty parts of a web canvas reach the page underneath.
    /// Pair with a transparent window for a HUD. Ignored in web document mode.
    public func clickThroughEmpty(_ enabled: Bool = true) -> App<State> {
        var copy = self
        copy.isClickThroughEmpty = enabled
        return copy
    }

    /// Keep keyboard focus on the host page until the user focuses a Rune control.
    /// Ignored in document mode. Escape returns focus to the previous host element.
    public func preserveHostFocus(_ enabled: Bool = true) -> App<State> {
        var copy = self
        copy.preservesHostFocus = enabled
        return copy
    }

    /// Runs as Tab, Shift+Tab or an unhandled Escape leaves a web surface
    /// with `preserveHostFocus()`. Call `tx.focus` to keep focus inside Rune.
    public func onFocusExit(_ handler: @escaping (inout State, FocusExit, inout Tx) -> Void) -> App<State> {
        var copy = self
        copy.onFocusExitHook = handler
        return copy
    }

    /// Loads a web font before the first frame, or reads a local font file on native platforms.
    public func fontUrl(_ url: String) -> App<State> {
        fontUrls([url])
    }

    /// Loads multiple font URLs in declaration order.
    public func fontUrls(_ urls: [String]) -> App<State> {
        var copy = self
        copy.fontURLStrings.append(contentsOf: urls)
        #if !os(WASI)
        for url in urls {
            if case let .success(path) = ImageCache.filePath(for: url),
               let data = try? ImageCache.readRegularFile(URL(fileURLWithPath: path)), !data.isEmpty {
                copy.fontData.append(data)
            }
        }
        #endif
        return copy
    }

    /// Loads a face after the browser presents its first frame. Native apps read local fonts immediately.
    public func fontUrlLater(_ url: String) -> App<State> {
        #if os(WASI)
        var copy = self
        copy.lateFontURLStrings.append(url)
        return copy
        #else
        return fontUrl(url)
        #endif
    }

    /// Fetch this family the first time a text run asks for it on web.
    public func fontUrlOnDemand(_ family: String, url: String) -> App<State> {
        fontUrlOnDemandWith(.forFamily(family, url: url))
    }

    /// Fetch a fallback font only when a missing scalar is in one of these ranges.
    public func fontUrlFor(_ url: String, ranges: [ClosedRange<UInt32>]) -> App<State> {
        fontUrlOnDemandWith(.forRanges(url, ranges: ranges))
    }

    /// Attach a weight, style or Unicode-dependent font rule. Native hosts use the
    /// same local file support as fontUrl(_:).
    public func fontUrlOnDemandWith(_ font: LazyFont) -> App<State> {
        #if os(WASI)
        var copy = self
        copy.onDemandFonts.append(font)
        return copy
        #else
        let url = font.url.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? self : fontUrl(url)
        #endif
    }

    /// Returns the resolved `WebAppConfig` reflecting `webDocument`, `fitContentHeight`, and `fontUrl`.
    public var webAppConfig: WebAppConfig {
        var config = WebAppConfig(
            canvasId: webCanvasID, fullViewport: usesFullViewport,
            webDocument: isWebDocument,
            fitContentHeight: isFitContentHeight || isWebDocument,
            clickThroughEmpty: isClickThroughEmpty,
            preserveHostFocus: preservesHostFocus,
            fontUrls: fontURLStrings,
            lateFontUrls: lateFontURLStrings
        )
        // App.testIdAttribute (320e59160) and App.webAutomation (efdfd97e1) for the DOM mirror.
        config.testIdAttribute = testIdAttributeName
        config.webAutomation = isWebAutomation
        return config
    }
}

extension AppHandle {
    /// Computes top-left screen coordinates for `placement` on `display` and submits a `PlaceRequest`.
    public func place(
        _ display: DisplayTarget,
        _ placement: OverlayPlacement,
        windowSize: Vec2 = Vec2(560, 220)
    ) {
        let screens = systemDisplays()
        let chosen: DisplayInfo = {
            switch display {
            case .primary:
                return screens.first(where: \.primary) ?? screens.first ?? DisplayInfo()
            case .index(let idx):
                return (idx >= 0 && idx < screens.count) ? screens[idx] : (screens.first ?? DisplayInfo())
            case .named(let name):
                return screens.first(where: { $0.name == name }) ?? screens.first ?? DisplayInfo()
            case .id(let dispId):
                return screens.first(where: { $0.matches(dispId) }) ?? screens.first ?? DisplayInfo()
            case .native(let nativeId):
                return screens.first(where: { $0.matches(nativeId) }) ?? screens.first ?? DisplayInfo()
            case .underPointer:
                return screens.first(where: \.primary) ?? screens.first ?? DisplayInfo()
            }
        }()
        let scale = Float(max(chosen.scale, 1.0))
        let dispW = Float(chosen.size.0) / scale
        let dispH = Float(chosen.size.1) / scale
        let dispX = Float(chosen.position.0) / scale
        let dispY = Float(chosen.position.1) / scale

        switch placement {
        case .fullDisplay:
            place(PlaceRequest(position: Vec2(dispX, dispY), size: Vec2(dispW, dispH), display: display))
        case .rect(let r):
            place(PlaceRequest(position: Vec2(dispX + r.x, dispY + r.y), size: Vec2(r.width, r.height), display: display))
        case .edge(let edge, let margin):
            place(display, .edgeAligned(edge, margin: margin, align: .center, inset: 0), windowSize: windowSize)
        case let .edgeAligned(edge, margin, align, inset):
            func along(_ origin: Float, _ span: Float, _ size: Float) -> Float {
                switch align {
                case .start: return origin + inset
                case .center: return origin + max(0, (span - size) * 0.5)
                case .end: return origin + max(0, span - size - inset)
                }
            }
            let x: Float
            let y: Float
            switch edge {
            case .top:
                (x, y) = (along(dispX, dispW, windowSize.x), dispY + margin)
            case .bottom:
                (x, y) = (along(dispX, dispW, windowSize.x), dispY + max(0, dispH - windowSize.y - margin))
            case .left:
                (x, y) = (dispX + margin, along(dispY, dispH, windowSize.y))
            case .right:
                (x, y) = (dispX + max(0, dispW - windowSize.x - margin), along(dispY, dispH, windowSize.y))
            }
            place(PlaceRequest(position: Vec2(x, y), display: display))
        case .atPointer, .followPointer:
            // No pointer sample here: centers like `clamp_at_pointer(.., None, ..)` (`68ec9b5e6`).
            let r = OverlayGeometry.localRect(at: OverlayGeometry.Placement(size: windowSize), placement: placement,
                                              area: Vec2(dispW, dispH))
            place(PlaceRequest(position: Vec2(dispX + r[0], dispY + r[1]), display: display))
        }
    }
}

/// Returns current connected displays in top-left physical-pixel coordinates (`rune::displays`).
public func systemDisplays() -> [DisplayInfo] {
    if let scope = StartupScope.current, scope.headless { return scope.displays }
    #if os(macOS) || os(Linux) || os(Windows)
    if Thread.isMainThread {
        let connected = MainActor.assumeIsolated { (try? DesktopDisplays.connected()) ?? [] }
        if !connected.isEmpty {
            DisplayQueueRegistry.shared.setCachedDisplays(connected)
            return connected
        }
    }
    #endif
    let cached = displays()
    return cached.isEmpty ? [DisplayInfo()] : cached
}

/// Launches a multi-window Rune application given available display metadata (`rune::run_windows`).
@MainActor
public func runWindows(
    options: RunOptions = RunOptions(),
    arguments: [String]? = nil,
    _ makeWindows: ([DisplayInfo]) -> [AnyWindowSpec]
) throws {
    try runWindowFactoryProcess(options: options, arguments: arguments, cpuFirst: .auto, makeWindows)
}

@MainActor
internal func runWindowFactoryProcess(
    options: RunOptions, arguments: [String]?, cpuFirst: CpuFirst,
    _ makeWindows: ([DisplayInfo]) -> [AnyWindowSpec]
) throws {
    guard let parsed = try RuneStartup.arguments(arguments ?? options.arguments) else { return }
    if StartupScope.current == nil { ToolingProcessArgs.setProcessExtra(parsed.extraArgs) }
    if parsed.isHeadlessRequested {
        return try RuneMultiWindow.runHeadlessFactory(options: options, parsed: parsed, makeWindows)
    }
    try RuneMultiWindow.runNativeFactory(options: options, parsed: parsed, cpuFirst: cpuFirst) {
        (makeWindows(systemDisplays()), nil)
    }
}
