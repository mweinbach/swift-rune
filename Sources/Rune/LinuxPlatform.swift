import Foundation
import RuneMotion
import RuneRef

#if os(Linux)
import CRuneLinux
import CRuneDesktopServices
#endif

// MARK: - 1. Wayland wlr-layer-shell Configuration (platform/layer_shell.rs)

/// Wayland `zwlr_layer_shell_v1` layer level.
public enum LayerShellLayer: UInt32, Sendable, Equatable, Codable {
    case background = 0
    case bottom = 1
    case top = 2
    case overlay = 3
}

/// Edge anchor bitmask for a `wlr-layer-shell` surface.
public struct LayerShellAnchor: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let top = LayerShellAnchor(rawValue: 1 << 0)
    public static let bottom = LayerShellAnchor(rawValue: 1 << 1)
    public static let left = LayerShellAnchor(rawValue: 1 << 2)
    public static let right = LayerShellAnchor(rawValue: 1 << 3)
    public static let all: LayerShellAnchor = [.top, .bottom, .left, .right]
}

/// Keyboard focus policy for a `wlr-layer-shell` surface.
public enum KeyboardInteractivity: UInt32, Sendable, Equatable, Codable {
    case none = 0
    case exclusive = 1
    case onDemand = 2
}

/// Configuration for a Wayland `wlr-layer-shell` overlay surface (`rune::platform::layer_shell`).
public struct LayerShellConfig: Sendable, Equatable {
    public var namespace: String
    public var layer: LayerShellLayer
    public var anchor: LayerShellAnchor
    public var size: Vec2
    public var margin: SIMD4<Int32>
    public var exclusiveZone: Int32
    public var keyboardInteractivity: KeyboardInteractivity

    public init(
        namespace: String = "rune-overlay",
        layer: LayerShellLayer = .overlay,
        anchor: LayerShellAnchor = [.top, .left],
        size: Vec2 = Vec2(400, 300),
        margin: SIMD4<Int32> = .zero,
        exclusiveZone: Int32 = 0,
        keyboardInteractivity: KeyboardInteractivity = .onDemand
    ) {
        self.namespace = namespace
        self.layer = layer
        self.anchor = anchor
        self.size = size
        self.margin = margin
        self.exclusiveZone = exclusiveZone
        self.keyboardInteractivity = keyboardInteractivity
    }
}

// MARK: - 2. Layer Shell State Machines (platform/layer_shell_machine.rs)

/// Single-finger touch state machine for a `wlr-layer-shell` surface.
public enum LayerShellTouchState: Sendable, Equatable {
    case up
    case down(id: Int32)
}

public enum LayerShellTouchEvent: Sendable, Equatable {
    case down(id: Int32, x: Float, y: Float)
    case motion(id: Int32, x: Float, y: Float)
    case up(id: Int32)
    case cancel
    case gone
}

public enum LayerShellTouchEffect: Sendable, Equatable {
    case move(Float, Float)
    case press
    case release
    case leave
    /// Ends the active press or drag as cancelled without a release or drop (`b67f62711`).
    case cancel
}

public enum LayerShellTouchMachine {
    public static func step(_ state: inout LayerShellTouchState, event: LayerShellTouchEvent) -> [LayerShellTouchEffect] {
        switch (state, event) {
        case (.up, .down(let id, let x, let y)):
            state = .down(id: id)
            return [.move(x, y), .press]
        case (.down(let id), .motion(let moving, let x, let y)) where id == moving:
            return [.move(x, y)]
        case (.down(let id), .up(let lifted)) where id == lifted:
            state = .up
            return [.release, .leave]
        // Cancel ends the active press or drag as cancelled without delivering a click or drop
        // (`wl_touch.cancel`, upstream `b67f62711`); the host maps it to `Runtime.cancelPointer`.
        case (.down, .cancel):
            state = .up
            return [.cancel]
        case (_, .gone):
            state = .up
            return []
        default:
            return []
        }
    }
}

/// Compositor readiness state machine for a `wlr-layer-shell` surface.
public enum LayerShellReadinessEvent: Sendable, Equatable {
    case configure(width: UInt32, height: UInt32)
    case scale(Int32)
    case closed
}

public enum LayerShellReadinessState: Sendable, Equatable {
    case configuring(scale: Int32?)
    case ready(width: UInt32?, height: UInt32?, scale: Int32?)
    case closed

    public var isConfigured: Bool {
        if case .configuring = self { return false }
        return true
    }

    public var isClosed: Bool {
        if case .closed = self { return true }
        return false
    }

    public var size: (UInt32, UInt32)? {
        if case .ready(let w?, let h?, _) = self {
            return (w, h)
        }
        return nil
    }

    public mutating func takeSize() -> (UInt32, UInt32)? {
        if case .ready(let w?, let h?, let scale) = self {
            self = .ready(width: nil, height: nil, scale: scale)
            return (w, h)
        }
        return nil
    }

    public mutating func takeScale() -> Int32? {
        switch self {
        case .configuring(let scale?):
            self = .configuring(scale: nil)
            return scale
        case .ready(let w, let h, let scale?):
            self = .ready(width: w, height: h, scale: nil)
            return scale
        default:
            return nil
        }
    }
}

public enum LayerShellReadinessMachine {
    public static func step(_ state: inout LayerShellReadinessState, event: LayerShellReadinessEvent) {
        switch (state, event) {
        case (.closed, _):
            break
        case (_, .closed):
            state = .closed
        case (.configuring(let scale), .configure(let w, let h)):
            state = .ready(width: w, height: h, scale: scale)
        case (.ready(_, _, let scale), .configure(let w, let h)):
            state = .ready(width: w, height: h, scale: scale)
        case (.configuring, .scale(let s)):
            state = .configuring(scale: s)
        case (.ready(let w, let h, _), .scale(let s)):
            state = .ready(width: w, height: h, scale: s)
        }
    }
}

// MARK: - 3. XDG Desktop Portal Appearance (platform/portal_appearance.rs)

/// D-Bus `Variant` value subset used by `org.freedesktop.portal.Settings`.
public indirect enum PortalVariant: Sendable, Equatable {
    case u32(UInt32)
    case str(String)
    case tuple3(Double, Double, Double)
    case variant(PortalVariant)
}

/// Parser for `org.freedesktop.appearance` `color-scheme` and `accent-color` D-Bus responses.
public enum PortalAppearance {
    public static let busName = "org.freedesktop.portal.Desktop"
    public static let objectPath = "/org/freedesktop/portal/desktop"
    public static let interfaceName = "org.freedesktop.portal.Settings"
    public static let appearanceNamespace = "org.freedesktop.appearance"
    public static let colorSchemeKey = "color-scheme"
    public static let accentColorKey = "accent-color"

    /// 0 = no preference, 1 = prefer dark, 2 = prefer light.
    public static func schemeDark(_ scheme: UInt32) -> Bool? {
        switch scheme {
        case 1: return true
        case 2: return false
        default: return nil
        }
    }

    /// Recursively unwraps `v` (portals wrap `u32` once in `ReadOne` and twice in `Read`).
    public static func parseScheme(_ value: PortalVariant) -> UInt32? {
        switch value {
        case .u32(let x): return x
        case .variant(let inner): return parseScheme(inner)
        case .str, .tuple3: return nil
        }
    }

    /// Parses `(r, g, b)` accent color in `[0, 1]` sRGB into linear-light `Rune.Color`.
    public static func parseAccentColor(_ value: PortalVariant) -> Color? {
        switch value {
        case .tuple3(let r, let g, let b):
            guard (0.0...1.0).contains(r), (0.0...1.0).contains(g), (0.0...1.0).contains(b) else {
                return nil
            }
            return Color.srgb(Float(r), Float(g), Float(b), 1.0)
        case .variant(let inner):
            return parseAccentColor(inner)
        case .u32, .str:
            return nil
        }
    }
}

// MARK: - 4. X11 / Evdev Keysym Mapping (platform/x11/)

/// Translates X11 keysyms (`XK_*`) and Linux evdev keycodes into `Rune.Key`.
public enum LinuxKeyMap {
    /// Named key mapping matching Wayland / layer-shell `named_keysym` (`platform/layer_shell.rs`),
    /// including `ISO_Left_Tab` and numpad navigation/editing keysyms (`XK_KP_*`).
    public static func namedKeysym(_ symbol: UInt32) -> Key? {
        switch symbol {
        case 0xFF08: return .backspace               // XK_BackSpace
        case 0xFF09, 0xFE20, 0xFF89: return .tab     // XK_Tab, XK_ISO_Left_Tab, XK_KP_Tab
        case 0xFF0D, 0xFF8D: return .enter           // XK_Return, XK_KP_Enter
        case 0xFF1B: return .escape                  // XK_Escape
        case 0xFF50, 0xFF95: return .home            // XK_Home, XK_KP_Home
        case 0xFF51, 0xFF96: return .arrowLeft       // XK_Left, XK_KP_Left
        case 0xFF52, 0xFF97: return .arrowUp         // XK_Up, XK_KP_Up
        case 0xFF53, 0xFF98: return .arrowRight      // XK_Right, XK_KP_Right
        case 0xFF54, 0xFF99: return .arrowDown       // XK_Down, XK_KP_Down
        case 0xFF55, 0xFF9A: return .pageUp          // XK_Page_Up, XK_KP_Page_Up
        case 0xFF56, 0xFF9B: return .pageDown        // XK_Page_Down, XK_KP_Page_Down
        case 0xFF57, 0xFF9C: return .end             // XK_End, XK_KP_End
        case 0xFFFF, 0xFF9F: return .delete          // XK_Delete, XK_KP_Delete
        case 0xFF67: return .contextMenu             // XK_Menu
        case 0xFF63, 0xFF9E: return .insert          // XK_Insert, XK_KP_Insert
        case 0xFF61, 0xFF15: return .printScreen     // XK_Print, XK_Sys_Req
        case 0xFF14: return .scrollLock              // XK_Scroll_Lock
        case 0xFFE5: return .capsLock                // XK_Caps_Lock (`39ebfbf6f`)
        case 0xFF7F: return .numLock                 // XK_Num_Lock
        case 0xFF7E: return .modeChange              // XK_Mode_switch
        case 0xFE08: return .groupNext               // XK_ISO_Next_Group
        case 0xFF13, 0xFF6B: return .pause           // XK_Pause, XK_Break
        case 0xFF91...0xFF94:                        // XK_KP_F1..XK_KP_F4
            return .f(UInt8(symbol - 0xFF91 + 1))
        case 0xFFBE...0xFFD5:                        // XK_F1..XK_F24
            return .f(UInt8(symbol - 0xFFBE + 1))
        default:
            return nil
        }
    }

    public static func translate(keysym: UInt32) -> Key? {
        if let named = namedKeysym(keysym) {
            return named
        }
        switch keysym {
        case 0x0020: return .space       // XK_space
        case 0x0021...0x007E:
            guard let scalar = UnicodeScalar(keysym) else { return nil }
            return .text(String(scalar))
        default:
            return nil
        }
    }
}

/// SDL keycodes distinguish Unicode key values from scancodes carrying USB HID usages.
enum LinuxDesktopKey {
    static func logical(_ code: Int32, mods: Mods) -> Key? {
        switch code {
        case 8: return .backspace
        case 9: return .tab
        case 13, 0x40000058: return .enter
        case 27: return .escape
        case 32: return .space
        case 127: return .delete
        case 0x4000003a...0x40000045: return .f(UInt8(code - 0x4000003a + 1))
        case 0x40000068...0x40000073: return .f(UInt8(code - 0x40000068 + 13))
        case 0x40000046: return .printScreen
        case 0x40000047: return .scrollLock
        case 0x40000039: return .capsLock     // SDLK_CAPSLOCK (`39ebfbf6f`)
        case 0x40000053: return .numLock      // SDLK_NUMLOCKCLEAR
        case 0x40000101: return .modeChange   // SDLK_MODE (Mode_switch / AltGr on some layouts)
        case 0x40000048: return .pause
        case 0x40000049: return .insert
        case 0x4000004a: return .home
        case 0x4000004b: return .pageUp
        case 0x4000004d: return .end
        case 0x4000004e: return .pageDown
        case 0x4000004f: return .arrowRight
        case 0x40000050: return .arrowLeft
        case 0x40000051: return .arrowDown
        case 0x40000052: return .arrowUp
        case 0x40000065, 0x40000076: return .contextMenu
        default:
            guard code >= 32, let scalar = Unicode.Scalar(UInt32(code)) else { return nil }
            let character = Character(String(scalar))
            return mods.ctrl || mods.logo ? .command(character) : .text(String(character))
        }
    }

    static func physical(_ scan: Int32) -> PhysicalKeyCode? {
        switch scan {
        case 4...29:
            return PhysicalKeyCode(rawValue: "key" + String(Unicode.Scalar(UInt8(65 + scan - 4))))
        case 30...38: return PhysicalKeyCode(rawValue: "digit\(scan - 29)")
        case 39: return .digit0
        case 40...56:
            let keys: [PhysicalKeyCode?] = [.enter, .escape, .backspace, .tab, .space, .minus,
                .equal, .bracketLeft, .bracketRight, .backslash, nil, .semicolon, .quote,
                .backquote, .comma, .period, .slash]
            return keys[Int(scan - 40)]
        case 57: return .capsLock
        case 58...69: return PhysicalKeyCode(rawValue: "f\(scan - 57)")
        case 73...82:
            return [.insert, .home, .pageUp, .delete, .end, .pageDown,
                    .arrowRight, .arrowLeft, .arrowDown, .arrowUp][Int(scan - 73)]
        case 84...88:
            return [.numpadDivide, .numpadMultiply, .numpadSubtract, .numpadAdd, .numpadEnter][Int(scan - 84)]
        case 89...97: return PhysicalKeyCode(rawValue: "numpad\(scan - 88)")
        case 98: return .numpad0
        case 99: return .numpadDecimal
        case 104...115: return PhysicalKeyCode(rawValue: "f\(scan - 91)")
        case 224...231:
            return [.controlLeft, .shiftLeft, .altLeft, .superLeft,
                    .controlRight, .shiftRight, .altRight, .superRight][Int(scan - 224)]
        default: return nil
        }
    }

    /// SDL supplies Unicode character offsets. Rune's editor uses UTF-8 byte offsets.
    static func preeditSelection(in text: String, start: Int32, length: Int32) -> Range<Int>? {
        guard start >= 0 else { return nil }
        let scalars = text.unicodeScalars
        let lo = scalars.index(scalars.startIndex, offsetBy: Int(start), limitedBy: scalars.endIndex) ?? scalars.endIndex
        let hi = scalars.index(lo, offsetBy: max(0, Int(length)), limitedBy: scalars.endIndex) ?? scalars.endIndex
        return text.utf8.distance(from: text.utf8.startIndex, to: lo)..<text.utf8.distance(from: text.utf8.startIndex, to: hi)
    }
}

#if os(Linux)
private struct LinuxHostError: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
    init(_ action: String) {
        description = "\(action): \(String(cString: rune_linux_error()))"
    }
}

private final class LinuxAppearanceObserver {
    // `leavePreferencesToApp()` (upstream a8272d8aa): no portal connection, no GSettings reads.
    let handle: OpaquePointer? = PreferencesLeftToApp.isLeft ? nil : rune_linux_appearance_open()
    let followsScheme: Bool
    let forceReducedMotion: Bool
    let forceIncreasedContrast = SystemPreferences.increasedContrastPreset()

    init(followsScheme: Bool, forceReducedMotion: Bool) {
        self.followsScheme = followsScheme
        self.forceReducedMotion = forceReducedMotion
    }

    deinit { rune_linux_appearance_close(handle) }

    @discardableResult
    func update<State>(_ runtime: Runtime<State>) -> Bool {
        var preferences = RuneLinuxPreferences()
        guard rune_linux_appearance_take(handle, &preferences) else { return false }
        if followsScheme { runtime.systemDark = preferences.dark != 0 }
        runtime.setSystemReducedMotion(forceReducedMotion || preferences.reducedMotion == 1)
        runtime.setSystemIncreasedContrast(forceIncreasedContrast || preferences.increasedContrast == 1)
        if preferences.hasAccent {
            let color = Color.srgb(Float(preferences.red), Float(preferences.green), Float(preferences.blue), 1)
            runtime.setSystemAccent(SystemAccent(lightAccent: color, darkAccent: color))
        } else {
            runtime.setSystemAccent(.default)
        }
        _ = runtime.refreshSystemCaretBlink()
        return true
    }
}

/// An SDL2 Wayland/X11 window that encodes Rune primitives through its OpenGL context.
public enum LinuxApp {
    @MainActor
    public static func run<State>(_ spec: AppSpec<State>, parsed: ToolingArgs) throws {
        let window = AppWindowSpec(key: "main", app: spec)
        try DesktopWindowGroup.run([window.boxed()], options: RunOptions(), parsed: parsed)
    }

    @MainActor
    public static func run<State>(_ app: App<State>, parsed: ToolingArgs) throws {
        let window = AppWindowSpec(app: app, key: "main")
        try DesktopWindowGroup.run([window.boxed()], options: app.runOptions, parsed: parsed)
    }

}

/// A PRIMARY read may complete after SDL has switched focus or closed a window.
private final class LinuxPrimaryReplies: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [(String, String)] = []

    func accept(_ text: String, for target: String) {
        lock.withLock { replies.append((target, text)) }
    }

    func take() -> [(String, String)] {
        lock.withLock {
            defer { replies.removeAll(keepingCapacity: true) }
            return replies
        }
    }
}

@MainActor
final class LinuxWindowSession<State> {
    let windowFrame: DesktopWindowFrame
    let window: OpaquePointer
    let renderer: PortableGLRenderer
    let started = ProcessInfo.processInfo.systemUptime
    let timeScale: Double
    private var finished = false
    let app: App<State>
    let runtime: Runtime<State>
    private let shortcuts: ShortcutGuard
    private let menu: LinuxApplicationMenu<State>
    private let popup: LinuxContextMenu<State>
    private var menuConsumedKeys: Set<Int32> = []
    private var menuPointer: Vec2?
    private var touchContact: (device: Int64, finger: Int64, native: Bool)?
    let handle: WindowHandle
    let waker: Waker
    let appWakeGate: WakeGate
    private var windowHooks: WindowHooks
    private let primaryReplies = LinuxPrimaryReplies()
    let accessibility: LinuxAccessibilityHost
    /// `App.keepAwake` / `Tx.setKeepAwake` hold for this window (`38695c064`).
    private var keepAwakeHost: DesktopKeepAwakeHost<State>?
    private let dragSource = LinuxDragSource()
    private let appearance: LinuxAppearanceObserver
    let reports: FrameReports<State>
    private let nativeTrace: NativeWindowTrace?
    private let surfaceMeter: SurfaceMeter
    private var retryingSwap = false
    var windowX: Int32 = 0
    var windowY: Int32 = 0
    var cover = CoveredWindowDriver()
    var running = true
    var requestedApplicationQuit = false
    var firstFrame = true
    var didNotifyReady = false
    var appliedCursor: Cursor?
    var nativeCursor: UnsafeMutableRawPointer?
    var hostImeSync = LayerShellTextInput.HostImeSync()
    private var windowRest = WindowRestMachine()
    var nextFrame: Double?
    var title: String
    var lastMods = Mods.none
    var suppressText = false
    var dropPaths = [URL]()
    private var acceptsSDLDrop = true

    init(app: App<State>, parsed: ToolingArgs, handle passedHandle: WindowHandle? = nil) throws {
        nativeTrace = try NativeWindowTrace(args: parsed, recordsDrawables: false)
        HeadlessRunner.registerFonts(app.fontData)
        let size = parsed.viewportOverride ?? app.size
        let opts = app.windowOptionsValue
        let appMin = app.minSize.map { ($0.x, $0.y) }
        let limits = opts.sizeLimits(appMin: app.isFitContentHeight ? opts.fitMinSize(appMin: appMin) : appMin)
        let frame = DesktopWindowFrame(limits: limits)
        frame.aspectRatio = app.contentAspectRatioValue.flatMap { $0.0 > 0 && $0.1 > 0 ? $0 : nil }
        windowFrame = frame
        let visible = opts.visible && !app.isWindowless
        let options = RuneLinuxWindowOptions(
            width: nativeDimension(size.x), height: nativeDimension(size.y),
            minWidth: nativeDimension(limits.0.0), minHeight: nativeDimension(limits.0.1),
            maxWidth: limits.1.map { nativeDimension($0.0) } ?? 0,
            maxHeight: limits.1.map { nativeDimension($0.1) } ?? 0,
            resizable: opts.resizable, borderless: opts.borderless || app.chromeStyle.borderless,
            alwaysOnTop: opts.alwaysOnTop, visible: false, maximized: app.openAs.isMaximized, fullScreen: app.openAs.isFullScreen,
            floatOnOpen: app.isFloatOnOpen, physicalWidth: opts.physicalSize?.0 ?? 0, physicalHeight: opts.physicalSize?.1 ?? 0)
        GpuEvents.starting()
        guard let window = rune_linux_open(app.title, options) else {
            throw LinuxHostError("Opening an SDL2 OpenGL 3.3 window")
        }
        self.window = window
        do {
            self.renderer = try PortableGLRenderer(resolve: rune_linux_gl_proc, isGLES: false)
        } catch {
            rune_linux_close(window)
            throw error
        }
        if let (x, y) = opts.position {
            rune_linux_set_position(window, x, y)
        } else if WindowPlacementPolicy.shouldCenterOnCreate(
            centered: app.creationPlacement == .centered,
            optionsPosition: opts.position,
            logicalPosition: app.placementConfig.logicalPosition,
            hasPlaceRequest: false,
            reopenPosition: nil
        ) {
            frame.centerBeforeShow(window: window)
        }
        timeScale = parsed.timeScale.isFinite && parsed.timeScale > 0 ? parsed.timeScale : 1
        self.app = app
        self.title = app.title
        self.windowHooks = WindowHooks(
            onWindow: app.onWindowHook,
            onWindowReleased: app.onWindowReleasedHook,
            onReady: app.onReadyHook
        )
        let id = rune_linux_id(window), wake = rune_linux_wake_type(window)
        let appWakeGate = WakeGate()
        self.appWakeGate = appWakeGate
        let waker = appWakeGate.waker {
            rune_linux_wake(id, wake)
            return true
        }
        self.waker = waker
        shortcuts = ShortcutGuard.attach(shared: app.sharedHandle.shared, wake: waker, headless: false,
                                         wayland: DesktopShortcutDriver.usesWayland)
        let initial = Self.size(of: window)
        let menu = LinuxApplicationMenu(shared: app.sharedHandle.shared, title: app.title,
                                        fitsContentHeight: app.isFitContentHeight)
        self.menu = menu
        let popup = LinuxContextMenu<State>()
        self.popup = popup
        var hostedApp = app
        let rootBox = HotRootViewBox(app.view)
        let fitsContentHeight = app.isFitContentHeight
        hostedApp.view = { state, cx in
            let windowSize = cx.viewport
            if !menu.sections.isEmpty {
                cx.viewport.y = max(0, windowSize.y - LinuxApplicationMenu<State>.barHeight)
            }
            let body = rootBox.content(state, &cx)
            cx.viewport = windowSize
            let window = menu.view(content: body, in: &cx)
            return popup.view(content: window, in: &cx, fitsContentHeight: fitsContentHeight)
        }
        runtime = hostedApp.makeRuntime(viewport: initial.logical, pixelScale: initial.scale,
                                        systemDark: parsed.darkOverride, reducedMotion: parsed.reducedMotion,
                                        waker: waker, sceneName: parsed.sceneName)
        // Linux/BSD hosts get no OS trackpad momentum: Rune synthesizes it (window/host.rs, 93b148549).
        runtime.setTrackpadMomentum(TrackpadMomentum.nativeDefault)
        // Interior resize bands under server decorations (`App.resizeEdges`, upstream 28d905ac6).
        runtime.setResizeEdgesConfig(app.resizeEdgesValue,
                                     borderless: app.windowOptionsValue.borderless || app.chromeStyle.borderless)
        runtime.hotContentViewSetter = { newView in
            rootBox.content = newView
        }
        menu.runtime = runtime
        popup.runtime = runtime
        menu.refresh()
        runtime.wallStart = timeScale == 1 ? started : nil
        runtime.useClipboard(.shared)
        runtime.recordEvents = false
        runtime.urlOpener.headless = false
        runtime.readSystemContrastSettings()
        _ = runtime.refreshSystemCaretBlink()
        let queue = app.sharedHandle
        handle = passedHandle ?? WindowHandle(title: app.title, isVisible: visible, onClose: { queue.close() },
                              onMinimize: { queue.minimize() }, onFocus: { queue.focus() },
                              onShow: { queue.show() }, onHide: { queue.hide() },
                              onSetTitle: { new in queue.update { _, tx in tx.setTitle(new) } },
                              onSetPosition: { queue.setPosition($0) }, onPlace: { queue.place($0) })
        surfaceMeter = SurfaceMeter(name: handle.key)
        handle.attachSurfaceMeter(surfaceMeter)
        runtime.surfaceMeter = surfaceMeter
        handle.setWindowNumber(id)
        accessibility = LinuxAccessibilityHost(title: app.title, waker: waker, isVisible: visible) { [weak runtime] host in
            if let runtime { host.serviceDemand(runtime: runtime) }
        }
        appearance = LinuxAppearanceObserver(followsScheme: parsed.darkOverride == nil && app.dark == nil,
                                             forceReducedMotion: parsed.reducedMotion)
        appearance.update(runtime)
        reports = FrameReports(onFrameEncoded: app.onFrameEncodedHook, onFrameDrawn: app.onFrameDrawnHook,
                               onInspectDrawn: app.onFrameInspectHook)
        app.sharedHandle.shared.setVisible(visible)
        keepAwakeHost = DesktopKeepAwakeHost(handle: handle, runtime: runtime,
                                             requested: app.keepAwakeValue, reason: app.title)
        keepAwakeHost?.sync(shown: visible)
        syncWindowOrigin(at: 0)
        _ = cover.setOccluded(!visible, runtime: runtime, at: 0)
        runtime.fitHeight = app.isFitContentHeight
        runtime.playgroundHost = app.playgroundHost
        do {
            _ = try PlaygroundAttach.attach(
                runtime: runtime, host: app.playgroundHost, scenes: app.scenes, sceneOrder: app.sceneOrder,
                makeState: app.makeState, appId: app.title, open: parsed.playgroundName,
                openRequested: parsed.hasPlayground, variant: parsed.playgroundVariant, windowed: true)
        } catch {
            waker.setCallback {}
            renderer.close()
            rune_linux_close(window)
            throw error
        }
    }

    private static func coordinate(_ value: Float) -> Int32 {
        guard value.isFinite else { return 0 }
        return Int32(max(Double(Int32.min), min(Double(Int32.max), Double(value).rounded())))
    }

    static func size(of window: OpaquePointer) -> (logical: Vec2, scale: Float) {
        var w: Int32 = 0, h: Int32 = 0, pw: Int32 = 0, ph: Int32 = 0
        rune_linux_size(window, &w, &h, &pw, &ph)
        return (Vec2(Float(max(1, w)), Float(max(1, h))), w > 0 && pw > 0 ? Float(pw) / Float(w) : 1)
    }

    private func syncWindowOrigin(at now: Double) {
        var x: Int32 = 0, y: Int32 = 0, primaryX: Int32 = 0, primaryY: Int32 = 0
        guard rune_linux_content_origin(window, &x, &y, &primaryX, &primaryY) != 0 else {
            runtime.setWindowPixels(nil)
            return
        }
        windowX = x
        windowY = y
        runtime.setWindowPixels((x, y))
        let scale = Self.size(of: window).scale
        let origin = Vec2(Float(Int64(x) - Int64(primaryX)) / scale, Float(Int64(y) - Int64(primaryY)) / scale)
        runtime.setWindowOrigin(origin, at: now)
    }

    func now() -> Double { (ProcessInfo.processInfo.systemUptime - started) * timeScale }

    func start() {
        DesktopServices.connectLinuxHost(windowID: rune_linux_id(window))
        dragSource.open(windowID: rune_linux_id(window), runtime: runtime)
        LinuxTransientHost.register(handle, window: window)
        WaylandExternalLinkLauncher.shared.register(windowID: rune_linux_id(window))
        // `App.transientFor` (upstream 5c98fb07e): the parent is attached before the window maps.
        LinuxTransientHost.show(window, handle: handle, spec: app.transientSpec,
                                show: app.windowOptionsValue.visible && !app.isWindowless)
        windowHooks.announce(handle)
    }

    func finish() {
        guard !finished else { return }
        finished = true
        // Notify `App.onWindowReleased` synchronously while the native window handle is still valid (#2970).
        windowHooks.release(handle, hasWindow: true)
        RuneStartup.started { try nativeTrace?.finish() }
        defer { runtime.cancelPreparedText() }
        dragSource.close(runtime: runtime, at: now())
        WaylandExternalLinkLauncher.shared.unregister(windowID: rune_linux_id(window))
        runtime.dispatchQuit(at: now())
        popup.cancelAll(at: now())
        AppMenuBridge.markRunning(app.sharedHandle.shared, running: false, headless: false)
        shortcuts.close()
        DesktopServices.disconnectLinuxHost(windowID: rune_linux_id(window))
        waker.setCallback {}
        app.sharedHandle.shared.setVisible(false)
        keepAwakeHost?.close()
        handle.unbind()
        if rune_linux_make_current(window) { renderer.close() } else { renderer.abandon() }
        rune_linux_free_cursor(nativeCursor)
        LinuxTransientHost.release(handle, window: window)
        rune_linux_close(window)
    }

    func turn(redraw: Bool) throws -> Int32 {
        guard running else { return 0 }
        // libdispatch and async Swift callbacks share this thread with SDL.
        _ = RunLoop.main.run(mode: .default, before: Date())
        let queued = MainQueueDispatcher.shared.drain() > 0
        let t = now()
        DesktopServices.pumpLinuxHost()
        let primary = primaryReplies.take()
        for (target, text) in primary { runtime.queuePrimaryPaste(target: target, text: text) }
        LinuxWaylandFileDrops.take(windowID: rune_linux_id(window), runtime: runtime, at: t)
        dragSource.poll(runtime: runtime, at: t)
        WaylandExternalLinkLauncher.shared.poll()
        let appearanceChanged = appearance.update(runtime)
        let accessibilityChanged = accessibility.pump(runtime: runtime, at: t) { rune_linux_focus(window) }
        if runtime.hasPopup, menu.activeSection != nil { menu.dismiss() }
        menu.applyFocus(at: t)
        popup.refresh(at: t)
        appWakeGate.clear()
        shortcuts.drain()
        let requests = shortcuts.withReceiving { app.sharedHandle.shared.applyStateUpdates(to: runtime, at: t) }
        menu.refresh()
        apply(requests, at: t)
        guard running else { return 0 }
        stepRest(.woke(now: ProcessInfo.processInfo.systemUptime), at: t)
        if redraw || queued || !primary.isEmpty || appearanceChanged || accessibilityChanged || runtime.isStale && cover.canDraw || nextFrame.map({ $0 <= t }) == true {
            if cover.canDraw && !rune_linux_make_current(window) { throw LinuxHostError("Activating the SDL OpenGL context") }
            try draw(renderer, at: t)
        }
        runtime.handOverPrimaryDue()
        if let target = runtime.clipboardRouting.primary.paste {
            runtime.clipboardRouting.primary.paste = nil
            DesktopServices.readPrimarySelection { [primaryReplies, waker] text in
                guard let text, !text.isEmpty else { return }
                primaryReplies.accept(text, for: target)
                waker.wake()
            }
        }
        applyShell(at: t)
        // AppHandle, Live, native input, and AT-SPI wake SDL directly. Service external
        // Foundation main-queue work even if the window rests indefinitely.
        let frameWait = nextFrame.map { (($0 - now()) / timeScale * 1000).rounded(.up) } ?? 100
        let restWait = windowRest.deadline.map { (($0 - ProcessInfo.processInfo.systemUptime) * 1000).rounded(.up) } ?? 100
        var wait = max(0, min(100, frameWait, restWait))
        if renderer.needsSurfaceCompletionPoll {
            guard rune_linux_make_current(window) else { throw LinuxHostError("Polling the SDL OpenGL context") }
            if renderer.pollSurfaceCompletions() { wait = min(4, wait) }
        }
        if runtime.hasPopup && !popup.isOpen && cover.canDraw { return 0 }
        return dragSource.active || WaylandExternalLinkLauncher.shared.hasPending ? min(8, Int32(wait)) : Int32(wait)
    }

    func draw(_ renderer: PortableGLRenderer, at now: Double) throws {
        if cover.canDraw {
            let paced = rune_linux_present_paced(window)
            surfaceMeter.redraw(paced: paced)
            let size = Self.size(of: window)
            windowFrame.resized(size.logical, scale: size.scale, runtime: runtime)
            let start = ProcessInfo.processInfo.systemUptime
            let commitsBefore = runtime.viewCommitCount
            nativeTrace?.begin(runtime, now: start, refreshHz: Double(rune_linux_refresh_hz(window)))
            let frame = renderer.frame(runtime, at: now)
            let updated = ProcessInfo.processInfo.systemUptime
            let drawCount = try renderer.draw(frame, compositor: app.compositorValue, runtime: runtime,
                                              at: now, updateMilliseconds: (updated - start) * 1000)
            dragSource.beginAfterDrawing(runtime: runtime, at: now, scale: size.scale,
                                         pixelWidth: frame.width, pixelHeight: frame.height)
            guard rune_linux_present(window) else {
                let error = LinuxHostError("Presenting the SDL OpenGL window")
                surfaceMeter.failed(.outdated)
                reports.skipped()
                if retryingSwap { throw error }
                retryingSwap = true
                let hz = rune_linux_refresh_hz(window)
                nextFrame = now + timeScale / Double(hz > 0 ? hz : 60)
                return
            }
            let submitted = ProcessInfo.processInfo.systemUptime
            retryingSwap = false
            runtime.interactionSubmitted(at: submitted)
            nativeTrace?.submitted(runtime, at: submitted, started: start,
                                   target: nil, sequence: nil, continuous: nextFrame != nil)
            surfaceMeter.presented()
            let active = runtime.isAnimating || app.compositorValue?.isAnimating == true
            surfaceMeter.setPacing(active ? (paced ? .vsync : .unpaced) : .idle)
            app.devStatsReceiver?(surfaceMeter.currentStats())
            windowRest.step(.drew(now: submitted, lowMemory: false))
            if app.onFrameEncodedHook != nil || app.onFrameDrawnHook != nil {
                let refresh = rune_linux_refresh_hz(window)
                reports.record(FrameEncoded(
                    outcome: .drawn, frameMs: (submitted - start) * 1000,
                    updateMs: (updated - start) * 1000, encodeMs: (submitted - updated) * 1000,
                    committed: runtime.viewCommitCount != commitsBefore, primitives: frame.instances.count,
                    glyphs: frame.instances.reduce(0) { $0 + ($1.params.y == KIND_GLYPH ? 1 : 0) },
                    animating: runtime.isAnimating, compositorAnimating: app.compositorValue?.isAnimating ?? false,
                    drawCount: drawCount, compositorSummary: app.compositorValue?.summary(), at: submitted,
                    window: handle.key, started: start, refreshHz: refresh > 0 ? Double(refresh) : nil))
                if reports.hasPendingDrawn(at: now) {
                    _ = runtime.updateIf(at: now) { state, tx in reports.flush(state: &state, tx: &tx, at: now) }
                }
            }
            reports.inspect(runtime)
            if firstFrame {
                GpuEvents.presented()
                ReadySignal.ready()
                firstFrame = false
            }
            syncCursor()
            syncIme()
        } else {
            surfaceMeter.setPacing(.idle)
            surfaceMeter.skipped()
            _ = cover.step(runtime, at: now)
        }
        if !didNotifyReady {
            didNotifyReady = true
            handle.setReady(true)
            app.onReadyHook?(handle)
        }
        accessibility.update(runtime: runtime, windowX: windowX, windowY: windowY)
        if nativeTrace?.reachedLimit == true {
            try nativeTrace?.finish()
            requestedApplicationQuit = true
            return
        }
        runtime.schedulePendingWakes(from: now)
        nextFrame = runtime.nextWakeDeadline(after: runtime.currentTime)
        if cover.canDraw && (runtime.isAnimating || app.compositorValue?.isAnimating == true || nativeTrace?.keepsDrawing == true) {
            // A synchronized GL swap paces the active window. A second timer would cap
            // high-refresh displays and can skip vblanks when a frame finishes late.
            var deadline = now
            if !rune_linux_present_paced(window) {
                let refresh = rune_linux_refresh_hz(window)
                deadline += timeScale / Double(refresh > 0 ? refresh : 60)
            }
            nextFrame = min(nextFrame ?? .infinity, deadline)
        }
    }

    private func syncIme() {
        let wasEnabled = hostImeSync.isEnabled
        let imeArea = runtime.imeCursorArea ?? runtime.imeArea
        let imeStep = hostImeSync.step(
            reset: runtime.consumeImeReset(),
            area: imeArea,
            purpose: runtime.effectiveImePurpose,
            secureFocus: runtime.hasSecureFocus,
            focused: runtime.windowFocused,
            scale: runtime.pixelScale
        )
        for op in LayerShellTextInput.imeOps(wasEnabled: wasEnabled, step: imeStep) {
            switch op {
            case .setCursorArea(let area) where area.count == 4:
                let rect = runtime.toWindow(area)
                rune_linux_set_ime_rect(Self.coordinate(rect[0]), Self.coordinate(rect[1]), nativeDimension(rect[2]), nativeDimension(rect[3]))
            case .cancel, .setAllowed, .setPurpose, .setCursorArea:
                break
            }
        }
    }

    private func stepRest(_ event: WindowRestMachine.Event, at now: Double) {
        guard let effect = windowRest.step(event).first else { return }
        runtime.rest(at: now)
        if rune_linux_make_current(window) {
            renderer.giveBackForWindowRest(all: effect == .giveBackAll)
        }
    }

    private func syncCursor() {
        guard rune_linux_has_mouse(window) else { appliedCursor = nil; return }
        let wanted = WindowPointerGrab.resolveCursor(
            runtime.currentCursor(),
            hideCursor: runtime.hidesCursor,
            focused: runtime.windowFocused
        )
        guard wanted != appliedCursor else { return }
        let old = nativeCursor
        appliedCursor = wanted
        let kind: Int
        switch wanted {
        case .default, .alias, .copy, .help, .progress, .wait: kind = RuneLinuxCursorDefault
        case .pointer, .grab, .grabbing: kind = RuneLinuxCursorHand
        case .text: kind = RuneLinuxCursorText
        case .notAllowed: kind = RuneLinuxCursorNo
        case .move, .allScroll: kind = RuneLinuxCursorMove
        case .resizeColumn, .resizeEw, .resizeE, .resizeW: kind = RuneLinuxCursorColumn
        case .resizeRow, .resizeNs, .resizeN, .resizeS: kind = RuneLinuxCursorRow
        case .crosshair, .cell, .zoomIn, .zoomOut, .resizeNwse, .resizeNesw: kind = RuneLinuxCursorCross
        case .hidden: kind = RuneLinuxCursorHidden
        case .image(let image):
            if let metrics = try? image.decodedMetrics(),
               let frame = try? Frame.fromPNG(data: Data(image.bytes)) {
                nativeCursor = frame.rgba.withUnsafeBufferPointer { bytes in
                    rune_linux_set_image_cursor(bytes.baseAddress, Int32(frame.width), Int32(frame.height),
                                                Int32(metrics.width), Int32(metrics.height),
                                                Int32(metrics.hot.x), Int32(metrics.hot.y))
                }
                rune_linux_free_cursor(old)
                return
            }
            kind = RuneLinuxCursorDefault
        }
        nativeCursor = rune_linux_set_cursor(Int32(kind))
        rune_linux_free_cursor(old)
    }

    func applyReopenRequests() {
        let time = now()
        let pending = shortcuts.withReceiving { app.sharedHandle.shared.applyStateUpdates(to: runtime, at: time) }
        apply(pending, at: time)
        if running { applyShell(at: time) }
    }

    func apply(_ requests: AppDrainedRequests<State>, at now: Double) {
        if requests.quit || requests.relaunch {
            requestApplicationQuit(relaunch: requests.relaunch || runtime.relaunchRequested)
            running = false
            return
        }
        switch requests.window {
        case .open, .show:
            rune_linux_show(window)
            LinuxTransientHost.refresh(window, handle: handle, spec: app.transientSpec)
        case .hide: rune_linux_hide(window)
        case .close: requestClose(at: now)
        case .none: break
        }
        if let point = requests.position { rune_linux_set_position(window, Self.coordinate(point.x), Self.coordinate(point.y)) }
        if let place = requests.place {
            if let size = place.size { rune_linux_set_size(window, nativeDimension(size.x), nativeDimension(size.y)) }
            if let pos = place.position { rune_linux_set_position(window, Self.coordinate(pos.x), Self.coordinate(pos.y)) }
            if place.activate { rune_linux_focus(window) } else { rune_linux_show(window) }
        }
        switch requests.activation {
        case .focus: rune_linux_focus(window)
        case .activate: rune_linux_activate(window, requests.openToken)
        case .minimize: runtime.minimizeStep(.asked)
        case .none: break
        }
    }

    func requestClose(at now: Double) {
        runtime.ignoreMinimize()
        guard runtime.dispatchClose(at: now) else { return }
        if app.keepsRunning { rune_linux_hide(window) }
        else { running = false }
    }

    func applyTitle() {
        if let new = runtime.windowTitle, new != title {
            title = new
            rune_linux_set_title(window, new)
        }
    }

    func applyShell(at now: Double) {
        applyTitle()
        let minimize = runtime.shellTakeMinimize()
        if runtime.quitRequested {
            requestApplicationQuit(relaunch: runtime.relaunchRequested)
            running = false
            return
        }
        if runtime.closeWindowRequested {
            runtime.clearShellRequests()
            requestClose(at: now)
        } else if minimize && app.windowOptionsValue.minimizable {
            rune_linux_minimize(window)
        }
        if runtime.toggleMaximizedRequested || runtime.toggleFullScreenRequested {
            if runtime.toggleMaximizedRequested { rune_linux_toggle_maximized(window) }
            if runtime.toggleFullScreenRequested { rune_linux_toggle_fullscreen(window) }
            runtime.toggleMaximizedRequested = false
            runtime.toggleFullScreenRequested = false
        }
        if let request = runtime.takeWindowFrameRequest() {
            windowFrame.apply(request, to: window)
        }
    }

    func handleEvent(_ event: RuneLinuxEvent, at now: Double) {
        let point = runtime.inputPoint(fromWindow: Vec2(event.x, event.y))
        let mods = Mods(shift: event.modifiers & UInt32(RuneLinuxShift) != 0,
                        ctrl: event.modifiers & UInt32(RuneLinuxControl) != 0,
                        alt: event.modifiers & UInt32(RuneLinuxAlt) != 0,
                        logo: event.modifiers & UInt32(RuneLinuxSuper) != 0)
        switch event.kind {
        case RuneLinuxMotion, RuneLinuxButton, RuneLinuxWheel, RuneLinuxKey, RuneLinuxText, RuneLinuxPreedit:
            // `SDL_GetModState` / key `mod` lock and AltGr bits (`39ebfbf6f`); wake and touch
            // events carry no modifier state.
            runtime.setKeyModifierState(HostKeyModifierState.linux(event.modifiers))
        default: break
        }
        switch event.kind {
        case RuneLinuxKey: key(event, mods: mods, at: now)
        case RuneLinuxText:
            guard !popup.isOpen, menu.activeSection == nil, !suppressText, let utf8 = event.text else { return }
            let text = String(cString: utf8)
            guard !text.isEmpty else { return }
            if !runtime.hasImeTarget || runtime.hasSecureFocus || !runtime.dispatchImeEvent(.commit(text), at: now) {
                _ = runtime.keyDown(KeyEvent(key: .text(text), mods: mods), at: now)
            }
        case RuneLinuxPreedit:
            guard !popup.isOpen, menu.activeSection == nil, runtime.hasImeTarget && !runtime.hasSecureFocus,
                  let utf8 = event.text else { return }
            let text = String(cString: utf8)
            let cursor = LinuxDesktopKey.preeditSelection(in: text, start: event.start, length: event.length)
            _ = runtime.dispatchImeEvent(.preedit(text, cursorUTF8: cursor, clauses: []), at: now)
        case RuneLinuxTouchDown:
            guard touchContact == nil, !runtime.touching() else { return }
            touchContact = (event.touchDevice, event.fingerID, event.nativeTouch)
            runtime.touch(id: UInt64(bitPattern: event.fingerID), phase: .started, at: point,
                          time: now, holdClock: now)
        case RuneLinuxTouchMove, RuneLinuxTouchUp, RuneLinuxTouchCancel:
            guard let touchContact, touchContact.device == event.touchDevice, touchContact.finger == event.fingerID,
                  touchContact.native == event.nativeTouch else { return }
            if event.kind == RuneLinuxTouchCancel { cancelTouch(at: now); return }
            let ended = event.kind == RuneLinuxTouchUp
            if ended { self.touchContact = nil }
            runtime.touch(id: UInt64(bitPattern: event.fingerID), phase: ended ? .ended : .moved,
                          at: point, time: now)
        case RuneLinuxMotion:
            guard !runtime.touching() else { return }
            if menuPointer != point {
                menuPointer = point
                menu.pointerMoved()
                popup.pointerMoved()
            }
            runtime.pointerMove(to: point, mods: mods, at: now)
        case RuneLinuxLeave:
            guard !runtime.touching() else { return }
            menuPointer = nil
            appliedCursor = nil
            runtime.pointerExit(at: now)
        case RuneLinuxButton:
            guard !runtime.touching() else { return }
            let buttons: [PointerButton] = [.primary, .middle, .secondary, .back, .forward]
            guard event.code > 0 && event.code <= buttons.count else { return }
            let button = buttons[Int(event.code - 1)]
            if event.active {
                menu.pointerMoved()
                menuPointer = point
                if !popup.isOpen { menu.rememberFocus() }
                runtime.pointerDown(at: point, button: button, mods: mods, at: now)
            } else { runtime.pointerUp(at: point, button: button, mods: mods, at: now) }
        case RuneLinuxWheel:
            var x: Float = 0, y: Float = 0
            let hasPoints = event.active && rune_desktop_linux_wheel_points(event.windowID, event.dx, event.dy, &x, &y) != 0
            let delta: MouseScrollDelta = hasPoints ? .pixel(x: x, y: y) : .line(x: event.dx, y: event.dy)
            let (dx, dy) = WheelDistance.wheelDelta(delta, scale: 1,
                                                   shift: mods.shift, linePoints: WheelDistance.linePoints)
            runtime.desktopWheel(dx: dx, dy: dy, at: point, mods: mods, now: now, precise: hasPoints)
        case RuneLinuxFocus:
            if !event.active { cancelTouch(at: now) }
            runtime.dispatchFocus(event.active, at: now)
            if !event.active {
                hostImeSync.clear()
                lastMods = .none
                suppressText = false
                menuConsumedKeys.removeAll()
                menu.dismiss()
                popup.cancelAll(at: now)
            } else {
                // Sync IME immediately on refocus without deferring behind runtime.isStale (#2960).
                syncIme()
            }
        case RuneLinuxVisibility:
            if !event.active { cancelTouch(at: now) }
            if !event.active { surfaceMeter.setPacing(.idle) }
            if !event.active { popup.cancelAll(at: now) }
            app.sharedHandle.shared.setVisible(event.active)
            keepAwakeHost?.sync(shown: event.active)
            accessibility.setVisible(event.active)
            _ = cover.setOccluded(!event.active, runtime: runtime, at: now)
            if !event.active { stepRest(.unseen, at: now) }
        case RuneLinuxMoved, RuneLinuxResized:
            syncWindowOrigin(at: now)
        case RuneLinuxClose:
            if app.windowOptionsValue.closable { requestClose(at: now) }
        case RuneLinuxQuit: requestClose(at: now)
        case RuneLinuxDropBegin:
            dropPaths.removeAll()
            acceptsSDLDrop = LinuxWaylandFileDrops.mayUseSDL(windowID: rune_linux_id(window))
        case RuneLinuxDropFile:
            if acceptsSDLDrop, let utf8 = event.text { dropPaths.append(URL(fileURLWithPath: String(cString: utf8))) }
        case RuneLinuxDropEnd:
            if !dropPaths.isEmpty {
                let dropped = dropPaths.map { DroppedFile(url: $0) }
                runtime.fileDrop(.dropped(dropped, at: point), at: now)
            }
            dropPaths.removeAll()
            acceptsSDLDrop = true
        default: break
        }
    }

    private func cancelTouch(at now: Double) {
        guard let touchContact else { return }
        self.touchContact = nil
        runtime.touch(id: UInt64(bitPattern: touchContact.finger), phase: .cancelled,
                      at: runtime.pointerPosition, time: now)
    }

    func key(_ event: RuneLinuxEvent, mods: Mods, at now: Double) {
        if mods != lastMods {
            runtime.dispatchModifiers(mods, at: now)
            lastMods = mods
        }
        let logical = LinuxDesktopKey.logical(event.code, mods: mods)
        if !event.active, menuConsumedKeys.remove(event.scan) != nil {
            suppressText = false
            return
        }
        if event.repeated, menuConsumedKeys.contains(event.scan),
           logical == .f(10) || (menu.activeSection == nil && !popup.isOpen) {
            suppressText = true
            return
        }
        let keyEvent = logical.map { KeyEvent(key: $0, mods: mods) }
        if event.active, popup.isOpen {
            if let keyEvent { popup.navigate(keyEvent) }
            menuConsumedKeys.insert(event.scan)
            suppressText = true
            return
        }
        let altGr = event.modifiers & UInt32(RuneLinuxAltGr) != 0
        let match = event.active && !altGr ? keyEvent.flatMap(menu.matching) : nil
        let revision = menu.revision
        if event.active, let keyEvent {
            if let match, !match.keysFirst, menu.fire(match, revision: revision) {
                menuConsumedKeys.insert(event.scan)
                suppressText = true
                return
            }
            if match == nil, (!altGr && menu.navigate(keyEvent)) || menu.activeSection != nil {
                menuConsumedKeys.insert(event.scan)
                suppressText = true
                return
            }
        }
        let waitsForText: Bool
        switch logical {
        case .text: waitsForText = true
        case .command: waitsForText = altGr
        case .space: waitsForText = runtime.hasImeTarget && !mods.ctrl && !mods.logo
        default: waitsForText = false
        }
        let fallback = waitsForText && event.active && match == nil ? nil : keyEvent
        let handled: Bool
        if let physical = LinuxDesktopKey.physical(event.scan) {
            handled = runtime.physicalWithFallback(.key(key: physical, mods: mods, pressed: event.active, repeat: event.repeated),
                                                   fallbackKey: fallback, at: now)
        } else if let fallback {
            handled = event.active ? runtime.keyDown(fallback, isRepeat: event.repeated, at: now)
                                   : runtime.keyUp(fallback, at: now)
        } else {
            handled = false
        }
        if event.active {
            let menuHandled = !handled && match.map { menu.fire($0, revision: revision) } == true
            suppressText = handled || menuHandled || (logical == .space && !waitsForText)
        } else { suppressText = false }
    }
}
#endif
