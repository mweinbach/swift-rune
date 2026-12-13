import Foundation
import RuneMotion

// MARK: - Tx wheel toggles and hand glides (`el/tx/scroll.rs`, `el/tx/cold.rs`, a32871137)

extension Tx {
    /// `TxCold::wheel_glide` / `TxCold::wheel_curve` keys (merged later-wins by `Tx.merge`).
    internal static let wheelGlideKey = "wheelGlide"
    internal static let wheelCurveKey = "wheelCurve"
    internal static let trackpadMomentumKey = "trackpadMomentum"

    /// Like `scrollToWith(_:x:y:spring:)`, but treats the glide as hand-driven input (matching a
    /// mouse wheel notch): reports the move as by hand in `El.onScrollOffset`
    /// (`scrollWatchState().scrolled`, upstream `ScrollSource::Direct`), releases the hover hold
    /// so hover follows content moving under a still pointer while gliding, dismisses open help
    /// tooltips, and cancels any held press inside the scrolled viewport so releasing after
    /// scrolling does not click it (`Tx::scroll_to_with_hand`).
    ///
    /// ```swift
    /// tx.scrollToWithHand("board", x: 0, y: target, spring: WheelCurve.fastStartSpring)
    /// ```
    public mutating func scrollToWithHand(_ key: String, x: Float, y: Float, spring: Spring) {
        scrollOffsetRequests.append(ScrollOffsetRequest(key: key, x: x, y: y, glide: spring, anchor: false, hand: true))
    }

    /// Turns mouse-wheel notch easing on or off for this window from now on, as `App.wheelGlide`
    /// configures at launch (default `true`). Turning it off while a notch ease is in flight lands
    /// that ease at its target. Touchpad scrolling is unaffected (`Tx::set_wheel_glide`).
    public mutating func setWheelGlide(_ on: Bool) {
        runtimeActions[Self.wheelGlideKey] = on
    }

    /// Sets the easing curve whole mouse-wheel notches use for this window when wheel glide is
    /// enabled, as `App.wheelCurve` configures at launch (default `.chromium`). Subsequent notches
    /// (including a notch retargeting an in-flight ease) use `curve` (`Tx::set_wheel_curve`).
    public mutating func setWheelCurve(_ curve: WheelCurve) {
        runtimeActions[Self.wheelCurveKey] = curve
    }

    /// Enables or stops synthetic trackpad momentum on this window.
    /// Opting out mid-gesture clamps any overscroll and stops coasting.
    public mutating func setTrackpadMomentum(_ on: Bool) {
        runtimeActions[Self.trackpadMomentumKey] = on
    }

    public var trackpadMomentumRequest: Bool? { runtimeActions[Self.trackpadMomentumKey] as? Bool }

    /// The wheel-glide toggle this transaction asks for (`TxCold::wheel_glide`).
    public var wheelGlideRequest: Bool? { runtimeActions[Self.wheelGlideKey] as? Bool }

    /// The wheel curve this transaction asks for (`TxCold::wheel_curve`).
    public var wheelCurveRequest: WheelCurve? { runtimeActions[Self.wheelCurveKey] as? WheelCurve }
}

extension Runtime {
    /// `frame/latch.rs`: applies a transaction's wheel toggles (`set_wheel_glide` /
    /// `set_wheel_curve`). An unclaimed `onWheel` handler's toggles apply to that very wheel event,
    /// since its transaction lands before the delta scrolls (`gesture.rs`).
    internal func applyTxWheelSettings(_ tx: Tx) {
        if let on = tx.wheelGlideRequest { setWheelGlide(on) }
        if let curve = tx.wheelCurveRequest { setWheelCurve(curve) }
        if let on = tx.trackpadMomentumRequest { setTrackpadMomentum(on) }
    }

    /// `frame/latch.rs` staleness: turning the glide off mid-ease needs a landing frame.
    internal func txWheelSettingsStale(_ tx: Tx) -> Bool {
        (tx.wheelGlideRequest == false && hasActiveWheelGlides)
            || (tx.trackpadMomentumRequest == false && trackpadMomentum && hasActiveTrackpadScroll)
    }
}
