import RuneMotion

extension Shape {
    public func fillDiagramPath(_ spec: DiagramPathSpec, color: Color) -> Shape {
        fillDiagramPathAt(spec, offset: .zero, color: color)
    }

    public func fillDiagramPathWithBudget(_ spec: DiagramPathSpec, color: Color, budget: PathBudget) -> Shape {
        fillDiagramPathAt(spec, offset: .zero, color: color, budget: budget)
    }

    /// Place multiple fills at different offsets without recompiling their geometry.
    public func fillDiagramPathAt(
        _ spec: DiagramPathSpec, offset: Vec2, color: Color, budget: PathBudget = .default
    ) -> Shape {
        guard !spec.commands.isEmpty else { return self }
        return appendingOp(.fillDiagram(spec: spec, offset: offset, color: color,
                                       budget: budget == .default ? nil : budget))
    }

    var hasDiagramPath: Bool {
        ops.contains { op in
            if case .fillDiagram = op { return true }
            return false
        }
    }
}

extension Shape.Op {
    /// Legacy reference, terminal grids and unsupported renderer transforms
    /// share the compound triangulator and the same edge antialias policy.
    func triangulatedArea() -> ([Vec2], [ShapeTriangulate.Triangle], Color)? {
        switch self {
        case let .fillArea(area, color):
            let (vertices, triangles) = area.triangles()
            return (vertices, triangles, color)
        case let .fillDiagram(spec, offset, color, _):
            guard offset.x.isFinite, offset.y.isFinite else { return nil }
            let contours = spec.flattenContours()
            guard !contours.isEmpty else { return nil }
            var (vertices, triangles) = ShapeTriangulate.triangulateCompound(contours, rule: spec.fillRule)
            for index in vertices.indices {
                vertices[index].x += offset.x
                vertices[index].y += offset.y
                guard vertices[index].x.isFinite, vertices[index].y.isFinite else { return nil }
            }
            if !spec.antiAlias {
                for index in triangles.indices { triangles[index].aaMask = 0 }
            }
            return (vertices, triangles, color)
        default:
            return nil
        }
    }
}
