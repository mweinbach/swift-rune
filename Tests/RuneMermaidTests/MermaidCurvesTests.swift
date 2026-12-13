import Testing
@testable import Rune
@testable import RuneMermaid

@Suite("Mermaid analytic node fills")
struct MermaidCurvesTests {
    private let basic = "flowchart LR\n  A[(DB)] --> B([Run])\n"

    private static func paths(_ piece: ScenePiece) -> [DiagramPathSpec] {
        piece.shapes.flatMap(\.ops).compactMap {
            if case .fillDiagram(let spec, _, _, _) = $0 { return spec }
            return nil
        }
    }

    private func scene(_ source: String, _ style: DiagramStyle) throws -> MermaidScene {
        try tryPrepareDrawing(source, style: style, hover: .off, color: style.text).get().shared.scene
    }

    @Test func preservedShapesCompileWithinNodeBounds() throws {
        let style = DiagramStyle.neutral(dark: false)
        let label = measureText("Service", font: style.font)
        let center = Vec2(120, 90)
        let budget = PathBudget.default
        let shapes: [NodeShape] = [
            .rect, .round, .stadium, .subroutine, .cylinder, .linedCylinder, .hCylinder, .circle, .doubleCircle,
            .smallCircle, .filledCircle, .framedCircle, .crossedCircle, .diamond, .hexagon, .asymmetric, .leanRight,
            .leanLeft, .trapBottom, .trapTop, .card, .note, .notchedPentagon, .slopedRect, .delay, .curvedTrapezoid,
            .bowRect, .dividedRect, .linedRect, .windowPane, .taggedRect, .stackedRect, .triangle, .flippedTriangle,
            .fork, .bolt,
        ]
        for shape in shapes {
            let size = ShapeRenderer.nodeSize(shape, labelSize: label.size)
            let path = try #require(CanvasPath.nodeFill(shape, center: center, size: size), "\(shape)")
            let result = compileDiagramPath(path.spec, transform: .uniform2D(scale: 1), budget: budget)
            guard case .success(let compiled) = result else {
                Issue.record("Failed to compile \(shape) with \(result)")
                continue
            }
            #expect(compiled.stats.bandCount >= 1)
            #expect(compiled.stats.maxCurvesInBand <= budget.maxCurvesPerBand)
            let bounds = try #require(path.spec.bounds)
            #expect(path.origin.x + bounds.left >= center.x - size.x * 0.5 - 0.1, "\(shape)")
            #expect(path.origin.x + bounds.right <= center.x + size.x * 0.5 + 0.1, "\(shape)")
            #expect(path.origin.y + bounds.top >= center.y - size.y * 0.5 - 0.1, "\(shape)")
            #expect(path.origin.y + bounds.bottom <= center.y + size.y * 0.5 + 0.1, "\(shape)")
        }
        #expect(CanvasPath.nodeFill(.hourglass, center: center, size: Vec2(32, 32)) == nil)
        let hourglass = DiagramPathSpec.polygon([
            .zero, Vec2(32, 0), Vec2(16, 16), Vec2(32, 32), Vec2(0, 32), Vec2(16, 16),
        ])
        #expect(compileDiagramPath(hourglass, transform: .uniform2D(scale: 1)) == .failure(.selfIntersecting))
    }

    @Test func optInPreservesCurvesAndNativeLabels() throws {
        let source = """
        flowchart LR
          DB[(Store)] --> P([Pill]) --> C((Ring)) --> D{Gate} --> S[[Sub]]
          T@{ shape: curv-trap, label: "Display" }
          S --> T
        """
        let regular = DiagramStyle.neutral(dark: false)
        let sampled = try scene(source, regular)
        #expect(sampled.pieces.allSatisfy { !$0.analytic && Self.paths($0).isEmpty })
        let analytic = regular.analyticFills(true)
        let limited = analytic.pathBudget(.default.withMaxCurvesPerBand(8))
        #expect(regular.hashValue != analytic.hashValue)
        #expect(analytic.hashValue != limited.hashValue)
        let s = try scene(source, analytic)
        func piece(_ key: String) throws -> ScenePiece {
            try #require(s.pieces.first { $0.key == key }, "\(key)")
        }
        let db = try piece("n:DB")
        #expect(db.analytic)
        #expect(db.shapes.allSatisfy { $0.viewBox == nil })
        let dbPaths = Self.paths(db)
        #expect(dbPaths.count == 2)
        func hasCubic(_ path: DiagramPathSpec) -> Bool {
            path.commands.contains { if case .cubicTo = $0 { true } else { false } }
        }
        #expect(dbPaths.allSatisfy(hasCubic))
        for id in ["n:P", "n:C", "n:S"] {
            let node = try piece(id)
            #expect(Self.paths(node).contains(where: hasCubic), "\(id)")
        }
        let trap = try piece("n:T")
        #expect(Self.paths(trap).flatMap(\.commands).contains { if case .quadTo = $0 { true } else { false } })
        let diamond = try piece("n:D")
        #expect(!Self.paths(diamond).isEmpty)
        let labels = Set(s.labels.map(\.text))
        let keys = Set(s.labelKeys.map(\.key))
        #expect(labels.isSuperset(of: ["Store", "Pill", "Ring", "Gate", "Sub", "Display"]))
        #expect(keys.isSuperset(of: ["n:DB.t0", "n:P.t0", "n:C.t0", "n:D.t0", "n:S.t0", "n:T.t0"]))
        #expect(s.labelKeys.map(\.key) == sampled.labelKeys.map(\.key))
        #expect(s.labels.map(\.at) == sampled.labels.map(\.at))
        let tiny = try scene(source, limited)
        let recorded = tiny.pieces.flatMap(\.shapes).flatMap(\.ops).compactMap { op -> PathBudget? in
            if case .fillDiagram(_, _, _, let budget) = op { return budget }
            return nil
        }
        #expect(!recorded.isEmpty && recorded.allSatisfy { $0 == limited.pathBudget })
    }

    @Test func cylindersShareKeysAcrossPlacementAndInk() throws {
        let source = """
        flowchart LR
          A[(DB)] --> B[(DB)]
          style A fill:#ff4444
          style B fill:#4444ff
        """
        let s = try scene(source, .neutral(dark: false).analyticFills(true))
        let a = try #require(s.pieces.first { $0.key == "n:A" })
        let b = try #require(s.pieces.first { $0.key == "n:B" })
        #expect(a.at != b.at)
        #expect(a.shapes.first?.style != b.shapes.first?.style)
        #expect(Self.paths(a).count == 2)
        #expect(Self.paths(a).map { $0.key() } == Self.paths(b).map { $0.key() })
    }

    @Test func zoomReusesGeometryThenFallsBackAtProjectedAreaLimit() throws {
        struct Pose { var dx: Float = 0, dy: Float = 0, scale: Float = 1 }
        let style = DiagramStyle.neutral(dark: false)
            .analyticFills(true)
            .pathBudget(.default.withMaxProjectedAreaPx(40_000))
        let drawing: MermaidDrawing<Pose> = try #require(renderDrawing(basic, style: style, hover: .off, color: style.text))
        let rt = Runtime(state: Pose(), viewport: Vec2(1200, 800), pixelScale: 1) { pose, _ in
            el().sizeFull().child(
                drawing.el.absolute(x: 0, y: 0).offset(pose.dx, pose.dy).origin(0, 0).scale(pose.scale).instantChanges()
            )
        }
        func outlines(_ frame: RenderFrame) -> [RenderInstance] {
            frame.instances.filter { $0.params.y == KIND_GLYPH && $0.radii.w > 0 }
        }
        let first = rt.renderFrame(at: 0)
        let count = outlines(first).count
        #expect(count >= 3)
        let cacheCount = rt.textSystem.glyphAtlas.withOutlineStore { $0.diagramCache.count }
        #expect(cacheCount >= 3)
        let keys = Set(rt.elements().compactMap(\.key))
        #expect(keys.isSuperset(of: ["n:A.t0", "n:B.t0"]))
        rt.update(at: 0.01) { state, tx in
            state = Pose(dx: 24, dy: 12, scale: 2)
            tx.instant()
        }
        let twice = rt.renderFrame(at: 0.016)
        #expect(rt.textSystem.glyphAtlas.withOutlineStore { $0.diagramCache.count } == cacheCount)
        #expect(outlines(twice).contains { abs($0.radii.z - 2) < 0.001 })
        let triangles = twice.instances.filter { $0.params.y == KIND_TRIANGLE }.count
        rt.update(at: 0.02) { state, tx in
            state = Pose(scale: 5)
            tx.instant()
        }
        let oversized = rt.renderFrame(at: 0.032)
        #expect(outlines(oversized).count < count)
        #expect(oversized.instances.filter { $0.params.y == KIND_TRIANGLE }.count > triangles)
    }

    @Test func fitShrinkKeepsBorderWidthInPoints() throws {
        let s = try scene(basic, .neutral(dark: false).analyticFills(true))
        let piece = try #require(s.pieces.first { $0.key == "n:A" })
        #expect(piece.analytic)
        let rt = Runtime(state: (), viewport: Vec2(400, 400), pixelScale: 1) { _, _ in
            el().sizeFull().child(piece.el(streaming: false, scale: 0.75))
        }
        let frame = rt.renderFrame(at: 0)
        let segments = frame.instances.filter { $0.params.y == KIND_SEGMENT }
        #expect(!segments.isEmpty)
        #expect(segments.allSatisfy { abs($0.params.x - 0.5) < 0.001 })
    }

    @Test func appendingCanvasRebasesOnlyEligibleFills() throws {
        var base = Canvas()
        let points = [Vec2.zero, Vec2(20, 0), Vec2(10, 10)]
        base.fill(points, color: .black)
        var nested = Canvas()
        let path = CanvasPath(origin: Vec2(8, 5), spec: .polygon(points))
        nested.fill([], color: .black, path: path)
        #expect(nested.opPaths.isEmpty)
        nested.fill(points, color: .white, path: path)
        base.append(nested)
        #expect(Array(base.opPaths.keys) == [1])
        #expect(base.opPaths[1]?.spec == path.spec)
        let (pieces, _) = PartSplitter.split(canvas: base, analytic: .default) { $0 }
        #expect(pieces.count == 2)
        #expect(pieces.map(\.analytic) == [false, true])
        let local = try #require(pieces.last)
        #expect(local.size == Vec2(28, 15))
    }
}
