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

    /// DOM wheel deltas move the viewport. Rune deltas move the content in the opposite direction.
    /// Page steps use the extent of the routed axis, retaining the underlying vertical distance.
    static func browserWheel(dx: Float, dy: Float, mode: WheelDeltaMode, mods: Mods,
                             isMac: Bool, viewport: Vec2, time: Double, linePoints: Float = 40,
                             wheelDeltaX: Float? = nil, wheelDeltaY: Float? = nil,
                             scale: Float = 1) -> WheelEvent {
        let turn = !isMac && mods.shift && !mods.ctrl && dx == 0
        let delta: Vec2
        if mode == .page {
            delta = Vec2(-dx * viewport.x * 0.875, -dy * viewport.y * 0.875)
        } else {
            delta = normalizeWheelDelta(Vec2(-dx, -dy), mode: mode, lineHeightPx: linePoints)
        }
        let horizontal = mode == .page ? -dy * viewport.x * 0.875 : delta.y
        let discrete = mode == .pixel
            ? webPixelDeltaNotch(dx: dx, dy: dy, wheelDeltaX: wheelDeltaX, wheelDeltaY: wheelDeltaY,
                                 mods: mods, scale: scale, isMac: isMac)
            : nil
        let ticks = mode == .pixel ? discrete?.ticks : -dy
        let notch = mode == .pixel ? discrete != nil : (isMac && mode == .line) || (dx.rounded() == dx && dy.rounded() == dy)
        return WheelEvent(dx: turn ? horizontal : delta.x, dy: turn ? 0 : delta.y,
                          precise: mode == .pixel && !notch, notch: notch, mods: mods, time: time,
                          ticks: ticks, unroutedDy: turn && dy != 0 ? delta.y : nil,
                          page: mode == .page)
    }

}

// MARK: - 2. DOM KeyboardEvent Mapping (platform/web/input.rs)

/// Translates DOM `KeyboardEvent.code` / `KeyboardEvent.key` into `Rune.Key` / `MediaKey` / `keyBase`.
public enum WebKeyMap {
    static func physical(_ code: String) -> PhysicalKeyCode? {
        switch code {
        case "MetaLeft", "OSLeft": return .superLeft
        case "MetaRight", "OSRight": return .superRight
        default: return physicalKeyFromDom(code)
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

    /// Derives `Tx.keyBase` from a single unmodified scalar or a shifted letter.
    public static func keyBase(key: String, mods: Mods) -> String? {
        if key == " " { return key }
        guard !mods.alt, key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first,
              scalar.properties.generalCategory != .control,
              !mods.shift || scalar.properties.isAlphabetic else { return nil }
        let lower = key.lowercased()
        return lower.unicodeScalars.count == 1 ? lower : key
    }

    public static func translate(code: String, key: String = "") -> Key? {
        if let media = translateMediaKey(key) ?? translateMediaKey(code) { return .media(media) }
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
        case "BrowserBack": return .browserBack
        case "BrowserForward": return .browserForward
        case "CapsLock": return .capsLock
        case "NumLock": return .numLock
        default:
            if let num = DomKeyNames.functionKey(code) {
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
    public var clickThroughEmpty: Bool
    public var preserveHostFocus: Bool
    public var cpuFirst: CpuFirst = .default
    public var gpuLossPolicy: GpuLossPolicy = .default
    public var gpuPowerPreference: String?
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
        clickThroughEmpty: Bool = false,
        preserveHostFocus: Bool = false,
        fontUrls: [String] = [],
        lateFontUrls: [String] = []
    ) {
        self.canvasId = canvasId
        self.fullViewport = fullViewport
        self.webDocument = webDocument
        self.fitContentHeight = fitContentHeight || webDocument
        self.transparent = transparent
        self.clickThroughEmpty = clickThroughEmpty && !webDocument
        self.preserveHostFocus = preserveHostFocus && !webDocument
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
    public let enterKeyHint: EnterKeyHint?
    public let autofill: Autofill?
    public let peer: WebCredentialPeer?
    /// App-painted text uses an empty proxy. Its caret is in canvas logical coordinates.
    public let appIme: Bool
    public let caret: [Float]?
    public let appHandlesKeyboard: Bool
    /// The one-pixel browser input must expose hard lines to a screen reader.
    public let wrap = "off"

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.label == rhs.label && lhs.base == rhs.base && lhs.anchor == rhs.anchor
            && lhs.focus == rhs.focus && lhs.secure == rhs.secure && lhs.singleLine == rhs.singleLine
            && lhs.inputMode == rhs.inputMode && lhs.enterKeyHint == rhs.enterKeyHint
            && lhs.autofill == rhs.autofill && lhs.peer == rhs.peer
            && lhs.appHandlesKeyboard == rhs.appHandlesKeyboard && lhs.appIme == rhs.appIme && lhs.caret == rhs.caret
            && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }

    internal init(appCursor: [Float], appHandlesKeyboard: Bool = false) {
        self.appHandlesKeyboard = appHandlesKeyboard
        key = ""
        text = ""
        base = 0
        anchor = 0
        focus = 0
        secure = false
        label = nil
        singleLine = false
        inputMode = .text
        enterKeyHint = nil
        autofill = nil
        peer = nil
        appIme = true
        caret = appCursor
    }

    internal init(
        key: String,
        edit: TextEdit,
        secure: Bool,
        label: String? = nil,
        singleLine: Bool? = nil,
        inputMode: InputMode = .text,
        enterKeyHint: EnterKeyHint? = nil,
        autofill: Autofill? = nil,
        peer: WebCredentialPeer? = nil,
        caret: [Float]? = nil,
        appHandlesKeyboard: Bool = false
    ) {
        self.key = key
        self.label = label
        self.secure = secure
        self.singleLine = singleLine ?? !edit.multiline
        self.inputMode = inputMode
        self.enterKeyHint = enterKeyHint
        self.autofill = autofill
        self.peer = peer
        appIme = false
        self.caret = caret
        self.appHandlesKeyboard = appHandlesKeyboard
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
        guard runtime.isEditableTextField(at: focusedPath) else { return nil }
        let focusedAutofill = focusedEl._cold?.autofill
        if focusedAutofill == .off || focusedAutofill == .oneTimeCode { return nil }
        let focusedSecure = runtime.isInSecureTextQuerySubtree(focusedIdx)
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
            guard el.hasEditAccess, runtime.isEditableTextField(at: n.path) else {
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
                guard let el = isEligible(j), !runtime.isInSecureTextQuerySubtree(j) else { continue }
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
                guard let el = isEligible(j), runtime.isInSecureTextQuerySubtree(j) else { continue }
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
    internal var appShared: AppShared<State>?
    internal var webShortcuts: ShortcutGuard?
    var canvasIslands: [PendingWebIsland] = []
    var canvasHandle: WindowHandle?
    var isInlineIsland = false
    var wantsUnmount = false
    var inCanvas: InCanvasManager?
    var canvasReady: ((WindowHandle) -> Void)?
    var canvasParentOwned = false
    var browserCaptures = false
    let browserOutlines = WebOutlineSupport()
    var canvasChildReport: (Double, Double)?
    private var gpuFrames = false
    let presentation = WebPresentationRenderer()
    let browserPacing: WebFramePacing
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
    private var needsDeviceCallbackRestore = false

    func takeDeviceCallbackRestore() -> Bool {
        defer { needsDeviceCallbackRestore = false }
        return needsDeviceCallbackRestore
    }
    internal let followsSystemAppearance: Bool
    internal let forceReducedMotion: Bool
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
    private var viewportKeyboard = WebViewportKeyboard.unset
    private var largeViewportHeight: Float = 0
    public private(set) var visualViewport: (top: Float, bottom: Float, layoutHeight: Float)?
    /// Whether the browser tab is currently visible (`#1308`).
    public private(set) var isWindowVisible: Bool = true
    private(set) var touchActivates = false
    var touchSelection = WebTouchSelectionState()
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
    internal var sameTabRouter: ((String) -> Bool)?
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
    /// Live publications must neither run app callbacks nor force a duplicate
    /// paint when the publishing frame has already sampled the value.
    let liveWaker = Waker()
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
        if let strictKeys = spec.strictKeys { runtime.setStrictKeys(strictKeys) }
        runtime.seedWindowAppearance(spec.colorScheme)
        runtime.sharedWindowSettings = SharedWindowSettings(spec)
        runtime.onRest = spec.onRest
        runtime.onActiveTrim = spec.onActiveTrim
        runtime.windowTitle = spec.title
        runtime.registeredScenes = spec.sceneRegistry
        runtime.srgbBlend = spec.srgbBlend
        runtime.configureFamilyFeatures(spec.familyFeatureDefaults)
        runtime.setMaxNativeMaterials(spec.maxNativeMaterials)
        runtime.poll = spec.poll
        runtime.setOnClockChange(spec.onClockChange)
        runtime.motionNeedsCause = true
        runtime.turnHooks = spec.turnHooks
        runtime.onAppFileDrop = spec.onFileDrop
        runtime.onFileDrop = spec.onFileDropPhase
        runtime.runInitialSetup(spec.setupState, then: spec.setup, waker: waker)
        self.init(runtime: runtime, compositor: nil, config: config, requestedSize: spec.size,
                  followsSystemAppearance: dark == nil && spec.dark == nil, forceReducedMotion: forceReducedMotion,
                  gpuLossPolicy: spec.gpuLossPolicy)
    }

    public convenience init(app: App<State>, viewport: Vec2? = nil, devicePixelRatio: Float = 1.0,
                            dark: Bool? = nil, forceReducedMotion: Bool = false, sceneName: String? = nil,
                            devStatePayload: String? = nil) {
        #if DEBUG
        var app = app
        if app.devStateHooks != nil {
            var encoded = devStatePayload
            #if os(WASI) && RUNE_BROWSER_TEXT
            if encoded == nil, RuneWebReactor.enabled {
                encoded = WebDevState.takeStartupPayload(title: app.title, canvasId: app.webAppConfig.canvasId)
            }
            #endif
            if let encoded { app.initialDevSnapshot = WebDevState.decodePayload(encoded) }
        }
        #endif
        HeadlessRunner.registerFonts(app.fontData)
        #if os(WASI)
        for font in app.onDemandFonts { registerLazyFontWith(font) }
        #endif
        if let scheme = app.sharedHandle.shared.takeColorScheme() { setAppColorSchemeState(scheme) }
        let runtime = app.makeRuntime(viewport: viewport, pixelScale: max(0.5, devicePixelRatio),
                                      systemDark: dark, reducedMotion: forceReducedMotion, sceneName: sceneName)
        if let host = app.playgroundHost {
            runtime.playgroundHost = host
            // Match the browser's windowed attachment. Each canvas owns its live
            // gallery, even when multiple canvases share the same app definition.
            _ = try? PlaygroundAttach.attach(
                runtime: runtime, host: host, registry: app.sceneRegistry,
                makeState: app.playgroundStateFactory ?? app.makeState, appId: RuneAppIdentity.appId ?? app.title,
                windowed: true, queueLaunch: true
            )
        }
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
            reports: FrameReports(app: app)
        )
        configureIslandOwner(app.sharedHandle.shared, redrawKey: app.webRedrawKey)
        // App.devState (2f975a394): the same hooks the desktop dev-restart handoff uses.
        devState = app.devStateHooks
        devStateTitle = app.title
        sameTabRouter = app.sameTabRouterHook
        // App.keepAwake / Tx.setKeepAwake (38695c064): seed the page wake lock, then drain
        // runtime requests each frame.
        setKeepAwake(app.keepAwakeValue)
        keepAwakeSource = { [runtime] in runtime.takeWindowKeepAwake() }
        // Tx.keyModifierState (39ebfbf6f, bcd0aec10): forward the DOM lock/AltGraph/Hyper snapshot.
        onKeyModifierState = { [runtime] s in runtime.setKeyModifierState(s.runtimeState) }
        // PrintJob.print() on web (26e7915b1) queues onto this page.
        installPrintSink()
        configureInCanvas(app)
        drainStartupUpdates()
    }

    internal init(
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
        reports: FrameReports<State>? = nil
    ) {
        self.runtime = runtime
        runtime.cxSettings.keyboard.hostTracksDismissal = true
        browserPacing = WebFramePacing(settings: runtime.sharedWindowSettings)
        if runtime.webModelAccess == nil { runtime.webModelAccess = WebModelAccess() }
        runtime.setLiveWaker(liveWaker)
        #if os(WASI)
        liveWaker.setCallback { WASIEventLoop.wakeLive() }
        #else
        // Native embeds may install the same single wake callback as before.
        liveWaker.setCallback { [weak wake = runtime.waker] in wake?.wake() }
        #endif
        self.frameReports = reports ?? FrameReports<State>()
        self.devStateTitle = runtime.windowTitle ?? ""
        runtime.recordEvents = false
        if config.transparent {
            runtime.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        }
        self.compositor = compositor
        self.trackMarks = compositor != nil
        self.followsSystemAppearance = followsSystemAppearance
        self.forceReducedMotion = forceReducedMotion
        var config = config
        config.cpuFirst = cpuFirst
        config.gpuLossPolicy = gpuLossPolicy
        config.gpuPowerPreference = GpuPower.current().webValue
        self.config = config
        runtime.webPage.preserveHostFocus = config.preserveHostFocus && !config.webDocument
        runtime.webAutomation = config.webAutomation
        runtime.setTestIdAttribute(config.testIdAttribute)
        self.cpuFirst = cpuFirst
        self.gpuLossPolicy = gpuLossPolicy
        runtime.gpuLossPolicy = gpuLossPolicy
        self.mediaKeysEnabled = mediaKeys
        runtime.setMediaKeys(mediaKeys)
        self.onGpuFallback = onGpuFallback
        self.onFrameDrawn = onFrameDrawn
        let embedded = config.canvasId != nil && (!config.fullViewport || config.fitContentHeight)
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
        if gpuLossPolicy == .terminal {
            guard enterTerminalGpuLoss(reason, kind: stage == .`init` ? .initFailed : .deviceLost) else { return }
        } else {
            resetCanvasShaders()
            let wasPreview = drawMode == .cpu(.pendingGpu)
            switch stage {
            case .`init`: drawMode = .cpu(.initFailed)
            case .shader: drawMode = .cpu(.shaderFailed)
            case .handoverTimeout: drawMode = .cpu(.handoverTimedOut)
            case .deviceLost: drawMode = .cpu(.webGpuExhausted)
            }
            runtime.setRendererKind(.cpu)
            if wasPreview {
                // A quiet app still needs to replace the low-DPR preview.
                presentation.touch.markFull()
                browserPacing.requested = true
                runtime.waker.wake()
            }
        }
        onGpuFallback?(GpuFallback(stage: stage, reason: reason))
    }

    /// The page owns the device. Losing it invalidates every in-canvas
    /// child, even when that child's independent policy permits recovery.
    @discardableResult
    func enterTerminalGpuLoss(_ reason: String, kind: GpuFailureKind = .deviceLost) -> Bool {
        guard !terminalLatch.failed else { return false }
        _ = terminalLatch.step(.enter)
        _ = gpuRecovery.step(seq: &machineSeq, event: .cancel)
        _ = drawMode.step(.terminalLatch)
        let bounded = GpuLossLatchMachine.truncateReason(reason, kind: kind)
        appShared?.setWindowError(bounded)
        appShared?.gpuLossLatch?.recordFailure(kind: kind, message: bounded)
        canvasHandle?.setFailure(bounded)
        resetCanvasDevice()
        runtime.presentShutdown()
        runtime.discardPresentations()
        compositor?.releaseGpu()
        if let manager = inCanvas {
            manager.cancelPointer()
            for slot in manager.slots.values { slot.child?.releaseAfterDeviceLoss(bounded) }
        }
        runtime.cancelFrameCaptures(.deviceLost)
        runtime.cancelAllSubtreeCaptures(bounded)
        handleVisibility(visible: false, focused: false, at: runtime.currentTime)
        runtime.setLiveVisible(false)
        fieldMirror = nil
        onFieldChange?(nil, false)
        pendingPointerLockCommand = -1
        runtime.waker.wake()
        return true
    }

    /// No renderer remains, but AppHandle updates and quit are still live.
    /// The transition owes a single hidden poll to the app.
    func drainTerminalGpuWake(at now: Double) {
        guard terminalLatch.failed else { return }
        appWakeGate.clear()
        _ = MainQueueDispatcher.shared.drain()
        let requests = takeWebAppUpdates(at: now)
        if requests?.quit == true || requests?.relaunch == true || requests?.window == .close {
            runtime.quitRequested = true
            return
        }
        if terminalLatch == .pollOwed {
            _ = terminalLatch.step(.appWake)
            _ = runtime.pollHidden()
        }
    }

    /// Updates the visual band `[top, bottom, layoutHeight, optionalScale]` and largest CSS viewport (`100lvh`).
    @discardableResult
    public func setVisualViewport(_ values: [Float]?, largeHeight: Float = 0) -> Bool {
        let next = WebVisualViewport(values)?.band
        visualViewport = next
        let large = largeHeight.isFinite ? max(0, largeHeight) : 0
        let largeChanged = largeViewportHeight != large
        largeViewportHeight = large
        let sample = WebViewportSample(
            layout: runtime.cxSettings.zoomState.window, largeHeight: large, visual: next,
            embedded: embeddedViewport, hoverNone: runtime.hoverNone(), textFocused: runtime.webImeTarget != .none
        )
        let previous = viewportKeyboard
        let resolution = viewportKeyboard.step(sample)
        let follow = viewportKeyboard.followCaret(after: previous, sample: sample,
            inset: resolution.keyboardInset, previousInset: runtime.keyboardInset())
        let needsFrame = runtime.syncWebViewport(resolution)
        if follow { runtime.selectionState.pendingFollowCaret = true }
        if largeChanged { runtime.markNeedsCommit() }
        return needsFrame || largeChanged || follow
    }

    private var embeddedViewport: Bool {
        config.webDocument || (config.canvasId != nil && (!config.fullViewport || config.fitContentHeight))
    }

    var canvasRaf: WebRafState = .idle

    /// Page visibility and intersection are independent. A canvas outside
    /// the viewport still shares a live document with its visible siblings.
    func setCanvasOccluded(_ covered: Bool) -> Bool {
        let wasCovered = canvasRaf.isOccluded
        let redraw = WebMath.stepWebRaf(&canvasRaf, event: .occluded(covered)) == .needsRedraw
        if covered {
            if !wasCovered { browserPacing.initialCoveredPoll = true }
            enterCoveredCanvas(at: runtime.currentTime)
        } else if isWindowVisible {
            browserPacing.reveal()
        }
        return redraw
    }

    /// Drain the application, async completions and due timers even when
    /// the document has no display link. Continuous paint and unpresented
    /// frames stay pending until visibility returns.
    func pollCoveredCanvas(at now: Double) -> Double {
        if terminalLatch.failed {
            drainTerminalGpuWake(at: now)
            return .infinity
        }
        let appPending = appWakeGate.isPending
        let timerDue = runtime.pollWakeDeadline().map { $0 <= now } ?? false
        appWakeGate.clear()
        let drained = canvasParentOwned ? 0 : MainQueueDispatcher.shared.drain()
        let work = takeWebAppUpdates(at: now)
        if work?.quit == true || work?.relaunch == true || work?.window == .close {
            runtime.quitRequested = true
            return .infinity
        }
        let shared = runtime.syncSharedStateRevision()
        let woke = appPending || drained > 0 || shared || timerDue || work?.woken == true ||
            work?.orderedUpdates.isEmpty == false
        let changed = (browserPacing.initialCoveredPoll || woke) && runtime.coveredWake(at: now)
        browserPacing.initialCoveredPoll = false
        let children = inCanvas?.pollCoveredCanvases(at: now)
        browserPacing.coveredWork = woke || children?.work == true
        let trimmed = !canvasParentOwned &&
            browserPacing.coveredTrimDue(at: now, work: browserPacing.coveredWork) &&
            applyBrowserRest(.trimUnused, at: now)
        if shared || changed || trimmed || runtime.hasPendingCommit || runtime.livePending || inCanvas?.wantsRedraw == true {
            WebMath.stepWebRaf(&canvasRaf, event: .coveredDirty)
        }
        let pending = appWakeGate.isPending || (!canvasParentOwned && MainQueueDispatcher.shared.pendingCount > 0)
        let deadline = min(runtime.pollWakeDeadline() ?? .infinity, browserPacing.coveredTrimDeadline ?? .infinity)
        let action = WebMath.planCanvasWake(canvasRaf, hidden: !isWindowVisible, suspended: true,
                                            deadline: pending ? now : (deadline.isFinite ? deadline : nil),
                                            elapsed: now, polledAt: now)
        let childDelay = children?.delay ?? .infinity
        guard case let .waitUntil(target) = action else { return childDelay }
        return min(childDelay, max(0, target - now))
    }

    /// Applies browser tab visibility changes (`#1308`, `platform_events::apply_visibility`).
    @discardableResult
    public func handleVisibility(visible: Bool, focused: Bool, at now: Double) -> WebVisibilityAction {
        browserPacing.cap.setFocused(focused)
        if !visible {
            if isWindowVisible { browserPacing.initialCoveredPoll = true }
            enterCoveredCanvas(at: now)
        } else if !isWindowVisible {
            if !canvasRaf.isOccluded { browserPacing.reveal() }
            browserPacing.cap.resetTiming()
            browserPacing.cap.armUrgent()
        }
        if !visible || !focused { clearTouchHandles() }
        inCanvas?.setHostFocused(visible && focused)
        let focused = focused && inCanvas?.focused == nil
        if visible == isWindowVisible {
            if visible && focused && !runtime.windowFocused {
                frameReports.host?.reportFocus(true)
                runtime.windowFocus(true, at: now)
                return .redraw
            }
            return .noOp
        }
        isWindowVisible = visible
        runtime.setLiveVisible(visible, at: now)
        inCanvas?.setHostVisible(visible)
        if presentation.enabled {
            presentation.touch.markFull()
            presentation.lastPresented = nil
            if !visible { runtime.presentBridge?.clearPendingConfirmations() }
        }
        if !visible {
            frameReports.host?.reportFocus(false)
            frameReports.clearInput()
            runtime.cancelAfterPresented()
            runtime.windowFocus(false, at: now)
            _ = runtime.keysLost(at: now)
            runtime.cancelPointer(at: now)
            _ = runtime.finishComposition(at: now)
            runtime.cancelPopups()
            return .hide
        }
        runtime.settleReveal()
        if focused {
            frameReports.host?.reportFocus(true)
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
        if let languages = snapshot.languages, runtime.receivePlatformLanguages(languages) { needsFrame = true }
        if let cycle = snapshot.hourCycle, runtime.receiveWebHourCycle(cycle) { needsFrame = true }
        if snapshot.hover != nil || snapshot.coarse != nil {
            let hover = snapshot.hover ?? true
            let coarse = snapshot.coarse ?? false
            if handlePrimaryPointer(hover: hover, coarse: coarse) {
                needsFrame = true
            }
        }
        if setVisualViewport(snapshot.visualViewport, largeHeight: snapshot.largeViewportHeight) {
            needsFrame = true
        }
        let prevFocused = runtime.windowFocused
        inCanvas?.setHostFocused(snapshot.visible && snapshot.focused)
        let primary = snapshot.focused && inCanvas?.focused == nil
        runtime.windowFocus(primary, at: now)
        let focus = WebFocusChange(focused: primary, changed: prevFocused != primary)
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
            var tx = runtime.makeTx(at: now, source: node.index)
            handler(&runtime.turnState, Vec2(dx, dy), &tx)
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
        if viewportKeyboard.onSurfaceResize(points) { runtime.clearWebResizedViewport() }
        if viewportKeyboard.followCaretOnResize(from: runtime.cxSettings.zoomState.window.y, to: points.y,
            embedded: embeddedViewport, hoverNone: runtime.hoverNone(), textFocused: runtime.webImeTarget != .none) {
            runtime.selectionState.pendingFollowCaret = true
        }
        let layoutChanged = runtime.cxSettings.zoomState.window != points
        if shouldReconfig || scaleChanged || layoutChanged {
            _ = WebMath.stepResizeRedraw(&resizeRedraw, event: .resized)
            _ = surfaceHealth.step(seq: &machineSeq, event: .resized)
            if config.webDocument {
                runtime.setViewport(points, pixelScale: devicePixelRatio)
            } else {
                runtime.setWindowViewport(points, pixelScale: devicePixelRatio)
            }
        }
        inCanvas?.setCanvasSize(points, scale: devicePixelRatio)
        return shouldReconfig || scaleChanged || layoutChanged
    }

    func syncField(activate: Bool) {
        if runtime.takeKeyboardDismissRequest() {
            fieldMirrorStale = false
            fieldMirror = nil
            onFieldChange?(nil, false)
            return
        }
        // Wait for touchend's browser activation, except when dismissing an
        // existing keyboard. An intervening frame must not refocus its proxy.
        if runtime.cxSettings.keyboard.blurPending || (!activate && runtime.touching()) { return }
        let next: WebFieldMirror?
        switch runtime.webImeTarget {
        case .none:
            next = nil
        case .appCursor:
            next = runtime.imeCursorArea.map {
                WebFieldMirror(appCursor: $0, appHandlesKeyboard: runtime.keyboardInsetRead())
            }
        case .field:
            next = focusedFieldMirror()
        }
        if fieldMirrorStale || next != fieldMirror || (activate && next != nil) {
            fieldMirrorStale = false
            fieldMirror = next
            onFieldChange?(next, activate)
        }
    }

    private func focusedFieldMirror() -> WebFieldMirror? {
        runtime.enterWindowTurn()
        defer { runtime.leaveWindowTurn() }
        return runtime.focusedPath.flatMap { path -> WebFieldMirror? in
            guard let el = runtime.focusedInputElement(at: path),
                  let lens = el.handlers.activeEditLens(in: runtime.state) else { return nil }
            let edit = lens.get(runtime.state)
            let peer = WebFieldMirror.credentialPeer(for: path, in: runtime)
            return WebFieldMirror(
                key: path,
                edit: edit,
                secure: runtime.hasSecureFocus || el.isSecure || edit.isSecure,
                label: el.a11yLabel ?? el.placeholder,
                singleLine: !edit.multiline,
                inputMode: el._cold?.inputMode ?? .text,
                enterKeyHint: el._cold?.enterKeyHint,
                autofill: el._cold?.autofill,
                peer: peer,
                caret: runtime.focusedCaretRect().map { [$0.left, $0.top, $0.right - $0.left, $0.bottom - $0.top] },
                appHandlesKeyboard: runtime.keyboardInsetRead()
            )
        }
    }

    /// Drain desktop-only effects once per browser step. In-canvas windows consume
    /// their own geometry requests when the parent composites the child.
    func finishBrowserRequests() {
        finishBrowserColdTrim(framed: false)
        runtime.refuseUserPresence()
        _ = runtime.takeHaptics()
        _ = runtime.takeColorScheme()
        _ = runtime.takeWindowBackdrop()
        _ = runtime.takeWindowOpacityRequest()
        _ = runtime.takeWindowTransparentRequest()
        _ = runtime.takeDocumentEdited()
        _ = runtime.takeRepresentedFile()
        if !canvasParentOwned {
            _ = runtime.takeWindowSizeLimits()
            _ = runtime.takeWindowAspectRatio()
            if config.webDocument && runtime.hasPendingWindowFrame {
                _ = runtime.takeWindowFrameRequest()
            }
        }
    }

    public func renderScene(at now: Double) -> RefScene {
        if terminalLatch.failed {
            drainTerminalGpuWake(at: now)
            return RefScene(width: Int(surfaceSize.0), height: Int(surfaceSize.1),
                            srgbBlend: runtime.srgbBlend, clearColor: .zero)
        }
        if drainInCanvas(at: now), let frame = try? renderGPUFrame(at: now, stagingCPU: true) {
            return referenceCanvas(frame)
        }
        defer { finishBrowserRequests() }
        cycleFrame = nil
        appWakeGate.clear()
        _ = WebMath.stepResizeRedraw(&resizeRedraw, event: .drawing)
        _ = MainQueueDispatcher.shared.drain()
        _ = takeWebAppUpdates(at: now)
        let scene = browserCaptures ? runtime.referenceCaptureFrame(at: now) : runtime.frame(at: now)
        syncField(activate: false)
        syncPointerLockState()
        return scene
    }

    @discardableResult
    private func compose(at now: Double, started: Double, width: Int, height: Int,
                         paint: RenderFrame? = nil) throws -> RenderFrame? {
        guard let compositor else { return nil }
        guard !compositor.features.contains(.requiresMetal) else { throw CompositorError.nativeCompositorInBrowser }
        runtime.enterWindowTurn()
        defer { runtime.leaveWindowTurn() }
        let dt = Float(max(0, now - (previousCompositorTime ?? now)))
        previousCompositorTime = now
        var passes = 0
        let frame = CompositorFrame(deviceKey: compositorDevice, pixelSize: (width, height), dt: dt,
                                    updateMilliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000,
                                    srgbBlend: runtime.srgbBlend, runtime: runtime, drawUI: { passes += 1 })
        frame.renderFrame = paint
        var edited: RenderFrame?
        frame.publishPaintEdits = { edited = $0 }
        frame.restoreDeviceCallbacksHandler = { [weak self] in self?.needsDeviceCallbackRestore = true }
        // The browser executes each requested UI pass and calls the JS drawEffect for its effect slots.
        frame.drawUIWithEffects = { _ in throw CompositorError.nativeCompositorInBrowser }
        defer { frame.endFrame() }
        compositor.render(frame: frame)
        if passes == 0 && !compositor.drawsOwnContent { frame.drawUI() }
        uiPasses = passes
        return edited
    }

    func renderGPUFrame(at now: Double, allowCycle: Bool = false, stagingCPU: Bool = false) throws -> RenderFrame {
        guard !terminalLatch.failed else { throw CaptureError.deviceLost }
        defer { finishBrowserRequests() }
        browserPacing.frameStart = now
        let attempt = FrameRedraw(frameReports, runtime: runtime)
        defer { attempt?.end() }
        let reportStarted = RuneExecutionContext.hostUptime
        runtime.setRendererKind(stagingCPU ? .cpu : .gpu)
        gpuFrames = true
        sampledCycleFrame = false
        WebMath.stepWebRaf(&canvasRaf, event: .redrawDelivered)
        let tracked = presentation.enabled && !stagingCPU
        defer { browserPacing.quietOrigin = nil }
        let externallyWoken = appWakeGate.isPending
        if tracked {
            // An unacknowledged packet means the previous device did not
            // finish its draw. It cannot lend resources to this submission.
            if presentation.pendingReport != nil { finishCanvasDraw(success: false) }
            presentation.setViewport(SIMD2(surfaceSize.0, surfaceSize.1))
            presentation.skipped = false
        }
        appWakeGate.clear()
        _ = WebMath.stepResizeRedraw(&resizeRedraw, event: .drawing)
        let drained = canvasParentOwned ? 0 : MainQueueDispatcher.shared.drain()
        let sharedWork = takeWebAppUpdates(at: now)
        attempt?.latchInput()
        var touch = presentation.touch.take()
        switch runtime.retainedHostTouch.takeTouch() {
        case .untouched: break
        case .wheelOnly: touch.markWheel()
        case .other: touch.markFull()
        }
        let composingWindows = drainInCanvas(at: now)
        if composingWindows { runtime.residentCacheTracker.clear() }
        let outlineEligible = !stagingCPU && !composingWindows && !canvasParentOwned && !runtime.hasPendingSubtreeCaptures
        if browserOutlines.switching(outlineEligible) {
            runtime.invalidateFontFamilyLayout(at: now)
            runtime.clearRetainedPaint()
            runtime.residentCacheTracker.clear()
            cycleFrame = nil
            presentation.invalidate()
            touch.markFull()
        }
        let previousSupport = runtime.textSystem.outlineRendererSupport
        if outlineEligible {
            runtime.textSystem.outlineRendererSupport = browserOutlines.supports
        } else {
            runtime.textSystem.outlineRendererSupport = { _ in (false, false) }
        }
        defer { runtime.textSystem.outlineRendererSupport = previousSupport }
        // A hosted view can queue a Tab handoff after the app wake was
        // consumed. Run a full step to drain its inbox before reusing paint.
        touch.markFullIf(drained != 0 || sharedWork?.isEmpty == false || externallyWoken ||
                         runtime.nativeViewState?.inbox.isEmpty == false ||
                         composingWindows || runtime.hasPendingShaderPrewarm)
        // Retained pose submissions take priority. Swift's paintCycleTick
        // revalidates the retained stream and runs Runtime.loopStep before
        // the browser arms its incremental instance packet.
        let canPose = tracked && runtime.hasActiveRetainedLayers && cycleFrame != nil &&
            (try? runtime.canPoseOnlyFrame(allowTouchCoast: true)) != nil
        let pose = WebPoseGate(draw: stagingCPU ? .cpu(.cpuOnly) : .gpu, touch: touch,
            hasActiveRetained: runtime.hasActiveRetainedLayers, runtimeAllowsPose: canPose,
            checkingGPU: presentation.checkingGPU, compositorDrawsOwn: compositor?.drawsOwnContent == true,
            compositorAnimating: compositor?.isAnimating == true, srgbMatches: cycleFrame?.srgbBlend == runtime.srgbBlend,
            inCanvasDirty: composingWindows || runtime.hasPopup || runtime.hasPendingWindowFrame)
        if allowCycle, compositorAllowsCyclePaint, cycleFrame != nil,
           WebMath.decideWebFramePathWithLoop(pose, hasBusyRetained: runtime.hasBusyRetainedLayers,
               hasPendingNativeViewFocus: runtime.nativeViewState?.inbox.isEmpty == false) == .loopOnly,
           runtime.paintCycleTick(frame: &cycleFrame!, serial: cycleFrameSerial, commit: cycleFrameCommit,
                                  at: now, allowLateWallCycles: true) {
            // A chart splice can renumber slots. Publish a full packet
            // and a fresh culling baseline before the next sparse update.
            if let shapes = runtime.versionedShapeState, shapes.cycleShapeSpliced {
                runtime.cyclePaint.bumpPaint()
                cycleFrameSerial = runtime.cyclePaint.serial
                shapes.cycleSerial = cycleFrameSerial
                shapes.splicedRanges.removeAll(keepingCapacity: true)
                runtime.paintCommands?.serial = cycleFrameSerial
            } else {
                sampledCycleFrame = true
            }
            if compositor != nil, let edited = try compose(
                at: now, started: ProcessInfo.processInfo.systemUptime,
                width: cycleFrame!.width, height: cycleFrame!.height, paint: cycleFrame
            ) {
                // A loop packet cannot carry an edited image atlas.
                cycleFrame = edited
                sampledCycleFrame = false
            }
            attempt?.finish(runtime)
            if tracked {
                presentation.pendingReport = (reportStarted, reportStarted)
                presentation.candidate = nil
            } else {
                let submitted = reportDrawn(started: reportStarted, updateEnded: reportStarted)
                runtime.recordPresentedDamageWhole("whole")
                finishDrawnCanvas(submitted: submitted)
            }
            return cycleFrame!
        }
        cycleFrame = nil
        let started = ProcessInfo.processInfo.systemUptime
        let quiet = tracked && (allowCycle || browserPacing.quietOrigin != nil) &&
            touch.isUntouched && compositor == nil &&
            !presentation.checkingGPU && presentation.lastPresented != nil && !runtime.isAnimating &&
            !runtime.hasBusyRetainedLayers && !runtime.hasPendingFrameCaptures &&
            !runtime.hasPendingSubtreeCaptures && !runtime.hasPendingAfterPresented
        let holdShapes = quiet && runtime.canHoldPassiveShapes
        var frame = FrameStageEmitter.withStage(.runtime) {
            guard tracked else { return runtime.renderFrame(at: now, gpuSubtrees: browserCaptures) }
            return runtime.webRetainedFrame(presentation, at: now, touch: touch,
                own: compositor?.drawsOwnContent == true, moving: compositor?.isAnimating == true,
                inCanvasDirty: composingWindows || runtime.hasPopup || runtime.hasPendingWindowFrame) {
                    if holdShapes { return runtime.withPassiveShapeMode(.hold) { runtime.renderFrame(at: now, gpuSubtrees: browserCaptures) } }
                    return runtime.renderFrame(at: now, gpuSubtrees: browserCaptures)
                }
        }
        let childWork = drainInCanvas(at: now) || composingWindows
        if childWork {
            try inCanvas?.stepAll(at: now, srgbBlend: frame.srgbBlend, gpu: !stagingCPU,
                                  outlineGliding: runtime.outlineGliding())
        }
        let updateEnded = RuneExecutionContext.hostUptime
        syncField(activate: false)
        syncPointerLockState()
        if tracked {
            let eligible = !childWork && compositor == nil && !presentation.checkingGPU && runtime.retainedHostSubmission == nil &&
                WebMath.shouldRecordPresentedWithPose(drawn: true, moving: runtime.isAnimating, stale: runtime.isStale,
                    hasWindowFrame: runtime.hasPendingWindowFrame, poseOnly: presentation.gpuPose.staged != nil,
                    hasBusyRetained: runtime.hasBusyRetainedLayers)
            let identity = PresentedSurface(swap: presentation.swapGeneration, hasAlpha: config.transparent,
                                            alphaMode: config.transparent ? .premultiplied : .opaque)
            var candidate = eligible ? runtime.restingWindowFrame(frame, surface: identity) : nil
            if quiet, let candidate, candidate == presentation.lastPresented {
                candidate.restoreUnchangedUpload(since: presentation.lastPresented)
                presentation.skipped = true
                attempt?.unchanged(presentsAt: nil)
                return frame
            }
            if holdShapes && runtime.repaintDirtyVersionedShapes(), let promoted = runtime.versionedShapeFrame {
                frame = promoted
                if eligible { candidate = runtime.restingWindowFrame(frame, surface: identity) }
            }
            presentation.candidate = candidate
        }
        try FrameStageEmitter.withStage(.encode) {
            if let edited = try compose(at: now, started: started, width: frame.width, height: frame.height, paint: frame) {
                frame = edited
            }
        }
        if uiPasses == 0 {
            frame.instances = []
            frame.marks = []
            frame.surfaces = []
            frame.materials = []
            frame.elidedLayers = []
            frame.residentTracker = nil
        }
        if childWork {
            inCanvas?.append(to: &frame)
            frame.residentTracker = nil
            if uiPasses == 0 && inCanvas?.hasVisible == true { uiPasses = 1 }
        }
        if tracked { frame = presentation.prepare(frame) }
        try frame.validateForGL()
        if !childWork, presentation.packet == nil, compositorAllowsCyclePaint, runtime.canKeepCycleFrame(frame) {
            cycleFrame = frame
            cycleFrameSerial = runtime.cyclePaint.serial
            cycleFrameCommit = runtime.viewCommitCount
        }
        attempt?.finish(runtime)
        if tracked {
            presentation.pendingReport = (reportStarted, updateEnded)
        } else if canvasParentOwned || stagingCPU {
            // CPU painting may still reject this scene, e.g. a native video surface.
            // Transfer the report only when the staged pixels are actually ready.
            canvasChildReport = (reportStarted, updateEnded)
        } else {
            let submitted = reportDrawn(started: reportStarted, updateEnded: updateEnded)
            finishInCanvas()
            runtime.recordPresentedDamageWhole("whole")
            finishDrawnCanvas(submitted: submitted)
        }
        return frame
    }

    func submitStagedCanvas() -> Double? {
        guard let report = canvasChildReport else { return nil }
        canvasChildReport = nil
        return reportDrawn(started: report.0, updateEnded: report.1)
    }

    func finishCanvasDraw(success: Bool) {
        let pending = presentation.pendingReport
        presentation.pendingReport = nil
        presentation.finish(success: success)
        if !success {
            runtime.abortRetainedHostDraw()
            cycleFrame = nil
            if pending != nil { frameReports.skipped(.surface) }
            return
        }
        guard let pending else { return }
        let stamp = RuneExecutionContext.hostUptime
        finishInCanvas()
        let submitted = reportDrawn(started: pending.started, updateEnded: pending.updated, at: stamp)
        runtime.recordPresentedDamageWhole("whole")
        finishDrawnCanvas(submitted: submitted)
    }

    func reportCanvasShaderStatus(_ hash: UInt64, _ status: ShaderStatus) {
        _ = runtime.syncShaderStatusesFrom { _, report in report(hash, status) }
        if let manager = inCanvas {
            for slot in manager.slots.values { slot.child?.reportShaderStatus(hash, status) }
        }
    }

    private func resetCanvasShaders() {
        runtime.resetShaderStatuses()
        if let manager = inCanvas {
            for slot in manager.slots.values { slot.child?.resetShaderStatuses() }
        }
    }

    /// A lost browser context cannot satisfy partial image uploads. Keep the
    /// placements for the CPU fallback, but retire their old device contents.
    func changeCanvasDevice(restored: Bool) {
        if !terminalLatch.failed {
            if restored { drawMode = .gpu }
            else { drawMode = webStart.isCpuFirst ? .cpu(.webGpuRecovering) : .contextLost }
        }
        surfaceHealth = .default
        if !restored {
            resetCanvasDevice()
            compositor?.releaseGpu()
            runtime.imagePacker.invalidate()
        }
        runtime.residentCacheTracker.clear()
        runtime.markNeedsCommit()
        if let manager = inCanvas {
            for slot in manager.slots.values {
                slot.child?.session().changeGPUDevice(restored: restored)
            }
        }
    }

    func resetCanvasDevice() {
        resetCanvasShaders()
        if presentation.pendingReport != nil { finishCanvasDraw(success: false) }
        runtime.retainedPresentDeviceLost(presentation)
        presentation.invalidate()
        cycleFrame = nil
    }

    /// Reports a drawn frame to `App.onFrameEncoded` at its submission, before anything that runs
    /// because it drew (`758bb9eb9`): `started` is the step's start, `updateEnded` when the
    /// runtime finished its update (view, layout, paint list).
    func reportDrawn(started: Double, updateEnded: Double, at stamp: Double = RuneExecutionContext.hostUptime) -> Double {
        // The canvas clock and host uptime have different origins. Measure
        // through submission, excluding time spent in frame observers.
        let elapsed = max(0, stamp - started)
        let submitted = browserPacing.frameStart + elapsed
        runtime.submittedWithoutClock(frameSeq: frameReports.nextSeq)
        guard frameReports.needsRecord else { return submitted }
        frameReports.record(FrameEncoded(
            frameMs: elapsed * 1000, updateMs: max(0, updateEnded - started) * 1000,
            encodeMs: max(0, stamp - updateEnded) * 1000, animating: runtime.isAnimating,
            compositorAnimating: compositor?.isAnimating ?? false, drawCount: uiPasses, at: stamp, started: started
        ))
        let now = runtime.currentTime
        if frameReports.hasPendingDrawn(at: now) {
            _ = runtime.updateIf(at: now) { state, tx in
                frameReports.flush(state: &state, tx: &tx, at: now)
            }
        }
        return submitted
    }

    /// Account for the submitted pose and let the app inspect it before a
    /// maintenance deadline can retire its stream. An in-canvas child can
    /// appear in the parent's frame without submitting a new frame itself.
    func finishDrawnCanvas(submitted: Double?) {
        runtime.inspectDrawn(onFrameDrawn)
        guard let submitted else { return }
        noteBrowserPresentation(submitted: submitted)
        finishBrowserColdTrim(framed: true)
    }

    public func renderFrame(at now: Double) throws -> Frame {
        guard !terminalLatch.failed else { throw CaptureError.deviceLost }
        if drainInCanvas(at: now) || compositor?.requiresPaintFrame == true {
            let frame = try renderGPUFrame(at: now, stagingCPU: true)
            let surfaces = try NativeSurfaceReference.capture(frame.surfaces, srgbBlend: frame.srgbBlend)
            let rendered = try RuneRef.render(referenceCanvas(frame), surfaces: surfaces)
            if browserCaptures { runtime.answerRenderedCaptures(rendered) }
            let submitted = submitStagedCanvas()
            finishInCanvas()
            runtime.recordPresentedDamageWhole("whole")
            finishDrawnCanvas(submitted: submitted)
            return rendered
        }
        browserPacing.frameStart = now
        let attempt = FrameRedraw(frameReports, runtime: runtime)
        defer { attempt?.end() }
        let reportStarted = RuneExecutionContext.hostUptime
        runtime.setRendererKind(.cpu)
        gpuFrames = false
        let started = ProcessInfo.processInfo.systemUptime
        attempt?.latchInput()
        var scene = FrameStageEmitter.withStage(.runtime) { renderScene(at: now) }
        let updateEnded = RuneExecutionContext.hostUptime
        let encoding = FrameStageEmitter.enter(.encode)
        try compose(at: now, started: started, width: scene.width, height: scene.height)
        let rendered: Frame
        if uiPasses == 0 {
            scene.primitives = []
            rendered = try RuneRef.render(scene)
        } else {
            let surfaces = try NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: runtime.srgbBlend)
            rendered = try RuneRef.render(scene, surfaces: surfaces)
        }
        encoding.end()
        if browserCaptures { runtime.answerRenderedCaptures(rendered) }
        attempt?.finish(runtime)
        let submitted = reportDrawn(started: reportStarted, updateEnded: updateEnded)
        finishInCanvas()
        runtime.recordPresentedDamageWhole("whole")
        finishDrawnCanvas(submitted: submitted)
        return rendered
    }

    /// Drop feedback and ownership must reach DataTransfer before the DOM callback
    /// returns. Rebuild a stale destination before deciding on native paste fallback.
    internal func commitDropFrame(at now: Double) {
        defer { finishBrowserRequests() }
        func advance() {
            if gpuFrames { _ = runtime.renderFrame(at: now, gpuSubtrees: browserCaptures) }
            else { _ = runtime.frame(at: now) }
        }
        let held = runtime.fileStepsHeld
        advance()
        if runtime.fileStepsHeld || runtime.pendingDropMovePoint != nil || (held && runtime.hasPendingCommit) {
            advance()
        }
        syncField(activate: false)
        syncPointerLockState()
    }

    /// A shortcut can mount a field and request focus in one transaction. Apply that frame
    /// while the browser still grants keyboard/IME activation for the originating event.
    internal func finishActivation(at now: Double, activate: Bool = true) {
        defer { finishBrowserRequests() }
        if gpuFrames { _ = runtime.renderFrame(at: now, gpuSubtrees: browserCaptures) }
        else { _ = runtime.frame(at: now) }
        syncField(activate: activate && !runtime.popupIsOpen)
        syncPointerLockState()
    }

    public func handleKeyDown(code: String, key: String, mods: Mods = .none, at now: Double) -> Bool {
        if let handled = inCanvas?.key(code: code, key: key, mods: mods, at: now) { return handled }
        return handleKeyDown(code: code, key: key, mods: mods, fromField: false, at: now)
    }

    func handleKeyDown(code: String, key: String, mods: Mods, fromField: Bool, at now: Double) -> Bool {
        handleKey(code: code, key: key, mods: mods, fromField: fromField, pressed: true, repeated: false, at: now)
    }

    func handleKey(code: String, key: String, mods: Mods, fromField: Bool,
                   pressed: Bool, repeated: Bool, at now: Double) -> Bool {
        frameReports.noteInputNow()
        frameReports.host?.reportKey(pressed: pressed, isRepeat: repeated, hasFocus: runtime.windowFocused)
        // Tab and shortcuts outside an editor can establish new focus. A
        // direct accessibility press can also focus the runtime between host
        // frames. Activate that field once, then leave its DOM selection alone.
        let target = runtime.webImeTarget
        let unpublishedField = !fromField && target == .field && fieldMirror?.key != runtime.focusedPath
        let activate = key == "Tab" || target == .none || unpublishedField
        defer { if pressed { finishActivation(at: now, activate: activate) } }
        func dispatch() -> Bool {
            if !runtime.mediaKeysEnabled && (WebKeyMap.translateMediaKey(key) ?? WebKeyMap.translateMediaKey(code)) != nil {
                return false
            }
            var mapped = WebKeyMap.translate(code: code, key: key)
            let text = pressed ? mapped.flatMap { LogicalKey($0).typedText } : nil
            if mods.ctrl || mods.cmd, case .text(let value) = mapped, let letter = value.lowercased().first {
                // Keep international chords bound to their physical shortcut
                // position while Tx.keyBase still reports the user's layout.
                let us = WebKeyMap.physical(code).flatMap(IOSKeys.usChar)
                mapped = .command(letter.isASCII ? letter : (us ?? letter))
            }
            let fallback = mapped.map { KeyEvent(key: $0, mods: mods) }
            if !fromField, let physical = WebKeyMap.physical(code) {
                let base = WebKeyMap.translate(code: code).flatMap { LogicalKey($0).unmodifiedText }
                let used = RawKeyEvent.consumedModifiers(windows: false, mods: mods, text: text, unmodified: base)
                let input = PhysicalInput.key(key: physical, mods: mods, pressed: pressed, repeat: repeated,
                                              text: text, consumedMods: used)
                let keyBase = WebKeyMap.keyBase(key: key, mods: mods)?.first
                return runtime.physicalInput(input, fallbackKey: fallback, baseChar: keyBase, at: now)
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

    @discardableResult
    func handlePointer(_ phase: TouchPhase, x: Float, y: Float, button: PointerButton,
                       pointerType: String, pointerID: UInt64? = nil, telemetry: PointerTelemetry? = nil,
                       mods: Mods = .none, at now: Double, holdClock: Double? = nil, isMac: Bool = false) -> Bool {
        frameReports.noteInputNow()
        let pointerID = pointerID ?? (pointerType == "touch" ? 1 : 0)
        let sample = telemetry ?? PointerTelemetry(kind: PointerKind(rawValue: pointerType) ?? .mouse, id: pointerID)
        let touchEnd = pointerType == "touch" && phase == .ended
        if touchEnd { touchActivates = false }
        if pointerType != "touch", phase == .started || phase == .ended { clearTouchHandles() }
        if let manager = inCanvas, manager.hasVisible || manager.hasActivePointer {
            let child = touchEnd ? manager.touchTargets[pointerID].flatMap { manager.slots[$0]?.child } : nil
            let old = manager.focused
            let consumed = manager.pointer(phase, point: Vec2(x, y), button: button, pointerType: pointerType,
                                           mods: mods, telemetry: sample, at: now, isMac: isMac)
            if old != manager.focused { synchronizeCanvasFocus(at: now) }
            if consumed {
                if let child { touchActivates = child.session().touchActivates() }
                runtime.pointerLeave(at: now)
                return true
            }
        }
        let previous = runtime.replacePointerTelemetry(sample)
        defer { runtime.replacePointerTelemetry(previous) }
        if pointerType == "touch" {
            // Lifting after stopping a fling or opening a menu still commits
            // the release, but must not open the keyboard or steal DOM focus.
            let before = touchEnd ? runtime.touchSelectionSnapshot() : nil
            let wasSelecting = runtime.touchInSelectDrag()
            let suppress = touchEnd && runtime.touchSuppressesActivation
            let delivered = runtime.dispatchMappedTouch(id: pointerID, phase: phase, at: runtime.mapWindowPoint(x, y),
                                                         time: now, holdClock: holdClock ?? now)
            if touchEnd {
                let activate = !suppress && !runtime.popupIsOpen
                finishActivation(at: now, activate: activate)
                touchActivates = activate && !runtime.popupIsOpen &&
                    ((!config.webDocument && !config.preserveHostFocus) ||
                     runtime.focusedPath != nil || runtime.webImeTarget != .none)
            }
            if runtime.touchInMenu() || runtime.touchInSelectDrag() || (touchEnd && wasSelecting) {
                touchSelection.noteTouchSelection()
            } else if touchEnd, let after = runtime.touchSelectionSnapshot(), after.kind != .fieldCaret,
                      before == nil || before?.kind == .fieldCaret || before?.revision != after.revision {
                touchSelection.noteTouchSelection()
            }
            return delivered
        }
        if phase == .cancelled {
            runtime.cancelPointer(at: now)
            return true
        }
        guard !runtime.touching() else { return false }
        let point = runtime.mapWindowPoint(x, y)
        let delivered = runtime.hostInput(.pointer) {
            switch phase {
            case .started, .ended:
                return runtime.dispatchMappedHostButton(
                    at: point, button: button, pressed: phase == .started, mods: mods,
                    controlClickIsSecondary: isMac, at: now
                )
            case .moved:
                guard let point else { return runtime.observePointerLeave(at: now) }
                runtime.pointerMove(to: point, mods: mods, at: now)
                return true
            case .cancelled: return false
            }
        }
        if phase != .moved { finishActivation(at: now) }
        return delivered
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
        hourCycle: HourCycle? = nil,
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
        if let languages { runtime.receivePlatformLanguages(languages) }
        if let hourCycle { runtime.receiveWebHourCycle(hourCycle) }
        if let hover, let coarse { _ = handlePrimaryPointer(hover: hover, coarse: coarse) }
    }

    @discardableResult
    public func handlePrimaryPointer(hover: Bool, coarse: Bool) -> Bool {
        let changed = runtime.setWebPointerCapability(hover: hover, coarse: coarse)
        if changed && !runtime.hoverNone() && viewportKeyboard.resetForHover() {
            runtime.clearWebResizedViewport()
        }
        return changed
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
        if unsupportedWindowMode {
            throw WebAppValidationError("web does not support windowless apps or native window hooks")
        }
    }

    public static func validate<State>(_ app: App<State>) throws {
        try validateIslands(owner: app.sharedHandle.shared,
            unsupportedWindowMode: app.isWindowless || app.onWindowHook != nil || app.onWindowReleasedHook != nil,
            compositor: app.compositorValue != nil, playground: app.playgroundHost != nil)
    }

    static func validateIslands<State>(owner: AppShared<State>?, unsupportedWindowMode: Bool,
                                       compositor: Bool, playground: Bool) throws {
        do {
            try check(hasExtraWindows: false, unsupportedWindowMode: unsupportedWindowMode)
            if compositor || playground, let owner, WebIslandQueue.shared.count(for: owner) != 0 {
                throw WebAppValidationError("web shared-state islands do not support custom compositors or playground")
            }
        } catch let error as WebAppValidationError {
            if let owner {
                for request in takeWebIslands(for: owner) { request.handle.inner.fail(error.message) }
            }
            throw error
        }
    }

    static func unsupportedReason(compositor: Bool, playground: Bool) -> String? {
        switch (compositor, playground) {
        case (true, true): "custom compositor and playground"
        case (true, false): "custom compositor"
        case (false, true): "playground"
        case (false, false): nil
        }
    }
}

#if os(WASI) && RUNE_BROWSER_TEXT
func installWebFontFetcher() {
    OnDemandFonts.setFetcher { url in
        rune_browser_font_url(url, OnDemandFonts.shared.isAdditive(url) ? 3 : 2)
    }
}
#endif

/// WebAssembly/WASI application host called by `RuneApp.run(spec)`.
public enum WebApp {
    #if os(WASI)
    #if RUNE_BROWSER_TEXT
    internal static func notePanic(_ message: String, location: String = "", phase: PanicPhase? = nil) {
        let label = phase?.rawValue ?? ""
        rune_browser_note_panic(message, message.utf8.count, location, location.utf8.count, label, label.utf8.count)
    }
    #endif

    /// Match the owning document's native controls and scrollbars to the app theme.
    public static func setDocumentColorScheme(dark: Bool) {
        #if RUNE_BROWSER_TEXT
        rune_browser_document_color_scheme(dark ? 1 : 0)
        #endif
    }

    /// Read the owning browser's URL, including its query string and fragment.
    public static func currentURL() -> String? {
        #if RUNE_BROWSER_TEXT
        let size = rune_browser_history(0, nil, 0, nil, 0)
        guard size > 0 else { return nil }
        var result = [UInt8](repeating: 0, count: Int(size))
        let n = result.withUnsafeMutableBufferPointer { buf in
            rune_browser_history(0, nil, 0, buf.baseAddress, buf.count)
        }
        return n == size ? String(bytes: result, encoding: .utf8) : nil
        #else
        return nil
        #endif
    }

    public static func currentUrl() -> String? { currentURL() }

    /// Direct calls outside a transaction update every island on this page.
    public static func pushURL(_ url: String) throws { _ = try updateHistory(url, action: .push) }
    public static func replaceURL(_ url: String) throws { _ = try updateHistory(url, action: .replace) }
    public static func pushUrl(_ url: String) throws { try pushURL(url) }
    public static func replaceUrl(_ url: String) throws { try replaceURL(url) }

    internal static func updateHistory(_ url: String, action: HistoryAction) throws -> String {
        #if RUNE_BROWSER_TEXT
        let link = try UrlOpener.checkHistoryURL(url)
        guard rune_browser_history(action == .push ? 1 : 2, link, link.utf8.count, nil, 0) == 1,
              let href = currentURL() else { throw OpenUrlError.failed("Browser history update failed") }
        return href
        #else
        throw OpenUrlError.failed("Browser history is unavailable")
        #endif
    }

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
        if let page = RuneWebReactor.page {
            let config = app.webAppConfig
            guard let id = config.canvasId, !config.fullViewport, !config.webDocument else {
                throw WebIslandError("an inline web app requires its own canvas id")
            }
            try page.mount(id, app: app, inline: true)
            return
        }
        try run(WebAppHost(app: app, viewport: parsed.viewportOverride, dark: parsed.darkOverride,
                           forceReducedMotion: parsed.reducedMotion, sceneName: parsed.sceneName))
    }

    @MainActor
    private static func run<State>(_ host: WebAppHost<State>) throws {
        if RuneWebReactor.enabled {
            RuneWebReactor.beginPage(WebBrowserSession(host))
            RuneMultiWindow.setOpenWake { [weak waker = host.runtime.waker] in waker?.wake() }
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
    #endif
}
