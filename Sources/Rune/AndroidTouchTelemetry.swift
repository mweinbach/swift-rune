import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

/// Raw Android MotionEvent axes, before converting contact geometry from
/// physical pixels to logical view points.
public struct AndroidTouchTelemetry: Sendable, Equatable {
    public var toolType: Int32
    public var buttonState: Int32
    public var pressure: Float
    public var tiltRadians: Float
    public var orientationRadians: Float
    public var touchMajorPx: Float
    public var touchMinorPx: Float

    public init(
        toolType: Int32 = 1, buttonState: Int32 = 0, pressure: Float = -1,
        tiltRadians: Float = 0, orientationRadians: Float = 0,
        touchMajorPx: Float = 0, touchMinorPx: Float = 0
    ) {
        self.toolType = toolType
        self.buttonState = buttonState
        self.pressure = pressure
        self.tiltRadians = tiltRadians
        self.orientationRadians = orientationRadians
        self.touchMajorPx = touchMajorPx
        self.touchMinorPx = touchMinorPx
    }

    public var kind: PointerKind {
        switch toolType {
        case 2, 4: return .pen
        case 3: return .mouse
        default: return .touch
        }
    }

    internal func sample(id: UInt64, scale: Float) -> PointerTelemetry {
        if kind == .mouse { return .init(id: id) }
        let density = scale.isFinite && scale > 0 ? scale : 1
        var metrics = PointerMetrics(pressure: pressure >= 0 ? pressure : nil,
                                     eraser: toolType == 4, barrel: kind == .pen && buttonState & 32 != 0)
        if kind == .pen {
            let tilt = PointerMetrics.tilt(tilt: tiltRadians, orientation: orientationRadians)
            metrics = metrics.withTilt(tilt.x, tilt.y)
        }
        // MotionEvent reports the axes of a rotated contact ellipse. The
        // W3C width and height are the size of its axis-aligned bounds.
        if touchMajorPx.isFinite && touchMajorPx > 0 {
            let major = touchMajorPx / density
            let minor = touchMinorPx.isFinite && touchMinorPx > 0 ? touchMinorPx / density : major
            if orientationRadians.isFinite {
                let s = sin(orientationRadians), c = cos(orientationRadians)
                metrics = metrics.withContactSize(hypot(major * s, minor * c), hypot(major * c, minor * s))
            } else {
                metrics = metrics.withContactSize(minor, major)
            }
        }
        return .init(kind: kind, id: id, metrics: kind == .pen || !metrics.isEmpty ? metrics : nil)
    }
}
