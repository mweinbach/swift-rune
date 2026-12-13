// Pure lifecycle, surface, `CADisplayLink` pacing, inset, appearance, accessibility, tint,
// memory-warning, scroll-to-top, and touch state machine for the iOS native host
// (`crates/rune/src/platform/ios/machine.rs`, upstream ca92ffe61 + e130c780c + 7587a9ef8).
//
// Every mode is explicit in `IOSHostState`, `IOSHostSurface`, and `IOSHostLinkState`;
// `IOSHostMachine.step` returns declarative `IOSHostEffect`s instead of touching UIKit,
// QuartzCore, or Metal. Compiled on every platform so background Metal safety, zero-CPU idle
// rest, timed wakes, rotation/resize, safe-area insets, appearance/tint/accessibility changes,
// memory warnings, status-bar scroll-to-top, and touch cancellation are verified without a Mac
// or simulator.
//
// Hardware keyboard mapping and key repeat (`keys.rs`, `Event::KeyDown/KeyChanged/KeyUp/
// KeyRepeatTimer`) live in `IOSKeys*.swift`. This machine only tracks whether hardware keys or
// modifiers are held (`.hardwareKeysHeld`) so detach, background and destroy emit `.keysLost`
// exactly like upstream's `cancel_hardware_keys`.

/// Attachment state of `RuneIOSView`'s `CAMetalLayer` surface (`Surface`).
public enum IOSHostSurface: Sendable, Equatable {
    /// No surface is attached (before the view has a window with non-zero bounds, or after
    /// detach / destroy).
    case detached
    /// A surface is attached with a positive logical viewport in points and a backing scale.
    case attached(viewport: SIMD2<Float>, scale: Float)

    public var isAttached: Bool {
        if case .attached = self { return true }
        return false
    }
}

/// Whether the `CADisplayLink` is currently running or paused at rest (`LinkState`).
public enum IOSHostLinkState: Sendable, Equatable {
    /// Paused (0% CPU at rest, or while backgrounded/detached).
    case stopped
    /// Unpaused and firing on display vsync.
    case running
}

/// Complete host lifecycle state for one `RuneIOSView` (`State`).
public struct IOSHostState: Sendable, Equatable {
    public var surface: IOSHostSurface = .detached
    public var windowAttached = false
    public var networkStatus: NetworkStatus?
    public var foreground = true
    public var active = true
    public var visible = false
    public var link: IOSHostLinkState = .stopped
    public var pendingWake = false
    public var wakeTimer: AttemptToken?
    private var nextAttempt: UInt64 = 1
    public var dark = true
    public var accent: SystemAccent = .default
    public var reducedMotion = false
    public var increasedContrast = false
    public var reducedTransparency = false
    public var boldText = false
    public var buttonShapes = false
    public var differentiateWithoutColor = false
    public var invertColors = false
    public var largeContentViewerEnabled = false
    public var hourCycle: HourCycle?
    public var displayFeatures: [DisplayFeature] = []
    public var textScale: Float = IOSLifecycle.defaultTextScale
    /// Hardware safe-area insets `[top, right, bottom, left]` in logical points.
    public var safeArea: SIMD4<Float> = .zero
    /// Software keyboard bottom overlap in logical points, separate from `safeArea`.
    public var keyboardInset: Float = 0
    public var keyboardInsetAnimating = false
    public var hovering = false
    public var touches = IOSTouchTracker()
    internal var activeSamples: [UInt64: PointerTelemetry] = [:]
    /// Whether any hardware key or modifier is held (reported by the key router).
    public var hardwareKeysHeld = false
    public var terminated = false
    public var destroyed = false

    public init() {}

    /// The view may acquire drawables: alive, foreground, in a window, with a surface.
    @inlinable
    public var canDraw: Bool {
        !destroyed && foreground && windowAttached && surface.isAttached
    }

    fileprivate mutating func allocAttempt() -> AttemptToken {
        let id = nextAttempt
        nextAttempt = nextAttempt &+ 1
        if nextAttempt == 0 { nextAttempt = 1 }
        return AttemptToken(id)
    }
}

/// Input events delivered by `RuneIOSView`, `CADisplayLink`, `NotificationCenter`, timers,
/// background wakers, and host hooks (`Event`).
public enum IOSHostEvent: Sendable, Equatable, IOSPumpEvent {
    /// `didMoveToWindow` saw a non-nil `UIWindow`.
    case windowAttached(viewport: SIMD2<Float>, scale: Float, dark: Bool, safeArea: SIMD4<Float>)
    /// `didMoveToWindow` saw `nil` (the view left its window hierarchy).
    case windowDetached
    /// `UIApplication.willResignActiveNotification`.
    case resignActive
    /// `UIApplication.didBecomeActiveNotification`.
    case becomeActive
    /// `UIApplication.willEnterForegroundNotification` (or explicit host resume).
    case foregrounded
    /// `UIApplication.didEnterBackgroundNotification` (or explicit host pause). Metal forbids
    /// acquiring drawables in the background.
    case backgrounded
    /// `UIApplication.didReceiveMemoryWarningNotification` (or `didReceiveMemoryWarning`).
    case memoryWarning
    /// `UIApplication.willTerminateNotification`.
    case willTerminate
    /// `layoutSubviews` reported bounds and scale in points.
    case layoutChanged(viewport: SIMD2<Float>, scale: Float)
    /// `safeAreaInsetsDidChange` reported insets already mapped to `[top, right, bottom, left]`.
    case safeAreaChanged(SIMD4<Float>)
    /// Keyboard observer reported bottom keyboard overlap in points.
    case keyboardInsetChanged(Float)
    case keyboardInsetAnimated(begin: Float, end: Float, duration: Float, curve: KeyboardCurve)
    /// Trait change reported a resolved light/dark style.
    case traitDarkChanged(Bool)
    /// `tintColorDidChange` / trait change resolved a light/dark UIKit tint colour.
    case tintChanged(SystemAccent)
    /// Reduce Motion status changed (or launch/foreground sync).
    case reduceMotionChanged(Bool)
    case increasedContrastChanged(Bool)
    case reducedTransparencyChanged(Bool)
    case displayFeaturesChanged([DisplayFeature])
    /// Dynamic Type changed (`UIContentSizeCategory`).
    case textScaleChanged(Float)
    case networkStatusChanged(NetworkStatus)
    case boldTextChanged(Bool)
    case buttonShapesChanged(Bool)
    case differentiateWithoutColorChanged(Bool)
    case invertColorsChanged(Bool)
    case largeContentViewerEnabledChanged(Bool)
    case hourCycleChanged(HourCycle)
    case clockChanged(ClockChangeKind)
    /// The user tapped the iOS status bar (`scrollViewShouldScrollToTop:`).
    case scrollToTop
    /// `CADisplayLink` vsync callback (or fallback timer tick when `nil`) on the main thread.
    case displayLinkTick(targetTimestamp: Double?)
    /// Outcome of `.drawFrame`.
    case frameDone(animating: Bool, wakeAfterSecs: Double?)
    /// A background thread or app handle woke the runtime.
    case wake
    /// One-shot timer scheduled by `.scheduleWakeAfter` fired.
    case wakeTimer(AttemptToken)
    /// One `UITouch` event in view points (`rawPhase` is the `UITouchPhase` raw value).
    case touch(id: UInt64, rawPhase: Int, x: Float, y: Float, timeSecs: Double, telemetry: IOSTouchTelemetry = .init())
    /// The hardware key router reports whether any key or modifier is held.
    case hardwareKeysHeld(Bool)
    case hover(rawState: Int, x: Float, y: Float, telemetry: IOSHoverTelemetry)
    case hoverLeave
    /// The view is being torn down.
    case destroy

    public var isDestroy: Bool { self == .destroy }
}

/// Declarative side effects the UIKit host executes in response to `step` (`Effect`).
public enum IOSHostEffect: Sendable, Equatable {
    case attachSurface(viewport: SIMD2<Float>, scale: Float)
    case resizeSurface(viewport: SIMD2<Float>, scale: Float)
    case detachSurface
    case setDark(Bool)
    case setAccent(SystemAccent)
    case setReduceMotion(Bool)
    case setIncreasedContrast(Bool)
    case setReducedTransparency(Bool)
    case setDisplayFeatures([DisplayFeature])
    case setTextScale(Float)
    case setNetworkStatus(NetworkStatus)
    case setBoldText(Bool)
    case setButtonShapes(Bool)
    case setDifferentiateWithoutColor(Bool)
    case setInvertColors(Bool)
    case setLargeContentViewerEnabled(Bool)
    case setHourCycle(HourCycle)
    case clockChanged(ClockChangeKind)
    case setSafeArea(SIMD4<Float>)
    case setKeyboardInset(Float)
    case animateKeyboardInset(target: Float, duration: Float, curve: KeyboardCurve)
    case setVisible(Bool)
    case setActive(Bool)
    case trimMemory(all: Bool, memoryWarning: Bool)
    case scrollToTop
    case willTerminate
    case touch(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSecs: Double,
               kind: PointerKind = .touch, metrics: PointerMetrics? = nil)
    case startDisplayLink
    case stopDisplayLink
    case scheduleWakeAfter(attempt: AttemptToken, secs: Double)
    case keysLost
    case pointerHover(x: Float, y: Float, telemetry: IOSHoverTelemetry)
    case pointerLeave
    case drawFrame(targetTimestamp: Double?)
    case shutdown
}

/// Pure transition function for the iOS host (`machine::step`).
public enum IOSHostMachine {
    private static func ensureLinkRunning(_ state: inout IOSHostState, _ effects: inout [IOSHostEffect]) {
        if state.canDraw {
            state.wakeTimer = nil
            state.pendingWake = false
            if state.link == .stopped {
                state.link = .running
                effects.append(.startDisplayLink)
            }
        } else if !state.destroyed {
            state.pendingWake = true
        }
    }

    private static func ensureLinkStopped(_ state: inout IOSHostState, _ effects: inout [IOSHostEffect]) {
        if state.link == .running {
            state.link = .stopped
            effects.append(.stopDisplayLink)
        }
    }

    private static func clearHover(_ state: inout IOSHostState, _ effects: inout [IOSHostEffect]) {
        if state.hovering {
            state.hovering = false
            effects.append(.pointerLeave)
        }
    }

    private static func cancelActiveTouches(_ state: inout IOSHostState, _ effects: inout [IOSHostEffect]) {
        for id in state.touches.cancelAll() {
            let previous = state.activeSamples.removeValue(forKey: id)
            effects.append(.touch(id: id, phase: .cancelled, x: 0, y: 0, timeSecs: 0,
                                  kind: previous?.kind ?? .touch, metrics: previous?.metrics))
        }
    }

    private static func cancelHardwareKeys(_ state: inout IOSHostState, _ effects: inout [IOSHostEffect]) {
        if state.hardwareKeysHeld {
            state.hardwareKeysHeld = false
            effects.append(.keysLost)
        }
    }

    /// Notifications can arrive before the layer has a nonempty extent.
    /// Remember the latest preference, but defer host work until attachment.
    private static func preference<T: Equatable>(_ state: inout IOSHostState,
        _ key: WritableKeyPath<IOSHostState, T>, _ value: T,
        _ effect: IOSHostEffect, _ effects: inout [IOSHostEffect]) {
        guard state[keyPath: key] != value else { return }
        state[keyPath: key] = value
        guard state.surface.isAttached else { return }
        effects.append(effect)
        ensureLinkRunning(&state, &effects)
    }

    private static func pushAppearance(_ state: IOSHostState, _ effects: inout [IOSHostEffect]) {
        effects.append(.setDark(state.dark))
        effects.append(.setAccent(state.accent))
        effects.append(.setReduceMotion(state.reducedMotion))
        effects.append(.setIncreasedContrast(state.increasedContrast))
        effects.append(.setReducedTransparency(state.reducedTransparency))
        effects.append(.setBoldText(state.boldText))
        effects.append(.setButtonShapes(state.buttonShapes))
        effects.append(.setDifferentiateWithoutColor(state.differentiateWithoutColor))
        effects.append(.setInvertColors(state.invertColors))
        effects.append(.setTextScale(state.textScale))
        if let cycle = state.hourCycle { effects.append(.setHourCycle(cycle)) }
        effects.append(.setLargeContentViewerEnabled(state.largeContentViewerEnabled))
        effects.append(.setSafeArea(state.safeArea))
    }

    private static func attachSurface(_ state: inout IOSHostState, viewport: SIMD2<Float>, scale: Float,
                                      _ effects: inout [IOSHostEffect]) {
        state.keyboardInsetAnimating = false
        state.surface = .attached(viewport: viewport, scale: scale)
        effects.append(.attachSurface(viewport: viewport, scale: scale))
        pushAppearance(state, &effects)
        effects.append(.setKeyboardInset(state.keyboardInset))
        if !state.displayFeatures.isEmpty { effects.append(.setDisplayFeatures(state.displayFeatures)) }
        if let status = state.networkStatus { effects.append(.setNetworkStatus(status)) }
        if state.foreground {
            state.visible = true
            effects.append(.setVisible(true))
            effects.append(.setActive(state.active))
        }
        ensureLinkRunning(&state, &effects)
    }

    /// Advances the iOS host state machine by one event, returning the ordered effects the view
    /// should execute.
    public static func step(_ state: inout IOSHostState, _ event: IOSHostEvent) -> [IOSHostEffect] {
        var effects: [IOSHostEffect] = []
        if state.destroyed { return effects }

        switch event {
        case let .windowAttached(viewport, rawScale, dark, safeArea):
            state.windowAttached = true
            state.dark = dark
            state.safeArea = IOSInsets.sanitizeInsets(safeArea)
            let scale = IOSInsets.sanitizeScale(rawScale)
            if let vp = IOSInsets.sanitizeViewport(viewport.x, viewport.y) {
                switch state.surface {
                case .detached:
                    attachSurface(&state, viewport: vp, scale: scale, &effects)
                case let .attached(curVp, curScale):
                    if curVp != vp || curScale != scale {
                        state.surface = .attached(viewport: vp, scale: scale)
                        effects.append(.resizeSurface(viewport: vp, scale: scale))
                    }
                    pushAppearance(state, &effects)
                    if state.foreground && !state.visible {
                        state.visible = true
                        effects.append(.setVisible(true))
                    }
                    ensureLinkRunning(&state, &effects)
                }
            } else {
                state.pendingWake = true
            }

        case .windowDetached:
            state.windowAttached = false
            clearHover(&state, &effects)
            cancelActiveTouches(&state, &effects)
            cancelHardwareKeys(&state, &effects)
            if state.link == .running || state.wakeTimer != nil { state.pendingWake = true }
            state.wakeTimer = nil
            ensureLinkStopped(&state, &effects)
            if state.visible {
                state.visible = false
                effects.append(.setVisible(false))
            }
            if state.surface.isAttached {
                state.keyboardInsetAnimating = false
                state.surface = .detached
                effects.append(.detachSurface)
            }

        case .resignActive:
            if state.active {
                state.active = false
                if state.surface.isAttached { effects.append(.setActive(false)) }
            }

        case .becomeActive:
            let wasForeground = state.foreground
            let wasActive = state.active
            state.foreground = true
            state.active = true
            if state.surface.isAttached {
                if !state.visible {
                    state.visible = true
                    effects.append(.setVisible(true))
                }
                if !wasActive { effects.append(.setActive(true)) }
            }
            if !wasForeground || state.pendingWake { ensureLinkRunning(&state, &effects) }

        case .foregrounded:
            let wasForeground = state.foreground
            state.foreground = true
            if state.surface.isAttached && !state.visible {
                state.visible = true
                effects.append(.setVisible(true))
            }
            if !wasForeground || state.pendingWake { ensureLinkRunning(&state, &effects) }

        case .backgrounded:
            let wasForeground = state.foreground
            let wasActive = state.active
            state.foreground = false
            state.active = false
            clearHover(&state, &effects)
            cancelActiveTouches(&state, &effects)
            cancelHardwareKeys(&state, &effects)
            if state.link == .running || state.wakeTimer != nil { state.pendingWake = true }
            state.wakeTimer = nil
            ensureLinkStopped(&state, &effects)
            if state.surface.isAttached {
                if wasActive { effects.append(.setActive(false)) }
                if state.visible {
                    state.visible = false
                    effects.append(.setVisible(false))
                }
                if wasForeground { effects.append(.trimMemory(all: true, memoryWarning: false)) }
            }

        case .memoryWarning:
            effects.append(.trimMemory(all: true, memoryWarning: true))

        case .willTerminate:
            if !state.terminated {
                state.terminated = true
                effects.append(.willTerminate)
            }

        case let .layoutChanged(viewport, rawScale):
            let scale = IOSInsets.sanitizeScale(rawScale)
            guard let vp = IOSInsets.sanitizeViewport(viewport.x, viewport.y) else {
                if state.link == .running { state.pendingWake = true }
                ensureLinkStopped(&state, &effects)
                return effects
            }
            switch state.surface {
            case .detached:
                if state.windowAttached {
                    attachSurface(&state, viewport: vp, scale: scale, &effects)
                } else {
                    state.pendingWake = true
                }
            case let .attached(curVp, curScale):
                if curVp != vp || curScale != scale {
                    state.surface = .attached(viewport: vp, scale: scale)
                    effects.append(.resizeSurface(viewport: vp, scale: scale))
                    ensureLinkRunning(&state, &effects)
                } else if state.pendingWake {
                    ensureLinkRunning(&state, &effects)
                }
            }

        case let .safeAreaChanged(raw):
            let next = IOSInsets.sanitizeInsets(raw)
            if next != state.safeArea {
                state.safeArea = next
                if state.surface.isAttached {
                    effects.append(.setSafeArea(next))
                    ensureLinkRunning(&state, &effects)
                }
            }

        case let .keyboardInsetChanged(raw):
            let next = IOSInsets.sanitizeKeyboardInset(raw)
            if next != state.keyboardInset || state.keyboardInsetAnimating {
                state.keyboardInsetAnimating = false
                state.keyboardInset = next
                if state.surface.isAttached {
                    effects.append(.setKeyboardInset(next))
                    ensureLinkRunning(&state, &effects)
                }
            }

        case let .keyboardInsetAnimated(rawBegin, rawEnd, rawDuration, curve):
            let begin = IOSInsets.sanitizeKeyboardInset(rawBegin)
            let end = IOSInsets.sanitizeKeyboardInset(rawEnd)
            let duration = IOSKeyboardGeometry.sanitizeAnimationDuration(Double(rawDuration))
            let animate = duration > 0 && !state.reducedMotion
            let snap = !animate && state.keyboardInsetAnimating
            if end != state.keyboardInset || snap || (animate && begin != end) {
                state.keyboardInset = end
                state.keyboardInsetAnimating = animate && state.surface.isAttached
                if state.surface.isAttached {
                    effects.append(animate ? .animateKeyboardInset(target: end, duration: duration, curve: curve)
                                           : .setKeyboardInset(end))
                    ensureLinkRunning(&state, &effects)
                }
            }

        case let .traitDarkChanged(dark):
            if dark != state.dark {
                state.dark = dark
                if state.surface.isAttached {
                    effects.append(.setDark(dark))
                    ensureLinkRunning(&state, &effects)
                }
            }

        case let .tintChanged(accent):
            if accent != state.accent {
                state.accent = accent
                if state.surface.isAttached {
                    effects.append(.setAccent(accent))
                    ensureLinkRunning(&state, &effects)
                }
            }

        case let .displayFeaturesChanged(raw):
            let features = raw.map { $0.sanitized() }
            if features != state.displayFeatures {
                state.displayFeatures = features
                effects.append(.setDisplayFeatures(features))
                if state.surface.isAttached { ensureLinkRunning(&state, &effects) }
            }

        case let .increasedContrastChanged(increased):
            if increased != state.increasedContrast {
                state.increasedContrast = increased
                if state.surface.isAttached {
                    effects.append(.setIncreasedContrast(increased))
                    ensureLinkRunning(&state, &effects)
                }
            }

        case let .reducedTransparencyChanged(reduced):
            if reduced != state.reducedTransparency {
                state.reducedTransparency = reduced
                if state.surface.isAttached {
                    effects.append(.setReducedTransparency(reduced))
                    ensureLinkRunning(&state, &effects)
                }
            }

        case let .reduceMotionChanged(reduced):
            if reduced != state.reducedMotion {
                state.reducedMotion = reduced
                if state.surface.isAttached {
                    effects.append(.setReduceMotion(reduced))
                    ensureLinkRunning(&state, &effects)
                }
            }

        case .boldTextChanged(let value):
            preference(&state, \.boldText, value, .setBoldText(value), &effects)
        case .buttonShapesChanged(let value):
            preference(&state, \.buttonShapes, value, .setButtonShapes(value), &effects)
        case .differentiateWithoutColorChanged(let value):
            preference(&state, \.differentiateWithoutColor, value, .setDifferentiateWithoutColor(value), &effects)
        case .invertColorsChanged(let value):
            preference(&state, \.invertColors, value, .setInvertColors(value), &effects)
        case .largeContentViewerEnabledChanged(let value):
            preference(&state, \.largeContentViewerEnabled, value, .setLargeContentViewerEnabled(value), &effects)
        case .hourCycleChanged(let value):
            preference(&state, \.hourCycle, value, .setHourCycle(value), &effects)
        case .clockChanged(let kind):
            effects.append(.clockChanged(kind))

        case let .networkStatusChanged(raw):
            let status = raw.sanitized()
            if status != state.networkStatus {
                state.networkStatus = status
                effects.append(.setNetworkStatus(status))
                if state.surface.isAttached { ensureLinkRunning(&state, &effects) }
            }

        case let .textScaleChanged(raw):
            let next = IOSLifecycle.sanitizeTextScale(raw)
            if next.bitPattern != state.textScale.bitPattern {
                state.textScale = next
                if state.surface.isAttached {
                    effects.append(.setTextScale(next))
                    ensureLinkRunning(&state, &effects)
                }
            }

        case .scrollToTop:
            if state.canDraw { effects.append(.scrollToTop) }

        case let .displayLinkTick(target):
            if state.canDraw {
                effects.append(.drawFrame(targetTimestamp: target))
            } else {
                ensureLinkStopped(&state, &effects)
            }

        case let .frameDone(animating, wakeAfterSecs):
            if !animating { state.keyboardInsetAnimating = false }
            guard state.canDraw else {
                ensureLinkStopped(&state, &effects)
                return effects
            }
            if animating || state.pendingWake {
                ensureLinkRunning(&state, &effects)
            } else if let secs = wakeAfterSecs, secs.isFinite {
                if secs <= 0 {
                    ensureLinkRunning(&state, &effects)
                } else {
                    ensureLinkStopped(&state, &effects)
                    let attempt = state.allocAttempt()
                    state.wakeTimer = attempt
                    effects.append(.scheduleWakeAfter(attempt: attempt, secs: secs))
                }
            } else {
                ensureLinkStopped(&state, &effects)
            }

        case .wake:
            ensureLinkRunning(&state, &effects)

        case let .wakeTimer(attempt):
            if state.wakeTimer == attempt {
                state.wakeTimer = nil
                ensureLinkRunning(&state, &effects)
            }

        case let .hover(rawState, x, y, telemetry):
            guard state.surface.isAttached else { return effects }
            switch rawState {
            case 1, 2:
                guard state.foreground, let p = IOSTouch.sanitizePoint(x, y) else { return effects }
                state.hovering = true
                effects.append(.pointerHover(x: p.x, y: p.y, telemetry: telemetry))
            case 3, 4: clearHover(&state, &effects)
            default: break
            }
        case .hoverLeave:
            if state.surface.isAttached { clearHover(&state, &effects) }

        case let .touch(id, rawPhase, x, y, timeSecs, telemetry):
            guard state.surface.isAttached,
                  let phase = IOSTouch.phase(fromRaw: rawPhase),
                  let point = IOSTouch.sanitizePoint(x, y),
                  state.touches.record(id, phase) else { return effects }
            let sample = telemetry.sample(id: id)
            state.activeSamples[id] = phase == .ended || phase == .cancelled ? nil : sample
            effects.append(.touch(id: id, phase: phase, x: point.x, y: point.y,
                                  timeSecs: IOSTouch.sanitizeTimestamp(timeSecs),
                                  kind: sample.kind, metrics: sample.metrics))
            ensureLinkRunning(&state, &effects)

        case let .hardwareKeysHeld(held):
            state.hardwareKeysHeld = held && state.canDraw

        case .destroy:
            if !state.terminated {
                state.terminated = true
                effects.append(.willTerminate)
            }
            state.destroyed = true
            state.foreground = false
            state.active = false
            state.visible = false
            state.windowAttached = false
            state.wakeTimer = nil
            clearHover(&state, &effects)
            cancelActiveTouches(&state, &effects)
            cancelHardwareKeys(&state, &effects)
            ensureLinkStopped(&state, &effects)
            if state.surface.isAttached {
                state.keyboardInsetAnimating = false
                state.surface = .detached
                effects.append(.detachSurface)
            }
            effects.append(.shutdown)
        }
        return effects
    }
}
