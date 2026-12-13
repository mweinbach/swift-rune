import Foundation
import RuneMotion
import RuneRef

#if os(Android)
import Android
import CRuneAndroid
import CRuneDesktopImages
import CRuneDesktopText
#endif

// MARK: - Android NDK Input & Configuration Translators

/// Android `AMotionEvent` action codes (`AMOTION_EVENT_ACTION_*`).
public enum AndroidMotionAction: Int32, Sendable, Equatable {
    case down = 0
    case up = 1
    case move = 2
    case cancel = 3
    case outside = 4
    case hoverMove = 7
    case scroll = 8
    case hoverEnter = 9
    case hoverExit = 10
}

/// Normalized Android `AMotionEvent` payload.
public struct AndroidMotionEvent: Sendable, Equatable {
    public var action: AndroidMotionAction
    public var pointerId: Int32
    /// True for AMOTION_EVENT_TOOL_TYPE_MOUSE and pointer-class scroll samples.
    public var isMouse: Bool
    public var xPx: Float
    public var yPx: Float
    public var button: PointerButton
    public var mods: Mods
    public var hScroll: Float
    public var vScroll: Float
    public var hFactorPx, vFactorPx: Float
    /// Only raw MotionEvent input has two overlapping button streams.
    internal var rawButtons: Int32?
    internal var singleButton = false
    public var flags: Int32
    public var telemetry: AndroidTouchTelemetry
    public var eventTimeMs: Int64?
    public var pointerKind: PointerKind { isMouse ? .mouse : telemetry.kind }

    public init(
        action: AndroidMotionAction,
        pointerId: Int32 = 0,
        isMouse: Bool = false,
        xPx: Float,
        yPx: Float,
        button: PointerButton = .primary,
        mods: Mods = .none,
        hScroll: Float = 0,
        vScroll: Float = 0,
        hFactorPx: Float = 0, vFactorPx: Float = 0,
        flags: Int32 = 0,
        telemetry: AndroidTouchTelemetry = .init(),
        eventTimeMs: Int64? = nil
    ) {
        self.action = action
        self.pointerId = pointerId
        self.isMouse = isMouse
        self.xPx = xPx
        self.yPx = yPx
        self.button = button
        self.mods = mods
        self.hScroll = hScroll
        self.vScroll = vScroll
        self.hFactorPx = hFactorPx
        self.vFactorPx = vFactorPx
        self.flags = flags
        self.telemetry = telemetry
        self.eventTimeMs = eventTimeMs
    }

    #if os(Android)
    init?(_ motion: RuneAndroidMotion) {
        let rawAction = motion.action
        let normalized: Int32 = rawAction == 11 ? 0 : rawAction == 12 ? 1 : rawAction
        guard let action = AndroidMotionAction(rawValue: normalized) else { return nil }
        let telemetry = AndroidTouchTelemetry(
            toolType: motion.tool_type, buttonState: motion.buttons, pressure: motion.pressure,
            tiltRadians: motion.tilt, orientationRadians: motion.orientation,
            touchMajorPx: motion.major, touchMinorPx: motion.minor
        )
        self.init(action: action, pointerId: motion.id, isMouse: motion.mouse != 0,
                  xPx: motion.x, yPx: motion.y, button: AndroidMotionTranslator.button(from: motion.buttons),
                  mods: AndroidKeyTranslator.modifiers(from: motion.meta),
                  hScroll: motion.hscroll, vScroll: motion.vscroll,
                  hFactorPx: motion.hfactor, vFactorPx: motion.vfactor,
                  flags: motion.flags, telemetry: telemetry, eventTimeMs: motion.time_ms)
        if motion.mouse != 0 {
            rawButtons = motion.buttons
            singleButton = rawAction == 11 || rawAction == 12
        }
    }
    #endif
}

/// Translates Android `AMotionEvent` into `Runtime<State>` pointer calls in logical DP.
public enum AndroidMotionTranslator {
    /// Convert the overlapping button snapshot and single-button streams
    /// to edge events before entering application callbacks.
    static func edges(_ event: AndroidMotionEvent, held: inout Int32) -> [AndroidMotionEvent]? {
        if event.pointerKind == .mouse,
           event.action == .cancel || (event.action == .up && event.flags & AndroidTouch.flagCanceled != 0) {
            held = 0
            return nil
        }
        guard let bits = event.rawButtons, event.action == .down || event.action == .up else { return nil }
        guard event.xPx.isFinite && event.yPx.isFinite else { return [] }
        return AndroidMouseButtons.update(&held, pressed: event.action == .down, value: bits,
                                          single: event.singleButton).map {
            var edge = event
            edge.rawButtons = nil
            edge.button = $0
            return edge
        }
    }

    @MainActor
    public static func dispatch<State>(
        _ event: AndroidMotionEvent,
        to runtime: Runtime<State>,
        density: Float,
        at now: Double
    ) {
        let touching = runtime.touching()
        let isTouch = event.pointerKind == .touch
        let action: AndroidMotionAction = event.action == .up && event.flags & AndroidTouch.flagCanceled != 0
            ? .cancel : event.action
        if touching {
            switch action {
            case .hoverMove, .hoverEnter, .hoverExit, .outside: return
            case .down, .move, .up, .cancel:
                if !isTouch { return }
            case .scroll: break
            }
        }
        let scale = density.isFinite ? max(0.5, density) : 1
        // NativeActivity supplies the combined display and view scale.
        // Recover unzoomed window coordinates only for a custom projection.
        let local = AndroidTouch.pxToDpPoint(xPx: event.xPx, yPx: event.yPx, scale: scale)
        let mapped = local.flatMap { runtime.mapHostViewPoint($0) }
        let id = AndroidTouch.pointerIdToUInt64(event.pointerId)
        let sample = event.isMouse ? PointerTelemetry(id: id) : event.telemetry.sample(id: id, scale: scale)
        let previous = runtime.replacePointerTelemetry(sample)
        defer { runtime.replacePointerTelemetry(previous) }
        runtime.hostInput(.pointer, eventTimestamp: event.eventTimeMs.map(AndroidTouch.eventTimeMsToSeconds)) {
            guard let pt = mapped else {
                switch action {
                case .up where isTouch, .cancel where isTouch:
                    runtime.dispatchMappedTouch(id: id, phase: .cancelled, at: nil, time: now)
                case .up:
                    runtime.releaseOffPlane(event.button, mods: event.mods, at: now)
                case .cancel:
                    runtime.cancelPointer(at: now)
                default:
                    if !isTouch { _ = runtime.observePointerLeave(at: now) }
                }
                return
            }
            switch action {
            case .down:
                (isTouch ? InputTime.PersonInput.touch : .press).arrived()
                runtime.setPrimaryPointer(isTouch ? .touch : .hover)
                if isTouch {
                    runtime.touch(id: id, phase: .started, at: pt, time: now, holdClock: now)
                } else {
                    if sample.kind == .mouse && runtime.pointer() != pt {
                        runtime.pointerMove(to: pt, mods: event.mods, at: now)
                    }
                    runtime.buttonDown(at: pt, button: event.button, mods: event.mods, at: now)
                }
            case .move where isTouch:
                runtime.touch(id: id, phase: .moved, at: pt, time: now)
            case .move:
                runtime.setPrimaryPointer(.hover)
                runtime.pointerMove(to: pt, mods: event.mods, at: now)
            case .hoverMove, .hoverEnter:
                if !isTouch {
                    runtime.setPrimaryPointer(.hover)
                    _ = runtime.observePointer(at: pt, mods: event.mods, at: now)
                }
            case .up:
                if isTouch { runtime.touch(id: id, phase: .ended, at: pt, time: now) }
                else {
                    if sample.kind == .mouse && runtime.pointer() != pt {
                        runtime.pointerMove(to: pt, mods: event.mods, at: now)
                    }
                    runtime.buttonUp(at: pt, button: event.button, mods: event.mods, at: now)
                }
            case .cancel:
                if isTouch { runtime.touch(id: id, phase: .cancelled, at: pt, time: now) }
                else { runtime.cancelPointer(at: now) }
            case .outside, .hoverExit:
                if !isTouch { runtime.pointerLeave(at: now) }
            case .scroll:
                let raw = RawAndroidScroll(xPx: event.xPx, yPx: event.yPx,
                                           hScroll: event.hScroll, vScroll: event.vScroll,
                                           hFactorPx: event.hFactorPx, vFactorPx: event.vFactorPx)
                let nativeScale = scale / AndroidMachine.sanitizeScale(runtime.zoom())
                AndroidWheel.decode(raw, scale: nativeScale, mods: event.mods)?.apply(to: runtime, at: now, mapped: pt)
            }
        }
    }
    /// Maps Android `AMotionEvent` / `MotionEvent` button-state bitmask to `PointerButton`.
    public static func button(from buttonState: Int32) -> PointerButton {
        if buttonState & 2 != 0 { return .secondary }
        if buttonState & 4 != 0 { return .middle }
        if buttonState & 8 != 0 { return .back }
        if buttonState & 16 != 0 { return .forward }
        return .primary
    }
}

/// Translates Android `AKEYCODE_*` keycodes into `Rune.Key`.
public enum AndroidKeyTranslator {
    /// Maps Android `AMETA_*` / `KeyEvent.META_*` bitmask into `Rune.Mods`.
    public static func modifiers(from metaState: Int32) -> Mods {
        Mods(
            shift: metaState & 1 != 0,
            ctrl: metaState & 0x1000 != 0,
            alt: metaState & 2 != 0,
            logo: metaState & 0x10000 != 0
        )
    }

    public static func translate(keyCode: Int32, unicodeChar: UInt32 = 0, pressed: Bool = true) -> Key? {
        switch keyCode {
        case AndroidKeyCode.mediaPlayPause: return .media(.playPause)
        case AndroidKeyCode.mediaPlay: return .media(.play)
        case AndroidKeyCode.mediaPause: return .media(.pause)
        case AndroidKeyCode.mediaStop: return .media(.stop)
        case AndroidKeyCode.mediaNext: return .media(.next)
        case AndroidKeyCode.mediaPrevious: return .media(.previous)
        case AndroidKeyCode.mediaRewind: return .media(.rewind)
        case AndroidKeyCode.mediaFastForward: return .media(.fastForward)
        case 19: return .arrowUp     // AKEYCODE_DPAD_UP
        case 20: return .arrowDown   // AKEYCODE_DPAD_DOWN
        case 21: return .arrowLeft   // AKEYCODE_DPAD_LEFT
        case 22: return .arrowRight  // AKEYCODE_DPAD_RIGHT
        case 57: return .modifier(.altLeft, pressed: pressed)
        case 58: return .modifier(.altRight, pressed: pressed)
        case 59: return .modifier(.shiftLeft, pressed: pressed)
        case 60: return .modifier(.shiftRight, pressed: pressed)
        case 61: return .tab         // AKEYCODE_TAB
        case 62: return .space       // AKEYCODE_SPACE
        case 23, 66, 160: return .enter  // AKEYCODE_ENTER, AKEYCODE_NUMPAD_ENTER
        case 67: return .backspace   // AKEYCODE_DEL
        case 82: return .contextMenu
        case 111: return .escape     // AKEYCODE_ESCAPE
        case 112: return .delete     // AKEYCODE_FORWARD_DEL
        case 113: return .modifier(.controlLeft, pressed: pressed)
        case 114: return .modifier(.controlRight, pressed: pressed)
        case 115: return .capsLock    // AKEYCODE_CAPS_LOCK (39ebfbf6f)
        case 116: return .scrollLock
        case 143: return .numLock     // AKEYCODE_NUM_LOCK (39ebfbf6f)
        case 117: return .modifier(.superLeft, pressed: pressed)
        case 118: return .modifier(.superRight, pressed: pressed)
        case 119: return .modifier(.fn, pressed: pressed)
        case 120: return .printScreen
        case 121: return .pause
        case 124: return .insert
        case 122: return .home       // AKEYCODE_MOVE_HOME
        case 123: return .end        // AKEYCODE_MOVE_END
        case 92: return .pageUp      // AKEYCODE_PAGE_UP
        case 93: return .pageDown    // AKEYCODE_PAGE_DOWN
        case 131...142:              // AKEYCODE_F1..F12
            return .f(UInt8(keyCode - 131 + 1))
        default:
            if unicodeChar >= 0x20, let scalar = UnicodeScalar(unicodeChar) {
                return .text(String(scalar))
            }
            return nil
        }
    }
}

/// Hardware dead keys are stateful. Hold an accent until the next printable key, and
/// preserve the resulting logical key for its release even if the modifier state changes.
struct AndroidHardwareKeyboard {
    enum Stroke: Equatable {
        case ignored, consumed, key(Key)
    }

    private var accent: UnicodeScalar?
    private var presses: [Int32: Stroke] = [:]
    private var bases: [Int32: Character] = [:]

    struct Delivery {
        let event: AndroidMappedKeyEvent?
        let consumed: Bool

        func send<State>(_ input: AndroidKeyEvent, to runtime: Runtime<State>, at time: Double) -> Bool {
            guard let event else { return consumed }
            return runtime.hostInput(input.action == .down ? .keyPress : .keyRelease) {
                if input.action == .down { InputTime.PersonInput.key.arrived() }
                return event.deliver(to: runtime, pressed: input.action == .down,
                                     isRepeat: input.repeatCount > 0, at: time)
            }
        }
    }

    mutating func map(_ event: AndroidKeyEvent, compose: (UInt32, UInt32) -> UInt32) -> Delivery {
        let stroke = translate(action: event.action.rawValue, code: event.keyCode, character: event.unicodeChar,
                               metaState: event.metaState, unmodified: event.unmodifiedChar, compose: compose)
        guard case .key(let key) = stroke else { return Delivery(event: nil, consumed: stroke == .consumed) }
        var mapped = AndroidMappedKeyEvent(runeKey: key, mods: event.mods)
        mapped.physical = AndroidInput.physicalKeyCode(event.keyCode)
        mapped.base = bases[event.keyCode] ?? AndroidInput.keyBase(event.keyCode,
                                                                  unmodified: Int32(bitPattern: event.unmodifiedChar))
        bases[event.keyCode] = event.action == .down ? mapped.base : nil
        return Delivery(event: mapped, consumed: false)
    }

    mutating func translate(action: Int32, code: Int32, character: UInt32,
                            metaState: Int32 = 0, unmodified: UInt32 = 0,
                            compose: (UInt32, UInt32) -> UInt32) -> Stroke {
        if action == 1 {
            if let pressed = presses.removeValue(forKey: code) { return pressed }
            guard let key = AndroidKeyTranslator.translate(keyCode: code, unicodeChar: character, pressed: false) else { return .ignored }
            return .key(key)
        }
        guard action == 0 else { return .ignored }
        if let repeated = presses[code] { return repeated }
        if character & 0x8000_0000 != 0, let nextAccent = UnicodeScalar(character & 0x7fff_ffff) {
            let previous = accent
            accent = nextAccent
            let stroke: Stroke
            if previous == nextAccent {
                accent = nil
                stroke = .key(.text(String(nextAccent)))
            } else {
                stroke = previous.map { .key(.text(String($0))) } ?? .consumed
            }
            presses[code] = stroke
            return stroke
        }
        let mapped = AndroidInput.mapKeyEvent(keyCode: code, metaState: metaState,
                                             unicodeChar: Int32(bitPattern: character),
                                             unmodifiedChar: Int32(bitPattern: unmodified))
        guard let key = mapped?.logical ?? AndroidKeyTranslator.translate(keyCode: code, unicodeChar: character)
            else { return .ignored }
        if case .modifier = key { return .key(key) }
        if case .media = key { return .key(key) }
        let stroke: Stroke
        if let accent, let scalar = UnicodeScalar(character), character >= 0x20, character != 0x7f {
            self.accent = nil
            let joined = compose(accent.value, scalar.value)
            let text = joined == 0 ? nil : UnicodeScalar(joined).map { String($0) }
            stroke = .key(.text(text ?? (String(accent) + String(scalar))))
        } else if accent != nil && (key == .backspace || key == .escape) {
            accent = nil
            stroke = .consumed
        } else {
            accent = nil
            stroke = .key(key)
        }
        presses[code] = stroke
        return stroke
    }
}

/// Snapshot of Android `AConfiguration` display density, insets, and night mode.
public struct AndroidConfigurationState: Sendable, Equatable {
    public var densityDPI: Int32
    public var isNightMode: Bool
    /// Safe-area insets `(top, right, bottom, left)` in logical DP.
    public var safeAreaInsets: SIMD4<Float>

    public init(
        densityDPI: Int32 = 160,
        isNightMode: Bool = false,
        safeAreaInsets: SIMD4<Float> = .zero
    ) {
        self.densityDPI = max(120, densityDPI)
        self.isNightMode = isNightMode
        self.safeAreaInsets = safeAreaInsets
    }

    public var pixelScale: Float {
        Float(densityDPI) / 160.0
    }
}

/// Normalized Android `AKeyEvent` / `android.view.KeyEvent` payload.
public struct AndroidKeyEvent: Sendable, Equatable {
    public enum Action: Int32, Sendable, Equatable {
        case down = 0
        case up = 1
    }

    public var action: Action
    public var keyCode: Int32
    public var metaState: Int32
    public var repeatCount: Int32
    public var unicodeChar: UInt32
    public var unmodifiedChar: UInt32

    public init(
        action: Action,
        keyCode: Int32,
        metaState: Int32 = 0,
        repeatCount: Int32 = 0,
        unicodeChar: UInt32 = 0,
        unmodifiedChar: UInt32 = 0
    ) {
        self.action = action
        self.keyCode = keyCode
        self.metaState = metaState
        self.repeatCount = repeatCount
        self.unicodeChar = unicodeChar
        self.unmodifiedChar = unmodifiedChar
    }

    public var mods: Mods {
        AndroidInput.mapMods(metaState)
    }
}

/// Configuration for embedding a Rune view inside an Android `RuneSurfaceView`.
public struct AndroidSurfaceConfig: Sendable, Equatable {
    public var initialSize: Vec2
    public var configuration: AndroidConfigurationState
    public var darkOverride: Bool?
    public var reducedMotion: Bool
    public var timeScale: Double
    public var sceneName: String?
    public var transparentBackground: Bool
    public var forwardSafeAreaInsets: Bool

    public init(
        initialSize: Vec2 = Vec2(320, 240),
        configuration: AndroidConfigurationState = AndroidConfigurationState(),
        darkOverride: Bool? = nil,
        reducedMotion: Bool = false,
        timeScale: Double = 1.0,
        sceneName: String? = nil,
        transparentBackground: Bool = false,
        forwardSafeAreaInsets: Bool = false
    ) {
        self.initialSize = initialSize
        self.configuration = configuration
        self.darkOverride = darkOverride
        self.reducedMotion = reducedMotion
        self.timeScale = max(0, timeScale)
        self.sceneName = sceneName
        self.transparentBackground = transparentBackground
        self.forwardSafeAreaInsets = forwardSafeAreaInsets
    }
}

/// Lifecycle phase of an embedded `RuneSurfaceView` host.
public enum AndroidSurfaceLifecycleState: String, Sendable, Equatable {
    case created
    case attached
    case surfaceReady
    case paused
    case disposed
}

/// Scheduling outcome returned after stepping a frame in `AndroidSurfaceHost`.
public enum AndroidFrameDisposition: Sendable, Equatable {
    /// Actively animating or dirty; schedule the next Choreographer VSync immediately.
    case continueAnimating
    /// Idle until the next timer, hover, or touch-hold deadline (`seconds > 0`).
    case wakeAfter(Double)
    /// Fully idle; sleep until the next input event or `Waker` wakeup.
    case idle
    /// The embedded Rune runtime requested close or quit.
    case closeRequested
    /// No frame was drawn because the view is disposed, hidden, or lacks a valid surface.
    case skipped

    /// C/JNI delay convention matching `RuneAndroidSurfaceCallbacks.frame`.
    public var nativeDelaySeconds: Double {
        switch self {
        case .continueAnimating: return 0
        case .wakeAfter(let seconds): return max(0, seconds)
        case .idle, .skipped: return -1
        case .closeRequested: return -.infinity
        }
    }
}

/// Portable host managing a Rune `Runtime<State>` embedded inside an Android `RuneSurfaceView`.
///
/// Handles Android surface lifecycle (`surfaceCreated` / `surfaceChanged` / `surfaceDestroyed`),
/// window attachment/visibility/focus, configuration and density updates, safe-area insets,
/// touch/pointer/hover/scroll/key translation, dead-key composition, and frame pacing.
@MainActor
public final class AndroidSurfaceHost<State> {
    public let runtime: Runtime<State>
    public let waker: Waker
    public let config: AndroidSurfaceConfig

    public private(set) var lifecycleState: AndroidSurfaceLifecycleState = .created
    public private(set) var configuration: AndroidConfigurationState
    public private(set) var pixelWidth: Int32 = 0
    public private(set) var pixelHeight: Int32 = 0
    public private(set) var isAttachedToWindow = false
    public private(set) var isSurfaceReady = false
    public private(set) var isVisible = false
    public private(set) var hasWindowFocus = false
    public private(set) var isDisposed = false
    public private(set) var presentedFrameCount: UInt64 = 0

    /// Invoked whenever state changes, safe-area updates, or background `Waker.wake()` need a redraw.
    public var onRequestFrame: (@Sendable () -> Void)? {
        didSet {
            let callback = onRequestFrame
            waker.setCallback { callback?() }
        }
    }

    /// Invoked when the embedded Rune UI requests closing or quitting.
    public var onCloseRequested: (() -> Void)?

    /// Invoked when EGL resources should be torn down (`Bool` indicates whether the GL context is current).
    public var onReleaseGPU: ((Bool) -> Void)?

    private let appShared: AppShared<State>
    private var savedHooks: SavedStateHooks<State>
    private var restoredActivityState = false

    /// The embedding Activity owns persistence of these bytes.
    public func saveState() -> [UInt8]? {
        guard case let .bytes(bytes) = runtime.withTurnRead({ savedHooks.snapshot($0) }) else { return nil }
        return try? SavedStateBundle(visibleStack: ["main"], entries: [("main", bytes)]).encode()
    }

    @discardableResult public func restoreSavedState(_ bytes: [UInt8]) -> Bool {
        guard !restoredActivityState, let payload = SavedStateBundle.decode(bytes)?.bytes(for: "main") else {
            return false
        }
        restoredActivityState = savedHooks.apply(payload, to: runtime)
        return restoredActivityState
    }

    private let lifecycle = MobileWindowLifecycle<State>()
    private let compositor: AnyCompositor<State>?
    private let appearanceOverride: Bool?
    private let clock: () -> Double
    #if os(Android)
    private var androidFrameClock = AndroidFrameTargetClock()
    #endif
    private var activeFinger: Int32?
    private var heldMouseButtons: Int32 = 0
    private var lastMods: Mods = .none
    private var keyboard = AndroidHardwareKeyboard()
    private var hasSeenVisibility = false
    private var hasBeenActive = false
    private var onDisposeHook: (() -> Void)?

    public convenience init(
        spec: AppSpec<State>,
        config: AndroidSurfaceConfig = AndroidSurfaceConfig(),
        clock: (() -> Double)? = nil
    ) {
        var app = App(
            title: spec.title,
            size: spec.size,
            minSize: spec.minSize,
            dark: spec.dark,
            state: spec.makeState(),
            view: spec.view
        )
        app.sceneRegistry = spec.sceneRegistry
        app.inspectSocketEndpoint = spec.inspectSocketEndpoint
        app.windowOptionsValue.inspectDenyInput = spec.inspectInputDenied
        app.fontData = spec.fonts
        app.fontFamilies = spec.families
        app.familyFeatureDefaults = spec.familyFeatureDefaults
        app.setupHook = spec.setup
        app.setupStateHook = spec.setupState
        app.pollHook = spec.poll
        app.onClockChangeHook = spec.onClockChange
        app.turnHooks = spec.turnHooks
        app.onKeyHook = spec.onKey
        app.srgbBlendEnabled = spec.srgbBlend
        app.wideColorEnabled = spec.wideColor
        app.wideColorBlendValue = spec.wideColorBlend
        app.wideColorDepthValue = spec.wideColorDepth
        app.systemChromeValue = spec.systemChrome
        app.maxNativeMaterialsValue = spec.maxNativeMaterials
        self.init(app: app, config: config, clock: clock) {
            $0.onAppFileDrop = spec.onFileDrop
            $0.onFileDrop = spec.onFileDropPhase
        }
    }

    public init(
        app: App<State>,
        config: AndroidSurfaceConfig = AndroidSurfaceConfig(),
        clock: (() -> Double)? = nil,
        configure: (Runtime<State>) -> Void = { _ in }
    ) {
        self.config = config
        self.configuration = config.configuration
        self.appShared = app.sharedHandle.shared
        self.compositor = app.compositorValue
        self.waker = Waker()
        HeadlessRunner.registerFonts(app.fontData)

        let appearanceOverride = config.darkOverride ?? app.dark
        self.appearanceOverride = appearanceOverride
        let initialViewport = (config.initialSize.x > 0 && config.initialSize.y > 0)
            ? config.initialSize
            : app.size
        let initialScale = max(0.5, config.configuration.pixelScale)

        let runtime = app.makeRuntime(
            viewport: initialViewport,
            pixelScale: initialScale,
            systemDark: appearanceOverride ?? config.configuration.isNightMode,
            reducedMotion: config.reducedMotion,
            waker: waker,
            sceneName: config.sceneName
        )
        runtime.enableAsyncSystemFallbacks()
        runtime.setWindowKey("main")
        lifecycle.configure(app)
        runtime.recordEvents = false
        if app.windowOptionsValue.transparent || config.transparentBackground {
            runtime.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        }
        configure(runtime)
        runtime.readSystemContrastSettings()
        if config.configuration.safeAreaInsets != .zero {
            _ = runtime.setSafeAreaInsets(config.configuration.safeAreaInsets)
        }
        self.runtime = runtime
        self.savedHooks = app.savedStateHooks
        restoredActivityState = savedHooks.initial != nil && savedHooks.restore != nil

        if let clock {
            self.clock = clock
            runtime.wallStart = nil
        } else {
            let start = ProcessInfo.processInfo.systemUptime
            let timeScale = config.timeScale
            runtime.wallStart = timeScale == 1 ? start : nil
            self.clock = { (ProcessInfo.processInfo.systemUptime - start) * timeScale }
        }
    }

    internal func installDisposeHook(_ hook: @escaping () -> Void) {
        onDisposeHook = hook
    }

    private func now() -> Double {
        clock()
    }

    fileprivate func trimMemory(_ action: AndroidTrimMemoryAction,
                                warning: ((inout State, inout Tx) -> Bool)?) {
        if runtime.androidTrimMemory(action, at: now(), warning: warning) {
            runtime.waker.wake()
        }
    }

    private func refreshLifecycleState() {
        if isDisposed {
            lifecycleState = .disposed
        } else if isSurfaceReady && (isVisible || !hasSeenVisibility) {
            lifecycleState = .surfaceReady
        } else if hasBeenActive {
            lifecycleState = .paused
        } else if isAttachedToWindow {
            lifecycleState = .attached
        } else {
            lifecycleState = .created
        }
    }

    private func applyViewport(width: Int32, height: Int32, scale: Float) {
        let clampedScale = max(0.5, scale)
        runtime.pixelScale = clampedScale
        if width > 0 && height > 0 {
            runtime.viewport = Vec2(Float(width) / clampedScale, Float(height) / clampedScale)
        }
    }

    /// Called from `View.onAttachedToWindow()`.
    public func attachToWindow() {
        guard !isDisposed else { return }
        isAttachedToWindow = true
        refreshLifecycleState()
    }

    /// Called from `View.onDetachedFromWindow()`. Suspends active input and pauses rendering while preserving state.
    public func detachFromWindow() {
        guard !isDisposed else { return }
        isAttachedToWindow = false
        if hasWindowFocus {
            setWindowFocus(false)
        }
        if isVisible {
            setVisible(false)
        }
        suspendInput()
        hasBeenActive = true
        refreshLifecycleState()
    }

    /// Called from `SurfaceHolder.Callback.surfaceCreated`.
    public func surfaceCreated(width: Int32 = 0, height: Int32 = 0) {
        guard !isDisposed else { return }
        isSurfaceReady = true
        hasBeenActive = true
        if width > 0 && height > 0 {
            pixelWidth = width
            pixelHeight = height
            applyViewport(width: width, height: height, scale: runtime.pixelScale)
        }
        refreshLifecycleState()
    }

    /// Called from `SurfaceHolder.Callback.surfaceChanged`.
    public func surfaceChanged(
        width: Int32,
        height: Int32,
        density: Float? = nil,
        isNightMode: Bool? = nil
    ) {
        guard !isDisposed else { return }
        isSurfaceReady = true
        hasBeenActive = true
        pixelWidth = max(0, width)
        pixelHeight = max(0, height)
        if density != nil || isNightMode != nil {
            updateConfiguration(density: density, isNightMode: isNightMode)
        } else {
            applyViewport(width: pixelWidth, height: pixelHeight, scale: runtime.pixelScale)
        }
        refreshLifecycleState()
    }

    /// Called from `SurfaceHolder.Callback.surfaceDestroyed`. Releases GPU resources while preserving UI state.
    public func surfaceDestroyed(contextCurrent: Bool = false) {
        guard !isDisposed else { return }
        isSurfaceReady = false
        hasBeenActive = true
        suspendInput()
        onReleaseGPU?(contextCurrent)
        runtime.setRenderTier(nil)
        runtime.resetShaderStatuses()
        refreshLifecycleState()
    }

    /// Called from `View.onVisibilityChanged` / `View.onWindowVisibilityChanged`.
    public func setVisible(_ visible: Bool) {
        guard !isDisposed else { return }
        hasSeenVisibility = true
        if !visible { hasBeenActive = true }
        let changed = isVisible != visible
        isVisible = visible
        if changed {
            let time = now()
            runtime.setLiveVisible(visible, at: time)
            appShared.setVisible(visible)
            if !visible {
                suspendInput()
            }
        }
        refreshLifecycleState()
    }

    /// Called from `View.onWindowFocusChanged`.
    public func setWindowFocus(_ focused: Bool) {
        guard !isDisposed else { return }
        guard hasWindowFocus != focused else { return }
        hasWindowFocus = focused
        runtime.windowFocus(focused, at: now())
        if !focused {
            suspendInput()
        }
    }

    /// Applies a full `AndroidConfigurationState` snapshot (density, night mode, safe-area insets).
    public func setConfiguration(_ newConfig: AndroidConfigurationState) {
        guard !isDisposed else { return }
        configuration = newConfig
        applyViewport(width: pixelWidth, height: pixelHeight, scale: newConfig.pixelScale)
        runtime.systemDark = appearanceOverride ?? newConfig.isNightMode
        _ = runtime.setSafeAreaInsets(newConfig.safeAreaInsets)
    }

    /// Applies an incremental Android configuration update from `onConfigurationChanged` or `surfaceChanged`.
    public func updateConfiguration(
        densityDPI: Int32? = nil,
        density: Float? = nil,
        isNightMode: Bool? = nil
    ) {
        guard !isDisposed else { return }
        let resolvedDPI: Int32
        if let densityDPI, densityDPI > 0 {
            resolvedDPI = max(120, densityDPI)
        } else if let density, density > 0 {
            resolvedDPI = max(120, Int32((density * 160.0).rounded()))
        } else {
            resolvedDPI = configuration.densityDPI
        }
        let resolvedScale: Float
        if let density, density > 0 {
            resolvedScale = max(0.5, density)
        } else {
            resolvedScale = max(0.5, Float(resolvedDPI) / 160.0)
        }
        configuration.densityDPI = resolvedDPI
        if let isNightMode {
            configuration.isNightMode = isNightMode
        }
        applyViewport(width: pixelWidth, height: pixelHeight, scale: resolvedScale)
        runtime.systemDark = appearanceOverride ?? configuration.isNightMode
    }

    /// Updates safe-area insets `(top, right, bottom, left)` in logical DP.
    public func setSafeAreaInsets(_ insets: SIMD4<Float>) {
        guard !isDisposed else { return }
        configuration.safeAreaInsets = insets
        if runtime.setSafeAreaInsets(insets) {
            onRequestFrame?()
        }
    }

    /// Dispatches a touch, pointer, hover, or mouse-wheel scroll event from `RuneSurfaceView`.
    public func dispatchMotion(_ event: AndroidMotionEvent) {
        guard !isDisposed else { return }
        if event.pointerKind == .touch {
            if event.action == .down && activeFinger == nil {
                activeFinger = event.pointerId
            }
            if (event.action == .up || event.action == .cancel) && event.pointerId == activeFinger {
                activeFinger = nil
            }
        }
        let at = now()
        if let edges = AndroidMotionTranslator.edges(event, held: &heldMouseButtons) {
            for edge in edges { AndroidMotionTranslator.dispatch(edge, to: runtime, density: runtime.pixelScale, at: at) }
        } else {
            AndroidMotionTranslator.dispatch(event, to: runtime, density: runtime.pixelScale, at: at)
        }
    }

    /// Dispatches a hardware or editor-synthesized key event from `RuneSurfaceView`.
    @discardableResult
    public func dispatchKey(
        _ event: AndroidKeyEvent,
        composeDeadKey: (UInt32, UInt32) -> UInt32 = { _, _ in 0 }
    ) -> Bool {
        guard !isDisposed else { return false }
        let mods = event.mods
        let time = now()
        if mods != lastMods {
            lastMods = mods
            runtime.dispatchModifiers(mods, at: time)
        }
        let delivery = keyboard.map(event, compose: composeDeadKey)
        return delivery.send(event, to: runtime, at: time)
    }

    /// Cancels active fingers, pointer capture, held modifiers, and pending dead-key state.
    public func suspendInput() {
        heldMouseButtons = 0
        keyboard = AndroidHardwareKeyboard()
        lastMods = .none
        if let id = activeFinger {
            runtime.touch(id: UInt64(UInt32(bitPattern: id)), phase: .cancelled, at: .zero, time: now())
            activeFinger = nil
        }
        runtime.cancelPointer(at: now())
    }

    /// Mutates the embedded Rune app state directly from host code and schedules a frame.
    public func update(_ body: (inout State, inout Tx) -> Void) {
        guard !isDisposed else { return }
        runtime.update(body)
        onRequestFrame?()
    }

    /// Runs or queries idle background text preparation turns.
    public func textIdleTurn(run: Bool) -> Bool {
        guard !isDisposed, !runtime.hasPendingCommit else { return false }
        return run ? runtime.textIdleTurn() : runtime.textIdleOwed
    }

    /// Evaluates one Choreographer frame and returns the next pacing disposition.
    ///
    /// Pass a custom `draw` closure on Android to submit via `PortableGLRenderer`; omit it on
    /// macOS/headless hosts to evaluate `runtime.frame(at:)` directly.
    @discardableResult
    public func stepFrame(
        width: Int32,
        height: Int32,
        density: Float,
        isDark: Bool,
        draw: ((Runtime<State>, Double) throws -> Void)? = nil
    ) throws -> AndroidFrameDisposition {
        try stepFrame(width: width, height: height, density: density, isDark: isDark,
                      awaitingSwap: false, draw: draw)
    }

    // A caller-supplied successful draw owns presentation. The native host's
    // draw only fills the back buffer and must wait for EGL's confirmation.
    func stepFrame(
        width: Int32, height: Int32, density: Float, isDark: Bool, awaitingSwap: Bool,
        draw: ((Runtime<State>, Double) throws -> Void)?
    ) throws -> AndroidFrameDisposition {
        guard !isDisposed, isSurfaceReady, isVisible, width > 0, height > 0 else {
            return .skipped
        }
        pixelWidth = width
        pixelHeight = height
        updateConfiguration(density: density, isNightMode: isDark)

        #if os(Android)
        let time = androidFrameClock.advance(now: now(), scale: config.timeScale, lagNanos: rune_android_frame_lag_nanos())
        #else
        let time = now()
        #endif
        _ = MainQueueDispatcher.shared.drain()
        let requests = appShared.applyStateUpdates(to: runtime, at: time)

        if !lifecycle.hiddenForCleanup {
            if let draw {
                try draw(runtime, time)
            } else {
                _ = runtime.frame(at: time)
            }
            presentedFrameCount &+= 1
            if !awaitingSwap { runtime.finishEmbeddedColdTrim() }
        }

        if lifecycle.step(runtime, close: requests.window == .close,
                          quit: requests.quit || requests.relaunch, at: time) {
            onCloseRequested?()
            return .closeRequested
        }
        if !lifecycle.hiddenForCleanup,
           runtime.isAnimating || compositor?.isAnimating == true || runtime.hasPendingCommit || runtime.poll != nil {
            return .continueAnimating
        }
        let next = config.timeScale > 0
            ? runtime.nextWakeDeadline(after: time).map { max(0, ($0 - time) / config.timeScale) } : nil
        guard let delay = lifecycle.delay(until: next) else { return .idle }
        return .wakeAfter(delay)
    }

    /// Permanently tears down the embedded Rune runtime, GPU hook, and semantics hook. Idempotent.
    public func dispose(contextCurrent: Bool = false) {
        guard !isDisposed else { return }
        isDisposed = true
        lifecycleState = .disposed
        runtime.closeFrameCaptureHost()
        isSurfaceReady = false
        isAttachedToWindow = false
        isVisible = false
        hasWindowFocus = false
        suspendInput()
        onReleaseGPU?(contextCurrent)
        runtime.setRenderTier(nil)
        runtime.resetShaderStatuses()
        onRequestFrame = nil
        onDisposeHook?()
        onDisposeHook = nil
        lifecycle.terminateAndroid(runtime, at: now())
        runtime.cancelPreparedText()
        onCloseRequested = nil
        onReleaseGPU = nil
    }
}

/// Registry mapping `RuneSurfaceView` factory names to Swift view builders.
@MainActor
public final class AndroidSurfaceFactoryRegistry {
    public static let shared = AndroidSurfaceFactoryRegistry()

    private var factories: [String: @MainActor (UnsafeMutableRawPointer) throws -> Void] = [:]

    public init() {}

    public func register(
        named name: String,
        builder: @escaping @MainActor (UnsafeMutableRawPointer) throws -> Void
    ) {
        factories[name] = builder
    }

    public func unregister(named name: String) {
        factories.removeValue(forKey: name)
    }

    public func contains(_ name: String) -> Bool {
        factories[name] != nil
    }

    public var registeredNames: [String] {
        factories.keys.sorted()
    }

    @discardableResult
    public func instantiate(named name: String, surface: UnsafeMutableRawPointer) throws -> Bool {
        guard let builder = factories[name] else { return false }
        try builder(surface)
        return true
    }

    public func removeAll() {
        factories.removeAll()
    }
}

#if os(Android)
enum AndroidHostError: Error, CustomStringConvertible {
    case missingActivity, attachFailed, surfaceAttachFailed, missingShader(String)
    var description: String {
        switch self {
        case .missingActivity: "Start Rune from ANativeActivity_onCreate using AndroidApp.attach(to:spec:)."
        case .attachFailed: "Could not attach Rune to this NativeActivity main looper (Android API 24+ required)."
        case .surfaceAttachFailed: "Could not attach Rune to this RuneSurfaceView host (Android API 24+ required)."
        case .missingShader(let name): "Missing APK asset GL/\(name)."
        }
    }
}

private final class AndroidWake: Sendable {
    let fd: Int32
    init(_ fd: Int32) { self.fd = fd }
    deinit { rune_android_close_wake(fd) }
}

func androidOpenLinks<State>(_ runtime: Runtime<State>, activity: UnsafeMutableRawPointer?) {
    runtime.refuseShare("this platform has no share sheet Rune can show")
    runtime.flushHostedLinks { link, reply in
        let outcome = AndroidUrlOpener.open(link.url) { normalized in
            Array(normalized.utf16).withUnsafeBufferPointer { utf16 in
                rune_android_open_external_link(activity, utf16.baseAddress, Int32(utf16.count)) != 0
            }
        }
        reply(outcome.map { _ in () })
    }
}

/// Both NativeActivity and SurfaceView run on Android's UI thread. Re-read
/// the accessibility preference on focus so a change made in Settings takes
/// effect without recreating the Activity.
func androidSystemLongPress(_ activity: UnsafeMutableRawPointer?) -> Double {
    AndroidTouch.longPressMsToSeconds(rune_android_long_press_timeout(activity)) ?? 0
}

/// Read before launching an app or instantiating a SurfaceView factory.
/// A missing platform callback leaves the POSIX fallback intact.
private func androidHostLanguages(_ context: UnsafeMutableRawPointer?) -> [String]? {
    guard let context else { return nil }
    var result: [String]?
    withUnsafeMutablePointer(to: &result) { pointer in
        rune_android_read_languages(context, pointer) { output, primary, fallback in
            guard let output, let primary, let fallback else { return }
            output.assumingMemoryBound(to: Optional<[String]>.self).pointee =
                PlatformLanguages.mergeBCP47TagLists(String(cString: primary), String(cString: fallback))
        }
    }
    return result
}

private func androidHostHourCycle(_ context: UnsafeMutableRawPointer?) -> HourCycle? {
    switch rune_android_read_hour_cycle(context) {
    case 12: HourCycle.setAndroidHourCycle(.h12)
    case 24: HourCycle.setAndroidHourCycle(.h24)
    default: nil
    }
}

private func installAndroidContext(_ context: UnsafeMutableRawPointer?) {
    AndroidApp.captureDirectories(from: context)
    _ = androidHostHourCycle(context)
    if let languages = androidHostLanguages(context) { PlatformLanguages.publish(languages) }
}

/// The NDK invokes all activity, input queue, and display callbacks on Android's UI thread.
@MainActor
private final class AndroidSession {
    let waker = Waker()
    private let drawFrame: (Int32, Int32, Float, Bool) throws -> Double
    let shutdown: () -> Void
    var activity: UnsafeMutableRawPointer { frames.activity }
    let frames: AndroidActivityFrames
    let refreshLanguages: (UnsafeMutableRawPointer) -> Void

    init<State>(activity: UnsafeMutableRawPointer, app: App<State>, parsed: ToolingArgs,
                configure: (Runtime<State>) -> Void) {
        rune_android_clipboard_prepare(activity)
        let prewarm = AndroidRendererPrewarm(activity: activity, app: app)
        HeadlessRunner.registerFonts(app.fontData)
        let appearanceOverride = parsed.darkOverride ?? app.dark
        let runtime = app.makeRuntime(viewport: app.size, pixelScale: 1, systemDark: appearanceOverride,
                                      reducedMotion: parsed.reducedMotion, waker: waker, sceneName: parsed.sceneName)
        let lifecycle = MobileWindowLifecycle<State>()
        lifecycle.configure(app)
        runtime.enableAsyncSystemFallbacks()
        runtime.recordEvents = false
        if app.windowOptionsValue.transparent {
            runtime.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        }
        runtime.urlOpener.headless = false
        configure(runtime)
        if runtime.boundClipboard == nil { runtime.useClipboard(.shared) }
        runtime.watchClipboardChanges(shared: app.sharedHandle.shared)
        runtime.readSystemContrastSettings()
        runtime.syncOSHourCycle()
        refreshLanguages = { activity in
            if let cycle = androidHostHourCycle(activity) { runtime.syncOSHourCycleEvent(cycle) }
            if let languages = androidHostLanguages(activity) { runtime.receivePlatformLanguages(languages) }
        }
        runtime.setSystemTextScale(AndroidMachine.sanitizeTextScale(rune_android_read_font_scale(activity)))
        runtime.setPrimaryPointer(.touch)
        runtime.windowFocused = false
        let start = ProcessInfo.processInfo.systemUptime
        runtime.wallStart = parsed.timeScale == 1 ? start : nil
        let now = { (ProcessInfo.processInfo.systemUptime - start) * parsed.timeScale }
        let frames = AndroidActivityFrames(activity: activity, app: app, runtime: runtime,
                                           prewarm: prewarm, parsed: parsed, now: now)
        self.frames = frames
        drawFrame = { width, height, scale, dark in
            let time = frames.beginFrame(width: width, height: height, scale: scale, dark: dark)
            let delay = lifecycle.hiddenForCleanup ? -1 : try frames.render(at: time)
            let exit = frames.exit.take()
            if lifecycle.step(runtime, close: exit.close, quit: exit.quit, at: time) {
                rune_android_finish(frames.activity)
                return -1
            }
            return lifecycle.delay(until: delay < 0 ? nil : delay) ?? -1
        }
        shutdown = {
            frames.exit.rootQuitDelivered = lifecycle.handOffAndroidQuit()
            frames.exit.rootCloseDelivered = lifecycle.didDeliverClose
            frames.shutdown()
            runtime.cancelPreparedText()
            ReadySignal.clear()
        }
    }

    func draw(width: Int32, height: Int32, scale: Float, dark: Bool) -> Double {
        do { return try drawFrame(width, height, scale, dark) }
        catch {
            AndroidLogcat.write(priority: .error, text: String(describing: error))
            rune_android_finish(frames.activity)
            return -.infinity
        }
    }
}

private func session(_ state: UnsafeMutableRawPointer?) -> AndroidSession {
    Unmanaged<AndroidSession>.fromOpaque(state!).takeUnretainedValue()
}

/// Type-erased Android UI-thread bridge connecting `RuneAndroidSurface` C callbacks to `AndroidSurfaceHost<State>`.
@MainActor
private final class AndroidSurfaceSession {
    let drawFrame: (Int32, Int32, Float, Bool) -> Double
    let frameSwapped: () -> Void
    let textIdle: (Bool) -> Bool
    let pollGPU: (Bool) -> Bool
    let takePreparedContext: (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    let releaseGPU: (Bool) -> Void
    let surfaceChanged: (Int32, Int32) -> Void
    let surfaceDestroyed: () -> Void
    let configChanged: (Int32, Float, Bool) -> Void
    let safeArea: (Float, Float, Float, Float) -> Void
    let motion: (AndroidMotionEvent) -> Void
    let key: (AndroidKeyEvent) -> Bool
    let suspendInput: () -> Void
    let focus: (Bool) -> Void
    let visible: (Bool) -> Void
    let shutdown: () -> Void

    init<State>(surface: UnsafeMutableRawPointer, host: AndroidSurfaceHost<State>, app: App<State>) {
        let refreshLongPress = {
            host.runtime.setTouchLongPress(androidSystemLongPress(rune_android_surface_context_shim(surface)))
        }
        refreshLongPress()
        let context = rune_android_surface_context_shim(surface)
        host.runtime.setSystemTextScale(AndroidMachine.sanitizeTextScale(rune_android_read_font_scale(context)))
        host.runtime.setPrimaryPointer(.touch)
        let prewarm = AndroidRendererPrewarm(activity: context, app: app)
        host.runtime.urlOpener.headless = false
        if host.runtime.boundClipboard == nil { host.runtime.useClipboard(.shared) }
        host.runtime.watchClipboardChanges(shared: app.sharedHandle.shared)
        let semanticsHandle = rune_android_surface_semantics_shim(surface)
        let semantics: AndroidSemanticBridge<State>? = semanticsHandle.map {
            AndroidSemanticBridge(activity: $0, runtime: host.runtime, shared: app.sharedHandle.shared,
                                  excludeFromCapture: app.excludeFromCaptureValue ?? false)
        }
        semantics?.bindSavedState(save: { [weak host] in host?.saveState() }, restore: { [weak host] in
            host?.restoreSavedState($0) == true
        })
        var renderer: PortableGLRenderer?
        var pendingTrim: AndroidTrimMemoryAction?
        var trimAfterSwap = false
        frameSwapped = {
            guard trimAfterSwap else { return }
            trimAfterSwap = false
            host.runtime.finishEmbeddedColdTrim {
                if let renderer { host.runtime.trimEmbeddedSpareLayers(renderer) }
            }
        }
        semantics?.bindMemoryWarning { [weak host, warning = app.onMemoryWarningHook] action in
            guard let host else { return false }
            host.trimMemory(action, warning: warning)
            if renderer != nil {
                pendingTrim = max(action, pendingTrim ?? .soft)
                rune_android_surface_request_gpu_poll(surface)
            }
            return true
        }
        takePreparedContext = { display, config in
            let context = prewarm.take(display: display, config: config, renderer: &renderer)
            if context != nil, let renderer { host.runtime.installGpuTier(renderer.adapter) }
            return context
        }
        var nativeKeyboardVisible = false

        host.onCloseRequested = {
            rune_android_surface_request_close(surface)
        }
        host.onReleaseGPU = { contextCurrent in
            pendingTrim = nil
            semantics?.suspendWork()
            if contextCurrent { renderer?.close() } else { renderer?.abandon() }
            renderer = nil
        }
        host.installDisposeHook {
            semantics?.close()
        }

        textIdle = { run in host.textIdleTurn(run: run) }
        pollGPU = { run in
            if let action = pendingTrim {
                guard run else { return true }
                pendingTrim = nil
                renderer?.trimAndroidMemory(action)
            }
            guard let renderer, renderer.needsSurfaceCompletionPoll else { return false }
            return run ? renderer.pollSurfaceCompletions() : true
        }
        releaseGPU = { contextCurrent in
            trimAfterSwap = false
            semantics?.suspendWork()
            host.onReleaseGPU?(contextCurrent)
            host.runtime.setRenderTier(nil)
            host.runtime.resetShaderStatuses()
        }
        surfaceChanged = { width, height in
            if let renderer { host.runtime.installGpuTier(renderer.adapter) }
            host.surfaceChanged(width: width, height: height)
        }
        surfaceDestroyed = {
            semantics?.setSelectionExposure(attached: false)
            host.surfaceDestroyed(contextCurrent: false)
        }
        configChanged = { dpi, density, dark in
            refreshLongPress()
            if let cycle = androidHostHourCycle(context) { host.runtime.syncOSHourCycleEvent(cycle) }
            if let languages = androidHostLanguages(context) { host.runtime.receivePlatformLanguages(languages) }
            if semantics?.isAttached != true {
                host.runtime.setSystemTextScale(AndroidMachine.sanitizeTextScale(rune_android_read_font_scale(context)))
            }
            host.updateConfiguration(densityDPI: dpi, density: density, isNightMode: dark)
        }
        safeArea = { top, right, bottom, left in
            host.setSafeAreaInsets(SIMD4(top, right, bottom, left))
        }
        motion = { event in
            if event.action == .down { semantics?.startWork(at: ProcessInfo.processInfo.systemUptime) }
            host.dispatchMotion(event)
        }
        key = { event in
            host.dispatchKey(event) { accent, char in
                rune_android_surface_compose_key(surface, accent, char)
            }
        }
        suspendInput = {
            semantics?.suspendWork()
            host.suspendInput()
        }
        focus = { active in
            semantics?.setSelectionExposure(focused: active)
            if active { refreshLongPress() }
            host.setWindowFocus(active)
        }
        let media = AndroidMediaHost()
        visible = {
            media.visible($0)
            if !$0 { semantics?.suspendWork() }
            semantics?.setSelectionExposure(visible: $0)
            host.setVisible($0)
        }
        shutdown = {
            host.dispose(contextCurrent: false)
            media.shutdown()
        }

        drawFrame = { width, height, scale, dark in
            trimAfterSwap = false
            do {
                let disposition = try host.stepFrame(
                    width: width,
                    height: height,
                    density: scale,
                    isDark: dark,
                    awaitingSwap: true
                ) { runtime, time in
                    if renderer == nil {
                        renderer = try PortableGLRenderer.forSurface(
                            resolve: rune_android_resolve,
                            isGLES: true,
                            bundledShaderAssets: true
                        ) { name in
                            guard let bytes = rune_android_surface_read_shader(surface, name) else {
                                throw AndroidHostError.missingShader(name)
                            }
                            defer { rune_android_free_string(bytes) }
                            return String(cString: bytes)
                        }
                    }
                    guard let renderer else {
                        throw PortableGLRenderer.RenderError("Rune GLES renderer is unavailable")
                    }
                    if runtime.renderTier() == nil { runtime.installGpuTier(renderer.adapter) }
                    let updateStart = ProcessInfo.processInfo.systemUptime
                    semantics?.startWork(at: updateStart)
                    runtime.setCaptureHosted(true)
                    renderer.setFrameWake(runtime.waker)
                    let frame = renderer.frame(runtime, at: time)
                    let updateMS = (ProcessInfo.processInfo.systemUptime - updateStart) * 1000
                    let activity = frame.compositorActivity(app.compositorValue)
                    try renderer.draw(
                        frame,
                        compositor: app.compositorValue,
                        runtime: runtime,
                        at: time,
                        updateMilliseconds: updateMS,
                        activity: activity
                    )
                    runtime.capturePresentedGL(frame, resolve: renderer.resolver)
                    semantics?.reportWork(since: updateStart)
                    runtime.recordPresentedDamage(activity.presentedDamage(renderer.presentedDamageRects()))
                    trimAfterSwap = runtime.companions.coldTrim
                    let haptics = runtime.takeHaptics()
                    if let semantics { semantics.playHaptics(haptics) }
                    else { AndroidHaptics.flushDrawn(haptics) }
                    androidOpenLinks(runtime, activity: rune_android_surface_context_shim(surface))
                    semantics?.setSelectionExposure(attached: true)
                    semantics?.refresh()
                    if semantics == nil {
                        runtime.refuseUserPresence()
                        AndroidDocumentHost().launch(from: runtime, peer: nil)
                    }
                    if semantics?.isAttached != true {
                        let wantsKeyboard = AndroidEditor.activeConfig(for: runtime) != nil
                        if wantsKeyboard != nativeKeyboardVisible {
                            rune_android_surface_keyboard(surface, wantsKeyboard ? 1 : 0)
                            nativeKeyboardVisible = wantsKeyboard
                        }
                    }
                }
                let delay = disposition.nativeDelaySeconds
                return semantics?.delayWithSelection(delay) ?? delay
            } catch {
                AndroidLogcat.write(priority: .error, text: String(describing: error))
                rune_android_surface_request_close(surface)
                return -.infinity
            }
        }
    }
}

private func surfaceSession(_ state: UnsafeMutableRawPointer?) -> AndroidSurfaceSession {
    Unmanaged<AndroidSurfaceSession>.fromOpaque(state!).takeUnretainedValue()
}

/// Hosts a Rune app in android.app.NativeActivity or an embeddable dev.rune.RuneSurfaceView.
extension AndroidApp {
    @MainActor private static var attachingActivity: UnsafeMutableRawPointer?
    @MainActor private static let parked = AndroidRetainedHosts<AndroidSession>()
    @MainActor private static var installedSurfaceFactoryResolver = false

    @MainActor
    private static func ensureSurfaceFactoryResolver() {
        guard !installedSurfaceFactoryResolver else { return }
        installedSurfaceFactoryResolver = true
        rune_android_surface_set_factory_resolver { surface, rawName in
            guard let surface, let rawName else { return 0 }
            let name = String(cString: rawName)
            return MainActor.assumeIsolated {
                do {
                    installAndroidContext(rune_android_surface_context_shim(surface))
                    return try AndroidSurfaceFactoryRegistry.shared.instantiate(named: name, surface: surface) ? 1 : 0
                } catch {
                    rune_android_log("RuneSurfaceView factory '\(name)' failed: \(error)")
                    return 0
                }
            }
        }
    }

    /// Registers a named `AppSpec` factory for `RuneSurfaceView(context, factoryName)`.
    @MainActor
    public static func registerView<State>(
        named name: String,
        config: AndroidSurfaceConfig = AndroidSurfaceConfig(),
        make: @escaping @MainActor () -> AppSpec<State>
    ) {
        ensureSurfaceFactoryResolver()
        AndroidSurfaceFactoryRegistry.shared.register(named: name) { surface in
            _ = try attachView(to: surface, spec: make(), config: config)
        }
    }

    /// Registers a named `App` factory for `RuneSurfaceView(context, factoryName)`.
    @MainActor
    public static func registerView<State>(
        named name: String,
        config: AndroidSurfaceConfig = AndroidSurfaceConfig(),
        makeApp: @escaping @MainActor () -> App<State>
    ) {
        ensureSurfaceFactoryResolver()
        AndroidSurfaceFactoryRegistry.shared.register(named: name) { surface in
            _ = try attachView(to: surface, app: makeApp(), config: config)
        }
    }

    /// Unregisters a previously registered `RuneSurfaceView` factory name.
    @MainActor
    public static func unregisterView(named name: String) {
        AndroidSurfaceFactoryRegistry.shared.unregister(named: name)
    }

    /// Attaches an embeddable Rune `AppSpec` to a `RuneSurfaceView` native host handle
    /// (and optional `ANativeWindow` pointer).
    @MainActor
    @discardableResult
    public static func attachView<State>(
        to surfaceHost: UnsafeMutableRawPointer,
        surface: UnsafeMutableRawPointer? = nil,
        spec: AppSpec<State>,
        config: AndroidSurfaceConfig = AndroidSurfaceConfig()
    ) throws -> AndroidSurfaceHost<State> {
        installAndroidContext(rune_android_surface_context_shim(surfaceHost))
        var app = App(
            title: spec.title,
            size: spec.size,
            minSize: spec.minSize,
            dark: spec.dark,
            state: spec.makeState(),
            view: spec.view
        )
        app.sceneRegistry = spec.sceneRegistry
        app.inspectSocketEndpoint = spec.inspectSocketEndpoint
        app.windowOptionsValue.inspectDenyInput = spec.inspectInputDenied
        app.fontData = spec.fonts
        app.fontFamilies = spec.families
        app.familyFeatureDefaults = spec.familyFeatureDefaults
        app.setupHook = spec.setup
        app.setupStateHook = spec.setupState
        app.pollHook = spec.poll
        app.onClockChangeHook = spec.onClockChange
        app.turnHooks = spec.turnHooks
        app.onKeyHook = spec.onKey
        app.srgbBlendEnabled = spec.srgbBlend
        app.maxNativeMaterialsValue = spec.maxNativeMaterials
        return try attachView(to: surfaceHost, surface: surface, app: app, config: config) {
            $0.onAppFileDrop = spec.onFileDrop
            $0.onFileDrop = spec.onFileDropPhase
        }
    }

    /// Attaches an embeddable Rune `App` to a `RuneSurfaceView` native host handle
    /// (and optional `ANativeWindow` pointer).
    @MainActor
    @discardableResult
    public static func attachView<State>(
        to surfaceHost: UnsafeMutableRawPointer,
        surface: UnsafeMutableRawPointer? = nil,
        app: App<State>,
        config: AndroidSurfaceConfig = AndroidSurfaceConfig()
    ) throws -> AndroidSurfaceHost<State> {
        try attachView(to: surfaceHost, surface: surface, app: app, config: config) { _ in }
    }

    /// Creates a native host from custom JNI objects (`JNIEnv*`, `RuneSurfaceView`, `Context`,
    /// `AssetManager`, optional `android.view.Surface`) and attaches `spec`.
    @MainActor
    @discardableResult
    public static func attachView<State>(
        to jniEnv: UnsafeMutableRawPointer,
        view: UnsafeMutableRawPointer,
        context: UnsafeMutableRawPointer,
        assetManager: UnsafeMutableRawPointer,
        surface: UnsafeMutableRawPointer? = nil,
        spec: AppSpec<State>,
        config: AndroidSurfaceConfig = AndroidSurfaceConfig()
    ) throws -> AndroidSurfaceHost<State> {
        guard let hostHandle = rune_android_surface_create_from_jni(
            jniEnv, view, context, assetManager, surface
        ) else {
            throw AndroidHostError.surfaceAttachFailed
        }
        do {
            return try attachView(to: hostHandle, surface: nil, spec: spec, config: config)
        } catch {
            rune_android_surface_destroy(hostHandle)
            throw error
        }
    }

    /// Creates a native host from custom JNI objects (`JNIEnv*`, `RuneSurfaceView`, `Context`,
    /// `AssetManager`, optional `android.view.Surface`) and attaches `app`.
    @MainActor
    @discardableResult
    public static func attachView<State>(
        to jniEnv: UnsafeMutableRawPointer,
        view: UnsafeMutableRawPointer,
        context: UnsafeMutableRawPointer,
        assetManager: UnsafeMutableRawPointer,
        surface: UnsafeMutableRawPointer? = nil,
        app: App<State>,
        config: AndroidSurfaceConfig = AndroidSurfaceConfig()
    ) throws -> AndroidSurfaceHost<State> {
        guard let hostHandle = rune_android_surface_create_from_jni(
            jniEnv, view, context, assetManager, surface
        ) else {
            throw AndroidHostError.surfaceAttachFailed
        }
        do {
            return try attachView(to: hostHandle, surface: nil, app: app, config: config)
        } catch {
            rune_android_surface_destroy(hostHandle)
            throw error
        }
    }

    @MainActor
    private static func attachView<State>(
        to surfaceHost: UnsafeMutableRawPointer,
        surface nativeWindow: UnsafeMutableRawPointer?,
        app: App<State>,
        config: AndroidSurfaceConfig,
        configure: (Runtime<State>) -> Void
    ) throws -> AndroidSurfaceHost<State> {
        if let contextShim = rune_android_surface_context_shim(surfaceHost) {
            installAndroidContext(contextShim)
            rune_image_android_attach(contextShim)
            installAndroidMedia(contextShim)
            rune_android_text_attach(contextShim)
        }
        let restored = androidTakeSavedState(rune_android_surface_semantics_shim(surfaceHost))
        let app = SavedStateScope.withBytes(restored) { app.restoringAndroidRoot() }
        let host = AndroidSurfaceHost(app: app, config: config, configure: configure)
        let bridge = AndroidSurfaceSession(surface: surfaceHost, host: host, app: app)
        let retained = Unmanaged.passRetained(bridge)

        var callbacks = RuneAndroidSurfaceCallbacks()
        callbacks.frame = { ptr, w, h, scale, dark in
            let bridge = surfaceSession(ptr)
            return MainActor.assumeIsolated { bridge.drawFrame(w, h, scale, dark != 0) }
        }
        callbacks.presented = { _ in GpuEvents.presented() }
        callbacks.text_idle = { ptr, run in
            let bridge = surfaceSession(ptr)
            return MainActor.assumeIsolated { bridge.textIdle(run != 0) ? 1 : 0 }
        }
        callbacks.poll_gpu = { ptr, run in
            let bridge = surfaceSession(ptr)
            return MainActor.assumeIsolated { bridge.pollGPU(run != 0) ? 1 : 0 }
        }
        callbacks.release_gpu = { ptr, current in
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.releaseGPU(current != 0) }
        }
        callbacks.focus = { ptr, active in
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.focus(active != 0) }
        }
        callbacks.visible = { ptr, active in
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.visible(active != 0) }
        }
        callbacks.surface_changed = { ptr, w, h in
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.surfaceChanged(w, h) }
        }
        callbacks.surface_destroyed = { ptr in
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.surfaceDestroyed() }
        }
        callbacks.config_changed = { ptr, dpi, density, dark in
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.configChanged(dpi, density, dark != 0) }
        }
        callbacks.safe_area = { ptr, top, right, bottom, left in
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.safeArea(top, right, bottom, left) }
        }
        callbacks.suspend_input = { ptr in
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.suspendInput() }
        }
        callbacks.destroy = { ptr in
            let bridge = Unmanaged<AndroidSurfaceSession>.fromOpaque(ptr!).takeRetainedValue()
            MainActor.assumeIsolated { bridge.shutdown() }
        }
        callbacks.motion = { ptr, m in
            guard let event = AndroidMotionEvent(m) else { return }
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.motion(event) }
        }
        callbacks.key = { ptr, action, code, meta, repeatCount, character in
            guard let keyAction = AndroidKeyEvent.Action(rawValue: action) else { return 0 }
            let bridge = surfaceSession(ptr)
            let event = AndroidKeyEvent(
                action: keyAction,
                keyCode: code,
                metaState: meta,
                repeatCount: repeatCount,
                unicodeChar: character,
                unmodifiedChar: rune_android_key_base()
            )
            return MainActor.assumeIsolated { bridge.key(event) ? 1 : 0 }
        }

        rune_android_surface_prewarmer(surfaceHost) { ptr, display, config in
            let bridge = surfaceSession(ptr)
            let address = MainActor.assumeIsolated { UInt(bitPattern: bridge.takePreparedContext(display, config)) }
            return UnsafeMutableRawPointer(bitPattern: address)
        }
        let fd = rune_android_surface_attach_with_swap(surfaceHost, nativeWindow, retained.toOpaque(), callbacks) { ptr in
            let bridge = surfaceSession(ptr)
            MainActor.assumeIsolated { bridge.frameSwapped() }
        }
        guard fd >= 0 else {
            host.dispose(contextCurrent: false)
            retained.release()
            throw AndroidHostError.surfaceAttachFailed
        }
        let wake = AndroidWake(fd)
        host.onRequestFrame = { rune_android_wake(wake.fd) }
        if config.transparentBackground || app.windowOptionsValue.transparent {
            rune_android_surface_request_translucent(surfaceHost)
        }
        return host
    }

    /// Call once from the app library's ANativeActivity_onCreate entry point on the main thread.
    /// An inline spec or app factory runs after the host directories and languages are available.
    @MainActor
    public static func attach<State>(to activity: UnsafeMutableRawPointer, spec: @autoclosure () -> AppSpec<State>) {
        attach(to: activity) { try RuneApp.run(spec(), arguments: []) }
    }

    @MainActor
    public static func attach<State>(to activity: UnsafeMutableRawPointer, app makeApp: @autoclosure () -> App<State>) {
        attach(to: activity) {
            let app = makeApp()
            try RuneApp.run(app, arguments: app.runOptions.arguments ?? [])
        }
    }

    @MainActor
    private static func attach(to activity: UnsafeMutableRawPointer, launch: () throws -> Void) {
        AndroidLogcat.install()
        installAndroidContext(activity)
        rune_android_prepare_services(activity)
        rune_image_android_attach(activity)
        installAndroidMedia(activity)
        attachingActivity = activity
        defer { attachingActivity = nil }
        do {
            let token = rune_android_activity_token(activity, 1)
            if let host = parked.take(token) {
                rune_android_unwatch_parked(token)
                rune_android_text_attach(activity)
                rune_android_clipboard_prepare(activity)
                host.frames.reattachActivity(activity)
                try bind(activity: activity, host: host)
                rune_android_activity_claimed(activity, token)
                host.waker.wake()
            } else {
                try SavedStateScope.withBytes(androidTakeSavedState(activity)) { try launch() }
            }
        }
        catch { AndroidLogcat.write(priority: .error, text: String(describing: error)); rune_android_finish(activity) }
    }

    @MainActor
    public static func run<State>(_ spec: AppSpec<State>, parsed: ToolingArgs) throws {
        var app = App(title: spec.title, size: spec.size, minSize: spec.minSize, dark: spec.dark,
                      state: spec.makeState(), view: spec.view)
        app.sceneRegistry = spec.sceneRegistry
        app.inspectSocketEndpoint = spec.inspectSocketEndpoint
        app.windowOptionsValue.inspectDenyInput = spec.inspectInputDenied
        app.fontData = spec.fonts
        app.fontFamilies = spec.families
        app.familyFeatureDefaults = spec.familyFeatureDefaults
        app.setupHook = spec.setup
        app.setupStateHook = spec.setupState
        app.pollHook = spec.poll
        app.onClockChangeHook = spec.onClockChange
        app.turnHooks = spec.turnHooks
        app.onKeyHook = spec.onKey
        app.srgbBlendEnabled = spec.srgbBlend
        app.maxNativeMaterialsValue = spec.maxNativeMaterials
        try run(app, parsed: parsed) {
            $0.onAppFileDrop = spec.onFileDrop
            $0.onFileDrop = spec.onFileDropPhase
        }
    }

    @MainActor
    public static func run<State>(_ app: App<State>, parsed: ToolingArgs) throws {
        try run(app, parsed: parsed) { _ in }
    }

    @MainActor
    private static func run<State>(_ app: App<State>, parsed: ToolingArgs,
                                   configure: (Runtime<State>) -> Void) throws {
        guard let activity = attachingActivity else { throw AndroidHostError.missingActivity }
        rune_android_text_attach(activity)
        let host = AndroidSession(activity: activity, app: app.restoringAndroidRoot(), parsed: parsed, configure: configure)
        try bind(activity: activity, host: host)
    }

    @MainActor
    private static func retire(_ host: AndroidSession) {
        host.waker.setCallback {}
        let token = rune_android_activity_token(host.activity, 0)
        guard parked.park(host, token: token) else {
            host.shutdown()
            return
        }
        host.frames.detachForConfigChange()
        if rune_android_watch_parked(token, { expired in
            MainActor.assumeIsolated { AndroidApp.parked.take(expired)?.shutdown() }
        }) == 0 {
            parked.take(token)?.shutdown()
        }
    }

    @MainActor
    private static func bind(activity: UnsafeMutableRawPointer, host: AndroidSession) throws {
        let retained = Unmanaged.passRetained(host)
        var callbacks = RuneAndroidCallbacks()
        callbacks.languages_changed = { ptr in
            let host = session(ptr)
            MainActor.assumeIsolated { host.refreshLanguages(host.activity) }
        }
        callbacks.frame = { ptr, w, h, scale, dark in
            let host = session(ptr)
            return MainActor.assumeIsolated { host.draw(width: w, height: h, scale: scale, dark: dark != 0) }
        }
        callbacks.presented = { _ in
            GpuEvents.presented()
            ReadySignal.ready()
        }
        callbacks.text_idle = { ptr, run in
            let host = session(ptr)
            return MainActor.assumeIsolated { host.frames.textIdle(run != 0) ? 1 : 0 }
        }
        callbacks.release_gpu = { ptr, current in
            let host = session(ptr)
            MainActor.assumeIsolated { host.frames.releaseGPU(current != 0) }
        }
        callbacks.poll_gpu = { ptr, run in
            let host = session(ptr)
            return MainActor.assumeIsolated { host.frames.pollGPU(run != 0) ? 1 : 0 }
        }
        callbacks.suspend_input = { ptr in
            let host = session(ptr)
            MainActor.assumeIsolated { host.frames.suspendInput() }
        }
        callbacks.focus = { ptr, active in
            let host = session(ptr)
            MainActor.assumeIsolated { host.frames.focus(active != 0) }
        }
        callbacks.visible = { ptr, active in
            let host = session(ptr)
            MainActor.assumeIsolated { host.frames.visible(active != 0) }
        }
        callbacks.destroy = { ptr in
            let host = Unmanaged<AndroidSession>.fromOpaque(ptr!).takeRetainedValue()
            MainActor.assumeIsolated { AndroidApp.retire(host) }
        }
        callbacks.motion = { ptr, m in
            guard let event = AndroidMotionEvent(m) else { return }
            let host = session(ptr)
            MainActor.assumeIsolated { host.frames.motion(event) }
        }
        callbacks.key = { ptr, action, code, meta, repeatCount, character in
            let host = session(ptr)
            return MainActor.assumeIsolated { host.frames.key(action, code, meta, repeatCount, character) ? 1 : 0 }
        }
        let fd = rune_android_attach_with_swap(activity, retained.toOpaque(), callbacks) { ptr in
            let host = session(ptr)
            MainActor.assumeIsolated { host.frames.frameSwapped() }
        }
        guard fd >= 0 else {
            host.shutdown()
            retained.release()
            throw AndroidHostError.attachFailed
        }
        rune_android_activity_prewarmer(activity) { ptr, display, config in
            let bridge = session(ptr)
            let address = MainActor.assumeIsolated { UInt(bitPattern: bridge.frames.takePreparedContext(display, config)) }
            return UnsafeMutableRawPointer(bitPattern: address)
        }
        let wake = AndroidWake(fd)
        host.waker.setCallback { rune_android_wake(wake.fd) }
    }

    /// Copies a CPU-rendered frame to a separate, CPU-owned Android native window.
    public static func present(frame: Frame, to windowPtr: UnsafeMutableRawPointer) {
        guard let width = Int32(exactly: frame.width), let height = Int32(exactly: frame.height),
              width > 0, height > 0, frame.rgba.count / 4 / frame.width >= frame.height else { return }
        frame.rgba.withUnsafeBufferPointer {
            rune_android_present_rgba(windowPtr, $0.baseAddress, width, height)
        }
    }
}
#endif
