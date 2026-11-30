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
    public var resumed: Bool
    public var pendingWake: Bool
    public var dark: Bool
    /// Hardware system bars and display cutout insets `[top, right, bottom, left]` in logical dp.
    /// Never includes transient software keyboard height.
    public var safeArea: SIMD4<Float>
    /// Software keyboard bottom overlap in logical dp, kept separate from `safeArea`.
    public var keyboardInset: Float
    /// System long-press delay in seconds from `ViewConfiguration.getLongPressTimeout()`,
    /// when positive (`nil` keeps Rune's 0.5 s default).
    public var longPressSeconds: Double?
    /// Currently active `EditorInfo` configuration advertised by `RuneView` (`nil` when disabled).
    public var imeEditor: AndroidEditorConfig?
    public var destroyed: Bool

    public init(
        surface: AndroidMachineSurface = .detached,
        resumed: Bool = false,
        pendingWake: Bool = false,
        dark: Bool = true,
        safeArea: SIMD4<Float> = .zero,
        keyboardInset: Float = 0,
        longPressSeconds: Double? = nil,
        imeEditor: AndroidEditorConfig? = nil,
        destroyed: Bool = false
    ) {
        self.surface = surface
        self.resumed = resumed
        self.pendingWake = pendingWake
        self.dark = dark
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
        guard !destroyed, resumed else { return false }
        if case .attached(let widthPx, let heightPx, _, _) = surface {
            return widthPx > 0 && heightPx > 0
        }
        return false
    }
}

/// Input events delivered by `dev.rune.RuneView`, `dev.rune.RuneActivity`, Choreographer, and
/// background wake handles (`platform::android::machine::Event`).
public enum AndroidMachineEvent: Equatable, Sendable {
    case resumed
    case paused
    case surfaceCreated(widthPx: UInt32, heightPx: UInt32, scale: Float, dark: Bool)
    case surfaceChanged(widthPx: UInt32, heightPx: UInt32, scale: Float)
    case surfaceDestroyed
    /// Choreographer vsync callback fired.
    case frame
    /// Outcome of `AndroidMachineEffect.drawFrame`, including post-frame editor config and re-tap.
    case frameDone(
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
    case darkModeChanged(Bool)
    /// System Back button or gesture pressed.
    case backPressed
    /// Outcome of `AndroidMachineEffect.dispatchBack`: whether Rune consumed `Key.escape`.
    case backDone(consumed: Bool)
    /// System touch long-press timeout in milliseconds (`ViewConfiguration.getLongPressTimeout`).
    case longPressTimeoutChanged(Int32)
    /// One Android `MotionEvent` touch sample (including batched historical samples).
    case touch(action: Int32, flags: Int32, pointerId: Int32, xPx: Float, yPx: Float, timeMs: Int64)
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
    /// Update `Runtime` touch long-press delay (`nil` restores Rune's 0.5 s default).
    case setTouchLongPress(Double?)
    /// Deliver one touch sample in logical dp and seconds to `Runtime`.
    case touch(id: UInt64, phase: TouchPhase, x: Float, y: Float, timeSeconds: Double)
    /// Queue `Key.escape`, run one synchronous zero-dt frame to route it, and feed
    /// `.backDone(consumed:)` with whether Rune consumed the key.
    case dispatchBack
    /// Synchronize `RuneView`'s `InputConnection`, `EditorInfo`, and soft keyboard visibility.
    case setIme(editor: AndroidEditorConfig?, restart: Bool)
    /// Commit any open composition when pausing while an editor is active.
    case finishComposition
    case scheduleFrame
    case cancelFrame
    case scheduleWakeAfter(Double)
    case drawFrame
    case shutdown
}

/// Pure lifecycle, surface, inset, dark-mode, back-navigation, and Choreographer frame-scheduling
/// state machine for the Android native host (`platform/android/machine.rs`).
public enum AndroidMachine {
    @inline(__always)
    private static func sanitizeScale(_ scale: Float) -> Float {
        (scale.isFinite && scale > 0) ? scale : 1.0
    }

    @inline(__always)
    private static func pxToViewport(widthPx: UInt32, heightPx: UInt32, scale: Float) -> Vec2 {
        Vec2(Float(widthPx) / scale, Float(heightPx) / scale)
    }

    @inline(__always)
    private static func pxToDp(_ px: Int32, scale: Float) -> Float {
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

        switch event {
        case .surfaceCreated(let widthPx, let heightPx, let rawScale, let dark):
            if case .attached(_, _, _, let frameScheduled) = state.surface {
                if frameScheduled {
                    effects.push(.cancelFrame)
                }
                effects.push(.detachSurface)
            }
            let scale = sanitizeScale(rawScale)
            let viewport = pxToViewport(widthPx: widthPx, heightPx: heightPx, scale: scale)
            state.dark = dark
            state.surface = .attached(widthPx: widthPx, heightPx: heightPx, scale: scale, frameScheduled: false)
            effects.push(.attachSurface(viewport: viewport, scale: scale))
            effects.push(.setDark(state.dark))
            effects.push(.setSafeArea(state.safeArea))
            effects.push(.setKeyboardInset(state.keyboardInset))
            if state.longPressSeconds != nil {
                effects.push(.setTouchLongPress(state.longPressSeconds))
            }
            requestFrame(&state, effects: &effects)

        case .surfaceChanged(let widthPx, let heightPx, let rawScale):
            let nextScale = sanitizeScale(rawScale)
            var zeroSize = false
            var resized: (Vec2, Float)? = nil
            if case .attached(_, _, _, let frameScheduled) = state.surface {
                if widthPx == 0 || heightPx == 0 {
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
            if case .attached(_, _, _, let frameScheduled) = state.surface {
                if frameScheduled {
                    effects.push(.cancelFrame)
                }
                state.surface = .detached
                effects.push(.detachSurface)
            }

        case .resumed:
            let wasResumed = state.resumed
            state.resumed = true
            if !wasResumed || state.pendingWake {
                requestFrame(&state, effects: &effects)
            }

        case .paused:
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

        case .frame:
            let canDraw = state.canDraw
            if case .attached(let w, let h, let s, _) = state.surface {
                state.surface = .attached(widthPx: w, heightPx: h, scale: s, frameScheduled: false)
            }
            if canDraw {
                effects.push(.drawFrame)
            }

        case .frameDone(let animating, let wakeAfterSeconds, let editor, let imeRestart, let fieldTap):
            guard state.canDraw else {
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
            if animating || state.pendingWake {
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
            if kb != state.keyboardInset {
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

        case .backPressed:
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

        case .touch(let action, let flags, let pointerId, let xPx, let yPx, let timeMs):
            guard case .attached(_, _, let scale, _) = state.surface else {
                return effects
            }
            guard let phase = AndroidTouch.actionToPhase(action, flags: flags) else {
                return effects
            }
            guard let point = AndroidTouch.pxToDpPoint(xPx: xPx, yPx: yPx, scale: scale) else {
                return effects
            }
            effects.push(.touch(
                id: AndroidTouch.pointerIdToUInt64(pointerId),
                phase: phase,
                x: point.x,
                y: point.y,
                timeSeconds: AndroidTouch.eventTimeMsToSeconds(timeMs)
            ))
            requestFrame(&state, effects: &effects)

        case .destroy:
            state.destroyed = true
            state.resumed = false
            if state.imeEditor != nil {
                state.imeEditor = nil
                effects.push(.setIme(editor: nil, restart: false))
            }
            if case .attached(_, _, _, let frameScheduled) = state.surface {
                if frameScheduled {
                    effects.push(.cancelFrame)
                }
                state.surface = .detached
                effects.push(.detachSurface)
            }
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
