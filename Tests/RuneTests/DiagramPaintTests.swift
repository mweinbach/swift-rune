import RuneMotion
import Testing
@testable import Rune

@Suite("Diagram fills share the text outline atlas")
struct DiagramPaintTests {
    static let red = Color(r: 1, g: 0, b: 0, a: 1)
    static let blue = Color(r: 0, g: 0, b: 1, a: 1)
    static let disk = DiagramPathSpec.ellipse(center: Vec2(20, 20), rx: 18, ry: 18)

    private func outlines(_ frame: RenderFrame) -> [RenderInstance] {
        frame.instances.filter { $0.params.y == KIND_GLYPH && $0.radii.w > 0 }
    }

    private func triangles(_ frame: RenderFrame) -> [RenderInstance] {
        frame.instances.filter { $0.params.y == KIND_TRIANGLE }
    }

    private func cpu(_ frame: RenderFrame) throws -> [UInt8] {
        let scene = CpuBootScene(frame: frame)
        #expect(scene.needsGpu() == nil)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        return target.toRGBA8Tight()
    }

    private func rgba(_ data: [UInt8], _ frame: RenderFrame, _ x: Int, _ y: Int) -> [UInt8] {
        let i = (y * Int(frame.width) + x) * 4
        return Array(data[i..<(i + 4)])
    }

    @Test func shapeGeometryTrimRotationAndExport() throws {
        let spec = DiagramPathSpec.roundedRect([0, 0, 40, 20], radius: 5)
        let offset = Vec2(30, 15)
        let shape = Shape().fillDiagramPathAt(spec, offset: offset, color: Self.red)
        #expect(shape.pieceCount == 1)
        #expect(!shape.overlaps)
        #expect(shape.style == .fill(Self.red))
        #expect(shape.path.commands == spec.translated(offset).commands)
        #expect(shape.fillDiagramPath(.polygon([]), color: .white) == shape)
        guard case let .fillDiagram(faded, value, ink, budget)? = shape.drawn(0.5).ops.first else {
            Issue.record("Missing faded diagram operation")
            return
        }
        #expect(budget == nil)
        #expect(faded == spec)
        #expect(value == offset)
        #expect(abs(ink.a - 0.5) < 0.00001)
        let rotated = shape.rotated(.pi / 2, pivot: offset)
        guard case let .fillDiagram(path, origin, _, _)? = rotated.ops.first else {
            Issue.record("Missing rotated diagram operation")
            return
        }
        let bounds = try #require(path.bounds)
        #expect(abs(bounds.width - 20) < 0.001 && abs(bounds.height - 40) < 0.001)
        #expect(origin == offset)
        let svg = HTMLCSSExporter.svg(shape, size: (100, 100))
        #expect(svg.contains("M35,15L65,15C"))
        #expect(svg.contains("Z\""))
        #expect(!svg.contains("<polygon"))
    }

    @Test func oneAnalyticInstancePansAndZoomsWithoutReupload() throws {
        struct Pose { var x: Float = 0, y: Float = 0, scale: Float = 1 }
        let rt = Runtime(state: Pose(), viewport: Vec2(240, 240), pixelScale: 1) { pose, _ in
            let shape = Shape().fillDiagramPath(Self.disk, color: Self.red)
            return el().sizeFull().bg(.black).child(
                canvas(shape).key("dot").absolute(x: 10, y: 10).offset(pose.x, pose.y).size(40, 40)
                    .origin(0, 0).scale(pose.scale).instantChanges()
            )
        }
        let first = rt.renderFrame(at: 0)
        #expect(outlines(first).count == 1)
        #expect(triangles(first).isEmpty)
        let item = try #require(outlines(first).first)
        #expect(item.border.x >= 1)
        #expect(item.border.w == 0)
        #expect(first.outlines != nil)
        let data = try cpu(first)
        #expect(rgba(data, first, 30, 30) == [255, 0, 0, 255])
        #expect(rgba(data, first, 4, 4) == [0, 0, 0, 255])
        rt.update(at: 0.01) { state, tx in
            state = Pose(x: 40, y: 30, scale: 3)
            tx.instant()
        }
        let next = rt.renderFrame(at: 0.016)
        let zoom = try #require(outlines(next).first)
        #expect(outlines(next).count == 1)
        #expect(zoom.border.x == item.border.x)
        #expect(abs(zoom.radii.z - 3) < 0.0001)
        let pixels = try cpu(next)
        #expect(rgba(pixels, next, 110, 100) == [255, 0, 0, 255])
        #expect(rgba(pixels, next, 30, 30) == [0, 0, 0, 255])
        #expect(first.outlines?.usedTexels == next.outlines?.usedTexels)
    }

    @Test func repeatedPlacementsAndDifferentColorsUseOneAtlasRecord() throws {
        let pill = DiagramPathSpec.roundedRect([0, 0, 60, 24], radius: 12)
        let shape = Shape().fillDiagramPathAt(pill, offset: Vec2(10, 10), color: Self.red)
            .fillDiagramPathAt(pill, offset: Vec2(90, 40), color: Self.blue)
        let rt = Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            canvas(shape).sizeFull()
        }
        let frame = rt.renderFrame(at: 0)
        let instances = outlines(frame)
        try #require(instances.count == 2)
        #expect(instances[0].border.x == instances[1].border.x)
        #expect(instances[0].fill != instances[1].fill)
        #expect(triangles(frame).isEmpty)
        let pixels = try cpu(frame)
        #expect(rgba(pixels, frame, 30, 22) == [255, 0, 0, 255])
        #expect(rgba(pixels, frame, 120, 52) == [0, 0, 255, 255])
        let cache = rt.textSystem.glyphAtlas.withOutlineStore { $0.diagramCache }
        #expect(cache.count == 1)
        #expect(cache.hits == 1)
    }

    @Test func rejectedPathsUseTheSharedTriangulator() throws {
        let disk = Self.disk
        let shapes = [
            Shape().fillDiagramPath(disk.withFillRule(.evenOdd), color: Self.red),
            Shape().fillDiagramPath(disk.withStroked(true), color: Self.red),
            Shape().fillDiagramPath(disk.withPaintKind(.gradient), color: Self.red),
            Shape().fillDiagramPath(disk.withClipOrMask(true), color: Self.red),
            Shape().fillDiagramPathWithBudget(disk, color: Self.red, budget: .default.withMaxTotalCurves(1)),
            Shape().fillDiagramPathWithBudget(disk, color: Self.red, budget: .default.withMaxProjectedAreaPx(5)),
            Shape().fillDiagramPath(disk, color: Self.red).viewBox(40, 30),
            Shape().fillDiagramPath(DiagramPathSpec([.moveTo(Vec2(2, 2)), .lineTo(Vec2(38, 2)),
                                                    .lineTo(Vec2(20, 38))]), color: Self.red),
        ]
        for shape in shapes {
            let rt = Runtime(state: (), viewport: Vec2(60, 60), pixelScale: 1) { _, _ in canvas(shape).sizeFull() }
            let frame = rt.renderFrame(at: 0)
            #expect(outlines(frame).isEmpty)
            #expect(!triangles(frame).isEmpty)
            #expect(rt.textSystem.glyphAtlas.withOutlineStore { $0.diagramTexelsUsed == 0 })
        }
        let crisp = Shape().fillDiagramPath(disk.withAntiAlias(false), color: Self.red)
        let runtime = Runtime(state: (), viewport: Vec2(40, 40), pixelScale: 1) { _, _ in canvas(crisp).sizeFull() }
        let frame = runtime.renderFrame(at: 0)
        #expect(!triangles(frame).isEmpty)
        #expect(triangles(frame).allSatisfy { $0.params.x == 0 })
    }

    @Test func storeAndRendererAvailabilityAndInvalidOffsets() {
        let shape = Shape().fillDiagramPath(Self.disk, color: Self.red)
        let rt = Runtime(state: (), viewport: Vec2(60, 60), pixelScale: 1) { _, _ in canvas(shape).sizeFull() }
        rt.textSystem.glyphAtlas.withOutlineStore { $0.setSupport(.unavailable) }
        let frame = rt.renderFrame(at: 0)
        #expect(outlines(frame).isEmpty)
        #expect(!triangles(frame).isEmpty)
        for offset in [Vec2(.nan, 0), Vec2(1, .infinity)] {
            let bad = Shape().fillDiagramPathAt(Self.disk, offset: offset, color: Self.red)
            let test = Runtime(state: (), viewport: Vec2(60, 60), pixelScale: 1) { _, _ in canvas(bad).sizeFull() }
            let output = test.renderFrame(at: 0)
            #expect(outlines(output).isEmpty)
            #expect(triangles(output).isEmpty)
        }
    }

    @Test func speculativeSpliceCannotMutateTheOutlineAtlas() throws {
        let live = LiveShape(Shape().rect([0, 0, 40, 40], color: Self.blue))
        let rt = Runtime(state: (), viewport: Vec2(120, 80), pixelScale: 1) { _, _ in
            el().sizeFull().child(canvasLive(live).key("revision").size(40, 40))
        }
        _ = rt.renderFrame(at: 0)
        #expect(live.set(Shape().fillDiagramPath(Self.disk, color: Self.red)))
        #expect(!rt.trySpliceActiveShapes())
        #expect(rt.textSystem.glyphAtlas.withOutlineStore { $0.diagramTexelsUsed == 0 && $0.diagramCache.isEmpty })
        let next = rt.renderFrame(at: 0.016)
        #expect(outlines(next).count == 1)
        #expect(next.outlines != nil)
        #expect(rt.textSystem.glyphAtlas.withOutlineStore { $0.diagramTexelsUsed > 0 })
    }
}
