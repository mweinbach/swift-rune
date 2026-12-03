import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef

#if os(WASI)
import WASILibc
#if RUNE_BROWSER_TEXT
import CRuneDesktopText
#endif
#endif

// MARK: - 1. Web Math (platform/web_math.rs)

/// Browser canvas sizing, surface reconfiguration, and wheel delta normalization (`rune::platform::web_math`).
public enum WebMath {
    /// CSS `WheelEvent.deltaMode` values.
    public enum WheelDeltaMode: UInt32, Sendable, Equatable {
        case pixel = 0
        case line = 1
        case page = 2
    }

    /// Computes the canvas's size in device pixels.
    ///
    /// Matches upstream `web_math::fix_canvas_size`: where `reported` disagrees with `css * scale`
    /// by more than `scale.ceil() + 1.0`, `css * scale` wins (unless `fitHeight` is true, in which
    /// case the app-measured height is preserved).
    public static func fixCanvasSize(
        css: (Float, Float),
        reported: (UInt32, UInt32),
        spec: (Float, Float),
        scale: Float,
        fitHeight: Bool
    ) -> (UInt32, UInt32) {
        let s = max(1e-3, scale)
        func want(_ v: Float) -> UInt32 {
            UInt32(max(1.0, (v * s).rounded()))
        }
        func fixed(_ got: UInt32, _ cssVal: Float) -> UInt32 {
            if cssVal > 0.0 && abs(Float(got) - Float(want(cssVal))) > ceil(s) + 1.0 {
                return want(cssVal)
            }
            return got
        }

        let (w, h) = css
        var size = reported
        if w > 0.0 {
            size.0 = fixed(size.0, w)
        }
        if !fitHeight && h > 0.0 {
            size.1 = fixed(size.1, h)
        }
        if size.0 == 0 {
            size.0 = w > 0.0 ? want(w) : want(spec.0)
        }
        if size.1 == 0 {
            size.1 = (!fitHeight && h > 0.0) ? want(h) : want(spec.1)
        }
        return size
    }

    /// Returns the next surface size and whether it needs reconfiguring.
    ///
    /// Matches upstream `web_math::should_reconfigure_surface`: a `document` page never shrinks its
    /// surface height alone (prevents mobile browser toolbar expand/collapse thrashing).
    public static func shouldReconfigureSurface(
        current: (UInt32, UInt32),
        next: (UInt32, UInt32),
        document: Bool
    ) -> ((UInt32, UInt32), Bool) {
        if next.0 == 0 || next.1 == 0 || next == current {
            return (current, false)
        }
        if document && next.0 == current.0 && next.1 < current.1 {
            return (current, false)
        }
        return (next, true)
    }

    /// Normalizes a DOM `WheelEvent` delta into logical CSS pixels.
    public static func normalizeWheelDelta(
        _ delta: Vec2,
        mode: WheelDeltaMode,
        lineHeightPx: Float = 20.0,
        pageHeightPx: Float = 800.0
    ) -> Vec2 {
        switch mode {
        case .pixel: return delta
        case .line: return Vec2(delta.x * lineHeightPx, delta.y * lineHeightPx)
        case .page: return Vec2(delta.x * pageHeightPx, delta.y * pageHeightPx)
        }
    }
}

// MARK: - 2. DOM KeyboardEvent Mapping (platform/web/input.rs)

/// Translates DOM `KeyboardEvent.code` / `KeyboardEvent.key` into `Rune.Key` / `MediaKey` / `keyBase`.
public enum WebKeyMap {
    static func physical(_ code: String) -> PhysicalKeyCode? {
        switch code {
        case "MetaLeft", "OSLeft": return .superLeft
        case "MetaRight", "OSRight": return .superRight
        default:
            guard let first = code.first else { return nil }
            return PhysicalKeyCode(rawValue: first.lowercased() + code.dropFirst())
        }
    }

    /// Translates DOM media `KeyboardEvent.key` strings into `MediaKey` (`#2093`).
    public static func translateMediaKey(_ key: String) -> MediaKey? {
        switch key {
        case "MediaPlayPause": return .playPause
        case "MediaPlay": return .play
        case "MediaPause": return .pause
        case "MediaTrackNext": return .next
        case "MediaTrackPrevious": return .previous
        case "MediaStop": return .stop
        case "MediaFastForward": return .fastForward
        case "MediaRewind": return .rewind
        default: return nil
        }
    }

    /// Derives `Tx.keyBase` from `KeyboardEvent.key` when unmodified or for shifted ASCII letters (`#1956`).
    public static func keyBase(key: String, mods: Mods) -> String? {
        guard !key.isEmpty, key.count == 1, let scalar = key.unicodeScalars.first, !scalar.properties.isDefaultIgnorableCodePoint, scalar.value >= 0x20 else {
            return nil
        }
        if !mods.ctrl && !mods.alt && !mods.cmd && !mods.logo {
            if !mods.shift {
                return key.lowercased()
            }
            if scalar.isASCII && Character(scalar).isLetter {
                return key.lowercased()
            }
        }
        return nil
    }

    public static func translate(code: String, key: String = "") -> Key? {
        switch code {
        case "Enter", "NumpadEnter": return .enter
        case "Tab": return .tab
        case "Escape": return .escape
        case "Backspace": return .backspace
        case "Delete": return .delete
        case "Space": return .space
        case "ArrowLeft": return .arrowLeft
        case "ArrowRight": return .arrowRight
        case "ArrowUp": return .arrowUp
        case "ArrowDown": return .arrowDown
        case "Home": return .home
        case "End": return .end
        case "PageUp": return .pageUp
        case "PageDown": return .pageDown
        case "Insert": return .insert
        case "ContextMenu": return .contextMenu
        case "PrintScreen": return .printScreen
        case "ScrollLock": return .scrollLock
        case "Pause": return .pause
        default:
            if code.hasPrefix("F"), let num = UInt8(code.dropFirst()), (1...24).contains(num) {
                return .f(num)
            }
            if key == " " {
                return .space
            }
            if key.count == 1 {
                return .text(key)
            }
            return Key.named(key)
        }
    }
}

// MARK: - 3. Web App Configuration & Host Driver (app/web.rs & platform/web/)

/// Browser/WASI mounting configuration (`rune::app::web`).
public struct WebAppConfig: Sendable, Equatable, Encodable {
    public var canvasId: String?
    public var fullViewport: Bool
    public var webDocument: Bool
    public var fitContentHeight: Bool
    public var transparent: Bool
    public var fontUrls: [String]
    public var lateFontUrls: [String]
    /// The DOM attribute the accessibility mirror writes `El.testId` values to (`320e59160`,
    /// `App.testIdAttribute`; already normalized, default `data-testid`).
    public var testIdAttribute: String = "data-testid"
    /// `App.webAutomation` (`efdfd97e1`): keeps mirrored controls actionable for Playwright.
    public var webAutomation: Bool = false

    public init(
        canvasId: String? = nil,
        fullViewport: Bool = false,
        webDocument: Bool = false,
        fitContentHeight: Bool = false,
        transparent: Bool = false,
        fontUrls: [String] = [],
        lateFontUrls: [String] = []
    ) {
        self.canvasId = canvasId
        self.fullViewport = fullViewport
        self.webDocument = webDocument
        self.fitContentHeight = fitContentHeight || webDocument
        self.transparent = transparent
        self.fontUrls = fontUrls
        self.lateFontUrls = lateFontUrls
    }
}

/// Paired sibling credential input in the same form/dialog scope (`runtime/web/runtime.rs::CredentialPeer`, `#2572`).
public struct WebCredentialPeer: Sendable, Equatable, Encodable {
    public let key: String
    public let secure: Bool
    public let autofill: String
    public let htmlType: String

    public init(key: String, secure: Bool, autofill: String, htmlType: String) {
        self.key = key
        self.secure = secure
        self.autofill = autofill
        self.htmlType = htmlType
    }
}

/// Browser text selection offsets are UTF-16 units relative to this slice. The base is
/// a UTF-8 byte offset in Rune's model. Secure fields never export model text.
public struct WebFieldMirror: Sendable, Equatable, Encodable {
    public let key: String
    public let text: String
    public let base: Int
    public let anchor: Int
    public let focus: Int
    public let secure: Bool
    public let label: String?
    public let singleLine: Bool
    public let inputMode: InputMode
    public let autofill: Autofill?
    public let peer: WebCredentialPeer?
    /// The one-pixel browser input must expose hard lines to a screen reader.
    public let wrap = "off"

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.label == rhs.label && lhs.base == rhs.base && lhs.anchor == rhs.anchor
            && lhs.focus == rhs.focus && lhs.secure == rhs.secure && lhs.singleLine == rhs.singleLine
            && lhs.inputMode == rhs.inputMode && lhs.autofill == rhs.autofill && lhs.peer == rhs.peer
            && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }

    internal init(
        key: String,
        edit: TextEdit,
        secure: Bool,
        label: String? = nil,
        singleLine: Bool? = nil,
        inputMode: InputMode = .text,
        autofill: Autofill? = nil,
        peer: WebCredentialPeer? = nil
    ) {
        self.key = key
        self.label = label
        self.secure = secure
        self.singleLine = singleLine ?? !edit.multiline
        self.inputMode = inputMode
        self.autofill = autofill
        self.peer = peer
        if secure {
            text = ""
            base = 0
            anchor = 0
            focus = 0
            return
        }
        let value = edit.text
        let utf8 = value.utf8
        let scalars = value.unicodeScalars
        let a = utf8.index(utf8.startIndex, offsetBy: min(edit.anchor, utf8.count))
        let f = utf8.index(utf8.startIndex, offsetBy: min(edit.cursor, utf8.count))

        // The selection itself and at most 512 units on either side are always available.
        var head = min(a, f)
        var tail = max(a, f)
        var units = 0
        while head > scalars.startIndex {
            let prev = scalars.index(before: head)
            units += scalars[prev].utf16.count
            if units > 512 { break }
            head = prev
        }
        units = 0
        while tail < scalars.endIndex {
            units += scalars[tail].utf16.count
            if units > 512 { break }
            scalars.formIndex(after: &tail)
        }
        // Grow cut lines by up to 2048 additional units to a newline or document edge.
        var cursor = head
        units = 0
        while cursor > scalars.startIndex {
            let prev = scalars.index(before: cursor)
            if scalars[prev] == "\n" { break }
            units += scalars[prev].utf16.count
            if units > 2048 { break }
            cursor = prev
        }
        if units <= 2048 { head = cursor }
        cursor = tail
        units = 0
        while cursor < scalars.endIndex, scalars[cursor] != "\n" {
            units += scalars[cursor].utf16.count
            if units > 2048 { break }
            scalars.formIndex(after: &cursor)
        }
        if units <= 2048 { tail = cursor }
        text = String(decoding: utf8[head..<tail], as: UTF8.self)
        base = utf8.distance(from: utf8.startIndex, to: head)
        anchor = value.utf16.distance(from: head, to: a)
        focus = value.utf16.distance(from: head, to: f)
    }

    /// Finds the paired credential sibling (username/email <-> password) in the same form/dialog scope (`#2572`).
    internal static func credentialPeer<State>(for focusedPath: String, in runtime: Runtime<State>) -> WebCredentialPeer? {
        guard let focusedIdx = runtime.nodeByPath[focusedPath] else { return nil }
        let nodes = runtime.flatNodes
        let focusedEl = nodes[focusedIdx].el
        guard let focusedLens = focusedEl.handlers.editLens else { return nil }
        let focusedAutofill = focusedEl._cold?.autofill
        if focusedAutofill == .off || focusedAutofill == .oneTimeCode { return nil }
        let focusedSecure = focusedEl.isSecure || focusedLens.get(runtime.state).isSecure
        let focusedInputMode = focusedEl._cold?.inputMode ?? .text

        func scope(of idx: Int) -> Int? {
            var p = nodes[idx].parentIndex
            while let cur = p {
                let role = nodes[cur].el.role
                let htmlRole = nodes[cur].el.runtimeExtras["htmlRole"] as? String
                if role == .dialog || role == .alertDialog || htmlRole == "form" || htmlRole == "dialog" || htmlRole == "alertdialog" {
                    return cur
                }
                p = nodes[cur].parentIndex
            }
            return nil
        }

        let targetScope = scope(of: focusedIdx)
        func isEligible(_ j: Int) -> El<State>? {
            guard j != focusedIdx else { return nil }
            let n = nodes[j]
            let el = n.el
            guard !n.effectiveInert, !el.a11yDisabled, !el.a11yReadOnly, el.hasEditAccess, el.handlers.editLens != nil else {
                return nil
            }
            guard scope(of: j) == targetScope else { return nil }
            let af = el._cold?.autofill
            if af == .off || af == .oneTimeCode { return nil }
            return el
        }

        if focusedSecure {
            var best: (prio: Int, idx: Int, peer: WebCredentialPeer)? = nil
            for j in nodes.indices {
                guard let el = isEligible(j), let lens = el.handlers.editLens else { continue }
                if el.isSecure || lens.get(runtime.state).isSecure { continue }
                let af = el._cold?.autofill
                let im = el._cold?.inputMode ?? .text
                let candidate: (Int, String, String)?
                switch (af, im) {
                case (.username?, .email): candidate = (0, "username", "email")
                case (.username?, _): candidate = (0, "username", "text")
                case (.email?, _): candidate = (1, "email", "email")
                case (nil, .email): candidate = (2, "username", "email")
                default: candidate = nil
                }
                guard let (prio, autofillStr, htmlType) = candidate else { continue }
                let prefer: Bool
                if let b = best {
                    prefer = prio < b.prio || (prio == b.prio && j < focusedIdx && (b.idx > focusedIdx || j > b.idx))
                } else {
                    prefer = true
                }
                if prefer {
                    best = (prio, j, WebCredentialPeer(key: nodes[j].path, secure: false, autofill: autofillStr, htmlType: htmlType))
                }
            }
            return best?.peer
        } else {
            let isLoginId = focusedAutofill == .username || focusedAutofill == .email || focusedInputMode == .email
            guard isLoginId else { return nil }
            var first: WebCredentialPeer? = nil
            for j in nodes.indices {
                guard let el = isEligible(j), let lens = el.handlers.editLens else { continue }
                guard el.isSecure || lens.get(runtime.state).isSecure else { continue }
                let peer = WebCredentialPeer(
                    key: nodes[j].path,
                    secure: true,
                    autofill: el._cold?.autofill?.htmlValue ?? "current-password",
                    htmlType: "password"
                )
                if j > focusedIdx { return peer }
                if first == nil { first = peer }
            }
            return first
        }
    }
}

/// Cross-platform WebAssembly/WASI event & frame driver (`rune::platform::web`).
@MainActor
public final class WebAppHost<State> {
    public let runtime: Runtime<State>
    private var appShared: AppShared<State>?
    private var gpuFrames = false
    private var cycleFrame: RenderFrame?
    private var cycleFrameSerial: UInt64 = 0
    private var cycleFrameCommit = 0
    private(set) var sampledCycleFrame = false
    var recordedCyclePaint: CyclePaint? { cycleFrame == nil ? nil : runtime.cyclePaint }
    private var compositorAllowsCyclePaint: Bool {
        compositor?.isAnimating != true && compositor?.drawsOwnContent != true
    }
    let compositor: AnyCompositor<State>?
    private let compositorDevice = DeviceKey.next()
    private var previousCompositorTime: Double?
    private(set) var uiPasses = 1
    private let followsSystemAppearance: Bool
    private let forceReducedMotion: Bool
    private var fieldMirrorStale = false
    /// Whether this host tracks compositor marks (`#1445`: enabled when a compositor is attached).
    public private(set) var trackMarks: Bool
    /// Receives field changes for the page's textarea or password input. An activating
    /// input event requests browser focus even if the mirrored value stayed the same.
    public var onFieldChange: ((WebFieldMirror?, _ activate: Bool) -> Void)?
    public private(set) var fieldMirror: WebFieldMirror?
    public let config: WebAppConfig
    public private(set) var surfaceSize: (UInt32, UInt32)
    public private(set) var devicePixelRatio: Float
    /// Latest browser visual viewport band `(top, bottom, layoutHeight)` in CSS pixels (`#2301`, `#2572`).
    public private(set) var visualViewport: (top: Float, bottom: Float, layoutHeight: Float)?
    /// Whether the browser tab is currently visible (`#1308`).
    public private(set) var isWindowVisible: Bool = true
    /// Configured GPU start policy (`CpuFirst` + embedding/document/terminal loss).
    public let webStart: WebStart
    public let gpuLossPolicy: GpuLossPolicy
    public let cpuFirst: CpuFirst
    public let mediaKeysEnabled: Bool
    public var onGpuFallback: ((GpuFallback) -> Void)?
    public var onFrameDrawn: ((Runtime<State>) -> Void)?
    /// `App.onFrameEncoded`'s reports: each frame the page draws, numbered from its step's start
    /// to its submission (`758bb9eb9`, `platform/web/frame.rs` `settle`).
    public let frameReports: FrameReports<State>
    /// The latest browser modifier and lock-key snapshot (`39ebfbf6f`, `bcd0aec10`).
    public internal(set) var keyModifierState = WebKeyModifierState()
    /// Receives modifier/lock state changes, for `Tx`-level key modifier state.
    public var onKeyModifierState: ((WebKeyModifierState) -> Void)?
    /// `App.devState`'s save/restore hooks (`2f975a394`); `nil` installs no reload save hook.
    public var devState: WebDevStateHooks<State>?
    /// The app title the dev-state key is scoped to, captured at startup.
    public internal(set) var devStateTitle: String = ""
    /// Canvas drop routing (`bf28c3b5a`); `nil` uses the runtime's file-drag API.
    public var dropRouting: (any WebDropRouting)?
    /// The effect/claim word the page reads after a drop event (`WebDrop.stateCode`).
    public internal(set) var dropState: Int32 = 0
    /// Screen Wake Lock state (`38695c064`).
    public internal(set) var keepAwake = WebKeepAwake()
    /// Drains a pending keep-awake request from the runtime each frame (`Tx.setKeepAwake`).
    public var keepAwakeSource: (() -> Bool?)?
    /// Print jobs the page has not drained yet (`26e7915b1`).
    public internal(set) var printJobs: [WebPrint.Job] = []
    public var popupMenuStyle: PopupMenuStyle?
    /// Explicit web GPU lifecycle state machines (`web_math`).
    public var drawMode: WebDrawMode
    public var gpuRecovery: WebGpuRecovery = .default
    public var terminalLatch: WebTerminal = .live
    public var handoverState: WebHandoverState = .default
    public var surfaceHealth: WebSurfaceHealth = .default
    public var gpuStartup: WebGpuStartup = .idle
    public var resizeRedraw: WebResizeRedraw = .idle
    public var machineSeq = Seq()
    /// Coalescing wake gate for `Wake::App` on web (`platform/web.rs::Browser::app_woken`, `#2968`).
    public let appWakeGate = WakeGate()
    /// Pending pointer lock command (`1` = request, `-1` = exit, `0` = none).
    internal var pendingPointerLockCommand: Int32 = 0
    private var lastPointerLockWanted = false

    public convenience init(
        spec: AppSpec<State>,
        config: WebAppConfig = WebAppConfig(),
        viewport: Vec2? = nil,
        devicePixelRatio: Float = 1.0,
        dark: Bool? = nil,
        forceReducedMotion: Bool = false
    ) {
        let vp = viewport ?? spec.size
        let dpr = max(0.5, devicePixelRatio)
        HeadlessRunner.registerFonts(spec.fonts)
        let waker = Waker()
        spec.setup?(waker)
        let runtime = Runtime<State>(
            state: spec.makeState(),
            viewport: vp,
            pixelScale: dpr,
            systemDark: dark ?? spec.dark ?? true,
            reducedMotion: forceReducedMotion,
            waker: waker,
            onKey: spec.onKey,
            view: spec.view
        )
        runtime.windowTitle = spec.title
        runtime.srgbBlend = spec.srgbBlend
        runtime.poll = spec.poll
        runtime.onAppFileDrop = spec.onFileDrop
        runtime.onFileDrop = spec.onFileDropPhase
        self.init(runtime: runtime, compositor: nil, config: config, requestedSize: spec.size,
                  followsSystemAppearance: dark == nil && spec.dark == nil, forceReducedMotion: forceReducedMotion)
    }

    public convenience init(app: App<State>, viewport: Vec2? = nil, devicePixelRatio: Float = 1.0,
                            dark: Bool? = nil, forceReducedMotion: Bool = false, sceneName: String? = nil) {
        HeadlessRunner.registerFonts(app.fontData)
        let runtime = app.makeRuntime(viewport: viewport, pixelScale: max(0.5, devicePixelRatio),
                                      systemDark: dark, reducedMotion: forceReducedMotion, sceneName: sceneName)
        var webConfig = app.webAppConfig
        if app.windowOptionsValue.transparent {
            webConfig.transparent = true
        }
        self.init(
            runtime: runtime,
            compositor: app.compositorValue,
            config: webConfig,
            requestedSize: app.size,
            followsSystemAppearance: dark == nil && app.dark == nil,
            forceReducedMotion: forceReducedMotion,
            cpuFirst: app.cpuFirstMode,
            gpuLossPolicy: app.gpuLossPolicyValue,
            mediaKeys: app.mediaKeysEnabled,
            onGpuFallback: app.onGpuFallbackHook,
            onFrameDrawn: app.onFrameInspectHook,
            onFrameEncoded: app.onFrameEncodedHook
        )
        appShared = app.sharedHandle.shared
        // App.devState (2f975a394): the same hooks the desktop dev-restart handoff uses.
        devState = app.devStateHooks
        // App.keepAwake / Tx.setKeepAwake (38695c064): seed the page wake lock, then drain
        // runtime requests each frame.
        setKeepAwake(app.keepAwakeValue)
        keepAwakeSource = { [runtime] in runtime.takeWindowKeepAwake() }
        // Tx.keyModifierState (39ebfbf6f, bcd0aec10): forward the DOM lock/AltGraph/Hyper snapshot.
        onKeyModifierState = { [runtime] s in runtime.setKeyModifierState(s.runtimeState) }
        // PrintJob.print() on web (26e7915b1) queues onto this page.
        installPrintSink()
    }

    private init(
        runtime: Runtime<State>,
        compositor: AnyCompositor<State>?,
        config: WebAppConfig,
        requestedSize: Vec2,
        followsSystemAppearance: Bool,
        forceReducedMotion: Bool,
        cpuFirst: CpuFirst = .default,
        gpuLossPolicy: GpuLossPolicy = .default,
        mediaKeys: Bool = false,
        onGpuFallback: ((GpuFallback) -> Void)? = nil,
        onFrameDrawn: ((Runtime<State>) -> Void)? = nil,
        onFrameEncoded: ((FrameEncoded) -> Void)? = nil
    ) {
        self.runtime = runtime
        self.frameReports = FrameReports<State>(onFrameEncoded: onFrameEncoded)
        self.devStateTitle = runtime.windowTitle ?? ""
        runtime.recordEvents = false
        if config.transparent {
            runtime.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        }
        self.compositor = compositor
        self.trackMarks = compositor != nil
        self.followsSystemAppearance = followsSystemAppearance
        self.forceReducedMotion = forceReducedMotion
        self.config = config
        self.cpuFirst = cpuFirst
        self.gpuLossPolicy = gpuLossPolicy
        self.mediaKeysEnabled = mediaKeys
        self.onGpuFallback = onGpuFallback
        self.onFrameDrawn = onFrameDrawn
        let embedded = config.canvasId != nil && !config.fullViewport
        let resolvedStart = WebStart.resolve(
            cpuFirst: cpuFirst,
            embedded: embedded,
            document: config.webDocument,
            gpuLossPolicy: gpuLossPolicy
        )
        self.webStart = resolvedStart
        self.drawMode = resolvedStart == .gpuFirst ? .gpu : .startCpu(resolvedStart)
        if resolvedStart != .gpuFirst {
            runtime.setRendererKind(.cpu)
        }
        if config.webDocument { runtime.pageMode() }
        else if config.fitContentHeight { runtime.fitHeight = true }
        let vp = runtime.viewport
        let dpr = runtime.pixelScale
        self.devicePixelRatio = dpr
        self.surfaceSize = WebMath.fixCanvasSize(
            css: (vp.x, vp.y),
            reported: (UInt32((vp.x * dpr).rounded()), UInt32((vp.y * dpr).rounded())),
            spec: (requestedSize.x, requestedSize.y),
            scale: dpr,
            fitHeight: config.fitContentHeight
        )
        // The capture presets as `tooling::runtime_for` applies them (#981); a browser has no machine settings to read here.
        self.runtime.applyCapturePresets()
    }

    /// Marks the field mirror stale so the next `syncField` always publishes even if the value matches (`#1504`).
    public func invalidateFieldMirror() {
        fieldMirrorStale = true
    }

    /// Emits `App.onGpuFallback` and updates `Runtime.rendererKind` when falling back to CPU (`#2564`).
    public func notifyGpuFallback(stage: GpuFallbackStage, reason: String) {
        runtime.setRendererKind(.cpu)
        onGpuFallback?(GpuFallback(stage: stage, reason: reason))
    }

    /// Updates visual viewport band `[top, bottom, layoutHeight]` (`#2301`, `#2572`).
    @discardableResult
    public func setVisualViewport(_ values: [Float]?) -> Bool {
        let next = WebMath.parseVisualViewport(values)
        let changed = next?.top != visualViewport?.top
            || next?.bottom != visualViewport?.bottom
            || next?.layoutHeight != visualViewport?.layoutHeight
        if changed {
            visualViewport = next
            let keyboardInset: Float
            if let next {
                keyboardInset = max(0, next.layoutHeight - next.bottom)
            } else {
                keyboardInset = 0
            }
            runtime.setKeyboardInset(keyboardInset)
        }
        return changed
    }

    /// Applies browser tab visibility changes (`#1308`, `platform_events::apply_visibility`).
    @discardableResult
    public func handleVisibility(visible: Bool, focused: Bool, at now: Double) -> WebVisibilityAction {
        if visible == isWindowVisible {
            if visible && focused && !runtime.windowFocused {
                runtime.windowFocus(true, at: now)
                return .redraw
            }
            return .noOp
        }
        isWindowVisible = visible
        if !visible {
            runtime.windowFocus(false, at: now)
            _ = runtime.keysLost(at: now)
            runtime.cancelPointer(at: now)
            _ = runtime.finishComposition(at: now)
            runtime.cancelPopups()
            return .hide
        }
        runtime.settleReveal()
        if focused {
            runtime.windowFocus(true, at: now)
        }
        runtime.waker.wake()
        return .show
    }

    /// Applies a coalesced browser startup `init` snapshot in one step (`#2507`, `platform_events::apply_init`).
    @discardableResult
    public func applyPlatformInit(
        _ snapshot: WebPlatformSnapshot,
        viewportChanged: Bool = false,
        at now: Double
    ) -> WebInitOutcome {
        var needsFrame = viewportChanged
        if let dark = snapshot.dark, followsSystemAppearance, runtime.systemDark != dark {
            runtime.systemDark = dark
            needsFrame = true
        }
        let targetMotion = forceReducedMotion || snapshot.reducedMotion
        if runtime.systemReducedMotion() != targetMotion {
            runtime.setSystemReducedMotion(targetMotion)
            needsFrame = true
        }
        if runtime.systemReducedTransparency() != snapshot.reducedTransparency {
            runtime.setSystemReducedTransparency(snapshot.reducedTransparency)
            needsFrame = true
        }
        let contrastColors = WebMath.parseSystemContrast(snapshot.forcedColors)
        let increased = snapshot.increasedContrast || contrastColors != nil
        if runtime.systemContrast() != contrastColors {
            runtime.setSystemContrast(contrastColors)
            needsFrame = true
        }
        if runtime.systemIncreasedContrast() != increased {
            runtime.setSystemIncreasedContrast(increased)
            needsFrame = true
        }
        let textScale = WebMath.parseTextScale(snapshot.textScale)
        if runtime.systemTextScale() != textScale {
            runtime.setSystemTextScale(textScale)
            needsFrame = true
        }
        if let languages = snapshot.languages, runtime.systemLanguages() != languages {
            runtime.setSystemLanguages(languages)
            needsFrame = true
        }
        if snapshot.hover != nil || snapshot.coarse != nil {
            let hover = snapshot.hover ?? true
            let coarse = snapshot.coarse ?? false
            if handlePrimaryPointer(hover: hover, coarse: coarse) {
                needsFrame = true
            }
        }
        if setVisualViewport(snapshot.visualViewport) {
            needsFrame = true
        }
        let prevFocused = runtime.windowFocused
        runtime.windowFocus(snapshot.focused, at: now)
        let focus = WebFocusChange(focused: snapshot.focused, changed: prevFocused != snapshot.focused)
        if focus.changed { needsFrame = true }

        let visAction = handleVisibility(visible: snapshot.visible, focused: snapshot.focused, at: now)
        switch visAction {
        case .hide:
            return WebInitOutcome(action: .commitHidden, focus: focus, clearPresented: true)
        case .show:
            return WebInitOutcome(action: .commitFrame, focus: focus, clearPresented: true)
        case .redraw:
            return WebInitOutcome(action: .commitFrame, focus: focus, clearPresented: false)
        case .noOp:
            return WebInitOutcome(action: needsFrame ? .commitFrame : .noOp, focus: focus, clearPresented: false)
        }
    }

    /// Synchronizes declarative `El.pointerLock` requests with browser Pointer Lock (`#2212`).
    internal func syncPointerLockState() {
        let wanted = runtime.flatNodes.contains { $0.el.handlers.pointerLockHandler != nil }
        if wanted != lastPointerLockWanted {
            lastPointerLockWanted = wanted
            pendingPointerLockCommand = wanted ? 1 : -1
        }
    }

    /// Updates pointer lock state when the browser fires `pointerlockchange` (`#2212`).
    @discardableResult
    public func handlePointerLock(locked: Bool, at now: Double) -> Bool {
        let prev = runtime.pointerLocked()
        runtime.setPointerLocked(locked)
        syncPointerLockState()
        return prev != locked
    }

    /// Dispatches relative pointer motion (`movementX`, `movementY`) while pointer lock is active (`#2212`).
    @discardableResult
    public func handlePointerMotion(dx: Float, dy: Float, at now: Double) -> Bool {
        guard runtime.pointerLocked(), dx != 0 || dy != 0 else { return false }
        var handled = false
        for node in runtime.flatNodes {
            guard let handler = node.el.handlers.pointerLockHandler else { continue }
            var tx = runtime.makeTx(at: now)
            handler(&runtime.state, Vec2(dx, dy), &tx)
            runtime.applyTx(tx, at: now)
            handled = true
        }
        if handled {
            runtime.dirtyCommit(at: now, why: CommitWhy.input)
        }
        return handled
    }

    @discardableResult
    public func resize(cssSize: (Float, Float), reportedPixels: (UInt32, UInt32), scale: Float) -> Bool {
        let nextScale = max(0.5, scale)
        let scaleChanged = devicePixelRatio != nextScale
        devicePixelRatio = nextScale
        let fixed = WebMath.fixCanvasSize(
            css: cssSize,
            reported: reportedPixels,
            spec: (runtime.viewport.x, runtime.viewport.y),
            scale: devicePixelRatio,
            fitHeight: config.fitContentHeight
        )
        let (nextSize, shouldReconfig) = WebMath.shouldReconfigureSurface(
            current: surfaceSize,
            next: fixed,
            document: config.webDocument
        )
        surfaceSize = nextSize
        // The GPU may retain a taller backing allocation across mobile toolbar movement.
        // Layout, hit testing and the band still use the canvas's measured CSS size.
        let layoutSize = config.webDocument ? fixed : nextSize
        let points = Vec2(Float(layoutSize.0) / devicePixelRatio, Float(layoutSize.1) / devicePixelRatio)
        let layoutChanged = runtime.viewport != points
        if shouldReconfig || scaleChanged || layoutChanged {
            _ = WebMath.stepResizeRedraw(&resizeRedraw, event: .resized)
            _ = surfaceHealth.step(seq: &machineSeq, event: .resized)
            if config.webDocument {
                runtime.setViewport(points, pixelScale: devicePixelRatio)
            } else {
                runtime.setWindowViewport(points, pixelScale: devicePixelRatio)
            }
        }
        return shouldReconfig || scaleChanged || layoutChanged
    }

    func syncField(activate: Bool) {
        let next = runtime.focusedPath.flatMap { path -> WebFieldMirror? in
            guard let el = runtime.focusedInputElement(at: path),
                  el.hasEditAccess, !el.a11yReadOnly, !el.a11yDisabled,
                  let lens = el.handlers.editLens else { return nil }
            let edit = lens.get(runtime.state)
            let peer = WebFieldMirror.credentialPeer(for: path, in: runtime)
            return WebFieldMirror(
                key: path,
                edit: edit,
                secure: el.isSecure || edit.isSecure,
                label: el.a11yLabel ?? el.placeholder,
                singleLine: !edit.multiline,
                inputMode: el._cold?.inputMode ?? .text,
                autofill: el._cold?.autofill,
                peer: peer
            )
        }
        if fieldMirrorStale || next != fieldMirror || (activate && next != nil) {
            fieldMirrorStale = false
            fieldMirror = next
            onFieldChange?(next, activate)
        }
    }

    public func renderScene(at now: Double) -> RefScene {
        cycleFrame = nil
        appWakeGate.clear()
        _ = WebMath.stepResizeRedraw(&resizeRedraw, event: .drawing)
        _ = MainQueueDispatcher.shared.drain()
        appShared?.applyStateUpdates(to: runtime, at: now)
        let scene = runtime.frame(at: now)
        syncField(activate: false)
        syncPointerLockState()
        return scene
    }

    private func compose(at now: Double, started: Double, width: Int, height: Int) throws {
        guard let compositor else { return }
        guard !compositor.features.contains(.requiresMetal) else { throw CompositorError.nativeCompositorInBrowser }
        let dt = Float(max(0, now - (previousCompositorTime ?? now)))
        previousCompositorTime = now
        var passes = 0
        let frame = CompositorFrame(deviceKey: compositorDevice, pixelSize: (width, height), dt: dt,
                                    updateMilliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000,
                                    srgbBlend: runtime.srgbBlend, runtime: runtime, drawUI: { passes += 1 })
        // The browser executes each requested UI pass and calls the JS drawEffect for its effect slots.
        frame.drawUIWithEffects = { _ in throw CompositorError.nativeCompositorInBrowser }
        defer { frame.endFrame() }
        compositor.render(frame: frame)
        if passes == 0 && !compositor.drawsOwnContent { frame.drawUI() }
        uiPasses = passes
    }

    func renderGPUFrame(at now: Double, allowCycle: Bool = false) throws -> RenderFrame {
        let reportStarted = RuneExecutionContext.hostUptime
        gpuFrames = true
        sampledCycleFrame = false
        appWakeGate.clear()
        _ = WebMath.stepResizeRedraw(&resizeRedraw, event: .drawing)
        let drained = MainQueueDispatcher.shared.drain()
        let sharedWork = appShared?.applyStateUpdates(to: runtime, at: now)
        if allowCycle, drained == 0, sharedWork?.isEmpty != false, compositorAllowsCyclePaint, cycleFrame != nil,
           runtime.paintCycleTick(frame: &cycleFrame!, serial: cycleFrameSerial, commit: cycleFrameCommit, at: now) {
            sampledCycleFrame = true
            if compositor != nil {
                try compose(at: now, started: ProcessInfo.processInfo.systemUptime,
                            width: cycleFrame!.width, height: cycleFrame!.height)
            }
            reportDrawn(started: reportStarted, updateEnded: reportStarted)
            onFrameDrawn?(runtime)
            return cycleFrame!
        }
        cycleFrame = nil
        let started = ProcessInfo.processInfo.systemUptime
        var frame = runtime.renderFrame(at: now)
        let updateEnded = RuneExecutionContext.hostUptime
        syncField(activate: false)
        syncPointerLockState()
        try compose(at: now, started: started, width: frame.width, height: frame.height)
        if uiPasses == 0 {
            frame.instances = []
            frame.marks = []
            frame.surfaces = []
            frame.materials = []
            frame.elidedLayers = []
            frame.residentTracker = nil
        }
        try frame.validateForGL()
        if compositorAllowsCyclePaint, runtime.cyclePaint.interval != nil, runtime.restsExceptLoop(),
           !runtime.hasOtherPaintDeadline, !runtime.isTracing, runtime.rewindRecorder == nil,
           runtime.cyclePaint.slots.count == runtime.loopRuntime.tracks.count,
           frame.elidedLayers.isEmpty, frame.surfaces.isEmpty {
            cycleFrame = frame
            cycleFrameSerial = runtime.cyclePaint.serial
            cycleFrameCommit = runtime.viewCommitCount
        }
        reportDrawn(started: reportStarted, updateEnded: updateEnded)
        onFrameDrawn?(runtime)
        return frame
    }

    /// Reports a drawn frame to `App.onFrameEncoded` at its submission, before anything that runs
    /// because it drew (`758bb9eb9`): `started` is the step's start, `updateEnded` when the
    /// runtime finished its update (view, layout, paint list).
    func reportDrawn(started: Double, updateEnded: Double) {
        guard let at = frameReports.stamp() else {
            frameReports.drawn(at: nil, started: started, updateMs: 0)
            return
        }
        frameReports.drawn(at: at, started: started, updateMs: max(0, updateEnded - started) * 1000)
    }

    public func renderFrame(at now: Double) throws -> Frame {
        let reportStarted = RuneExecutionContext.hostUptime
        gpuFrames = false
        let started = ProcessInfo.processInfo.systemUptime
        var scene = renderScene(at: now)
        let updateEnded = RuneExecutionContext.hostUptime
        try compose(at: now, started: started, width: scene.width, height: scene.height)
        let rendered: Frame
        if uiPasses == 0 {
            scene.primitives = []
            rendered = try RuneRef.render(scene)
        } else {
            let surfaces = try NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: runtime.srgbBlend)
            rendered = try RuneRef.render(scene, surfaces: surfaces)
        }
        reportDrawn(started: reportStarted, updateEnded: updateEnded)
        onFrameDrawn?(runtime)
        return rendered
    }

    /// A shortcut can mount a field and request focus in one transaction. Apply that frame
    /// while the browser still grants keyboard/IME activation for the originating event.
    private func finishActivation(at now: Double) {
        if gpuFrames { _ = runtime.renderFrame(at: now) }
        else { _ = runtime.frame(at: now) }
        syncField(activate: !runtime.popupIsOpen)
        syncPointerLockState()
    }

    public func handleKeyDown(code: String, key: String, mods: Mods = .none, at now: Double) -> Bool {
        handleKeyDown(code: code, key: key, mods: mods, fromField: false, at: now)
    }

    func handleKeyDown(code: String, key: String, mods: Mods, fromField: Bool, at now: Double) -> Bool {
        handleKey(code: code, key: key, mods: mods, fromField: fromField, pressed: true, repeated: false, at: now)
    }

    func handleKey(code: String, key: String, mods: Mods, fromField: Bool,
                   pressed: Bool, repeated: Bool, at now: Double) -> Bool {
        defer { if pressed { finishActivation(at: now) } }
        func dispatch() -> Bool {
            if WebKeyMap.translateMediaKey(key) != nil && !mediaKeysEnabled {
                return false
            }
            var mapped = WebKeyMap.translate(code: code, key: key)
            if mods.ctrl || mods.cmd, case .text(let value) = mapped, let letter = value.lowercased().first {
                mapped = .command(letter)
            }
            let fallback = mapped.map { KeyEvent(key: $0, mods: mods) }
            if !fromField, let physical = WebKeyMap.physical(code) {
                return runtime.physicalInput(.key(key: physical, mods: mods, pressed: pressed, repeat: repeated),
                                             fallbackKey: fallback, at: now)
            }
            guard let fallback else { return false }
            return pressed ? runtime.keyDown(fallback, isRepeat: repeated, at: now) : runtime.keyUp(fallback, at: now)
        }
        if fromField {
            // The page's own key event counts as typing; winit supplies arrival scopes for canvas keys.
            InputTime.noteDispatched()
            return dispatch()
        }
        return runtime.hostInput(pressed ? .keyPress : .keyRelease, dispatch)
    }

    func handlePointer(_ phase: TouchPhase, x: Float, y: Float, button: PointerButton,
                       pointerType: String, pointerID: UInt64 = 1, mods: Mods = .none, at now: Double) {
        let point = runtime.inputPoint(fromWindow: Vec2(x, y))
        if pointerType == "touch" {
            runtime.touch(id: pointerID, phase: phase, at: point, time: now, holdClock: now)
            if phase == .ended { finishActivation(at: now) }
            return
        }
        if phase == .cancelled {
            runtime.cancelPointer(at: now)
            return
        }
        guard !runtime.touching() else { return }
        runtime.hostInput(.pointer) {
            switch phase {
            case .started where button == .secondary: runtime.secondaryDown(at: point, at: now)
            case .ended where button == .secondary: runtime.secondaryUp(at: point, mods: mods, at: now)
            case .started: runtime.pressDown(at: point, button: button, mods: mods, at: now, mouse: true)
            case .moved: runtime.pointerMove(to: point, mods: mods, at: now)
            case .ended: runtime.pointerUp(at: point, button: button, mods: mods, at: now)
            case .cancelled: break
            }
        }
        if phase != .moved { finishActivation(at: now) }
    }

    public func handlePointerMove(x: Float, y: Float, at now: Double) {
        handlePointer(.moved, x: x, y: y, button: .primary,
                      pointerType: runtime.touching() ? "touch" : "mouse", at: now)
    }

    public func handlePointerDown(x: Float, y: Float, button: PointerButton = .primary, at now: Double) {
        handlePointer(.started, x: x, y: y, button: button,
                      pointerType: runtime.touchControls() && button == .primary ? "touch" : "mouse", at: now)
    }

    /// The event's DOM pointerType distinguishes the active device on hybrid mouse/touch systems.
    public func handlePointerDown(x: Float, y: Float, button: PointerButton = .primary, pointerType: String, at now: Double) {
        handlePointer(.started, x: x, y: y, button: button, pointerType: pointerType, at: now)
    }

    public func handlePointerUp(x: Float, y: Float, button: PointerButton = .primary, at now: Double) {
        handlePointer(.ended, x: x, y: y, button: button,
                      pointerType: runtime.touching() ? "touch" : "mouse", at: now)
    }

    func updatePreferences(dark: Bool, reducedMotion: Bool, increasedContrast: Bool, hover: Bool, coarse: Bool) {
        if followsSystemAppearance { runtime.systemDark = dark }
        runtime.setSystemReducedMotion(forceReducedMotion || reducedMotion)
        runtime.setSystemIncreasedContrast(increasedContrast)
        _ = handlePrimaryPointer(hover: hover, coarse: coarse)
    }

    /// Extended browser preference update covering reduced transparency, forced-colors, text scale, and languages.
    public func updatePlatformPreferences(
        dark: Bool? = nil,
        reducedMotion: Bool? = nil,
        reducedTransparency: Bool? = nil,
        increasedContrast: Bool? = nil,
        forcedColors: [[Double]]? = nil,
        textScale: Double? = nil,
        languages: [String]? = nil,
        hover: Bool? = nil,
        coarse: Bool? = nil
    ) {
        if let dark, followsSystemAppearance { runtime.systemDark = dark }
        if let reducedMotion { runtime.setSystemReducedMotion(forceReducedMotion || reducedMotion) }
        if let reducedTransparency { runtime.setSystemReducedTransparency(reducedTransparency) }
        let parsedColors = WebMath.parseSystemContrast(forcedColors)
        if forcedColors != nil { runtime.setSystemContrast(parsedColors) }
        if let increasedContrast {
            runtime.setSystemIncreasedContrast(increasedContrast || parsedColors != nil)
        } else if parsedColors != nil {
            runtime.setSystemIncreasedContrast(true)
        }
        if let textScale { runtime.setSystemTextScale(WebMath.parseTextScale(textScale)) }
        if let languages { runtime.setSystemLanguages(languages) }
        if let hover, let coarse { _ = handlePrimaryPointer(hover: hover, coarse: coarse) }
    }

    @discardableResult
    public func handlePrimaryPointer(hover: Bool, coarse: Bool) -> Bool {
        runtime.setWebPointerCapability(hover: hover, coarse: coarse)
    }
}

/// Errors returned when an `App` configuration uses desktop-only features unsupported on web
/// (`platform/web/app.rs::PendingApp::check`, `#2970`).
public struct WebAppValidationError: Error, Equatable, Sendable, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Validates desktop-only app options rejected by the browser host (`PendingApp::check`, `#2970`).
public enum WebAppValidation {
    public static func check(hasExtraWindows: Bool, unsupportedWindowMode: Bool) throws {
        if hasExtraWindows {
            throw WebAppValidationError("web supports one canvas; overlays and multiple windows are unsupported")
        }
        if unsupportedWindowMode {
            throw WebAppValidationError("web does not support windowless apps or native window hooks")
        }
    }

    public static func validate<State>(_ app: App<State>) throws {
        try check(
            hasExtraWindows: !app.overlayReceivers.isEmpty || !app.childWindows.isEmpty,
            unsupportedWindowMode: app.isWindowless || app.onWindowHook != nil || app.onWindowReleasedHook != nil
        )
    }
}

#if os(WASI)
/// WebAssembly/WASI application host called by `RuneApp.run(spec)`.
public enum WebApp {
    /// Fetches a TrueType or OpenType face once the first frame is presented. Relative URLs use the page URL.
    public static func fontUrlNow(_ url: String) {
        #if RUNE_BROWSER_TEXT
        rune_browser_font_url(url, 1)
        #endif
    }

    @MainActor
    public static func run<State>(_ spec: AppSpec<State>, parsed: ToolingArgs) throws {
        let vp = parsed.viewportOverride ?? spec.size
        let host = WebAppHost(
            spec: spec,
            viewport: vp,
            devicePixelRatio: 1.0,
            dark: parsed.darkOverride ?? spec.dark,
            forceReducedMotion: parsed.reducedMotion
        )
        try run(host)
    }

    @MainActor
    public static func run<State>(_ app: App<State>, parsed: ToolingArgs) throws {
        try WebAppValidation.validate(app)
        try run(WebAppHost(app: app, viewport: parsed.viewportOverride, dark: parsed.darkOverride,
                           forceReducedMotion: parsed.reducedMotion, sceneName: parsed.sceneName))
    }

    @MainActor
    private static func run<State>(_ host: WebAppHost<State>) throws {
        if RuneWebReactor.enabled {
            RuneWebReactor.session = WebBrowserSession(host)
            host.runtime.waker.setCallback(host.appWakeGate.makeCallback {
                WASIEventLoop.wakeApp()
                return true
            })
            #if RUNE_BROWSER_TEXT
            for url in host.config.fontUrls { rune_browser_font_url(url, 0) }
            for url in host.config.lateFontUrls { fontUrlNow(url) }
            #endif
        } else {
            _ = try host.renderFrame(at: 0.0)
        }
        ReadySignal.ready()
    }
}
#endif
