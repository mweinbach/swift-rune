import RuneMotion

/// One contact delivered by `El.onTouch`. The id remains stable through
/// cancellation or release. Positions and size are in logical points.
///
/// This is Rune's raw TouchEvent. Swift's `TouchEvent` enum models the
/// independent touch-scroll state machine and retains its existing cases.
public struct TouchContact: Sendable, Equatable {
    public var id: UInt64
    public var phase: TouchPhase
    public var x: Float = 0
    public var y: Float = 0
    public var w: Float = 0
    public var h: Float = 0
    public var startX: Float = 0
    public var startY: Float = 0
    public var windowX: Float = 0
    public var windowY: Float = 0
    public var time: Double = 0
    internal var telemetry: PointerTelemetry

    public init(id: UInt64, phase: TouchPhase) {
        self.id = id
        self.phase = phase
        telemetry = .touch(id)
    }

    public var pointerKind: PointerKind { telemetry.kind }
    public var pointerId: UInt64 { telemetry.id }
    public var metrics: PointerMetrics? { telemetry.metrics }

    public func window() -> PointerPress {
        var press = PointerPress(window: Vec2(windowX, windowY), local: Vec2(x, y), elementSize: Vec2(w, h))
        press.telemetry = telemetry
        return press
    }

    public func withPointerKind(_ kind: PointerKind) -> Self {
        var event = self
        event.telemetry = PointerTelemetry(kind: kind, id: pointerId, metrics: metrics)
        return event
    }

    public func withMetrics(_ value: PointerMetrics?) -> Self {
        var event = self
        event.telemetry = PointerTelemetry(kind: pointerKind, id: pointerId, metrics: value)
        return event
    }
}

public typealias RawTouchEvent = TouchContact
public typealias TouchHandler = EventHandler<TouchContact, Bool>

public extension El {
    /// Return true on .started to capture that finger, even as it moves outside
    /// this element. Returning false bubbles to ancestors then built-in gestures.
    /// Each captured contact receives exactly one end or cancellation.
    func onTouch(_ handler: @escaping (inout State, TouchContact, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onTouch = handler
        return copy
    }

    func onTouchAny(_ handler: @escaping (TouchContact, inout Tx) -> Bool) -> Self {
        onTouch { _, event, tx in handler(event, &tx) }
    }
}
