import Foundation

/// A screen-space transform. Affine transforms use the first two rows, with
/// the perspective row left at (0, 0, 1). Positive y points down.
public struct Turn: Sendable, Equatable {
    public var a: Float
    public var b: Float
    public var c: Float
    public var d: Float
    public var tx: Float
    public var ty: Float
    public var wx: Float
    public var wy: Float
    public var w: Float

    public static let identity = Turn(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
    internal static let culled = Turn(a: 0, b: 0, c: 0, d: 0, tx: 0, ty: 0, w: 0)

    public init(a: Float, b: Float, c: Float, d: Float, tx: Float, ty: Float,
                wx: Float = 0, wy: Float = 0, w: Float = 1) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
        self.wx = wx
        self.wy = wy
        self.w = w
    }

    public var homography: [Float] { [a, b, tx, c, d, ty, wx, wy, w] }
    public var isAffine: Bool { wx == 0 && wy == 0 && w == 1 }
    public var isSingular: Bool { Matrix(self).inverse == nil }

    /// Clockwise rotation in screen-down coordinates about the given pivot.
    public static func about(_ pivot: Vec2, radians: Float) -> Turn {
        let cosA = cosf(radians)
        let sinA = sinf(radians)
        let tx = pivot.x - cosA * pivot.x + sinA * pivot.y
        let ty = pivot.y - sinA * pivot.x - cosA * pivot.y
        return Turn(a: cosA, b: -sinA, c: sinA, d: cosA, tx: tx, ty: ty)
    }

    /// Inner is applied first. Compose before dividing by w to retain perspective.
    public func after(_ inner: Turn) -> Turn {
        Matrix(self).after(Matrix(inner)).turn
    }

    /// Forward-transforms a point. Use projectedPoint when a point can be behind the camera.
    @inline(__always)
    public func apply(_ p: Vec2) -> Vec2 {
        if isAffine { return Vec2(a * p.x + b * p.y + tx, c * p.x + d * p.y + ty) }
        return projectedPoint(p) ?? .zero
    }

    public func projectedPoint(_ point: Vec2) -> Vec2? {
        Matrix(self).project(point)
    }

    /// Inverse with the original nonoptional signature. Hit-testing uses unturnPoint
    /// to reject noninvertible transforms and points on the far side of the camera.
    public func unturn(_ point: Vec2) -> Vec2 { unturnPoint(point) ?? point }

    public func unturnPoint(_ point: Vec2) -> Vec2? {
        Matrix(self).inverse?.project(point)
    }

    public func bbox(_ rect: MotionRect) -> MotionRect {
        let m = Matrix(self)
        if m.inverse == nil {
            if isAffine, let p = m.project(Vec2((rect.left + rect.right) * 0.5, (rect.top + rect.bottom) * 0.5)) {
                return .fromXYWH(p.x, p.y, 0, 0)
            }
            return .zero
        }
        return m.bounds(rect) ?? .zero
    }

    public func inverseBounds(_ rect: MotionRect) -> MotionRect? {
        Matrix(self).inverse?.bounds(rect)
    }

    /// Differential for drag, scroll, and velocity vectors at a point.
    public func mapVector(_ vector: Vec2, at point: Vec2) -> Vec2 {
        let m = Matrix(self)
        let p = m.transform(Double(point.x), Double(point.y))
        guard p.z > Matrix.near else { return .zero }
        let v = m.x * Double(vector.x) + m.y * Double(vector.y)
        let derivative = (v * p.z - p * v.z) / (p.z * p.z)
        let result = Vec2(Float(derivative.x), Float(derivative.y))
        return result.x.isFinite && result.y.isFinite ? result : .zero
    }

    /// Column vectors. Projection, inverse and composition keep Double precision until
    /// the result is written to the single-precision render frame.
    internal struct Matrix {
        typealias Column = SIMD3<Double>
        var x: Column
        var y: Column
        var t: Column
        static let near = 1e-6
        static let identity = Matrix(.init(1, 0, 0), .init(0, 1, 0), .init(0, 0, 1))

        init(_ x: Column, _ y: Column, _ t: Column) {
            self.x = x
            self.y = y
            self.t = t
        }

        init(_ turn: Turn) {
            x = .init(Double(turn.a), Double(turn.c), Double(turn.wx))
            y = .init(Double(turn.b), Double(turn.d), Double(turn.wy))
            t = .init(Double(turn.tx), Double(turn.ty), Double(turn.w))
        }

        var turn: Turn {
            let limit = Double(Float.greatestFiniteMagnitude)
            for col in [x, y, t] where !(abs(col.x) <= limit && abs(col.y) <= limit && abs(col.z) <= limit) {
                return .culled
            }
            return Turn(a: Float(x.x), b: Float(y.x), c: Float(x.y), d: Float(y.y),
                        tx: Float(t.x), ty: Float(t.y), wx: Float(x.z), wy: Float(y.z), w: Float(t.z))
        }

        var inverse: Matrix? {
            if x.z == 0, y.z == 0, t.z == 1 {
                let det = x.x * y.y - y.x * x.y
                let norm = x.x * x.x + y.x * y.x + x.y * x.y + y.y * y.y
                guard det.isFinite, abs(det) > 1e-12 * max(1, norm) else { return nil }
                let ix = Column(y.y, -x.y, 0) / det
                let iy = Column(-y.x, x.x, 0) / det
                let it = Column(0, 0, 1) - ix * t.x - iy * t.y
                let limit = Double(Float.greatestFiniteMagnitude)
                guard abs(it.x) <= limit, abs(it.y) <= limit else { return nil }
                return Matrix(ix, iy, it)
            }
            func cross(_ a: Column, _ b: Column) -> Column {
                Column(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
            }
            let p = cross(y, t)
            let q = cross(t, x)
            let r = cross(x, y)
            let terms = Column(x.x * p.x, y.x * q.x, t.x * r.x)
            let det = terms.x + terms.y + terms.z
            let magnitude = abs(terms.x) + abs(terms.y) + abs(terms.z)
            guard det.isFinite, abs(det) > 1e-12 * max(1, magnitude) else { return nil }
            return Matrix(Column(p.x, q.x, r.x) / det, Column(p.y, q.y, r.y) / det, Column(p.z, q.z, r.z) / det)
        }

        func after(_ rhs: Matrix) -> Matrix {
            func multiply(_ col: Column) -> Column { x * col.x + y * col.y + t * col.z }
            return .init(multiply(rhs.x), multiply(rhs.y), multiply(rhs.t))
        }

        @inline(__always)
        func transform(_ a: Double, _ b: Double) -> Column { x * a + y * b + t }

        func project(_ point: Vec2) -> Vec2? {
            let p = transform(Double(point.x), Double(point.y))
            guard p.z > Self.near, p.z.isFinite else { return nil }
            let v = Vec2(Float(p.x / p.z), Float(p.y / p.z))
            return v.x.isFinite && v.y.isFinite ? v : nil
        }

        /// Clip homogeneous edges against the near plane before dividing. A projected
        /// corner behind the camera must never appear on the opposite side of the UI.
        func bounds(_ rect: MotionRect) -> MotionRect? {
            let left = Double(rect.left), right = Double(rect.right)
            let top = Double(rect.top), bottom = Double(rect.bottom)
            guard left.isFinite, top.isFinite, right.isFinite, bottom.isFinite else { return nil }
            var loX = Double.infinity, loY = loX, hiX = -loX, hiY = hiX
            let limit = x.z == 0 && y.z == 0 && t.z == 1 ? Double(Float.greatestFiniteMagnitude) : 1e7
            func include(_ p: Column, _ w: Double) {
                let px = min(limit, max(-limit, p.x / w))
                let py = min(limit, max(-limit, p.y / w))
                loX = min(loX, px)
                loY = min(loY, py)
                hiX = max(hiX, px)
                hiY = max(hiY, py)
            }
            var previous = transform(left, bottom)
            func edge(_ p: Column) {
                if (p.z >= Self.near) != (previous.z >= Self.near) {
                    let u = (Self.near - previous.z) / (p.z - previous.z)
                    include(previous + (p - previous) * u, Self.near)
                }
                if p.z >= Self.near { include(p, p.z) }
                previous = p
            }
            edge(transform(left, top))
            edge(transform(right, top))
            edge(transform(right, bottom))
            edge(transform(left, bottom))
            guard loX.isFinite else { return nil }
            return .init(left: Float(loX), top: Float(loY), right: Float(hiX), bottom: Float(hiY))
        }
    }
}
