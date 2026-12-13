import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

/// A column-vector affine transform stored in SVG order [a, b, c, d, tx, ty].
/// Concatenation applies the right operand first.
public struct Affine2: Sendable, Hashable {
    public var a, b, c, d, tx, ty: Float

    public init(_ a: Float = 1, _ b: Float = 0, _ c: Float = 0, _ d: Float = 1,
                _ tx: Float = 0, _ ty: Float = 0) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public static let identity = Affine2()
    public static func translate(_ x: Float, _ y: Float) -> Self { Self(1, 0, 0, 1, x, y) }
    public static func scale(_ x: Float, _ y: Float) -> Self { Self(x, 0, 0, y) }
    public static func uniformScale(_ s: Float) -> Self { .scale(s, s) }

    public static func rotate(_ radians: Float) -> Self {
        guard radians.isFinite, radians != 0 else { return .identity }
        let s = sin(radians), c = cos(radians)
        return Self(c, s, -s, c)
    }

    public static func rotateAbout(_ radians: Float, pivot: Vec2) -> Self {
        guard radians.isFinite, radians != 0, pivot.x.isFinite, pivot.y.isFinite else { return .identity }
        var matrix = rotate(radians)
        let position = matrix.transformPoint(pivot)
        matrix.tx = pivot.x - position.x
        matrix.ty = pivot.y - position.y
        return matrix
    }

    public static func skew(_ x: Float, _ y: Float) -> Self {
        func slope(_ angle: Float) -> Float {
            let limit = Float.pi / 2 - 1e-3
            return angle.isFinite ? tan(min(limit, max(-limit, angle))) : 0
        }
        return Self(1, slope(y), slope(x), 1)
    }

    public func concat(_ rhs: Self) -> Self {
        Self(a * rhs.a + c * rhs.b, b * rhs.a + d * rhs.b,
             a * rhs.c + c * rhs.d, b * rhs.c + d * rhs.d,
             a * rhs.tx + c * rhs.ty + tx, b * rhs.tx + d * rhs.ty + ty)
    }

    public func then(_ after: Self) -> Self { after.concat(self) }
    public func transformPoint(_ point: Vec2) -> Vec2 {
        Vec2(a * point.x + c * point.y + tx, b * point.x + d * point.y + ty)
    }

    public var determinant: Float { a * d - b * c }
    public var isFinite: Bool { a.isFinite && b.isFinite && c.isFinite && d.isFinite && tx.isFinite && ty.isFinite }
    public var isIdentity: Bool {
        abs(a - 1) <= 1e-6 && abs(d - 1) <= 1e-6 && abs(b) <= 1e-6 && abs(c) <= 1e-6 &&
            abs(tx) <= 1e-6 && abs(ty) <= 1e-6
    }
    public var isAxisAlignedPositive: Bool {
        isFinite && a > 0 && d > 0 && abs(b) <= 1e-6 && abs(c) <= 1e-6
    }
    public var strokeScale: Float { determinant.isFinite ? abs(determinant).squareRoot() : 0 }
    public var asArray: [Float] { [a, b, c, d, tx, ty] }

    public func inverse() -> Self? {
        let det = determinant
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        let r = 1 / det
        var result = Self(d * r, -b * r, -c * r, a * r)
        result.tx = -(result.a * tx + result.c * ty)
        result.ty = -(result.b * tx + result.d * ty)
        return result.isFinite ? result : nil
    }
}

/// Vector transform with an explicit pivot and two independent skew angles.
/// Angles are in radians. Use rotatedDeg for degrees.
public struct VectorTransform2D: Sendable, Hashable {
    public var translate: Vec2
    public var scale: Vec2
    public var rotate: Float
    public var skew: Vec2
    public var pivot: Vec2

    public init(translate: Vec2 = .zero, scale: Vec2 = Vec2(1, 1), rotate: Float = 0,
                skew: Vec2 = .zero, pivot: Vec2 = .zero) {
        self.translate = translate
        self.scale = scale
        self.rotate = rotate
        self.skew = skew
        self.pivot = pivot
    }

    public init(_ motion: RuneMotion.Transform2D) {
        self.init(translate: Vec2(motion.tx, motion.ty), scale: Vec2(motion.sx, motion.sy), rotate: motion.rot)
    }

    public static let identity = Self()
    public consuming func translated(_ point: Vec2) -> Self { translate = point; return self }
    public consuming func scaled(_ factor: Float) -> Self { scale = Vec2(factor, factor); return self }
    public consuming func scaledXY(_ factors: Vec2) -> Self { scale = factors; return self }
    public consuming func rotated(_ radians: Float) -> Self { rotate = radians; return self }
    public consuming func rotatedDeg(_ degrees: Float) -> Self { rotate = degrees * (.pi / 180); return self }
    public consuming func skewed(_ angles: Vec2) -> Self { skew = angles; return self }
    public consuming func withPivot(_ point: Vec2) -> Self { pivot = point; return self }

    public func toAffine() -> Affine2 {
        let sx = scale.x.isFinite ? scale.x : 1, sy = scale.y.isFinite ? scale.y : 1
        let px = pivot.x.isFinite ? pivot.x : 0, py = pivot.y.isFinite ? pivot.y : 0
        let tx = translate.x.isFinite ? translate.x : 0, ty = translate.y.isFinite ? translate.y : 0
        var matrix = Affine2.rotate(rotate)
        if skew != .zero { matrix = matrix.concat(.skew(skew.x, skew.y)) }
        matrix = matrix.concat(.scale(sx, sy))
        matrix.tx = px + tx - (matrix.a * px + matrix.c * py)
        matrix.ty = py + ty - (matrix.b * px + matrix.d * py)
        return matrix
    }
}
