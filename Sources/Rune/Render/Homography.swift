import RuneRef

/// The positive homogeneous coordinate below which the layer is behind the camera.
public let perspectiveWEpsilon: Double = 1e-6

public func invertAffine2x3(_ m: [Float]) -> [Float]? {
    guard m.count == 6, let inverse = LayerTransform(affine: m).inverse else { return nil }
    let v = inverse.rows
    return [v[0],v[1],v[3],v[4],v[2],v[5]].map(Float.init)
}

/// Subtract the translation before multiplying. This preserves a small local
/// offset when the world-space pivot is far from the origin.
public func unturnPoint2x3(_ m: [Float], _ point: SIMD2<Float>) -> SIMD2<Float>? {
    guard m.count == 6, m.allSatisfy(\.isFinite), point.x.isFinite, point.y.isFinite else { return nil }
    let v = m.map(Double.init)
    let a = v[0], b = v[1], c = v[2], d = v[3]
    let determinant = a*d - b*c
    guard abs(determinant) > 1e-12 * max(1, a*a + b*b + c*c + d*d) else { return nil }
    let dx = Double(point.x) - v[4], dy = Double(point.y) - v[5]
    let x = Float((d*dx - b*dy) / determinant), y = Float((a*dy - c*dx) / determinant)
    return x.isFinite && y.isFinite ? SIMD2(x, y) : nil
}

public func affineBounds(_ r: SIMD4<Float>, _ m: [Float]) -> SIMD4<Float> {
    guard m.count == 6 else { return .zero }
    var result = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
    for p in [SIMD2(r.x,r.y), SIMD2(r.z,r.y), SIMD2(r.x,r.w), SIMD2(r.z,r.w)] {
        let x = m[0] * p.x + m[1] * p.y + m[4]
        let y = m[2] * p.x + m[3] * p.y + m[5]
        result = SIMD4(min(result.x,x), min(result.y,y), max(result.z,x), max(result.w,y))
    }
    return result
}

public func invertHomography3x3(_ h: [Float]) -> [Double]? {
    guard h.count == 9 else { return nil }
    return LayerTransform(homography: h).inverse?.rows
}

public func unturnPoint3x3(_ h: [Float], _ point: SIMD2<Float>) -> SIMD2<Float>? {
    guard h.count == 9 else { return nil }
    return LayerTransform(homography: h).inverse?.project(point)
}

public func homographyBoundsF64(_ edges: SIMD4<Float>, _ h: [Double]) -> SIMD4<Float>? {
    guard h.count == 9 else { return nil }
    return LayerTransform(rows: h, isAffine: false).bounds(edges)
}

public func perspectiveBounds(_ edges: SIMD4<Float>, _ h: [Float]) -> SIMD4<Float> {
    guard h.count == 9 else { return .zero }
    let m = LayerTransform(homography: h)
    return m.inverse == nil ? .zero : m.bounds(edges) ?? .zero
}

public func mulHomography3x3(_ a: [Float], _ b: [Float]) -> [Float] {
    let empty = [Float](repeating: 0, count: 9)
    guard a.count == 9, b.count == 9 else { return empty }
    let a = a.map(Double.init), b = b.map(Double.init)
    var result = empty
    for row in 0..<3 {
        let r = row * 3
        for col in 0..<3 {
            let v = Float(a[r] * b[col] + a[r + 1] * b[col + 3] + a[r + 2] * b[col + 6])
            if !v.isFinite { return empty }
            result[r + col] = v
        }
    }
    return result
}

/// Approximation for consumers that can only describe an affine transform.
public func perspectiveApproxAffine(_ h: [Float]) -> [Float] {
    let identity: [Float] = [1,0,0,1,0,0]
    guard h.count == 9, h[8].isFinite, abs(Double(h[8])) > perspectiveWEpsilon else { return identity }
    let scale = 1 / Double(h[8])
    let result = [0,1,3,4,2,5].map { Float(Double(h[$0]) * scale) }
    return result.allSatisfy(\.isFinite) ? result : identity
}
