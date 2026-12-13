import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

/// The source of a pointer sample. Pen input has hover and drag semantics.
public enum PointerKind: String, Sendable, Equatable, Hashable, Codable {
    case mouse, touch, pen
}

/// Device measurements in W3C Pointer Events units. A missing pressure is
/// distinct from the zero pressure reported by a hovering stylus.
public struct PointerMetrics: Sendable, Equatable {
    public var pressure: Float?
    public var tiltX: Float
    public var tiltY: Float
    public var twist: Float
    /// Width and height of the contact ellipse in logical view points.
    public var contactSize: Vec2?
    public var tangentialPressure: Float?
    public var eraser: Bool
    public var barrel: Bool

    public init(
        pressure: Float? = nil,
        tiltX: Float = 0,
        tiltY: Float = 0,
        twist: Float = 0,
        contactSize: Vec2? = nil,
        tangentialPressure: Float? = nil,
        eraser: Bool = false,
        barrel: Bool = false
    ) {
        self.pressure = pressure.flatMap { Self.normalized($0) }
        self.tiltX = Self.tilt(tiltX)
        self.tiltY = Self.tilt(tiltY)
        self.twist = Self.degrees(twist)
        self.contactSize = contactSize.flatMap(Self.contact)
        self.tangentialPressure = tangentialPressure.flatMap { Self.normalized($0, minimum: -1) }
        self.eraser = eraser
        self.barrel = barrel
    }

    @inline(__always) private static func cleanZero(_ value: Float) -> Float {
        value == 0 ? 0 : value
    }

    internal static func normalized(_ value: Float, minimum: Float = 0) -> Float? {
        value.isFinite ? cleanZero(min(max(value, minimum), 1)) : nil
    }

    internal static func calibratedPressure(_ force: Double, maximum: Double) -> Float? {
        guard force.isFinite, maximum.isFinite, maximum > 0 else { return nil }
        return normalized(Float(force / maximum))
    }

    private static func tilt(_ value: Float) -> Float {
        value.isFinite ? cleanZero(min(max(value, -90), 90)) : 0
    }

    private static func degrees(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        let rest = value.truncatingRemainder(dividingBy: 360)
        let positive = rest < 0 ? 360 + rest : rest
        return positive >= 360 ? 0 : cleanZero(positive)
    }

    private static func contact(_ size: Vec2) -> Vec2? {
        guard size.x.isFinite, size.y.isFinite else { return nil }
        return Vec2(cleanZero(max(size.x, 0)), cleanZero(max(size.y, 0)))
    }

    /// Apple Pencil measures altitude above the screen and azimuth from +X.
    internal static func tilt(altitude: Float, azimuth: Float) -> Vec2 {
        guard altitude.isFinite, azimuth.isFinite else { return .zero }
        let angle = min(max(altitude, 0), Float.pi / 2)
        let x = atan2(cos(azimuth) * cos(angle), sin(angle))
        let y = atan2(sin(azimuth) * cos(angle), sin(angle))
        return Vec2(tilt(x * 180 / .pi), tilt(y * 180 / .pi))
    }

    /// Android measures tilt away from the normal and orientation from -Y.
    internal static func tilt(tilt: Float, orientation: Float) -> Vec2 {
        guard tilt.isFinite, orientation.isFinite else { return .zero }
        let angle = min(max(tilt, 0), Float.pi / 2)
        let x = atan2(sin(orientation) * sin(angle), cos(angle))
        let y = atan2(-cos(orientation) * sin(angle), cos(angle))
        return Vec2(Self.tilt(x * 180 / .pi), Self.tilt(y * 180 / .pi))
    }

    public func withPressure(_ value: Float) -> Self {
        var next = self
        next.pressure = Self.normalized(value)
        return next
    }

    public func withTilt(_ x: Float, _ y: Float) -> Self {
        var next = self
        next.tiltX = Self.tilt(x)
        next.tiltY = Self.tilt(y)
        return next
    }

    public func withTwist(_ value: Float) -> Self {
        var next = self
        next.twist = Self.degrees(value)
        return next
    }

    public func withContactSize(_ width: Float, _ height: Float) -> Self {
        var next = self
        next.contactSize = Self.contact(Vec2(width, height))
        return next
    }

    public func withTangentialPressure(_ value: Float) -> Self {
        var next = self
        next.tangentialPressure = Self.normalized(value, minimum: -1)
        return next
    }

    public func withEraser(_ value: Bool) -> Self {
        var next = self
        next.eraser = value
        return next
    }

    public func withBarrel(_ value: Bool) -> Self {
        var next = self
        next.barrel = value
        return next
    }

    public var isEmpty: Bool {
        pressure == nil && tiltX == 0 && tiltY == 0 && twist == 0 &&
            contactSize == nil && tangentialPressure == nil && !eraser && !barrel
    }

    public func sanitized() -> Self {
        Self(pressure: pressure, tiltX: tiltX, tiltY: tiltY, twist: twist,
             contactSize: contactSize, tangentialPressure: tangentialPressure,
             eraser: eraser, barrel: barrel)
    }

    internal func dividingContactSize(by divisor: Float) -> Self {
        guard divisor.isFinite, divisor > 0, let size = contactSize else { return self }
        return withContactSize(size.x / divisor, size.y / divisor)
    }
}

/// A sample is sanitized once, at its host/runtime boundary. Mouse input
/// deliberately discards synthetic browser pressure and default 1×1 geometry.
internal struct PointerTelemetry: Sendable, Equatable {
    let kind: PointerKind
    let id: UInt64
    let metrics: PointerMetrics?

    init(kind: PointerKind = .mouse, id: UInt64 = 0, metrics: PointerMetrics? = nil) {
        self.kind = kind
        self.id = id
        self.metrics = kind == .mouse ? nil : metrics?.sanitized()
    }

    static let mouse = Self()
    static func touch(_ id: UInt64, _ metrics: PointerMetrics? = nil) -> Self {
        Self(kind: .touch, id: id, metrics: metrics)
    }
    static func pen(_ id: UInt64, _ metrics: PointerMetrics? = nil) -> Self {
        Self(kind: .pen, id: id, metrics: metrics)
    }
    func withTouch(_ isTouch: Bool) -> Self {
        if isTouch { return kind == .touch ? self : .touch(id, metrics) }
        return kind == .touch ? .mouse : self
    }
}

extension PointerPress {
    public var pointerKind: PointerKind { telemetry.kind }
    public var pointerId: UInt64 { telemetry.id }
    public var metrics: PointerMetrics? { telemetry.metrics }
    public var touch: Bool { telemetry.kind == .touch }

    internal func withTelemetry(_ sample: PointerTelemetry) -> Self {
        var next = self
        next.telemetry = sample
        return next
    }

    internal func event(pressing: Bool) -> PointerEvent {
        PointerEvent(x: local.x, y: local.y, windowX: window.x, windowY: window.y,
                     w: elementSize.x, h: elementSize.y, pressing: pressing).withTelemetry(telemetry)
    }
}

extension PointerEvent {
    public var pointerKind: PointerKind { telemetry.kind }
    public var pointerId: UInt64 { telemetry.id }
    public var metrics: PointerMetrics? { telemetry.metrics }

    internal func withTelemetry(_ sample: PointerTelemetry) -> Self {
        var next = self
        next.telemetry = sample
        return next
    }

    internal func withTouch(_ value: Bool) -> Self { withTelemetry(telemetry.withTouch(value)) }
    internal func withMouse() -> Self { withTelemetry(.mouse) }
}

extension Drag {
    public var pointerKind: PointerKind { telemetry.kind }
    public var pointerId: UInt64 { telemetry.id }
    public var metrics: PointerMetrics? { telemetry.metrics }
    public var touch: Bool { telemetry.kind == .touch }

    internal func withTelemetry(_ sample: PointerTelemetry) -> Self {
        var next = self
        next.telemetry = sample
        return next
    }
}
