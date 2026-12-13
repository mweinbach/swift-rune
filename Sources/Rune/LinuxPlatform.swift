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
        case 0x1008ff26: return .browserBack     // XF86Back
        case 0x1008ff27: return .browserForward  // XF86Forward
        case 0x1008ff14: return .media(.play)        // XF86AudioPlay
        case 0x1008ff15: return .media(.stop)
        case 0x1008ff16: return .media(.previous)
        case 0x1008ff17: return .media(.next)
        case 0x1008ff31: return .media(.pause)
        case 0x1008ff3e: return .media(.rewind)
        case 0x1008ff97: return .media(.fastForward)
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
    #if os(Linux)
    static func touchSample(_ event: RuneLinuxEvent) -> PointerTelemetry {
        .touch(UInt64(bitPattern: event.fingerID), event.nativeTouch ? nil : PointerMetrics(pressure: event.touchPressure))
    }

    static func dispatch<State>(_ event: RuneLinuxEvent, logical: Key?, mods: Mods, hasAccelerator: Bool,
                                hasWindowMenu: Bool = false, runtime: Runtime<State>,
                                at now: Double) -> (handled: Bool, waitsForText: Bool) {
        let altGr = event.modifiers & UInt32(RuneLinuxAltGr) != 0
        let keyEvent = logical.map { KeyEvent(key: $0, mods: mods) }
        let waitsForText: Bool
        switch logical {
        case .text: waitsForText = true
        case .command: waitsForText = altGr
        case .space: waitsForText = runtime.hasImeTarget && !mods.ctrl && !mods.logo
        default: waitsForText = false
        }
        let pending: KeyFallback? = hasAccelerator ? .menu :
            KeyFallback.resolve(keyEvent, on: .linux, closable: false, hasWindowMenu: hasWindowMenu)
        let fallback = waitsForText && event.active && pending == nil ? nil : keyEvent
        let raw = LinuxWindowEvent.rawKey(event, mods: mods)
        let advertised = event.active && pending?.fires(onRepeat: event.repeated) == true ? pending : nil
        let handled = runtime.withKeyFallback(advertised) {
            if let physical = raw.physicalInput {
                return runtime.physicalInput(physical, fallbackKey: fallback, baseChar: raw.baseCharacter, at: now)
            }
            guard let fallback else { return false }
            return event.active ? runtime.keyDown(fallback, isRepeat: event.repeated, at: now)
                                : runtime.keyUp(fallback, at: now)
        }
        return (handled, waitsForText)
    }

    #endif

    static func logical(_ code: Int32, mods: Mods, scan: Int32 = 0) -> Key? {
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
        case 0x4000010e: return .browserBack    // SDLK_AC_BACK
        case 0x4000010f: return .browserForward // SDLK_AC_FORWARD
        case 0x40000102: return .media(.next)      // SDLK_AUDIONEXT
        case 0x40000103: return .media(.previous)
        case 0x40000104: return .media(.stop)
        case 0x40000105: return .media(.playPause) // SDL combines play and pause.
        case 0x4000011d: return .media(.rewind)
        case 0x4000011e: return .media(.fastForward)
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
            return mods.ctrl || mods.logo
                ? RawKeyEvent.desktopCommand(character, physical: physical(scan)) : .text(String(character))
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
        case 70: return .printScreen
        case 71: return .scrollLock
        case 72: return .pause
        case 73...82:
            return [.insert, .home, .pageUp, .delete, .end, .pageDown,
                    .arrowRight, .arrowLeft, .arrowDown, .arrowUp][Int(scan - 73)]
        case 83: return .numLock
        case 84...88:
            return [.numpadDivide, .numpadMultiply, .numpadSubtract, .numpadAdd, .numpadEnter][Int(scan - 84)]
        case 89...97: return PhysicalKeyCode(rawValue: "numpad\(scan - 88)")
        case 98: return .numpad0
        case 99: return .numpadDecimal
        case 100: return .intlBackslash
        case 101, 118: return .contextMenu
        case 102: return .power
        case 103, 134: return .numpadEqual
        case 116: return .open
        case 117: return .help
        case 119: return .select
        case 121...129:
            return [.again, .undo, .cut, .copy, .paste, .find, .audioVolumeMute,
                    .audioVolumeUp, .audioVolumeDown][Int(scan - 121)]
        case 133: return .numpadComma
        case 135...139:
            return [.intlRo, .kanaMode, .intlYen, .convert, .nonConvert][Int(scan - 135)]
        case 144...148: return PhysicalKeyCode(rawValue: "lang\(scan - 143)")
        case 155: return .abort
        case 182: return .numpadParenLeft
        case 183: return .numpadParenRight
        case 187: return .numpadBackspace
        case 204: return .numpadHash
        case 208...212:
            return [.numpadMemoryStore, .numpadMemoryRecall, .numpadMemoryClear,
                    .numpadMemoryAdd, .numpadMemorySubtract][Int(scan - 208)]
        case 216: return .numpadClear
        case 217: return .numpadClearEntry
        // SDL's consumer-page scancodes are separate from the USB keyboard page.
        case 258...263:
            return [.mediaTrackNext, .mediaTrackPrevious, .mediaStop, .mediaPlayPause,
                    .audioVolumeMute, .mediaSelect][Int(scan - 258)]
        case 265: return .launchMail
        case 268...274:
            return [.browserSearch, .browserHome, .browserBack, .browserForward,
                    .browserStop, .browserRefresh, .browserFavorites][Int(scan - 268)]
        case 281: return .eject
        case 282: return .sleep
        case 283: return .launchApp1
        case 284: return .launchApp2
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
    // No portal, GSettings, or X resource queries when preferences belong to the app.
    let handle: OpaquePointer? = PreferencesLeftToApp.isLeft ? nil : rune_linux_appearance_open()
    let followsScheme: Bool
    let forceReducedMotion: Bool
    let forceIncreasedContrast = SystemPreferences.increasedContrastPreset()
    let forceReducedTransparency = SystemPreferences.reducedTransparencyPreset()
    let preset = SystemTextScale.preset()
    let display = SystemTextScale.LinuxDisplayState()
    let window: OpaquePointer
    let scaleOverride = SystemTextScale.winitX11ScaleOverride(ProcessInfo.processInfo.environment["WINIT_X11_SCALE_FACTOR"])
    var layoutGeneration: UInt64 = 0
    private var files: LinuxPreferenceFiles

    init(window: OpaquePointer, followsScheme: Bool, forceReducedMotion: Bool, wake: Waker) {
        files = LinuxPreferenceFiles.shared.get(read: { .load() }, onLate: { wake.wake() })
        self.window = window
        self.followsScheme = followsScheme
        self.forceReducedMotion = forceReducedMotion
        display.setDisplay(wayland: !rune_linux_is_x11(), leftToApp: PreferencesLeftToApp.isLeft,
                           winitScaleOverride: scaleOverride) { self.windowXftDPI() }
    }

    deinit { rune_linux_appearance_close(handle) }

    private func windowXftDPI() -> Double? {
        var width: Int32 = 0, height: Int32 = 0, pixels: Int32 = 0, rows: Int32 = 0
        rune_linux_size(window, &width, &height, &pixels, &rows)
        // SDL2 can leave an X11 window in raw pixels. In that case Xft
        // has not scaled the window and the GNOME factor still applies.
        guard width > 0, pixels > 0, width != pixels else { return nil }
        // XSETTINGS is the screen's live desktop preference. Plain Xft
        // resources are used when no valid integer was published.
        for settings in [true, false] {
            var count = 0
            guard let data = rune_linux_xft_property(window, settings, &count) else { continue }
            defer { free(data) }
            let raw = UnsafeBufferPointer(start: data, count: count)
            if settings {
                if let dpi = X11Settings.dpi(Array(raw)) { return dpi }
            } else {
                return LinuxSystemSettings.xftDPI(String(decoding: raw, as: UTF8.self))
            }
        }
        return nil
    }

    @discardableResult
    @MainActor func update<State>(_ runtime: Runtime<State>) -> Bool {
        guard let handle else { return false }
        if LinuxPreferenceFiles.shared.lateChanged {
            let latest = LinuxPreferenceFiles.shared.current
            if files != latest {
                files = latest
                rune_linux_appearance_refresh(handle)
            }
        }
        var preferences = RuneLinuxPreferences()
        guard rune_linux_appearance_take(handle, &preferences) else {
            let current = LinuxTitlebar.desktopLayoutGeneration
            if layoutGeneration != current {
                layoutGeneration = current
                runtime.markNeedsCommit()
                return true
            }
            return false
        }
        display.refreshX11DPI(winitScaleOverride: scaleOverride) { self.windowXftDPI() }
        let portal = rune_linux_appearance_sources(handle)
        let settings = LinuxSystemSettings(preferences, display: display, files: files, portal: portal)
            .publish(portal: portal, ready: rune_linux_appearance_ready(handle))
        let clockChanged = runtime.syncOSHourCycleEvent(PlatformHourCycle.current())
        let generation = LinuxTitlebar.desktopLayoutGeneration
        // Portal and GSettings often publish identical initial values on
        // different turns. A duplicate must not start a second app poll.
        let dark = followsScheme ? settings.scheme ?? true : runtime.systemDark
        let reduced = forceReducedMotion || settings.reducedMotion
        let transparency = forceReducedTransparency || settings.reducedTransparency
        let contrast = forceIncreasedContrast || settings.increasedContrast
        let scale = preset ?? settings.textScale
        let bars = settings.scrollBars
        DesktopOverlayRegistry.shared.publishAppearance(.init(
            dark: settings.scheme, bars: bars, accent: settings.accent, highContrast: contrast,
            preferences: .current(), reducedTransparency: transparency, textScale: scale,
            forceReducedMotion: forceReducedMotion
        ))
        let changed = dark != runtime.systemDark || reduced != runtime.systemReducedMotion()
            || contrast != runtime.systemIncreasedContrast() || settings.accent != runtime.systemAccent()
            || scale != runtime.systemTextScale() || transparency != runtime.systemReducedTransparency()
            || settings.doubleClickInterval != runtime.doubleClickInterval
            || bars.scrollerOverlay != runtime.systemScrollerOverlay() || bars.bars != runtime.systemScrollBars()
            || generation != layoutGeneration
        if changed {
            if followsScheme { runtime.systemDark = dark }
            runtime.setSystemReducedMotion(reduced)
            runtime.setSystemReducedTransparency(transparency)
            runtime.setSystemIncreasedContrast(contrast)
            runtime.setSystemAccent(settings.accent)
            runtime.setSystemTextScale(scale)
            runtime.setSystemScrollBars(bars.bars)
            runtime.setSystemScrollerOverlay(bars.scrollerOverlay)
            runtime.doubleClickInterval = settings.doubleClickInterval
            if layoutGeneration != generation {
                layoutGeneration = generation
                runtime.markNeedsCommit()
            }
        }
        return runtime.refreshSystemCaretBlink() || changed || clockChanged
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
    var inspection: InspectionWindow?
    let windowFrame: DesktopWindowFrame
    var payloadRouter: DesktopPayloadRouter?
    var payloadClock: Double { now() }
    func requestPayloadDraw() {
        settledFrame = nil
        waker.wake()
    }
    let window: OpaquePointer
    private(set) var renderer: PortableGLRenderer?
    private(set) var cpuBoot: LinuxCPUWindow?
    private var gpuLease: LinuxGPUWindowLease?
    private let canRecoverOnCPU: Bool
    private let gpuLoss: WindowGpuLoss
    private var directRecovery = WindowDeviceRecovery()
    private var replacingDirectContext = false
    private var reopeningDirectContext = false
    private enum HiddenBackend {
        case sharedMemory(canPaintCPU: Bool, fallback: Bool)
        case direct
    }
    private var hiddenBackend: HiddenBackend?
    private var parkedRenderer: ParkedWindowRenderer?
    private var recoveryAwaitingPresent = false
    private var renderingStopped = false
    var terminalGpuFailure: Bool { renderingStopped || gpuLoss.failed }
    let started = ProcessInfo.processInfo.systemUptime
    let timeScale: Double
    private var finished = false
    let waylandFlash = WaylandFlashWindow(LinuxFlashWire())
    private let activator = LinuxWindowActivator()
    var launchActivation: String?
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
    private let linkLauncher = WaylandExternalLinkLauncher()
    private let appearance: LinuxAppearanceObserver
    private var chrome: LinuxChromeHost
    let reports: FrameReports<State>
    private let windowScript: WindowScriptPlayback?
    private let presentation = WaylandFrameClock()
    private let nativeTrace: NativeWindowTrace?
    private let surfaceMeter: SurfaceMeter
    private var retryingSwap = false
    var windowX: Int32 = 0
    var windowY: Int32 = 0
    var cover = CoveredWindowDriver()
    var running = true
    var requestedApplicationQuit = false
    var closesWindowGroup: (() -> Bool)?
    private var quitHookDelivered = false
    var closedForCleanup = false
    var firstFrame = true
    let placementDelivery = WindowPlacementDelivery()
    private(set) var waylandGeometryWatch: OpaquePointer?
    var didNotifyReady = false
    private let nativeViews = LinuxNativeViews()
    private var nativePointer = DesktopWindowPointer()
    private var waylandPointer: WaylandWindowPointer?
    private var nativeCursorState = NativeCursorState()
    private let cursorImages = CursorImageCache<CursorRaster>()
    var nativeCursor: UnsafeMutableRawPointer?
    var hostImeSync = LayerShellTextInput.HostImeSync()
    private let fileDialogPresenter = DesktopFileDialogPresenter()
    private var windowRest = WindowRestMachine()
    private var pressure: MemoryPressureWatch.Subscription?
    var nextFrame: Double?
    private var frameCap: FrameCap
    private var pollPace = PollPace.idle
    private var redrawState = WindowRedraw.idle
    private var settledFrame: DesktopRestingFrame?
    private var surfaceRevisions = PresentedSurfaceRevisions()
    private var surfaceGeneration = WindowSurfaceGeneration()
    private var surfaceBackoff = WindowBackoff()
    private var resizeSync = X11ResizeSync.idle

    private func syncResize(_ event: X11ResizeSync.Event) {
        if let counter = resizeSync.step(event) {
            rune_linux_resize_ack(window, counter.hi, counter.lo)
        }
    }
    var title: String
    var lastMods = Mods.none
    var suppressText = false
    private let waylandDrops = LinuxWaylandFileDrops()
    private var dropText: String?
    var dropPaths = [URL]()
    private var acceptsSDLDrop = true

    init(app: App<State>, parsed: ToolingArgs, handle passedHandle: WindowHandle? = nil,
         bindings: WindowLaunchBindings? = nil, created: (Runtime<State>) -> Void = { _ in }) throws {
        windowScript = try WindowScriptPlayback.open(parsed, key: passedHandle?.key ?? "main")
        nativeTrace = try NativeWindowTrace(args: parsed, recordsDrawables: false)
        HeadlessRunner.registerFonts(app.fontData)
        let size = parsed.viewportOverride ?? app.size
        let opts = app.windowOptionsValue
        let appMin = app.minSize.map { ($0.x, $0.y) }
        let limits = opts.sizeLimits(appMin: app.isFitContentHeight ? opts.fitMinSize(appMin: appMin) : appMin)
        let frame = DesktopWindowFrame(limits: limits)
        frame.anchor = app.resizeAnchorValue
        windowFrame = frame
        let visible = opts.visible && !app.isWindowless
        let environment = ProcessInfo.processInfo.environment
        let chrome = LinuxChromeHost(app, environment: environment)
        self.chrome = chrome
        let options = RuneLinuxWindowOptions(
            width: nativeDimension(size.x), height: nativeDimension(size.y),
            minWidth: nativeDimension(limits.0.0), minHeight: nativeDimension(limits.0.1),
            maxWidth: limits.1.map { nativeDimension($0.0) } ?? 0,
            maxHeight: limits.1.map { nativeDimension($0.1) } ?? 0,
            resizable: opts.resizable, borderless: opts.borderless || app.chromeStyle.borderless || chrome.ownsFrame,
            alwaysOnTop: opts.alwaysOnTop, visible: false, maximized: app.openAs.isMaximized, fullScreen: app.openAs.isFullScreen,
            floatOnOpen: app.isFloatOnOpen, physicalWidth: opts.physicalSize?.0 ?? 0, physicalHeight: opts.physicalSize?.1 ?? 0)
        let gpuLoss = WindowGpuLoss(policy: app.gpuLossPolicyValue)
        self.gpuLoss = gpuLoss
        let cpuMode = app.cpuFirstMode.resolve(environment["RUNE_CPU_FIRST"])
        let policy = GpuAdapterPicker.envPolicy(env: environment)
        let requestCPU = LinuxCPUWindow.opens(app, visible: visible, mode: cpuMode,
                                              environment: environment, requireGPU: parsed.requireGPU)
        var cpu = requestCPU ? rune_linux_open_cpu(app.title, options) : nil
        var fallback = false
        var device: PortableGLRenderer?
        var native: OpaquePointer?
        if cpu == nil {
            LaunchMarks.mark("gpu.begin")
            GpuEvents.starting()
            do {
                guard let window = rune_linux_open(app.title, options) else {
                    throw LinuxHostError("Opening an SDL2 OpenGL 3.3 window")
                }
                native = window
                if !app.vsyncEnabled { rune_linux_set_vsync(window, false) }
                device = try WindowRendererLaunch.build {
                    try PortableGLRenderer.forSurface(resolve: rune_linux_gl_proc, isGLES: false, signalStarting: false)
                } shader: { $0.uberShader }
            } catch {
                if let native { rune_linux_close(native) }
                if gpuLoss.policy == .terminal {
                    app.sharedHandle.shared.gpuLossLatch?.recordFailure(kind: .initFailed, message: error.localizedDescription)
                    throw error
                }
                guard !parsed.requireGPU, app.compositorValue == nil,
                      cpuMode.transparentGPUFallback(visible: visible, transparent: opts.transparent,
                                                     policy: policy, failure: .deviceCreate),
                      let retry = rune_linux_open_cpu(app.title, options) else { throw error }
                cpu = retry
                fallback = true
                Diagnostic.emit(.gpu, .degraded, .gpuSoftwareFallback, window: passedHandle?.key ?? "main",
                                message: error.localizedDescription)
            }
        }
        guard let window = cpu ?? native else { throw LinuxHostError("Opening a Linux window") }
        frame.setAspectRatio(app.contentAspectRatioValue, window: window)
        if let id = effectiveAppId(window: app.appIdValue, process: RuneAppIdentity.appId) {
            rune_linux_set_app_id(window, id)
        }
        AppIconRegistry.install(on: window)
        self.window = window
        self.renderer = device
        if let device { self.gpuLease = LinuxGPUWindowLease(device.adapter) }
        canRecoverOnCPU = cpu != nil && !fallback && app.gpuLossPolicyValue == .recover
        if let (x, y) = opts.position {
            rune_linux_set_position(window, x, y)
        } else if let logical = app.placementConfig.logicalPosition,
                  let (x, y) = WindowPlacementPolicy.physicalPosition(logical, scale: Double(Self.size(of: window).scale)) {
            rune_linux_set_position(window, x, y)
        } else if WindowPlacementPolicy.shouldCenterOnCreate(
            centered: app.creationPlacement == .centered,
            optionsPosition: opts.position,
            logicalPosition: app.placementConfig.logicalPosition,
            hasPlaceRequest: false,
            reopenPosition: nil
        ) {
            let requested: WindowSizeSpec = opts.physicalSize.map { .physical($0.0, $0.1) }
                ?? .logical(Double(size.x), Double(size.y))
            frame.centerBeforeShow(window: window, requested: requested)
        }
        timeScale = parsed.timeScale.isFinite && parsed.timeScale > 0 ? parsed.timeScale : 1
        self.app = app
        frameCap = FrameCap(ambientFps: app.ambientFpsValue, unfocusedFps: app.unfocusedFpsValue)
        self.title = app.title
        self.windowHooks = WindowHooks(
            onWindow: app.onWindowHook,
            onWindowReleased: app.onWindowReleasedHook,
            onReady: app.onReadyHook
        )
        let id = rune_linux_id(window), wake = rune_linux_wake_type(window)
        let appWakeGate = WakeGate()
        self.appWakeGate = appWakeGate
        let waker = appWakeGate.waker { rune_linux_app_wake(id, wake) }
        self.waker = waker
        shortcuts = bindings?.take(waker: waker) ?? ShortcutGuard.attach(
            shared: app.sharedHandle.shared, wake: waker, headless: false, wayland: DesktopShortcutDriver.usesWayland)
        let initial = Self.size(of: window, maxDim: device?.adapterLimits.maxTextureDimension2D
                                ?? WindowDrawableSize.cpuMaxSurfaceDim)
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
        hostedApp.setupHook = app.nativeSetup
        hostedApp.setupStateHook = app.nativeStateSetup
        runtime = hostedApp.makeRuntime(viewport: initial.logical, pixelScale: initial.scale,
                                        systemDark: parsed.darkOverride, reducedMotion: parsed.reducedMotion,
                                        waker: waker, sceneName: parsed.sceneName)
        runtime.attachNetworkWatch()
        pressure = MemoryPressureWatch.Subscription(waker: waker)
        if let mode = parsed.fontSmoothing { runtime.fontSmoothing = mode }
        runtime.textDisplayPolicy = parsed.applyingTextDisplayOverrides(to: runtime.textDisplayPolicy)
        if parsed.allowsAsyncSystemFallbacks { runtime.enableAsyncSystemFallbacks() }
        runtime.windowAppearance.override = parsed.darkOverride.map { $0 ? .dark : .light }
        if let device { runtime.installGpuTier(device.adapter) }
        else { runtime.installCpuTier(initialCpuRenderTier(cpuMode, gpuFailed: fallback, handoverPossible: true)) }
        if cpu != nil {
            cpuBoot = LinuxCPUWindow(window: window, mode: cpuMode, policy: policy,
                                     lossPolicy: app.gpuLossPolicyValue, wake: waker,
                                     atlas: runtime.textSystem.glyphAtlas, fallback: fallback, key: passedHandle?.key ?? "main")
        }
        if opts.transparent {
            if cpu == nil || rune_linux_cpu_has_alpha(window) {
                runtime.windowEffects.pendingTransparent = true
            } else {
                RuneStandardIO.error("The display gave this window an opaque CPU visual\n")
            }
        }
        let backdrop = app.windowBackdropValue.resolvingFallback(opts.windowBackdrop)
        if backdrop.isActive { runtime.sync2921.pendingWindowBackdrop = backdrop }
        runtime.configureDesktopWindow(app, key: passedHandle?.key ?? "main", resizeEdges: app.resizeEdgesValue,
                                       borderless: app.windowOptionsValue.borderless || app.chromeStyle.borderless)
        if rune_linux_is_wayland() { runtime.cancelFirstFitCentering() }
        if runtime.textSystem.needsSubpixelDetection() {
            runtime.setDetectedSubpixelOrder(SubpixelOrder.detectX11(window) ?? .systemOrder())
        }
        created(runtime)
        runtime.hotContentViewSetter = { newView in
            rootBox.content = newView
        }
        runtime.setDeferTitlebarDrag(true)
        runtime.setWindowMenuTrigger(Self.windowMenuTrigger(window))
        menu.runtime = runtime
        popup.runtime = runtime
        menu.refresh()
        runtime.wallStart = timeScale == 1 ? started : nil
        runtime.accessibilityActivity.hostTimeScale = timeScale
        runtime.setInputDispatch(keyboard: app.keyboardDispatchMode, pointer: app.pointerDispatchMode)
        runtime.useClipboard(.shared)
        runtime.watchClipboardChanges(shared: app.sharedHandle.shared)
        runtime.recordEvents = false
        runtime.urlOpener.headless = false
        runtime.readSystemContrastSettings()
        _ = runtime.refreshSystemCaretBlink()
        let queue = app.sharedHandle
        handle = passedHandle ?? WindowHandle(title: app.title, windowKey: runtime.windowKey, isVisible: visible, onClose: { queue.close() },
                              onMinimize: { queue.minimize() }, onFocus: { queue.focus() },
                              onShow: { queue.show() }, onHide: { queue.hide() },
                              onSetTitle: { new in queue.update { _, tx in tx.setTitle(new) } },
                              onSetPosition: { queue.setPosition($0) }, onPlace: { queue.place($0) })
        gpuLoss.attach(to: device?.gpuTracker, shared: app.sharedHandle.shared, handle: handle, waker: waker)
        surfaceMeter = SurfaceMeter(name: handle.key)
        handle.attachSurfaceMeter(surfaceMeter)
        runtime.attachGpuWindowHandle(handle)
        runtime.surfaceMeter = surfaceMeter
        handle.setWindowNumber(id)
        handle.installMinimizedQuery(for: window, shown: visible)
        app.sharedHandle.shared.bindMinimizedWindow(handle)
        // GLib coalesces descriptor readiness until pump() runs. Route that
        // wake directly to SDL, so an AT-SPI probe with no action never
        // masquerades as an application producer wake during GPU startup.
        let accessibilityWake = Waker { rune_linux_wake(id, wake) }
        accessibility = LinuxAccessibilityHost(title: app.title, waker: accessibilityWake, isVisible: visible,
                                               startup: .afterFirstFrame) { [weak runtime] host in
            if let runtime { host.serviceDemand(runtime: runtime) }
        }
        appearance = LinuxAppearanceObserver(window: window, followsScheme: parsed.darkOverride == nil && app.dark == nil,
                                             forceReducedMotion: parsed.reducedMotion, wake: accessibilityWake)
        appearance.update(runtime)
        reports = FrameReports(app: app, windowKey: handle.key)
        app.sharedHandle.shared.setVisible(visible)
        keepAwakeHost = DesktopKeepAwakeHost(handle: handle, runtime: runtime,
                                             requested: app.keepAwakeValue, reason: app.title)
        keepAwakeHost?.sync(shown: visible)
        syncWindowOrigin(at: 0)
        self.chrome.update(window, app: app, runtime: runtime)
        _ = cover.setOccluded(!visible, runtime: runtime, at: 0)
        runtime.playgroundHost = app.playgroundHost
        do {
            _ = try PlaygroundAttach.attach(
                runtime: runtime, host: app.playgroundHost, registry: app.sceneRegistry,
                makeState: app.playgroundStateFactory ?? app.makeState, appId: RuneAppIdentity.appId ?? app.title, open: parsed.playgroundName,
                openRequested: parsed.hasPlayground, variant: parsed.playgroundVariant, stageSize: parsed.stageSize, windowed: true, queueLaunch: true)
            if (runtime.fitHeight || parsed.stageSize != nil) && opts.physicalSize == nil &&
                !app.openAs.isMaximized && !app.openAs.isFullScreen {
                let fitted = runtime.initialContentSize(limits: limits)
                if fitted != initial.logical {
                    rune_linux_set_size(window, nativeDimension(fitted.x), nativeDimension(fitted.y))
                }
            }
        } catch {
            waker.setCallback {}
            gpuLoss.disconnect()
            cpuBoot?.close()
            renderer?.close()
            rune_linux_close(window)
            throw error
        }
    }

    private static func coordinate(_ value: Float) -> Int32 {
        guard value.isFinite else { return 0 }
        return Int32(max(Double(Int32.min), min(Double(Int32.max), Double(value).rounded())))
    }

    static func size(of window: OpaquePointer, current: (UInt32, UInt32)? = nil,
                     maxDim: UInt32 = WindowDrawableSize.cpuMaxSurfaceDim) -> WindowDrawableExtent {
        var w: Int32 = 0, h: Int32 = 0, pw: Int32 = 0, ph: Int32 = 0
        rune_linux_size(window, &w, &h, &pw, &ph)
        return WindowDrawableExtent(logical: Vec2(Float(w), Float(h)),
                                    scale: w > 0 && pw > 0 ? Float(pw) / Float(w) : 1,
                                    measured: (UInt32(clamping: pw), UInt32(clamping: ph)),
                                    current: current, maxDim: maxDim)
    }

    /// A Wayland client knows its scale and content dimensions independently of
    /// the compositor's global placement. There is no X11 query on this path.
    func waylandGeometry() -> WindowGeometry? {
        guard rune_linux_is_wayland() else { return nil }
        if waylandGeometryWatch == nil { waylandGeometryWatch = rune_linux_geometry_watch(window) }
        let attached = rune_linux_geometry_has_output(waylandGeometryWatch)
        var native = RuneLinuxChrome()
        rune_linux_chrome_read(window, &native)
        defer { rune_linux_chrome_release(&native) }
        guard native.valid else { return nil }
        var width: Int32 = 0, height: Int32 = 0, px: Int32 = 0, py: Int32 = 0
        rune_linux_size(window, &width, &height, &px, &py)
        return WindowGeometry(
            physicalSize: (UInt32(clamping: px), UInt32(clamping: py)),
            scaleFactor: width > 0 && px > 0 ? Double(px) / Double(width) : 1,
            hasOutput: attached >= 0 ? attached != 0 : rune_linux_is_shown(window),
            maximized: native.maximized, fullScreen: native.fullscreen
        )
    }

    private func announceWindow() {
        windowHooks.announce(handle)
        placementDelivery.announce(app: app, runtime: runtime, fallbackGeometry: waylandGeometry,
                                    sample: handle.placement)
    }

    /// A compositor may refuse a buffer between configure and swap. Poll a
    /// genuinely empty extent at the occlusion cadence, never every frame.
    private func retryDrawable(at now: Double, resized: Bool = false) -> Bool {
        guard cover.life.isCoveredBy(.surface) else { return false }
        // SDL may retain the old, nonzero extent through minimization.
        // A restore notification resumes acquisition, so a hidden window
        // does not need a retry deadline that could already be overdue.
        guard rune_linux_is_shown(window) else {
            surfaceBackoff.step(.lapsed)
            return false
        }
        let wall = RuneExecutionContext.hostUptime
        guard resized || !surfaceBackoff.waiting(now: wall) else { return false }
        if Self.size(of: window).occluded {
            if !surfaceBackoff.waiting(now: wall) {
                surfaceBackoff.step(.missed(.occluded, paced: false, now: wall))
            }
            return false
        }
        surfaceBackoff.step(.uncovered)
        _ = cover.setCover(.surface, on: false, runtime: runtime, at: now)
        inspection?.occluded = !cover.canDraw
        if cover.canDraw { frameCap.admitOnce() }
        return cover.canDraw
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
        let origin = WindowEvent.screenOrigin((x, y), primary: (primaryX, primaryY), scale: scale)
        runtime.setWindowOrigin(origin, at: now)
    }

    func now() -> Double {
        let wall = ProcessInfo.processInfo.systemUptime
        let elapsed = (wall - started) * timeScale
        return inspection?.nativeTime(elapsed, at: wall, scale: timeScale) ?? elapsed
    }

    private weak var displayRun: DesktopDisplayRun?

    func attachDisplays(_ displayRun: DesktopDisplayRun) {
        self.displayRun = displayRun
        displayRun.attach(app: app, runtime: runtime, now: { [weak self] in
            guard let self, self.running else { return nil }
            return self.now()
        }, redraw: { [weak self] in self?.requestPayloadDraw() })
    }

    func start() {
        inspection?.visible = app.windowOptionsValue.visible && !app.isWindowless
        inspection?.occluded = !cover.canDraw
        DesktopServices.connectLinuxHost(windowID: rune_linux_id(window))
        LinuxPortalParents.attach(rune_linux_id(window), appID: effectiveAppId(window: app.appIdValue,
                                                                           process: RuneAppIdentity.appId))
        if rune_linux_is_wayland() {
            waylandPointer = WaylandWindowPointer(display: LinuxLayerShellPlacementState.displayKey, windowID: rune_linux_id(window))
        }
        runtime.setGpuResourcesHosted(true)
        OpenGLWarmup.shared.reopen()
        if let renderer { OpenGLWarmup.shared.attach(renderer, app: app.sharedHandle.shared, wake: waker) }
        DesktopPopupRegistry.connect(handle, window: window, wake: waker)
        dragSource.open(windowID: rune_linux_id(window), runtime: runtime)
        if chrome.wayland { waylandDrops.ready(windowID: rune_linux_id(window), runtime: runtime, at: now()) }
        LinuxTransientHost.register(handle, window: window)
        linkLauncher.register(windowID: rune_linux_id(window))
        if let id = app.appIdValue { LinuxTaskbar.shared.register(UInt64(rune_linux_id(window)), appID: id) }
        // SDL allocates a host for event routing immediately, but on Wayland
        // the toplevel role (and its parent) must wait for the first reveal.
        let visible = app.windowOptionsValue.visible && !app.isWindowless
        if WindowResumeAction.resolve(launcher: false, openAtStart: true, visible: visible,
                                      wayland: rune_linux_is_wayland()) == .open {
            let queued = WindowOpenActivation.queued(visible: visible, shared: app.sharedHandle.shared,
                                                     handle: launchActivation)
            launchActivation = nil
            let token = visible ? LinuxWindowActivation.token(for: queued) : nil
            LinuxTransientHost.show(window, handle: handle, spec: app.transientSpec, show: visible)
            if visible { menu.attach(to: window) }
            if let token { activate(token: token) }
        }
        announceWindow()
        runtime.windowInputHooks?.scale = Double(runtime.windowScale())
    }

    func cancelSessionMenus() {
        menu.dismiss()
        popup.cancelAll(at: now())
        fileDialogPresenter.cancel(runtime: runtime, at: now())
    }

    func runSessionQuitHook() {
        guard !quitHookDelivered else { return }
        quitHookDelivered = true
        runtime.dispatchQuit(at: now())
    }

    func vanishForExit() {
        if running && !finished { unmap() }
    }

    func releaseSessionWindow() {
        windowHooks.release(handle, hasWindow: true)
    }

    func finish(deliverQuit: Bool = true) {
        guard !finished else { return }
        finished = true
        menu.detach()
        runtime.detachNetworkWatch()
        pressure = nil
        discardParkedRenderer(releasingWindow: true)
        LinuxWindowActivation.forget(rune_linux_id(window))
        activator.close()
        rune_linux_geometry_close(waylandGeometryWatch)
        waylandGeometryWatch = nil
        waylandFlash.close()
        waylandPointer?.hide()
        nativePointer.close(window: window)
        gpuLoss.disconnect()
        runtime.windowEffects.wayland.close()
        closesWindowGroup = nil
        presentation.close()
        runtime.discardPresentations()
        fileDialogPresenter.cancel(runtime: runtime, at: now())
        flushWaylandLinks()
        linkLauncher.unregister(windowID: rune_linux_id(window))
        DesktopPopupRegistry.disconnect(handle)
        runtime.setGpuResourcesHosted(false)
        // Notify `App.onWindowReleased` synchronously while the native window handle is still valid (#2970).
        windowHooks.release(handle, hasWindow: true)
        RuneStartup.started { try nativeTrace?.finish() }
        defer { runtime.cancelPreparedText() }
        LinuxWaylandAppDrag.close(windowID: rune_linux_id(window))
        waylandDrops.close(windowID: rune_linux_id(window), runtime: runtime, at: now())
        dragSource.close(runtime: runtime, at: now())
        LinuxTaskbar.shared.remove(UInt64(rune_linux_id(window)))
        if deliverQuit { runSessionQuitHook() }
        popup.cancelAll(at: now())
        AppMenuBridge.markRunning(app.sharedHandle.shared, running: false, headless: false)
        shortcuts.close()
        LinuxPortalParents.detach(rune_linux_id(window))
        DesktopServices.disconnectLinuxHost(windowID: rune_linux_id(window))
        waker.setCallback {}
        app.sharedHandle.shared.setVisible(false)
        keepAwakeHost?.close()
        handle.unbind()
        cpuBoot?.close()
        if let renderer {
            if !renderer.gpuTracker.isLost && rune_linux_make_current(window) { renderer.close() }
            else { renderer.gpuTracker.markCleanDrop(); renderer.abandon() }
        }
        gpuLease = nil
        runtime.closeFrameCaptureHost()
        runtime.presentShutdown()
        rune_linux_free_cursor(nativeCursor)
        nativeViews.detach()
        LinuxTransientHost.release(handle, window: window)
        rune_linux_close(window)
    }

    func turn(redraw: Bool) throws -> Int32 {
        guard running else { return 0 }
        // libdispatch and async Swift callbacks share this thread with SDL.
        _ = RunLoop.main.run(mode: .default, before: Date())
        let queued = MainQueueDispatcher.shared.drain() > 0
        let t = now()
        if gpuLoss.pollLoss() || renderingStopped {
            if gpuLoss.enterTeardown() {
                stopRendering(gpuLoss.reason ?? "The window's GPU is unavailable")
            }
            return drainStoppedWindow(at: t)
        }
        if let tracker = renderer?.gpuTracker, tracker.isLost {
            let error = LinuxGPUStartupError(description: tracker.lossReason ?? "OpenGL context lost", kind: .deviceLost)
            _ = recoverRenderer(error)
            if terminalGpuFailure { return drainStoppedWindow(at: t) }
        }
        renderer?.releaseTimerIfUnobserved(reports.obsFastPathTarget != nil) {
            rune_linux_make_current(window)
        }
        if pressure?.takeWarning() == true {
            let all = !rune_linux_is_shown(window) || !cover.canDraw
            let delivery = runtime.memoryWarning(all: all, launcher: false, at: t)
            finishRest(delivery, at: t)
            guard running, !finished, !requestedApplicationQuit else { return 0 }
        }
        let cpuWake = renderer == nil && cpuBoot != nil && rune_linux_cpu_take_frame_wake(window)
        let presentationWake = presentation.poll(runtime)
        DesktopServices.pumpLinuxHost()
        let nativeChanged = nativeViews.poll()
        if nativeChanged { settledFrame = nil }
        let popupWait = DesktopPopupRegistry.attachment(handle)?.pumpPopups() ?? Int32.max
        let primary = primaryReplies.take()
        for (target, text) in primary { runtime.queuePrimaryPaste(target: target, text: text) }
        if chrome.wayland {
            let id = rune_linux_id(window)
            waylandDrops.sync(windowID: id, runtime: runtime, at: t, wall: RuneExecutionContext.hostUptime)
            waylandDrops.take(windowID: id, runtime: runtime, shown: rune_linux_is_shown(window),
                              mods: lastMods, at: t)
        }
        let payloadChanged = LinuxWaylandAppDrag.take(
            windowID: rune_linux_id(window), runtime: runtime,
            visible: runtime.liveVisible && rune_linux_drag_target_visible(window), at: t
        ) || runtime.hasQueuedAppDragActions || runtime.hasAppDragPending
        dragSource.poll(runtime: runtime, at: t)
        linkLauncher.poll()
        let updatedPreferences = appearance.update(runtime)
        let appearanceChanged = chrome.update(window, app: app, runtime: runtime) || updatedPreferences
        let replayed = windowScript?.pump(in: runtime, reports: reports) == true
        if replayed { settledFrame = nil }
        let accessibilityChanged = accessibility.pump(runtime: runtime, at: t) {
            if inspection?.backgroundLocked != true { reveal(.open) }
        }
        menu.pollNative()
        if runtime.hasPopup, menu.activeSection != nil { menu.dismiss() }
        menu.applyFocus(at: t)
        if inspection == nil { popup.refresh(at: t) }
        let shaderReady = renderer?.takeElementShaderRefresh() == true
        if shaderReady { settledFrame = nil }
        let appWoke = appWakeGate.takePending()
        let wasShown = appWoke && rune_linux_flash_shown(rune_linux_id(window))
        let appWake = QuietAppWake(
            producerOnly: appWoke && !queued && !cpuWake && !presentationWake && primary.isEmpty &&
                !appearanceChanged && !accessibilityChanged && !nativeChanged && app.compositorValue == nil,
            rested: settledFrame != nil && cover.canDraw && !retryingSwap && !firstFrame,
            clean: appWoke && runtime.quietAppEligible, x11: appWoke && rune_linux_is_x11())
        let compositor = appWoke ? app.compositorValue : nil
        runtime.prepareOffscreenInput(compositor, at: t)
        shortcuts.drain()
        _ = runtime.takeHoldFrame()
        let log = appWoke ? LiveFrameLog.current : nil
        let began = log == nil ? 0 : RuneExecutionContext.uptimeNanoseconds
        let requests = shortcuts.withReceiving { app.sharedHandle.shared.applyStateUpdates(to: runtime, at: t) }
        log?.wake(start: began)
        let updateHold = !requests.orderedUpdates.isEmpty &&
            runtime.armInputHold(canHold: canHoldInputFrame && requests.pollOnly)
        menu.refresh()
        if requests.showsWindow, !requests.quit, !requests.relaunch, !terminalGpuFailure,
           appWoke || requests.woken, !rune_linux_is_shown(window) {
            guard runtime.pollHiddenBeforeShow(at: t, applyShell: {
                applyShell(at: t)
                return running && !finished
            }) else { return 0 }
        }
        apply(requests, at: t)
        guard running else { return 0 }
        let recoveredDrawable = retryDrawable(at: t)
        var attached = false
        if cover.canDraw && renderer == nil && (hiddenBackend == nil || rune_linux_is_shown(window)) {
            if let backend = hiddenBackend { reopenGraphics(backend) }
            do {
                let wasProbing = cpuBoot?.awaitingFirstGPUFrame == true
                if let cpuBoot,
                   let candidate = try cpuBoot.takeGPU(vsync: app.vsyncEnabled, atlas: runtime.textSystem.glyphAtlas) {
                    installRenderer(candidate)
                    attached = true
                } else if replacingDirectContext {
                    attached = replaceDirectContext()
                }
                if renderer == nil && wasProbing && cpuBoot?.awaitingFirstGPUFrame == false {
                    // The hardware probe may have deferred a software adapter.
                    // Retry on CPU even if no view read the renderer tier.
                    attached = true
                }
                if renderer == nil, let tier = cpuBoot?.cpuTier, runtime.setRenderTier(tier) {
                    // Idle software deferral settles the window on CPU. A view
                    // may now opt out of effects before a GPU is ever needed.
                    settledFrame = nil
                    waker.wake()
                }
            } catch let error as LinuxGPUStartupError {
                gpuLoss.latch(error.kind, reason: error.description)
                stopRendering(error.description)
            }
            if terminalGpuFailure { return drainStoppedWindow(at: t) }
            if renderer == nil && (replacingDirectContext || cpuBoot?.cpuRetired == true) {
                // A Wayland swap chain may own a sync object even if it never
                // presented. Shell messages still run during surface backoff.
                _ = runtime.pollHidden()
                applyShell(at: t)
                return 100
            }
        }
        if let renderer, OpenGLWarmup.shared.pending(renderer) {
            guard rune_linux_make_current(window) else {
                renderer.gpuTracker.markLost(reason: "OpenGL activation failed during GPU warm-up")
                return 0
            }
            OpenGLWarmup.shared.drain(renderer)
            if renderer.gpuTracker.isLost || gpuLoss.failed { return 0 }
        }
        let offscreen = runtime.runOffscreenTurn(
            compositor,
            gpu: renderer.flatMap { rune_linux_make_current(window) ? OffscreenGPU($0) : nil },
            invalidate: {
                settledFrame = nil
                renderer?.releaseDamageCopy()
            },
            applyShell: { applyShell(at: t) }
        )
        guard running, !finished else { return 0 }
        runtime.applyDesktopWindowEffects(window, handle: handle, at: t, shown: runtime.liveVisible, painting: cover.canDraw)
        stepRest(.woke(now: ProcessInfo.processInfo.systemUptime), at: t)
        guard running, !finished else { return 0 }
        let quietUpdate = appWoke && !queued && offscreen?.redraw != true && !appWakeGate.isPending &&
            runtime.keepResting(after: requests, at: t, compositorAnimating: app.compositorValue?.isAnimating == true)
        // A hidden desktop window still drains its inbox. A minimized one
        // is shown but covered, so its assistive tree stays up to date. SDL
        // can publish the new flags before the associated window event.
        let appWork: WakeWork
        if appWoke {
            let shown = rune_linux_flash_shown(rune_linux_id(window))
            let facts = WakeFacts(window: running, visible: shown, wasShown: wasShown,
                                  changed: requests.changedByUpdates, quiet: quietUpdate, covered: !cover.canDraw)
            let source: (any HiddenFrameSource)? = didNotifyReady && !requests.showsWindow ? runtime : nil
            appWork = WakeWork.forProducer(facts, source: source, at: t) { !rune_linux_is_shown(window) }.work
            if appWork == .coveredFrame && cover.canDraw {
                _ = cover.setOccluded(true, runtime: runtime, at: t)
            }
        } else {
            appWork = .nothing
        }
        let hiddenPoll = appWoke && !quietUpdate && appWork == .nothing && didNotifyReady
        if hiddenPoll { runtime.releaseInputHold() }
        if quietUpdate || hiddenPoll {
            let previous = nextFrame
            scheduleWindowWake(at: t)
            if let previous { nextFrame = min(previous, nextFrame ?? previous) }
        }
        let requested = (nativeChanged || recoveredDrawable || replayed || shaderReady || attached || cpuWake
                         || rune_linux_float_ready(window)
                         || inspection?.redraw == true || offscreen?.redraw == true) && cover.canDraw
        let wall = RuneExecutionContext.hostUptime
        let deferredDue = frameCap.takeDue(wall)
        let hadHold = runtime.sync2921.inputDispatch.hold.isHolding
        if hadHold && (requested || !cover.canDraw || payloadChanged || !primary.isEmpty ||
            appearanceChanged || accessibilityChanged || runtime.livePending ||
            (!updateHold && !quietUpdate && (queued || appWoke || !requests.isEmpty))) {
            runtime.releaseInputHold()
        }
        let inputDelay = runtime.inputHoldRemaining(at: wall)
        let released = hadHold && inputDelay == nil
        // A configure or exposure cannot re-present a GPU-only scene until
        // the first renderer arrives. Keep its dirty state and fold it into
        // the attach redraw. Producers, input and scheduled polls still run.
        var framed = false
        let emptyExposure = firstFrame && cpuBoot?.awaitingFirstGPUFrame == true && inspection == nil
            && !runtime.hasPendingInput && !runtime.hasPendingActions && !runtime.livePending
        if inputDelay == nil && (released || deferredDue || requested ||
            ((redraw || runtime.isStale && cover.canDraw) && !emptyExposure) || (appWoke && (appWork != .nothing || !didNotifyReady)) || queued ||
            presentationWake || payloadChanged || !primary.isEmpty || appearanceChanged ||
            accessibilityChanged || nextFrame.map({ $0 <= t }) == true) {
            if !cover.canDraw || inspection != nil { frameCap.resetTiming() }
            if redrawState.step(.ask(wall), cap: &frameCap) == .request {
                _ = redrawState.step(.paint)
                defer { _ = redrawState.step(.painted) }
                if cover.canDraw && renderer != nil && !rune_linux_make_current(window) {
                    let error = LinuxHostError("Activating the SDL OpenGL context")
                    guard recoverRenderer(error) else { throw error }
                    return 0
                }
                let frameTime = inspection?.nativeTime(t, at: wall, scale: timeScale, frame: cover.canDraw)
                let wake: DesktopFrameWake
                if deferredDue || requested || presentationWake || payloadChanged || !primary.isEmpty || appearanceChanged || accessibilityChanged {
                    wake = .redraw
                } else if !redraw && !queued && nextFrame.map({ $0 <= t }) == true {
                    wake = .timer
                } else {
                    wake = appWake.admit(.app, pollOnly: requests.pollOnly,
                                          pending: appWakeGate.isPending,
                                          clean: appWake.armed && runtime.quietAppEligible)
                }
                framed = true
                do { try draw(renderer, at: frameTime ?? t, wake: wake) }
                catch let error as LinuxGPUStartupError {
                    gpuLoss.latch(error.kind, reason: error.description)
                    stopRendering(error.description)
                    return drainStoppedWindow(at: t)
                } catch {
                    guard recoverRenderer(error) else { throw error }
                }
            } else if let deadline = frameCap.deadline(wall) {
                nextFrame = (deadline - started) * timeScale
            }
        }
        if !framed { finishColdTrim(framed: false) }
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
        // Same-size configures, minimized windows, and frames skipped by
        // the cap must release the WM even when they never reach swap.
        syncResize(.turnFinished)
        if resizeSync != .idle { return 0 }
        // AppHandle, Live, native input, and AT-SPI wake SDL directly. Service external
        // Foundation main-queue work even if the window rests indefinitely.
        let frameWait = inputDelay.map { ($0 * 1000).rounded(.up) } ??
            nextFrame.map { (($0 - now()) / timeScale * 1000).rounded(.up) } ?? 100
        let restWait = windowRest.deadline.map { (($0 - ProcessInfo.processInfo.systemUptime) * 1000).rounded(.up) } ?? 100
        var wait = max(0, min(100, frameWait, restWait))
        if chrome.wayland {
            let wall = RuneExecutionContext.hostUptime
            waylandDrops.sync(windowID: rune_linux_id(window), runtime: runtime, at: t, wall: wall)
            if let due = waylandDrops.binding.deadline {
                wait = max(0, min(wait, ((due - wall) * 1000).rounded(.up)))
            }
        }
        if cover.life.isCoveredBy(.surface), let due = surfaceBackoff.deadline {
            wait = max(0, min(wait, ((due - RuneExecutionContext.hostUptime) * 1000).rounded(.up)))
        }
        if cover.canDraw, let phase = cpuBoot?.phase {
            let now = ProcessInfo.processInfo.systemUptime
            if let due = LinuxCpuHandover.handoverDeadline(phase: phase, now: now) {
                wait = min(wait, ((due - now) * 1000).rounded(.up))
            }
        }
        if LinuxWaylandFileDrops.pending(windowID: rune_linux_id(window))
            || (runtime.isAppDragging() && DesktopShortcutDriver.usesWayland) {
            wait = min(4, wait)
        }
        if presentation.pending || runtime.windowEffects.moving { wait = min(8, wait) }
        if let renderer, renderer.needsSurfaceCompletionPoll || renderer.hasSubtreeReadbacks {
            guard rune_linux_make_current(window) else {
                let error = LinuxHostError("Polling the SDL OpenGL context")
                guard recoverRenderer(error) else { throw error }
                return 0
            }
            if renderer.pollSurfaceCompletions() { wait = min(4, wait) }
            if renderer.pollSubtreeReadbacks() { wait = min(4, wait) }
            if runtime.hasCaptureAnswers { nextFrame = now(); wait = 0 }
        }
        if inspection == nil && runtime.hasPopup && !popup.isOpen && cover.canDraw { return 0 }
        let hostWait = dragSource.active || linkLauncher.hasPending ? min(8, Int32(wait)) : Int32(wait)
        return min(hostWait, popupWait, windowScript?.delayMilliseconds() ?? Int32.max)
    }

    private func installRenderer(_ device: PortableGLRenderer) {
        renderer = device
        surfaceGeneration.invalidate()
        OpenGLWarmup.shared.attach(device, app: app.sharedHandle.shared, wake: waker)
        gpuLoss.attach(to: device.gpuTracker, shared: app.sharedHandle.shared, handle: handle, waker: waker)
        runtime.installGpuTier(device.adapter)
        runtime.setGpuResourcesHosted(true)
        runtime.markNeedsCommit(settle: true)
        settledFrame = nil
        recoveryAwaitingPresent = true
        handle.setFailure(nil)
        app.sharedHandle.shared.setWindowError(nil)
    }

    private func releaseRenderer(allowPark: Bool = false) {
        guard let device = renderer else { return }
        gpuLoss.disconnect()
        let active = !device.gpuTracker.isLost && rune_linux_make_current(window)
        runtime.clearGpuLoss(active ? device : nil, handle: handle,
                             lostEpoch: device.gpuTracker.isLost ? device.compositorDeviceKey.rawValue : nil)
        app.compositorValue?.releaseGpu()
        if active, allowPark, let parked = ParkedWindowRenderer(
            device, supported: !runtime.nativeOverlay, terminal: terminalGpuFailure
        ) {
            parkedRenderer = parked
        } else if active { device.close() }
        else { device.gpuTracker.markCleanDrop(); device.abandon() }
        self.renderer = nil
        gpuLease = nil
        presentation.close()
        surfaceGeneration.invalidate()
        retryingSwap = false
        settledFrame = nil
        nextFrame = now()
    }

    /// Route handle, accessibility and transaction reveals through the same
    /// deferred role and transient attachment path. A request to focus an
    /// already suspended Wayland window is not an exposure notification.
    func reveal(_ action: WindowReveal, token: String? = nil) {
        let mapped = rune_linux_is_shown(window)
        let found = mapped ? WindowFound.forWindow(cover.life, minimized: false,
                                                    wayland: rune_linux_is_wayland()) : .hidden(minimized: false)
        if found == .shownSuspended {
            cover.keepSystemCover(runtime: runtime, at: now())
        } else {
            frameCap.admitOnce()
            if !mapped {
                waylandFlash.shown()
                settledFrame = nil
                surfaceGeneration.invalidate()
                LinuxTransientHost.show(window, handle: handle, spec: app.transientSpec, show: true)
                menu.attach(to: window)
            }
        }
        rune_linux_restore_if_minimized(window)
        if action == .open { activate(token: LinuxWindowActivation.token(for: token)) }
    }

    func focusShown() {
        guard inspection?.backgroundLocked != true, rune_linux_flash_shown(rune_linux_id(window)) else { return }
        rune_linux_restore_if_minimized(window)
        activate(token: nil)
    }

    private func activate(token: String?) {
        guard inspection?.backgroundLocked != true, !terminalGpuFailure else { return }
        if !rune_linux_is_wayland() {
            rune_linux_activate(window, token)
            return
        }
        let id = rune_linux_id(window)
        let appID = effectiveAppId(window: app.appIdValue, process: RuneAppIdentity.appId)
        if !activator.request(window: id, source: LinuxWindowActivation.source ?? id, token: token,
                              appID: appID, now: RuneExecutionContext.hostUptime) {
            rune_linux_flash(window, true)
        }
    }

    private func flushWaylandLinks() {
        guard inspection == nil else { return }
        runtime.flushWaylandLinks(using: linkLauncher, allowReplies: running && !finished && !terminalGpuFailure)
    }

    private func unmap() {
        menu.detach()
        LinuxWindowActivation.forget(rune_linux_id(window))
        activator.cancel()
        flushWaylandLinks()
        waylandFlash.unmap()
        LinuxPortalParents.hide(rune_linux_id(window))
        nativeViews.hide()
        LinuxTransientHost.hide(window, handle: handle, spec: app.transientSpec)
        if chrome.wayland { chrome.invalidate() }
        rune_linux_hide(window)
    }

    /// Release only for an actual close/hide. Minimizing or temporarily
    /// covering a window keeps the existing surface and renderer alive.
    func hide(at time: Double) {
        unmap()
        stepRest(.unseen, at: time)
        guard app.releasesGpuWhenClosed else {
            if !ImageResidency.gpuBudgetActive() { runtime.dropImages() }
            return
        }
        guard hiddenBackend == nil,
              !terminalGpuFailure, !gpuLoss.terminal.hasLiveTexture else { return }
        _ = cover.setOccluded(true, runtime: runtime, at: time)
        windowHooks.release(handle, hasWindow: true)
        let sharedMemory = cpuBoot != nil || canRecoverOnCPU
        if renderer == nil {
            gpuLoss.disconnect()
            runtime.clearGpuLoss(nil, handle: handle, lostEpoch: nil)
            presentation.close()
        }
        releaseRenderer(allowPark: true)
        cpuBoot?.close()
        cpuBoot = nil
        if sharedMemory {
            hiddenBackend = .sharedMemory(canPaintCPU: parkedRenderer == nil && rune_linux_revive_cpu(window),
                                          fallback: !canRecoverOnCPU)
        } else {
            if parkedRenderer == nil { rune_linux_release_gl(window) }
            hiddenBackend = .direct
        }
        settledFrame = nil
        runtime.setGpuResourcesHosted(false)
        runtime.setCaptureHosted(false)
        runtime.setRenderTier(nil)
        runtime.releaseHidden()
        if let parkedRenderer {
            runtime.publishGpuSnapshots(parkedRenderer.renderer.gpuResourceUsage(windowID: runtime.runtimeId))
        }
    }

    func reconcileParkedGpu() {
        if let parkedRenderer, !parkedRenderer.reusable { discardParkedRenderer() }
    }

    private func discardParkedRenderer(releasingWindow: Bool = false) {
        guard let parked = parkedRenderer else { return }
        parkedRenderer = nil
        parked.discard(current: rune_linux_make_current(window))
        runtime.setGpuResourcesHosted(false)
        guard !releasingWindow else { return }
        if case .sharedMemory(_, let fallback) = hiddenBackend {
            hiddenBackend = .sharedMemory(canPaintCPU: rune_linux_revive_cpu(window), fallback: fallback)
        } else {
            rune_linux_release_gl(window)
        }
    }

    private func reopenGraphics(_ backend: HiddenBackend) {
        if let parked = parkedRenderer {
            if parked.reusable && rune_linux_make_current(window) {
                self.parkedRenderer = nil
                hiddenBackend = nil
                gpuLease = LinuxGPUWindowLease(parked.renderer.adapter)
                installRenderer(parked.renderer)
                announceWindow()
                surfaceMeter.configured()
                nextFrame = now()
                return
            }
            discardParkedRenderer()
        }
        let backend = hiddenBackend ?? backend
        hiddenBackend = nil
        switch backend {
        case .direct:
            replacingDirectContext = true
            reopeningDirectContext = true
        case .sharedMemory(let canPaintCPU, let fallback):
            let cpu = LinuxCPUWindow(
                window: window, mode: app.cpuFirstMode.effective(), policy: GpuAdapterPicker.envPolicy(),
                lossPolicy: gpuLoss.policy, wake: waker, atlas: runtime.textSystem.glyphAtlas,
                fallback: fallback, key: handle.key
            )
            cpuBoot = cpu
            cpu.reopen(canPaintCPU: canPaintCPU)
            if canPaintCPU { runtime.installCpuTier(cpu.cpuTier) }
        }
        announceWindow()
        runtime.setGpuResourcesHosted(true)
        runtime.markNeedsCommit(settle: true)
        nextFrame = now()
    }

    private func stopRendering(_ reason: String, reported: Bool = false) {
        guard !renderingStopped else { return }
        renderingStopped = true
        LinuxWindowActivation.forget(rune_linux_id(window))
        activator.cancel()
        flushWaylandLinks()
        let failedWhileOpen = gpuLoss.policy == .terminal && gpuLoss.failed && rune_linux_is_shown(window)
        let t = now()
        runtime.windDownTerminalGpu(reason)
        lastMods = .none
        menuConsumedKeys.removeAll()
        suppressText = false
        hostImeSync.clear()
        reports.clearInput()
        nativePointer.sync(runtime, window: window, focused: false)
        cancelTouch(at: t)
        popup.cancelAll(at: t)
        dropPaths.removeAll()
        dropText = nil
        frameCap.resetTiming()
        pollPace.step(.reset)
        surfaceBackoff.step(.lapsed)
        releaseRenderer()
        cpuBoot?.close()
        cpuBoot = nil
        runtime.setGpuResourcesHosted(false)
        runtime.setCaptureHosted(false)
        surfaceMeter.setPacing(.failed(-1))
        handle.setFailure(reason)
        app.sharedHandle.shared.setWindowError(reason)
        // A terminal loss keeps the last presented picture and native
        // close affordances. Exhausting recovery still withdraws the window.
        if !failedWhileOpen {
            handle.updateVisibility(false)
            app.sharedHandle.shared.setVisible(false)
            unmap()
        }
        nextFrame = nil
        if !reported { Diagnostic.emit(.gpu, .fatal, .gpuSurfaceGiveUp, window: handle.key, message: reason) }
    }

    /// A terminal GPU loss leaves the application and its other windows
    /// alive. Close, quit and app messages must still reach this window.
    private func drainStoppedWindow(at time: Double) -> Int32 {
        _ = appWakeGate.takePending()
        shortcuts.drain()
        let requests = shortcuts.withReceiving { app.sharedHandle.shared.applyStateUpdates(to: runtime, at: time) }
        apply(requests, at: time)
        if running {
            _ = runtime.pollHidden()
            applyShell(at: time)
        }
        return running ? 100 : 0
    }

    private func recoverRenderer(_ error: any Error) -> Bool {
        guard let device = renderer else { return false }
        let reason = String(describing: error)
        // A rejected user draw is not evidence that an SDL context died.
        if error is LinuxHostError { device.gpuTracker.markLost(reason: reason) }
        if gpuLoss.policy == .terminal {
            gpuLoss.latch(.surfaceFailed, reason: reason)
            if gpuLoss.enterTeardown() { stopRendering(gpuLoss.reason ?? reason) }
            return true
        }
        guard device.gpuTracker.isLost || cpuBoot != nil else { return false }
        releaseRenderer()
        if canRecoverOnCPU {
            let cpu = cpuBoot ?? LinuxCPUWindow(
                window: window, mode: app.cpuFirstMode.effective(), policy: GpuAdapterPicker.envPolicy(),
                lossPolicy: gpuLoss.policy, wake: waker, atlas: runtime.textSystem.glyphAtlas, key: handle.key
            )
            cpuBoot = cpu
            do {
                try cpu.recover(error, atlas: runtime.textSystem.glyphAtlas)
                if !cpu.cpuRetired {
                    runtime.installCpuTier(cpu.cpuTier)
                    runtime.setCaptureHosted(false)
                }
            } catch { stopRendering(String(describing: error)) }
        } else {
            replacingDirectContext = true
        }
        waker.wake()
        return true
    }

    /// SDL chooses hardware or software when opening the context. There is
    /// no per-window Mesa override, so avoid changing the process environment
    /// while other windows and GPU workers are active.
    private func replaceDirectContext() -> Bool {
        let wall = ProcessInfo.processInfo.systemUptime
        var candidate: PortableGLRenderer?
        let result = directRecovery.step(at: wall, policy: GpuAdapterPicker.envPolicy(), software: false,
                                         window: handle.key, reopening: reopeningDirectContext) { _ in
            GpuEvents.starting()
            guard rune_linux_recreate_gl(window, app.vsyncEnabled) else {
                throw LinuxHostError("Reopening the SDL OpenGL context")
            }
            candidate = try PortableGLRenderer.forSurface(resolve: rune_linux_gl_proc, isGLES: false, signalStarting: false)
        }
        switch result {
        case .ready:
            guard let candidate else { return false }
            replacingDirectContext = false
            reopeningDirectContext = false
            installRenderer(candidate)
            gpuLease = LinuxGPUWindowLease(candidate.adapter)
            return true
        case .retry:
            break
        case .giveUp(let reason):
            stopRendering(reason, reported: true)
        }
        return false
    }

    func draw(_ renderer: PortableGLRenderer?, at now: Double, wake: DesktopFrameWake = .redraw) throws {
        defer {
            runtime.flushWindowHaptics(play: false)
            finishColdTrim(framed: true)
        }
        if cover.canDraw, rune_linux_float_paint(window) { chrome.invalidate() }
        if runtime.textSystem.needsSubpixelDetection() {
            runtime.setDetectedSubpixelOrder(SubpixelOrder.detectX11(window) ?? .systemOrder())
        }
        if cover.canDraw && !runtime.pollWindowWake(
            at: now, wake: wake, blocked: renderer == nil || inspection != nil || nativeTrace != nil ||
                appWakeGate.isPending || dragSource.active || runtime.hasPopup || retryingSwap,
            resting: settledFrame != nil && !firstFrame && !runtime.windowEffects.wayland.commitPending,
            compositorAnimating: { app.compositorValue?.isAnimating == true },
            flushShell: {
                applyShell(at: now)
                return running && !finished && runtime.liveVisible && cover.canDraw
            }
        ) {
            scheduleWindowWake(at: now)
            return
        }
        let attempt = FrameRedraw(reports, runtime: runtime, liveWindow: true)
        defer { attempt?.end() }
        // SDL's current flags take precedence over an earlier queued Expose.
        // A mapped CPU surface owing its contents can redraw through a cover,
        // but never while the native window is hidden or minimized.
        let canSubmit: Bool
        if renderer == nil, let cpuBoot {
            canSubmit = cpuBoot.canSubmit(cover.life, mapped: rune_linux_is_shown(window))
        } else { canSubmit = cover.canDraw }
        let size = canSubmit ? Self.size(of: window, current: surfaceGeneration.drawableSize,
            maxDim: renderer?.adapterLimits.maxTextureDimension2D ?? WindowDrawableSize.cpuMaxSurfaceDim) : nil
        if size?.occluded == true {
            surfaceBackoff.step(.missed(.occluded, paced: false, now: RuneExecutionContext.hostUptime))
            _ = cover.setCover(.surface, on: true, runtime: runtime, at: now)
            inspection?.occluded = true
        }
        if let size, !size.occluded {
            let paced = rune_linux_present_paced(window)
            surfaceMeter.redraw(paced: paced || !app.vsyncEnabled)
            windowFrame.resized(size.logical, scale: size.scale, runtime: runtime)
            chrome.update(window, app: app, runtime: runtime)
            let start = ProcessInfo.processInfo.systemUptime
            let commitsBefore = runtime.viewCommitCount
            nativeTrace?.begin(runtime, now: start, refreshHz: Double(rune_linux_refresh_hz(window)))
            runtime.setCaptureHosted(renderer != nil)
            attempt?.latchInput()
            let resting = renderer != nil && inspection == nil && nativeTrace == nil && app.compositorValue?.isAnimating != true &&
                !retryingSwap && !dragSource.active && !runtime.hasPopup
            let hold = !firstFrame && resting && wake == .timer && settledFrame?.comparable == true && runtime.canHoldPassiveShapes
            var frame = FrameStageEmitter.withStage(.runtime) {
                let gate = LoopGate(appWakePending: appWakeGate.isPending, tracing: nativeTrace != nil || inspection != nil,
                                    compositorAnimating: app.compositorValue?.isAnimating == true)
                guard let renderer else {
                    guard let cpuBoot else { return runtime.renderFrame(at: now) }
                    cpuBoot.prepareFrame(runtime)
                    return runtime.cpuHostFrame(cpuBoot, at: now, firstFrameReady: !firstFrame,
                        fullRepaint: !cpuBoot.canReuseFrame || retryingSwap || runtime.windowEffects.wayland.commitPending,
                        gate: gate, compositorDrawsOwn: app.compositorValue?.drawsOwnContent == true) {
                        runtime.renderFrame(at: now)
                    }
                }
                return runtime.retainedHostFrame(
                    renderer, at: now, refreshHz: runtime.presentBridge == nil ? nil : Double(rune_linux_refresh_hz(window)),
                    gate: gate, compositorDrawsOwn: app.compositorValue?.drawsOwnContent == true,
                    hasAlpha: runtime.windowEffects.transparent
                ) {
                    if hold {
                        return runtime.withPassiveShapeMode(.hold) {
                            renderer.frame(runtime, at: now, asynchronousSubtrees: true)
                        }
                    }
                    return renderer.frame(runtime, at: now, asynchronousSubtrees: true)
                }
            }
            defer { if runtime.retainedHostSubmission != nil { runtime.abortRetainedHostDraw() } }
            if WindowLoopMiss.configured.forced(frame) {
                settledFrame = nil
                recordSurfaceMiss(.timeout, meter: surfaceMeter, skipOccludedFailure: false)
                attempt?.missed(.timeout)
                scheduleWindowWake(at: now)
                // This frame never swapped, so the driver will not pace us.
                if (nextFrame ?? now) <= now {
                    nextFrame = now + timeScale * WindowPacingConstants.timeoutRetry
                }
                return
            }
            // The commit can change height or hide controls. Publish the new
            // insets now so the next view sees them without another resize.
            chrome.update(window, app: app, runtime: runtime)
            let transparent = runtime.windowEffects.transparent
            let radius = contentCornerRadiusPx
            let alpha = SurfaceCompositeAlphaMode.window(
                transparent: transparent, clientFrame: radius > 0,
                supported: SurfaceTranslucency.mode(
                    supported: renderer != nil || rune_linux_cpu_has_alpha(window) ? [.preMultiplied] : [],
                    backend: .gl, windows: false))
            let swap = surfaceGeneration.stage(width: frame.width, height: frame.height,
                                               srgb: frame.srgbBlend, recreated: retryingSwap)
            let surface = PresentedSurface(swap: swap, hasAlpha: transparent && alpha.isTranslucent,
                                           corners: radius, alphaMode: alpha.presentation)
            let refresh = Double(rune_linux_refresh_hz(window))
            func snapshot(_ input: RenderFrame) -> DesktopRestingFrame? {
                guard resting else { return nil }
                return runtime.desktopRestingFrame(input, surface: surface, composed: app.compositorValue != nil)
            }
            var candidate = snapshot(frame)
            if !firstFrame, let candidate, candidate.unchanged(since: settledFrame), !appWakeGate.isPending,
               !runtime.windowEffects.wayland.commitPending, runtime.canReuseWindowFrame(frame, wake: wake) {
                candidate.restoreUnchangedUpload(since: settledFrame)
                nativeViews.sync(runtime, in: window, scale: runtime.windowScale())
                attempt?.unchanged(presentsAt: nil)
                surfaceMeter.setPacing(.idle)
                syncCursor()
                syncIme()
                runtime.desktopAccessibilityTurn(.unchanged, reports: reports) {
                    accessibility.update(runtime: runtime, windowX: windowX, windowY: windowY)
                    return false
                }
                scheduleWindowWake(at: now)
                return
            }
            settledFrame = nil
            if hold, let promoted = renderer?.promotePassiveShapes(runtime) {
                frame = promoted
                candidate = snapshot(promoted)
            }
            surfaceRevisions.capture(frame.surfaces)
            let updated = ProcessInfo.processInfo.systemUptime
            let drawCount: Int
            let compositorActivity = frame.compositorActivity(app.compositorValue)
            if let renderer {
                renderer.beginFrameTelemetry(attempt, width: frame.width, height: frame.height,
                                             forcedWhole: compositorActivity.wholeReason,
                                             postPasses: radius > 0,
                                             meta: renderer.gpuFrameMeta(paced: paced, frameLatency: app.frameLatencyValue ?? 2))
                drawCount = try FrameStageEmitter.withStage(.encode) {
                    try renderer.draw(frame, compositor: app.compositorValue, runtime: runtime,
                                      at: now, updateMilliseconds: (updated - start) * 1000, activity: compositorActivity)
                }
                if radius > 0 {
                    try renderer.maskBottomCorners(width: frame.width, height: frame.height,
                                                   radius: radius, srgbBlend: frame.srgbBlend)
                }
                renderer.resolveGpuTimer()
                cpuBoot?.checkDrift(frame)
                if runtime.hasPendingFrameCaptures { runtime.inspectPresentedGL(frame) }
            } else if let cpuBoot {
                if runtime.windowEffects.wayland.commitPending { cpuBoot.exposed() }
                let paint = try FrameStageEmitter.withStage(.encode) {
                    try cpuBoot.paint(frame, runtime: runtime, radius: radius)
                }
                switch paint {
                case .changed: drawCount = 1
                case .unchanged, .waiting, .busy:
                    if paint == .unchanged {
                        nativeViews.sync(runtime, in: window, scale: runtime.windowScale())
                        attempt?.unchanged(presentsAt: nil)
                        surfaceMeter.setPacing(.idle)
                    } else {
                        attempt?.close()
                        reports.skipped(.surface)
                    }
                    if runtime.serviceGpuResources(renderer, at: now) { waker.wake() }
                    syncCursor()
                    syncIme()
                    runtime.desktopAccessibilityTurn(paint == .unchanged ? .unchanged : .skipped, reports: reports) {
                        accessibility.update(runtime: runtime, windowX: windowX, windowY: windowY)
                        return false
                    }
                    scheduleWindowWake(at: now)
                    if paint == .busy {
                        let retry = now + timeScale / (refresh > 0 ? refresh : 60)
                        nextFrame = min(nextFrame ?? retry, retry)
                    }
                    return
                }
            } else {
                throw LinuxHostError("Missing window renderer")
            }
            dragSource.beginAfterDrawing(runtime: runtime, at: now, scale: size.scale,
                                         pixelWidth: frame.width, pixelHeight: frame.height)
            runtime.windowEffects.wayland.preparePresent(frame, scale: size.scale, overlay: runtime.nativeOverlay,
                                                        bottomCornerRadiusPoints: radius / size.scale)
            if renderer == nil, inspection == nil, runtime.isAnimating || nativeTrace?.keepsDrawing == true {
                _ = rune_linux_cpu_request_frame(window)
            }
            let feedback = presentation.prepare(runtime, reports: reports) {
                rune_linux_presentation_open(rune_linux_id(window))
            }
            let presented = FrameStageEmitter.withStage(.present) {
                if renderer != nil { return rune_linux_present(window) }
                return cpuBoot?.present(mask: maskCpuCorners) == true
            }
            guard presented else {
                surfaceGeneration.failed()
                let error = LinuxHostError("Presenting the SDL OpenGL window")
                if let renderer {
                    runtime.retainedPresentDeviceLost(renderer)
                    surfaceMeter.failed(.outdated)
                } else { surfaceMeter.skipped() }
                presentation.close()
                runtime.discardPresentations()
                attempt?.close()
                reports.skipped(.surface)
                if renderer != nil && retryingSwap { throw error }
                retryingSwap = true
                let hz = rune_linux_refresh_hz(window)
                nextFrame = now + timeScale / Double(hz > 0 ? hz : 60)
                return
            }
            let submitted = ProcessInfo.processInfo.systemUptime
            nativeViews.sync(runtime, in: window, scale: runtime.windowScale())
            LaunchMarks.framePresented()
            runtime.windowEffects.wayland.didPresent()
            let newerSurface = surfaceRevisions.advanced(frame.surfaces)
            if newerSurface { waker.wake() }
            settledFrame = newerSurface || self.renderer?.asyncPipelinesPending == true ? nil
                : candidate?.submitted(runtime, compositorAnimating: app.compositorValue?.isAnimating == true)
            if settledFrame != nil { renderer?.trimUnusedSurfaces() }
            frameCap.notePresented(frameStart: start, submitted: submitted)
            presentation.submitted(feedback, runtime: runtime, frameSeq: reports.nextSeq)
            inspection?.presented(at: submitted)
            syncResize(.presented)
            if surfaceGeneration.presented() { surfaceMeter.configured() }
            surfaceBackoff.step(.presented)
            retryingSwap = false
            if let renderer {
                if let cpuBoot {
                    cpuBoot.didHandOver()
                    self.cpuBoot = nil
                    gpuLease = LinuxGPUWindowLease(renderer.adapter)
                }
                directRecovery.presented()
                if recoveryAwaitingPresent {
                    recoveryAwaitingPresent = false
                    if !firstFrame { GpuEvents.presented() }
                    Diagnostic.resetCode(.gpuDeviceLost)
                    Diagnostic.resetCode(.gpuSurfaceReplaceRetry)
                }
                runtime.recordPresentedDamage(compositorActivity.active ? nil : renderer.presentedDamageRects())
            } else if let cpuBoot {
                runtime.cpuPaintOwners?.didPresent()
                runtime.recordPresentedDamage(cpuBoot.rects.map {
                    SIMD4<UInt32>($0[0], $0[1], $0[2] - $0[0], $0[3] - $0[1])
                })
            }
            windowScript?.start()
            runtime.interactionSubmitted(at: submitted)
            if runtime.serviceGpuResources(renderer, at: now) { waker.wake() }
            nativeTrace?.submitted(runtime, at: submitted, started: start,
                                   target: nil, sequence: nil, continuous: nextFrame != nil)
            surfaceMeter.presented()
            let active = runtime.isAnimating || app.compositorValue?.isAnimating == true
            let presentMode: WindowPresentMode = paced ? .autoVsync : .autoNoVsync
            surfaceMeter.setPacing(presentMode.pacing(moving: active))
            app.devStatsReceiver?(surfaceMeter.currentStats())
            windowRest.step(.drew(now: submitted, lowMemory: MemoryPressureWatch.shared.lowMemory))
            attempt?.finish(runtime, renderer: renderer)
            if reports.needsRecord {
                let refresh = rune_linux_refresh_hz(window)
                reports.record(FrameEncoded(
                    outcome: .drawn, frameMs: (submitted - start) * 1000,
                    updateMs: (updated - start) * 1000, encodeMs: (submitted - updated) * 1000,
                    committed: runtime.viewCommitCount != commitsBefore, primitives: frame.instances.count,
                    glyphs: frame.instances.reduce(0) { $0 + ($1.params.y == KIND_GLYPH ? 1 : 0) },
                    animating: runtime.isAnimating, compositorAnimating: app.compositorValue?.isAnimating ?? false,
                    drawCount: drawCount, compositorSummary: app.compositorValue?.summary(), at: submitted,
                    window: handle.key, started: start, refreshHz: refresh > 0 ? Double(refresh) : nil,
                    presentReturned: submitted))
                if reports.hasPendingDrawn(at: now) {
                    _ = runtime.updateIf(at: now) { state, tx in reports.flush(state: &state, tx: &tx, at: now) }
                }
            }
            reports.inspect(runtime)
            if firstFrame {
                if let renderer {
                    renderer.finishFirstWindowFrame()
                    GpuEvents.presented()
                }
                ReadySignal.ready()
                firstFrame = false
                handle.setReady(true)
            }
            syncCursor()
            syncIme()
        } else {
            settledFrame = nil
            surfaceMeter.setPacing(.idle)
            surfaceMeter.skipped()
            _ = cover.step(runtime, at: now)
            attempt?.close()
            reports.skipped(.covered)
        }
        if !didNotifyReady {
            didNotifyReady = true
            // The first covered wake starts application work too. Keep
            // WindowHandle.isReady false until we actually draw pixels.
            app.onReadyHook?(handle)
        }
        let drawn = size.map { !$0.occluded } ?? false
        runtime.desktopAccessibilityTurn(drawn ? .drawn : .skipped, reports: reports) {
            if drawn { accessibility.afterFirstFrame() }
            accessibility.update(runtime: runtime, windowX: windowX, windowY: windowY)
            return false
        }
        if nativeTrace?.reachedLimit == true {
            try nativeTrace?.finish()
            requestedApplicationQuit = true
            return
        }
        scheduleWindowWake(at: now)
    }

    private func scheduleWindowWake(at now: Double) {
        runtime.schedulePendingWakes(from: now)
        if cover.canDraw && runtime.hasCaptureAnswers {
            nextFrame = now
            return
        }
        if inspection?.clock.mode == .virtual {
            nextFrame = nil
            return
        }
        if inspection == nil {
            nextFrame = pollPace.wake(runtime, after: runtime.currentTime, active: cover.canDraw,
                                      wall: RuneExecutionContext.hostUptime, started: started, scale: timeScale) {
                rune_linux_refresh_hz(window)
            }
        } else {
            nextFrame = runtime.nextWakeDeadline(after: runtime.currentTime)
        }
        if cover.canDraw && (runtime.isAnimating || app.compositorValue?.isAnimating == true || nativeTrace?.keepsDrawing == true) {
            // A synchronized GL swap paces the active window. A second timer would cap
            // high-refresh displays and can skip vblanks when a frame finishes late.
            let waitsForCallback = renderer == nil && LinuxCpuHandover.nextCpuFrame(
                idle: false, paced: rune_linux_cpu_frame_pending(window)) == .requestRedraw
            if !waitsForCallback {
                var deadline = now
                if !rune_linux_present_paced(window) {
                    let refresh = rune_linux_refresh_hz(window)
                    deadline += timeScale / Double(refresh > 0 ? refresh : 60)
                }
                nextFrame = min(nextFrame ?? .infinity, deadline)
            }
        }
        if cover.canDraw && inspection == nil {
            nextFrame = frameCap.pacedDeadline(runtime: runtime, proposed: nextFrame, wall: RuneExecutionContext.hostUptime,
                                               started: started, scale: timeScale)
        }
    }

    private func syncIme() {
        let wasEnabled = hostImeSync.isEnabled
        let imeArea = runtime.imeCursorArea ?? runtime.imeArea
        let imeStep = hostImeSync.sync(runtime, area: imeArea, focused: runtime.windowFocused,
                                       scale: runtime.pixelScale)
        for op in LayerShellTextInput.imeOps(wasEnabled: wasEnabled, step: imeStep) {
            switch op {
            case .setCursorArea(let area) where area.count == 4:
                let rect = runtime.toWindow(area)
                rune_linux_set_ime_rect(Self.coordinate(rect[0]), Self.coordinate(rect[1]), nativeDimension(rect[2]), nativeDimension(rect[3]))
            case .cancel: rune_linux_clear_ime(rune_linux_id(window))
            case .setAllowed, .setPurpose, .setCursorArea:
                break
            }
        }
    }

    func stepRest(_ event: WindowRestMachine.Event, at now: Double) {
        guard let effect = windowRest.step(event).first else { return }
        finishRest(runtime.trimForWindowRest(effect, at: now), at: now)
    }

    private func finishColdTrim(framed: Bool) {
        guard running, !finished, !renderingStopped else { return }
        runtime.finishWindowColdTrim(framed: framed) {
            guard let renderer else { cpuBoot?.giveBack(.trimUnused); return }
            guard !renderer.gpuTracker.isLost, rune_linux_make_current(window) else { return }
            renderer.trimSpareToWarm()
            runtime.publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtime.runtimeId))
        }
    }

    private func finishRest(_ delivery: WindowRestDelivery, at now: Double) {
        let effect = delivery.effect
        if let renderer, rune_linux_make_current(window) {
            if effect == .trimUnused { renderer.trimUnused() }
            else { renderer.giveBackForWindowRest(all: effect == .giveBackAll) }
            runtime.publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtime.runtimeId))
        } else if renderer == nil { cpuBoot?.giveBack(effect) }
        delivery.flush(
            shell: { applyShell(at: now) },
            publish: {
                let visible = running && !finished && !terminalGpuFailure && rune_linux_is_shown(window)
                app.sharedHandle.shared.setVisible(visible)
                handle.updateVisibility(visible, minimized: running && !finished && !terminalGpuFailure && rune_linux_is_minimized(window))
            },
            ended: { !running || finished || requestedApplicationQuit || QuitCleanupRegistry.shared.hasPendingQuit },
            frameRequested: { WindowRestDelivery.frameRequested(drawable: cover.canDraw, redraw: redrawState) },
            schedule: { scheduleWindowWake(at: now) }
        )
    }

    private func syncCursor() {
        nativePointer.sync(runtime, window: window, focused: runtime.windowFocused && runtime.liveVisible)
        guard rune_linux_has_mouse(window) else { nativeCursorState = NativeCursorState(); return }
        let wanted = WindowPointerGrab.resolveCursor(
            runtime.currentCursor(),
            hideCursor: runtime.hidesCursor,
            focused: runtime.windowFocused
        )
        let scale = runtime.pixelScale
        guard nativeCursorState.next(wanted, active: true, scale: scale) != nil else { return }
        let old = nativeCursor
        defer { rune_linux_free_cursor(old) }
        // SDL's system set lacks alias, copy, grab, cell and zoom variants.
        let picture: CursorImage?
        if case .image(let image) = wanted { picture = image }
        else { picture = Cursor.bundledImage(for: wanted) }
        if let picture, let raster = cursorImages.raster(picture, at: scale) {
            let width = Int32(raster.width), height = Int32(raster.height)
            nativeCursor = raster.rgba.withUnsafeBufferPointer { bytes in
                rune_linux_set_image_cursor(bytes.baseAddress, width, height,
                    width, height, Int32(raster.hot.x), Int32(raster.hot.y))
            }
            if nativeCursor != nil { return }
        }
        let kind: Int
        switch wanted {
        case .default, .alias, .copy, .help, .image: kind = RuneLinuxCursorDefault
        case .pointer, .grab, .grabbing: kind = RuneLinuxCursorHand
        case .text: kind = RuneLinuxCursorText
        case .notAllowed: kind = RuneLinuxCursorNo
        case .move, .allScroll: kind = RuneLinuxCursorMove
        case .resizeColumn, .resizeEw, .resizeE, .resizeW: kind = RuneLinuxCursorColumn
        case .resizeRow, .resizeNs, .resizeN, .resizeS: kind = RuneLinuxCursorRow
        case .crosshair, .cell, .zoomIn, .zoomOut: kind = RuneLinuxCursorCross
        case .resizeNwse: kind = RuneLinuxCursorNWSE
        case .resizeNesw: kind = RuneLinuxCursorNESW
        case .progress: kind = RuneLinuxCursorProgress
        case .wait: kind = RuneLinuxCursorWait
        case .hidden: kind = RuneLinuxCursorHidden
        }
        nativeCursor = rune_linux_set_cursor(Int32(kind))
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
            if requestedApplicationQuit { running = false }
            return
        }
        if terminalGpuFailure {
            if requests.window == .close { requestClose(at: now) }
            else if requests.window == .hide { unmap() }
            return
        }
        if let size = requests.place?.size { rune_linux_set_size(window, nativeDimension(size.x), nativeDimension(size.y)) }
        if let (x, y) = requests.physicalPosition(scale: Double(runtime.windowScale())) {
            runtime.cancelFirstFitCentering()
            rune_linux_set_position(window, x, y)
        }
        if let display = requests.place?.nativeTarget, let placement = requests.place?.placement {
            windowFrame.place(on: display, placement: placement, request: requests.place,
                              window: window, runtime: runtime)
        }
        switch requests.window {
        case .open: reveal(.open, token: requests.openToken)
        case .show: reveal(.show)
        case .hide: hide(at: now)
        case .close: requestClose(at: now)
        case .none:
            if let place = requests.place, place.display == nil { reveal(place.activate ? .open : .show) }
        }
        switch requests.activation {
        case .focus: if requests.window != .open { focusShown() }
        case .activate:
            if requests.window == .none || requests.window == .show { reveal(.open, token: requests.openToken) }
        case .minimize: runtime.minimizeStep(.asked)
        case .none: break
        }
    }

    func requestFlash(_ on: Bool) {
        guard running, !finished else { return }
        let id = rune_linux_id(window)
        guard !on || rune_linux_flash_shown(id) else { return }
        guard let wait = app.flashWaitValue, rune_linux_is_wayland() else {
            rune_linux_flash(window, on)
            return
        }
        if !on {
            waylandFlash.cancel()
            rune_linux_flash(window, false)
        } else if !terminalGpuFailure && !QuitLifecycle.isQuitting && !QuitCleanupRegistry.shared.isActive {
            waylandFlash.request(window: id, wait: wait, now: RuneExecutionContext.hostUptime)
        }
    }

    /// SDL reads from the display, but private-queue callbacks need not
    /// produce SDL events. Limit sleep only for the lifetime of a request.
    func pollWaylandFlash() -> Int32? {
        guard activator.deadline != nil || waylandFlash.machine.isPending || waylandFlash.closePending else { return nil }
        if !running || finished || QuitLifecycle.isQuitting || QuitCleanupRegistry.shared.isActive
            || quitReason()?.isSessionEnd == true {
            activator.cancel()
            waylandFlash.close()
            return nil
        }
        if terminalGpuFailure || !rune_linux_flash_shown(rune_linux_id(window)) {
            activator.cancel()
            waylandFlash.cancel()
        } else {
            let uptime = RuneExecutionContext.hostUptime
            if !activator.poll(now: uptime) { rune_linux_flash(window, true) }
            waylandFlash.poll(now: uptime)
        }
        if waylandFlash.takeCloseIfReady() { requestClose(at: now()) }
        guard let deadline = [activator.deadline, waylandFlash.machine.deadline].compactMap({ $0 }).min() else { return nil }
        let ms = ceil(max(0, deadline - RuneExecutionContext.hostUptime) * 1_000)
        return Int32(min(ms, 8))
    }

    func requestClose(at now: Double, fromUser: Bool = false) {
        let cleanup = QuitCleanupRegistry.shared
        guard running, !finished, !cleanup.isActive, !cleanup.hasPendingQuit else { return }
        if waylandFlash.machine.isPending || waylandFlash.closePending {
            let bypass = fromUser || terminalGpuFailure || QuitLifecycle.isQuitting || quitReason()?.isSessionEnd == true
            if waylandFlash.deferClose(shown: rune_linux_flash_shown(rune_linux_id(window)), bypass: bypass) { return }
        }
        runtime.ignoreMinimize()
        guard runtime.requestNativeClose(fromUser: fromUser, hook: app.onCloseRequestHook, at: now) else { return }
        if app.keepsRunning { hide(at: now) }
        else if cleanup.hasHooks && closesWindowGroup?() == true {
            // Preserve this runtime for its cleanup callback and any progress UI.
            closedForCleanup = true
            requestApplicationQuit(relaunch: runtime.relaunchRequested, terminateOpen: true)
        } else { running = false }
    }

    func applyTitle() {
        if let new = runtime.windowTitle, new != title {
            title = new
            rune_linux_set_title(window, new)
        }
    }

    func applyShell(at now: Double) {
        if let request = runtime.takeWindowAttentionRequest() { requestFlash(request.attention != nil) }
        applyTitle()
        switch runtime.takeNativeShellAction() {
        case .quit(let after):
            requestApplicationQuit(relaunch: after == .relaunch)
            if requestedApplicationQuit { running = false }
            return
        case .programmaticClose: requestClose(at: now)
        case .userClose: requestClose(at: now, fromUser: true)
        case .minimize:
            if app.windowOptionsValue.permitsDesktopMinimize(chrome: app.chromeStyle), rune_linux_is_shown(window) {
                rune_linux_minimize(window)
                placementDelivery.markDirty()
            }
        case .none: break
        }
        if runtime.toggleMaximizedRequested {
            rune_linux_toggle_maximized(window)
            runtime.toggleMaximizedRequested = false
        }
        runtime.applyDesktopFullScreen(window)
        windowFrame.drain(runtime, window: window)
        runtime.applyDesktopWindowEffects(window, handle: handle, at: now, shown: runtime.liveVisible, painting: cover.canDraw)
        if running && !finished && inspection == nil && !OffscreenScope.dialogsSuppressed {
            if terminalGpuFailure { runtime.retireHostedLinkReplies() }
            let allowTokens = !terminalGpuFailure && rune_linux_is_shown(window)
            runtime.flushDesktopLinksAndPaths { [linkLauncher] link, reply in
                allowTokens && linkLauncher.deferOpen(link, reply: reply)
            }
            fileDialogPresenter.pump(runtime: runtime, portal: LinuxPortalParents.capture(), at: now)
        }
    }

    private static func windowMenuTrigger(_ window: OpaquePointer) -> WindowMenuTrigger {
        switch rune_desktop_linux_window_menu_trigger(rune_linux_id(window)) {
        case 1: .onPress
        case 2: .onRelease
        default: .none
        }
    }

    private func applyNativeDrag(at now: Double) {
        let id = rune_linux_id(window)
        if let menu = runtime.takeWindowMenu() {
            let point = runtime.pointerPosition
            let zoom = runtime.zoom()
            _ = rune_desktop_linux_window_menu(id, menu == .keyboard ? 1 : 0,
                                               Self.coordinate(point.x * zoom), Self.coordinate(point.y * zoom))
        }
        switch runtime.takeTitlebarAction() {
        case .drag: _ = rune_desktop_linux_drag_window(id, 8)
        case .doubleClick:
            runtime.beginTitlebarToggle()
            rune_linux_toggle_maximized(window)
            runtime.endTitlebarToggle(runtime.nowClock())
        case nil: break
        }
        if let edge = runtime.takeResizeAction(),
           rune_desktop_linux_drag_window(id, edge.linuxMoveResizeDirection) != 0 {
            runtime.cancelPointer(at: now)
        }
    }

    // Defer motion and IME steering until dispatch actually changes the
    // display. Cursor warps and repeated idle preedit can arrive at launch.
    private func noteDeferredInput() {
        settledFrame = nil
        if frameCap.enabled { frameCap.noteInput(at: RuneExecutionContext.hostUptime) }
        reports.noteInputNow()
    }

    private func intercept(_ event: WindowEvent, at now: Double) -> Bool {
        runtime.interceptWindowEvent(event, at: now, redraw: {
            switch event {
            case .pointerMoved, .ime: self.noteDeferredInput()
            default: break
            }
        }) {
            self.applyNativeDrag(at: now)
            self.syncCursor()
            self.applyShell(at: now)
            return self.running
        }
    }

    private func interceptNative(_ event: RuneLinuxEvent, mods: Mods, at now: Double) -> Bool {
        guard let hooks = runtime.windowInputHooks, hooks.handler != nil else { return false }
        if event.kind == RuneLinuxKey && hooks.modifiers != mods, intercept(.modifiersChanged(mods), at: now) {
            return true
        }
        if event.kind == RuneLinuxResized {
            var width: Int32 = 0, height: Int32 = 0, pw: Int32 = 0, ph: Int32 = 0
            rune_linux_size(window, &width, &height, &pw, &ph)
            let scale = WindowEvent.sanitizeScale(Double(pw) / Double(max(1, width)))
            if hooks.scale != scale && intercept(.scaleFactorChanged(scaleFactor: scale), at: now) { return true }
            return intercept(.resized(width: UInt32(clamping: pw), height: UInt32(clamping: ph)), at: now)
        }
        if event.kind == RuneLinuxText && suppressText { return false }
        guard let input = LinuxWindowEvent.map(event, mods: mods, scale: Double(runtime.windowScale())) else { return false }
        if intercept(input, at: now) {
            if event.kind == RuneLinuxKey {
                if lastMods != mods {
                    runtime.dispatchLinuxModifiers(mods, refreshDrag: chrome.wayland, at: now)
                    lastMods = mods
                }
                suppressText = event.active
            }
            if event.kind == RuneLinuxLeave { menuPointer = nil; nativeCursorState = NativeCursorState() }
            return true
        }
        return false
    }

    func handleEvent(_ event: RuneLinuxEvent, at now: Double, redraw: inout Bool) {
        LinuxWindowActivation.press(event)
        if terminalGpuFailure {
            redraw = false
            switch event.kind {
            case RuneLinuxClose, RuneLinuxQuit, RuneLinuxSyncRequest, RuneLinuxSyncConfigure:
                dispatchNativeEvent(event, at: now, redraw: &redraw)
                syncResize(.turnFinished)
            case RuneLinuxVisibility:
                handle.updateVisibility(event.active, minimized: rune_linux_is_minimized(window))
                app.sharedHandle.shared.setVisible(event.active)
                keepAwakeHost?.sync(shown: event.active)
                accessibility.setVisible(event.active)
            default: break
            }
            return
        }
        if windowScript != nil {
            switch event.kind {
            case RuneLinuxMotion, RuneLinuxRelativeMotion, RuneLinuxButton, RuneLinuxLeave, RuneLinuxEnter, RuneLinuxWheel,
                 RuneLinuxTouchDown, RuneLinuxTouchMove, RuneLinuxTouchUp, RuneLinuxTouchCancel:
                redraw = false
                return
            default: break
            }
        }
        let kind: HostInputKind?
        switch event.kind {
        case RuneLinuxKey:
            if event.active { InputTime.PersonInput.key.arrived() }
            kind = event.active ? .keyPress : .keyRelease
        case RuneLinuxText, RuneLinuxPreedit: kind = .keyPress
        case RuneLinuxWheel: kind = .wheel
        case RuneLinuxButton:
            if event.active { InputTime.PersonInput.press.arrived() }
            kind = .pointer
        case RuneLinuxTouchDown:
            InputTime.PersonInput.touch.arrived()
            kind = .pointer
        case RuneLinuxMotion, RuneLinuxRelativeMotion, RuneLinuxEnter, RuneLinuxLeave,
             RuneLinuxTouchMove, RuneLinuxTouchUp, RuneLinuxTouchCancel,
             RuneLinuxDropBegin, RuneLinuxDropFile, RuneLinuxDropText, RuneLinuxDropEnd:
            kind = .pointer
        default: kind = nil
        }
        if let kind {
            let held = runtime.sync2921.inputDispatch.hold.isHolding
            runtime.beginNativeInput()
            runtime.hostInput(kind) { dispatchNativeEvent(event, at: now, redraw: &redraw) }
            if held { redraw = true }
            let edge: NativeInputEdge
            switch event.kind {
            case RuneLinuxKey: edge = .keyboard
            case RuneLinuxText where redraw: edge = .keyboard
            case RuneLinuxButton, RuneLinuxTouchDown, RuneLinuxTouchUp, RuneLinuxTouchCancel: edge = .pointer
            default: return
            }
            guard running, !finished, !terminalGpuFailure,
                  runtime.dispatchImmediate(edge, at: now, compositing: app.compositorValue?.isAnimating == true,
                                            canHold: canHoldInputFrame) else { return }
            settledFrame = nil
            if runtime.takeUrgentFrame() { frameCap.admitOnce() }
            applyNativeDrag(at: now)
            if runtime.liveVisible {
                syncCursor()
                syncIme()
                accessibility.update(runtime: runtime, windowX: windowX, windowY: windowY)
                if inspection == nil { popup.refresh(at: now) }
            }
            runtime.handOverPrimaryDue()
            applyShell(at: now)
            redraw = true
        } else {
            switch event.kind {
            case RuneLinuxFocus, RuneLinuxVisibility, RuneLinuxResized, RuneLinuxExposed:
                runtime.releaseInputHold()
            default: break
            }
            dispatchNativeEvent(event, at: now, redraw: &redraw)
        }
    }

    private var canHoldInputFrame: Bool {
        !firstFrame && !retryingSwap && inspection == nil && nativeTrace == nil &&
            runtime.liveVisible && cover.canDraw && !runtime.isAnimating && !runtime.windowEffects.hasWork &&
            app.compositorValue?.isAnimating != true && !runtime.hasPopup && !dragSource.active
    }

    private func dispatchNativeEvent(_ event: RuneLinuxEvent, at now: Double, redraw: inout Bool) {
        waylandPointer?.observe(event)
        switch event.kind {
        case RuneLinuxChromeChanged:
            // Coalesce property changes before reading the manager snapshot.
            chrome.invalidate()
            redraw = false
            return
        case RuneLinuxMoved, RuneLinuxResized, RuneLinuxVisibility: chrome.invalidate()
        default: break
        }
        switch event.kind {
        case RuneLinuxNotificationActivation:
            guard inspection?.backgroundLocked != true else { redraw = false; return }
            reveal(.open, token: event.text.map { String(cString: $0) })
            redraw = true
            return
        case RuneLinuxAppWake:
            // turn(redraw:) drains WakeGate independently. Do not turn an
            // unchanged update into native display damage here.
            redraw = false
            return
        case RuneLinuxRelativeMotion:
            guard runtime.windowFocused && runtime.wantsRawPointerMotion else { redraw = false; return }
            let motion = WindowPointerGrab.scaleMotion(dx: Double(event.dx), dy: Double(event.dy),
                scaleFactor: Double(runtime.windowScale()), isLogicalPoints: event.active)
            runtime.pointerMotion(dx: motion.x, dy: motion.y, at: now)
            noteDeferredInput()
            redraw = true
            return
        case RuneLinuxSyncRequest:
            redraw = false
            let wire = event.resize
            if let request = X11SyncRequest(messageType: wire.messageType, wmProtocols: wire.wmProtocols,
                                            format: wire.format, syncRequest: wire.syncRequest, data: wire.data) {
                syncResize(.request(request.counter))
            }
            return
        case RuneLinuxSyncConfigure:
            redraw = false
            syncResize(.configureNotify)
            return
        case RuneLinuxExposed, RuneLinuxResized, RuneLinuxVisibility:
            cpuBoot?.exposed()
            settledFrame = nil
        case RuneLinuxWake, RuneLinuxMotion, RuneLinuxText, RuneLinuxPreedit: break
        default: settledFrame = nil
        }
        if frameCap.enabled {
            switch event.kind {
            case RuneLinuxButton, RuneLinuxWheel, RuneLinuxKey,
                 RuneLinuxTouchDown, RuneLinuxTouchMove, RuneLinuxTouchUp, RuneLinuxTouchCancel,
                 RuneLinuxDropBegin, RuneLinuxDropEnd:
                frameCap.noteInput(at: RuneExecutionContext.hostUptime)
            case RuneLinuxFocus: frameCap.setFocused(event.active)
            case RuneLinuxVisibility:
                if event.active { frameCap.admitOnce() } else { frameCap.resetTiming() }
            case RuneLinuxResized: frameCap.admitOnce()
            default: break
            }
        }
        if DesktopPopupRegistry.attachment(handle)?.routeLinux(event) == true { return }
        let windowPoint = Vec2(event.x, event.y)
        // Native menus and inter-window drag routing keep window geometry.
        let point = runtime.inputPoint(fromWindow: windowPoint)
        let mods = Mods(shift: event.modifiers & UInt32(RuneLinuxShift) != 0,
                        ctrl: event.modifiers & UInt32(RuneLinuxControl) != 0,
                        alt: event.modifiers & UInt32(RuneLinuxAlt) != 0,
                        logo: event.modifiers & UInt32(RuneLinuxSuper) != 0)
        switch event.kind {
        case RuneLinuxMotion, RuneLinuxButton, RuneLinuxWheel, RuneLinuxKey, RuneLinuxText, RuneLinuxPreedit:
            if event.kind != RuneLinuxMotion && event.kind != RuneLinuxText && event.kind != RuneLinuxPreedit {
                reports.noteInputNow()
            }
            // `SDL_GetModState` / key `mod` lock and AltGr bits (`39ebfbf6f`); wake and touch
            // events carry no modifier state.
            runtime.setKeyModifierState(HostKeyModifierState.linux(event.modifiers))
        case RuneLinuxTouchDown, RuneLinuxTouchMove, RuneLinuxTouchUp, RuneLinuxTouchCancel:
            reports.noteInputNow()
        default: break
        }
        if interceptNative(event, mods: mods, at: now) { return }
        switch event.kind {
        case RuneLinuxKey:
            reports.host?.reportKey(pressed: event.active, isRepeat: event.repeated, hasFocus: runtime.windowFocused)
            key(event, mods: mods, at: now)
        case RuneLinuxText:
            redraw = false
            guard !popup.isOpen, menu.activeSection == nil, !suppressText, let utf8 = event.text else { return }
            let text = String(cString: utf8)
            guard !text.isEmpty else { return }
            if !runtime.hasImeTarget || runtime.hasSecureFocus || !runtime.dispatchImeEvent(.commit(text), at: now) {
                redraw = runtime.keyDown(KeyEvent(key: .text(text), mods: mods), at: now)
            } else { redraw = true }
            if redraw { noteDeferredInput() }
        case RuneLinuxPreedit:
            redraw = false
            guard !popup.isOpen, menu.activeSection == nil, runtime.hasImeTarget && !runtime.hasSecureFocus,
                  let utf8 = event.text else { return }
            let text = String(cString: utf8)
            let cursor = LinuxDesktopKey.preeditSelection(in: text, start: event.start, length: event.length)
            redraw = runtime.dispatchLinuxPreedit(text, cursor: cursor, x11: rune_linux_is_x11(), at: now)
            if redraw { noteDeferredInput() }
        case RuneLinuxTouchDown:
            guard touchContact == nil, !runtime.touching() else { return }
            let sample = LinuxDesktopKey.touchSample(event)
            guard runtime.dispatchMappedPlatformPointer(
                id: sample.id, phase: .started, at: runtime.mapWindowPoint(windowPoint), time: now,
                telemetry: sample, holdClock: now
            ) else { return }
            touchContact = (event.touchDevice, event.fingerID, event.nativeTouch)
            applyNativeDrag(at: now)
        case RuneLinuxTouchMove, RuneLinuxTouchUp, RuneLinuxTouchCancel:
            guard let touchContact, touchContact.device == event.touchDevice, touchContact.finger == event.fingerID,
                  touchContact.native == event.nativeTouch else { return }
            if event.kind == RuneLinuxTouchCancel { cancelTouch(at: now); return }
            let ended = event.kind == RuneLinuxTouchUp
            if ended { self.touchContact = nil }
            let sample = LinuxDesktopKey.touchSample(event)
            runtime.dispatchMappedPlatformPointer(
                id: sample.id, phase: ended ? .ended : .moved, at: runtime.mapWindowPoint(windowPoint),
                time: now, telemetry: sample
            )
            applyNativeDrag(at: now)
        case RuneLinuxMotion:
            guard !runtime.touching() else { return }
            if menuPointer != point {
                menuPointer = point
                menu.pointerMoved()
                popup.pointerMoved()
            }
            redraw = payloadPointerMove(to: point) {
                runtime.observeMappedPointer(runtime.mapWindowPoint(windowPoint), mods: mods, at: now)
            }
            applyNativeDrag(at: now)
            if redraw { noteDeferredInput() } else { syncCursor() }
        case RuneLinuxLeave:
            guard !runtime.touching() else { return }
            menuPointer = nil
            nativeCursorState = NativeCursorState()
            if runtime.hasPointerMap() || runtime.isAppDragging() { runtime.pointerLeave(at: now) }
            else { runtime.pointerExit(at: now) }
        case RuneLinuxButton:
            guard !runtime.touching() else { return }
            guard let button = LinuxWindowEvent.button(event.code) else { return }
            if event.active {
                nativeViews.scheduleReclaimOnRunePress()
                menu.pointerMoved()
                menuPointer = point
                if !popup.isOpen { menu.rememberFocus() }
                if button == .secondary { runtime.setWindowMenuTrigger(Self.windowMenuTrigger(window)) }
                runtime.dispatchMappedHostButton(at: runtime.mapWindowPoint(windowPoint), button: button,
                                                 pressed: true, mods: mods, at: now)
                applyNativeDrag(at: now)
                syncCursor()
            } else {
                if button == .primary, payloadRelease(at: point) { redraw = true }
                else {
                    runtime.dispatchMappedHostButton(at: runtime.mapWindowPoint(windowPoint), button: button,
                                                     pressed: false, mods: mods, at: now)
                }
                applyNativeDrag(at: now)
            }
        case RuneLinuxWheel:
            var x = event.dx, y = event.dy
            var wirePhase: Int32 = 0
            let unit = event.active
                ? rune_desktop_linux_wheel(event.windowID, event.dx, event.dy, &x, &y, &wirePhase)
                : 0
            let phase: GesturePhase = wirePhase == 1 ? .began : wirePhase == 2 ? .ended : .changed
            if runtime.onWindowEvent != nil {
                let delta: WheelDelta = unit == 1 ? .points(dx: x, dy: y) : .lines(dx: x, dy: y)
                if intercept(.wheel(delta: delta, phase: phase, mods: mods), at: now) { return }
            }
            guard let point = runtime.mapWindowPoint(windowPoint) else {
                redraw = runtime.unmappedWheel(phase, cancelled: false, now: now)
                return
            }
            runtime.linuxWheel(x: x, y: y, precise: unit == 1, at: point, mods: mods, now: now, phase: phase)
        case RuneLinuxFocus:
            LinuxPortalParents.focus(rune_linux_id(window), event.active)
            nativeViews.hostFocusChanged(event.active)
            if event.active, runtime.textSystem.shouldRefreshSubpixelOrder {
                runtime.setDetectedSubpixelOrder(SubpixelOrder.detectX11(window) ?? .systemOrder())
            }
            if event.active { payloadRouter?.promote(self) }
            if let renderer, !renderer.gpuTracker.isLost, rune_linux_make_current(window),
               renderer.onWindowFocus(event.active) {
                runtime.publishGpuSnapshots(renderer.gpuResourceUsage(windowID: runtime.runtimeId))
            }
            reports.host?.reportFocus(event.active)
            if !event.active { reports.clearInput() }
            if !event.active { cancelTouch(at: now) }
            let nativeGrab = !event.active && LinuxWaylandAppDrag.ownsSource(
                windowID: rune_linux_id(window), runtime: runtime
            )
            runtime.dispatchFocus(event.active, at: now, preservingNativePayloadDrag: nativeGrab)
            nativePointer.sync(runtime, window: window, focused: event.active && runtime.liveVisible)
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
            // SDL may deliver an old SHOWN or RESTORED event after hide().
            // A released role must stay parked until the actual remap.
            if event.active, hiddenBackend != nil, !rune_linux_is_shown(window) { break }
            if !event.active {
                LinuxPortalParents.hide(rune_linux_id(window))
                dropPaths.removeAll()
                dropText = nil
                acceptsSDLDrop = false
            }
            placementDelivery.markDirty()
            if !event.active {
                presentation.close()
                runtime.discardPresentations()
            }
            if !event.active { cancelTouch(at: now) }
            if !event.active { surfaceMeter.setPacing(.idle) }
            if !event.active { popup.cancelAll(at: now) }
            nativePointer.sync(runtime, window: window, focused: event.active && runtime.windowFocused)
            app.sharedHandle.shared.setVisible(event.active && !terminalGpuFailure)
            handle.updateVisibility(event.active && !terminalGpuFailure, minimized: !terminalGpuFailure && rune_linux_is_minimized(window))
            keepAwakeHost?.sync(shown: event.active)
            accessibility.setVisible(event.active)
            _ = cover.setOccluded(!event.active, runtime: runtime, at: now)
            surfaceBackoff.step(.uncovered)
            inspection?.visible = event.active
            inspection?.occluded = !cover.canDraw
            if !event.active { stepRest(.unseen, at: now) }
        case RuneLinuxMoved, RuneLinuxResized:
            if event.kind == RuneLinuxResized && runtime.windowScale() != Self.size(of: window).scale {
                displayRun?.markDirty()
            }
            if event.kind == RuneLinuxResized && retryDrawable(at: now, resized: true) { nextFrame = now }
            pollPace.step(.displayChanged)
            placementDelivery.markDirty()
            syncWindowOrigin(at: now)
        case RuneLinuxClose:
            if app.windowOptionsValue.closable { requestClose(at: now, fromUser: true) }
        case RuneLinuxQuit: requestClose(at: now, fromUser: true)
        case RuneLinuxDropBegin:
            dropPaths.removeAll()
            dropText = nil
            acceptsSDLDrop = rune_linux_is_shown(window) &&
                waylandDrops.mayUseSDL(windowID: rune_linux_id(window))
        case RuneLinuxDropFile:
            if acceptsSDLDrop, let utf8 = event.text { dropPaths.append(URL(fileURLWithPath: String(cString: utf8))) }
        case RuneLinuxDropText:
            if acceptsSDLDrop, let utf8 = event.text { dropText = String(cString: utf8) }
        case RuneLinuxDropEnd:
            if acceptsSDLDrop, rune_linux_is_shown(window), !dropPaths.isEmpty || dropText != nil {
                var x: Float = 0, y: Float = 0
                let dropPoint = !chrome.wayland && rune_linux_x11_drop_point(window, &x, &y) != 0
                    ? runtime.inputPoint(fromWindow: Vec2(x, y)) : point
                runtime.nativeDrop(.drop, at: dropPoint, files: dropPaths.map { DroppedFile(url: $0) },
                                   text: dropText, meta: .init(mods: lastMods, allowed: .copy), at: now)
            }
            dropPaths.removeAll()
            dropText = nil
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
            runtime.dispatchLinuxModifiers(mods, refreshDrag: chrome.wayland, at: now)
            lastMods = mods
        }
        let logical = LinuxDesktopKey.logical(event.code, mods: mods, scan: event.scan)
        if case .media = logical, !runtime.mediaKeysEnabled { return }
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
        let match = event.active && !altGr
            ? menu.matching(physical: LinuxDesktopKey.physical(event.scan), logical: keyEvent, mods: mods) : nil
        let revision = menu.revision
        if let match, !match.keysFirst, menu.fire(match, revision: revision) {
            menuConsumedKeys.insert(event.scan)
            suppressText = true
            return
        }
        if event.active, let keyEvent {
            if match == nil, (!altGr && menu.navigate(keyEvent)) || menu.activeSection != nil {
                menuConsumedKeys.insert(event.scan)
                suppressText = true
                return
            }
        }
        let windowMenu = event.active && !altGr && match == nil &&
            keyEvent?.isWindowMenuChordOn(.linux) == true && Self.windowMenuTrigger(window) != .none
        let (handled, waitsForText) = LinuxDesktopKey.dispatch(event, logical: logical, mods: mods,
                                                               hasAccelerator: match != nil, hasWindowMenu: windowMenu,
                                                               runtime: runtime, at: now)
        if event.active {
            let menuHandled = !handled && match.map { menu.fire($0, revision: revision) } == true
            if windowMenu && !handled && !event.repeated {
                _ = rune_desktop_linux_window_menu(rune_linux_id(window), 1, 0, 0)
            }
            suppressText = handled || menuHandled || windowMenu || (logical == .space && !waitsForText)
        } else { suppressText = false }
    }
}
#endif
