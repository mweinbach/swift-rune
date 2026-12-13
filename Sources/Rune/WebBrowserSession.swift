import Foundation
import RuneRef

/// The non-generic session retained by a mounted browser reactor.
@MainActor
final class WebBrowserSession {
    /// Picker IDs are JSON numbers. Clipboard and popup IDs are strings.
    private struct EventID: Decodable {
        let value: String
        init(_ value: String) { self.value = value }
        init(from decoder: Decoder) throws {
            let scalar = try decoder.singleValueContainer()
            if let text = try? scalar.decode(String.self) { value = text }
            else { value = String(try scalar.decode(UInt64.self)) }
        }
    }

    private struct Event: Decodable {
        var kind: String
        var id: EventID?
        var token: String?
        var event: String?
        var seq: UInt64?
        var backward: Bool?
        var escape: Bool?
        var clipboard: WebClipboardContent?
        var key, code, pointerType, text, expected, error: String?
        var phase: String?
        var start, end: WebImeOffset?
        var service, unsupported: String?
        var pointerId: Int64?
        var handle: String?
        var cancelled: Bool?
        var liveTouchContextMenu: Bool?
        var platformHint: String?
        var telemetry: [Double?]?
        var button: PointerButton?
        var base, anchor, focus: Int?
        var x, y, dx, dy, scale, h: Float?
        var scaleDelta, rotationDegrees: Float?
        var visualBand: [Float]? {
            if let visual { return visual }
            guard kind == "visualViewport", let x, let y, let dy else { return nil }
            if let scale { return [x, y, dy, scale] }
            return [x, y, dy]
        }
        var insets, visual: [Float]?
        var repeated, replace: Bool?
        var focused, visible, active, locked, reduced, increased, ok, cancel, secure: Bool?
        var deltaMode: UInt32?
        var wheelDeltaX, wheelDeltaY: Float?
        var dark, reducedMotion, reducedTransparency, contrast, hover, coarse: Bool?
        var shift, ctrl, alt, cmd, field, altGraph, isMac, lostCapture: Bool?
        // The upstream bridge and saved input streams call these fields
        // meta and repeat. An explicit Swift field wins when both are present.
        var meta, `repeat`: Bool?
        var keyModifiers: WebKeyModifierState {
            WebKeyModifierState(
                shift: shift == true, ctrl: ctrl == true, alt: alt == true, meta: cmd ?? meta ?? false,
                capsLock: capsLock == true, numLock: numLock == true, scrollLock: scrollLock == true,
                altGraph: altGraph == true, hyper: hyper == true
            )
        }
        var capsLock, numLock, scrollLock, hyper: Bool?
        var allowed: String?
        var action: AccessibilityAction?
        var number, textScale, systemTextScale, timestampMs, timeStamp, perfNowMs: Double?
        var colors: [[Double]]?
        var languages: [String]?
        var hourCycle: String?
        var change: String?
        var online, saveData, persisted, navigation: Bool?
        var connection: String?
        var files: [WebFileDescriptor]?
        var requestId: UInt64?
        var attempt: UInt64?
    }

    private struct FieldUpdate: Encodable {
        var field: WebFieldMirror?
        var activate: Bool
    }

    struct ScrollXUpdate: Encodable, Equatable {
        var path: String
        var x: Float
        var rtl: Bool
    }

    private var fieldUpdate: FieldUpdate?
    private weak var canvas: InCanvasManager?
    private var fieldSlot: Int?
    private var drawAfterInput = true
    private(set) var cpuCanvas: WebCPUCanvas?
    private let paintCPU: (Double, WebCPUCanvas?, Bool, Bool) throws -> WebCPUCanvas
    private var gpuTracker: ResidentLayerTracker?
    private let route: (Event, Double, inout Bool) -> Bool
    let pollHidden: (Double) -> Double
    private let setOccluded: (Bool) -> Bool
    private let paintDelay: (Double) -> Double
    let pacing: WebFramePacing
    private let prepareVisibleWake: (Double, Bool, Bool) -> Void
    private let terminalFailure: () -> Bool
    private let drainTerminal: (Double) -> Void
    private let textIdleReady: () -> Bool
    private let textIdleTurn: () -> Bool
    let cancelPreparedText: () -> Void
    let waker: Waker
    let spellingChanged: () -> Void
    let fontsChanged: () -> Void
    private let paint: (Double) throws -> Frame
    private let paintGPU: (Double, Bool) throws -> RenderFrame
    let presentation: WebPresentationRenderer
    let livePending: () -> Bool
    let touchActivates: () -> Bool
    private let touchPose: () -> WebTouchHandlesPose
    private var sentTouchPose = WebTouchHandlesPose()
    let enableGPUPose: () -> Void
    let finishGPU: (Bool) -> Void
    let poseOnlyFlags: () -> Int32
    let resetGPU: () -> Void
    private struct AdapterInfo: Decodable {
        let api: String
        let renderer: String
        let vendor: String?
        let version: String?
        let software: Bool?
    }

    let installGPUAdapter: (Data) -> Void
    let surfaceStatus: (WebSurfaceSignal, String) -> Int32
    private let changeDevice: (Bool) -> Void
    private let invalidateResidentPaint: () -> Void
    private var awaitingDevice = false
    let reportShaderStatus: (UInt64, ShaderStatus) -> Void
    let closePresentation: () -> Void
    private let cycleInfo: () -> (paint: CyclePaint?, sampled: Bool, simple: Bool)
    func cycles(extended: Bool = false) -> (paint: CyclePaint?, sampled: Bool, simple: Bool) {
        let info = cycleInfo()
        return extended || info.simple ? info : (nil, false, false)
    }
    let takePrewarmShaders: (_ force: Bool) -> [ShaderSpec]
    let config: WebAppConfig
    let nextIslands: () -> [PendingWebIsland]
    let wantsIslandClose: () -> Bool
    let takeWindowTitle: () -> String?
    let takeWindowHeight: () -> Float?
    let pageMetrics: () -> SIMD3<Float>
    let fullWindow: Bool
    let uiPasses: () -> Int
    let takeDeviceCallbackRestore: () -> Bool
    let takeCursor: () -> Data?
    let autoscrollActive: () -> Bool
    let takeClickThrough: () -> Data?
    let takePopup: () -> Data?
    let cancelPopups: () -> Void
    /// Answers pending frame/subtree captures on teardown (a06ef8f49, ed5a47449).
    let captures: WebCaptureQueue
    let outlines: WebOutlineSupport
    let gpuStartup: (Int32, Int32, Double) -> Double
    let cancelCaptures: () -> Void
    let secondaryClaim: () -> Data?
    let takeClipboard: () -> Data?
    let clipboardImage: (UInt64, WebClipboardImage.Request) -> WebClipboardImage?
    let closeClipboard: () -> Void
    let deferredAccessibility: () -> Int
    let dueAccessibility: () -> Int
    let enableAccessibilityPatches: () -> Void
    let takeAccessibility: () -> Data?
    let takeScrollX: () -> Data?
    let takeWebImages: () -> Data?
    let takeNativeViews: () -> Data?
    let takeShares: () -> Data?
    private let abandonShares: () -> Void
    let takeLinks: () -> Data?
    let routeLink: (String) -> Bool
    let resolveLink: (UInt64, Int32) -> Void
    let takeFileDialogRequests: () -> Data?
    let cancelFileDialogs: () -> Void
    let takePointerLockCommand: () -> Int32
    let takeFullScreenCommand: () -> Int32
    let takeTouchHoldConfirmation: () -> Double
    let fileDialogBridge = WebFileDialogBridge()
    /// `App.devState` reload bridge (`2f975a394`): key for a page path, restore, save.
    let devStateKey: (String) -> String?
    let restoreDevState: (String) -> Bool
    let saveDevState: () -> String?
    /// The drop effect/claim word after a canvas drop event (`bf28c3b5a`).
    let dropState: () -> Int32
    /// The page's next Screen Wake Lock command (`38695c064`).
    let takeKeepAwake: () -> Int32
    /// Queued browser print jobs as JSON (`26e7915b1`).
    let takePrintJobs: () -> Data?
    private let pageEffects: () -> WebPageEffects
    private var sentConfirmLeave: Bool?
    private var sentPanicked = false
    let closePage: () -> Void

    func takePageEffects() -> Data? {
        let effects = pageEffects()
        if effects.history.isEmpty && sentConfirmLeave == effects.confirmLeave
            && effects.panic == nil && sentPanicked == effects.panicked { return nil }
        sentConfirmLeave = effects.confirmLeave
        sentPanicked = effects.panicked
        return try? JSONEncoder().encode(effects)
    }

    init<State>(_ host: WebAppHost<State>) {
        let captures = WebCaptureQueue(host)
        self.captures = captures
        outlines = host.browserOutlines
        gpuStartup = { event, capabilities, nowMs in
            host.gpuStartup.browserStep(event, capabilities: capabilities, at: nowMs, seq: &host.machineSeq)
        }
        livePending = {
            !host.terminalLatch.failed && (host.runtime.livePending || host.inCanvas?.livePending == true)
        }
        terminalFailure = { host.terminalLatch.failed }
        touchActivates = { host.touchActivates }
        touchPose = { host.touchHandlesPose() }
        drainTerminal = { host.drainTerminalGpuWake(at: $0) }
        canvas = host.inCanvas
        nextIslands = { host.takePendingIslands() }
        wantsIslandClose = {
            host.wantsUnmount || host.runtime.quitRequested || host.runtime.closeWindowRequested
                || host.runtime.relaunchRequested || host.appShared?.hasPendingClose == true
        }
        let clients = InCanvasBrowser(host.inCanvas)
        waker = host.runtime.waker
        presentation = host.presentation
        pacing = host.browserPacing
        prepareVisibleWake = { host.prepareBrowserWake(at: $0, runtimeDue: $1, inputPending: $2) }
        enableGPUPose = {
            host.presentation.enabled = true
            host.presentation.touch.markFull()
            host.runtime.setLiveVisible(host.isWindowVisible)
        }
        finishGPU = { host.finishCanvasDraw(success: $0) }
        poseOnlyFlags = {
            guard host.presentation.packet?.arm == false else { return 0 }
            return host.runtime.pointer() == nil || host.runtime.isTouchInput ? 3 : 1
        }
        resetGPU = { host.resetCanvasDevice() }
        surfaceStatus = { host.webSurfaceStatus($0, reason: $1) }
        installGPUAdapter = { data in
            if !host.terminalLatch.failed { host.drawMode = .gpu }
            guard let info = try? JSONDecoder().decode(AdapterInfo.self, from: data) else { return }
            let adapter = GpuFallbackCandidate.forDriver(backend: info.api, device: info.renderer,
                vendor: info.vendor, software: info.software == true)
            host.runtime.setOutlineGliding(GpuPresentPolicy.outlineGlidingForAdapter(adapter, driver: info.version ?? ""))
        }
        changeDevice = { host.changeCanvasDevice(restored: $0) }
        invalidateResidentPaint = {
            host.presentation.lastPresented = nil
            host.runtime.markNeedsCommit()
        }
        reportShaderStatus = { host.reportCanvasShaderStatus($0, $1) }
        closePresentation = {
            host.presentation.invalidate()
            host.shutdownInCanvas()
            host.runtime.presentShutdown()
        }
        let config = host.config
        self.config = config
        let fileBridge = fileDialogBridge
        var lastTitle: String?
        takeWindowTitle = {
            guard let title = host.runtime.windowTitle, title != lastTitle else { return nil }
            lastTitle = title
            return title
        }
        var firstFit = config.fitContentHeight && !config.webDocument
        takeWindowHeight = {
            let runtime = host.runtime
            let request = runtime.hasPendingWindowFrame ? runtime.takeWindowFrameRequest() : nil
            guard !config.webDocument else { return nil }
            defer { firstFit = false }
            if let height = request?.size?.1 { return height }
            // The browser has supplied the embedded canvas width before the first draw.
            return firstFit ? runtime.contentHeight() : nil
        }
        pageMetrics = { SIMD3(host.runtime.pageHeight, host.runtime.pageOffset, host.runtime.focusedPath == nil ? 0 : 1) }
        fullWindow = !config.webDocument && (config.canvasId == nil || (config.fullViewport && !config.fitContentHeight))
        uiPasses = { host.uiPasses }
        takeDeviceCallbackRestore = { host.takeDeviceCallbackRestore() }
        textIdleReady = {
            let runtime = host.runtime
            return runtime.textIdleOwed && !runtime.hasPendingCommit && !runtime.livePending &&
                MainQueueDispatcher.shared.pendingCount == 0
        }
        textIdleTurn = { host.runtime.textIdleTurn() }
        cancelPreparedText = { host.runtime.cancelPreparedText() }
        spellingChanged = {
            host.runtime.markNeedsCommit()
            clients.sessions { $0.spellingChanged() }
        }
        fontsChanged = {
            clients.sessions { $0.fontsChanged() }
            host.runtime.textSystem.invalidateWindowFontFaces()
            host.runtime.invalidateFontFamilyLayout(at: host.runtime.currentTime)
        }
        let popup = WebPopupSession(host, style: host.popupMenuStyle)
        takePopup = { clients.popup(popup.take) }
        secondaryClaim = {
            if let child = clients.focused { return child.secondaryClaim() }
            return popup.secondaryClaim()
        }
        cancelPopups = {
            host.runtime.cancelPopups()
            clients.sessions { $0.cancelPopups() }
        }
        cancelCaptures = {
            captures.close()
            host.runtime.cancelAfterPresented()
            host.runtime.cancelFrameCaptures(.windowClosed)
            host.runtime.cancelAllSubtreeCaptures("window closed")
        }
        let clipboard = WebClipboardSession(host)
        takeClipboard = {
            clients.requests(.clipboard, primary: clipboard.takeRequests()) { $0.takeClipboard() }
        }
        clipboardImage = { id, request in
            if clients.isChildID(id) {
                // The final write acknowledgment, not extraction or an encoding
                // retry, owns retirement of the child routing token.
                guard let target = clients.recipient(.clipboard, id: id, consume: false) else { return nil }
                return clients.session(target.slot)?.clipboardImage(target.id, request)
            }
            return clipboard.extractImage(String(id), request: request)
        }
        closeClipboard = { clipboard.close() }
        var clickThrough = WebClickThroughSync()
        takeClickThrough = {
            guard config.clickThroughEmpty && !config.webDocument else { return nil }
            return clickThrough.update(host.runtime) { rects in
                host.inCanvas?.collectClickThrough(into: &rects) == true
            }
        }
        let cursor = WebCursorProjection()
        takeCursor = { cursor.update(host.inCanvas?.cursor ?? host.runtime.currentCursor()) }
        autoscrollActive = { host.inCanvas?.focusedClient?.autoscrollActive ?? host.runtime.autoscrollActive }
        let accessibility = WebAccessibilityProjection()
        deferredAccessibility = { accessibility.deferredPull(host.runtime, at: RuneExecutionContext.hostUptime) }
        dueAccessibility = { accessibility.scheduledPull(host.runtime, at: RuneExecutionContext.hostUptime) }
        enableAccessibilityPatches = accessibility.enablePatches
        takeAccessibility = { accessibility.update(host.runtime) }
        var nativeSync = WebNativeViewSync()
        takeNativeViews = {
            let runtime = host.runtime
            let draws = runtime.nativeViews()
            if let state = runtime.nativeViewState {
                for draw in draws { draw.view?.bind(state.inbox) }
            }
            let offset = runtime.isPageMode ? Double(runtime.pageOffset) * Double(runtime.zoom()) : 0
            return nativeSync.take(draws, scale: runtime.windowScale(), documentOffset: offset,
                                   command: runtime.takeNativeViewFocusCommand())
        }
        var webImagesSync = WebImagesSync()
        takeWebImages = { webImagesSync.takeJSONData(for: host.runtime.webImages()) }
        host.runtime.urlOpener.headless = false
        host.runtime.webPage.live = true
        #if os(WASI) && RUNE_BROWSER_TEXT
        if let href = WebApp.currentURL() { host.runtime.setCurrentURL(href) }
        #endif
        let lifecycle = WebPageLifecycle()
        func flushQuit(at time: Double? = nil) -> Bool {
            lifecycle.flush {
                QuitLifecycle.withScopedQuit(.quitting(.user)) {
                    host.runtime.dispatchQuit(at: time)
                }
            }
        }
        closePage = {
            _ = flushQuit()
            lifecycle.dispose()
        }
        pageEffects = {
            if host.wantsUnmount || host.runtime.quitRequested || host.runtime.closeWindowRequested
                || host.runtime.relaunchRequested { _ = flushQuit() }
            var combined = WebPageEffects(history: host.runtime.takeHistoryRequests(),
                                          confirmLeave: !lifecycle.disposed && host.runtime.webPage.confirmLeave)
            combined.panic = host.runtime.webPage.panic
            combined.panicked = host.runtime.isPanicked
            host.runtime.webPage.panic = nil
            clients.sessions { child in combined.include(child.pageEffects()) }
            return combined
        }
        takeShares = {
            var data: Data?
            if let shown = host.runtime.takeShare() {
                var item = shown.content.json
                item["id"] = String(shown.reply.id)
                data = try? JSONSerialization.data(withJSONObject: [item])
                if data == nil { shown.reply.send(.failure(.failed("the share could not be encoded"))) }
            }
            return clients.requests(.share, primary: data) { $0.takeShares() }
        }
        let lostShares = {
            host.runtime.refuseShare("the GPU device was lost")
            clients.sessions { $0.abandonShares() }
        }
        abandonShares = lostShares
        takeLinks = {
            let links = host.runtime.takeOpenUrlThenRequests()
            let entries: [[String: Any]] = links.map { id, link in
                ["id": String(id), "sameTab": link.sameTab, "url": link.url]
            }
            let data = entries.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: entries)
            return clients.requests(.link, primary: data) { $0.takeLinks() }
        }
        routeLink = { host.sameTabRouter?($0) == true }
        resolveLink = { id, status in
            if let target = clients.recipient(.link, id: id) {
                clients.session(target.slot)?.resolveLink(target.id, status)
                return
            }
            let result: Result<Void, OpenUrlError>
            switch status {
            case 0: result = .success(())
            case 1: result = .failure(.failed("the browser blocks new tabs outside a click or key press"))
            default: result = .failure(.failed("the browser could not open the link"))
            }
            if host.runtime.resolveOpenUrlThen(id, result: result) {
                host.presentation.touch.markFull()
            }
        }
        takeFileDialogRequests = {
            let runtime = host.runtime
            if let request = runtime.takeHostedFileDialog() {
                if request.handles {
                    fileBridge.requestHandles(kind: request.kind, multiple: request.multiple, options: request.options) {
                        [weak runtime] answer in
                        runtime?.answerFileDialogHandles(request.id, answer)
                    }
                } else {
                    runtime.answerHostedFileDialog(request, .failure(FileDialogError(WebFileDialogBridge.unsupportedMessage)))
                }
            }
            return clients.requests(.dialog, primary: fileBridge.takeRequestsJSON()) { $0.takeFileDialogRequests() }
        }
        cancelFileDialogs = {
            clients.sessions { $0.cancelFileDialogs() }
            fileBridge.cancelAll()
            host.runtime.cancelFileDialogs(at: host.runtime.currentTime)
            host.runtime.cancelShares()
            host.runtime.cancelUserPresence()
        }
        devStateKey = { host.devStateKey(pathname: $0) }
        restoreDevState = { host.restoreDevState(encoded: $0) }
        saveDevState = { host.saveDevState() }
        dropState = { clients.drop?.dropState() ?? host.dropState }
        takeKeepAwake = { host.takeKeepAwakeCommand() }
        takePrintJobs = { host.takePrintJobsJSON() }
        host.runtime.setTouchHoldPolicy(.confirmingTimer)
        takeTouchHoldConfirmation = {
            if let focused = clients.focused { return focused.takeTouchHoldConfirmation() }
            switch host.runtime.takeTouchHoldCommand() {
            case .confirm(let attempt): return Double(attempt.rawValue)
            case .cancel: return -1
            case nil: return 0
            }
        }
        takeFullScreenCommand = { host.runtime.takeFullScreenRequest()?.webCode ?? 0 }
        takePointerLockCommand = {
            if let focused = clients.focused { return focused.takePointerLockCommand() }
            defer { host.pendingPointerLockCommand = 0 }
            return host.pendingPointerLockCommand
        }
        var lastScrollX: [ScrollXUpdate] = []
        takeScrollX = {
            guard host.config.webDocument else { return nil }
            let runtime = host.runtime
            var next: [ScrollXUpdate] = []
            for node in runtime.flatNodes where node.el.layout.scrollAxes == [.horizontal] {
                let x = runtime.scrollOffsets[node.path]?.x ?? 0
                next.append(ScrollXUpdate(path: node.path, x: x, rtl: node.flow == .rtl))
            }
            var changed: [ScrollXUpdate] = []
            for item in next {
                let known = lastScrollX.first(where: { $0.path == item.path })
                if known == nil || abs((known?.x ?? 0) - item.x) > 0.5 || known?.rtl != item.rtl {
                    changed.append(item)
                }
            }
            lastScrollX = next
            guard !changed.isEmpty else { return nil }
            return try? JSONEncoder().encode(changed)
        }
        route = { event, now, scrollOnly in
            if host.terminalLatch.failed { return false }
            if let manager = host.inCanvas,
               let consumed = Self.routeInCanvas(event, manager: manager, clients: clients, at: now) {
                return consumed
            }
            if (event.kind == "preferences" || event.kind == "init"), let hint = event.platformHint {
                #if os(WASI)
                let platform = hint.split(separator: "\u{1f}", maxSplits: 2, omittingEmptySubsequences: false)
                KeyPlatform.setBrowserPlatform(userAgentDataPlatform: platform.first.map(String.init),
                                               navigatorPlatform: platform.dropFirst().first.map(String.init))
                #endif
                let enabled = WebMath.webAutoscrollEnabled(fromHint: hint)
                host.runtime.setAutoscrollEnabled(enabled)
                host.inCanvas?.setAutoscrollEnabled(enabled)
            }
            let key = event.key ?? ""
            switch event.kind {
            case "gpuFallback":
                let stage: GpuFallbackStage
                switch event.code {
                case "device_lost": stage = .deviceLost; lostShares()
                case "handover_timeout": stage = .handoverTimeout
                case "shader": stage = .shader
                default: stage = .`init`
                }
                if let message = event.text { host.appShared?.setWindowError(message) }
                host.notifyGpuFallback(stage: stage, reason: event.error ?? "")
                return true
            case "init":
                var viewportChanged = false
                if let insets = event.insets, insets.count == 4 {
                    viewportChanged = host.runtime.setSafeAreaInsets(SIMD4(insets[0], insets[1], insets[2], insets[3])) || viewportChanged
                }
                let snapshot = WebPlatformSnapshot(
                    dark: event.dark,
                    reducedMotion: event.reducedMotion ?? event.reduced ?? false,
                    reducedTransparency: event.reducedTransparency ?? false,
                    increasedContrast: event.contrast ?? event.increased ?? false,
                    forcedColors: event.colors,
                    textScale: event.textScale,
                    languages: event.languages,
                    hourCycle: WebMath.parseHourCycle(event.hourCycle),
                    hover: event.hover,
                    coarse: event.coarse,
                    focused: event.focused ?? true,
                    visible: event.visible ?? true,
                    visualViewport: event.visual,
                    largeViewportHeight: event.h ?? 0
                )
                let outcome = host.applyPlatformInit(snapshot, viewportChanged: viewportChanged, at: now)
                return outcome.action == .commitFrame
            case "clock_change":
                guard let kind = WebMath.parseClockChange(event.change) else { return false }
                host.runtime.notifyClockChange(kind)
                return true
            case "visibility":
                let action = host.handleVisibility(
                    visible: event.visible ?? false,
                    focused: event.focused ?? false,
                    at: now
                )
                return action == .redraw || action == .show
            case "transparency":
                let prev = host.runtime.systemReducedTransparency()
                let next = event.reduced ?? false
                host.runtime.setSystemReducedTransparency(next)
                return prev != next
            case "browserURL":
                guard let href = event.text, !href.isEmpty else { return false }
                return event.navigation == true ? host.runtime.notifyURLChange(href) : host.runtime.setCurrentURL(href)
            case "network":
                let status = WebMath.networkStatus(online: event.online ?? true, connection: event.connection,
                                                   saveData: event.saveData ?? false)
                return host.runtime.setNetworkStatus(status)
            case "pagehide":
                return flushQuit(at: now)
            case "pageshow":
                lifecycle.show(persisted: event.persisted == true)
                return event.persisted == true
            case "hour_cycle", "hourCycle":
                guard let cycle = WebMath.parseHourCycle(event.hourCycle) else { return false }
                return host.runtime.receiveWebHourCycle(cycle)
            case "languages":
                guard let languages = event.languages else { return false }
                return host.runtime.receivePlatformLanguages(languages)
            case "textScale", "text_scale":
                let next = WebMath.parseTextScale(event.textScale ?? event.scale.map(Double.init))
                let prev = host.runtime.systemTextScale()
                host.runtime.setSystemTextScale(next)
                return prev != next
            case "contrast":
                let colors = WebMath.parseSystemContrast(event.colors)
                let increased = (event.increased ?? event.contrast ?? false) || colors != nil
                let colorsChanged = host.runtime.systemContrast() != colors
                let incChanged = host.runtime.systemIncreasedContrast() != increased
                host.runtime.setSystemContrast(colors)
                host.runtime.setSystemIncreasedContrast(increased)
                return colorsChanged || incChanged
            case "viewport", "visualViewport":
                var changed = false
                if let insets = event.insets, insets.count == 4 {
                    changed = host.runtime.setSafeAreaInsets(SIMD4(insets[0], insets[1], insets[2], insets[3])) || changed
                }
                if host.setVisualViewport(event.visualBand, largeHeight: event.h ?? 0) {
                    changed = true
                }
                return changed
            case "fullscreen":
                guard let active = event.active, host.runtime.isFullScreen() != active else { return false }
                host.runtime.setFullScreenState(active)
                return true
            case "pointerLock", "pointer_lock":
                return host.handlePointerLock(locked: event.locked ?? false, at: now)
            case "pointerMotion", "pointer_motion":
                return host.handlePointerMotion(dx: event.dx ?? 0, dy: event.dy ?? 0, at: now)
            case "gestureStart", "gesture_start":
                guard !host.config.webDocument, !host.config.fitContentHeight else { return false }
                let point = event.x.flatMap { x in event.y.flatMap { host.runtime.mapWindowPoint(x, $0) } }
                guard let point = point ?? host.runtime.pointer() else { return false }
                return host.runtime.hasMagnifyOrRotate(at: point)
            case "gesture":
                guard !host.config.webDocument, !host.config.fitContentHeight,
                      let phase = event.phase.flatMap(GesturePhase.init(rawValue:)) else { return false }
                let rt = host.runtime
                let position = event.x.flatMap { x in event.y.flatMap { rt.mapWindowPoint(x, $0) } }
                guard let point = position ?? rt.pointer() else { return false }
                let zoom = event.scaleDelta.flatMap { $0.isFinite ? $0 : nil } ?? 0
                let rotation = event.rotationDegrees.flatMap { $0.isFinite ? $0 : nil } ?? 0
                let cancelled = event.cancelled == true || phase == .cancelled
                let changed = phase == .changed && !cancelled
                if changed && zoom == 0 && rotation == 0 { return false }
                rt.dispatchModifiers(event.keyModifiers.mods, at: now)
                if !changed || zoom != 0 {
                    _ = rt.magnify(MagnifyEvent(delta: zoom, phase: phase, cancelled: cancelled), at: point, now: now)
                }
                if !changed || rotation != 0 {
                    _ = rt.rotate(RotateEvent(degrees: rotation, phase: phase, cancelled: cancelled), at: point, now: now)
                }
                return true
            case "hover":
                guard !host.runtime.touching() else { return false }
                guard let point = host.runtime.mapWindowPoint(event.x ?? 0, event.y ?? 0) else {
                    return host.runtime.observePointerLeave(at: now)
                }
                let band = host.config.webDocument ? host.runtime.pageWindow.start : 0
                return host.runtime.observePointer(at: Vec2(point.x, point.y + band), at: now)
            case "leave":
                guard !host.runtime.touching(), !host.runtime.pointerLocked() else { return false }
                if host.runtime.hasPointerMap() { return host.runtime.observePointerLeave(at: now) }
                host.runtime.pointerExit(at: now)
                return true
            case "menu":
                return popup.answer(event.id?.value, token: event.token)
            case "secondaryBrowser":
                host.runtime.secondaryAbandon()
                return false
            case "clipboardCopy", "clipboardCut":
                return clipboard.copySelection(forCut: event.kind == "clipboardCut")
            case "clipboardCommitCut":
                return clipboard.finishCut(at: now)
            case "clipboardCancelCut":
                clipboard.cancelCut()
                return true
            case "clipboardPaste":
                if let value = event.clipboard {
                    return clipboard.paste(value, at: now)
                }
                if let files = event.files, !files.isEmpty {
                    return clipboard.paste(WebClipboardContent(ClipboardContent(""), files: files), at: now)
                }
                return false
            case "clipboardPrepareImagePaste":
                return clipboard.prepareImagePaste()
            case "clipboardReply":
                return clipboard.finishRead(key, value: event.clipboard)
            case "clipboardWriteAck", "clipboardCopyAck":
                guard let id = event.id?.value ?? event.key else { return false }
                return clipboard.finishWrite(id, ok: event.ok == true, errorCode: event.error)
            case "shareReply":
                guard let id = event.id.flatMap({ UInt64($0.value) }),
                      let sharing = host.runtime.sharing, sharing.phase == .showing(id) else { return false }
                let result: ShareResult
                if let unsupported = event.unsupported { result = .failure(.unsupported(unsupported)) }
                else if let error = event.error { result = .failure(.failed(error)) }
                else if event.cancel == true { result = .success(nil) }
                else if let service = event.service { result = .success(service) }
                else { return false }
                sharing.replies.submit(id, result)
                host.runtime.waker.wake()
                return true
            case "fileDialog", "file_dialog":
                let reqID = event.requestId ?? event.id.flatMap { UInt64($0.value) }
                guard let reqID else { return false }
                let response = WebFileDialogResponse(
                    id: reqID,
                    error: event.error,
                    cancel: event.cancel,
                    files: event.files
                )
                #if os(WASI)
                return fileBridge.handleResponse(response, requireClaim: true)
                #else
                return fileBridge.handleResponse(response)
                #endif
            case "accessibility":
                guard let action = event.action, let path = event.key else { return false }
                let value = event.number.map(AccessibilityActionValue.number) ?? event.text.map(AccessibilityActionValue.text)
                let handled = WebAccessibilityProjection.performLinkAction(path, action: action, in: host.runtime, at: now)
                    ?? host.runtime.accessibilityAction(path, action, value: value, at: now)
                if handled { host.syncField(activate: true) }
                return handled
            case "a11yCustom", "a11y_custom":
                guard let path = event.key, let actionID = event.id?.value else { return false }
                let handled = WebAccessibilityProjection.performCustomAction(
                    path: path,
                    actionID: actionID,
                    in: host.runtime,
                    at: now
                )
                if handled { host.syncField(activate: true) }
                return handled
            case "a11yFlush", "a11y_flush":
                accessibility.demandFlush()
                return false
            case "mods", "key", "keyup":
                let snapshot = event.keyModifiers
                host.syncKeyModifierState(snapshot)
                var mods = snapshot.mods
                host.runtime.dispatchModifiers(mods, at: now)
                if event.kind == "mods" { return false }
                // An embedded browser or replay can run on a different platform
                // from its editor. Translate a lone primary modifier only in
                // that case. Preserve physical Control and Meta combinations.
                if let mac = event.isMac, mac != KeyPlatform.current.isMac {
                    if mac && mods.logo && !mods.ctrl {
                        mods.logo = false
                        mods.ctrl = true
                    } else if !mac && mods.ctrl && !mods.logo {
                        mods.ctrl = false
                        mods.cmd = true
                        mods.logo = true
                    }
                }
                // Editable text arrives through the DOM proxy. While autoscrolling,
                // a printable key dismisses the gesture before it can edit a field.
                if event.kind == "key", !mods.ctrl, !mods.cmd, key != " ",
                   key.unicodeScalars.count == 1, let first = key.unicodeScalars.first,
                   !CharacterSet.controlCharacters.contains(first),
                   !host.runtime.autoscrollActive, host.runtime.webImeTarget == .field { return false }
                return host.handleKey(code: event.code ?? "", key: key, mods: mods, fromField: event.field == true,
                                      pressed: event.kind == "key", repeated: event.repeated ?? event.repeat ?? false, at: now)
            case "focus":
                let focused = event.focused ?? false
                host.browserPacing.cap.setFocused(focused)
                host.frameReports.host?.reportFocus(focused)
                if !focused {
                    host.clearTouchHandles()
                    host.frameReports.clearInput()
                }
                host.inCanvas?.setHostFocused(focused)
                host.runtime.windowFocus(focused && host.inCanvas?.focused == nil, at: now)
                if !focused {
                    host.resetKeyModifierState()
                    _ = host.runtime.keysLost(at: now)
                    host.runtime.cancelPointer(at: now)
                    _ = host.runtime.finishComposition(at: now)
                    host.runtime.cancelPopups()
                }
                return true
            case "ime":
                return host.runtime.webIme(phase: event.phase, text: event.text,
                                           start: event.start?.value, end: event.end?.value, at: now)
            case "focuslost":
                host.resetKeyModifierState()
                host.clearTouchHandles()
                _ = host.runtime.physicalInput(.focusLost, at: now)
                host.runtime.cancelPointer(at: now)
                _ = host.runtime.finishComposition(at: now)
                host.runtime.cancelPopups()
                return true
            case "native_view_focus":
                return host.handleNativeViewFocus(id: event.id?.value, event: event.event, seq: event.seq,
                                                  backward: event.backward, at: now)
            case "canvasBlur", "canvas_blur":
                guard host.config.preserveHostFocus else { return false }
                guard host.runtime.focusedPath != nil else {
                    host.runtime.clearTabStartFocusPath()
                    return false
                }
                let redirected = host.runtime.releaseHostFocus(event.escape == true ? .escape : nil, at: now)
                host.finishActivation(at: now, activate: redirected)
                return true
            case "tab_enter":
                guard host.runtime.webTabEnter(backward: event.backward == true, at: now) else { return false }
                host.finishActivation(at: now)
                return true
            case "fieldBlur", "field_blur":
                let changed = host.handleFieldBlur(key: key, escape: event.escape == true, at: now)
                if changed && event.escape == true { host.finishActivation(at: now, activate: host.runtime.focusedPath != nil) }
                return changed
            case "file_drag_over", "file_drag_leave", "file_drop", "text_drag_over", "text_drop":
                guard let kind = WebDropEvent.Kind(rawValue: event.kind) else { return false }
                let mods = event.keyModifiers.mods
                let point = event.x.flatMap { x in event.y.map { Vec2(x, $0) } }
                return host.handleFileDrop(WebDropEvent(
                    kind: kind, point: point, mods: mods,
                    allowed: WebDrop.parseEffectAllowed(event.allowed), files: event.files ?? [], text: event.text
                ), at: now)
            case "touchHold", "touch_hold":
                guard let id = event.pointerId, id >= 0 else { return false }
                let handled = host.runtime.hostTouchHold(id: UInt64(id), at: now)
                if handled { host.touchSelection.noteTouchSelection() }
                return handled
            case "touchHoldConfirm", "touch_hold_confirm":
                guard let attempt = event.attempt else { return false }
                let handled = host.runtime.confirmTouchHold(AttemptToken(attempt), at: now)
                if handled { host.touchSelection.noteTouchSelection() }
                return handled
            case "touch_handle_grab":
                return host.touchGrab(handle: event.handle, x: event.x ?? 0, y: event.y ?? 0)
            case "touch_handle_drag":
                return host.touchDrag(x: event.x ?? 0, y: event.y ?? 0)
            case "touch_handle_release":
                return host.touchRelease(cancelled: event.cancelled == true)
            case "pointerdown", "pointerup", "pointermove", "pointercancel":
                let mods = event.keyModifiers.mods
                let sample = event.telemetry.flatMap { WebMath.decodeWebPointerTelemetry($0, zoom: host.runtime.zoom()) }
                let pointerType = sample?.kind.rawValue ?? event.pointerType ?? "mouse"
                if event.kind == "pointerdown" {
                    (pointerType == "touch" ? InputTime.PersonInput.touch : .press).arrived()
                }
                if event.kind == "pointercancel" && pointerType != "touch" {
                    // The browser releases capture after a normal pointerup too.
                    // Keep hover and latched autoscroll when there is no held input.
                    if event.lostCapture == true && !host.runtime.pointerCaptured &&
                        !host.runtime.autoscrollHeld && host.runtime.inputMachines.controlClick == .ordinary {
                        return false
                    }
                    // Capture loss lacks a fresh measurement. End the stroke
                    // with its last sample instead of Chromium's dummy zeroes.
                    let previous = host.runtime.replacePointerTelemetry(event.lostCapture == true ? nil : sample)
                    defer { host.runtime.replacePointerTelemetry(previous) }
                    host.runtime.cancelPointer(at: now)
                    return true
                }
                guard let x = event.x, let y = event.y else { return false }
                host.runtime.dispatchModifiers(mods, at: now)
                let phase: TouchPhase
                switch event.kind {
                case "pointerdown": phase = .started
                case "pointerup": phase = .ended
                case "pointercancel": phase = .cancelled
                default: phase = .moved
                }
                let button = event.button ?? .primary
                let eventTime: Double
                if pointerType == "touch",
                   let ts = event.timestampMs ?? event.timeStamp, let perfNow = event.perfNowMs {
                    eventTime = WebMath.webTouchEventTime(rtNow: now, eventTimestampMs: ts, perfNowMs: perfNow)
                } else {
                    eventTime = now
                }
                let id = sample?.id ?? UInt64(clamping: event.pointerId ?? (pointerType == "touch" ? 1 : 0))
                let wasPan = phase == .moved && pointerType == "touch" &&
                    host.runtime.touchPanViewport(finger: id) != nil
                let delivered = host.handlePointer(
                    phase, x: x, y: y, button: button, pointerType: pointerType,
                    pointerID: id, telemetry: sample, mods: mods, at: eventTime, holdClock: now, isMac: event.isMac == true
                )
                scrollOnly = wasPan && host.runtime.touchPanViewport(finger: id) != nil
                return delivered
            case "preferences":
                guard let dark = event.dark, let motion = event.reducedMotion, let contrast = event.contrast,
                      let hover = event.hover, let coarse = event.coarse else { return false }
                host.updatePreferences(dark: dark, reducedMotion: motion, increasedContrast: contrast, hover: hover, coarse: coarse)
                if let live = event.liveTouchContextMenu {
                    let policy = WebMath.webTouchHoldPolicy(liveContextMenu: live)
                    host.runtime.setTouchHoldPolicy(policy == .hostContextMenu ? .hostContextMenu : .confirmingTimer)
                }
                if let rt = event.reducedTransparency { host.runtime.setSystemReducedTransparency(rt) }
                if let ts = event.textScale ?? event.systemTextScale { host.runtime.setSystemTextScale(WebMath.parseTextScale(ts)) }
                if let langs = event.languages { host.runtime.receivePlatformLanguages(langs) }
                if let cycle = WebMath.parseHourCycle(event.hourCycle) { host.runtime.receiveWebHourCycle(cycle) }
                if let colors = event.colors { host.runtime.setSystemContrast(WebMath.parseSystemContrast(colors)) }
                return true
            case "pageScroll":
                guard host.config.webDocument, let y = event.y else { return false }
                let runtime = host.runtime
                let oldWindow = runtime.pageWindow.start
                let moved = runtime.setPageScroll(y, at: now)
                let delta = runtime.pageWindow.start - oldWindow
                let pointer = runtime.pointerPosition
                if delta != 0, !runtime.isTouching, pointer.x >= 0, pointer.y >= 0, pointer.y < runtime.viewport.y {
                    runtime.pointerMove(to: Vec2(pointer.x, pointer.y + delta), at: now)
                }
                return moved
            case "pageScrollX":
                guard host.config.webDocument, let path = event.key, let x = event.x else { return false }
                let moved = host.runtime.setPageScrollX(path, x: x)
                if moved, let offset = host.runtime.scrollOffsets[path], abs(offset.x - x) < 0.5 {
                    accessibility.acknowledgeDocumentScroll(path, x: offset.x)
                    if let idx = lastScrollX.firstIndex(where: { $0.path == path }) {
                        lastScrollX[idx].x = offset.x
                    }
                }
                return moved
            case "resize":
                guard let width = event.x, let height = event.y, let scale = event.scale,
                      width > 0, height > 0, scale >= 0.5,
                      width * scale <= 16384, height * scale <= 16384 else { return false }
                let resized = host.resize(cssSize: (width, height),
                                   reportedPixels: (UInt32((width * scale).rounded()), UInt32((height * scale).rounded())),
                                   scale: scale)
                var insetsChanged = false
                if let insets = event.insets, insets.count == 4 {
                    insetsChanged = host.runtime.setSafeAreaInsets(SIMD4(insets[0], insets[1], insets[2], insets[3]))
                }
                // Legacy resize events carry no visual data. They must not clear a keyboard overlay.
                if (event.visual != nil || event.h != nil),
                   host.setVisualViewport(event.visual, largeHeight: event.h ?? 0) {
                    insetsChanged = true
                }
                if host.config.webDocument, let view = event.dy {
                    return host.runtime.setPageBand(host.runtime.viewport.y, view: view) || resized || insetsChanged
                }
                return resized || insetsChanged
            case "wheel":
                guard let x = event.x, let y = event.y, let dx = event.dx, let dy = event.dy,
                      let mode = WebMath.WheelDeltaMode(rawValue: event.deltaMode ?? 0) else { return false }
                let mods = event.keyModifiers.mods
                host.runtime.dispatchModifiers(mods, at: now)
                guard let point = host.runtime.mapWindowPoint(x, y) else { return false }
                let stamp = WebMath.webTouchEventTime(rtNow: now, eventTimestampMs: event.timeStamp ?? 0,
                                                      perfNowMs: event.perfNowMs ?? 0)
                let wheel = WebMath.browserWheel(dx: dx, dy: dy, mode: mode, mods: mods, isMac: event.isMac == true,
                                                 viewport: host.runtime.windowViewport(), time: stamp,
                                                 linePoints: host.runtime.wheelLine ?? 40,
                                                 wheelDeltaX: event.wheelDeltaX, wheelDeltaY: event.wheelDeltaY,
                                                 scale: event.scale ?? host.devicePixelRatio)
                if mods.ctrl && !mods.alt {
                    // Unclaimed pinches stay with browser zoom. Ctrl+Option is an ordinary wheel chord.
                    guard !host.config.webDocument else { return false }
                    return host.runtime.pinchWheel(dy: wheel.dy, ticks: wheel.ticks, at: point, now: now)
                }
                if host.config.fitContentHeight && abs(wheel.dy) >= abs(wheel.dx) { return false }
                host.runtime.hostInput(.wheel) {
                    host.runtime.wheelFromWindow(wheel, at: point, now: now)
                }
                return true
            case "insert":
                guard let text = event.text else { return false }
                if event.replace == true {
                    return host.handleSecureFieldReplace(key: key, text: text, at: now)
                }
                return host.handleSecureFieldInsert(key: key, text: text, at: now)
            case "secureReplace", "secure_replace":
                guard let text = event.text else { return false }
                return host.handleSecureFieldReplace(key: key, text: text, at: now)
            case "autofill":
                guard let text = event.text else { return false }
                return host.handleCredentialPeerAutofill(key: key, text: text, secure: event.secure == true, at: now)
            case "edit", "preedit", "selection":
                guard let base = event.base, let expected = event.expected else { return false }
                if event.kind == "preedit" || (event.kind == "edit" && (event.start != nil || event.end != nil)) {
                    guard let start = event.start?.value, let end = event.end?.value else { return false }
                    return host.handleFieldReplacement(key: key, base: base, expected: expected,
                        start: start, end: end, text: event.text ?? "", preedit: event.kind == "preedit",
                        anchor: event.anchor, focus: event.focus, at: now)
                }
                guard let anchor = event.anchor, let focus = event.focus else { return false }
                if event.kind == "edit" {
                    guard let text = event.text else { return false }
                    return host.handleFieldEdit(key: key, base: base, expected: expected, text: text,
                                                anchor: anchor, focus: focus, at: now)
                }
                return host.handleFieldSelection(key: key, base: base, expected: expected,
                                                 anchor: anchor, focus: focus, at: now)
            case "sync":
                host.invalidateFieldMirror()
                host.syncField(activate: false)
                return false
            default: return false
            }
        }
        var sentPrewarm = false
        takePrewarmShaders = { force in
            let incoming = host.runtime.retainPrewarmRequests()
            if sentPrewarm && !force { return incoming }
            sentPrewarm = true
            return dedupPrewarmSpecs(incoming + host.runtime.sharedWindowSettings.prewarmShaders)
        }
        pollHidden = { host.pollCoveredCanvas(at: $0) }
        setOccluded = { host.setCanvasOccluded($0) }
        paintDelay = { now in
            let rt = host.runtime
            if host.terminalLatch.failed {
                return host.terminalLatch == .pollOwed || host.appWakeGate.isPending ||
                    MainQueueDispatcher.shared.pendingCount > 0 ? 0 : .infinity
            }
            if host.appWakeGate.isPending || host.inCanvas?.wantsRedraw == true ||
                rt.nativeViewState?.inbox.isEmpty == false ||
                rt.hasPendingAfterPresented || rt.hasAfterPresentedAnswers || rt.hasPendingShaderPrewarm ||
                rt.hasPendingFrameCaptures || rt.hasPendingSubtreeCaptures || rt.hasCaptureAnswers { return 0 }
            if host.compositor?.isAnimating == true || MainQueueDispatcher.shared.pendingCount > 0 ||
                rt.hasPendingCommit || rt.isAnimating || rt.retainedPresentAnimating || rt.livePending { return 0 }
            let due = min(rt.wakeDeadline() ?? .infinity, rt.retainedPresentWakeDeadline ?? .infinity,
                          host.inCanvas?.deadline ?? .infinity)
            let delay = max(0, due - now)
            if delay <= CyclePaint.displayTolerance, host.recordedCyclePaint != nil,
               due == rt.activePaintedLoopWake, (rt.pollWakeDeadline() ?? .infinity) > due {
                return 0
            }
            return delay
        }
        paintCPU = { now, previous, force, referenceSurfaces in
            let atlas = host.runtime.textSystem.glyphAtlas
            let canvas = previous ?? WebCPUCanvas(glyphAtlas: atlas, transparent: host.config.transparent)
            canvas.registerTracker(host.runtime.residentCacheTracker)
            let start = atlas.outlineFillStats.elapsedNs
            var frame = try host.renderGPUFrame(at: now, stagingCPU: true)
            let nativeScale = host.runtime.pixelScale
            let cap = host.drawMode == .cpu(.pendingGpu) && !referenceSurfaces &&
                host.inCanvas?.hasVisible != true
            let scale = WebMath.cpuBackingScale(width: frame.width, height: frame.height,
                native: nativeScale, viewport: host.runtime.viewport, cap: cap)
            // Repaint the committed scene without advancing state, input or
            // the native layout scale. Keep native pixels if isolation fails.
            if scale < nativeScale, let preview = try? host.runtime.paintAtScale(scale).get() {
                frame = preview.frame
            }
            sentPrewarm = false
            host.runtime.retainPrewarmRequests()
            if frame.residentTracker == nil { canvas.registerTracker(nil) }
            let reference: ((RenderFrame) -> RefScene)?
            if referenceSurfaces {
                reference = { host.referenceCanvas($0) }
            } else {
                reference = nil
            }
            try canvas.paint(
                frame,
                smoothing: host.runtime.fontSmoothing,
                compositor: host.compositor != nil,
                force: force,
                fillNs: atlas.outlineFillStats.elapsedNs &- start,
                allowDegraded: host.webStart != .gpuFirst,
                atlasResets: Int(clamping: atlas.resets),
                referenceCanvas: reference
            )
            if !canvas.blockedOnGPU {
                if captures.enabled { canvas.answerCaptures(host.runtime) }
                let submitted = host.submitStagedCanvas()
                host.finishInCanvas()
                host.runtime.recordPresentedDamageBounds(canvas.rects)
                host.finishDrawnCanvas(submitted: submitted)
            }
            return canvas
        }
        paint = {
            let frame = try host.renderFrame(at: $0)
            sentPrewarm = false
            host.runtime.retainPrewarmRequests()
            return frame
        }
        paintGPU = { try host.renderGPUFrame(at: $0, allowCycle: $1) }
        cycleInfo = {
            // An animated icon can allocate new atlas space on each tick.
            // Keep it on the path that also transfers the resulting texels.
            guard let paint = host.recordedCyclePaint, paint.iconSlots.isEmpty else { return (nil, false, false) }
            let simple = !paint.slots.isEmpty && paint.slots.allSatisfy { $0.patch == nil }
                && paint.rotations.isEmpty && paint.slides.isEmpty && paint.caretPulse == nil
                && host.runtime.dotPaint.slots.isEmpty
                && host.runtime.paintCommands?.opacity.isEmpty != false
                && host.runtime.paintCommands?.scrolls.isEmpty != false
            return (paint, host.sampledCycleFrame, simple)
        }
        currentField = { host.fieldMirror }
        pacing.trimCanvas = { [weak self] effect in self?.cpuCanvas?.trim(effect) ?? false }
        host.onFieldChange = { [weak self] field, activate in
            self?.fieldUpdate = FieldUpdate(field: field, activate: activate)
        }
    }

    private let currentField: () -> WebFieldMirror?

    func requestPaint() {
        presentation.touch.markFull()
        drawAfterInput = true
    }

    @discardableResult
    func noteOccluded(_ covered: Bool) -> Bool {
        guard setOccluded(covered) else { return false }
        requestPaint()
        return true
    }

    func nextDelay(at now: Double) -> Double {
        let delay = drawAfterInput ? 0 : paintDelay(now)
        return terminalFailure() ? delay : pacing.delay(delay, at: now)
    }

    /// Called by the page's timer before reserving a display callback.
    func pollVisible(at now: Double) -> Double {
        if terminalFailure() { return nextDelay(at: now) }
        prepareVisibleWake(now, paintDelay(now) <= 1e-4, drawAfterInput)
        return nextDelay(at: now)
    }

    /// A timer or app poll may have already requested the frame that
    /// will present this value. Its Live microtask must not poll again
    /// or bypass the frame cap while that frame waits for the display.
    func needsLiveWake() -> Bool {
        guard livePending() else { return false }
        presentation.touch.markFull()
        return !pacing.requested || pacing.quietOrigin == nil
    }

    func idleText(perform: Bool) -> Bool {
        guard !drawAfterInput, textIdleReady() else { return false }
        return perform ? textIdleTurn() : true
    }

    func send(_ json: Data, at now: Double) -> Bool {
        guard let event = try? JSONDecoder().decode(Event.self, from: json) else { return false }
        return send(event, at: now)
    }

    private func send(_ event: Event, at now: Double) -> Bool {
        guard !terminalFailure() else { return false }
        if InputTime.isWebDOMInput(event.kind) || event.kind.hasPrefix("touch_handle_") ||
            event.kind == "touchHold" || event.kind == "touchHoldConfirm" || event.kind == "accessibility" {
            if pacing.cap.noteInput(at: now) { pacing.requested = true }
        }
        var scrollOnly = false
        let handled = InputTime.withWebDOMInput(event.kind) { route(event, now, &scrollOnly) }
        if terminalFailure() {
            discardGPUCache()
            cpuCanvas?.registerTracker(nil)
            cpuCanvas = nil
            drawAfterInput = true
            return handled
        }
        // A rejected or normalised native edit must put the model back into the DOM, even when
        // the framework's mirror has the exact same value as before the event.
        if event.kind == "gestureStart" || event.kind == "gesture_start" { return handled }
        if event.kind == "edit" || event.kind == "selection" || event.kind == "insert"
            || event.kind == "secureReplace" || event.kind == "secure_replace" || event.kind == "autofill",
           fieldUpdate == nil {
            fieldUpdate = FieldUpdate(field: currentField(), activate: false)
        }
        let noAutoRedraw = event.kind == "gesture" || event.kind == "pageScroll" || event.kind == "pageScrollX" || event.kind == "wheel"
            || event.kind == "hover" || event.kind == "pointermove"
            || event.kind == "keyup" || event.kind == "mods" || event.kind == "init"
            || event.kind == "viewport" || event.kind == "visualViewport"
            || event.kind == "visibility" || event.kind == "a11yFlush" || event.kind == "a11y_flush"
            || event.kind == "clock_change" || event.kind == "browserURL" || event.kind == "network" || event.kind == "pageshow"
            || event.kind == "pagehide" || event.kind == "sync"
        if handled || !noAutoRedraw {
            if scrollOnly || (event.kind == "wheel" && (event.ctrl != true || event.alt == true)) {
                presentation.touch.markScroll()
            } else {
                presentation.touch.markFull()
            }
            drawAfterInput = true
        }
        return handled
    }

    private func currentTouchPose() -> WebTouchHandlesPose {
        if let slot = canvas?.focusedSlot, let child = slot.child {
            return child.session().currentTouchPose().translated(x: slot.content.x, y: slot.content.y)
        }
        return touchPose()
    }

    func takeTouchHandles() -> Data? {
        let current = currentTouchPose()
        guard current != sentTouchPose, let data = current.packet() else { return nil }
        sentTouchPose = current
        return data
    }

    func takeField() -> Data? {
        let active = canvas?.focused
        let changed = active != fieldSlot
        fieldSlot = active
        if let focused = canvas?.focusedClient {
            let child = focused.session()
            if changed && child.fieldUpdate == nil {
                child.fieldUpdate = FieldUpdate(field: child.currentField(), activate: false)
            }
            return child.takeField()
        }
        if changed && fieldUpdate == nil { fieldUpdate = FieldUpdate(field: currentField(), activate: false) }
        guard let update = fieldUpdate else { return nil }
        fieldUpdate = nil
        return try? JSONEncoder().encode(update)
    }

    func renderFrame(at now: Double, force: Bool = false) throws -> RenderFrame? {
        if drainFailedFrame(at: now) { return nil }
        guard pacing.admit(force: force, pending: drawAfterInput || paintDelay(now) <= 0, at: now) else { return nil }
        // Repaint every subtree for the first GPU frame. A cached CPU
        // bitmap has no corresponding texture in the browser's GPU pool.
        let allowCycle = !force && !drawAfterInput && cpuCanvas == nil
        cpuCanvas?.registerTracker(nil)
        cpuCanvas = nil
        drawAfterInput = false
        // The WebGL context can be restored between frames. Rebuild any subtree the old
        // texture cache had allowed the runtime to omit.
        if force {
            discardGPUCache()
            if presentation.enabled { resetGPU() }
        }
        let frame = try paintGPU(now, allowCycle)
        if presentation.enabled && presentation.skipped { return nil }
        if gpuTracker !== frame.residentTracker {
            discardGPUCache()
            gpuTracker = frame.residentTracker
            _ = gpuTracker?.acquire(for: self)
        }
        return frame
    }

    func cpuFrame(at now: Double, force: Bool, referenceSurfaces: Bool = false) throws -> WebCPUCanvas? {
        if drainFailedFrame(at: now) { return nil }
        guard pacing.admit(force: force, pending: drawAfterInput || paintDelay(now) <= 0, at: now) else { return nil }
        drawAfterInput = false
        if presentation.enabled && cpuCanvas == nil { resetGPU() }
        discardGPUCache()
        cpuCanvas = try paintCPU(now, cpuCanvas, force, referenceSurfaces)
        return cpuCanvas
    }

    func publishCachedLayers(_ entries: [UInt64: UInt64], afterTrim: Bool = false) {
        guard let gpuTracker else { return }
        let previous = afterTrim ? gpuTracker.count : 0
        gpuTracker.publish(entries, from: self)
        if afterTrim && gpuTracker.count < previous {
            invalidateResidentPaint()
            requestPaint()
        }
    }

    /// Device notifications can arrive more than once for one context, or
    /// during the CPU handover. Ignore stale ready/lost callbacks.
    func changeGPUDevice(restored: Bool) {
        guard awaitingDevice == restored else { return }
        awaitingDevice = !restored
        discardGPUCache()
        changeDevice(restored)
        requestPaint()
    }

    func resetRenderer() {
        if presentation.enabled { resetGPU() }
        discardGPUCache()
        cpuCanvas?.registerTracker(nil)
        cpuCanvas = nil
        requestPaint()
    }

    func discardGPUCache() {
        gpuTracker?.release(self)
        gpuTracker = nil
    }

    private func drainFailedFrame(at now: Double) -> Bool {
        guard terminalFailure() else { return false }
        drawAfterInput = false
        drainTerminal(now)
        return true
    }

    func frame(at now: Double) throws -> Frame? {
        if drainFailedFrame(at: now) { return nil }
        guard pacing.admit(force: false, pending: drawAfterInput || paintDelay(now) <= 0, at: now) else { return nil }
        drawAfterInput = false
        return try paint(now)
    }
}

extension WebBrowserSession {
    private static func routeInCanvas(_ incoming: Event, manager: InCanvasManager,
                                      clients: InCanvasBrowser, at now: Double) -> Bool? {
        var event = incoming
        let response: (InCanvasBrowser.Channel, UInt64?)?
        switch event.kind {
        case "menu": response = (.menu, event.token.flatMap(UInt64.init))
        case "shareReply": response = (.share, event.id.flatMap { UInt64($0.value) })
        case "clipboardReply": response = (.clipboard, event.key.flatMap(UInt64.init))
        case "clipboardWriteAck", "clipboardCopyAck":
            response = (.clipboard, (event.id?.value ?? event.key).flatMap(UInt64.init))
        case "fileDialog", "file_dialog": response = (.dialog, event.requestId ?? event.id.flatMap { UInt64($0.value) })
        default: response = nil
        }
        if let (channel, number) = response, let number, clients.isChildID(number) {
            guard let recipient = clients.recipient(channel, id: number),
                  let owner = clients.session(recipient.slot) else { return false }
            switch channel {
            case .menu: event.token = String(recipient.id)
            case .share: event.id = EventID(String(recipient.id))
            case .dialog: event.requestId = recipient.id
            case .clipboard:
                event.key = String(recipient.id)
                event.id = EventID(String(recipient.id))
            case .link: return false
            }
            return owner.send(event, at: now)
        }
        // Pin a phase sequence to the child which claimed the start. Moving
        // across another window must not hand it a partial gesture.
        if event.kind == "gestureStart" || event.kind == "gesture_start" {
            clients.gestureTarget = nil
            let point = event.x.flatMap { x in event.y.map { Vec2(x, $0) } } ?? manager.lastPointer
            guard let point, let hit = manager.hitTest(point) else { return nil }
            guard hit.region == .content, let slot = manager.slots[hit.id], let child = slot.child else {
                return false
            }
            let local = manager.local(point, slot: slot)
            event.x = local.x
            event.y = local.y
            let claimed = child.session().send(event, at: now)
            if claimed { clients.gestureTarget = hit.id }
            return claimed
        }
        if event.kind == "gesture", let id = clients.gestureTarget {
            if event.phase == "ended" || event.phase == "cancelled" || event.cancelled == true {
                clients.gestureTarget = nil
            }
            guard let slot = manager.slots[id], let child = slot.child else { return false }
            if let x = event.x, let y = event.y {
                let local = manager.local(Vec2(x, y), slot: slot)
                event.x = local.x
                event.y = local.y
            }
            return child.session().send(event, at: now)
        }
        guard manager.hasVisible || manager.hasActivePointer else { return nil }
        switch event.kind {
        case "leave":
            manager.pointerLeave()
            return nil
        case "pointercancel":
            if event.lostCapture == true, manager.captured == nil, manager.interaction.slot == nil { return nil }
            guard manager.hasActivePointer || !manager.touchTargets.isEmpty else { return nil }
            manager.cancelPointer()
            return true
        case "key", "keyup", "tab_enter", "mods", "ime", "focuslost", "fieldBlur", "field_blur", "canvasBlur", "canvas_blur",
             "edit", "preedit", "selection", "insert", "secureReplace", "secure_replace", "autofill", "sync",
             "clipboardCopy", "clipboardCut", "clipboardCommitCut", "clipboardCancelCut", "clipboardPaste",
             "clipboardPrepareImagePaste", "secondaryBrowser", "pointerMotion", "pointer_motion", "pointerLock", "pointer_lock",
             "touchHold", "touch_hold", "touchHoldConfirm", "touch_hold_confirm":
            guard let target = clients.focused else { return nil }
            return target.send(event, at: now)
        case "touch_handle_grab", "touch_handle_drag", "touch_handle_release":
            guard let slot = manager.focusedSlot, let child = slot.child else { return nil }
            if let x = event.x, let y = event.y {
                let local = manager.local(Vec2(x, y), slot: slot)
                event.x = local.x
                event.y = local.y
            }
            return child.session().send(event, at: now)
        case "file_drag_leave", "file_drag_over", "file_drop", "text_drag_over", "text_drop", "wheel":
            let wheel = event.kind == "wheel"
            let point = event.x.flatMap { x in event.y.map { Vec2(x, $0) } } ?? manager.lastPointer
            let hit = point.flatMap { manager.hitTest($0) }
            if !wheel {
                if let old = clients.drop, clients.dropTarget != hit?.id || event.kind == "file_drag_leave" {
                    var leave = event
                    leave.kind = "file_drag_leave"
                    _ = old.send(leave, at: now)
                    clients.dropTarget = nil
                    if event.kind == "file_drag_leave" { return true }
                }
                clients.dropTarget = hit?.region == .content ? hit?.id : nil
            }
            guard let hit, let slot = manager.slots[hit.id], let client = slot.child else { return nil }
            guard hit.region == .content else { return true }
            if let point {
                let local = manager.local(point, slot: slot)
                event.x = local.x
                event.y = local.y
            }
            return client.session().send(event, at: now)
        case "languages", "hour_cycle", "hourCycle", "textScale", "text_scale", "contrast", "preferences", "transparency", "gpuFallback",
             "browserURL", "network", "clock_change", "pagehide", "pageshow":
            clients.sessions { _ = $0.send(event, at: now) }
            return nil
        default: return nil
        }
    }
}

#if os(WASI)
/// Only the browser reactor enables a persistent session. The standard WASI command renders once.
@MainActor
enum RuneWebReactor {
    static var enabled = false
    static var page: WebIslandPage?
    static var currentCanvas: Int32 = 0
    static var activeCache = BrowserCanvasCache()
    static var caches: [Int32: BrowserCanvasCache] = [:]
    static var buffer: UnsafeMutableRawPointer?
    static var capacity = 0
    static var atlasPatches = false
    static var cyclePatches = false
    static var loopPatches = false
    static var supportsImagePages = false
    static var supportsGlyphPages = false

    static func report(_ error: any Error) -> Int {
        let reason = Data(String(describing: error).utf8)
        guard let bytes = reserve(reason.count) else { return -1 }
        reason.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: reason.count)
        return -reason.count - 1
    }

    static func reserve(_ count: Int) -> UnsafeMutableRawPointer? {
        guard count >= 0 else { return nil }
        if count > capacity {
            buffer?.deallocate()
            buffer = .allocate(byteCount: count, alignment: MemoryLayout<UInt32>.alignment)
            capacity = count
        }
        return buffer
    }
}

@MainActor @_cdecl("rune_web_enable")
func runeWebEnable() {
    WASIBrowserExecutor.shared.install()
    #if RUNE_BROWSER_TEXT
    installWebFontFetcher()
    #endif
    RuneWebReactor.enabled = true
}

/// Older browser hosts consume the original full-atlas RSG2 packet layout.
@MainActor @_cdecl("rune_web_enable_atlas_patches")
func runeWebEnableAtlasPatches() { RuneWebReactor.atlasPatches = true }

@MainActor @_cdecl("rune_web_enable_cycle_patches")
func runeWebEnableCyclePatches() { RuneWebReactor.cyclePatches = true }

@MainActor @_cdecl("rune_web_enable_loop_patches")
func runeWebEnableLoopPatches() { RuneWebReactor.loopPatches = true }

/// Negotiated after mounting, so old hosts continue to receive complete scenes.
/// The host must report success or failure for every nonempty GPU packet.
@MainActor @_cdecl("rune_web_enable_gpu_pose")
func runeWebEnableGPUPose() {
    guard RuneWebReactor.supportsGlyphPages, RuneWebReactor.supportsImagePages else { return }
    RuneWebReactor.session?.enableGPUPose()
}

@MainActor @_cdecl("rune_web_scene_result")
func runeWebSceneResult(_ success: Int32) -> Int32 {
    guard let session = RuneWebReactor.session, session.presentation.enabled else { return 0 }
    // Read before finishGPU retires the packet. The JS host skips external
    // surfaces on pose-only draws (bit 0) and idle/touch cursors (bit 1).
    let flags = success != 0 ? session.poseOnlyFlags() : 0
    session.finishGPU(success != 0)
    if success == 0 { session.resetRenderer() }
    return flags
}

/// Negotiates page-local glyph UVs and independently retained R8 textures in RSG3.
@MainActor @_cdecl("rune_web_enable_glyph_pages")
func runeWebEnableGlyphPages() {
    RuneWebReactor.supportsGlyphPages = true
    RuneWebReactor.supportsImagePages = true
    RuneWebReactor.atlasPatches = true
}

/// Enables the independent image textures in the RSG3 scene format.
@MainActor @_cdecl("rune_web_enable_image_pages")
func runeWebEnableImagePages() {
    RuneWebReactor.supportsImagePages = true
    RuneWebReactor.atlasPatches = true
}

/// A selected Hunspell dictionary finished fetching; previously unmarked fields recheck.
@MainActor @_cdecl("rune_web_spelling_changed")
func runeWebSpellingChanged() { RuneWebReactor.session?.spellingChanged() }

// Browser transfers the original rule URL followed by the checked file. A zero
// file size records a failed attempt so shaping cannot spin on a broken font.
@MainActor @_cdecl("rune_web_font_response")
func runeWebFontResponse(_ keySize: Int, _ fileSize: Int) -> Int32 {
    guard keySize > 0, keySize <= RuneWebReactor.capacity, fileSize >= 0,
          fileSize <= RuneWebReactor.capacity - keySize, let bytes = RuneWebReactor.buffer,
          let url = String(bytes: UnsafeRawBufferPointer(start: bytes, count: keySize), encoding: .utf8),
          OnDemandFonts.shared.status(of: url) == .loading else { return 0 }
    guard fileSize > 0 && fileSize <= MAX_WOFF2_DECOMPRESSED_BYTES else {
        OnDemandFonts.failLoad(url)
        return 0
    }
    let data = Data(bytes: bytes.advanced(by: keySize), count: fileSize)
    let changed = OnDemandFonts.completeLoad(url, data: data)
    if changed { RuneWebReactor.session?.requestPaint() }
    return changed ? 1 : 0
}

// A late URL installs a single face after presentation. Copy it before the
// registrar calls back into JS, which can grow memory or reuse the transfer area.
@MainActor @_cdecl("rune_web_late_font")
func runeWebLateFont(_ fileSize: Int) -> Int32 {
    guard fileSize > 0, fileSize <= MAX_WOFF2_DECOMPRESSED_BYTES,
          fileSize <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer else { return 0 }
    return arriveOne(Data(bytes: bytes, count: fileSize)).added ? 1 : 0
}

@MainActor @_cdecl("rune_web_fonts_changed")
func runeWebFontsChanged() {
    RuneWebReactor.session?.fontsChanged()
    RuneWebReactor.session?.requestPaint()
}

@MainActor @_cdecl("rune_web_page_effects")
func runeWebPageEffects() -> Int {
    guard let data = RuneWebReactor.session?.takePageEffects(),
          let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_config")
func runeWebConfig() -> Int {
    guard let config = RuneWebReactor.session?.config, let data = try? JSONEncoder().encode(config),
          let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

/// Returns a changed UTF-8 title length, including an empty title, or -1 when unchanged.
@MainActor @_cdecl("rune_web_window_title")
func runeWebWindowTitle() -> Int {
    guard let title = RuneWebReactor.session?.takeWindowTitle() else { return -1 }
    let data = Data(title.utf8)
    if !data.isEmpty {
        guard let bytes = RuneWebReactor.reserve(data.count) else { return -1 }
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    }
    return data.count
}

/// CSS height requested by the app, or -1 if the browser has no resize to apply.
@MainActor @_cdecl("rune_web_window_height")
func runeWebWindowHeight() -> Float { RuneWebReactor.session?.takeWindowHeight() ?? -1 }

/// Document height, rendered band offset and whether a Rune control owns keyboard navigation.
@MainActor @_cdecl("rune_web_page")
func runeWebPage() -> Int {
    guard let session = RuneWebReactor.session, session.config.webDocument || session.config.preserveHostFocus,
          let bytes = RuneWebReactor.reserve(12) else { return 0 }
    let metrics = session.pageMetrics()
    for i in 0..<3 { bytes.storeBytes(of: metrics[i], toByteOffset: i * 4, as: Float.self) }
    return 12
}

@MainActor @_cdecl("rune_web_full_window")
func runeWebFullWindow() -> Int32 { RuneWebReactor.session?.fullWindow == true ? 1 : 0 }

/// An app can quit from its GPU fallback callback to handle the failure itself.
@MainActor @_cdecl("rune_web_wants_close")
func runeWebWantsClose() -> Int32 { RuneWebReactor.session?.wantsIslandClose() == true ? 1 : 0 }

/// Switching back to the CPU requires repainting subtrees the lost GPU had cached.
@MainActor @_cdecl("rune_web_reset_renderer")
func runeWebResetRenderer() {
    RuneWebReactor.session?.resetRenderer()
}

@MainActor @_cdecl("rune_web_buffer")
func runeWebBuffer(_ length: Int) -> UnsafeMutableRawPointer? { RuneWebReactor.reserve(length) }

@MainActor @_cdecl("rune_web_gpu_startup")
func runeWebGpuStartup(_ event: Int32, _ capabilities: Int32, _ nowMs: Double) -> Double {
    RuneWebReactor.session?.gpuStartup(event, capabilities, nowMs) ?? -4
}

@MainActor @_cdecl("rune_web_shader_status")
func runeWebShaderStatus(_ low: UInt32, _ high: UInt32, _ rawStatus: UInt32) {
    guard let raw = UInt8(exactly: rawStatus), let status = ShaderStatus(rawValue: raw) else { return }
    RuneWebReactor.session?.reportShaderStatus(UInt64(low) | UInt64(high) << 32, status)
}

@MainActor @_cdecl("rune_web_gpu_lost")
func runeWebGpuLost() {
    RuneWebReactor.session?.changeGPUDevice(restored: false)
}

@MainActor @_cdecl("rune_web_gpu_ready")
func runeWebGpuReady(_ webGL: Int32, _ length: Int) {
    if length > 0, length <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer {
        RuneWebReactor.session?.installGPUAdapter(Data(bytes: bytes, count: length))
    }
    RuneWebReactor.session?.changeGPUDevice(restored: true)
    GpuEvents.recordReady(backend: webGL != 0 ? .gl : .webGpu)
}

@MainActor @_cdecl("rune_web_surface_health")
func runeWebSurfaceHealth(_ signal: Int32, _ length: Int) -> Int32 {
    guard let session = RuneWebReactor.session, let action = WebSurfaceSignal(rawValue: signal) else { return 0 }
    var reason = ""
    if action == .rejected, length > 0, length <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer {
        reason = String(decoding: UnsafeRawBufferPointer(start: bytes, count: length), as: UTF8.self)
    }
    return session.surfaceStatus(action, reason)
}

@MainActor @_cdecl("rune_web_gpu_limits")
func runeWebGpuLimits(_ length: Int) -> Int {
    guard length > 0, length <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer,
          let data = try? GpuLimits.webRequest(Data(bytes: bytes, count: length)),
          let output = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: output.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_event")
func runeWebEvent(_ length: Int, _ time: Double) -> Int32 {
    guard length > 0, length <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer,
          let session = RuneWebReactor.session else { return 0 }
    defer { bytes.initializeMemory(as: UInt8.self, repeating: 0, count: length) }
    return session.send(Data(bytes: bytes, count: length), at: time) ? 1 : 0
}

@MainActor @_cdecl("rune_web_touch_activation")
func runeWebTouchActivation() -> Int32 {
    RuneWebReactor.session?.touchActivates() == true ? 1 : 0
}

@MainActor @_cdecl("rune_web_field")
func runeWebField() -> Int {
    guard let data = RuneWebReactor.session?.takeField(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_click_through")
func runeWebClickThrough() -> Int {
    guard let data = RuneWebReactor.session?.takeClickThrough(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_autoscroll")
func runeWebAutoscroll() -> Int32 {
    RuneWebReactor.session?.autoscrollActive() == true ? 1 : 0
}

@MainActor @_cdecl("rune_web_cursor")
func runeWebCursor() -> Int {
    guard let data = RuneWebReactor.session?.takeCursor(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_touch_handles")
func runeWebTouchHandles() -> Int {
    guard let data = RuneWebReactor.session?.takeTouchHandles(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_popup")
func runeWebPopup() -> Int {
    guard let data = RuneWebReactor.session?.takePopup(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_secondary_claim")
func runeWebSecondaryClaim() -> Int {
    guard let data = RuneWebReactor.session?.secondaryClaim(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_clipboard")
func runeWebClipboard() -> Int {
    guard let data = RuneWebReactor.session?.takeClipboard(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

/// A JS Number carries the scoped clipboard token exactly, including
/// in-canvas child tokens. Raw pixels are borrowed only for this copy.
@MainActor @_cdecl("rune_web_clipboard_image")
func runeWebClipboardImage(_ number: Double, _ action: Int32) -> Int {
    guard let id = UInt64(exactly: number), let request = WebClipboardImage.Request(rawValue: action),
          let result = RuneWebReactor.session?.clipboardImage(id, request) else { return 0 }
    switch result {
    case .current: return 1
    case .raw(let pixels):
        let rgba = pixels.bytes
        let count = 12 + rgba.count
        guard let ptr = RuneWebReactor.reserve(count) else { return 0 }
        let flags: UInt32
        switch pixels {
        case .straight: flags = 0
        case .premulMip0: flags = 1
        }
        ptr.storeBytes(of: pixels.width.littleEndian, as: UInt32.self)
        ptr.storeBytes(of: pixels.height.littleEndian, toByteOffset: 4, as: UInt32.self)
        ptr.storeBytes(of: flags.littleEndian, toByteOffset: 8, as: UInt32.self)
        rgba.withUnsafeBytes { bytes in
            if let source = bytes.baseAddress { ptr.advanced(by: 12).copyMemory(from: source, byteCount: rgba.count) }
        }
        return count
    case .png(let data):
        guard let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
        return data.count
    }
}

@MainActor @_cdecl("rune_web_scroll_x")
func runeWebScrollX() -> Int {
    guard let data = RuneWebReactor.session?.takeScrollX(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

/// Synchronizes visible display-only `El.webImage` draws to the browser DOM layer (`#2637`).
@MainActor @_cdecl("rune_web_web_images")
func runeWebWebImages() -> Int {
    guard let data = RuneWebReactor.session?.takeWebImages(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_native_views")
func runeWebNativeViews() -> Int {
    guard let data = RuneWebReactor.session?.takeNativeViews(),
          let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_share")
func runeWebShare() -> Int {
    guard let data = RuneWebReactor.session?.takeShares(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_links")
func runeWebLinks() -> Int {
    guard let data = RuneWebReactor.session?.takeLinks(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_link_route")
func runeWebLinkRoute(_ length: Int) -> Int32 {
    guard length > 0, length <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer,
          let host = RuneWebReactor.session else { return 0 }
    let url = String(decoding: UnsafeRawBufferPointer(start: bytes, count: length), as: UTF8.self)
    bytes.initializeMemory(as: UInt8.self, repeating: 0, count: length)
    return host.routeLink(url) ? 1 : 0
}

@MainActor @_cdecl("rune_web_link_result")
func runeWebLinkResult(_ id: UInt64, _ status: Int32) {
    RuneWebReactor.session?.resolveLink(id, status)
}

/// Drains queued handle-based web file picker requests (`#2635`).
@MainActor @_cdecl("rune_web_file_dialog")
func runeWebFileDialog() -> Int {
    guard let data = RuneWebReactor.session?.takeFileDialogRequests(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

/// Positive attempt token, -1 to cancel the scheduled browser turn, or 0.
@MainActor @_cdecl("rune_web_touch_hold_confirm")
func runeWebTouchHoldConfirm() -> Double {
    RuneWebReactor.session?.takeTouchHoldConfirmation() ?? 0
}

/// Returns `1` to request browser Pointer Lock, `-1` to exit Pointer Lock, or `0` for no change (`#2212`).
@MainActor @_cdecl("rune_web_fullscreen")
func runeWebFullScreen() -> Int32 {
    RuneWebReactor.session?.takeFullScreenCommand() ?? 0
}

@MainActor @_cdecl("rune_web_pointer_lock")
func runeWebPointerLock() -> Int32 {
    RuneWebReactor.session?.takePointerLockCommand() ?? 0
}

/// Incremental CPU-first windows pull the rectangles and then copy each in bounded strips.
/// Older hosts can continue to request a complete reference frame via rune_web_frame.
@MainActor @_cdecl("rune_web_cpu_frame")
func runeWebCPUFrame(_ time: Double, _ flags: Int32) -> Int {
    WASIEventLoop.poll()
    guard let session = RuneWebReactor.session else { return -1 }
    do {
        guard let canvas = try session.cpuFrame(at: time, force: flags & 1 != 0, referenceSurfaces: flags & 2 != 0)
        else { return 0 }
        guard let output = RuneWebReactor.reserve(canvas.byteCount) else { return -1 }
        canvas.writeHeader(to: output)
        return canvas.byteCount
    } catch {
        return RuneWebReactor.report(error)
    }
}

@MainActor @_cdecl("rune_web_cpu_blit")
func runeWebCPUBlit() -> Int {
    RuneWebReactor.session?.cpuCanvas?.writeBlit(reserve: RuneWebReactor.reserve) ?? 0
}

@MainActor @_cdecl("rune_web_cpu_rect")
func runeWebCPURect(_ index: Int, _ row: Int, _ count: Int) -> Int {
    RuneWebReactor.session?.cpuCanvas?.copyRGBA(rect: index, row: row, count: count, reserve: RuneWebReactor.reserve) ?? 0
}

@MainActor @_cdecl("rune_web_frame")
func runeWebFrame(_ time: Double) -> Int {
    WASIEventLoop.poll()
    guard let session = RuneWebReactor.session else { return -1 }
    do {
        guard let frame = try session.frame(at: time) else { return 0 }
        let length = 8 + frame.rgba.count
        guard let bytes = RuneWebReactor.reserve(length) else { return -1 }
        bytes.storeBytes(of: UInt32(frame.width).littleEndian, as: UInt32.self)
        bytes.storeBytes(of: UInt32(frame.height).littleEndian, toByteOffset: 4, as: UInt32.self)
        frame.rgba.withUnsafeBytes { source in
            if let base = source.baseAddress { (bytes + 8).copyMemory(from: base, byteCount: source.count) }
        }
        return length
    } catch {
        return RuneWebReactor.report(error)
    }
}

/// Only an unconsumed Live value requests a frame on this canvas.
@MainActor @_cdecl("rune_web_live_pending")
func runeWebLivePending() -> Int32 {
    RuneWebReactor.session?.needsLiveWake() == true ? 1 : 0
}

/// Called by the per-canvas observer before its frame clock changes modes.
@MainActor @_cdecl("rune_web_occluded")
func runeWebOccluded(_ covered: Int32) -> Int32 {
    RuneWebReactor.session?.noteOccluded(covered != 0) == true ? 1 : 0
}

/// Hidden documents can suspend even an already armed requestAnimationFrame.
@MainActor @_cdecl("rune_web_poll_hidden")
func runeWebPollHidden(_ now: Double) -> Double {
    WASIEventLoop.poll()
    let delay = RuneWebReactor.session?.pollHidden(now) ?? .infinity
    return min(delay, WASIEventLoop.nextDelay())
}

/// Service a visible timer without painting an unchanged frame.
@MainActor @_cdecl("rune_web_poll_visible")
func runeWebPollVisible(_ now: Double) -> Double {
    WASIEventLoop.poll()
    let delay = RuneWebReactor.session?.pollVisible(at: now) ?? .infinity
    return min(delay, WASIEventLoop.nextDelay())
}

/// Seconds until another display frame is needed. Infinity lets the browser sleep until woken.
@MainActor @_cdecl("rune_web_next_wake")
func runeWebNextWake(_ now: Double) -> Double {
    min(WASIEventLoop.nextDelay(), RuneWebReactor.session?.nextDelay(at: now) ?? .infinity)
}

/// The DOM host queries after presentation and performs one pass at browser idle priority.
@MainActor @_cdecl("rune_web_idle_text")
func runeWebIdleText(_ perform: Int32) -> Int32 {
    RuneWebReactor.session?.idleText(perform: perform != 0) == true ? 1 : 0
}

/// Report the current outline pipeline state and query demand for a cold pipeline.
@MainActor @_cdecl("rune_web_outlines")
func runeWebOutlines(_ capability: Int32) -> Int32 {
    guard let session = RuneWebReactor.session, let mode = WebOutlineSupport.Pipeline(rawValue: capability) else {
        return 0
    }
    if session.outlines.pipeline != mode { session.requestPaint() }
    return session.outlines.configure(mode) ? 1 : 0
}

/// A nonzero force also reuploads the atlases after WebGL restores a lost context.
@MainActor @_cdecl("rune_web_scene")
func runeWebScene(_ time: Double, _ force: Int32) -> Int {
    WASIEventLoop.poll()
    guard let session = RuneWebReactor.session else { return -1 }
    do {
        guard var scene = try session.renderFrame(at: time, force: force != 0) else { return 0 }
        let pose = session.presentation.packet
        if let pose, !pose.arm {
            guard let buffer = RuneWebReactor.reserve(pose.byteCount) else { return -1 }
            pose.write(to: buffer)
            return pose.byteCount
        }
        if !RuneWebReactor.supportsGlyphPages && !scene.baseGlyphPages.isEmpty {
            scene = try scene.flattenedGlyphPages()
        }
        if !RuneWebReactor.supportsImagePages && !scene.imagePages.isEmpty {
            scene = try scene.packedForLegacyWebPacket()
        }
        let cycles = RuneWebReactor.cyclePatches && pose == nil
            ? session.cycles(extended: RuneWebReactor.loopPatches) : (paint: nil, sampled: false, simple: false)
        let base = cycles.paint.flatMap { WebLoopPacket.Base(scene: scene, serial: $0.serial) }
        let cache = RuneWebReactor.activeCache
        if cycles.sampled, force == 0, let paint = cycles.paint,
           let patch = WebLoopPacket(scene: scene, previous: cache.cycle, next: base,
                                    paint: paint, simple: cycles.simple, extended: RuneWebReactor.loopPatches) {
            guard let buffer = RuneWebReactor.reserve(patch.byteCount) else { return -1 }
            patch.write(scene: scene, paint: paint, to: buffer)
            cache.cycle = base
            return patch.byteCount
        }
        let transfer = RuneWebReactor.atlasHistory.prepare(scene, force: force != 0, patches: RuneWebReactor.atlasPatches)
        guard let packet = try WebScenePacket(scene: scene, glyphUpdate: transfer.glyph, imageUpdate: transfer.image,
                sequence: transfer.sequence, pageUpdates: transfer.images, glyphTransfers: transfer.glyphs,
                previousOutlines: force != 0 ? nil : RuneWebReactor.atlasHistory.outlines,
                surfaceCache: force != 0 ? .init() : RuneWebReactor.surfaceCache,
                prewarmShaders: session.takePrewarmShaders(force != 0)),
              let total = Int32(exactly: Int64(packet.byteCount) + Int64(pose?.byteCount ?? 0) + (base == nil ? 0 : 4)),
              let buffer = RuneWebReactor.reserve(Int(total)) else { return -1 }
        pose?.write(to: buffer)
        packet.write(to: buffer.advanced(by: pose?.byteCount ?? 0))
        RuneWebReactor.surfaceCache = packet.surfaces.next
        RuneWebReactor.atlasHistory.record(scene, transfer)
        cache.cycle = base
        if let base {
            WebCyclePacket.markFullPaint(buffer, byteCount: packet.byteCount, serial: base.serial,
                                         opacityOnly: cycles.simple)
        }
        return Int(total)
    } catch {
        return RuneWebReactor.report(error)
    }
}

/// Complete UI submissions requested for the last scene, including a compositor that hides the UI.
@MainActor @_cdecl("rune_web_ui_passes")
func runeWebUIPasses() -> Int { RuneWebReactor.session?.uiPasses() ?? 1 }

@MainActor @_cdecl("rune_web_restore_device_callbacks")
func runeWebRestoreDeviceCallbacks() -> Int32 {
    RuneWebReactor.session?.takeDeviceCallbackRestore() == true ? 1 : 0
}

/// Drain an explicit view-close, sustained-motion or visible-rest sweep.
@MainActor @_cdecl("rune_web_take_gpu_trim")
func runeWebTakeGPUTrim() -> Int32 {
    RuneWebReactor.session?.pacing.takeTrim().rawValue ?? 0
}

/// Publish layers after a draw or a sweep. A negative count is the bitwise
/// complement of the number of survivors, including -1 for an empty cache.
@MainActor @_cdecl("rune_web_cached_layers")
func runeWebCachedLayers(_ encodedCount: Int) {
    let count = encodedCount < 0 ? ~encodedCount : encodedCount
    guard let session = RuneWebReactor.session, count <= RuneWebReactor.capacity / 16 else { return }
    var entries: [UInt64: UInt64] = [:]
    if count > 0, let buffer = RuneWebReactor.buffer {
        let words = buffer.assumingMemoryBound(to: UInt32.self)
        for index in 0..<count {
            let i = index * 4
            let key = UInt64(words[i]) | (UInt64(words[i + 1]) << 32)
            entries[key] = UInt64(words[i + 2]) | (UInt64(words[i + 3]) << 32)
        }
    }
    session.publishCachedLayers(entries, afterTrim: encodedCount < 0)
}

@MainActor @_cdecl("rune_web_dispose")
func runeWebDispose() {
    guard RuneWebReactor.currentCanvas == 0 else {
        RuneWebReactor.page?.didFail(RuneWebReactor.currentCanvas, reason: "the browser closed this canvas")
        return
    }
    RuneMultiWindow.setOpenWake(nil)
    RuneWebReactor.session?.closeCanvas()
    RuneWebReactor.releasePage()
    WebExternalSurfaces.shared.reset()
    WebFileRegistry.shared.clear()
    WebFileTransport.shared.reset()
    BrowserImageCodec.reset()
    BrowserLottieLoader.reset()
    WebSystemClipboard.shared.mount(false)
    WASIBrowserExecutor.shared.uninstall()
    WASIEventLoop.reset()
    RuneWebReactor.enabled = false
    RuneWebReactor.atlasPatches = false
    RuneWebReactor.supportsImagePages = false
    RuneWebReactor.supportsGlyphPages = false
    RuneWebReactor.cyclePatches = false
    RuneWebReactor.loopPatches = false
    RuneWebReactor.buffer?.deallocate()
    RuneWebReactor.buffer = nil
    RuneWebReactor.capacity = 0
}
#endif
