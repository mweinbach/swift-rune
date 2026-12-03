import Foundation
import Rune

// MARK: - Row pitch steering (`scroll_bar/press.rs`, upstream b4356d3d7 + 7f5c0a184)

extension ScrollBarMetrics {
    /// How long the thumb rests before the next move counts as a fine nudge, 100 ms (`NUDGE_REST`).
    public static let nudgeRest: Double = 0.1
}

extension ScrollBarMath {
    /// Quarter-row steered offset for a continuous thumb drag or fine nudge (`steer_drag`).
    ///
    /// - When `pitch <= 0`, or at exact ends (`0` or `max`), returns `to`.
    /// - After resting `dt >= 100 ms`, moves by the exact raw delta `to - lastTo` from `shown`,
    ///   preserving any sub-row offset the prior drag left so fine 1 px nudges don't trigger a
    ///   catch-up jump.
    /// - During continuous dragging, steps under `0.5 * pitch` move to `to` linearly; larger steps
    ///   move `(round(|to - shown| / pitch - 0.25) + 0.25) * pitch` in the drag direction so every
    ///   step reads as a quarter row forward while staying within half a row of `to`.
    public static func steerDrag(shown: Float, to: Float, lastTo: Float, dt: Double, max maxOffset: Float, pitch: Float) -> Float {
        if pitch <= 0.0 || to <= 0.0 || to >= maxOffset {
            return to
        }
        if dt >= ScrollBarMetrics.nudgeRest {
            return (shown + (to - lastTo)).clamped(to: 0...maxOffset)
        }
        let delta = to - shown
        if abs(delta) < 0.5 * pitch {
            return to
        }
        let step = ((abs(delta) / pitch - 0.25).rounded(.toNearestOrAwayFromZero) + 0.25) * pitch
        return (shown + (delta < 0 ? -step : step)).clamped(to: 0...maxOffset)
    }

    /// Quarter-row steered page step when `0.9 * visible` holds at least one row of `pitch`;
    /// `nil` falls back to the linear `0.9 * visible` page step (`page_step`).
    public static func pageStep(visible: Float, pitch: Float) -> Float? {
        let raw = visible * 0.9
        if pitch > 0.0 && raw >= pitch {
            return ((raw / pitch - 0.25).rounded(.toNearestOrAwayFromZero) + 0.25) * pitch
        }
        return nil
    }

    /// The step a track page takes (`scroll_page`): rows under `trackOffset(top:end:)` (such as a
    /// sticky header) are not in view, so a page steps against the visible span below `top`. A
    /// quarter-row steered step (`rowPitch`) when `0.9 * visible` holds a row, else
    /// `0.9 * visible` for a horizontal bar or a bar with a `top` offset (`Tx::scroll_bar_to`), else
    /// the viewport's own page of `0.9 * viewport` (`Tx::scroll_bar_page`). Every page lands
    /// instantly, as upstream's `page_to_with` does.
    public static func trackPageStep(viewport: Float, style: KitScrollBarStyle) -> Float {
        let visible = max(0.0, viewport - style.topOffset)
        if let step = pageStep(visible: visible, pitch: style.rowPitch) {
            return step
        }
        if style.horizontal || style.topOffset > 0.0 {
            return max(1.0, visible * 0.9)
        }
        return max(1.0, viewport * 0.9)
    }
}

extension KitScrollBarStyle {
    /// Steers thumb drags and track page steps for lists whose rows are evenly spaced `points`
    /// apart, so continuous drags don't alias onto whole-row multiples that read as still or
    /// moving backwards (`ScrollBarStyle::row_pitch`).
    ///
    /// When positive:
    /// - Continuous thumb drags whose step is at least half a row step whole rows plus a quarter
    ///   row in the drag direction, staying within half a row of the thumb and landing exact at
    ///   `0` and `max`. Short lists where a pixel of thumb is under half a row stay linear.
    /// - A fine nudge after the thumb rests for at least 100 ms moves by the exact raw delta from
    ///   the previous thumb position without a catch-up jump.
    /// - Track page steps snap to whole rows plus a quarter row when `0.9 * visible >= points`,
    ///   falling back to `0.9 * visible` otherwise.
    ///
    /// `0` (the default) disables steering; non-positive or non-finite values disable it too.
    public func rowPitch(_ points: Float) -> Self {
        var copy = self
        copy.rowPitch = (points.isFinite && points > 0.0) ? points : 0.0
        return copy
    }
}
