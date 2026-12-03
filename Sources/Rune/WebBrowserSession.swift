import Foundation
import RuneRef

/// The non-generic session retained by a mounted browser reactor.
@MainActor
final class WebBrowserSession {
    private struct Event: Decodable {
        var kind: String
        var id, token: String?
        var clipboard: WebClipboardContent?
        var key, code, pointerType, text, expected, error: String?
        var pointerId: Int32?
        var button: PointerButton?
        var base, anchor, focus: Int?
        var x, y, dx, dy, scale: Float?
        var insets, visual: [Float]?
        var repeated, replace: Bool?
        var focused, visible, locked, reduced, increased, ok, cancel, secure: Bool?
        var deltaMode: UInt32?
        var dark, reducedMotion, reducedTransparency, contrast, hover, coarse: Bool?
        var shift, ctrl, alt, cmd, field, altGraph, isMac, lostCapture: Bool?
        var capsLock, numLock, scrollLock, hyper: Bool?
        var allowed: String?
        var action: AccessibilityAction?
        var number, textScale, systemTextScale, timestampMs, timeStamp, perfNowMs: Double?
        var colors: [[Double]]?
        var languages: [String]?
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
    private var drawAfterInput = true
    private(set) var cpuCanvas: WebCPUCanvas?
    private let paintCPU: (Double, WebCPUCanvas?, Bool) throws -> WebCPUCanvas
    private var gpuTracker: ResidentLayerTracker?
    private let route: (Event, Double) -> Bool
    private let paintDelay: (Double) -> Double
    private let textIdleReady: () -> Bool
    private let textIdleTurn: () -> Bool
    let cancelPreparedText: () -> Void
    let waker: Waker
    let spellingChanged: () -> Void
    let fontsChanged: () -> Void
    private let paint: (Double) throws -> Frame
    private let paintGPU: (Double, Bool) throws -> RenderFrame
    let cycles: () -> (paint: CyclePaint?, sampled: Bool)
    let config: WebAppConfig
    let takeWindowTitle: () -> String?
    let takeWindowHeight: () -> Float?
    let pageMetrics: () -> SIMD3<Float>
    let fullWindow: Bool
    let uiPasses: () -> Int
    let takeCursor: () -> Data?
    let takePopup: () -> Data?
    let cancelPopups: () -> Void
    /// Answers pending frame/subtree captures on teardown (a06ef8f49, ed5a47449).
    let cancelCaptures: () -> Void
    let secondaryClaim: () -> Data?
    let takeClipboard: () -> Data?
    let deferredAccessibility: () -> Int
    let enableAccessibilityPatches: () -> Void
    let takeAccessibility: () -> Data?
    let takeScrollX: () -> Data?
    let takeWebImages: () -> Data?
    let takeFileDialogRequests: () -> Data?
    let takePointerLockCommand: () -> Int32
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

    init<State>(_ host: WebAppHost<State>) {
        waker = host.runtime.waker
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
        textIdleReady = {
            let runtime = host.runtime
            return runtime.textIdleOwed && !runtime.hasPendingCommit && !runtime.livePending &&
                MainQueueDispatcher.shared.pendingCount == 0
        }
        textIdleTurn = { host.runtime.textIdleTurn() }
        cancelPreparedText = { host.runtime.cancelPreparedText() }
        spellingChanged = { host.runtime.markNeedsCommit() }
        fontsChanged = {
            host.runtime.textSystem.invalidateWindowFontFaces()
            host.runtime.invalidateFontFamilyLayout(at: host.runtime.currentTime)
        }
        let popup = WebPopupSession(host, style: host.popupMenuStyle)
        takePopup = popup.take
        secondaryClaim = popup.secondaryClaim
        cancelPopups = { host.runtime.cancelPopups() }
        cancelCaptures = {
            host.runtime.cancelFrameCaptures(.windowClosed)
            host.runtime.cancelPendingSubtreeCaptures("window closed")
        }
        let clipboard = WebClipboardSession(host)
        takeClipboard = clipboard.takeRequests
        var cursor = WebCursorProjection()
        takeCursor = { cursor.update(host.runtime.currentCursor()) }
        let accessibility = WebAccessibilityProjection()
        deferredAccessibility = { accessibility.deferredPull(host.runtime) }
        enableAccessibilityPatches = accessibility.enablePatches
        takeAccessibility = { accessibility.update(host.runtime) }
        var webImagesSync = WebImagesSync()
        takeWebImages = { webImagesSync.takeJSONData(for: host.runtime.webImages()) }
        takeFileDialogRequests = { fileBridge.takeRequestsJSON() }
        devStateKey = { host.devStateKey(pathname: $0) }
        restoreDevState = { host.restoreDevState(encoded: $0) }
        saveDevState = { host.saveDevState() }
        dropState = { host.dropState }
        takeKeepAwake = { host.takeKeepAwakeCommand() }
        takePrintJobs = { host.takePrintJobsJSON() }
        takePointerLockCommand = {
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
        route = { event, now in
            let key = event.key ?? ""
            switch event.kind {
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
                    hover: event.hover,
                    coarse: event.coarse,
                    focused: event.focused ?? true,
                    visible: event.visible ?? true,
                    visualViewport: event.visual
                )
                let outcome = host.applyPlatformInit(snapshot, viewportChanged: viewportChanged, at: now)
                return outcome.action == .commitFrame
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
            case "languages":
                guard let languages = event.languages else { return false }
                let prev = host.runtime.systemLanguages()
                host.runtime.setSystemLanguages(languages)
                return prev != languages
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
                if host.setVisualViewport(event.visual) {
                    changed = true
                }
                return changed
            case "pointerLock", "pointer_lock":
                return host.handlePointerLock(locked: event.locked ?? false, at: now)
            case "pointerMotion", "pointer_motion":
                return host.handlePointerMotion(dx: event.dx ?? 0, dy: event.dy ?? 0, at: now)
            case "leave":
                guard !host.runtime.touching(), !host.runtime.pointerLocked() else { return false }
                host.runtime.pointerExit(at: now)
                return true
            case "menu":
                return popup.answer(event.id, token: event.token)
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
                guard let id = event.id ?? event.key else { return false }
                return clipboard.finishWrite(id, ok: event.ok == true, errorCode: event.error)
            case "fileDialog", "file_dialog":
                let reqID = event.requestId ?? event.id.flatMap(UInt64.init)
                guard let reqID else { return false }
                let response = WebFileDialogResponse(
                    id: reqID,
                    error: event.error,
                    cancel: event.cancel,
                    files: event.files
                )
                return fileBridge.handleResponse(response)
            case "accessibility":
                guard let action = event.action, let path = event.key else { return false }
                let value = event.number.map(AccessibilityActionValue.number) ?? event.text.map(AccessibilityActionValue.text)
                let handled = WebAccessibilityProjection.performLinkAction(path, action: action, in: host.runtime, at: now)
                    ?? host.runtime.accessibilityAction(path, action, value: value, at: now)
                if handled { host.syncField(activate: true) }
                return handled
            case "a11yCustom", "a11y_custom":
                guard let path = event.key, let actionID = event.id else { return false }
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
            case "mods":
                let mods = Mods(shift: event.shift == true, ctrl: event.ctrl == true,
                                alt: event.alt == true, cmd: event.cmd == true, logo: event.cmd == true)
                host.runtime.dispatchModifiers(mods, at: now)
                return false
            case "key", "keyup":
                host.syncKeyModifierState(WebKeyModifierState(
                    shift: event.shift == true, ctrl: event.ctrl == true, alt: event.alt == true, meta: event.cmd == true,
                    capsLock: event.capsLock == true, numLock: event.numLock == true, scrollLock: event.scrollLock == true,
                    altGraph: event.altGraph == true, hyper: event.hyper == true
                ))
                var mods = Mods(shift: event.shift == true, ctrl: event.ctrl == true,
                                alt: event.alt == true, cmd: event.cmd == true, logo: event.cmd == true)
                // On Windows European layouts AltGr sets both Ctrl and Alt; let those characters type (`#1226`).
                if event.altGraph == true {
                    mods.ctrl = false
                    mods.alt = false
                }
                host.runtime.dispatchModifiers(mods, at: now)
                #if os(WASI)
                // The portable editor uses Ctrl as its primary modifier. Browsers on macOS
                // report Command as Meta; map it to the same primary editor chord.
                if mods.logo && !mods.ctrl {
                    mods.ctrl = true
                    mods.logo = false
                }
                #endif
                return host.handleKey(code: event.code ?? "", key: key, mods: mods, fromField: event.field == true,
                                      pressed: event.kind == "key", repeated: event.repeated == true, at: now)
            case "focus":
                let focused = event.focused ?? false
                host.runtime.windowFocus(focused, at: now)
                if !focused {
                    host.resetKeyModifierState()
                    _ = host.runtime.keysLost(at: now)
                    host.runtime.cancelPointer(at: now)
                    _ = host.runtime.finishComposition(at: now)
                    host.runtime.cancelPopups()
                }
                return true
            case "focuslost":
                _ = host.runtime.physicalInput(.focusLost, at: now)
                host.runtime.cancelPointer(at: now)
                _ = host.runtime.finishComposition(at: now)
                host.runtime.cancelPopups()
                return true
            case "fieldBlur", "field_blur":
                return host.handleFieldBlur(key: key, at: now)
            case "file_drag_over", "file_drag_leave", "file_drop":
                guard let kind = WebDropEvent.Kind(rawValue: event.kind) else { return false }
                let mods = Mods(shift: event.shift == true, ctrl: event.ctrl == true,
                                alt: event.alt == true, cmd: event.cmd == true, logo: event.cmd == true)
                let point = event.x.flatMap { x in event.y.map { Vec2(x, $0) } }
                return host.handleFileDrop(WebDropEvent(
                    kind: kind, point: point, mods: mods,
                    allowed: WebDrop.parseEffectAllowed(event.allowed), files: event.files ?? []
                ), at: now)
            case "pointerdown", "pointerup", "pointermove", "pointercancel":
                let mods = Mods(shift: event.shift == true, ctrl: event.ctrl == true,
                                alt: event.alt == true, cmd: event.cmd == true, logo: event.cmd == true)
                if event.kind == "pointercancel" && (event.pointerType ?? "mouse") != "touch" {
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
                var button = event.button ?? .primary
                // On macOS browsers, Ctrl+left-click acts as a secondary click (`#1226`).
                if event.isMac == true && button == .primary && event.ctrl == true && event.cmd != true && (event.pointerType ?? "mouse") != "touch" {
                    button = .secondary
                }
                let eventTime: Double
                if (event.pointerType ?? "mouse") == "touch",
                   let ts = event.timestampMs ?? event.timeStamp, let perfNow = event.perfNowMs {
                    eventTime = WebMath.webTouchEventTime(rtNow: now, eventTimestampMs: ts, perfNowMs: perfNow)
                } else {
                    eventTime = now
                }
                host.handlePointer(phase, x: x, y: y, button: button,
                                   pointerType: event.pointerType ?? "mouse",
                                   pointerID: UInt64(bitPattern: Int64(event.pointerId ?? 1)),
                                   mods: mods, at: eventTime)
                return true
            case "preferences":
                guard let dark = event.dark, let motion = event.reducedMotion, let contrast = event.contrast,
                      let hover = event.hover, let coarse = event.coarse else { return false }
                host.updatePreferences(dark: dark, reducedMotion: motion, increasedContrast: contrast, hover: hover, coarse: coarse)
                if let rt = event.reducedTransparency { host.runtime.setSystemReducedTransparency(rt) }
                if let ts = event.textScale ?? event.systemTextScale { host.runtime.setSystemTextScale(WebMath.parseTextScale(ts)) }
                if let langs = event.languages { host.runtime.setSystemLanguages(langs) }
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
                if host.setVisualViewport(event.visual) {
                    insetsChanged = true
                }
                if host.config.webDocument, let view = event.dy {
                    return host.runtime.setPageBand(host.runtime.viewport.y, view: view) || resized || insetsChanged
                }
                return resized || insetsChanged
            case "wheel":
                guard let x = event.x, let y = event.y, let dx = event.dx, let dy = event.dy,
                      let mode = WebMath.WheelDeltaMode(rawValue: event.deltaMode ?? 0) else { return false }
                let mods = Mods(shift: event.shift == true, ctrl: event.ctrl == true, alt: event.alt == true,
                                cmd: event.cmd == true, logo: event.cmd == true)
                host.runtime.dispatchModifiers(mods, at: now)
                var delta = WebMath.normalizeWheelDelta(Vec2(dx, dy), mode: mode, pageHeightPx: host.runtime.windowViewport().y)
                // Non-macOS browsers that don't swap axes on Shift+wheel scroll horizontally without double-swapping on macOS (`#1226`).
                if event.shift == true && delta.x == 0 && event.isMac != true && mode != .pixel {
                    delta = Vec2(delta.y, 0)
                }
                // Native scrolling uses positive deltas towards the top of the content.
                if event.ctrl == true { return false } // Browser pinch-zoom.
                if (host.config.webDocument || host.config.fitContentHeight) && abs(delta.y) >= abs(delta.x) { return false }
                let zoom = max(0.1, host.runtime.zoom())
                let viewPos = host.runtime.inputPoint(fromWindow: Vec2(x, y))
                host.runtime.hostInput(.wheel) {
                    host.runtime.wheel(
                        WheelEvent(dx: -delta.x / zoom, dy: -delta.y / zoom, precise: mode == .pixel, notch: mode != .pixel, mods: mods),
                        at: viewPos, now: now
                    )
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
            case "edit", "selection":
                guard let base = event.base, let expected = event.expected,
                      let anchor = event.anchor, let focus = event.focus else { return false }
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
        paintDelay = { now in
            let rt = host.runtime
            if host.compositor?.isAnimating == true || MainQueueDispatcher.shared.pendingCount > 0 ||
                rt.hasPendingCommit || rt.isAnimating || rt.livePending { return 0 }
            let due = rt.wakeDeadline() ?? .infinity
            let delay = max(0, due - now)
            if delay <= CyclePaint.displayTolerance, host.recordedCyclePaint != nil,
               due == rt.activePaintedLoopWake, (rt.pollWakeDeadline() ?? .infinity) > due {
                return 0
            }
            return delay
        }
        paintCPU = { now, previous, force in
            let atlas = host.runtime.textSystem.glyphAtlas
            let canvas = previous ?? WebCPUCanvas(glyphAtlas: atlas, transparent: host.config.transparent)
            let start = atlas.outlineFillStats.elapsedNs
            let frame = try host.renderGPUFrame(at: now)
            try canvas.paint(
                frame,
                smoothing: host.runtime.fontSmoothing,
                compositor: host.compositor != nil,
                force: force,
                fillNs: atlas.outlineFillStats.elapsedNs &- start,
                allowDegraded: host.webStart != .gpuFirst
            )
            return canvas
        }
        paint = { try host.renderFrame(at: $0) }
        paintGPU = { try host.renderGPUFrame(at: $0, allowCycle: $1) }
        cycles = { (host.recordedCyclePaint, host.sampledCycleFrame) }
        currentField = { host.fieldMirror }
        host.onFieldChange = { [weak self] field, activate in
            self?.fieldUpdate = FieldUpdate(field: field, activate: activate)
        }
    }

    private let currentField: () -> WebFieldMirror?

    func requestPaint() { drawAfterInput = true }

    func nextDelay(at now: Double) -> Double { drawAfterInput ? 0 : paintDelay(now) }

    func idleText(perform: Bool) -> Bool {
        guard !drawAfterInput, textIdleReady() else { return false }
        return perform ? textIdleTurn() : true
    }

    func send(_ json: Data, at now: Double) -> Bool {
        guard let event = try? JSONDecoder().decode(Event.self, from: json) else { return false }
        let handled = route(event, now)
        // A rejected or normalised native edit must put the model back into the DOM, even when
        // the framework's mirror has the exact same value as before the event.
        if event.kind == "edit" || event.kind == "selection" || event.kind == "insert"
            || event.kind == "secureReplace" || event.kind == "secure_replace" || event.kind == "autofill",
           fieldUpdate == nil {
            fieldUpdate = FieldUpdate(field: currentField(), activate: false)
        }
        let noAutoRedraw = event.kind == "pageScroll" || event.kind == "pageScrollX" || event.kind == "wheel"
            || event.kind == "keyup" || event.kind == "mods" || event.kind == "init"
            || event.kind == "visibility" || event.kind == "a11yFlush" || event.kind == "a11y_flush"
            || event.kind == "sync"
        if handled || !noAutoRedraw {
            drawAfterInput = true
        }
        return handled
    }

    func takeField() -> Data? {
        guard let update = fieldUpdate else { return nil }
        fieldUpdate = nil
        return try? JSONEncoder().encode(update)
    }

    func renderFrame(at now: Double, force: Bool = false) throws -> RenderFrame? {
        guard force || drawAfterInput || paintDelay(now) <= 0 else { return nil }
        cpuCanvas = nil
        let allowCycle = !force && !drawAfterInput
        drawAfterInput = false
        // The WebGL context can be restored between frames. Rebuild any subtree the old
        // texture cache had allowed the runtime to omit.
        if force { discardGPUCache() }
        let frame = try paintGPU(now, allowCycle)
        if gpuTracker !== frame.residentTracker {
            discardGPUCache()
            gpuTracker = frame.residentTracker
            _ = gpuTracker?.acquire(for: self)
        }
        return frame
    }

    func cpuFrame(at now: Double, force: Bool) throws -> WebCPUCanvas? {
        guard force || drawAfterInput || paintDelay(now) <= 0 else { return nil }
        drawAfterInput = false
        discardGPUCache()
        cpuCanvas = try paintCPU(now, cpuCanvas, force)
        return cpuCanvas
    }

    func publishCachedLayers(_ entries: [UInt64: UInt64]) {
        gpuTracker?.publish(entries, from: self)
    }

    func resetRenderer() {
        discardGPUCache()
        cpuCanvas = nil
        requestPaint()
    }

    func discardGPUCache() {
        gpuTracker?.release(self)
        gpuTracker = nil
    }

    func frame(at now: Double) throws -> Frame? {
        guard drawAfterInput || paintDelay(now) <= 0 else { return nil }
        drawAfterInput = false
        return try paint(now)
    }
}

#if os(WASI)
/// Only the browser reactor enables a persistent session. The standard WASI command renders once.
@MainActor
enum RuneWebReactor {
    static var enabled = false
    static var session: WebBrowserSession?
    static var buffer: UnsafeMutableRawPointer?
    static var capacity = 0
    static var surfaceCache = WebSurfacePacket.Cache()
    static var atlasPatches = false
    static var atlasHistory = WebAtlasHistory()
    static var cyclePatches = false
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
    RuneWebReactor.enabled = true
}

/// Older browser hosts consume the original full-atlas RSG2 packet layout.
@MainActor @_cdecl("rune_web_enable_atlas_patches")
func runeWebEnableAtlasPatches() { RuneWebReactor.atlasPatches = true }

@MainActor @_cdecl("rune_web_enable_cycle_patches")
func runeWebEnableCyclePatches() { RuneWebReactor.cyclePatches = true }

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

@MainActor @_cdecl("rune_web_fonts_changed")
func runeWebFontsChanged() {
    RuneWebReactor.session?.fontsChanged()
    RuneWebReactor.session?.requestPaint()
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
    guard let session = RuneWebReactor.session, session.config.webDocument, let bytes = RuneWebReactor.reserve(12) else { return 0 }
    let metrics = session.pageMetrics()
    for i in 0..<3 { bytes.storeBytes(of: metrics[i], toByteOffset: i * 4, as: Float.self) }
    return 12
}

@MainActor @_cdecl("rune_web_full_window")
func runeWebFullWindow() -> Int32 { RuneWebReactor.session?.fullWindow == true ? 1 : 0 }

/// Switching back to the CPU requires repainting subtrees the lost GPU had cached.
@MainActor @_cdecl("rune_web_reset_renderer")
func runeWebResetRenderer() {
    RuneWebReactor.session?.resetRenderer()
}

@MainActor @_cdecl("rune_web_buffer")
func runeWebBuffer(_ length: Int) -> UnsafeMutableRawPointer? { RuneWebReactor.reserve(length) }

@MainActor @_cdecl("rune_web_event")
func runeWebEvent(_ length: Int, _ time: Double) -> Int32 {
    guard length > 0, length <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer,
          let session = RuneWebReactor.session else { return 0 }
    defer { bytes.initializeMemory(as: UInt8.self, repeating: 0, count: length) }
    return session.send(Data(bytes: bytes, count: length), at: time) ? 1 : 0
}

@MainActor @_cdecl("rune_web_field")
func runeWebField() -> Int {
    guard let data = RuneWebReactor.session?.takeField(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

@MainActor @_cdecl("rune_web_cursor")
func runeWebCursor() -> Int {
    guard let data = RuneWebReactor.session?.takeCursor(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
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

/// Drains queued handle-based web file picker requests (`#2635`).
@MainActor @_cdecl("rune_web_file_dialog")
func runeWebFileDialog() -> Int {
    guard let data = RuneWebReactor.session?.takeFileDialogRequests(), let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}

/// Returns `1` to request browser Pointer Lock, `-1` to exit Pointer Lock, or `0` for no change (`#2212`).
@MainActor @_cdecl("rune_web_pointer_lock")
func runeWebPointerLock() -> Int32 {
    RuneWebReactor.session?.takePointerLockCommand() ?? 0
}

/// Incremental CPU-first windows pull the rectangles and then copy each in bounded strips.
/// Older hosts can continue to request a complete reference frame via rune_web_frame.
@MainActor @_cdecl("rune_web_cpu_frame")
func runeWebCPUFrame(_ time: Double, _ force: Int32) -> Int {
    WASIEventLoop.poll()
    guard let session = RuneWebReactor.session else { return -1 }
    do {
        guard let canvas = try session.cpuFrame(at: time, force: force != 0) else { return 0 }
        guard let output = RuneWebReactor.reserve(canvas.byteCount) else { return -1 }
        canvas.writeHeader(to: output)
        return canvas.byteCount
    } catch {
        return RuneWebReactor.report(error)
    }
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

/// A nonzero force also reuploads the atlases after WebGL restores a lost context.
@MainActor @_cdecl("rune_web_scene")
func runeWebScene(_ time: Double, _ force: Int32) -> Int {
    WASIEventLoop.poll()
    guard let session = RuneWebReactor.session else { return -1 }
    do {
        guard var scene = try session.renderFrame(at: time, force: force != 0) else { return 0 }
        if !RuneWebReactor.supportsGlyphPages && !scene.baseGlyphPages.isEmpty {
            scene = try scene.flattenedGlyphPages()
        }
        if !RuneWebReactor.supportsImagePages && !scene.imagePages.isEmpty {
            scene = try scene.packedForLegacyWebPacket()
        }
        let cycles = RuneWebReactor.cyclePatches ? session.cycles() : (paint: nil, sampled: false)
        if cycles.sampled, let paint = cycles.paint {
            let length = WebCyclePacket.size(slotCount: paint.slots.count)
            guard let buffer = RuneWebReactor.reserve(length) else { return -1 }
            WebCyclePacket.write(scene: scene, paint: paint, to: buffer)
            return length
        }
        let transfer = RuneWebReactor.atlasHistory.prepare(scene, force: force != 0, patches: RuneWebReactor.atlasPatches)
        guard let packet = try WebScenePacket(scene: scene, glyphUpdate: transfer.glyph, imageUpdate: transfer.image,
                sequence: transfer.sequence, pageUpdates: transfer.images, glyphTransfers: transfer.glyphs,
                surfaceCache: force != 0 ? .init() : RuneWebReactor.surfaceCache),
              let buffer = RuneWebReactor.reserve(packet.byteCount + (cycles.paint == nil ? 0 : 4)) else { return -1 }
        packet.write(to: buffer)
        RuneWebReactor.surfaceCache = packet.surfaces.next
        RuneWebReactor.atlasHistory.record(scene, transfer)
        if let paint = cycles.paint {
            WebCyclePacket.markFullPaint(buffer, byteCount: packet.byteCount, serial: paint.serial)
            return packet.byteCount + 4
        }
        return packet.byteCount
    } catch {
        return RuneWebReactor.report(error)
    }
}

/// Complete UI submissions requested for the last scene, including a compositor that hides the UI.
@MainActor @_cdecl("rune_web_ui_passes")
func runeWebUIPasses() -> Int { RuneWebReactor.session?.uiPasses() ?? 1 }

/// Publish textures still owned by the active WebGL context after the draw succeeds.
@MainActor @_cdecl("rune_web_cached_layers")
func runeWebCachedLayers(_ count: Int) {
    guard let session = RuneWebReactor.session, count >= 0, count <= RuneWebReactor.capacity / 16 else { return }
    var entries: [UInt64: UInt64] = [:]
    if count > 0, let buffer = RuneWebReactor.buffer {
        let words = buffer.assumingMemoryBound(to: UInt32.self)
        for index in 0..<count {
            let i = index * 4
            let key = UInt64(words[i]) | (UInt64(words[i + 1]) << 32)
            entries[key] = UInt64(words[i + 2]) | (UInt64(words[i + 3]) << 32)
        }
    }
    session.publishCachedLayers(entries)
}

@MainActor @_cdecl("rune_web_dispose")
func runeWebDispose() {
    RuneWebReactor.session?.waker.setCallback {}
    RuneWebReactor.session?.cancelPopups()
    RuneWebReactor.session?.cancelCaptures()
    RuneWebReactor.session?.cancelPreparedText()
    RuneWebReactor.session?.discardGPUCache()
    BrowserImageCodec.reset()
    WebSystemClipboard.shared.mount(false)
    WASIBrowserExecutor.shared.uninstall()
    WASIEventLoop.reset()
    RuneWebReactor.session = nil
    RuneWebReactor.enabled = false
    RuneWebReactor.atlasPatches = false
    RuneWebReactor.atlasHistory = .init()
    RuneWebReactor.supportsImagePages = false
    RuneWebReactor.supportsGlyphPages = false
    RuneWebReactor.cyclePatches = false
    RuneWebReactor.surfaceCache = .init()
    RuneWebReactor.buffer?.deallocate()
    RuneWebReactor.buffer = nil
    RuneWebReactor.capacity = 0
}
#endif
