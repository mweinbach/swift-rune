import Foundation

// MARK: - Android Host Lifecycle State Machine (platform/android/machine.rs)

/// Current `ANativeWindow` attachment state for an Android `RuneView` host.
public enum AndroidMachineSurface: Equatable, Sendable {
    /// No `ANativeWindow` is attached (before `surfaceCreated` or after `surfaceDestroyed`).
    case detached
    /// An `ANativeWindow` is attached with physical pixel dimensions and display density.
    case attached(widthPx: UInt32, heightPx: UInt32, scale: Float, frameScheduled: Bool)
}

/// Complete host lifecycle state for one `RuneView` instance (`platform::android::machine::State`).
public struct AndroidMachineState: Equatable, Sendable {
    public var surface: AndroidMachineSurface
    // Keep the existing attached(...) case source-compatible for host switches.
    public internal(set) var presented = false
    public internal(set) var firstFrameMisses: UInt8 = 0
    public var needsFirstFrame: Bool { isAttached && !presented }
    public var started: Bool
    public var resumed: Bool
    /// The initial Swift-only API delivered resume and pause directly.
    /// A coordinator or explicit start/stop pair also requests host effects.
    public var publishesLifecycle: Bool
    public var pendingWake: Bool
    public var dark: Bool
    public var displayFeatures: [DisplayFeature]
    public var touchControls: Bool
    public var accent: SystemAccent?
    public var reducedTransparency: Bool
    public var reducedMotion: Bool
    public var increasedContrast: Bool
    public var textScale: Float
    /// Hardware system bars and display cutout insets `[top, right, bottom, left]` in logical dp.
    /// Never includes transient software keyboard height.
    public var safeArea: SIMD4<Float>
    /// Software keyboard bottom overlap in logical dp, kept separate from `safeArea`.
    public var imeInsetAnimation = AndroidImeInsetAnimation()
    public var keyboardInset: Float
    /// System long-press delay in seconds from `ViewConfiguration.getLongPressTimeout()`,
    /// when positive (`nil` keeps Rune's 0.5 s default).
    public var longPressSeconds: Double?
    /// Currently active `EditorInfo` configuration advertised by `RuneView` (`nil` when disabled).
    public var imeEditor: AndroidEditorConfig?
    public var mouseButtons: Int32 = 0
    public var backGestureActive = false
    public var networkStatus: NetworkStatus?
    public var hourCycle: HourCycle?
    public var detached = false
    public var retainToken: UInt64 = 0
    public var inactiveHost: Bool { destroyed || detached }
    public var destroyed: Bool

    public init(
        surface: AndroidMachineSurface = .detached,
        started: Bool = false,
        resumed: Bool = false,
        publishesLifecycle: Bool = false,
        pendingWake: Bool = false,
        dark: Bool = true,
        displayFeatures: [DisplayFeature] = [],
        touchControls: Bool = true,
        accent: SystemAccent? = nil,
        reducedTransparency: Bool = false,
        reducedMotion: Bool = false,
        increasedContrast: Bool = false,
        textScale: Float = AndroidMachine.defaultTextScale,
        safeArea: SIMD4<Float> = .zero,
        keyboardInset: Float = 0,
        longPressSeconds: Double? = nil,
        imeEditor: AndroidEditorConfig? = nil,
        destroyed: Bool = false
    ) {
        self.surface = surface
        self.started = started || resumed
        self.resumed = resumed
        self.publishesLifecycle = publishesLifecycle || started
        self.pendingWake = pendingWake
        self.dark = dark
        self.displayFeatures = displayFeatures.map { $0.sanitized() }
        self.touchControls = touchControls
        self.accent = accent
        self.reducedTransparency = reducedTransparency
        self.reducedMotion = reducedMotion
        self.increasedContrast = increasedContrast
        self.textScale = AndroidMachine.sanitizeTextScale(textScale)
        self.safeArea = safeArea
        self.keyboardInset = keyboardInset
        self.longPressSeconds = longPressSeconds
        self.imeEditor = imeEditor
        self.destroyed = destroyed
    }

    public var isAttached: Bool {
        if case .attached = surface { return true }
        return false
    }

    public var canDraw: Bool {
        guard !inactiveHost, resumed else { return false }
        if case .attached(let widthPx, let heightPx, _, _) = surface {
            return widthPx > 0 && heightPx > 0
        }
        return false
    }
}

/// Input events delivered by `dev.rune.RuneView`, `dev.rune.RuneActivity`, Choreographer, and
/// background wake handles (`platform::android::machine::Event`).
public enum AndroidMachineEvent: Equatable, Sendable {
    case started
    case resumed
    case paused
    case stopped
    case surfaceCreated(widthPx: UInt32, heightPx: UInt32, scale: Float, dark: Bool)
    case surfaceChanged(widthPx: UInt32, heightPx: UInt32, scale: Float)
    case surfaceDestroyed
    /// Choreographer vsync callback fired.
    case frame
    /// Outcome of `AndroidMachineEffect.drawFrame`, including post-frame editor config and re-tap.
    case frameDone(
        drew: Bool = true,
        animating: Bool,
        wakeAfterSeconds: Double? = nil,
        editor: AndroidEditorConfig? = nil,
        imeRestart: Bool = false,
        fieldTap: Bool = false
    )
    /// Background thread or timer woke the runtime.
    case wake
    /// `WindowInsets` changed: system bars + cutout in pixels (`[top, right, bottom, left]`),
    /// and IME bottom overlap in pixels. Does not resize the layout viewport (`adjustNothing`).
    case insetsChanged(safeAreaPx: SIMD4<Int32>, keyboardPx: Int32, scale: Float)
    case imeAnimation(AndroidImeAnimationEvent)
    case darkModeChanged(Bool)
    case displayFeaturesChanged([DisplayFeature])
    case accentChanged(SystemAccent)
    case reducedTransparencyChanged(Bool)
    case reducedMotionChanged(Bool)
    case increasedContrastChanged(Bool)
    case textScaleChanged(Float)
    case touchControlsChanged(Bool)
    /// System Back button or gesture pressed.
    case backGesture(AndroidRawBackGesture)
    case scroll(RawAndroidScroll)
    case mouseButton(RawAndroidMouseButton)
    case networkStatusChanged(NetworkStatus)
    case hourCycleChanged(HourCycle)
    case clockChanged(ClockChangeKind)
    case trimMemory(Int32)
    case backPressed
    /// Outcome of `AndroidMachineEffect.dispatchBack`: whether Rune consumed `Key.escape`.
    case backDone(consumed: Bool)
    /// System touch long-press timeout in milliseconds (`ViewConfiguration.getLongPressTimeout`).
    case longPressTimeoutChanged(Int32)
    /// One Android `MotionEvent` touch sample (including batched historical samples).
    case touch(action: Int32, flags: Int32, pointerId: Int32, xPx: Float, yPx: Float, timeMs: Int64,
               telemetry: AndroidTouchTelemetry = .init())
    /// Park the state while Android replaces the Activity.
    case detachForConfigChange
    case reattachActivity
    case destroyParked(UInt64)
    /// Activity destroyed.
    case destroy
}

/// Side effects the JNI host performs in response to `AndroidMachine.step(_:event:)`.
public enum AndroidMachineEffect: Equatable, Sendable {
    case attachSurface(viewport: Vec2, scale: Float)
    case resizeSurface(viewport: Vec2, scale: Float)
    case detachSurface
    case setSafeArea(SIMD4<Float>)
    case setKeyboardInset(Float)
    case setDark(Bool)
    case setDisplayFeatures([DisplayFeature])
    case setAccent(SystemAccent)
    case setReducedTransparency(Bool)
    case setReducedMotion(Bool)
    case setIncreasedContrast(Bool)
    case setTextScale(Float)
    case setVisible(Bool)
    case setActive(Bool)
    case setTouchControls(Bool)
    /// Update `Runtime` touch long-press delay (`nil` restores Rune's 0.5 s default).
    case setTouchLongPress(Double?)
    /// Deliver one touch sample in logical dp and seconds to `Runtime`.
    case touch(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSeconds: Double,
               kind: PointerKind = .touch, metrics: PointerMetrics? = nil)
    case pointerHover(id: UInt64, x: Float, y: Float, kind: PointerKind, metrics: PointerMetrics?)
    case pointerLeave
    case pointerMove(id: UInt64, x: Float, y: Float)
    case pointerButton(id: UInt64, x: Float, y: Float, button: PointerButton, pressed: Bool)
    case pointerCancel
    case wheel(AndroidWheel)
    /// Queue `Key.escape`, run one synchronous zero-dt frame to route it, and feed
    /// `.backDone(consumed:)` with whether Rune consumed the key.
    case dispatchBack
    case dispatchBackGesture(BackGestureEvent)
    case setNetworkStatus(NetworkStatus)
    case setHourCycle(HourCycle)
    case clockChanged(ClockChangeKind)
    case trimMemory(AndroidTrimMemoryAction)
    /// Synchronize `RuneView`'s `InputConnection`, `EditorInfo`, and soft keyboard visibility.
    case setIme(editor: AndroidEditorConfig?, restart: Bool)
    /// Commit any open composition when pausing while an editor is active.
    case finishComposition
    case scheduleFrame
    case cancelFrame
    case scheduleWakeAfter(Double)
    case drawFrame
    case detachHost
    case shutdown
}

/// Pure lifecycle, surface, inset, dark-mode, back-navigation, and Choreographer frame-scheduling
/// state machine for the Android native host (`platform/android/machine.rs`).
public enum AndroidMachine {
    // Delay an unsuccessful first paint even if the runtime remains dirty.
    // The finite schedule prevents a broken swapchain from spinning at vsync.
    static let firstFrameRetryDelays: [Double] = [0.05, 0.1, 0.2, 0.4, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5]

    static func nextFirstFrameRetry(_ misses: inout UInt8) -> Double? {
        guard Int(misses) < firstFrameRetryDelays.count else { return nil }
        let delay = firstFrameRetryDelays[Int(misses)]
        misses += 1
        return delay
    }

    public static let defaultTextScale = SystemTextScale.defaultScale
    public static let displayFeatureStride = 6

    public static func sanitizeTextScale(_ scale: Float) -> Float {
        SystemTextScale.sanitize(scale) ?? defaultTextScale
    }

    /// Decode complete Window Extensions tuples only. A zero-width or
    /// zero-height crease is valid while a point, reversed edges or
    /// unknown type or posture is not.
    public static func decodeDisplayFeatures(_ packed: [Int32], scale: Float) -> [DisplayFeature] {
        let scale = sanitizeScale(scale)
        var result: [DisplayFeature] = []
        for i in stride(from: 0, to: packed.count - displayFeatureStride + 1, by: displayFeatureStride) {
            let kind: DisplayFeatureKind
            switch packed[i + 4] {
            case 1: kind = .fold
            case 2: kind = .hinge
            default: continue
            }
            let state: DisplayFeatureState
            switch packed[i + 5] {
            case 1: state = .flat
            case 2: state = .halfOpened
            default: continue
            }
            guard packed[i + 2] >= packed[i], packed[i + 3] >= packed[i + 1] else { continue }
            let left = pxToDp(packed[i], scale: scale), top = pxToDp(packed[i + 1], scale: scale)
            let right = pxToDp(packed[i + 2], scale: scale), bottom = pxToDp(packed[i + 3], scale: scale)
            guard right > left || bottom > top else { continue }
            result.append(.fromEdges(left: left, top: top, right: right, bottom: bottom, kind: kind, state: state))
        }
        return result
    }

    @inline(__always)
    static func sanitizeScale(_ scale: Float) -> Float {
        (scale.isFinite && scale > 0) ? scale : 1.0
    }

    @inline(__always)
    private static func pxToViewport(widthPx: UInt32, heightPx: UInt32, scale: Float) -> Vec2 {
        Vec2(Float(widthPx) / scale, Float(heightPx) / scale)
    }

    @inline(__always)
    static func pxToDp(_ px: Int32, scale: Float) -> Float {
        Float(max(0, px)) / scale
    }

    /// Schedules a Choreographer frame when drawing is possible and no frame is already scheduled;
    /// otherwise remembers `pendingWake` so drawing starts once resumed with a live surface.
    private static func requestFrame(
        _ state: inout AndroidMachineState,
        effects: inout Effects<AndroidMachineEffect>
    ) {
        if state.canDraw {
            if case .attached(let w, let h, let s, let frameScheduled) = state.surface,
               !frameScheduled {
                state.surface = .attached(widthPx: w, heightPx: h, scale: s, frameScheduled: true)
                state.pendingWake = false
                effects.push(.scheduleFrame)
            }
        } else if !state.destroyed {
            state.pendingWake = true
        }
    }

    private static func detachSurface(_ state: inout AndroidMachineState,
                                      _ effects: inout Effects<AndroidMachineEffect>) {
        guard case .attached(_, _, _, let scheduled) = state.surface else { return }
        if scheduled { effects.push(.cancelFrame) }
        state.surface = .detached
        state.presented = false
        state.firstFrameMisses = 0
        effects.push(.detachSurface)
    }

    private static func clearMouse(_ state: inout AndroidMachineState,
                                   _ effects: inout Effects<AndroidMachineEffect>) {
        guard state.mouseButtons != 0 else { return }
        state.mouseButtons = 0
        effects.push(.pointerCancel)
    }

    /// Advances the Android host state machine by one event, returning the ordered effects
    /// the native bridge should execute (`machine::step`).
    public static func step(
        _ state: inout AndroidMachineState,
        event: AndroidMachineEvent
    ) -> Effects<AndroidMachineEffect> {
        var effects = Effects<AndroidMachineEffect>.none
        if state.destroyed {
            return effects
        }

        if state.detached {
            switch event {
            case .reattachActivity:
                state.detached = false
                state.retainToken = 0
                state.pendingWake = true
            case .wake:
                state.pendingWake = true
            case .destroyParked(let id) where id == 0 || id != state.retainToken:
                break
            case .destroy, .destroyParked:
                state.detached = false
                state.retainToken = 0
                state.destroyed = true
                state.started = false
                state.resumed = false
                state.backGestureActive = false
                effects.push(.shutdown)
            default: break
            }
            return effects
        }

        switch event {
        case .surfaceCreated(let widthPx, let heightPx, let rawScale, let dark):
            if case .attached = state.surface {
                clearMouse(&state, &effects)
                detachSurface(&state, &effects)
            }
            let scale = sanitizeScale(rawScale)
            let viewport = pxToViewport(widthPx: widthPx, heightPx: heightPx, scale: scale)
            state.dark = dark
            state.presented = false
            state.firstFrameMisses = 0
            state.surface = .attached(widthPx: widthPx, heightPx: heightPx, scale: scale, frameScheduled: false)
            effects.push(.attachSurface(viewport: viewport, scale: scale))
            effects.push(.setDark(state.dark))
            effects.push(.setSafeArea(state.safeArea))
            effects.push(.setKeyboardInset(state.keyboardInset))
            if !state.displayFeatures.isEmpty { effects.push(.setDisplayFeatures(state.displayFeatures)) }
            if !state.touchControls { effects.push(.setTouchControls(false)) }
            if state.longPressSeconds != nil {
                effects.push(.setTouchLongPress(state.longPressSeconds))
            }
            if let network = state.networkStatus { effects.push(.setNetworkStatus(network)) }
            if let cycle = state.hourCycle { effects.push(.setHourCycle(cycle)) }
            if let accent = state.accent { effects.push(.setAccent(accent)) }
            if state.reducedTransparency { effects.push(.setReducedTransparency(true)) }
            if state.reducedMotion { effects.push(.setReducedMotion(true)) }
            if state.increasedContrast { effects.push(.setIncreasedContrast(true)) }
            if state.textScale != defaultTextScale { effects.push(.setTextScale(state.textScale)) }
            requestFrame(&state, effects: &effects)

        case .surfaceChanged(let widthPx, let heightPx, let rawScale):
            let nextScale = sanitizeScale(rawScale)
            var zeroSize = false
            var resized: (Vec2, Float)? = nil
            if case .attached(let w, let h, let scale, let frameScheduled) = state.surface {
                state.firstFrameMisses = 0
                if w != widthPx || h != heightPx || scale.bitPattern != nextScale.bitPattern {
                    state.presented = false
                }
                if widthPx == 0 || heightPx == 0 {
                    state.presented = false
                    if frameScheduled {
                        effects.push(.cancelFrame)
                    }
                    state.surface = .attached(widthPx: widthPx, heightPx: heightPx, scale: nextScale, frameScheduled: false)
                    zeroSize = true
                } else {
                    state.surface = .attached(widthPx: widthPx, heightPx: heightPx, scale: nextScale, frameScheduled: frameScheduled)
                    resized = (pxToViewport(widthPx: widthPx, heightPx: heightPx, scale: nextScale), nextScale)
                }
            }
            if zeroSize {
                state.pendingWake = true
            } else if let (viewport, scale) = resized {
                effects.push(.resizeSurface(viewport: viewport, scale: scale))
                requestFrame(&state, effects: &effects)
            }

        case .surfaceDestroyed:
            clearMouse(&state, &effects)
            detachSurface(&state, &effects)

        case .started:
            state.publishesLifecycle = true
            if !state.started {
                state.started = true
                effects.push(.setVisible(true))
            }

        case .resumed:
            let wasResumed = state.resumed
            if !state.started, state.publishesLifecycle { effects.push(.setVisible(true)) }
            if !wasResumed, state.publishesLifecycle { effects.push(.setActive(true)) }
            state.started = true
            state.resumed = true
            state.firstFrameMisses = 0
            if !wasResumed || state.pendingWake || state.needsFirstFrame {
                requestFrame(&state, effects: &effects)
            }

        case .paused, .stopped, .detachForConfigChange:
            clearMouse(&state, &effects)
            if state.backGestureActive {
                state.backGestureActive = false
                effects.push(.dispatchBackGesture(.cancelled))
            }
            let wasResumed = state.resumed
            if event != .paused { state.publishesLifecycle = true }
            state.resumed = false
            if case .attached(let w, let h, let s, let frameScheduled) = state.surface,
               frameScheduled {
                state.surface = .attached(widthPx: w, heightPx: h, scale: s, frameScheduled: false)
                state.pendingWake = true
                effects.push(.cancelFrame)
            }
            if state.imeEditor != nil {
                state.imeEditor = nil
                effects.push(.finishComposition)
                effects.push(.setIme(editor: nil, restart: true))
            }
            if wasResumed, state.publishesLifecycle { effects.push(.setActive(false)) }
            if event != .paused, state.started {
                state.started = false
                effects.push(.setVisible(false))
            }
            if event == .detachForConfigChange {
                state.imeInsetAnimation.reset()
                detachSurface(&state, &effects)
                state.detached = true
                state.retainToken = AndroidRetentionTokens.shared.next()
                state.pendingWake = true
                effects.push(.detachHost)
            }

        case .reattachActivity, .destroyParked: break

        case .frame:
            let canDraw = state.canDraw
            if case .attached(let w, let h, let s, _) = state.surface {
                state.surface = .attached(widthPx: w, heightPx: h, scale: s, frameScheduled: false)
            }
            if canDraw {
                effects.push(.drawFrame)
            } else if state.needsFirstFrame {
                state.pendingWake = true
            }

        case .frameDone(let drew, let animating, let wakeAfterSeconds, let editor, let imeRestart, let fieldTap):
            if drew && state.isAttached {
                state.presented = true
                state.firstFrameMisses = 0
            }
            guard state.canDraw else {
                if animating || (!drew && state.needsFirstFrame) { state.pendingWake = true }
                return effects
            }
            switch (state.imeEditor, editor) {
            case (.none, .some(let next)):
                state.imeEditor = next
                effects.push(.setIme(editor: next, restart: true))
            case (.some(let prev), .some(let next)) where prev != next || imeRestart:
                state.imeEditor = next
                effects.push(.setIme(editor: next, restart: true))
            case (.some, .some(let next)) where fieldTap:
                effects.push(.setIme(editor: next, restart: false))
            case (.some, .none):
                state.imeEditor = nil
                effects.push(.setIme(editor: nil, restart: true))
            default:
                break
            }
            if !drew && state.needsFirstFrame {
                state.pendingWake = false
                if let delay = nextFirstFrameRetry(&state.firstFrameMisses) {
                    effects.push(.scheduleWakeAfter(delay))
                }
            } else if animating || state.pendingWake {
                requestFrame(&state, effects: &effects)
            } else if let secs = wakeAfterSeconds, secs.isFinite {
                if secs <= 0 {
                    requestFrame(&state, effects: &effects)
                } else {
                    effects.push(.scheduleWakeAfter(secs))
                }
            }

        case .wake:
            requestFrame(&state, effects: &effects)

        case .imeAnimation(let event):
            if let inset = state.imeInsetAnimation.step(event), inset != state.keyboardInset {
                state.keyboardInset = inset
                effects.push(.setKeyboardInset(inset))
                requestFrame(&state, effects: &effects)
            }

        case .insetsChanged(let safeAreaPx, let keyboardPx, let rawScale):
            let scale = sanitizeScale(rawScale)
            let safe = SIMD4<Float>(
                pxToDp(safeAreaPx[0], scale: scale),
                pxToDp(safeAreaPx[1], scale: scale),
                pxToDp(safeAreaPx[2], scale: scale),
                pxToDp(safeAreaPx[3], scale: scale)
            )
            let kb = pxToDp(keyboardPx, scale: scale)
            var changed = false
            if safe != state.safeArea {
                state.safeArea = safe
                effects.push(.setSafeArea(safe))
                changed = true
            }
            if let kb = state.imeInsetAnimation.windowInsets(keyboard: kb), kb != state.keyboardInset {
                state.keyboardInset = kb
                effects.push(.setKeyboardInset(kb))
                changed = true
            }
            if changed {
                requestFrame(&state, effects: &effects)
            }

        case .darkModeChanged(let dark):
            if dark != state.dark {
                state.dark = dark
                effects.push(.setDark(dark))
                requestFrame(&state, effects: &effects)
            }

        case .displayFeaturesChanged(let raw):
            let features = raw.map { $0.sanitized() }
            if features != state.displayFeatures {
                state.displayFeatures = features
                effects.push(.setDisplayFeatures(features))
                requestFrame(&state, effects: &effects)
            }

        case .accentChanged(let accent):
            if accent != state.accent {
                state.accent = accent
                effects.push(.setAccent(accent))
                requestFrame(&state, effects: &effects)
            }

        case .reducedTransparencyChanged(let reduced):
            if reduced != state.reducedTransparency {
                state.reducedTransparency = reduced
                effects.push(.setReducedTransparency(reduced))
                requestFrame(&state, effects: &effects)
            }

        case .reducedMotionChanged(let reduced):
            if state.reducedMotion != reduced {
                state.reducedMotion = reduced
                effects.push(.setReducedMotion(reduced))
                requestFrame(&state, effects: &effects)
            }

        case .increasedContrastChanged(let increased):
            if state.increasedContrast != increased {
                state.increasedContrast = increased
                effects.push(.setIncreasedContrast(increased))
                requestFrame(&state, effects: &effects)
            }

        case .textScaleChanged(let raw):
            let scale = sanitizeTextScale(raw)
            if scale != state.textScale {
                state.textScale = scale
                effects.push(.setTextScale(scale))
                requestFrame(&state, effects: &effects)
            }

        case .touchControlsChanged(let touch):
            if touch != state.touchControls {
                state.touchControls = touch
                effects.push(.setTouchControls(touch))
                requestFrame(&state, effects: &effects)
            }

        case .clockChanged(let kind):
            effects.push(.clockChanged(kind))
        case .trimMemory(let level):
            if let action = AndroidTrimMemoryAction.classify(level) { effects.push(.trimMemory(action)) }

        case .hourCycleChanged(let cycle):
            if state.hourCycle != cycle {
                state.hourCycle = cycle
                effects.push(.setHourCycle(cycle))
                requestFrame(&state, effects: &effects)
            }

        case .networkStatusChanged(let status):
            let clean = status.sanitized()
            if state.networkStatus != clean {
                state.networkStatus = clean
                effects.push(.setNetworkStatus(clean))
                requestFrame(&state, effects: &effects)
            }
        case .backGesture(let raw):
            let scale: Float
            if case .attached(_, _, let density, _) = state.surface { scale = density } else { scale = 1 }
            if let event = translateRawBackGesture(raw, scale: scale) {
                state.backGestureActive = event != .cancelled && event != .committed
                effects.push(.dispatchBackGesture(event))
            }
        case .backPressed:
            state.backGestureActive = false
            effects.push(.dispatchBack)

        case .backDone(let consumed):
            if consumed {
                requestFrame(&state, effects: &effects)
            }

        case .longPressTimeoutChanged(let timeoutMs):
            let next = AndroidTouch.longPressMsToSeconds(timeoutMs)
            if next != state.longPressSeconds {
                state.longPressSeconds = next
                if state.isAttached {
                    effects.push(.setTouchLongPress(next))
                }
            }

        case .scroll(let raw):
            guard case .attached(_, _, let scale, _) = state.surface,
                  let wheel = AndroidWheel.decode(raw, scale: scale) else { return effects }
            effects.push(.wheel(wheel))
            requestFrame(&state, effects: &effects)

        case .mouseButton(let raw):
            guard case .attached(_, _, let scale, _) = state.surface,
                  let point = AndroidTouch.pxToDpPoint(xPx: raw.xPx, yPx: raw.yPx, scale: scale) else { return effects }
            let buttons = AndroidMouseButtons.update(&state.mouseButtons, pressed: raw.pressed,
                                                     value: raw.buttonBit, single: true)
            guard let button = buttons.first else { return effects }
            effects.push(.pointerButton(id: AndroidTouch.pointerIdToUInt64(raw.pointerId), x: point.x,
                                        y: point.y, button: button, pressed: raw.pressed))
            requestFrame(&state, effects: &effects)

        case .touch(let action, let flags, let pointerId, let xPx, let yPx, let timeMs, let telemetry):
            guard case .attached(_, _, let scale, _) = state.surface else { return effects }
            if action == AndroidTouch.actionHoverExit && telemetry.kind != .touch {
                effects.push(.pointerLeave)
                requestFrame(&state, effects: &effects)
                return effects
            }
            let phase = AndroidTouch.actionToPhase(action, flags: flags)
            if telemetry.kind == .mouse && phase == .cancelled {
                state.mouseButtons = 0
                effects.push(.pointerCancel)
                requestFrame(&state, effects: &effects)
                return effects
            }
            guard let point = AndroidTouch.pxToDpPoint(xPx: xPx, yPx: yPx, scale: scale) else { return effects }
            let id = AndroidTouch.pointerIdToUInt64(pointerId)
            let sample = telemetry.sample(id: id, scale: scale)
            switch action {
            case AndroidTouch.actionHoverMove, AndroidTouch.actionHoverEnter:
                guard sample.kind != .touch else { return effects }
                effects.push(.pointerHover(id: id, x: point.x, y: point.y, kind: sample.kind, metrics: sample.metrics))
            case AndroidTouch.actionHoverExit: return effects
            default:
                guard let phase else { return effects }
                if sample.kind == .mouse {
                    if phase == .moved {
                        effects.push(.pointerMove(id: id, x: point.x, y: point.y))
                    } else {
                        let buttons = AndroidMouseButtons.update(&state.mouseButtons, pressed: phase == .started,
                                                                 value: telemetry.buttonState, single: false)
                        guard !buttons.isEmpty else { return effects }
                        for button in buttons {
                            effects.push(.pointerButton(id: id, x: point.x, y: point.y,
                                                        button: button, pressed: phase == .started))
                        }
                    }
                    requestFrame(&state, effects: &effects)
                    return effects
                }
                effects.push(.touch(
                    id: id, phase: phase, x: point.x, y: point.y,
                    timeSeconds: AndroidTouch.eventTimeMsToSeconds(timeMs), kind: sample.kind, metrics: sample.metrics
                ))
            }
            requestFrame(&state, effects: &effects)

        case .destroy:
            clearMouse(&state, &effects)
            state.imeInsetAnimation.reset()
            if state.backGestureActive {
                state.backGestureActive = false
                effects.push(.dispatchBackGesture(.cancelled))
            }
            state.destroyed = true
            state.detached = false
            state.retainToken = 0
            state.started = false
            state.resumed = false
            if state.imeEditor != nil {
                state.imeEditor = nil
                effects.push(.setIme(editor: nil, restart: false))
            }
            detachSurface(&state, &effects)
            effects.push(.shutdown)
        }

        return effects
    }

    /// Routes an Android Back press through `runtime` as `Key.escape` on a synchronous zero-dt
    /// frame and returns whether Rune consumed the key (`machine::dispatch_back_escape`).
    ///
    /// Active modals, app `onKey` panels, focused text fields (blur or IME composition), and
    /// active drags consume Escape so the Activity stays; focused controls that ignore Escape
    /// (such as a tapped button or switch) return `false` so Android navigates back.
    public static func dispatchBackEscape<State>(
        to runtime: Runtime<State>,
        at time: Double? = nil
    ) -> Bool {
        let t = time ?? runtime.currentTime
        if runtime.viewCommitCount == 0 {
            _ = runtime.frame(at: t)
        }
        let consumed = runtime.keyDown(KeyEvent(key: .escape), isRepeat: false, at: t)
        _ = runtime.frame(at: t)
        return consumed
    }
}
