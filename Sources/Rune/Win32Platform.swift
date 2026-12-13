import Foundation
import RuneMotion
import RuneRef

#if os(Windows)
import CRuneWin32
import CRuneGL
#endif

// MARK: - Win32 Platform Types & Translators (platform/win32/)

/// Windows 11 DWM system backdrop material (`DWM_SYSTEMBACKDROP_TYPE`).
public enum Win32Backdrop: UInt32, Sendable, Equatable, Codable {
    case auto = 0
    case none = 1
    case mica = 2
    case acrylic = 3
    case tabbed = 4
}

/// Configuration for a Win32 Rune window (`rune::platform::win32`).
public struct Win32WindowConfig: Sendable, Equatable {
    public var title: String
    public var size: Vec2
    public var minSize: Vec2?
    public var darkTitleBar: Bool
    public var backdrop: Win32Backdrop
    public var cloakedUntilFirstFrame: Bool

    public init(
        title: String = "Rune",
        size: Vec2 = Vec2(960, 640),
        minSize: Vec2? = nil,
        darkTitleBar: Bool = true,
        backdrop: Win32Backdrop = .none,
        cloakedUntilFirstFrame: Bool = true
    ) {
        self.title = title
        self.size = size
        self.minSize = minSize
        self.darkTitleBar = darkTitleBar
        self.backdrop = backdrop
        self.cloakedUntilFirstFrame = cloakedUntilFirstFrame
    }
}

/// Win32 DPI scaling helpers (`96 DPI = 1.0x`, matching `platform/win32/dpi_drag.rs`).
public enum Win32DpiScale {
    public static let baseDPI: UInt32 = 96

    public static func scaleFactor(forDPI dpi: UInt32) -> Float {
        let clamped = max(baseDPI / 2, dpi)
        return Float(clamped) / Float(baseDPI)
    }

    public static func physicalPixels(logical: Float, dpi: UInt32) -> Int32 {
        Int32((logical * scaleFactor(forDPI: dpi)).rounded())
    }

    public static func logicalPoints(physical: Int32, dpi: UInt32) -> Float {
        Float(physical) / scaleFactor(forDPI: dpi)
    }

    public static func clampWindowSize(width: Int32, height: Int32, minLogical: Vec2?, dpi: UInt32) -> (Int32, Int32) {
        guard let minL = minLogical else {
            return (max(1, width), max(1, height))
        }
        let minW = max(1, physicalPixels(logical: minL.x, dpi: dpi))
        let minH = max(1, physicalPixels(logical: minL.y, dpi: dpi))
        return (max(minW, width), max(minH, height))
    }
}

/// Translates Win32 Virtual-Key (`VK_*`) codes to `Rune.Key`.
public enum Win32KeyMap {
    // Bit 8 reports the layout result tested by WindowKeyboard.h. Right Alt
    // by itself is a physical modifier, not evidence that a key typed text.
    static func altGrText(_ bits: UInt32) -> Bool { bits & 256 != 0 }

    static func modifiers(_ bits: UInt32) -> Mods {
        Mods(shift: bits & 1 != 0, ctrl: bits & 2 != 0,
             alt: bits & 4 != 0, logo: bits & 8 != 0)
    }

    /// Printable shortcuts follow the active keyboard layout. Navigation and function keys retain their VK meaning.
    static func shortcutKey(virtualKey: UInt32, scalar: UnicodeScalar?, mods: Mods) -> Key? {
        let key = translate(virtualKey: virtualKey, shift: mods.shift)
        switch key {
        case .text, nil:
            guard let scalar, scalar.value >= 32, scalar.value != 127 else { return key }
            return .text(String(scalar))
        default:
            return key
        }
    }

    public static func translate(virtualKey vk: UInt32, shift: Bool = false) -> Key? {
        switch vk {
        case 0x08: return .backspace   // VK_BACK
        case 0x09: return .tab         // VK_TAB
        case 0x0D: return .enter       // VK_RETURN
        case 0x1B: return .escape      // VK_ESCAPE
        case 0x20: return .space       // VK_SPACE
        case 0x21: return .pageUp      // VK_PRIOR
        case 0x22: return .pageDown    // VK_NEXT
        case 0x23: return .end         // VK_END
        case 0x24: return .home        // VK_HOME
        case 0x25: return .arrowLeft   // VK_LEFT
        case 0x26: return .arrowUp     // VK_UP
        case 0x27: return .arrowRight  // VK_RIGHT
        case 0x28: return .arrowDown   // VK_DOWN
        case 0x2C: return .printScreen // VK_SNAPSHOT
        case 0x2D: return .insert      // VK_INSERT
        case 0x2E: return .delete      // VK_DELETE
        case 0xA6: return .browserBack    // VK_BROWSER_BACK
        case 0xA7: return .browserForward // VK_BROWSER_FORWARD
        case 0xB0: return .media(.next)      // VK_MEDIA_NEXT_TRACK
        case 0xB1: return .media(.previous)  // VK_MEDIA_PREV_TRACK
        case 0xB2: return .media(.stop)      // VK_MEDIA_STOP
        case 0xB3: return .media(.playPause) // VK_MEDIA_PLAY_PAUSE
        case 0x5D: return .contextMenu // VK_APPS
        case 0x13: return .pause       // VK_PAUSE
        case 0x91: return .scrollLock  // VK_SCROLL
        case 0x14: return .capsLock    // VK_CAPITAL (`39ebfbf6f`)
        case 0x90: return .numLock     // VK_NUMLOCK
        case 0x1F: return .modeChange  // VK_MODECHANGE
        case 0x70...0x87:              // VK_F1..VK_F24
            return .f(UInt8(vk - 0x70 + 1))
        case 0x30...0x39:              // '0'..'9'
            let ch = Character(UnicodeScalar(vk)!)
            return .text(String(ch))
        case 0x41...0x5A:              // 'A'..'Z'
            let base = shift ? vk : (vk + 32)
            let ch = Character(UnicodeScalar(base)!)
            return .text(String(ch))
        default:
            return nil
        }
    }
}

/// Normalized Win32 window message representation (`WM_*`) for cross-platform testing and dispatch.
public enum Win32Message: Sendable, Equatable {
    case size(width: Int, height: Int)
    case dpiChanged(dpi: UInt32, suggestedWidth: Int32, suggestedHeight: Int32)
    case mouseMove(x: Float, y: Float)
    case mouseDown(button: PointerButton, x: Float, y: Float)
    case mouseUp(button: PointerButton, x: Float, y: Float)
    case mouseLeave
    case captureLost
    case touch(id: UInt32, phase: TouchPhase, x: Float, y: Float)
    case keyDown(vk: UInt32, mods: Mods)
    case char(scalar: UnicodeScalar)
    case close
}

/// Translates `Win32Message` events into `Runtime<State>` calls.
public enum Win32MessageTranslator {
    @MainActor
    public static func dispatch<State>(
        _ msg: Win32Message,
        to runtime: Runtime<State>,
        dpi: inout UInt32,
        at now: Double,
        pointerMods: Mods = .none
    ) -> Bool {
        func resize(_ width: Int, _ height: Int, dpi: UInt32) {
            guard width > 0 && height > 0 else { return }
            let previous = WindowDrawableExtent(logical: runtime.windowViewport(), scale: runtime.windowScale())
            let next = WindowDrawableExtent(logical: .zero, scale: Win32DpiScale.scaleFactor(forDPI: dpi),
                measured: (UInt32(clamping: width), UInt32(clamping: height)),
                current: previous.occluded ? nil : previous.pixels)
            runtime.setViewport(next.logical, pixelScale: next.scale)
        }
        switch msg {
        case .size(let w, let h):
            resize(w, h, dpi: dpi)
            return true
        case .dpiChanged(let newDPI, let w, let h):
            dpi = newDPI
            resize(Int(w), Int(h), dpi: dpi)
            return true
        case .mouseMove(let x, let y):
            let scale = Win32DpiScale.scaleFactor(forDPI: dpi)
            guard let point = runtime.mapWindowPoint(x / scale, y / scale) else {
                return runtime.observePointerLeave(at: now)
            }
            runtime.pointerMove(to: point, mods: pointerMods, at: now)
            return true
        case .mouseDown(let btn, let x, let y):
            let scale = Win32DpiScale.scaleFactor(forDPI: dpi)
            return runtime.dispatchMappedHostButton(at: runtime.mapWindowPoint(x / scale, y / scale),
                                                    button: btn, pressed: true, mods: pointerMods, at: now)
        case .mouseUp(let btn, let x, let y):
            let scale = Win32DpiScale.scaleFactor(forDPI: dpi)
            return runtime.dispatchMappedHostButton(at: runtime.mapWindowPoint(x / scale, y / scale),
                                                    button: btn, pressed: false, mods: pointerMods, at: now)
        case .mouseLeave:
            if runtime.hasPointerMap() { return runtime.observePointerLeave(at: now) }
            runtime.pointerExit(at: now)
            return true
        case .captureLost:
            return runtime.cancelPointerForFocusLoss(at: now)
        case .touch(let id, let phase, let x, let y):
            let scale = Win32DpiScale.scaleFactor(forDPI: dpi)
            let point = runtime.mapWindowPoint(x / scale, y / scale)
            return runtime.dispatchMappedPlatformPointer(
                id: UInt64(id), phase: phase, at: point, time: now,
                telemetry: .touch(UInt64(id)), holdClock: now
            )
        case .keyDown(let vk, let mods):
            if let key = Win32KeyMap.translate(virtualKey: vk, shift: mods.shift) {
                return runtime.keyDown(KeyEvent(key: key, mods: mods), at: now)
            }
            return false
        case .char(let scalar):
            let str = String(scalar)
            return runtime.keyDown(KeyEvent(key: .text(str), mods: .none), at: now)
        case .close:
            return runtime.dispatchClose(at: now)
        }
    }
}

/// WM_CHAR delivers UTF-16 code units, including a pair of messages for a non-BMP character.
@MainActor
final class Win32Keyboard {
    private var highSurrogate: UInt16?
    // A real key can have scan code zero. VK_PACKET carries a UTF-16 code unit in
    // place of the scan code and must never acquire a switch's release or modifiers.
    private var textScan: UInt32?
    private var textAltGr = false
    private var pressed: [UInt32: Key] = [:]
    private var lastMods = Mods.none

    // Windows scan codes describe switch positions across keyboard layouts.
    static func physicalKey(scan: UInt32) -> PhysicalKeyCode? { positions[scan] }

    private static let positions: [UInt32: PhysicalKeyCode] = [
        0x01: .escape, 0x02: .digit1, 0x03: .digit2, 0x04: .digit3, 0x05: .digit4,
        0x06: .digit5, 0x07: .digit6, 0x08: .digit7, 0x09: .digit8, 0x0a: .digit9,
        0x0b: .digit0, 0x0c: .minus, 0x0d: .equal, 0x0e: .backspace, 0x0f: .tab,
        0x10: .keyQ, 0x11: .keyW, 0x12: .keyE, 0x13: .keyR, 0x14: .keyT, 0x15: .keyY,
        0x16: .keyU, 0x17: .keyI, 0x18: .keyO, 0x19: .keyP, 0x1a: .bracketLeft, 0x1b: .bracketRight,
        0x1c: .enter, 0x1d: .controlLeft, 0x1e: .keyA, 0x1f: .keyS, 0x20: .keyD, 0x21: .keyF,
        0x22: .keyG, 0x23: .keyH, 0x24: .keyJ, 0x25: .keyK, 0x26: .keyL, 0x27: .semicolon,
        0x28: .quote, 0x29: .backquote, 0x2a: .shiftLeft, 0x2b: .backslash, 0x2c: .keyZ,
        0x2d: .keyX, 0x2e: .keyC, 0x2f: .keyV, 0x30: .keyB, 0x31: .keyN, 0x32: .keyM,
        0x33: .comma, 0x34: .period, 0x35: .slash, 0x36: .shiftRight, 0x37: .numpadMultiply,
        0x38: .altLeft, 0x39: .space, 0x3a: .capsLock, 0x47: .numpad7, 0x48: .numpad8,
        0x49: .numpad9, 0x4a: .numpadSubtract, 0x4b: .numpad4, 0x4c: .numpad5, 0x4d: .numpad6,
        0x4e: .numpadAdd, 0x4f: .numpad1, 0x50: .numpad2, 0x51: .numpad3, 0x52: .numpad0,
        0x53: .numpadDecimal, 0x11c: .numpadEnter, 0x11d: .controlRight, 0x135: .numpadDivide,
        0x138: .altRight, 0x147: .home, 0x148: .arrowUp, 0x149: .pageUp, 0x14b: .arrowLeft,
        0x14d: .arrowRight, 0x14f: .end, 0x150: .arrowDown, 0x151: .pageDown, 0x152: .insert,
        0x153: .delete, 0x15b: .superLeft, 0x15c: .superRight,
        0x3b: .f1, 0x3c: .f2, 0x3d: .f3, 0x3e: .f4, 0x3f: .f5, 0x40: .f6,
        0x41: .f7, 0x42: .f8, 0x43: .f9, 0x44: .f10, 0x57: .f11, 0x58: .f12,
        0x64: .f13, 0x65: .f14, 0x66: .f15, 0x67: .f16, 0x68: .f17, 0x69: .f18,
        0x6a: .f19, 0x6b: .f20, 0x6c: .f21, 0x6d: .f22, 0x6e: .f23, 0x76: .f24,
        0x45: .pause, 0x46: .scrollLock, 0x54: .printScreen, 0x56: .intlBackslash, 0x59: .numpadEqual,
        0x70: .kanaMode, 0x71: .lang2, 0x72: .lang1, 0x73: .intlRo,
        0x79: .convert, 0x7b: .nonConvert, 0x7d: .intlYen, 0x7e: .numpadComma,
        // E0 extended scan codes use bit 8 in the WM_KEYDOWN message.
        0x110: .mediaTrackPrevious, 0x119: .mediaTrackNext, 0x120: .audioVolumeMute,
        0x121: .launchApp2, 0x122: .mediaPlayPause, 0x124: .mediaStop,
        0x12e: .audioVolumeDown, 0x130: .audioVolumeUp, 0x132: .browserHome,
        0x137: .printScreen, 0x145: .numLock, 0x146: .pause, 0x15d: .contextMenu,
        0x15e: .power, 0x15f: .sleep, 0x163: .wakeUp, 0x165: .browserSearch, 0x166: .browserFavorites,
        0x167: .browserRefresh, 0x168: .browserStop, 0x169: .browserForward, 0x16a: .browserBack,
        0x16b: .launchApp1, 0x16c: .launchMail, 0x16d: .mediaSelect, 0x1f1: .lang2, 0x1f2: .lang1
    ]

    /// WM_KEYDOWN delivers named keys and shortcuts. Windows composes printable input
    /// (dead keys, AltGr, active layout, Caps Lock) and sends it separately via WM_CHAR.
    @MainActor
    func key<State>(vk: UInt32, scan: UInt32, down: Bool, repeated: Bool,
                             mods: Mods, altGr: Bool, layoutCharacter: UnicodeScalar? = nil,
                             shortcutCharacter: UnicodeScalar? = nil, rawLayout: UInt32? = nil,
                             closable: Bool = true, hasWindowMenu: Bool = true,
                             to runtime: Runtime<State>, at now: Double) -> Bool {
        if vk == 0xe7 { // VK_PACKET, translated by Windows to WM_CHAR.
            textScan = nil
            return false
        }
        if down {
            textScan = scan
            textAltGr = altGr
        } else if scan == textScan {
            textScan = nil
        }
        if mods != lastMods {
            lastMods = mods
            runtime.dispatchModifiers(mods, at: now)
            _ = runtime.physicalInput(.modifiers(mods), at: now)
        }
        let position = Self.positions[scan]
        // Ctrl+Pause is VK_CANCEL (Break), with no corresponding virtual Pause code.
        let mapped = vk == 0x03 && position == .pause ? .pause : Win32KeyMap.translate(virtualKey: vk, shift: mods.shift)
        if case .media = mapped, !runtime.mediaKeysEnabled { return false }
        let base = layoutCharacter.flatMap { $0.properties.generalCategory == .control ? nil : IOSKeys.lower(Character(String($0))) }
        let shortcut = shortcutCharacter.flatMap { $0.properties.generalCategory == .control ? nil : Character(String($0)) } ?? base
        let physical = position ?? mapped.flatMap(PhysicalKeyCode.from)
        let logical: Key?
        if !down {
            logical = pressed.removeValue(forKey: scan)
        } else {
            switch mapped {
            case .text(let text):
                logical = mods.ctrl && !altGr ? (shortcut ?? text.first).map {
                    RawKeyEvent.desktopCommand($0, physical: position)
                } : nil
            case nil:
                logical = mods.ctrl && !altGr && shortcut != " " ? shortcut.map {
                    RawKeyEvent.desktopCommand($0, physical: position)
                } : nil
            case .space:
                logical = (mods.ctrl || mods.alt || mods.logo) && !altGr ? .space : nil
            default:
                logical = mapped
            }
            if let logical { pressed[scan] = logical }
        }
        let event = logical.map { KeyEvent(key: $0, mods: mods) }
        let pending = KeyFallback.native ?? KeyFallback.resolve(event, on: .windows, closable: closable,
                                                                hasWindowMenu: hasWindowMenu)
        if down { InputTime.PersonInput.key.arrived() }
        return runtime.hostInput(down ? .keyPress : .keyRelease) {
            let fallback = down && pending?.fires(onRepeat: repeated) == true ? pending : nil
            return runtime.withKeyFallback(fallback) {
                if let physical {
                    let raw = WindowsWindowEvent.rawKey(vk: vk, scan: scan, layout: rawLayout ?? layoutCharacter?.value ?? 0,
                                                         shortcut: shortcutCharacter?.value ?? 0, pressed: down,
                                                         isRepeat: repeated, mods: mods, altGr: altGr)
                    let input = PhysicalInput.key(key: physical, mods: mods, pressed: down, repeat: repeated,
                                                  text: raw.text, consumedMods: raw.consumedMods)
                    if fallback == .close {
                        // Defer the close with the key when paste ordering
                        // requires it. Both physical and logical handlers
                        // can claim the chord before the user-close hook.
                        return runtime.physicalThen(input, fallbackKey: event, base: base,
                                                    unhandled: .close, at: now)
                    }
                    return runtime.physicalInput(input, fallbackKey: event, baseChar: base, at: now)
                }
                guard let event else { return false }
                return down ? runtime.keyDown(event, isRepeat: repeated, at: now) : runtime.keyUp(event, at: now)
            }
        }
    }

    @MainActor
    func character<State>(_ unit: UInt16, scan: UInt32, mods: Mods, altGr: Bool,
                                   repeated: Bool, to runtime: Runtime<State>, at now: Double,
                                   route: ((KeyEvent, () -> Bool) -> Bool)? = nil) -> Bool {
        if (0xd800...0xdbff).contains(unit) {
            highSurrogate = unit
            return true
        }
        let high = highSurrogate
        highSurrogate = nil
        let scalar: UnicodeScalar?
        if (0xdc00...0xdfff).contains(unit) {
            guard let high else { return false }
            scalar = UnicodeScalar(0x10000 + ((UInt32(high) - 0xd800) << 10) + UInt32(unit) - 0xdc00)
        } else {
            scalar = UnicodeScalar(unit)
        }
        guard let scalar, scalar.properties.generalCategory != .control else { return false }
        let fromKey = textScan == scan
        let composed = altGr || (fromKey && textAltGr)
        var textMods = fromKey ? mods : .none
        if composed {
            textMods.ctrl = false
            textMods.cmd = false
            textMods.alt = false
        }
        let key: Key = fromKey && scalar == " " ? .space : .text(String(scalar))
        if fromKey { pressed[scan] = key }
        return runtime.hostInput(.keyPress) {
            let event = KeyEvent(key: key, mods: textMods)
            let deliver = {
                runtime.withKeyFallback(KeyFallback.native) {
                    runtime.keyDown(event, isRepeat: repeated, at: now)
                }
            }
            if !fromKey || composed { return deliver() }
            return route?(event, deliver) ?? deliver()
        }
    }
}

#if os(Windows)
/// The waker can outlive the window (e.g. an outstanding network task). Detaching while
/// holding the same lock as PostMessage makes HWND destruction safe against concurrent wakes.
final class Win32Wake: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = WakeGate()
    private var window: OpaquePointer?

    init(_ window: OpaquePointer) { self.window = window }
    var isPending: Bool { gate.isPending }
    func clear() { gate.clear() }
    func post() {
        gate.wake {
            lock.withLock {
                guard let window else { return false }
                rune_win_wake(window)
                return true
            }
        }
    }
    func detach() {
        lock.withLock { window = nil }
        gate.clear()
    }
}

@MainActor
class Win32Callback {
    func receive(_ event: RuneWinEvent) -> Int32 { 0 }
}

func dispatchWin32(_ context: UnsafeMutableRawPointer?, _ event: UnsafePointer<RuneWinEvent>?) -> Int32 {
    guard let context, let event else { return 0 }
    // rune_win_run dispatches WNDPROC synchronously on the main thread that entered it.
    let owner = Unmanaged<Win32Callback>.fromOpaque(context).takeUnretainedValue()
    let address = UInt(bitPattern: event)
    return MainActor.assumeIsolated {
        owner.receive(UnsafePointer<RuneWinEvent>(bitPattern: address)!.pointee)
    }
}

private struct Win32HostError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
private enum WindowsGPUWindows {
    static var active = 0
}

@MainActor
final class Win32Session<State>: Win32Callback, DesktopWindowSession {
    var inspection: InspectionWindow?
    var inspectionCompositor: AnyCompositor<State>? { app.compositorValue }
    func requestInspectionDraw() { wake.post() }
    let windowFrame: DesktopWindowFrame
    var payloadRouter: DesktopPayloadRouter?
    var payloadClock: Double { elapsed }
    func requestPayloadDraw() {
        settledFrame = nil
        wake.post()
    }
    let window: OpaquePointer
    let runtime: Runtime<State>
    private var renderer: PortableGLRenderer?
    private let materials: WindowsAcrylic
    private let gpuLoss: WindowGpuLoss
    private var directRecovery = WindowDeviceRecovery()
    private var directContextNeeded = false
    private var reopeningDirectContext = false
    private var graphics = HiddenWindowGraphics()
    private var parkedRenderer: ParkedWindowRenderer?
    private var gpuStopped: Bool { gpuLoss.failed || directRecovery.failure != nil }
    private var cpuBoot: WindowsCPUWindow?
    private let canRecoverOnCPU: Bool
    private var accessibility: WindowsAccessibilityHost?
    private let nativeViewHost = WindowsNativeViews()
    private enum StartupWork { case ready, hooks, gpu, accessibility, ime, done }
    private var startupWork = StartupWork.done
    private let shortcuts: ShortcutGuard
    private let menus: WindowsMenu<State>
    private let popups: WindowsPopup<State>
    private let taskbar: WindowsTaskbar
    let shared: AppShared<State>
    let startedAt = RuneExecutionContext.hostUptime
    private let followAppearance: Bool
    private let forceReducedMotion: Bool
    private let timeScale: Double
    private var frameCap: FrameCap
    private var pollPace = PollPace.idle
    private var settledFrame: DesktopRestingFrame?
    private var surfaceRevisions = PresentedSurfaceRevisions()
    private var surfaceGeneration = WindowSurfaceGeneration()
    private var sessionRevalidation = Win32SurfaceRevalidation()
    private var invalidSessionSurface = false
    private var visualRecovery = Win32VisualRecovery()
    private var drawing = false
    private let fileDialogPresenter = DesktopFileDialogPresenter()
    private var windowRest = WindowRestTimer()
    private var pressure: MemoryPressureWatch.Subscription?
    private var deferredRest: WindowRestMachine.Effect?
    #if canImport(CRuneMedia)
    private lazy var videoLayers = WindowsVideoLayers(window: window, hwnd: rune_win_hwnd(window), wake: wake)
    #endif
    private var elapsed: Double {
        let wall = RuneExecutionContext.hostUptime
        let time = (wall - startedAt) * timeScale
        return inspection?.nativeTime(time, at: wall, scale: timeScale) ?? time
    }
    let app: App<State>
    private let reports: FrameReports<State>?
    private let windowScript: WindowScriptPlayback?
    private var presentTracker = DXGIPresentTracker()
    private var presentEpoch: UInt64 = 0
    private var damageCopyRing = CopyRing()
    private var presentTimer: Double?
    private let nativeTrace: NativeWindowTrace?
    let placementDelivery = WindowPlacementDelivery()
    private let handle: WindowHandle
    private let surfaceMeter: SurfaceMeter
    /// `App.keepAwake` / `Tx.setKeepAwake` hold via SetThreadExecutionState (`38695c064`).
    private var keepAwakeHost: DesktopKeepAwakeHost<State>?
    private let wake: Win32Wake
    private var pollOnlyRequests = false
    private var quietUpdate = false
    private var windowHooks: WindowHooks
    private var finished = false
    private var quitHookDelivered = false
    var closedForCleanup = false
    var requestedApplicationQuit = false
    var closesWindowGroup: (() -> Bool)?
    var running: Bool { rune_win_running(window) > 0 }
    private var dpi = Win32DpiScale.baseDPI
    private var dragHitSync = Win32DragHitSync()
    private let underWine = rune_win_running_under_wine() != 0
    private var keyboard = Win32Keyboard()
    private let imeHost = WindowsImeHost()
    private let inputPane = WindowsInputPane()
    private var first = WindowFirstFrame.opened(at: RuneExecutionContext.hostUptime)
    var firstFrame: Bool { !first.notified }
    fileprivate var bootPhase = -1.0
    private var files: [DroppedFile] = []
    private var dropTarget: OpaquePointer?
    private var touchpad: Win32TouchpadHost?
    private let resizeSession: WindowsResizeSession?
    private let surfaceConfiguration = WindowsSurfaceConfiguration()
    private let modalFrames: WindowsModalFrames
    private let dragSource = Win32DragSource()
    private var nativePointer = DesktopWindowPointer()
    private var cursor: Cursor?
    private var nativeCursor = Win32Cursor()
    private var cursorDPI: UInt32 = 0
    private var title: String?
    private var visible = false
    private var lastClientPhysicalSize: (Int32, Int32)?
    private var look = Win32WindowLook.due
    private var cover = CoveredWindowDriver()
    private var coveredDraw = Win32CoveredDraw()
    private var drawFailure: (any Error)?
    var failure: (any Error)? {
        if let drawFailure { return drawFailure }
        return rune_win_running(window) < 0 ? Win32HostError(message: "Activating the window's WGL context failed") : nil
    }

    init(window: OpaquePointer, runtime: Runtime<State>, renderer: PortableGLRenderer?, cpuBoot: WindowsCPUWindow?,
         app: App<State>, handle: WindowHandle, wake: Win32Wake, parsed: ToolingArgs, bindings: WindowLaunchBindings?,
         windowScript: WindowScriptPlayback?,
         limits: ((Float, Float), (Float, Float)?)) throws {
        let frame = DesktopWindowFrame(limits: limits)
        frame.anchor = app.resizeAnchorValue
        frame.setAspectRatio(app.contentAspectRatioValue, window: window)
        windowFrame = frame
        // Standard OS-decorated windows get a Win32 menu bar; custom-titlebar and borderless
        // windows keep it unattached so Rune's custom chrome is not clobbered. It attaches while
        // the window is still hidden and before centering adjusts for the taller non-client
        // area, so the first frame appears centred with no jump (5edfbe9aa).
        let menus = WindowsMenu(window: window, shared: app.sharedHandle.shared, attached: Win32MenuBar.shouldAttach(
            customTitlebar: app.customTitlebar != nil,
            borderless: app.windowOptionsValue.borderless || app.chromeStyle.borderless))
        menus.synchronize()
        self.menus = menus
        if WindowPlacementPolicy.shouldCenterOnCreate(
            centered: app.creationPlacement == .centered,
            optionsPosition: app.windowOptionsValue.position,
            logicalPosition: app.placementConfig.logicalPosition,
            hasPlaceRequest: false,
            reopenPosition: nil
        ) {
            frame.centerBeforeShow(window: window)
        }
        nativeTrace = try NativeWindowTrace(args: parsed, recordsDrawables: false)
        followAppearance = parsed.darkOverride == nil && app.dark == nil
        forceReducedMotion = parsed.reducedMotion
        self.timeScale = parsed.timeScale.isFinite && parsed.timeScale > 0 ? parsed.timeScale : 1
        self.window = window
        materials = WindowsAcrylic(window: window)
        resizeSession = WindowsResizeSession(window: window, policy: app.resizeSyncMode)
        modalFrames = WindowsModalFrames(resize: resizeSession) { rune_win_modal_timer(window, $0) != 0 }
        self.runtime = runtime
        runtime.setHasNativeMenubar(menus.hasNativeMenubar)
        runtime.attachNetworkWatch()
        pressure = MemoryPressureWatch.Subscription(waker: runtime.waker)
        runtime.takesDragOutAfterFrame = true
        if let renderer { runtime.installGpuTier(renderer.adapter) }
        else { runtime.installCpuTier(cpuBoot?.cpuTier) }
        rune_win_composition_topmost(window, app.windowsWindowValue.compositionTopmost ? 1 : 0)
        runtime.windowEffects.windowsBackdrop.frame = .init(
            isOverlay: runtime.nativeOverlay,
            borderless: app.windowOptionsValue.borderless || app.chromeStyle.borderless,
            ownFrame: app.customTitlebar != nil,
            undecoratedShadow: app.windowsWindowValue.undecoratedShadow ?? false
        )
        if app.windowOptionsValue.transparent { runtime.windowEffects.pendingTransparent = true }
        let backdrop = app.windowBackdropValue.resolvingFallback(app.windowOptionsValue.windowBackdrop)
        if backdrop.isActive { runtime.sync2921.pendingWindowBackdrop = backdrop }
        self.renderer = renderer
        self.cpuBoot = cpuBoot
        canRecoverOnCPU = app.gpuLossPolicyValue == .recover && cpuBoot != nil
        let gpuLoss = WindowGpuLoss(policy: app.gpuLossPolicyValue)
        gpuLoss.attach(to: renderer?.gpuTracker, shared: app.sharedHandle.shared, handle: handle, waker: runtime.waker)
        self.gpuLoss = gpuLoss
        self.shared = app.sharedHandle.shared
        self.shortcuts = bindings?.take(waker: runtime.waker) ?? ShortcutGuard.attach(
            shared: app.sharedHandle.shared, wake: runtime.waker, headless: false)
        self.popups = WindowsPopup(window: window, runtime: runtime)
        self.app = app
        frameCap = FrameCap(ambientFps: app.ambientFpsValue, unfocusedFps: app.unfocusedFpsValue)
        self.windowHooks = WindowHooks(
            onWindow: app.onWindowHook,
            onWindowReleased: app.onWindowReleasedHook,
            onReady: app.onReadyHook
        )
        reports = FrameReports.forApp(app, windowKey: handle.key)
        self.handle = handle
        self.windowScript = windowScript
        handle.installMinimizedQuery(for: window, shown: handle.isVisible)
        app.sharedHandle.shared.bindMinimizedWindow(handle)
        self.surfaceMeter = SurfaceMeter(name: handle.key)
        handle.attachSurfaceMeter(surfaceMeter)
        runtime.attachGpuWindowHandle(handle)
        runtime.surfaceMeter = surfaceMeter
        self.wake = wake
        rune_win_enable_redraw_turns(window)
        rune_win_defer_startup_hooks(window)
        if rune_win_screen_reader() != 0 {
            accessibility = WindowsAccessibilityHost(window: rune_win_hwnd(window), runtime: runtime)
        }
        self.taskbar = WindowsTaskbar(window: rune_win_hwnd(window))
        if renderer != nil { WindowsGPUWindows.active += 1 }
        runtime.wallStart = self.timeScale == 1 ? startedAt : nil
        runtime.accessibilityActivity.hostTimeScale = self.timeScale
        keepAwakeHost = DesktopKeepAwakeHost(handle: handle, runtime: runtime,
                                             requested: app.keepAwakeValue, reason: app.title)
    }

    private func syncCaption() {
        guard let base = app.customTitlebar,
              !app.windowOptionsValue.borderless, !app.chromeStyle.borderless else { return }
        let resolved = runtime.viewTitlebarOverride.over(base)
        let height = resolved.height
        let mirrored = RuneLabels.shared.isRTL
        var native = RuneWinCaption()
        guard rune_win_caption_controls(window, height, mirrored ? 1 : 0,
                                        resolved.hasControls ? 1 : 0, &native) != 0 else { return }
        let button: TitlebarCaptionButton? = switch native.button {
        case 1: .minimize
        case 2: .maximize
        case 3: .close
        default: nil
        }
        let state: TitlebarCaptionState = button.map {
            native.pressed != 0 ? .pressed($0, over: native.over != 0) : .hovered($0)
        } ?? .idle
        runtime.syncWindowsCaption(TitlebarCaption(height: height, hidden: native.hidden != 0, mirrored: mirrored,
                                                   maximized: native.maximized != 0, minimizable: native.minimizable != 0,
                                                   maximizable: native.maximizable != 0, state: state))
    }

    private func syncDisplayRenderingInfo() {
        let fallbackScale = Double(Win32DpiScale.scaleFactor(forDPI: dpi))
        if let info = DesktopDisplays.windowsRenderingInfo(forWindow: window, fallbackScale: fallbackScale) {
            _ = runtime.setDisplayRenderingInfo(info)
            if runtime.textSystem.shouldRefreshSubpixelOrder {
                let order: SubpixelOrder
                switch info.subpixelLayout {
                case .rgb: order = .rgb
                case .bgr: order = .bgr
                case .unknown: order = .refreshSystemOrder()
                default: order = .flat
                }
                runtime.setDetectedSubpixelOrder(order)
            }
        } else if runtime.textSystem.shouldRefreshSubpixelOrder {
            runtime.setDetectedSubpixelOrder(.refreshSystemOrder())
        }
    }

    private weak var displayRun: DesktopDisplayRun?

    func attachDisplays(_ displayRun: DesktopDisplayRun) {
        self.displayRun = displayRun
        displayRun.attach(app: app, runtime: runtime, now: { [weak self] in
            guard let self, self.running else { return nil }
            return self.elapsed
        }, redraw: { [weak self] in self?.requestPayloadDraw() })
    }

    func start() {
        WindowsWordSegmenter.start()
        runtime.setGpuResourcesHosted(true)
        if renderer != nil { rune_win_manage_context_loss(window) }
        OpenGLWarmup.shared.reopen()
        if let renderer { OpenGLWarmup.shared.attach(renderer, app: shared, wake: runtime.waker) }
        DesktopPopupRegistry.connect(handle, window: window, wake: runtime.waker)
        menus.synchronize()
        runtime.setHasNativeMenubar(menus.hasNativeMenubar)
        syncCaption()
        if app.displayRenderingInfoValue == nil {
            syncDisplayRenderingInfo()
        }
        windowHooks.announce(handle)
        placementDelivery.announce(app: app, runtime: runtime, sample: handle.placement)
        bootPhase = rune_win_boot_end("session_start", bootPhase)
        rune_win_set_menu_query(window, win32MenuQueryScope)
        rune_win_start(window, Unmanaged.passUnretained(self).toOpaque(), dispatchWin32,
                       OpenInactiveLaunch.openInactive(app: app.isOpenInactive || inspection?.backgroundLocked == true) ? 1 : 0,
                       app.windowOptionsValue.visible && !app.isWindowless ? 1 : 0)
    }

    func cancelSessionMenus() {
        popups.cancel()
        fileDialogPresenter.cancel(runtime: runtime, at: elapsed)
    }

    func runSessionQuitHook() {
        guard !quitHookDelivered else { return }
        quitHookDelivered = true
        runtime.dispatchQuit(at: elapsed)
    }

    func cancelSessionQuit() { quitHookDelivered = false }

    var windowScriptDeadline: Double? { gpuStopped ? nil : windowScript?.nextDeadline }

    func endRedrawTurn() -> Bool {
        if running && !drawing { revalidateSessionSurface() }
        if running && !drawing && !gpuStopped {
            renderer?.releaseTimerIfUnobserved(reports?.obsFastPathTarget != nil) {
                rune_win_make_current(window) != 0
            }
        }
        if running && !gpuStopped && windowScript == nil && inputPane.takeWake() { wake.post() }
        // Pump between messages, including on a busy queue that starves WM_TIMER.
        if running, !gpuStopped, windowScript?.pump(in: runtime, reports: reports) == true {
            wake.post()
        }
        return rune_win_end_redraw_turn(window, visible && cover.canDraw ? 1 : 0) != 0
    }

    var startupWorkOwed: Bool {
        // A queue full of app wakes can postpone WM_TIMER. Its deadline still
        // starts a hidden window on a busy thread, and the native timer wakes an idle one.
        if let deadline = first.readyDeadline, deadline <= RuneExecutionContext.hostUptime {
            queueStartupWork()
        }
        return startupWork != .done
    }

    private func queueStartupWork() {
        if first.takeReady() { startupWork = .ready }
    }

    func performStartupTurn() {
        guard startupWorkOwed, !finished else { return }
        switch startupWork {
        case .ready:
            startupWork = .hooks
            LaunchMarks.timed(("startup.ready.begin", "startup.ready.end")) {
                app.onReadyHook?(handle)
                ReadySignal.ready()
            }
            LaunchMarks.spanNote("startup.ready", "ran")
        case .hooks:
            startupWork = cpuBoot?.idleStartOwed == true ? .gpu : accessibility == nil ? .accessibility : .ime
            LaunchMarks.timed(("startup.hooks.begin", "startup.hooks.end")) {
                if dropTarget == nil {
                    dropTarget = LaunchMarks.timed(("startup.hook.drop_target.begin", "startup.hook.drop_target.end")) {
                        rune_win_drop_attach(window)
                    }
                    LaunchMarks.spanNote("startup.hook.drop_target", dropTarget == nil ? "failed" : "installed")
                } else {
                    LaunchMarks.spanNote("startup.hook.drop_target", "present")
                }
                if windowScript == nil && !gpuStopped { inputPane.install(window) }
                if windowScript == nil && touchpad == nil {
                    touchpad = LaunchMarks.timed(("startup.hook.direct_manipulation.begin", "startup.hook.direct_manipulation.end")) {
                        Win32TouchpadHost(window)
                    }
                    LaunchMarks.spanNote("startup.hook.direct_manipulation", touchpad == nil ? "failed" : "installed")
                }
                let result = LaunchMarks.timed(("startup.hook.session_lock.begin", "startup.hook.session_lock.end")) {
                    rune_win_session_lock_result(window)
                }
                let lockStatus = switch result {
                case 1: "installed"
                case -1: "no_exports"
                case -2: "no_window"
                default: "register_failed"
                }
                LaunchMarks.spanNote("startup.hook.session_lock", lockStatus)
            }
            LaunchMarks.spanNote("startup.hooks", "ran")
            if cpuBoot?.only == true { LaunchMarks.spanNote("startup.gpu.start", "skipped_cpu_only") }
        case .gpu:
            startupWork = accessibility == nil ? .accessibility : .ime
            cpuBoot?.startGPU(window)
            if let tier = cpuBoot?.cpuTier, runtime.setRenderTier(tier) { wake.post() }
        case .accessibility:
            startupWork = .ime
            accessibility = WindowsAccessibilityHost(window: rune_win_hwnd(window), runtime: runtime)
            LaunchMarks.mark("window.a11y")
            accessibility?.update(runtime)
        case .ime:
            startupWork = .done
            if !gpuStopped && windowScript == nil && DesktopPopupRegistry.attachment(handle) == nil {
                imeHost.prewarm(runtime, window: window)
            }
        case .done:
            break
        }
    }

    func endSession() {
        guard running else { return }
        if !closedForCleanup { _ = runtime.dispatchClose(at: elapsed) }
        rune_win_show(window, 0)
        rune_win_exit(window)
    }

    func vanishForExit() {
        if running && !finished { rune_win_show(window, 0) }
    }

    func releaseSessionWindow() {
        windowHooks.release(handle, hasWindow: true)
    }

    func finish(deliverQuit: Bool = true) {
        guard !finished else { return }
        finished = true
        sessionRevalidation.reset()
        inputPane.close(runtime)
        runtime.detachNetworkWatch()
        pressure = nil
        materials.teardown(runtime)
        nativePointer.close(window: window)
        modalFrames.destroy()
        resizeSession?.cancel(.destroy)
        touchpad?.close()
        touchpad = nil
        gpuLoss.disconnect()
        stopPresentationTracking()
        runtime.closeFrameCaptureHost()
        runtime.presentShutdown()
        fileDialogPresenter.cancel(runtime: runtime, at: elapsed)
        DesktopPopupRegistry.disconnect(handle)
        runtime.setGpuResourcesHosted(false)
        // Notify `App.onWindowReleased` synchronously while the native HWND is still valid (#2970).
        windowHooks.release(handle, hasWindow: true)
        RuneStartup.started { try nativeTrace?.finish() }
        defer { runtime.cancelPreparedText() }
        closesWindowGroup = nil
        popups.close()
        rune_win_drag_cancel(rune_win_hwnd(window))
        shortcuts.close()
        wake.detach()
        AppMenuBridge.markRunning(shared, running: false)
        menus.close()
        runtime.setHasNativeMenubar(false)
        if deliverQuit { runSessionQuitHook() }
        keepAwakeHost?.close()
        accessibility?.close()
        taskbar.close()
        nativeViewHost.detach()
        #if canImport(CRuneMedia)
        videoLayers.clear()
        #endif
        rune_win_drop_detach(dropTarget)
        dropTarget = nil
        discardParkedRenderer()
        if let renderer {
            WindowsGPUWindows.active -= 1
            if rune_win_make_current(window) != 0 {
                renderer.close()
            } else {
                renderer.abandon()
            }
        }
        cpuBoot = nil
        rune_win_destroy(window)
        shared.setVisible(false)
    }

    private func minimizeIfEligible() {
        guard visible, app.windowOptionsValue.permitsDesktopMinimize(chrome: app.chromeStyle) else { return }
        rune_win_minimize(window)
        placementDelivery.markDirty()
    }

    func applyHandle(_ request: WindowHandleRequest) {
        if gpuStopped && LatchedWakeAction.classify(request) == .drop { return }
        switch request {
        case .close: rune_win_request_close(window)
        case .minimize: minimizeIfEligible()
        case .open, .focus:
            if request == .open { rune_win_show(window, 1) }
            if inspection?.backgroundLocked != true { _ = rune_win_focus_shown(window) }
        case .show:
            var current = RuneWinPlacement()
            if rune_win_placement(window, &current) == 0 || current.minimized == 0 { rune_win_show(window, 1) }
        case .hide: hide()
        case let .setPosition(x, y):
            runtime.cancelFirstFitCentering()
            rune_win_place(window, 1, x, y, 0, 0, 0)
        case let .resize(w, h, animate): windowFrame.apply(WindowFrameRequest(size: (w, h), animate: animate), to: window, runtime: runtime)
        case .setFrame(let request): windowFrame.apply(request, to: window, runtime: runtime)
        case let .setOuterFrame(x, y, width, height):
            windowFrame.setOuterFrame((x, y), size: (width, height), window: window, runtime: runtime)
        case .zoom:
            guard running, app.windowOptionsValue.resizable, !runtime.isFullScreen(), runtime.liveVisible else { break }
            windowFrame.supersedeFrameMove()
            runtime.windowEffects.windowsBackdrop.forceReapply = true
            rune_win_titlebar(window, 1)
        case .center: windowFrame.apply(WindowFrameRequest(center: true), to: window, runtime: runtime)
        case .setTitle(let value):
            runtime.windowTitle = value
            syncTitle()
        case .setAlwaysOnTop(let on): rune_win_topmost(window, on ? 1 : 0)
        case .flash(let on): requestAttention(on ? .informational : nil)
        case .requestAttention(let attention): requestAttention(attention)
        case .setTaskbar(let state): taskbar.set(state)
        case .setClickThrough(let on): _ = rune_win_click_through(window, on ? 1 : 0)
        case .opacity, .bindOpacity, .setTransparent:
            runtime.receiveWindowEffect(request, at: elapsed, painting: visible && cover.canDraw)
            wake.post()
        }
    }

    func applyReopenRequests() { processRequests(at: elapsed) }

    private func syncTitle() {
        guard let next = runtime.windowTitle, next != title else { return }
        title = next
        (Array(next.utf16) + [0]).withUnsafeBufferPointer { rune_win_set_title(window, $0.baseAddress) }
    }

    private func requestAttention(_ attention: Attention?) {
        let parameters = WindowAttentionRequest(attention).windows
        rune_win_request_attention(window, parameters.flags, parameters.count)
    }

    private func applyRuntimeShell(closing: Bool = false) {
        if let request = runtime.takeWindowAttentionRequest() { requestAttention(request.attention) }
        syncTitle()
        let action = runtime.takeNativeShellAction()
        if requestedApplicationQuit {
            rune_win_exit(window)
            return
        }
        switch action {
        case .quit(let after):
            requestApplicationQuit(relaunch: after == .relaunch)
            if requestedApplicationQuit { rune_win_exit(window) }
        case .programmaticClose: rune_win_request_close(window)
        case .userClose:
            if !closing { _ = closeRequested(fromUser: true, at: elapsed) }
        case .minimize:
            if !closing { minimizeIfEligible() }
        case .none: break
        }
    }

    private func closeRequested(fromUser: Bool, at now: Double) -> Bool {
        let cleanup = QuitCleanupRegistry.shared
        guard running, !cleanup.isActive, !cleanup.hasPendingQuit,
              !fromUser || app.windowOptionsValue.closable,
              runtime.requestNativeClose(fromUser: fromUser, hook: app.onCloseRequestHook, at: now)
        else { return false }
        if app.keepsRunning {
            hide()
            return false
        }
        if closesWindowGroup?() == true && cleanup.hasHooks {
            closedForCleanup = true
            requestApplicationQuit(relaunch: runtime.relaunchRequested, terminateOpen: true)
            return false
        }
        // A sibling can own the native menu loop when the last primary closes.
        rune_win_exit(window)
        return true
    }

    private func processRequests(at now: Double, pollHidden: Bool = false, appWake: Bool = false) {
        wake.clear()
        if !drawing { pollMemoryPressure(at: now) }
        let drained = MainQueueDispatcher.shared.drain()
        let compositor = appWake && !gpuStopped && !directContextNeeded && renderer?.gpuTracker.isLost != true
            ? app.compositorValue : nil
        runtime.prepareOffscreenInput(compositor, at: now)
        shortcuts.drain()
        _ = runtime.takeHoldFrame()
        let request = shortcuts.withReceiving { shared.applyStateUpdates(to: runtime, at: now) }
        pollOnlyRequests = drained == 0 && request.pollOnly
        quietUpdate = drained == 0 && runtime.keepResting(
            after: request, at: now, compositorAnimating: app.compositorValue?.isAnimating == true)
        if !request.orderedUpdates.isEmpty {
            runtime.armInputHold(canHold: canHoldInputFrame && request.pollOnly)
        } else if drained != 0 || !request.isEmpty {
            runtime.releaseInputHold()
        }
        menus.synchronize()
        runtime.setHasNativeMenubar(menus.hasNativeMenubar)
        if request.quit || request.relaunch { requestApplicationQuit(relaunch: request.relaunch || runtime.relaunchRequested) }
        if requestedApplicationQuit || runtime.quitRequested {
            applyRuntimeShell()
            return
        }
        if request.showsWindow, !visible, !gpuStopped, appWake || pollHidden || request.woken {
            guard runtime.pollHiddenBeforeShow(at: now, applyShell: {
                applyRuntimeShell()
                return running && !finished && !requestedApplicationQuit
            }) else { return }
        }
        let position = request.physicalPosition(scale: Double(runtime.windowScale()))
        let size = request.place?.size
        if position != nil || size != nil {
            if position != nil { runtime.cancelFirstFitCentering() }
            rune_win_place(window, position == nil ? 0 : 1, position?.0 ?? 0, position?.1 ?? 0,
                           size == nil ? 0 : 1, size.map { nativeDimension($0.x) } ?? 0, size.map { nativeDimension($0.y) } ?? 0)
        }
        if let display = request.place?.nativeTarget, let placement = request.place?.placement {
            windowFrame.place(on: display, placement: placement, request: request.place,
                              window: window, runtime: runtime)
        }
        switch request.window {
        case .close:
            if !runtime.closeWindowRequested { rune_win_request_close(window) }
        case .open: applyHandle(.open)
        case .show: applyHandle(.show)
        case .hide: hide()
        case .none: break
        }
        if request.activation == .minimize { _ = runtime.minimizeStep(.asked) }
        if request.window != .open {
            if request.activation == .activate { applyHandle(.open) }
            if request.activation == .focus { applyHandle(.focus) }
        }
        if gpuStopped {
            _ = runtime.hiddenWake(at: now)
            applyRuntimeShell(closing: request.window == .close)
            return
        }
        func shell() {
            if pollHidden && !visible && !quietUpdate && !request.showsWindow {
                _ = runtime.drainHiddenProducer(at: now, launcher: false)
            }
            if runtime.toggleMaximizedRequested {
                runtime.toggleMaximizedRequested = false
                rune_win_titlebar(window, 1)
            }
            runtime.applyDesktopFullScreen(window)
            applyRuntimeShell(closing: request.window == .close)
            windowFrame.drain(runtime, window: window)
            runtime.applyDesktopWindowEffects(window, handle: handle, at: now, shown: visible, painting: cover.canDraw)
        }
        if running, !finished, request.window != .close, let renderer, OpenGLWarmup.shared.pending(renderer) {
            guard rune_win_make_current(window) != 0 else {
                renderer.gpuTracker.markLost(reason: "OpenGL activation failed during GPU warm-up")
                return
            }
            OpenGLWarmup.shared.drain(renderer)
            if renderer.gpuTracker.isLost || gpuStopped { return }
        }
        if running, !finished, request.window != .close, let compositor,
           let update = runtime.runOffscreenTurn(
            compositor,
            gpu: renderer.flatMap { rune_win_make_current(window) != 0 ? OffscreenGPU($0) : nil },
            invalidate: {
                settledFrame = nil
                renderer?.releaseDamageCopy()
            },
            applyShell: shell
           ) {
            if update.redraw { quietUpdate = false }
            return
        }
        shell()
        if running && !finished && inspection == nil { runtime.flushDesktopLinksAndPaths() }
        if running && !finished && visible && request.window != .close && inspection == nil {
            fileDialogPresenter.pump(runtime: runtime, parent: UInt(bitPattern: rune_win_hwnd(window)), at: now)
        }
    }

    func windowUnseen() {
        if let cpuBoot {
            cpuBoot.clock.stop()
            _ = rune_win_cpu_pace(window, 0)
        }
        modalFrames.pause()
        resizeSession?.cancel(.hide)
        flushTouchpad(at: elapsed, cancel: true)
        stopPresentationTracking()
        surfaceMeter.setPacing(.idle)
        #if canImport(CRuneMedia)
        videoLayers.clear()
        #endif
        stepRest(.unseen)
    }

    private func stepRest(_ event: WindowRestMachine.Event) {
        let (effect, timer) = windowRest.step(event)
        switch timer {
        case .keep: break
        case .cancel: rune_win_rest_timer(window, -1)
        case .arm(let due):
            let delay = max(1, ceil((due - RuneExecutionContext.hostUptime) * 1000))
            rune_win_rest_timer(window, Int32(delay))
        }
        guard let effect else { return }
        if drawing {
            if deferredRest != .giveBackAll && (effect != .trimUnused || deferredRest == nil) {
                deferredRest = effect
            }
        } else {
            giveBack(effect)
        }
    }

    private func giveBack(_ effect: WindowRestMachine.Effect) {
        finishRest(runtime.trimForWindowRest(effect, at: elapsed))
    }

    private func pollMemoryPressure(at now: Double) {
        guard running, !finished, !gpuStopped, pressure?.takeWarning() == true else { return }
        let all = !visible || !cover.canDraw
        finishRest(runtime.memoryWarning(all: all, launcher: false, at: now))
    }

    // rune_win_trim_gpu binds and restores the right context even when
    // focus changes from a nested modal loop during another window's draw.
    private enum GPUTrim: Int32 {
        case unused, all, active, afterViewClose, focus, blur
    }

    private func finishColdTrim(framed: Bool) {
        guard running, !finished, !gpuStopped else { return }
        runtime.finishWindowColdTrim(framed: framed) {
            if renderer != nil { rune_win_trim_gpu(window, GPUTrim.afterViewClose.rawValue) }
            else { cpuBoot?.giveBack(.trimUnused) }
        }
    }

    private func finishRest(_ delivery: WindowRestDelivery) {
        let effect = delivery.effect
        cpuBoot?.giveBack(effect)
        // Native code binds this window's WGL context and restores the previous one.
        if renderer != nil {
            let mode: GPUTrim = effect == .trimUnused ? .active : (effect == .giveBackAll ? .all : .unused)
            rune_win_trim_gpu(window, mode.rawValue)
        }
        flushRest(delivery)
    }

    private func flushRest(_ delivery: WindowRestDelivery) {
        delivery.flush(
            shell: {
                applyRuntimeShell()
                guard running, !finished, !requestedApplicationQuit else { return }
                if runtime.toggleMaximizedRequested {
                    runtime.toggleMaximizedRequested = false
                    rune_win_titlebar(window, 1)
                }
                runtime.applyDesktopFullScreen(window)
                windowFrame.drain(runtime, window: window)
                runtime.applyDesktopWindowEffects(window, handle: handle, at: elapsed, shown: visible, painting: cover.canDraw)
                if inspection == nil {
                    runtime.flushDesktopLinksAndPaths()
                    if visible {
                        fileDialogPresenter.pump(runtime: runtime, parent: UInt(bitPattern: rune_win_hwnd(window)), at: elapsed)
                    }
                }
            },
            publish: {
                let shown = running && !finished && visible
                shared.setVisible(shown)
                handle.updateVisibility(shown, minimized: !shown && running && !finished && rune_win_query_minimized(UInt(bitPattern: rune_win_hwnd(window))) > 0)
            },
            ended: { !running || finished || requestedApplicationQuit || QuitCleanupRegistry.shared.hasPendingQuit },
            frameRequested: { visible && cover.canDraw && rune_win_has_redraw(window) != 0 },
            schedule: { scheduleRestWake() }
        )
    }

    private func scheduleRestWake() {
        let now = elapsed
        runtime.schedulePendingWakes(from: now)
        guard inspection?.clock.mode != .virtual, let due = runtime.pollWakeDeadline() else {
            rune_win_rest_wake(window, -1)
            return
        }
        let delay = ceil((due - now) / timeScale * 1000)
        rune_win_rest_wake(window, Int32(min(Double(Int32.max), max(1, delay))))
    }

    private func foundWindow(seen: Bool, at now: Double, wall: Double) {
        let moving = !seen && (runtime.loopsShown || app.compositorValue?.isAnimating == true)
        look.found(seen: seen, moving: moving, at: wall)
        guard cover.life.isCoveredBy(.windows) == seen else { return }
        if !seen {
            let opacity = runtime.windowEffects.opacity
            if WindowOpacity.shouldLandOnOcclude(current: opacity.current, target: opacity.target,
                                                  animating: opacity.isAnimating),
               let alpha = opacity.land() {
                handle.setOpacityState(alpha)
                _ = rune_win_window_opacity(window, WindowOpacity.alpha(alpha), alpha <= 0 ? 1 : 0)
            }
        }
        _ = cover.setCover(.windows, on: !seen, runtime: runtime, at: now)
        inspection?.occluded = !cover.canDraw
        if seen {
            coveredDraw.drawn()
        } else {
            windowUnseen()
        }
    }

    private func coveredDelay(at now: Double, wall: Double) -> Int32 {
        let covered = visible && cover.life.isCovered
        var due = look.deadline(covered: covered)
        if covered, let next = coveredDraw.deadline { due = due.map { min($0, next) } ?? next }
        // A fade up from zero is the one transition we cannot land on
        // occlusion. Keep its next step at display cadence, even without
        // any continuously animated content in the last rendered frame.
        if covered, runtime.windowEffects.moving {
            let next = wall + 1 / 60.0
            due = due.map { min($0, next) } ?? next
        }
        if let next = runtime.nextWakeDeadline(after: now) {
            let when = wall + max(0, (next - now) / timeScale)
            due = due.map { min($0, when) } ?? when
        }
        guard let due else { return -1 }
        return Int32(min(Double(Int32.max), max(1, ceil((due - wall) * 1000))))
    }

    private func presentGPU(_ renderer: PortableGLRenderer, frame: RenderFrame,
                            at now: Double, updateMilliseconds: Double, timing: FrameRedraw<State>?) throws -> Int {
        let reason = rune_win_whole_frames_reason(window).map { String(cString: $0) }
        renderer.setWholeFramesReason(reason)
        let compositorActivity = frame.compositorActivity(app.compositorValue)
        renderer.beginFrameTelemetry(timing, width: frame.width, height: frame.height,
                                     forcedWhole: reason ?? compositorActivity.wholeReason,
                                     meta: renderer.gpuFrameMeta(paced: rune_win_present_paced(window) != 0,
                                                                 frameLatency: app.frameLatencyValue ?? 2))
        let draws = try FrameStageEmitter.withStage(.encode) {
            try renderer.draw(frame, compositor: app.compositorValue, runtime: runtime,
                              at: now, updateMilliseconds: updateMilliseconds, activity: compositorActivity)
        }
        renderer.resolveGpuTimer()
        if runtime.hasPendingFrameCaptures { runtime.inspectPresentedGL(frame) }
        cpuBoot?.checkDrift(frame)
        // A custom compositor can change pixels outside the Rune UI damage.
        let damage = !compositorActivity.active && reason == nil ? rune_gl_last_frame_damage(renderer.handle) : -1
        rune_win_set_surface_limit(window, renderer.adapterLimits.maxTextureDimension2D)
        let visual = underWine && rune_win_backdrop_surface(window) >= 2
        let swapped = FrameStageEmitter.withStage(.present) {
            let width = Int32(frame.width), height = Int32(frame.height)
            let count = rune_win_copy_buffers(window, width, height)
            let target = count > 0
                ? CopyRingTarget.preserving(generation: rune_win_dxgi_epoch(window), bufferCount: UInt8(clamping: count))
                : .nonPreserving
            let dirty = rune_gl_last_damage_rects(renderer.handle)
            let copyTarget = compositorActivity.copyTarget(target)
            return damageCopyRing.submit(copyTarget, width: frame.width, height: frame.height, dirty: dirty, count: damage) {
                rune_win_swap_damage_copy(window, width, height, dirty, damage, $0, $1)
            }
        }
        guard swapped != 0 else {
            if rune_win_rebinding_visual(window) != 0 { throw Win32VisualRecovery.CommitFailed() }
            let message = SurfaceSetupPolicy.appendWineHwndHint(
                "Windows presentation failed", swapchain: visual ? .dxgiFromVisual : .dxgiFromHwnd,
                underWine: underWine)
            renderer.gpuTracker.markLost(reason: message)
            throw Win32HostError(message: message)
        }
        resizeSession?.presented(width: UInt32(clamping: frame.width), height: UInt32(clamping: frame.height))
        let epoch = rune_win_dxgi_epoch(window)
        if epoch != 0 && epoch != presentEpoch { rune_win_unidle_d3d_threads_soon() }
        surfaceMeter.noteDrawableExtent(width: frame.width, height: frame.height,
                                        recreated: presentEpoch != 0 && epoch != presentEpoch)
        runtime.recordPresentedDamage(damage < 0 ? nil : renderer.presentedDamageRects(), whole: reason ?? "whole")
        return draws
    }

    private func armPresentationTimer(at now: Double) {
        guard let deadline = presentTracker.nextDeadline else {
            if presentTimer != nil { rune_win_presentation_timer(window, -1) }
            presentTimer = nil
            return
        }
        // A continuous redraw stream must not indefinitely defer an earlier timer.
        guard presentTimer.map({ $0 > deadline }) ?? true else { return }
        presentTimer = deadline
        rune_win_presentation_timer(window, Int32(max(1, ((deadline - now) * 1000).rounded(.up))))
    }

    private func stopPresentationTracking() {
        presentTracker.reset()
        presentEpoch = 0
        armPresentationTimer(at: 0)
        runtime.discardPresentations()
    }

    private func submittedPresentation(at now: Double) {
        guard let clock = runtime.presentationHost(reports) else { return }
        let epoch = rune_win_dxgi_epoch(window)
        if epoch != presentEpoch {
            clock.resolveWithoutClock()
            presentTracker.reset()
            armPresentationTimer(at: now)
            presentEpoch = epoch
        }
        var raw: UInt32 = 0
        guard epoch != 0, !presentTracker.isUnsupported, rune_win_present_count(window, &raw) != 0,
              let seq = presentTracker.record(raw, at: now, refreshHz: Double(rune_win_refresh_hz(window))) else {
            runtime.submittedWithoutClock()
            return
        }
        clock.submitted(.drawable(seq), frameSeq: reports?.nextSeq)
        armPresentationTimer(at: now)
    }

    private func pollPresentation() {
        presentTimer = nil
        guard let clock = runtime.presentationClock else { return }
        guard presentEpoch != 0, presentEpoch == rune_win_dxgi_epoch(window) else {
            presentTracker.reset()
            clock.resolveWithoutClock()
            return
        }
        let pending = clock.waitingDrawables
        guard !pending.isEmpty else { presentTracker.clearWaiting(); return }
        var stats = RuneWinFrameStatistics()
        let result = rune_win_frame_statistics(window, &stats)
        let now = RuneExecutionContext.hostUptime
        let read: DXGIPresentTracker.Read = result > 0
            ? .sample(DXGIFrameStatistics(
                presentCount: stats.present_count, presentRefreshCount: stats.present_refresh_count,
                syncRefreshCount: stats.sync_refresh_count, syncQPCTime: stats.sync_qpc_time
            ))
            : (result == 0 ? .pending : .unsupported)
        var completions: [DXGIPresentTracker.Completion] = []
        let action = presentTracker.poll(
            read, at: now, qpc: stats.qpc_now, frequency: stats.qpc_frequency,
            refreshHz: Double(rune_win_refresh_hz(window)), pending: pending, into: &completions
        )
        for completion in completions {
            // Overwritten frames have no timestamp but DXGI did accept them.
            clock.completeDrawable(completion.sequence, outcome: .presented(completion.presentedAt))
        }
        if action == .stopWaiting { clock.resolveWithoutClock() }
        armPresentationTimer(at: now)
    }

    private func hide() {
        requestAttention(nil)
        rune_win_show(window, 0)
        if app.releasesGpuWhenClosed { releaseClosedGraphics() }
        else if !ImageResidency.gpuBudgetActive() { runtime.dropImages() }
    }

    private func releaseClosedGraphics() {
        guard !finished, !gpuStopped, graphics.hide() else { return }
        materials.teardown(runtime)
        windowHooks.release(handle, hasWindow: true)
        gpuLoss.disconnect()
        stopPresentationTracking()
        settledFrame = nil
        #if canImport(CRuneMedia)
        videoLayers.clear()
        #endif
        let active = renderer?.gpuTracker.isLost == false && rune_win_make_current(window) != 0
        runtime.clearGpuLoss(active ? renderer : nil, handle: handle,
                             lostEpoch: renderer?.gpuTracker.isLost == true ? renderer?.compositorDeviceKey.rawValue : nil)
        sessionRevalidation.reset()
        invalidSessionSurface = false
        visualRecovery = Win32VisualRecovery()
        surfaceGeneration.invalidate()
        app.compositorValue?.releaseGpu()
        if let renderer {
            WindowsGPUWindows.active -= 1
            if active, let parked = ParkedWindowRenderer(
                renderer, supported: !runtime.nativeOverlay, terminal: gpuStopped
            ) {
                parkedRenderer = parked
            } else if active { renderer.close() }
            else { renderer.gpuTracker.markCleanDrop(); renderer.abandon() }
            self.renderer = nil
        }
        if parkedRenderer == nil { rune_win_release_gl(window) }
        else { rune_win_park_gl(window) }
        cpuBoot?.releaseHidden()
        cpuBoot = nil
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

    private func discardParkedRenderer() {
        guard let parked = parkedRenderer else { return }
        parkedRenderer = nil
        parked.discard(current: rune_win_make_current(window) != 0)
        runtime.setGpuResourcesHosted(false)
        rune_win_release_gl(window)
    }

    private func reopenGraphics() {
        graphics.show()
        if let parked = parkedRenderer, parked.reusable, rune_win_make_current(window) != 0 {
            parkedRenderer = nil
            renderer = parked.renderer
            WindowsGPUWindows.active += 1
            OpenGLWarmup.shared.attach(parked.renderer, app: shared, wake: runtime.waker)
            gpuLoss.attach(to: parked.renderer.gpuTracker, shared: shared, handle: handle, waker: runtime.waker)
            runtime.installGpuTier(parked.renderer.adapter)
            runtime.windowEffects.windowsBackdrop.forceReapply = true
            surfaceMeter.configured()
        } else if canRecoverOnCPU {
            discardParkedRenderer()
            let cpu = WindowsCPUWindow(mode: app.cpuFirstMode.effective(),
                                       wake: wake, atlas: runtime.textSystem.glyphAtlas)
            cpuBoot = cpu
            cpu.startGPU(window)
            runtime.installCpuTier(cpu.cpuTier)
        } else {
            discardParkedRenderer()
            directContextNeeded = true
            reopeningDirectContext = true
        }
        windowHooks.announce(handle)
        placementDelivery.announce(app: app, runtime: runtime, sample: handle.placement)
        runtime.setGpuResourcesHosted(true)
        runtime.markNeedsCommit(settle: true)
        frameCap.admitOnce()
    }

    private func retireTerminalGpu() {
        inputPane.close(runtime)
        materials.teardown(runtime, lost: true)
        runtime.windDownTerminalGpu(gpuLoss.reason ?? "The window's GPU is unavailable")
        keyboard = Win32Keyboard()
        nativePointer.sync(runtime, window: window, focused: false)
        imeHost.sync(runtime, window: window, focused: false, scale: runtime.windowScale())
        popups.cancel()
        reports?.clearInput()
        frameCap.resetTiming()
        pollPace.step(.reset)
        resizeSession?.cancel(.deviceLost)
        touchpad?.close()
        touchpad = nil
        stopPresentationTracking()
        settledFrame = nil
        #if canImport(CRuneMedia)
        videoLayers.clear()
        #endif
        runtime.clearGpuLoss(renderer, handle: handle,
                             lostEpoch: renderer?.gpuTracker.isLost == true ? renderer?.compositorDeviceKey.rawValue : nil)
        sessionRevalidation.reset()
        invalidSessionSurface = false
        visualRecovery = Win32VisualRecovery()
        surfaceGeneration.invalidate()
        app.compositorValue?.releaseGpu()
        if let renderer {
            WindowsGPUWindows.active -= 1
            if !renderer.gpuTracker.isLost && rune_win_make_current(window) != 0 { renderer.close() }
            else { renderer.abandon() }
            self.renderer = nil
        }
        cpuBoot = nil
    }

    private func recoverOnCPU(_ error: any Error) -> Bool {
        guard canRecoverOnCPU, let renderer else { return false }
        materials.teardown(runtime, lost: true)
        resizeSession?.cancel(.deviceLost)
        gpuLoss.disconnect()
        stopPresentationTracking()
        let active = !renderer.gpuTracker.isLost && rune_win_make_current(window) != 0
        runtime.clearGpuLoss(active ? renderer : nil, handle: handle,
                             lostEpoch: renderer.gpuTracker.isLost ? renderer.compositorDeviceKey.rawValue : nil)
        sessionRevalidation.reset()
        invalidSessionSurface = false
        visualRecovery = Win32VisualRecovery()
        surfaceGeneration.invalidate()
        if active { renderer.close() } else { renderer.abandon() }
        self.renderer = nil
        runtime.installCpuTier(nil)
        WindowsGPUWindows.active -= 1
        let cpu = WindowsCPUWindow(mode: .off, wake: wake, atlas: runtime.textSystem.glyphAtlas)
        cpuBoot = cpu
        cpu.failedGPU(window, reason: String(describing: error))
        runtime.setRenderTier(cpu.cpuTier)
        surfaceMeter.failed(.outdated)
        // Build the next scene with complete layers and CPU glyph masks.
        wake.post()
        return true
    }

    /// A directly opened WGL surface has no live DIB underneath it. Drop the
    /// old context and all generation-bound resources after drawing unwinds,
    /// keeping the real window, input and app state alive for the replacement.
    private func retireLostContext() {
        guard let device = renderer, device.gpuTracker.isLost, !canRecoverOnCPU,
              gpuLoss.policy == .recover else { return }
        materials.teardown(runtime, lost: true)
        resizeSession?.cancel(.deviceLost)
        gpuLoss.disconnect()
        stopPresentationTracking()
        #if canImport(CRuneMedia)
        videoLayers.clear()
        #endif
        runtime.clearGpuLoss(device, handle: handle, lostEpoch: device.compositorDeviceKey.rawValue)
        app.compositorValue?.releaseGpu()
        device.abandon()
        WindowsGPUWindows.active -= 1
        renderer = nil
        directContextNeeded = true
        settledFrame = nil
        sessionRevalidation.reset()
        invalidSessionSurface = false
        visualRecovery = Win32VisualRecovery()
        surfaceGeneration.invalidate()
        surfaceMeter.failed(.outdated)
    }

    /// Return the Win32 redraw delay if a retry is pending. A good device
    /// immediately draws a full frame before ordinary pacing resumes.
    private func restoreContextIfNeeded() -> Int32? {
        guard directContextNeeded else { return nil }
        let wall = RuneExecutionContext.hostUptime
        var current = directRecovery
        var replacement: PortableGLRenderer?
        let result = current.step(at: wall, policy: GpuAdapterPicker.envPolicy(),
                                  software: false, window: handle.key, reopening: reopeningDirectContext) { _ in
            var buffer = [CChar](repeating: 0, count: 512)
            guard rune_win_recreate_gl(window, &buffer, 512) != 0 else {
                let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                throw Win32HostError(message: text.isEmpty ? "Unable to recreate the WGL surface" : text)
            }
            replacement = try PortableGLRenderer.forSurface(resolve: rune_win_gl_proc, isGLES: false)
        }
        directRecovery = current
        switch result {
        case .ready:
            guard let replacement else { return 1 }
            directContextNeeded = false
            reopeningDirectContext = false
            WindowsGPUWindows.active += 1
            renderer = replacement
            runtime.installGpuTier(replacement.adapter)
            OpenGLWarmup.shared.attach(replacement, app: shared, wake: runtime.waker)
            gpuLoss.attach(to: replacement.gpuTracker, shared: shared, handle: handle, waker: runtime.waker)
            runtime.markNeedsCommit(settle: true)
            runtime.windowEffects.windowsBackdrop.forceReapply = true
            frameCap.admitOnce()
            surfaceMeter.configured()
            return nil
        case .retry(let at):
            return Int32(max(1, min(Double(Int32.max), ceil((at - RuneExecutionContext.hostUptime) * 1000))))
        case .giveUp(let reason):
            directContextNeeded = false
            runtime.windDownTerminalGpu(reason)
            runtime.setGpuResourcesHosted(false)
            runtime.setCaptureHosted(false)
            surfaceMeter.setPacing(.failed(-1))
            handle.setFailure(reason)
            handle.updateVisibility(false)
            shared.setWindowError(reason)
            shared.setVisible(false)
            rune_win_show(window, 0)
            return -1
        }
    }

    private func present(_ frame: RenderFrame, at now: Double, updateMilliseconds: Double, timing: FrameRedraw<State>?) throws -> Int? {
        if let renderer {
            do { return try presentGPU(renderer, frame: frame, at: now, updateMilliseconds: updateMilliseconds, timing: timing) }
            catch let failure as Win32VisualRecovery.CommitFailed { throw failure }
            catch {
                if recoverOnCPU(error) { return nil }
                throw error
            }
        }
        guard let cpuBoot, visible else { return nil }
        defer {
            if renderer == nil, let tier = cpuBoot.cpuTier, runtime.setRenderTier(tier) { wake.post() }
        }
        let painted = try cpuBoot.present(frame, runtime: runtime, to: window)
        let moving = runtime.isAnimating || app.compositorValue?.isAnimating == true
        guard let candidate = cpuBoot.takeGPU(window, frame: frame, animating: moving,
                                             inputPending: runtime.hasPendingInput) else { return painted ? 1 : nil }
        do {
            // Present the same scene the DIB just painted before releasing its retained pixels.
            let draws = try LaunchMarks.timed(("startup.gpu.handover_frame.begin", "startup.gpu.handover_frame.end")) {
                // The DIB remains the fallback until presentation succeeds.
                // This also covers a custom compositor reattaching text.
                let previous = candidate.retainCPUForHandover
                candidate.setRetainCPUForHandover(true)
                defer { candidate.setRetainCPUForHandover(previous) }
                return try presentGPU(candidate, frame: frame, at: now, updateMilliseconds: updateMilliseconds, timing: timing)
            }
            renderer = candidate
            OpenGLWarmup.shared.attach(candidate, app: shared, wake: runtime.waker)
            gpuLoss.attach(to: candidate.gpuTracker, shared: shared, handle: handle, waker: runtime.waker)
            runtime.installGpuTier(candidate.adapter)
            let atlas = runtime.textSystem.glyphAtlas
            atlas.fillMasks(on: nil)
            // Reapply this device’s outline lane and row limit after detaching the CPU pool.
            candidate.attachText(atlas)
            self.cpuBoot = nil
            WindowsGPUWindows.active += 1
            GpuEvents.presented()
            return draws
        } catch {
            candidate.close()
            runtime.cpuTakesAtlasesBack()
            cpuBoot.failedGPU(window, reason: String(describing: error))
            return painted ? 1 : nil
        }
    }

    private func flushTouchpad(at now: Double, cancel: Bool = false) {
        guard let touchpad, touchpad.shouldPoll, !finished, !gpuStopped else { return }
        let (steps, mods) = touchpad.poll(cancel: cancel)
        guard !steps.isEmpty, !finished else { return }
        LaunchMarks.firstInput("touchpad")
        if visible && !cancel { foundWindow(seen: true, at: now, wall: RuneExecutionContext.hostUptime) }
        noteDeferredInput()
        let scale = Win32DpiScale.scaleFactor(forDPI: dpi)
        for step in steps {
            let kind: HostInputKind
            switch step {
            case .wheel: kind = .wheel
            case .pinch: kind = .magnify
            case .resetViewport: continue
            }
            if runtime.hostInput(kind, { runtime.dispatchTouchpad(step, scale: scale, mods: mods, now: now) }) {
                settledFrame = nil
            }
        }
    }

    /// Defer checking COM objects until the outer window turn. Session and
    /// display notifications can be delivered inside an active Present.
    private func revalidateSessionSurface() {
        guard sessionRevalidation.pending else { return }
        guard !finished && !gpuStopped && !graphics.released, let renderer else {
            sessionRevalidation.reset()
            return
        }
        let native = rune_win_check_surface(window)
        let lost = renderer.gpuTracker.isLost
        let replace = visualRecovery.replacement(native)
        let valid = replace == nil
        let action = sessionRevalidation.take(finished: finished, hasWindow: running,
            cpuDraws: false, terminalLatched: gpuStopped, minimized: native.minimized != 0,
            size: (native.width, native.height), gpuLost: lost, handoverValid: valid,
            surfaceOK: !invalidSessionSurface && surfaceGeneration.drawableSize != nil)
        switch action {
        case .ignore: return
        case .suspendUntilNonZero:
            if lost || !valid { invalidSessionSurface = true }
            return
        case .keepHealthy:
            guard cover.life.isCoveredBy(.surface) else { return }
        case .invalidateAndRedraw:
            if let replace, !lost { visualRecovery.invalidate(preferHwnd: replace) }
            invalidSessionSurface = true
            surfaceGeneration.invalidate()
            settledFrame = nil
            frameCap.resetTiming()
            pollPace.step(.reset)
        }
        if cover.life.isCoveredBy(.surface) {
            _ = cover.setCover(.surface, on: false, runtime: runtime, at: elapsed)
        }
        wake.post()
    }

    private var scrollBarStamp = DesktopPreferenceStamp()

    private func draw(at inputTime: Double, reason: DesktopFrameWake = .redraw) -> Int32 {
        if gpuLoss.pollLoss() {
            if gpuLoss.enterTeardown() { retireTerminalGpu() }
            processRequests(at: inputTime, pollHidden: true)
            return -1
        }
        var now = inputTime
        // Native modal dialogs may run a nested message pump while Rune is drawing.
        guard !drawing else { return 16 }
        revalidateSessionSurface()
        pollMemoryPressure(at: inputTime)
        guard running, !finished, !requestedApplicationQuit else { return -1 }
        defer {
            runtime.flushWindowHaptics(play: false)
            finishColdTrim(framed: true)
        }
        if let bars = WindowsPreferences.changedScrollBars(&scrollBarStamp) {
            runtime.setSystemScrollBars(bars.bars)
            runtime.setSystemScrollerOverlay(bars.scrollerOverlay)
            runtime.setSystemScrollerJumps(bars.jumpToClick)
        }
        if app.displayRenderingInfoValue == nil, runtime.textSystem.needsSubpixelDetection() {
            syncDisplayRenderingInfo()
        }
        drawing = true
        graphics.beginFrame()
        defer {
            drawing = false
            if let effect = deferredRest {
                deferredRest = nil
                giveBack(effect)
            }
            if graphics.endFrame() {
                if visible { graphics.show() }
                else { releaseClosedGraphics() }
            }
        }
        if graphics.released {
            if !visible { processRequests(at: inputTime, pollHidden: true) }
            guard visible, running, !finished else { return -1 }
            reopenGraphics()
        }
        do {
            if let device = renderer, device.gpuTracker.isLost {
                let error = Win32HostError(message: device.gpuTracker.lossReason ?? "Windows lost the OpenGL context")
                if !recoverOnCPU(error) { retireLostContext() }
            }
            if let delay = restoreContextIfNeeded() { return delay }
            if windowScript == nil && !gpuStopped { inputPane.syncInset(runtime) }
            if firstFrame { bootPhase = rune_win_boot_end("first_paint_dispatch", bootPhase) }
            // UI Automation presses can request a window action while the app is idle.
            // Deliver them before consuming requests so this paint can carry it out.
            #if canImport(CRuneMedia)
            videoLayers.beginTurn(at: RuneExecutionContext.hostUptime)
            let videoNeedsFrame = videoLayers.needsFrame
            #else
            let videoNeedsFrame = false
            #endif
            if visible { flushTouchpad(at: now) }
            if renderer?.takeElementShaderRefresh() == true { settledFrame = nil }
            let appWake = QuietAppWake(
                producerOnly: reason == .app && app.compositorValue == nil,
                rested: settledFrame != nil && visible && cover.canDraw && !firstFrame && !videoNeedsFrame,
                clean: reason == .app && runtime.quietAppEligible)
            _ = accessibility?.drainActions(runtime, at: now)
            let earlyQuiet = quietUpdate && !wake.isPending
            processRequests(at: now)
            let unchanged = quietUpdate || (earlyQuiet && pollOnlyRequests)
            quietUpdate = false
            if !visible && app.releasesGpuWhenClosed { return -1 }
            if videoNeedsFrame || !canHoldInputFrame || runtime.livePending || wake.isPending {
                runtime.releaseInputHold()
            }
            if let delay = runtime.inputHoldRemaining(at: RuneExecutionContext.hostUptime) {
                return Int32(max(1, ceil(delay * 1000)))
            }
            let promotionDue = cpuBoot?.promotionDue(window) == true
            if reason == .app, !firstFrame, !videoNeedsFrame, !wake.isPending, !promotionDue,
               inspection == nil, nativeTrace == nil {
                let quiet = unchanged && !runtime.windowHasFrameWork && !runtime.isAnimating &&
                    app.compositorValue?.isAnimating != true
                // A request can hide this window during processRequests.
                // Never present that now-hidden surface. Native cover checks
                // include IsIconic and are paced by the look driver below.
                let work = WakeWork.of(WakeFacts(window: running, visible: visible, quiet: quiet,
                                                 covered: !cover.canDraw)) { false }
                if work == .nothing { return try finishWindowFrame(at: now) }
            }
            let admitted = appWake.admit(reason, pollOnly: pollOnlyRequests, pending: wake.isPending,
                                          clean: appWake.armed && runtime.quietAppEligible)
            // The first swap also reveals a DWM-cloaked window; looking before it would
            // classify its own startup cloak as cover and postpone the first presentation.
            var drawingCovered = false
            let attempt = FrameRedraw(reports, runtime: runtime, liveWindow: true)
            defer { attempt?.end() }
            if !firstFrame && visible {
                let wall = RuneExecutionContext.hostUptime
                if look.shouldLook(at: wall) {
                    foundWindow(seen: rune_win_is_covered(window) == 0, at: now, wall: wall)
                }
                if !cover.canDraw {
                    if promotionDue || coveredDraw.beginIfDue(at: wall) {
                        drawingCovered = true
                    } else {
                        surfaceMeter.setPacing(.idle)
                        surfaceMeter.skipped()
                        let needed = runtime.isStale || runtime.livePending || runtime.hasPendingInput
                        let committed = runtime.commitCount
                        let updated = runtime.coveredWake(at: now)
                        if needed || updated || runtime.isStale || runtime.commitCount != committed {
                            coveredDraw.asked(at: wall)
                        }
                        accessibility?.update(runtime)
                        attempt?.close()
                        reports?.skipped(.covered)
                        processRequests(at: now)
                        return requestedApplicationQuit ? -2 : coveredDelay(at: now, wall: wall)
                    }
                }
            }
            if firstFrame { bootPhase = rune_win_boot_end("first_input_updates", bootPhase) }
            // Skip zero-sized client rects cleanly without invoking swap-chain acquire or surface loss (`#2971`).
            if let size = lastClientPhysicalSize, size.0 <= 0 || size.1 <= 0 {
                _ = surfaceMeter.skipped()
                attempt?.close()
                reports?.skipped(.covered)
                return -1
            }
            // WM_PAINT may also arrive independently of Rune's redraw
            // requests. Defer before taking a DXGI frame slot so input can
            // bypass this timer without leaving a surface acquired.
            let resizing = resizeSession?.needsSurface == true
            // Internal input bursts coalesce until the next monitor tick.
            // Native exposes, handover and resize must repair the HWND now.
            if !firstFrame, !resizing, visible, !promotionDue, !drawingCovered, cover.canDraw,
               inspection == nil, renderer == nil, let cpuBoot, rune_win_cpu_paint_owed(window) == 0,
               let deadline = cpuBoot.clock.delay(at: RuneExecutionContext.hostUptime, timer: reason == .timer) {
                attempt?.close()
                return scheduleCpuFrame(until: deadline)
            }
            if !runtime.pollWindowWake(
                at: now, wake: admitted, blocked: promotionDue || resizing || videoNeedsFrame || !visible || !cover.canDraw || drawingCovered ||
                    inspection != nil || nativeTrace != nil || wake.isPending || runtime.hasPopup,
                resting: settledFrame != nil && !firstFrame && renderer != nil && !dragSource.pending,
                pollFallback: true,
                compositorAnimating: { app.compositorValue?.isAnimating == true },
                flushShell: {
                    applyRuntimeShell()
                    return running && !finished && visible && cover.canDraw && !requestedApplicationQuit
                }
            ) {
                attempt?.close()
                return try finishWindowFrame(at: now)
            }
            if !firstFrame, !resizing, visible, !drawingCovered, inspection == nil, frameCap.enabled {
                let wall = RuneExecutionContext.hostUptime
                if case .defer(let until) = frameCap.request(at: wall) {
                    attempt?.close()
                    return Int32(min(Double(Int32.max), max(1, ceil((until - wall) * 1000))))
                }
            }
            if renderer != nil {
                if let delay = try visualRecovery.begin(window, now: RuneExecutionContext.hostUptime, policy: gpuLoss.policy) {
                    attempt?.close()
                    return delay
                }
                #if canImport(CRuneMedia)
                // A copy-model frame has no DirectComposition underlay.
                // Draw video into the UI surface and defer alpha changes
                // until the normal swap chain is active again.
                let copyingClient = resizeSession?.copyFrame == true
                if copyingClient { videoLayers.clear() }
                if !resizing { videoLayers.beforeAcquire() }
                #endif
                var configuration: Int32 = 1
                let slot = FrameStageEmitter.withStage(.acquire) {
                    rune_win_take_frame_slot_configuring(window, &configuration)
                }
                surfaceConfiguration.observe(configuration, window: handle.key, resize: resizeSession)
                if slot == 0 {
                    attempt?.close()
                    reports?.skipped(.timeout)
                    return -1
                }
                #if canImport(CRuneMedia)
                if !copyingClient {
                    videoLayers.acquired(mode: rune_win_backdrop_surface(window), epoch: rune_win_dxgi_epoch(window))
                }
                #endif
                if slot < 0 {
                    if rune_win_rebinding_visual(window) != 0 { throw Win32VisualRecovery.CommitFailed() }
                    let loss = Win32HostError(message: "Windows lost the GPU presentation surface")
                    renderer?.gpuTracker.markLost(reason: String(describing: loss))
                    guard recoverOnCPU(loss) else { throw loss }
                }
            }
            if drawingCovered {
                coveredDraw.drawn()
                runtime.settleReveal()
            }
            let paced = renderer != nil && rune_win_present_paced(window) != 0
            if visible { surfaceMeter.redraw(paced: paced || !app.vsyncEnabled) }
            let began = RuneExecutionContext.hostUptime
            let commits = runtime.viewCommitCount
            nativeTrace?.begin(runtime, now: began, refreshHz: Double(rune_win_refresh_hz(window)))
            syncCaption()
            now = inspection?.nativeTime(now, at: began, scale: timeScale, frame: true) ?? now
            runtime.setCaptureHosted(renderer != nil)
            attempt?.latchInput()
            let topmost = app.windowsWindowValue.compositionTopmost
            runtime.tracksWindowsMaterials = renderer != nil && !topmost &&
                runtime.windowEffects.transparent && MaterialMode.launchMode != .fallback
            let resting = !resizing && visible && !drawingCovered && inspection == nil && nativeTrace == nil &&
                !firstFrame && renderer != nil && app.compositorValue?.isAnimating != true && !dragSource.pending &&
                !runtime.hasPopup && !runtime.windowsAcrylicMaterials
            let hold = resting && reason == .timer && settledFrame?.comparable == true && runtime.canHoldPassiveShapes
            var frame = FrameStageEmitter.withStage(.runtime) {
                let gate = LoopGate(appWakePending: wake.isPending, hidden: !visible || drawingCovered,
                                    tracing: nativeTrace != nil || inspection != nil,
                                    compositorAnimating: app.compositorValue?.isAnimating == true,
                                    nativeBlocking: runtime.windowsAcrylicMaterials)
                guard let renderer else {
                    guard let cpuBoot else { return runtime.renderFrame(at: now) }
                    cpuBoot.prepareFrame(runtime, window: window)
                    return runtime.cpuHostFrame(cpuBoot, at: now, firstFrameReady: !firstFrame,
                        fullRepaint: !cpuBoot.canReuseFrame || resizing || promotionDue || videoNeedsFrame,
                        gate: gate, compositorDrawsOwn: app.compositorValue?.drawsOwnContent == true) {
                        runtime.renderFrame(at: now)
                    }
                }
                return runtime.retainedHostFrame(
                    renderer, at: now, refreshHz: runtime.presentBridge == nil ? nil : Double(rune_win_refresh_hz(window)),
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
                let wake = try finishWindowFrame(at: now)
                if running && visible && cover.canDraw && (wake == -1 || wake == RUNE_WIN_CONTINUE_MOTION) {
                    // No flip was queued, so there is no slot callback to wait for.
                    return Int32(ceil(WindowPacingConstants.timeoutRetry * 1000))
                }
                return wake
            }
            let changedMaterials = materials.update(runtime, frame: frame, topmost: topmost, gpu: renderer != nil)
            if changedMaterials {
                // The UI keeps its swap chain. Switching composition targets
                // only changes the shadow holes and fallback fills. Repaint
                // the mounted tree without a second step or application poll.
                settledFrame = nil
                if let repainted = renderer?.repaintMaterials(runtime) {
                    frame = repainted
                } else {
                    runtime.markNeedsCommit(settle: true)
                    wake.post()
                }
            }
            if runtime.takeTitlebarChanged() { syncCaption() }
            let transparent = runtime.windowEffects.transparent || rune_win_backdrop_surface(window) == 3
            // WGL renders the UI, but DXGI/DirectComposition presents it.
            let alpha = SurfaceCompositeAlphaMode.window(
                transparent: transparent, clientFrame: false,
                supported: SurfaceTranslucency.mode(
                    supported: [.preMultiplied], backend: .dx12, windows: true))
            let swap = surfaceGeneration.stage(width: frame.width, height: frame.height,
                                               srgb: frame.srgbBlend, epoch: rune_win_dxgi_epoch(window))
            let surface = PresentedSurface(swap: swap, hasAlpha: alpha.isTranslucent, alphaMode: alpha.presentation)
            func snapshot(_ input: RenderFrame) -> DesktopRestingFrame? {
                guard resting && nativeViewHost.matches(runtime) else { return nil }
                return runtime.desktopRestingFrame(input, surface: surface, composed: app.compositorValue != nil)
            }
            var candidate = snapshot(frame)
            if let candidate, candidate.unchanged(since: settledFrame), !wake.isPending, !videoNeedsFrame,
               runtime.canReuseWindowFrame(frame, wake: admitted) {
                candidate.restoreUnchangedUpload(since: settledFrame)
                attempt?.unchanged(presentsAt: nil)
                surfaceMeter.setPacing(.idle)
                return try finishWindowFrame(at: now, settled: true, outcome: .unchanged)
            }
            settledFrame = nil
            if hold, !changedMaterials, let promoted = renderer?.promotePassiveShapes(runtime) {
                frame = promoted
                candidate = snapshot(promoted)
            }
            if firstFrame { bootPhase = rune_win_boot_end("first_layout_text_encode", bootPhase) }
            let encodedAt = RuneExecutionContext.hostUptime
            let updateMs = (encodedAt - began) * 1000
            if !dragSource.pending, let start = runtime.takeDragOut() {
                let scale = Win32DpiScale.scaleFactor(forDPI: dpi)
                let picture = DesktopDragPreview.picture(start: start, scale: scale,
                                                       pixelWidth: frame.width, pixelHeight: frame.height)
                dragSource.begin(window: window, start: start, picture: picture, scale: scale) { [weak self] outcome in
                    guard let self else { return }
                    runtime.queueDragEnd(path: start.path, outcome)
                    if !finished { wake.post() }
                }
            }
            surfaceRevisions.capture(frame.surfaces)
            #if canImport(CRuneMedia)
            let compositeVideo = resizeSession?.copyFrame != true
            let videoFrame = compositeVideo && renderer != nil && visible && cover.canDraw
                ? videoLayers.prepare(frame, allowPromotion: app.compositorValue == nil && renderer?.supportsSurfacePunch == true) : nil
            renderer?.punchedSurfaces = videoFrame?.punched ?? []
            defer { renderer?.punchedSurfaces = [] }
            let presentedFrame = videoFrame?.ui ?? frame
            #else
            let presentedFrame = frame
            #endif
            guard let draws = try present(presentedFrame, at: now, updateMilliseconds: updateMs, timing: attempt) else {
                surfaceGeneration.failed()
                attempt?.close()
                reports?.skipped(.surface)
                return -1
            }
            let submitted = RuneExecutionContext.hostUptime
            if renderer != nil { directRecovery.presented() }
            surfaceGeneration.presented()
            invalidSessionSurface = false
            if renderer != nil { visualRecovery.presented() }
            let newerSurface = surfaceRevisions.advanced(frame.surfaces)
            if newerSurface { wake.post() }
            settledFrame = newerSurface || self.renderer?.asyncPipelinesPending == true ? nil
                : candidate?.submitted(runtime, compositorAnimating: app.compositorValue?.isAnimating == true)
            if !materials.present(frame, dark: runtime.systemDark) {
                runtime.windowsAcrylicMaterials = false
                settledFrame = nil
                runtime.markNeedsCommit(settle: true)
                wake.post()
            }
            if settledFrame != nil { renderer?.trimUnusedSurfaces() }
            if visible && !drawingCovered { frameCap.notePresented(frameStart: began, submitted: submitted) }
            LaunchMarks.framePresented()
            submittedPresentation(at: submitted)
            inspection?.presented(at: submitted)
            if firstFrame { bootPhase = rune_win_boot_end(renderer == nil ? "first_cpu_draw_total" : "first_gpu_draw_total", bootPhase) }
            windowScript?.start()
            runtime.interactionSubmitted(at: submitted)
            if runtime.serviceGpuResources(renderer, at: now) { wake.post() }
            nativeTrace?.submitted(runtime, at: submitted, started: began,
                                   target: nil, sequence: nil, continuous: false)
            #if canImport(CRuneMedia)
            if compositeVideo && renderer != nil && visible && cover.canDraw {
                // The first GPU frame may have handed over from CPU during present().
                if videoFrame == nil {
                    videoLayers.acquired(mode: rune_win_backdrop_surface(window), epoch: rune_win_dxgi_epoch(window))
                }
                let placement = videoFrame ?? videoLayers.prepare(
                    frame, allowPromotion: app.compositorValue == nil && renderer?.supportsSurfacePunch == true)
                if videoLayers.didPresent(placement, at: submitted) { wake.post() }
            } else {
                videoLayers.clear()
            }
            #endif
            nativeViewHost.sync(runtime, in: rune_win_hwnd(window))
            surfaceMeter.presented()
            let active = visible && cover.canDraw && (runtime.isAnimating || app.compositorValue?.isAnimating == true)
            let presentMode: WindowPresentMode = paced ? .autoVsync : .autoNoVsync
            surfaceMeter.setPacing(presentMode.pacing(moving: active))
            app.devStatsReceiver?(surfaceMeter.currentStats())
            if visible && cover.canDraw && deferredRest != .giveBackAll &&
                (renderer != nil || (cpuBoot?.lastCopy.blitted == true && rune_win_cpu_uncovered(window) != 0)) {
                stepRest(.drew(now: submitted, lowMemory: MemoryPressureWatch.shared.lowMemory))
            }
            if firstFrame {
                _ = rune_win_boot_end("first_present", bootPhase)
                if let renderer {
                    renderer.finishFirstWindowFrame()
                    GpuEvents.presented()
                }
                first.gpuDone()
                _ = first.complete()
                first.notify()
                handle.setReady(true)
                queueStartupWork()
            }
            attempt?.finish(runtime, renderer: renderer)
            if let reports, reports.needsRecord {
                let refresh = rune_win_refresh_hz(window)
                reports.record(FrameEncoded(
                    outcome: .drawn, frameMs: (submitted - began) * 1000,
                    updateMs: updateMs, encodeMs: (submitted - encodedAt) * 1000,
                    committed: runtime.viewCommitCount != commits, primitives: frame.instances.count,
                    glyphs: frame.instances.reduce(0) { $0 + ($1.params.y == KIND_GLYPH ? 1 : 0) },
                    animating: runtime.isAnimating, compositorAnimating: app.compositorValue?.isAnimating ?? false,
                    drawCount: draws, compositorSummary: app.compositorValue?.summary(), at: submitted,
                    window: handle.key, started: began, refreshHz: refresh > 0 ? Double(refresh) : nil,
                    presentReturned: submitted
                ))
                if reports.hasPendingDrawn(at: now) {
                    _ = runtime.updateIf(at: now) { state, tx in reports.flush(state: &state, tx: &tx, at: now) }
                }
            }
            reports?.inspect(runtime)
            return try finishWindowFrame(at: now, settled: true, outcome: .drawn)
        } catch {
            if error is Win32VisualRecovery.CommitFailed {
                settledFrame = nil
                surfaceGeneration.invalidate()
                invalidSessionSurface = true
                reports?.skipped(.surface)
                if let delay = visualRecovery.failed(now: RuneExecutionContext.hostUptime, policy: gpuLoss.policy) {
                    return delay
                }
                if gpuLoss.policy == .recover {
                    renderer?.gpuTracker.markLost(reason: error.localizedDescription)
                    if recoverOnCPU(error) { return 1 }
                }
            }
            if gpuLoss.policy == .recover && !canRecoverOnCPU && renderer?.gpuTracker.isLost == true {
                retireLostContext()
                reports?.skipped(.surface)
                return 1
            }
            surfaceMeter.failed(.outdated)
            if gpuLoss.policy == .terminal {
                gpuLoss.latch(.surfaceFailed, reason: String(describing: error))
                if gpuLoss.enterTeardown() { retireTerminalGpu() }
                return -1
            }
            drawFailure = error
            return -2
        }
    }

    /// User32 clamps SetTimer to 10 ms. Keep the ordinary frame timer as
    /// fallback if this host cannot arm a high-resolution waitable timer.
    private func scheduleCpuFrame(until deadline: Double) -> Int32 {
        let delay = max(0, deadline - RuneExecutionContext.hostUptime)
        let micros = max(1, ceil(delay * 1_000_000))
        if micros <= Double(Int32.max), rune_win_cpu_pace(window, Int32(micros)) != 0 { return -1 }
        return Int32(min(Double(Int32.max), max(1, ceil(delay * 1_000))))
    }

    private func finishWindowFrame(at now: Double, settled: Bool = false, outcome: FrameOutcome? = nil) throws -> Int32 {
        if windowScript == nil && !gpuStopped && inputPane.syncFocus(runtime, window: window) { wake.post() }
        dragHitSync.publish(runtime, to: window)
        syncNativeCursor()
        runtime.desktopAccessibilityTurn(outcome, reports: reports,
            owed: outcome == .unchanged && accessibility?.demandChanged == true) {
            accessibility?.update(runtime)
            return false
        }
        if DesktopPopupRegistry.attachment(handle)?.syncPopupIme() != true {
            imeHost.sync(runtime, window: window, focused: runtime.windowFocused,
                         scale: Win32DpiScale.scaleFactor(forDPI: dpi))
        }
        applyRuntimeShell()
        if nativeTrace?.reachedLimit == true {
            try nativeTrace?.finish()
            requestedApplicationQuit = true
            rune_win_exit(window)
        }
        if requestedApplicationQuit { return -2 }
        windowFrame.drain(runtime, window: window)
        runtime.applyDesktopWindowEffects(window, handle: handle, at: now, shown: visible, painting: cover.canDraw)
        if !cover.canDraw { return coveredDelay(at: now, wall: RuneExecutionContext.hostUptime) }
        if visible && inspection == nil { popups.pump() }
        if runtime.hasCaptureAnswers || renderer?.hasSubtreeReadbacks == true { return RUNE_WIN_CONTINUE_MOTION }
        if inspection?.clock.mode == .virtual { return -1 }
        let wall = RuneExecutionContext.hostUptime
        let active = (visible && touchpad?.shouldPoll == true) || runtime.isAnimating || runtime.windowEffects.hasWork
            || app.compositorValue?.isAnimating == true || runtime.hasPendingCommit || runtime.livePending || nativeTrace?.keepsDrawing == true
        let until = active && inspection == nil ? frameCap.nextAllowed(at: wall) : nil
        if visible, renderer == nil, inspection == nil, let cpuBoot {
            if settled && (active || rune_win_cpu_uncovered(window) != 0) {
                cpuBoot.clock.settle(at: wall, active: active, refreshHz: rune_win_refresh_hz(window))
            } else if settled {
                cpuBoot.clock.stop()
            }
            // A quiet producer wake can replace a pending WM_PAINT. Preserve
            // its prior vblank instead of losing the deferred redraw.
            if let vblank = cpuBoot.clock.pacing.deadline {
                return scheduleCpuFrame(until: max(until ?? wall, vblank))
            }
        }
        if active {
            if let until {
                return Int32(min(Double(Int32.max), max(1, ceil((until - wall) * 1000))))
            }
            return RUNE_WIN_CONTINUE_MOTION
        }
        var deadline = inspection == nil
            ? pollPace.wake(runtime, after: now, active: visible && cover.canDraw,
                            wall: wall, started: startedAt, scale: timeScale) { rune_win_refresh_hz(window) }
            : runtime.nextWakeDeadline(after: now)
        deadline = runtime.windowsPollDeadline(deadline, at: elapsed, timeScale: timeScale)
        if inspection == nil {
            deadline = frameCap.pacedDeadline(runtime: runtime, proposed: deadline, wall: wall,
                                              started: startedAt, scale: timeScale)
        }
        #if canImport(CRuneMedia)
        if let opaque = videoLayers.opaqueDeadline, visible {
            deadline = min(deadline ?? .infinity, elapsed + max(0, opaque - wall) * timeScale)
        }
        #endif
        if let wake = deadline {
            return Int32(min(Double(Int32.max), max(1, ceil((wake - elapsed) / timeScale * 1000))))
        }
        return -1
    }

    private func syncNativeCursor() {
        let focused = visible && runtime.windowFocused
        nativePointer.sync(runtime, window: window, focused: focused)
        let next = WindowPointerGrab.resolveCursor(runtime.currentCursor(), hideCursor: runtime.hidesCursor, focused: focused)
        if next != cursor || cursorDPI != dpi {
            nativeCursor.apply(next, dpi: dpi, window: window)
            cursor = next
            cursorDPI = dpi
        }
    }

    private func applyNativeDrag(at now: Double) {
        if let action = runtime.takeTitlebarAction() {
            if action == .doubleClick { runtime.beginTitlebarToggle() }
            rune_win_titlebar(window, action == .doubleClick ? 1 : 0)
            if action == .doubleClick { runtime.endTitlebarToggle(runtime.nowClock()) }
        }
        if let edge = runtime.takeResizeAction(), rune_win_drag_resize(window, edge.win32ResizeHit) != 0 {
            runtime.cancelPointer(at: now)
        }
    }

    private func noteDeferredInput() {
        if frameCap.enabled { frameCap.noteInput(at: RuneExecutionContext.hostUptime) }
        reports?.noteInputNow()
    }

    private func refreshScrollPreference() {
        let bars = WindowsPreferences.rereadScrollBars()
        runtime.setSystemScrollBars(bars.bars)
        runtime.setSystemScrollerOverlay(bars.scrollerOverlay)
    }

    private func interceptNative(_ event: RuneWinEvent, mods: Mods, scale: Float, at now: Double) -> Bool {
        guard let hooks = runtime.windowInputHooks, hooks.handler != nil,
              let input = WindowsWindowEvent.map(event, mods: mods, scale: scale) else { return false }
        func forward(_ input: WindowEvent) -> Bool {
            runtime.interceptWindowEvent(input, at: now, redraw: {
                switch input {
                case .pointerMoved, .ime: self.noteDeferredInput()
                default: break
                }
            }) {
                self.applyNativeDrag(at: now)
                self.syncNativeCursor()
                self.applyRuntimeShell()
                return !self.finished && self.running
            }
        }
        if case .key = input, hooks.modifiers != mods, forward(.modifiersChanged(mods)) { return true }
        if case .pointerMoved = input, hooks.lastPosition == nil, forward(.pointerEntered(mods: mods)) { return true }
        if case .resized = input {
            let newScale = Double(Win32DpiScale.scaleFactor(forDPI: event.dpi))
            if (hooks.scale ?? Double(scale)) != newScale, forward(.scaleFactorChanged(scaleFactor: newScale)) {
                return true
            }
        }
        return forward(input)
    }

    private var canHoldInputFrame: Bool {
        !firstFrame && visible && cover.canDraw && !gpuStopped && !directContextNeeded &&
            inspection == nil && nativeTrace == nil && resizeSession?.needsSurface != true &&
            !runtime.isAnimating && !runtime.windowEffects.hasWork &&
            app.compositorValue?.isAnimating != true && !runtime.hasPopup && !dragSource.pending
    }

    private func finishInputEdge(_ edge: NativeInputEdge, scale: Float, at now: Double) {
        guard running, !finished, !drawing, !gpuStopped,
              runtime.dispatchImmediate(edge, at: now, compositing: app.compositorValue?.isAnimating == true,
                                        canHold: canHoldInputFrame)
        else { return }
        settledFrame = nil
        if runtime.takeUrgentFrame() { frameCap.admitOnce() }
        applyNativeDrag(at: now)
        if visible {
            syncNativeCursor()
            accessibility?.update(runtime)
            if DesktopPopupRegistry.attachment(handle)?.syncPopupIme() != true {
                imeHost.sync(runtime, window: window, focused: runtime.windowFocused, scale: scale)
            }
        }
        applyRuntimeShell()
        if visible && inspection == nil && running && !finished { popups.pump() }
    }

    override func receive(_ event: RuneWinEvent) -> Int32 {
        if event.kind == RUNE_WIN_FRAME && event.gpu_lost != 0 {
            renderer?.gpuTracker.markLost(reason: "Windows could not activate the OpenGL context")
        }
        if gpuStopped {
            modalFrames.destroy()
            switch event.kind {
            case RUNE_WIN_CLOSE, RUNE_WIN_SESSION_LOCK, RUNE_WIN_READY_WITHOUT_FRAME:
                break
            case RUNE_WIN_WAKE, RUNE_WIN_FRAME:
                if gpuLoss.enterTeardown() { retireTerminalGpu() }
                processRequests(at: elapsed, pollHidden: true)
                return event.kind == RUNE_WIN_FRAME ? -1 : 0
            case RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP:
                if event.kind == RUNE_WIN_KEY_DOWN && event.repeated == 0 && app.windowOptionsValue.closable &&
                    event.value == 0x73 && event.mods & 4 != 0 {
                    rune_win_request_close(window)
                }
                return 0
            default:
                return 0
            }
        }
        if windowScript != nil {
            switch event.kind {
            case RUNE_WIN_MOVE:
                return RUNE_WIN_SKIP_POINTER_REDRAW
            case RUNE_WIN_DOWN, RUNE_WIN_UP, RUNE_WIN_LEAVE, RUNE_WIN_CAPTURE_LOST, RUNE_WIN_WHEEL, RUNE_WIN_RELATIVE_MOTION,
                 RUNE_WIN_TOUCH_DOWN, RUNE_WIN_TOUCH_MOVE, RUNE_WIN_TOUCH_UP, RUNE_WIN_TOUCH_CANCEL,
                 RUNE_WIN_PEN_HOVER:
                return 0
            default: break
            }
        }
        if event.kind != RUNE_WIN_FRAME { surfaceMeter.noteWaited() }
        if event.kind == RUNE_WIN_SIZE || event.kind == RUNE_WIN_VISIBILITY || event.kind == RUNE_WIN_DISPLAY_CHANGE {
            pollPace.step(.displayChanged)
            if let cpuBoot {
                let pending = cpuBoot.clock.displayChanged()
                _ = rune_win_cpu_pace(window, 0)
                if pending && visible && cover.canDraw { wake.post() }
            }
        }
        if frameCap.enabled {
            switch event.kind {
            case RUNE_WIN_DOWN, RUNE_WIN_UP, RUNE_WIN_WHEEL, RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP,
                 RUNE_WIN_CHAR, RUNE_WIN_TOUCH_DOWN, RUNE_WIN_TOUCH_MOVE, RUNE_WIN_TOUCH_UP,
                 RUNE_WIN_DROP_ENTER, RUNE_WIN_DROP_OVER, RUNE_WIN_DROP_END:
                frameCap.noteInput(at: RuneExecutionContext.hostUptime)
            case RUNE_WIN_FOCUS: frameCap.setFocused(event.value != 0)
            case RUNE_WIN_VISIBILITY:
                if event.value != 0 { frameCap.admitOnce() } else { frameCap.resetTiming() }
            case RUNE_WIN_SIZE: frameCap.admitOnce()
            default: break
            }
        }
        if let result = DesktopPopupRegistry.attachment(handle)?.routeWin32(event) { return result }
        let now = elapsed
        let mods = Win32KeyMap.modifiers(event.mods)
        let physical = Vec2(Float(event.x), Float(event.y))
        let scale = Win32DpiScale.scaleFactor(forDPI: dpi)
        let windowPoint = Vec2(physical.x / scale, physical.y / scale)
        // Native file drops and inter-window payload routing retain window geometry.
        let point = runtime.inputPoint(fromWindow: windowPoint)
        let altGr = Win32KeyMap.altGrText(event.mods)
        switch event.kind {
        case RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP, RUNE_WIN_CHAR, RUNE_WIN_MOVE, RUNE_WIN_DOWN, RUNE_WIN_UP, RUNE_WIN_WHEEL:
            if event.kind != RUNE_WIN_MOVE { reports?.noteInputNow() }
            // Lock toggles and AltGr from `GetKeyState` (`39ebfbf6f`); only events that carry `modifiers()`.
            runtime.setKeyModifierState(HostKeyModifierState.win32(event.mods))
        case RUNE_WIN_TOUCH_DOWN, RUNE_WIN_TOUCH_MOVE, RUNE_WIN_TOUCH_UP:
            reports?.noteInputNow()
        default: break
        }

        switch event.kind {
        case RUNE_WIN_MOVE, RUNE_WIN_DOWN, RUNE_WIN_UP, RUNE_WIN_WHEEL,
             RUNE_WIN_TOUCH_DOWN, RUNE_WIN_TOUCH_MOVE, RUNE_WIN_TOUCH_UP, RUNE_WIN_PEN_HOVER:
            if visible { foundWindow(seen: true, at: now, wall: RuneExecutionContext.hostUptime) }
        case RUNE_WIN_POSITION, RUNE_WIN_SIZE, RUNE_WIN_VISIBILITY:
            placementDelivery.markDirty()
            look = .due
        case RUNE_WIN_FOCUS where event.value != 0:
            look = .due
        default: break
        }

        if interceptNative(event, mods: mods, scale: scale, at: now) { return 1 }
        let edge: NativeInputEdge?
        switch event.kind {
        case RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP, RUNE_WIN_CHAR, RUNE_WIN_IME_COMMIT:
            edge = .keyboard
        case RUNE_WIN_DOWN, RUNE_WIN_UP, RUNE_WIN_TOUCH_DOWN, RUNE_WIN_TOUCH_UP, RUNE_WIN_TOUCH_CANCEL:
            edge = .pointer
        case RUNE_WIN_MOVE, RUNE_WIN_RELATIVE_MOTION, RUNE_WIN_CAPTURE_LOST, RUNE_WIN_WHEEL,
             RUNE_WIN_TOUCH_MOVE, RUNE_WIN_FOCUS, RUNE_WIN_VISIBILITY, RUNE_WIN_SIZE, RUNE_WIN_WAKE:
            runtime.releaseInputHold()
            edge = nil
        default:
            edge = nil
        }
        if edge != nil { runtime.beginNativeInput() }
        defer { if let edge { finishInputEdge(edge, scale: scale, at: now) } }
        switch event.kind {
        case RUNE_WIN_RELATIVE_MOTION:
            guard runtime.windowFocused && runtime.wantsRawPointerMotion else { return 0 }
            let motion = WindowPointerGrab.scaleMotion(dx: Double(event.x), dy: Double(event.y),
                scaleFactor: Double(scale), isLogicalPoints: false)
            runtime.hostInput(.pointer) { runtime.pointerMotion(dx: motion.x, dy: motion.y, at: now) }
            noteDeferredInput()
            return 1
        case RUNE_WIN_SLOT_TIMEOUT:
            guard !finished, runtime.drainWin32SlotInput(.timedOut, at: now) else { return 0 }
            // The native slot remains owed. Publish the input turn now and
            // require a fresh frame when DXGI next accepts a submission.
            settledFrame = nil
            frameCap.admitOnce()
            applyNativeDrag(at: now)
            syncNativeCursor()
            accessibility?.update(runtime)
            if DesktopPopupRegistry.attachment(handle)?.syncPopupIme() != true {
                imeHost.sync(runtime, window: window, focused: runtime.windowFocused, scale: scale)
            }
            applyRuntimeShell()
            processRequests(at: now)
            if visible && inspection == nil { popups.pump() }
            return 0
        case RUNE_WIN_FRAME:
            let reason: DesktopFrameWake = event.value == RUNE_WIN_DRAW_TIMER ? .timer :
                (event.value == RUNE_WIN_DRAW_APP ? .app : .redraw)
            let next = draw(at: now, reason: reason)
            guard next != -2, !finished else { return next }
            if modalFrames.frame(now: RuneExecutionContext.hostUptime, drawable: visible && cover.canDraw && !gpuStopped,
                                 motion: next == RUNE_WIN_CONTINUE_MOTION, delay: next >= 0 ? next : nil) {
                return -1
            }
            return next
        case RUNE_WIN_CPU_REPLAY:
            // The HWND restored its retained CPU image after a held draw.
            if visible && cover.canDraw && rune_win_cpu_uncovered(window) != 0 {
                stepRest(.drew(now: RuneExecutionContext.hostUptime, lowMemory: MemoryPressureWatch.shared.lowMemory))
            }
        case RUNE_WIN_READY_WITHOUT_FRAME:
            first.skipped(at: RuneExecutionContext.hostUptime)
            queueStartupWork()
        case RUNE_WIN_SESSION_LOCK:
            Clipboard.shared.clearCurrentSecret()
        case RUNE_WIN_SESSION_CHANGE:
            sessionRevalidation.sessionChanged(event.value)
        case RUNE_WIN_REST_TIMER:
            stepRest(.woke(now: RuneExecutionContext.hostUptime))
        case RUNE_WIN_REST_WAKE:
            guard let due = runtime.pollWakeDeadline() else { return 0 }
            guard now >= due else { scheduleRestWake(); return 0 }
            _ = runtime.drainHiddenProducer(at: now, launcher: false)
            flushRest(WindowRestDelivery(effect: .giveBackAll, ranHook: true, wake: (runtime, now)))
        case RUNE_WIN_PRESENTATION_TIMER:
            pollPresentation()
        case RUNE_WIN_RESIZE_ENTER:
            resizeSession?.enter(sizing: event.value != 0, configured: lastClientPhysicalSize,
                                 client: (event.x, event.y), drawable: visible && cover.canDraw)
            return modalFrames.enter(now: RuneExecutionContext.hostUptime, drawable: visible && cover.canDraw,
                                     pending: event.count != 0) ? 1 : 0
        case RUNE_WIN_RESIZE_EXIT:
            let wall = RuneExecutionContext.hostUptime
            let resume = modalFrames.exit(now: wall)
            return resizeSession?.exit(now: wall) == true ? -1 : resume
        case RUNE_WIN_MODAL_TICK:
            return modalFrames.tick(now: RuneExecutionContext.hostUptime, drawable: visible && cover.canDraw,
                                    pending: runtime.isStale || runtime.hasPendingInput || runtime.livePending
                                        || runtime.isAnimating || wake.isPending) ? 1 : 0
        case RUNE_WIN_RESIZE_TIMER:
            return resizeSession?.timeout(now: RuneExecutionContext.hostUptime) == true ? 1 : 0
        case RUNE_WIN_TRIM_GPU:
            guard let operation = GPUTrim(rawValue: Int32(bitPattern: event.value)) else { return 0 }
            switch operation {
            case .active: renderer?.trimUnused()
            case .all, .unused: renderer?.giveBackForWindowRest(all: operation == .all)
            case .afterViewClose: renderer?.trimSpareToWarm()
            case .focus, .blur:
                guard renderer?.onWindowFocus(operation == .focus) == true else { return 0 }
            }
            runtime.publishGpuSnapshots(renderer?.gpuResourceUsage(windowID: runtime.runtimeId))
        case RUNE_WIN_TASKBAR_CREATED:
            taskbar.reapply()
        case RUNE_WIN_WAKE:
            let log = LiveFrameLog.current
            let began = log == nil ? 0 : RuneExecutionContext.uptimeNanoseconds
            defer { log?.wake(start: began) }
            log?.asked()
            wake.clear()
            quietUpdate = false
            // wake_message schedules a normal redraw of visible windows afterwards.
            // Service compositor work now, even without a drawable or a DXGI slot.
            if !visible || !cover.canDraw || app.compositorValue != nil {
                processRequests(at: now, pollHidden: !visible, appWake: true)
                let work = WakeWork.of(WakeFacts(window: running, visible: visible, quiet: quietUpdate,
                                                 covered: !cover.canDraw)) { false }
                if work == .coveredFrame { coveredDraw.asked(at: RuneExecutionContext.hostUptime) }
                if !drawing && work == .nothing { finishColdTrim(framed: false) }
            }
        case RUNE_WIN_SIZE:
            sessionRevalidation.resized(width: event.x, height: event.y)
            runtime.windowEffects.windowsBackdrop.forceReapply = true
            dpi = event.dpi
            let newScale = Win32DpiScale.scaleFactor(forDPI: dpi)
            let current = surfaceGeneration.drawableSize ?? lastClientPhysicalSize.flatMap { w, h in
                w > 0 && h > 0 ? (UInt32(w), UInt32(h)) : nil
            }
            let extent = WindowDrawableExtent(logical: .zero, scale: newScale,
                measured: (UInt32(clamping: event.x), UInt32(clamping: event.y)),
                current: current, maxDim: renderer?.adapterLimits.maxTextureDimension2D
                    ?? WindowDrawableSize.cpuMaxSurfaceDim)
            let client = extent.occluded ? (event.x, event.y)
                : (Int32(clamping: extent.pixels.0), Int32(clamping: extent.pixels.1))
            if let old = lastClientPhysicalSize, old != client {
                resizeSession?.resize(width: client.0, height: client.1)
            }
            lastClientPhysicalSize = client
            if extent.occluded {
                flushTouchpad(at: now, cancel: true)
            } else {
                windowFrame.resized(extent.logical, scale: extent.scale, runtime: runtime)
            }
        case RUNE_WIN_POSITION:
            let windowScale = Win32DpiScale.scaleFactor(forDPI: event.dpi)
            runtime.setWindowPixels((event.x, event.y))
            runtime.setWindowOrigin(WindowEvent.screenOrigin((event.x, event.y), scale: windowScale), at: now)
        case RUNE_WIN_VISIBILITY:
            visible = event.value != 0
            handle.updateVisibility(visible, minimized: !visible && rune_win_query_minimized(UInt(bitPattern: rune_win_hwnd(window))) > 0)
            if visible { refreshScrollPreference() }
            if visible { runtime.windowEffects.windowsBackdrop.forceReapply = true }
            inspection?.visible = visible
            inspection?.occluded = !cover.canDraw
            if !visible {
                files.removeAll(keepingCapacity: true)
                if runtime.fileDragSession.payload != nil || runtime.fileDropState.isHovering {
                    _ = runtime.nativeDrop(.leave, at: .zero, at: now)
                }
                popups.cancel()
                windowUnseen()
            }
            shared.setVisible(visible)
            keepAwakeHost?.sync(shown: visible)
            runtime.setLiveVisible(visible && cover.canDraw, at: now)
            nativePointer.sync(runtime, window: window, focused: visible && runtime.windowFocused)
        case RUNE_WIN_FOCUS:
            if renderer != nil, !gpuStopped {
                rune_win_trim_gpu(window, (event.value != 0 ? GPUTrim.focus : .blur).rawValue)
            }
            reports?.host?.reportFocus(event.value != 0)
            if event.value == 0 { reports?.clearInput() }
            if event.value == 0 {
                flushTouchpad(at: now, cancel: true)
                keyboard = Win32Keyboard()
                menus.lostFocus()
                _ = runtime.physicalInput(.focusLost, at: now)
            }
            if event.value != 0 {
                payloadRouter?.promote(self)
                refreshScrollPreference()
            }
            runtime.dispatchFocus(event.value != 0, at: now)
            nativePointer.sync(runtime, window: window, focused: visible && event.value != 0)
        case RUNE_WIN_SETTINGS:
            notifyHourCycleSettingChange()
            _ = runtime.syncWindowsHourCycleIfChanged()
            let area = event.text.map { Array(UnsafeBufferPointer(start: $0, count: Int(event.length))) }
            WindowsPreferences.settingsChanged(area: area)
            let bars = WindowsPreferences.scrollBars()
            runtime.setSystemScrollBars(bars.bars)
            runtime.setSystemScrollerOverlay(bars.scrollerOverlay)
            runtime.windowEffects.windowsBackdrop.forceReapply = true
            runtime.setKeyboardCues(systemKeyboardCues())
            if event.value != 0 {
                let primary = Win32TouchInput.primaryPointer()
                runtime.setPrimaryPointer(primary)
                if primary == .touch { inputPane.tabletMode() }
            }
            let settings = SystemPreferences.current()
            if followAppearance, let dark = settings.darkMode, dark != runtime.systemDark {
                runtime.systemDark = dark
                rune_win_dark_title(window, dark ? 1 : 0)
            }
            DesktopOverlayRegistry.shared.publishAppearance(.init(
                dark: settings.darkMode, bars: bars, accent: settings.accent,
                highContrast: SystemPreferences.increasedContrast(), preferences: settings,
                reducedTransparency: SystemPreferences.reducedTransparency(), textScale: SystemTextScale.current(),
                forceReducedMotion: forceReducedMotion
            ))
            runtime.setSystemAccent(settings.accent)
            runtime.doubleClickInterval = settings.doubleClickInterval
            runtime.readSystemAccessibilitySettings(forceReducedMotion: forceReducedMotion)
            if materials.settingsChanged() {
                runtime.windowsAcrylicMaterials = false
                settledFrame = nil
                runtime.markNeedsCommit(settle: true)
                wake.post()
            }
            if app.displayRenderingInfoValue == nil {
                syncDisplayRenderingInfo()
            }
        case RUNE_WIN_DISPLAY_CHANGE:
            sessionRevalidation.displayChanged()
            displayRun?.markDirty()
            if app.displayRenderingInfoValue == nil {
                syncDisplayRenderingInfo()
            }
        case RUNE_WIN_CLOSE:
            return closeRequested(fromUser: event.value != 0, at: now) ? 1 : 0
        case RUNE_WIN_MOVE, RUNE_WIN_DOWN, RUNE_WIN_UP, RUNE_WIN_LEAVE, RUNE_WIN_CAPTURE_LOST:
            if event.kind == RUNE_WIN_DOWN {
                InputTime.PersonInput.press.arrived()
                nativeViewHost.reclaimOnPress()
            }
            if event.kind != RUNE_WIN_LEAVE && event.kind != RUNE_WIN_CAPTURE_LOST { runtime.setPrimaryPointer(.hover) }
            let message: Win32Message
            switch event.kind {
            case RUNE_WIN_MOVE:
                let changed = payloadPointerMove(to: point) {
                    runtime.hostInput(.pointer) {
                        runtime.observeMappedPointer(runtime.mapWindowPoint(windowPoint), mods: mods, at: now)
                    }
                }
                applyNativeDrag(at: now)
                if changed { noteDeferredInput() } else { syncNativeCursor() }
                return changed ? 1 : RUNE_WIN_SKIP_POINTER_REDRAW
            case RUNE_WIN_LEAVE: message = .mouseLeave
            case RUNE_WIN_CAPTURE_LOST: message = .captureLost
            default:
                let button: PointerButton
                switch event.value {
                case 0: button = .primary
                case 1: button = .secondary
                case 2: button = .middle
                case 3: button = .back
                case 4: button = .forward
                default: return 0
                }
                if event.kind == RUNE_WIN_UP, button == .primary, payloadRelease(at: point) {
                    applyNativeDrag(at: now)
                    return 1
                }
                message = event.kind == RUNE_WIN_DOWN
                    ? .mouseDown(button: button, x: physical.x, y: physical.y)
                    : .mouseUp(button: button, x: physical.x, y: physical.y)
            }
            runtime.hostInput(.pointer) {
                var eventDPI = dpi
                let activation: PressActivation = event.activating != 0 ? .activating : .ordinary
                PressActivations.$platform.withValue(activation) {
                    _ = Win32MessageTranslator.dispatch(message, to: runtime, dpi: &eventDPI, at: now, pointerMods: mods)
                }
            }
            applyNativeDrag(at: now)
            if let menu = runtime.takeWindowMenu() {
                _ = rune_win_caption_menu(window, menu == .keyboard ? 1 : 0, event.x, event.y)
            }
        case RUNE_WIN_PEN_HOVER:
            let sample = Win32TouchInput.decode(event, scale: scale * runtime.zoom())
            let changed = runtime.dispatchMappedHover(at: runtime.mapWindowPoint(windowPoint), time: now, telemetry: sample)
            if changed { noteDeferredInput() }
            return changed ? 1 : 0
        case RUNE_WIN_TOUCH_DOWN, RUNE_WIN_TOUCH_MOVE, RUNE_WIN_TOUCH_UP, RUNE_WIN_TOUCH_CANCEL:
            let phase: TouchPhase
            switch event.kind {
            case RUNE_WIN_TOUCH_DOWN:
                InputTime.PersonInput.touch.arrived()
                nativeViewHost.reclaimOnPress()
                phase = .started
            case RUNE_WIN_TOUCH_MOVE: phase = .moved
            case RUNE_WIN_TOUCH_UP: phase = .ended
            default: phase = .cancelled
            }
            let sample = Win32TouchInput.decode(event, scale: scale * runtime.zoom())
            runtime.dispatchMappedPlatformPointer(id: sample.id, phase: phase, at: runtime.mapWindowPoint(windowPoint),
                                                  time: now, telemetry: sample, holdClock: now)
        case RUNE_WIN_WHEEL:
            guard let point = runtime.mapWindowPoint(windowPoint) else { return 0 }
            runtime.hostInput(.wheel) {
                runtime.windowsWheel(count: event.count, ticks: event.ticks, horizontal: event.horizontal != 0,
                                     at: point, mods: mods, now: now)
            }
        case RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP:
            reports?.host?.reportKey(pressed: event.kind == RUNE_WIN_KEY_DOWN,
                                     isRepeat: event.repeated != 0, hasFocus: runtime.windowFocused)
            let down = event.kind == RUNE_WIN_KEY_DOWN
            if down { inputPane.hardwareKey() }
            let layout = UnicodeScalar(event.layout_char)
            let shortcut = UnicodeScalar(event.shortcut_char)
            let deliver = {
                self.keyboard.key(vk: event.value, scan: event.scan, down: down,
                                  repeated: event.repeated != 0, mods: mods, altGr: altGr,
                                  layoutCharacter: layout, shortcutCharacter: shortcut, rawLayout: event.layout_char,
                                  closable: self.app.windowOptionsValue.closable,
                                  hasWindowMenu: rune_win_has_window_menu(self.window) != 0,
                                  to: self.runtime, at: now)
            }
            if down {
                if menus.keyDown(vk: event.value, scan: event.scan, shortcut: shortcut, mods: mods,
                                 altGr: altGr, deliver: deliver) { return 1 }
                // Alt+F4 is resolved by the keyboard dispatcher. Passing an
                // ignored repeat or modified chord to DefWindowProc would
                // let Windows issue a separate WM_CLOSE.
                if event.value == 0x73 && (event.system_key != 0 || mods.alt) { return 1 }
                if mods.alt && !mods.ctrl && !mods.shift && !mods.logo && !mods.cmd {
                    if event.value == 0x20 {
                        if event.repeated != 0 { return 1 }
                        return rune_win_caption_menu(window, 1, 0, 0)
                    }
                }
                return 0
            }
            return menus.takeRelease(scan: event.scan) || deliver() ? 1 : 0
        case RUNE_WIN_CHAR:
            return keyboard.character(UInt16(truncatingIfNeeded: event.value), scan: event.scan, mods: mods,
                                      altGr: altGr, repeated: event.repeated != 0, to: runtime, at: now,
                                      route: menus.character) ? 1 : 0
        case RUNE_WIN_IME_PREEDIT, RUNE_WIN_IME_COMMIT, RUNE_WIN_IME_ENABLED, RUNE_WIN_IME_DISABLED:
            let changed = imeHost.dispatch(event, to: runtime, at: now)
            if changed { noteDeferredInput() }
            return changed ? 1 : 0
        case RUNE_WIN_DROP_FILE:
            guard visible else { return 0 }
            let path = String(decoding: UnsafeBufferPointer(start: event.text, count: Int(event.length)), as: UTF16.self)
            files.append(DroppedFile(path: path))
        case RUNE_WIN_DROP_ENTER, RUNE_WIN_DROP_END:
            guard visible else { return 0 }
            if let offer = event.drop {
                return Win32DropSession.dispatch(
                    event.kind == RUNE_WIN_DROP_ENTER ? .enter : .drop, offer: offer,
                    runtime: runtime, point: point, mods: mods, at: now
                )
            }
            let dropped = files
            files.removeAll(keepingCapacity: true)
            let phase: FileDropPhase = event.kind == RUNE_WIN_DROP_ENTER
                ? .entered(dropped, at: point) : .dropped(dropped, at: point)
            return runtime.receiveFileDrop(phase, at: now) ? 1 : 0
        case RUNE_WIN_DROP_OVER:
            guard visible else { return 0 }
            if let offer = event.drop {
                return Win32DropSession.dispatch(.move, offer: offer, runtime: runtime, point: point, mods: mods, at: now)
            }
            return runtime.receiveFileDrop(.hovered(at: point), at: now) ? 1 : 0
        case RUNE_WIN_DROP_LEAVE:
            runtime.nativeDrop(.leave, at: point, at: now)
        default: break
        }
        return 0
    }
}

/// Win32 application host. Runtime input, drawing and window messages share one UI thread.
public enum Win32App {
    @MainActor
    public static func run<State>(_ spec: AppSpec<State>, parsed: ToolingArgs, openInactive: Bool = false) throws {
        var entry = AppWindowSpec(key: "main", app: spec)
        entry.openInactive = openInactive
        try DesktopWindowGroup.run([entry.boxed()], options: RunOptions(), parsed: parsed)
    }

    @MainActor
    public static func run<State>(_ app: App<State>, parsed: ToolingArgs) throws {
        let entry = AppWindowSpec(app: app, key: "main")
        try DesktopWindowGroup.run([entry.boxed()], options: app.runOptions, parsed: parsed)
    }

    @MainActor
    static func openSession<State>(app: App<State>, parsed: ToolingArgs, handle: WindowHandle,
                                   bindings: WindowLaunchBindings? = nil, created: (Runtime<State>) -> Void = { _ in }) throws -> Win32Session<State> {
        // Include process loading and app construction before Rune opened this session.
        var boot = rune_win_boot_clock()
        if boot >= 0 { boot = rune_win_boot_end("host_entry", 0) }
        let windowScript = try WindowScriptPlayback.open(parsed, key: handle.key)
        HeadlessRunner.registerFonts(app.fontData)
        boot = rune_win_boot_end("register_fonts", boot)
        let viewport = parsed.viewportOverride ?? app.size
        let preferences = SystemPreferences.current()
        let dark = parsed.darkOverride ?? app.dark ?? preferences.darkMode ?? true
        let options = app.windowOptionsValue
        let appMinimum = app.minSize.map { ($0.x, $0.y) }
        let fittedMinimum = app.isFitContentHeight ? options.fitMinSize(appMin: appMinimum) : appMinimum
        let (minimum, maximum) = options.sizeLimits(appMin: fittedMinimum)
        var error = [CChar](repeating: 0, count: 512)
        let environment = ProcessInfo.processInfo.environment
        let cpuMode = app.cpuFirstMode.resolve(environment["RUNE_CPU_FIRST"])
        let opensOnCPU = app.gpuLossPolicyValue == .recover && options.visible && !app.isWindowless
            && app.compositorValue == nil && app.srgbBlendEnabled && app.fontSmoothingMode != .slug
            && cpuMode.opensOnCPU(transparent: options.transparent, hasGPU: false,
                                  livePoolGPU: WindowsGPUWindows.active > 0)
            && GpuBackendPolicy.defaulted(env: environment["RUNE_GPU_BACKEND"], chosen: app.gpuBackendPreference)
        if !opensOnCPU {
            LaunchMarks.mark("gpu.begin")
            GpuEvents.starting()
        }
        boot = rune_win_boot_end("system_preferences", boot)
        let window = (Array(app.title.utf16) + [0]).withUnsafeBufferPointer {
            let create = opensOnCPU ? rune_win_create_cpu : rune_win_create
            return create($0.baseAddress, nativeDimension(viewport.x), nativeDimension(viewport.y),
                          nativeDimension(minimum.0), nativeDimension(minimum.1), dark ? 1 : 0, &error, 512)
        }
        guard let window else {
            let message = String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            app.sharedHandle.shared.gpuLossLatch?.recordFailure(kind: .initFailed, message: message)
            throw Win32HostError(message: "Windows renderer initialization failed: \(message)")
        }
        AppIconRegistry.install(on: window)
        boot = rune_win_boot_end(opensOnCPU ? "window_cpu" : "window_and_wgl_total", boot)
        if !app.vsyncEnabled { rune_win_set_vsync(window, 0) }
        let wake = Win32Wake(window)
        do {
            var launchApp = app
            launchApp.setupHook = app.nativeSetup
            launchApp.setupStateHook = app.nativeStateSetup
            let rt = launchApp.makeRuntime(viewport: viewport, pixelScale: 1, systemDark: dark,
                                     reducedMotion: parsed.reducedMotion || preferences.reducedMotion, waker: Waker { wake.post() },
                                     sceneName: parsed.sceneName)
            rt.configureDesktopWindow(app, key: handle.key, resizeEdges: app.resizeEdgesValue,
                                      borderless: app.windowOptionsValue.borderless || app.chromeStyle.borderless)
            created(rt)
            if parsed.allowsAsyncSystemFallbacks { rt.enableAsyncSystemFallbacks() }
            rt.windowAppearance.override = parsed.darkOverride.map { $0 ? .dark : .light }
            if let mode = parsed.fontSmoothing { rt.fontSmoothing = mode }
            rt.textDisplayPolicy = parsed.applyingTextDisplayOverrides(to: rt.textDisplayPolicy)
            boot = rune_win_boot_end("runtime_setup", boot)
            rt.setPrimaryPointer(Win32TouchInput.primaryPointer())
            rt.setInputDispatch(keyboard: app.keyboardDispatchMode, pointer: app.pointerDispatchMode)
            rt.useClipboard(.shared)
            rt.watchClipboardChanges(shared: app.sharedHandle.shared)
            rt.recordEvents = false
            rt.urlOpener.headless = false
            rt.readSystemContrastSettings()
            _ = rt.refreshSystemCaretBlink()
            rt.setSystemAccent(preferences.accent)
            rt.doubleClickInterval = preferences.doubleClickInterval
            rt.playgroundHost = app.playgroundHost
            _ = try PlaygroundAttach.attach(
                runtime: rt, host: app.playgroundHost, registry: app.sceneRegistry,
                makeState: app.playgroundStateFactory ?? app.makeState, appId: RuneAppIdentity.appId ?? app.title, open: parsed.playgroundName,
                openRequested: parsed.hasPlayground, variant: parsed.playgroundVariant, stageSize: parsed.stageSize, windowed: true, queueLaunch: true
            )
            boot = rune_win_boot_end("desktop_services", boot)
            let renderer = opensOnCPU ? nil : try WindowRendererLaunch.build {
                try PortableGLRenderer.forSurface(resolve: rune_win_gl_proc, isGLES: false, signalStarting: false)
            } shader: { $0.uberShader }
            if renderer != nil { boot = rune_win_boot_end("renderer_init_total", boot) }
            if let (x, y) = options.position {
                rune_win_place(window, 1, x, y, 0, 0, 0)
            } else if let logical = app.placementConfig.logicalPosition {
                var current = RuneWinPlacement()
                if rune_win_placement(window, &current) != 0,
                   let (x, y) = WindowPlacementPolicy.physicalPosition(logical, scale: current.scale) {
                    rune_win_place(window, 1, x, y, 0, 0, 0)
                }
            }
            if let (width, height) = options.physicalSize, width > 0, height > 0 {
                var current = RuneWinPlacement()
                if rune_win_placement(window, &current) != 0, current.scale > 0 {
                    rune_win_place_frame(window, 0, 0, 0, 1, Double(width) / current.scale, Double(height) / current.scale)
                }
            }
            if (rt.fitHeight || parsed.stageSize != nil) && options.physicalSize == nil {
                let fitted = rt.initialContentSize(limits: (minimum, maximum))
                if fitted != viewport {
                    rune_win_place_frame(window, 0, 0, 0, 1, Double(fitted.x), Double(fitted.y))
                }
            }
            let windows = app.windowsWindowValue
            let exclude = Win32WindowOptionsSupport.effectiveExcludeFromCapture(
                options: windows, portable: app.excludeFromCaptureValue
            )
            let config = RuneWinOptions(
                max_width: maximum.map { nativeDimension($0.0) } ?? 0,
                max_height: maximum.map { nativeDimension($0.1) } ?? 0,
                borderless: options.borderless || app.chromeStyle.borderless ? 1 : 0,
                resizable: options.resizable ? 1 : 0, minimizable: options.minimizable ? 1 : 0,
                closable: options.closable ? 1 : 0, maximized: app.openAs.isMaximized ? 1 : 0,
                fullscreen: app.openAs.isFullScreen ? 1 : 0,
                no_activate: windows.noActivate ? 1 : 0, tool_window: windows.toolWindow ? 1 : 0,
                skip_taskbar: windows.skipTaskbar ? 1 : 0,
                capture_exclusion: exclude.map { $0 ? 1 : -1 } ?? 0)
            if config.fullscreen != 0, config.borderless == 0, let titlebar = app.customTitlebar {
                // Save the custom frame's restored geometry before entering full screen.
                var caption = RuneWinCaption()
                _ = rune_win_caption_controls(window, titlebar.height, RuneLabels.shared.isRTL ? 1 : 0,
                                              titlebar.hasControls ? 1 : 0, &caption)
            }
            rune_win_configure(window, config)
            if options.alwaysOnTop { rune_win_topmost(window, 1) }
            let cpu = opensOnCPU ? WindowsCPUWindow(mode: cpuMode, wake: wake, atlas: rt.textSystem.glyphAtlas) : nil
            let session = try Win32Session(window: window, runtime: rt, renderer: renderer, cpuBoot: cpu,
                                           app: app, handle: handle, wake: wake, parsed: parsed, bindings: bindings,
                                           windowScript: windowScript, limits: (minimum, maximum))
            session.bootPhase = rune_win_boot_end("configure_window_session", boot)
            return session
        } catch {
            wake.detach()
            rune_win_destroy(window)
            app.sharedHandle.shared.gpuLossLatch?.recordFailure(kind: .initFailed, message: String(describing: error))
            throw error
        }
    }
}
#endif
