import Foundation
import RuneMotion

// MARK: - Android Touch Translation (`platform/android/touch.rs`)

/// Pure Android `MotionEvent` action-to-phase mapping, coordinate/timing conversion helpers,
/// and LayerHost popup fallback support (`crates/rune/src/platform/android/touch.rs`).
public enum AndroidTouch {
    /// Bitmask extracting the action code from a raw `MotionEvent.getAction()` integer.
    public static let actionMask: Int32 = 0xFF
    /// Primary pointer touched the screen (`MotionEvent.ACTION_DOWN`).
    public static let actionDown: Int32 = 0
    /// Last pointer lifted from the screen (`MotionEvent.ACTION_UP`).
    public static let actionUp: Int32 = 1
    /// Active pointer(s) moved (`MotionEvent.ACTION_MOVE`).
    public static let actionMove: Int32 = 2
    /// Gesture cancelled by Android (`MotionEvent.ACTION_CANCEL`).
    public static let actionCancel: Int32 = 3
    /// Movement outside the window bounds (`MotionEvent.ACTION_OUTSIDE`); ignored as touch.
    public static let actionOutside: Int32 = 4
    /// Non-primary pointer touched the screen (`MotionEvent.ACTION_POINTER_DOWN`).
    public static let actionPointerDown: Int32 = 5
    /// Non-primary pointer lifted from the screen (`MotionEvent.ACTION_POINTER_UP`).
    public static let actionPointerUp: Int32 = 6
    /// Hover move without contact (`MotionEvent.ACTION_HOVER_MOVE`); ignored as touch.
    public static let actionHoverMove: Int32 = 7
    /// Non-touch scroll (`MotionEvent.ACTION_SCROLL`); ignored as touch.
    public static let actionScroll: Int32 = 8
    /// Hover enter (`MotionEvent.ACTION_HOVER_ENTER`); ignored as touch.
    public static let actionHoverEnter: Int32 = 9
    /// Hover exit (`MotionEvent.ACTION_HOVER_EXIT`); ignored as touch.
    public static let actionHoverExit: Int32 = 10

    /// Android API 33+ `MotionEvent.FLAG_CANCELED` (`0x20`): indicates an `ACTION_UP` or
    /// `ACTION_POINTER_UP` ends a gesture cancelled by the system (for example palm rejection
    /// or a system gesture), so it must not fire a tap.
    public static let flagCanceled: Int32 = 0x20

    /// Default Rune touch long-press delay in seconds when Android provides no override.
    public static let defaultLongPressSeconds: Double = 0.5

    /// Maps an Android `MotionEvent` action (masked or unmasked with pointer index bits) and event
    /// flags to a Rune `TouchPhase`. Returns `nil` for non-touch actions.
    public static func actionToPhase(_ action: Int32, flags: Int32 = 0) -> TouchPhase? {
        switch action & actionMask {
        case actionDown, actionPointerDown:
            return .started
        case actionMove:
            return .moved
        case actionUp, actionPointerUp:
            return (flags & flagCanceled) != 0 ? .cancelled : .ended
        case actionCancel:
            return .cancelled
        default:
            return nil
        }
    }

    /// Converts an Android `MotionEvent.getPointerId()` integer into a collision-free `UInt64`.
    public static func pointerIdToUInt64(_ pointerId: Int32) -> UInt64 {
        UInt64(UInt32(bitPattern: pointerId))
    }

    /// Converts Android's `MotionEvent` millisecond timestamp (`SystemClock.uptimeMillis`) to seconds.
    public static func eventTimeMsToSeconds(_ timeMs: Int64) -> Double {
        Double(timeMs) * 1e-3
    }

    /// Converts `ViewConfiguration.getLongPressTimeout()` milliseconds into seconds.
    /// Non-positive values return `nil` so Rune keeps its 0.5 s default delay.
    public static func longPressMsToSeconds(_ timeoutMs: Int32) -> Double? {
        timeoutMs > 0 ? Double(timeoutMs) * 1e-3 : nil
    }

    /// Converts a physical pixel coordinate `(xPx, yPx)` into logical dp using `scale`.
    /// Returns `nil` if either coordinate is non-finite.
    public static func pxToDpPoint(xPx: Float, yPx: Float, scale: Float) -> Vec2? {
        guard xPx.isFinite, yPx.isFinite else { return nil }
        let s = (scale.isFinite && scale > 0) ? scale : 1.0
        return Vec2(xPx / s, yPx / s)
    }

    /// Dispatches one Android touch sample (action, flags, pointer ID, pixel coordinates,
    /// millisecond uptime) to `runtime`, honoring an optional Android system long-press timeout.
    ///
    /// Returns `true` if the sample mapped to a valid touch phase and point and was delivered.
    @discardableResult
    public static func dispatch<State>(
        action: Int32,
        flags: Int32,
        pointerId: Int32,
        xPx: Float,
        yPx: Float,
        timeMs: Int64,
        scale: Float,
        longPressSeconds: Double? = nil,
        telemetry: AndroidTouchTelemetry = .init(),
        to runtime: Runtime<State>
    ) -> Bool {
        guard let point = pxToDpPoint(xPx: xPx, yPx: yPx, scale: scale) else {
            return false
        }
        let id = pointerIdToUInt64(pointerId)
        let timeSecs = eventTimeMsToSeconds(timeMs)
        let sample = telemetry.sample(id: id, scale: scale)
        if sample.kind != .touch {
            switch action {
            case actionHoverEnter, actionHoverMove:
                runtime.dispatchMappedHover(at: runtime.mapHostViewPoint(point), time: timeSecs, telemetry: sample)
                return true
            case actionHoverExit:
                runtime.pointerLeave(at: timeSecs)
                return true
            default: break
            }
        }
        guard let phase = actionToPhase(action, flags: flags) else { return false }
        dispatch(
            to: runtime,
            id: id,
            phase: phase,
            x: point.x,
            y: point.y,
            timeSeconds: timeSecs,
            longPressSeconds: longPressSeconds, kind: sample.kind, metrics: sample.metrics
        )
        return true
    }

    /// Dispatches a pre-translated touch sample in logical dp and seconds to `runtime`, honoring
    /// an optional Android system long-press timeout.
    public static func dispatch<State>(
        to runtime: Runtime<State>,
        id: UInt64,
        phase: TouchPhase,
        x: Float,
        y: Float,
        timeSeconds: Double,
        longPressSeconds: Double? = nil,
        kind: PointerKind = .touch, metrics: PointerMetrics? = nil
    ) {
        let point = Vec2(x, y)
        if phase == .started, let timeout = longPressSeconds {
            runtime.setTouchLongPress(timeout)
        }
        runtime.hostInput(.pointer, eventTimestamp: timeSeconds) {
            if phase == .started { (kind == .touch ? InputTime.PersonInput.touch : .press).arrived() }
            runtime.dispatchMappedPlatformPointer(id: id, phase: phase, at: runtime.mapHostViewPoint(point),
                                                  time: timeSeconds, telemetry: .init(kind: kind, id: id, metrics: metrics))
        }
    }
}

// MARK: - LayerHost Popup Fallback (`platform/embed_frame.rs` & #2709)

/// Active popup menu captured by Android's `LayerHost` in-window popup fallback when no native
/// desktop popup menu host exists.
public struct AndroidPopupFallbackState: Sendable, Equatable {
    public var show: PopupShow
    public var isOpen: Bool { true }

    public init(show: PopupShow) {
        self.show = show
    }
}

/// Manages Android's `LayerHost` popup fallback: drains pending popup requests from a `Runtime`,
/// routes them to an optional app-level fallback handler (`App.onPopupMenu`) or tracks them for
/// in-window presentation, and resolves selection/dismissal cleanly.
public struct AndroidLayerHostPopupFallback: Sendable, Equatable {
    public private(set) var active: AndroidPopupFallbackState?

    public init() {}

    /// Polls `runtime` for any pending popup request. Returns the newly shown popup if one opened,
    /// or `nil` when none is waiting (or if validation failed and was automatically dismissed).
    @discardableResult
    public mutating func poll<State>(from runtime: Runtime<State>) -> PopupShow? {
        while let result = runtime.takePopup() {
            switch result {
            case .success(let show):
                active = AndroidPopupFallbackState(show: show)
                return show
            case .failure:
                continue
            }
        }
        return nil
    }

    /// Resolves the active popup with the chosen item ID (or `nil` to dismiss).
    @discardableResult
    public mutating func resolve<State>(_ pickedId: String?, in runtime: Runtime<State>) -> Bool {
        guard active != nil else { return false }
        active = nil
        do {
            try runtime.resolvePopup(pickedId)
            return true
        } catch {
            return false
        }
    }

    /// Cancels any active or queued popups (e.g. on pause, surface loss, or page pop).
    public mutating func cancel<State>(in runtime: Runtime<State>) {
        active = nil
        runtime.cancelPopups()
    }
}
