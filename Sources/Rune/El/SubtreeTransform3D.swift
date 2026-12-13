import Foundation
import RuneMotion

/// Optional 3D transform components, kept off ordinary elements.
struct SubtreeTransform3D: Sendable, Equatable {
    var axisAngle: SIMD4<Float>?
    var matrix: [Float]?

    static let identity: [Float] = [
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    ]

    static func normalized(_ x: Float, _ y: Float, _ z: Float, _ angle: Float) -> SIMD4<Float>? {
        guard x.isFinite, y.isFinite, z.isFinite, angle.isFinite, angle != 0 else { return nil }
        let ax = Double(x), ay = Double(y), az = Double(z)
        let length = (ax * ax + ay * ay + az * az).squareRoot()
        guard length.isFinite, length > 1e-12 else { return nil }
        func unit(_ v: Double) -> Float {
            let component = Float(v / length)
            return component == 0 ? 0 : component
        }
        return SIMD4(unit(ax), unit(ay), unit(az), angle)
    }
}

extension El {
    public var rotateX: Float { _cold?.rotateX ?? 0 }
    public var rotateXMotionAnim: Anim<Float>? { _cold?.rotateXMotionAnim }
    var transform3D: SubtreeTransform3D? { _cold?.transform3D }
    var hasTransform3D: Bool { _cold?.transform3D != nil }
    var hasPerspectiveTransform: Bool { rotateY != 0 || rotateX != 0 || hasTransform3D }

    /// Tilt around the horizontal axis through the element's origin, in radians.
    /// Positive angles bring the lower edge toward the viewer.
    public func rotateX(_ radians: Float) -> Self {
        let angle = radians.isFinite && radians != 0 ? radians : 0
        var result = self
        if angle != 0 || rotateX != 0 { result.ensureCold().rotateX = angle }
        return result
    }

    public func rotateXMotion(_ animation: Anim<Float>) -> Self {
        var result = self
        result.ensureCold().rotateXMotionAnim = animation
        return result
    }

    public func rotateXMotion(_ spring: Spring, delay: TimeInterval = 0) -> Self {
        rotateXMotion(Anim(curve: Curve.from(spring), delay: Float(delay)))
    }

    public func liveRotateX(_ binding: Binding<Float>) -> Self { bindLive(.rotateX, binding) }
    public func liveRotateX(_ live: Live<Float>) -> Self { liveRotateX(.init(live: live)) }

    /// Rotate about an arbitrary axis through the origin, as in CSS rotate3d.
    /// Passing a zero axis or angle clears just the axis-angle component.
    public func rotate3D(_ x: Float, _ y: Float, _ z: Float, _ radians: Float) -> Self {
        var transform = transform3D ?? SubtreeTransform3D()
        transform.axisAngle = SubtreeTransform3D.normalized(x, y, z, radians)
        return withTransform3D(transform)
    }

    public func rotate3D(_ axis: SIMD3<Float>, radians: Float) -> Self {
        rotate3D(axis.x, axis.y, axis.z, radians)
    }

    /// Compose a column-major CSS/OpenGL matrix about the origin. Translation
    /// is in logical points. Invalid and identity matrices clear this component.
    public func transform4x4(_ values: [Float]) -> Self {
        var transform = transform3D ?? SubtreeTransform3D()
        transform.matrix = values.count == 16 && values.allSatisfy(\.isFinite)
            && values != SubtreeTransform3D.identity ? values.map { $0 == 0 ? 0 : $0 } : nil
        return withTransform3D(transform)
    }

    private func withTransform3D(_ transform: SubtreeTransform3D) -> Self {
        let empty = transform.axisAngle == nil && transform.matrix == nil
        guard !empty || hasTransform3D else { return self }
        var result = self
        result.ensureCold().transform3D = empty ? nil : transform
        return result
    }
}

extension Runtime {
    internal func presentedRotateX(_ el: borrowing El<State>, path: String, presented: Presented?) -> Float {
        let angle: Float
        if el.liveBindings.contains(where: { $0.target == .rotateX }) {
            let id = NodeId.hash("live:\(path):\(BoundLiveProperty.Target.rotateX)")
            angle = liveStore.get(id, Props.ROTATE) ?? el.rotateX
        } else {
            angle = presented?.rotateX ?? el.rotateX
        }
        return angle.isFinite ? angle : 0
    }
}
