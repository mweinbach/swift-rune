import Foundation

/// Column vectors, using doubles until the final paint and hit homography.
private struct ProjectiveMatrix {
    typealias Column = SIMD4<Double>
    var x: Column = .init(1, 0, 0, 0)
    var y: Column = .init(0, 1, 0, 0)
    var z: Column = .init(0, 0, 1, 0)
    var t: Column = .init(0, 0, 0, 1)

    func after(_ rhs: Self) -> Self {
        func multiply(_ v: Column) -> Column { x * v.x + y * v.y + z * v.z + t * v.w }
        return Self(x: multiply(rhs.x), y: multiply(rhs.y), z: multiply(rhs.z), t: multiply(rhs.t))
    }

    static func local(_ matrix: [Float], scale: Double) -> Self {
        let invScale = 1 / scale
        return Self(
            x: Column(Double(matrix[0]), Double(matrix[1]), Double(matrix[2]), Double(matrix[3]) * invScale),
            y: Column(Double(matrix[4]), Double(matrix[5]), Double(matrix[6]), Double(matrix[7]) * invScale),
            z: Column(Double(matrix[8]), Double(matrix[9]), Double(matrix[10]), Double(matrix[11]) * invScale),
            t: Column(Double(matrix[12]) * scale, Double(matrix[13]) * scale, Double(matrix[14]) * scale, Double(matrix[15]))
        )
    }

    static func rotation(_ axisAngle: SIMD4<Float>, _ s: Double, _ c: Double) -> Self {
        let ax = Double(axisAngle.x), ay = Double(axisAngle.y), az = Double(axisAngle.z)
        let norm = (ax * ax + ay * ay + az * az).squareRoot()
        guard norm.isFinite, norm > 1e-12 else { return .init() }
        let ux = ax / norm, uy = ay / norm, uz = az / norm, k = 1 - c
        return Self(
            x: .init(c + ux * ux * k, uy * ux * k + uz * s, uz * ux * k - uy * s, 0),
            y: .init(ux * uy * k - uz * s, c + uy * uy * k, uz * uy * k + ux * s, 0),
            z: .init(ux * uz * k + uy * s, uy * uz * k - ux * s, c + uz * uz * k, 0)
        )
    }

    mutating func applyPerspective(_ distance: Double) {
        guard distance.isFinite, distance > 0 else { return }
        let d = 1 / distance
        x.w -= x.z * d
        y.w -= y.z * d
        z.w -= z.z * d
        t.w -= t.z * d
    }

    /// Cull only after composing every 3D transform. A second rotation can
    /// bring a back face into view. The independent 2D affine may mirror it.
    var facesCamera: Bool {
        let determinant = x.x * (y.y * t.w - t.y * y.w)
            - y.x * (x.y * t.w - t.y * x.w)
            + t.x * (x.y * y.w - y.y * x.w)
        let ex = (x.x * x.x + x.y * x.y + x.z * x.z).squareRoot()
        let ey = (y.x * y.x + y.y * y.y + y.z * y.z).squareRoot()
        let w = max(abs(t.w), (hypot(t.x, t.y) * hypot(x.w, y.w)).squareRoot())
        let scale = ex * ey * w
        return determinant.isFinite && scale.isFinite && determinant > 1e-6 * scale
    }

    var plane: Turn.Matrix {
        Turn.Matrix(.init(x.x, x.y, x.w), .init(y.x, y.y, y.w), .init(t.x, t.y, t.w))
    }
}

extension El {
    @inline(never)
    internal func perspectiveTurn(rotate: Float, rotateX: Float, rotateY: Float, pivot: Vec2, scale: Double) -> Turn? {
        func angles(_ value: Float) -> (Double, Double)? {
            guard value != 0 else { return nil }
            let s = sin(Double(value)), c = cos(Double(value))
            return abs(s) <= 1e-6 && c > 0 ? nil : (s, c)
        }

        let transform = transform3D
        let axisAngle = transform?.axisAngle
        let tiltY = angles(rotateY)
        let tiltX = angles(rotateX)
        let tiltAxis = angles(axisAngle?.w ?? 0)
        let hasRotation = tiltY != nil || tiltX != nil || tiltAxis != nil
        guard hasRotation || transform?.matrix != nil else {
            return affineTurn(rotate: rotate, pivot: pivot, scale: scale)
        }

        var m = ProjectiveMatrix()
        if rotate != 0 {
            let c = cos(Double(rotate)), s = sin(Double(rotate))
            m.x = .init(c, s, 0, 0)
            m.y = .init(-s, c, 0, 0)
        }
        if let (s, c) = tiltY {
            m = m.after(.init(x: .init(c, 0, -s, 0), z: .init(s, 0, c, 0)))
        }
        if let (s, c) = tiltX {
            m = m.after(.init(y: .init(0, c, s, 0), z: .init(0, -s, c, 0)))
        }
        if let axisAngle, let (s, c) = tiltAxis {
            m = m.after(.rotation(axisAngle, s, c))
        }

        // A matrix may already encode perspective. Apply an additional camera
        // only when requested explicitly or required by a separate rotation.
        var needsCamera = true
        if let matrix = transform?.matrix {
            guard matrix.count == 16, matrix.allSatisfy(\.isFinite) else { return .culled }
            m = m.after(.local(matrix, scale: scale))
            if matrix[3] != 0 || matrix[7] != 0 || matrix[11] != 0 {
                needsCamera = hasRotation || perspective != 1000
            }
        }
        if needsCamera { m.applyPerspective(Double(perspective) * scale) }
        guard m.facesCamera else { return .culled }
        return projectTurn(m.plane, pivot: pivot, scale: scale)
    }

    /// Resolve an ordinary rotation and any layer affine through the same
    /// pivot convention as projected layers. Plain scale stays in layout.
    internal func affineTurn(rotate: Float, pivot: Vec2, scale: Double) -> Turn? {
        guard hasLayerAffine else { return rotate == 0 ? nil : .about(pivot, radians: rotate) }
        let c = cos(Double(rotate)), s = sin(Double(rotate))
        let local = Turn.Matrix(.init(c, s, 0), .init(-s, c, 0), .init(0, 0, 1))
        return projectTurn(local, pivot: pivot, scale: scale)
    }

    private func projectTurn(_ local: Turn.Matrix, pivot: Vec2, scale: Double) -> Turn? {
        var h = local
        if let affine = _cold?.affine, affine.uniformPositiveScale == nil {
            h = h.after(affine.localMatrix(scale))
        }
        if abs(h.x.z) <= 1e-12 && abs(h.y.z) <= 1e-12 {
            guard h.t.z.isFinite, h.t.z > Turn.Matrix.near else { return .culled }
            let invW = 1 / h.t.z
            h.x *= invW
            h.y *= invW
            h.t *= invW
            h.x.z = 0
            h.y.z = 0
            h.t.z = 1
        }

        let px = Double(pivot.x), py = Double(pivot.y)
        h.t -= h.x * px + h.y * py
        let origin = SIMD3<Double>(px, py, 0)
        h.x += origin * h.x.z
        h.y += origin * h.y.z
        h.t += origin * h.t.z
        let result = h.turn
        if result.isAffine {
            if abs(result.a - 1) <= 1e-6, abs(result.d - 1) <= 1e-6,
               abs(result.b) <= 1e-6, abs(result.c) <= 1e-6, abs(result.tx) <= 1e-5, abs(result.ty) <= 1e-5 {
                return nil
            }
        } else if result.isSingular {
            return .culled
        }
        return result
    }
}
