import Foundation

/// Every subpath of a `Path` filled as one region under a `FillRule`, triangulated once on
/// construction (`rune_core::shape::Area`). Copies share the precomputed triangulation via `Inner`.
public struct Area: Sendable, Equatable {
    private final class Storage: @unchecked Sendable {
        let contours: [[Vec2]]
        let rule: FillRule
        let bounds: [Float]?
        let vertices: [Vec2]
        let triangles: [ShapeTriangulate.Triangle]

        init(
            contours: [[Vec2]],
            rule: FillRule,
            bounds: [Float]?,
            vertices: [Vec2],
            triangles: [ShapeTriangulate.Triangle]
        ) {
            self.contours = contours
            self.rule = rule
            self.bounds = bounds
            self.vertices = vertices
            self.triangles = triangles
        }
    }

    private let storage: Storage

    internal var retainedBytes: Int {
        var size = VisualFootprint()
        size.add(VisualFootprint.objectHeader)
        size.add(MemoryLayout<([[Vec2]], FillRule, [Float]?, [Vec2], [ShapeTriangulate.Triangle])>.stride)
        size.contours(storage.contours)
        if let bounds = storage.bounds { size.buffer(bounds) }
        size.buffer(storage.vertices)
        size.buffer(storage.triangles)
        for face in storage.triangles { size.buffer(face.indices) }
        return size.bytes
    }
    public private(set) var antiAliased = true

    /// Keep the same geometry, but turn off coverage ramps on external edges.
    internal func crisp() -> Area {
        guard antiAliased else { return self }
        var result = Area(storage: Storage(
            contours: storage.contours, rule: storage.rule, bounds: storage.bounds,
            vertices: storage.vertices, triangles: storage.triangles.map { ($0.indices, 0) }
        ))
        result.antiAliased = false
        return result
    }

    /// Triangulates the subpaths of `path` together under `rule`. Subpaths of fewer than 3 points add nothing.
    public init(_ path: Path, rule: FillRule = .nonZero) {
        let contours: [[Vec2]] = path.subpaths
            .filter { $0.points.count >= 3 }
            .map(\.points)
        let verts: [Vec2]
        let tris: [ShapeTriangulate.Triangle]
        if contours.isEmpty {
            verts = []
            tris = []
        } else {
            let result = ShapeTriangulate.triangulateCompound(contours, rule: rule)
            verts = result.vertices
            tris = result.triangles
        }
        var bounds: [Float]? = nil
        for contour in contours {
            for p in contour where p.x.isFinite && p.y.isFinite {
                if var b = bounds {
                    b[0] = min(b[0], p.x)
                    b[1] = min(b[1], p.y)
                    b[2] = max(b[2], p.x)
                    b[3] = max(b[3], p.y)
                    bounds = b
                } else {
                    bounds = [p.x, p.y, p.x, p.y]
                }
            }
        }
        self.storage = Storage(
            contours: contours,
            rule: rule,
            bounds: bounds,
            vertices: verts,
            triangles: tris
        )
    }

    /// Rust-parity static constructor (`Area::new`).
    public static func new(_ path: Path, _ rule: FillRule = .nonZero) -> Area {
        Area(path, rule: rule)
    }

    /// The fill rule used to triangulate and hit-test this area (`Area::rule`).
    public var rule: FillRule { storage.rule }

    /// Whether this area fills nothing (`Area::is_empty`).
    public var isEmpty: Bool { storage.triangles.isEmpty }

    /// `[minX, minY, maxX, maxY]` of its contours, or `nil` when empty (`Area::bounds`).
    public var bounds: [Float]? { storage.bounds }

    /// Whether `p` lies inside the area under its fill rule (`Area::contains`).
    public func contains(_ p: Vec2) -> Bool {
        guard let b = storage.bounds else { return false }
        guard p.x >= b[0] && p.x <= b[2] && p.y >= b[1] && p.y <= b[3] else { return false }
        let q = ShapePlanar.Point2D(Double(p.x), Double(p.y))
        var wn: Int32 = 0
        for contour in storage.contours {
            let poly: [ShapePlanar.Point2D] = contour.compactMap { pt in
                guard pt.x.isFinite && pt.y.isFinite else { return nil }
                return ShapePlanar.Point2D(Double(pt.x), Double(pt.y))
            }
            wn &+= ShapePlanar.windingNumber(poly, q)
        }
        return ShapePlanar.isFilled(wn, storage.rule)
    }

    public func contains(_ p: [Float]) -> Bool {
        guard p.count >= 2 else { return false }
        return contains(Vec2(p[0], p[1]))
    }

    /// The contours this area was built from (`Area::contours`).
    public var contours: [[Vec2]] { storage.contours }

    /// The cached triangulation: vertices and triangles with 3-bit antialiased boundary edge masks (`Area::triangles`).
    public func triangles() -> (vertices: [Vec2], triangles: [ShapeTriangulate.Triangle]) {
        (storage.vertices, storage.triangles)
    }

    /// A copy rotated clockwise by `radians` about `pivot` in shape coordinates, reusing the existing
    /// triangulation without re-triangulating (`Area::rotated`, `8fd139591`).
    public func rotated(_ radians: Float, pivot: Vec2) -> Area {
        guard !isEmpty, ShapeGradient.rotationApplies(radians, pivot) else { return self }
        let (sin, cos) = (sinf(radians), cosf(radians))
        let rot = { (p: Vec2) in ShapeGradient.rotatePoint(p, pivot: pivot, sin: sin, cos: cos) }
        return mapGeometry(rot, triangles: storage.triangles)
    }

    /// Reuse the triangulation, reversing winding and its edge coverage mask
    /// when the coordinate system is reflected.
    public func transformed(_ matrix: Affine2) -> Area {
        if isEmpty || matrix.isIdentity { return self }
        let det = matrix.determinant
        guard matrix.isFinite, det.isFinite, abs(det) > 1e-12 else { return Area(Path(), rule: rule) }
        var triangles = storage.triangles
        if det < 0 {
            for index in triangles.indices {
                let mask = triangles[index].aaMask
                triangles[index].indices.swapAt(1, 2)
                triangles[index].aaMask = (mask & 2) | ((mask & 1) << 2) | ((mask & 4) >> 2)
            }
        }
        return mapGeometry(matrix.transformPoint, triangles: triangles)
    }

    public func transformed(_ values: [Float]) -> Area {
        guard values.count == 6 else { return Area(Path(), rule: rule) }
        return transformed(Affine2(values[0], values[1], values[2], values[3], values[4], values[5]))
    }

    private func mapGeometry(_ transform: (Vec2) -> Vec2, triangles: [ShapeTriangulate.Triangle]) -> Area {
        let contours = storage.contours.map { $0.map(transform) }
        var bounds: [Float]? = nil
        for p in contours.joined() where p.x.isFinite && p.y.isFinite {
            if let b = bounds {
                bounds = [min(b[0], p.x), min(b[1], p.y), max(b[2], p.x), max(b[3], p.y)]
            } else {
                bounds = [p.x, p.y, p.x, p.y]
            }
        }
        var result = Area(storage: Storage(
            contours: contours,
            rule: storage.rule,
            bounds: bounds,
            vertices: storage.vertices.map(transform),
            triangles: triangles
        ))
        result.antiAliased = antiAliased
        return result
    }

    public func rotated(_ radians: Float, pivot: [Float]) -> Area {
        rotated(radians, pivot: Vec2(pivot.count > 0 ? pivot[0] : .nan, pivot.count > 1 ? pivot[1] : .nan))
    }

    private init(storage: Storage) {
        self.storage = storage
    }

    /// Whether `self` and `other` share one underlying triangulation (`Area::shares`).
    public func shares(_ other: Area) -> Bool {
        storage === other.storage
    }

    public static func == (lhs: Area, rhs: Area) -> Bool {
        lhs.shares(rhs) || (lhs.antiAliased == rhs.antiAliased && lhs.storage.rule == rhs.storage.rule && lhs.storage.contours == rhs.storage.contours)
    }
}
