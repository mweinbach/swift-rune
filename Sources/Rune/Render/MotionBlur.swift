import RuneMotion
import RuneRef

/// Shutter motion for an isolated layer. Translation is measured in points,
/// angular velocity in radians and scale rate in scale units per second.
public struct MotionBlur: Sendable, Hashable {
    public static let maxDeviceRadius: Float = 128
    public static let none = MotionBlur()

    public private(set) var translation: Vec2 = .zero
    public private(set) var angularVelocity: Float = 0
    public private(set) var scaleRate: Float = 0
    public private(set) var frameDT: Float = 1
    public private(set) var shutterAngle: Float = 360
    public private(set) var maxRadius: Float = 64
    public private(set) var smoothShutter = false
    public private(set) var tracksAuto = false

    public init() {}

    private static func finite(_ v: Float) -> Float { v.isFinite && v != 0 ? v : 0 }

    /// Use the supplied displacement directly.
    public static func shutter(_ dx: Float, _ dy: Float) -> Self { none.withVelocity(dx, dy) }

    /// Derive displacement from velocity, initially at 60 Hz with a half-frame shutter.
    public static func velocity(_ vx: Float, _ vy: Float) -> Self {
        shutter(vx, vy).withFrameDT(1 / 60).withShutterAngle(180)
    }

    public static func affine(_ dx: Float, _ dy: Float, _ angle: Float, _ scale: Float) -> Self {
        shutter(dx, dy).withAngularVelocity(angle).withScaleRate(scale)
    }

    public static func auto() -> Self { velocity(0, 0).withAutoTracks(true) }

    public func withVelocity(_ vx: Float, _ vy: Float) -> Self {
        var result = self
        result.translation = Vec2(Self.finite(vx), Self.finite(vy))
        return result
    }

    public func withAngularVelocity(_ radians: Float) -> Self {
        var result = self
        result.angularVelocity = Self.finite(radians)
        return result
    }

    public func withScaleRate(_ rate: Float) -> Self {
        var result = self
        result.scaleRate = Self.finite(rate)
        return result
    }

    public func withFrameDT(_ seconds: Float) -> Self {
        var result = self
        result.frameDT = max(0, Self.finite(seconds))
        return result
    }

    public func withShutterAngle(_ degrees: Float) -> Self {
        var result = self
        result.shutterAngle = max(0, min(360, Self.finite(degrees)))
        return result
    }

    public func withMaxRadius(_ points: Float) -> Self {
        var result = self
        result.maxRadius = max(0, min(Self.maxDeviceRadius, Self.finite(points)))
        return result
    }

    public func withSmoothShutter(_ smooth: Bool) -> Self {
        var result = self
        result.smoothShutter = smooth
        return result
    }

    public func withAutoTracks(_ auto: Bool) -> Self {
        var result = self
        result.tracksAuto = auto
        return result
    }

    public var exposure: Float { frameDT * (shutterAngle / 360) }
    public var displacement: Vec2 { Vec2(Self.finite(translation.x * exposure), Self.finite(translation.y * exposure)) }
    public var angularDisplacement: Float { Self.finite(angularVelocity * exposure) }
    public var scaleDisplacement: Float { Self.finite(scaleRate * exposure) }
    public var isStationary: Bool {
        exposure == 0 || maxRadius == 0 || (!tracksAuto && translation == .zero && angularVelocity == 0 && scaleRate == 0)
    }
}

extension Runtime {
    func resolveMotionBlur(_ el: borrowing El<State>, path: String, nodeID: NodeId, layerInstance: UInt32,
                           boxRect: SIMD4<Float>, scale: Float) -> LayerMotionBlurDraw? {
        guard !reducedMotion, el.motionBlur != nil || el.liveBindings.contains(where: {
            $0.target == .motionBlur || $0.target == .motionBlurAffine
        }) else { return nil }
        let config = el.motionBlur ?? .none
        let dt = config.exposure
        let radius = config.maxRadius * scale
        guard dt > 0, radius >= LayerMotionBlurDraw.minMotionBlurPx else { return nil }
        let live = presentedMotionBlur(el, path: path) * dt
        var delta = SIMD2(live.x + config.displacement.x, live.y + config.displacement.y)
        var angle = live.z + config.angularDisplacement
        var resize = SIMD2(repeating: live.w + config.scaleDisplacement)
        let origin = el.origin
        if config.tracksAuto {
            let store = scene.store
            if store.isAnimating(nodeID, Props.FRAME), let v: MotionRect = store.velocity(nodeID, Props.FRAME) {
                delta += SIMD2(v.x + origin.x * v.width, v.y + origin.y * v.height) * dt
                let size = SIMD2(boxRect.z, boxRect.w) / max(scale, 1e-4)
                if size.x > 1e-3 { resize.x += (v.width / size.x) * dt }
                if size.y > 1e-3 { resize.y += (v.height / size.y) * dt }
            }
            if store.isAnimating(nodeID, Props.OFFSET), let v: Vec2 = store.velocity(nodeID, Props.OFFSET) {
                delta += SIMD2(v.x, v.y) * dt
            }
            if store.isAnimating(nodeID, Props.ROTATE), let v: Float = store.velocity(nodeID, Props.ROTATE) {
                angle += v * dt
            }
            if store.isAnimating(nodeID, Props.SCALE), let v: Vec2 = store.velocity(nodeID, Props.SCALE) {
                let current = store.get(nodeID, Props.SCALE) ?? Vec2(1, 1)
                resize.x += v.x / max(abs(current.x), 1e-3) * dt
                resize.y += v.y / max(abs(current.y), 1e-3) * dt
            }
            for binding in el.liveBindings where binding.target == .scale {
                let key = LiveKey(path: path, target: .scale)
                if liveStore.isAnimating(key.id, Props.SCALE), let v: Vec2 = liveStore.velocity(key.id, Props.SCALE) {
                    let current = liveStore.get(key.id, Props.SCALE) ?? Vec2(1, 1)
                    resize.x += v.x / max(abs(current.x), 1e-3) * dt
                    resize.y += v.y / max(abs(current.y), 1e-3) * dt
                }
                break
            }
        }
        return LayerMotionBlurDraw(
            layerInstance: layerInstance, boxRect: boxRect,
            pivot: SIMD2(boxRect.x + origin.x * boxRect.z, boxRect.y + origin.y * boxRect.w),
            offset: delta * scale, linear: SIMD4(resize.x, -angle, angle, resize.y),
            maxRadius: radius, smoothShutter: config.smoothShutter
        )
    }
}
