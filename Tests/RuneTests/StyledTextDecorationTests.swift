import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Styled text lines", .serialized)
struct StyledTextDecorationTests {
    @Test("Authored geometry is hashable, chainable and rejects invalid stroke metrics")
    func builders() {
        let base = TextDecoration.underline(0..<7)
        #expect(base.line == .underline && base.style == .solid)
        #expect(base.thickness(-1).offset(.nan) == base)
        #expect(base.thickness(.infinity).offset(-.infinity) == base)
        let line = base.wavy().thickness(2.5).offset(-3).color(.white)
        #expect(line.style == .wavy && line.thickness == 2.5 && line.offset == -3)
        #expect(Set([base, line, base]).count == 2)
        #expect(line.withRange(-5..<4).range == 0..<4)
        #expect(line.withRange(0..<4).color == .white)
    }

    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    @Test("Overlines keep the face ascent after an owned layout sheds the paragraph")
    func releasedParagraph() throws {
        let system = TextSystem()
        var shape = system.shape(text: "OVER", style: TextStyle(size: 12).lh(15),
                                 maxWidth: nil, pixelScale: 2, emitGlyphs: false)
        let face = try #require(shape.highlightFaces.first)
        let baseline = try #require(shape.lineBaselinesPx.first)
        shape.desktopParagraph = nil
        let lines = system.styledDecorations(in: shape, spans: nil, decorations: [.overline(0..<4)],
                                             defaultColor: .white, fontSize: 12, scale: 2, origin: Vec2(0, 40))
        let stroke = try #require(lines.first)
        #expect(stroke.deco.rect.y == (40 + baseline - face.ascent).rounded())
    }
    #endif

    @Test("Four line patterns share the shape and the double stroke emits an independent pair")
    func patterns() throws {
        let system = TextSystem()
        let spans = [TextSpan("école", color: .white), TextSpan(" !", color: .black)]
        let shaped = system.shape(text: "", spans: spans, style: TextStyle(size: 16).lh(24), maxWidth: nil,
                                  pixelScale: 2, emitGlyphs: false)
        let base = TextDecoration.underline(0..<6).thickness(1)
        let count = system.shapedCount
        let lines = system.styledDecorations(
            in: shaped, spans: spans,
            decorations: [base, base.double(), base.dotted(), base.dashed(), base.wavy().offset(3), base.color(.transparent)],
            defaultColor: .black, fontSize: 16, scale: 2, origin: Vec2(2, 3)
        )
        try #require(lines.count == 6)
        #expect(lines.allSatisfy { $0.deco.color == .white && $0.line == 0 && $0.byte == 5 })
        #expect(lines[0].deco.rect.w == 2 && lines[1].deco.rect.w == 2)
        #expect(lines[2].deco.rect.y - lines[1].deco.rect.y == 4)
        #expect(lines[3].pattern?.uv == SIMD4(4, 0, 1, 1))
        #expect(lines[4].pattern?.uv == SIMD4(10, 6, 0, 2))
        #expect(lines[5].pattern?.uv == SIMD4(12, 2, 0, 3))
        #expect(lines[5].deco.rect.w == 6 && lines[5].deco.rect.y - lines[0].deco.rect.y == 6)
        #expect(system.shapedCount == count)
    }

    @Test("Visual lines, not newline selection cells, determine range fragments")
    func lineGeometry() throws {
        let system = TextSystem()
        let string = "café\nمرحبا\nnorth"
        let layout = system.shape(text: string, style: TextStyle(size: 16).lh(24), maxWidth: nil,
                                  pixelScale: 1, emitGlyphs: false)
        let range = 0..<string.utf8.count
        let styles = [TextDecoration.overline(range), .strikethrough(range), .underline(range)]
        let fragments = system.styledDecorations(in: layout, spans: nil, decorations: styles,
                                                 defaultColor: .white, fontSize: 16, scale: 1, origin: .zero)
        let visible = system.styledDecorations(in: layout, lines: 1..<2, spans: nil, decorations: styles,
                                              defaultColor: .white, fontSize: 16, scale: 1, origin: .zero)
        try #require(visible.count == 3)
        #expect(fragments.filter { $0.line == 1 } == visible)
        #expect(Set(fragments.map(\.line)) == Set([0, 1, 2]))
        #expect(visible[0].deco.rect.y < visible[1].deco.rect.y)
        #expect(visible[1].deco.rect.y < visible[2].deco.rect.y)
        #expect(visible.allSatisfy { $0.deco.rect.z > 0 && $0.byte == UInt32("café\nمرحبا".utf8.count - 1) })
    }

    @Test @MainActor func runtimeLines() throws {
        let red = Color.srgb(1, 0, 0)
        let label = Runtime(state: (), viewport: Vec2(180, 60), pixelScale: 2) { _, _ in
            text("north").font(TextStyle(size: 16).lh(28)).size(160, 50)
                .textDecoration(.underline(0..<5).dotted().thickness(1.5).color(red))
                .textDecoration(.overline(0..<5).dashed())
                .textDecoration(.strikethrough(0..<5).wavy())
        }
        let frame = label.renderFrame(at: 0)
        let patterns = frame.instances.filter { $0.params.y == KIND_DASHED }
        try #require(patterns.count == 3)
        #expect(patterns.map(\.uv.w) == [1, 2, 3])
        #expect(patterns[0].params.x == 3 && patterns[0].uv.x == 6)
        #expect(patterns[0].fill.x > 0.99 && patterns[0].fill.y == 0)
        #expect(frame.instances.count == frame.marks.count)

        struct State { var value = TextEdit("école") }
        let field = Runtime(state: State(), viewport: Vec2(160, 40), pixelScale: 1) { _, _ in
            textInput(key: "entry", \State.value).size(160, 40).font(TextStyle(size: 16).lh(24))
                .textDecoration(.underline(0..<6).wavy().color(red))
        }
        #expect(field.renderFrame(at: 0).instances.contains { $0.params.y == KIND_DASHED && $0.uv.w == 3 })
    }

    @Test("CPU and GPU analytic lines preserve their phase, AA and clip")
    func readback() throws {
        let data: [(Float, Float, Float, SIMD4<Float>)] = [
            (1, 1, 1, [2,0,0.5,1]), (4, 1, 1, [5,3,0,2]),
            (7, 3, 1, [6,1,0,3]), (11, 0.5, 0.5, [3.5,2,0,2])
        ]
        let instances = data.map { y, h, w, uv in
            RenderInstance(rect: [0, y, 48, h], fill: [1,0,0,1], params: [w, KIND_DASHED, 0, 1],
                           uv: uv, clip: [0, 0, 40, 12])
        }
        let frame = RenderFrame(width: 50, height: 12, srgbBlend: true, clearColor: [0,0,0,1], instances: instances)
        var target = CpuBootTarget(width: 50, height: 12)
        _ = try CpuBoot.paint(.init(frame: frame), into: &target, threads: 1)
        let pixels = target.toRGBA8Tight()
        let probes: [(Int, Int, UInt8)] = [(0,1,255),(1,1,0),(2,1,255),(2,4,255),(3,4,0),(5,4,255),
                                           (1,9,255),(1,7,0),(4,7,255),(4,9,0),(0,11,128),(2,11,0),(42,1,0)]
        for (x, y, c) in probes {
            #expect(abs(Int(pixels[4 * (y * 50 + x)]) - Int(c)) <= 1)
        }
        #if os(Linux) || canImport(Metal)
        let gpu = try OffscreenGPURenderer()
        let image = try gpu.renderOffscreen(frame)
        let deltas = stride(from: 0, to: pixels.count, by: 4).map { abs(Int(pixels[$0]) - Int(image.rgba[$0])) }
        #expect((deltas.max() ?? 0) <= 2)
        #endif
    }
}
