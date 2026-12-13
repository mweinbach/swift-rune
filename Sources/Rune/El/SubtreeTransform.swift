import Foundation
import RuneMotion

/// A CSS matrix followed by a scale and shear. Angles become tangents
/// once, while building the view. Only nonidentity transforms use cold storage.
struct SubtreeTransform: Sendable, Equatable {
    var scaleXY = Vec2(1, 1)
    var skewXY = Vec2.zero
    var matrix: [Float]?
    var uniformPositiveScale: Float? {
        guard matrix == nil, skewXY == .zero, scaleXY.x > 0, scaleXY.x == scaleXY.y else { return nil }
        return scaleXY.x
    }

    static func tangent(_ radians: Float) -> Float {
        guard radians.isFinite, abs(radians) < .pi / 2 else { return 0 }
        let value = tanf(radians)
        return value.isFinite && value != 0 ? value : 0
    }

    func localMatrix(_ pixelsPerPoint: Double) -> Turn.Matrix {
        let sx = Double(scaleXY.x), sy = Double(scaleXY.y)
        let kx = Double(skewXY.x), ky = Double(skewXY.y)
        let linear = Turn.Matrix(.init(sx, ky * sx, 0), .init(kx * sy, sy, 0), .init(0, 0, 1))
        guard let m = matrix else { return linear }
        let local = Turn.Matrix(.init(Double(m[0]), Double(m[1]), 0),
                                .init(Double(m[2]), Double(m[3]), 0),
                                .init(Double(m[4]) * pixelsPerPoint, Double(m[5]) * pixelsPerPoint, 1))
        return linear.after(local)
    }
}

extension El {
    private func changingAffine(_ change: (inout SubtreeTransform) -> Void) -> Self {
        var transform = _cold?.affine ?? SubtreeTransform()
        change(&transform)
        var result = self
        let stored = transform == SubtreeTransform() ? nil : transform
        if stored != nil || _cold?.affine != nil { result.ensureCold().affine = stored }
        return result
    }

    var authoredScale: Vec2 {
        let k = uniformScaleXY
        return k == 1 ? scale : Vec2(scale.x * k, scale.y * k)
    }

    var uniformScaleXY: Float { _cold?.affine?.uniformPositiveScale ?? 1 }
    var hasLayerAffine: Bool {
        guard let transform = _cold?.affine else { return false }
        return transform.uniformPositiveScale == nil
    }

    public var rotateY: Float { _cold?.rotateY ?? 0 }
    public var rotateYMotionAnim: Anim<Float>? { _cold?.rotateYMotionAnim }
    public var perspective: Float { _cold?.perspective ?? 1000 }
    /// Tangent of the horizontal lean applied to just the element's box.
    public var slant: Float { _cold?.slant ?? 0 }

    /// Set independent subtree scales. Negative factors mirror around the element's origin.
    public func scaleXY(_ x: Float, _ y: Float) -> Self {
        changingAffine { $0.scaleXY = .init(x.isFinite ? x : 1, y.isFinite ? y : 1) }
    }

    /// Shear the subtree, in radians. The angles are applied simultaneously (CSS skew).
    public func skewXY(_ x: Float, _ y: Float) -> Self {
        changingAffine { $0.skewXY = .init(SubtreeTransform.tangent(x), SubtreeTransform.tangent(y)) }
    }

    /// CSS column-major [a, b, c, d, tx, ty]. Translation is measured in layout points.
    public func transformMatrix(_ values: [Float]) -> Self {
        changingAffine {
            $0.matrix = values.count == 6 && values.allSatisfy(\.isFinite) && values != [1, 0, 0, 1, 0, 0]
                ? values.map { $0 == 0 ? 0 : $0 } : nil
        }
    }

    public func transformMatrix(_ a: Float, _ b: Float, _ c: Float, _ d: Float, _ tx: Float, _ ty: Float) -> Self {
        transformMatrix([a, b, c, d, tx, ty])
    }

    /// Rotate the whole subtree about its vertical axis. Back faces do not draw or receive input.
    public func rotateY(_ radians: Float) -> Self {
        let angle = radians.isFinite && radians != 0 ? radians : 0
        var result = self
        if angle != 0 || rotateY != 0 { result.ensureCold().rotateY = angle }
        return result
    }

    public func rotateYMotion(_ animation: Anim<Float>) -> Self {
        var result = self
        result.ensureCold().rotateYMotionAnim = animation
        return result
    }

    public func rotateYMotion(_ spring: Spring, delay: TimeInterval = 0) -> Self {
        rotateYMotion(Anim(curve: Curve.from(spring), delay: Float(delay)))
    }

    public func liveRotateY(_ binding: Binding<Float>) -> Self { bindLive(.rotateY, binding) }
    public func liveRotateY(_ live: Live<Float>) -> Self { liveRotateY(.init(live: live)) }

    /// Perspective viewing distance in logical points. Invalid distances reset to 1000.
    public func perspective(_ distance: Float) -> Self {
        let value = distance.isFinite && distance > 0 ? distance : 1000
        var result = self
        if value != perspective { result.ensureCold().perspective = value }
        return result
    }

    /// Lean the top of this element's own box to the right for a positive angle.
    /// This leaves the layout and all child geometry untouched.
    public func slant(_ radians: Float) -> Self {
        let tangent = SubtreeTransform.tangent(radians)
        var result = self
        if tangent != slant { result.ensureCold().slant = tangent }
        return result
    }

    /// The same homography is used at the painter, hit-test, and inspection boundaries.
    /// The positive uniform scale path stays on the normal glyph and vector rasterizer.
    internal func resolvedTurn(
        rotate: Float, rotateX: Float? = nil, rotateY: Float, pivot: Vec2, pixelsPerPoint: Float
    ) -> Turn? {
        let z = rotate.isFinite && abs(rotate) > 1e-6 ? rotate : 0
        let x = rotateX ?? self.rotateX
        let y = rotateY.isFinite ? rotateY : 0
        if x == 0 && y == 0 && !hasTransform3D && !hasLayerAffine {
            return z == 0 ? nil : .about(pivot, radians: z)
        }
        let scale = pixelsPerPoint.isFinite && pixelsPerPoint > 0 ? Double(pixelsPerPoint) : 1
        if x != 0 || y != 0 || hasTransform3D {
            return perspectiveTurn(rotate: z, rotateX: x.isFinite ? x : 0, rotateY: y,
                                   pivot: pivot, scale: scale)
        }
        return affineTurn(rotate: z, pivot: pivot, scale: scale)
    }
}

extension Runtime {
    internal func presentedRotateY(_ el: borrowing El<State>, path: String, presented: Presented?) -> Float {
        let value: Float
        if el.liveBindings.contains(where: { $0.target == .rotateY }) {
            let id = NodeId.hash("live:\(path):\(BoundLiveProperty.Target.rotateY)")
            value = liveStore.get(id, Props.ROTATE) ?? el.rotateY
        } else {
            value = presented?.rotateY ?? el.rotateY
        }
        return value.isFinite ? value : 0
    }
}
