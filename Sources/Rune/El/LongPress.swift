import Foundation

public extension El {
    /// Receives a stationary primary press once the hold threshold has passed.
    /// A successful hold suppresses the ordinary click on release.
    func onLongPress(_ body: @escaping (inout State, PointerEvent, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onLongPress = body
        return copy
    }

    func onLongPressHandler(_ handler: PointerHandler) -> Self {
        onLongPress(handler.action())
    }

    /// Captures the drag only when the hold succeeds. Release and cancellation
    /// are delivered to this callback as the final up sample.
    func onLongPressDrag(_ body: @escaping (inout State, inout Drag, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onLongPressDrag = body
        return copy
    }

    func onLongPressDragHandler(_ handler: DragHandler) -> Self {
        onLongPressDrag(handler.action())
    }

    /// Per-element hold duration in seconds. Zero or invalid values restore
    /// the runtime's device default.
    func longPressDelay(_ seconds: Double) -> Self {
        var copy = self
        let valid = seconds.isFinite && seconds > 0
        if valid || copy.hasAuthoredHandlers {
            copy.handlers.longPressDelay = valid ? seconds : nil
        }
        return copy
    }

    func longPressDelay(_ delay: Duration) -> Self {
        let c = delay.components
        return longPressDelay(Double(c.seconds) + Double(c.attoseconds) * 1e-18)
    }

    /// Mouse and pen travel allowed while holding this element, per axis.
    func clickSlop(_ points: Float) -> Self {
        var copy = self
        copy.handlers.clickSlop = points.isFinite && points > 0 ? points : 0
        return copy
    }
}

public extension Runtime {
    /// Change the default delay for future presses. Hosts can supply their
    /// platform accessibility setting. Invalid values restore half a second.
    func setTouchLongPress(_ seconds: Double) {
        touchLongPressSeconds = seconds.isFinite && seconds > 0 ? seconds : nil
    }

    func touchLongPress() -> Double {
        touchLongPressSeconds ?? Slice2ScrollConstants.touchLongPress
    }
}
