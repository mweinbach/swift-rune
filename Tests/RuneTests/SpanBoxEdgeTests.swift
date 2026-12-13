import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Inline span box geometry and paint")
struct SpanBoxEdgeTests {
    private let ink = Color.rgba8(255, 0, 0)
    private let style = TextStyle(size: 14, lineHeight: 22)

    @Test("Native and reference inspection include pill and span-box advances")
    func inspectedInlineGeometry() throws {
        struct Model { var field = TextEdit("").rich(true) }
        var model = Model()
        model.field.insertPill(id: "tag", label: "Mail")
        let pill = PillStyle().padX(16)
        for native in [false, true] {
            let rt = Runtime(state: model, viewport: Vec2(480, 320), pixelScale: 2) { _, _ in
                col().wFull()
                    .child(text("Mail").key("plain").font(self.style))
                    .child(text("Mail").key("pill").font(self.style).pill(0..<4, pill))
                    .child(text("Mail").key("box").font(self.style).spanBox(0..<4, SpanBox.new().padX(10, 20)))
                    .child(textInput(key: "field", \Model.field).label("Field").font(self.style)
                        .wFull().h(50).pillStyle { _ in pill })
            }
            if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
            let plain = try #require(rt.element(byKey: "plain")?.textSize?.first)
            for key in ["pill", "box", "field"] {
                let node = try #require(rt.flatNodes.first { $0.key == key })
                let measured = try #require(rt.nodeTextLayouts[node.nodeId]?.box.shaped.size)
                let reported = try #require(rt.element(byKey: key)?.textSize)
                #expect(reported == [measured.x, measured.y])
                #expect(measured.x >= plain + 29)
            }
        }
    }

    @Test(arguments: [Float(1), 1.5, 2])
    func separateChipSpacersAndLabelHeight(scale: Float) throws {
        let system = TextSystem()
        let pill = PillChip(0..<4, style: PillStyle().padX(2.35).marginX(0))
        let font = TextStyle(size: 14, lineHeight: 52)
        let plain = system.shape(text: "Mail", style: font, maxWidth: nil, pixelScale: scale)
        let tagged = system.shape(text: "Mail", pills: [pill], style: font, maxWidth: nil, pixelScale: scale)
        let rect = try #require(tagged.pillChips.first).rect * scale
        let room = tagged.lastLineAdvancePx - plain.lastLineAdvancePx
        #expect(abs(room - 2 * (2.35 * scale).rounded()) < 0.1)
        for index in 0..<4 { #expect(abs(rect[index] - rect[index].rounded()) < 0.001) }
        #expect(rect.w > 10 * scale && rect.w < 32 * scale)
        #expect(rect.y > 0 && rect.y + rect.w < font.resolvedLineHeight * scale)
    }

    @Test(arguments: [true, false])
    func adjacentSpansOwnOnlyTheirOwnPadding(emit: Bool) throws {
        var font = style
        let a = SpanBoxRun(0..<3, style: SpanBox().bg(ink).padX(4.2, 7.3))
        let b = SpanBoxRun(3..<6, style: SpanBox().bg(.black).padX(2.3, 5.2))
        font.spanBoxSpacers = [a, b]
        let system = TextSystem()
        let shape = system.shape(text: "abcDEF", style: font, maxWidth: nil, pixelScale: 2, emitGlyphs: emit)
        #expect(shape.spanBoxPaddingWidthPx == 8 + 15 + 5 + 10)
        let boxes = BoxDecorations.spanBoxDecorations(in: shape, textSystem: system,
            spanBoxes: [a, b], fontSize: font.size, scale: 2).map(\.deco.rect)
        try #require(boxes.count == 2)
        #expect(boxes[0].x == 0)
        #expect(boxes[0].x + boxes[0].z == boxes[1].x)
        #expect(abs(boxes[1].x + boxes[1].z - shape.lastLineAdvancePx) <= 0.51)
    }

    private func paint(
        _ string: String, _ box: SpanBox, range: Range<Int>? = nil, scale: Float = 1
    ) -> [PaintedDeco] {
        let system = TextSystem()
        let shape = system.shape(text: string, style: style, maxWidth: nil,
                                 pixelScale: scale, emitGlyphs: false)
        return BoxDecorations.spanBoxDecorations(in: shape, textSystem: system,
            spanBoxes: [SpanBoxRun(range ?? 0..<string.utf8.count, style: box)],
            fontSize: style.size, scale: scale)
    }

    @Test func verticalPadsScaleAndPreserveArchives() throws {
        let base = SpanBox().bg(ink).pad(2, 4).radius(3)
        let zero = try #require(paint("sample", base.vpad(0), scale: 2).first)
        let legacy = try #require(paint("sample", base, scale: 2).first)
        let padded = try #require(paint("sample", base.padY(3, 1), scale: 2).first)
        #expect(legacy == paint("sample", base.vpad(1), scale: 2).first)
        #expect(legacy.deco.rect == zero.deco.rect + SIMD4(0, -2, 0, 4))
        #expect(padded.deco.rect == zero.deco.rect + SIMD4(0, -6, 0, 8))
        #expect(padded.ringSides == nil && padded.line == 0 && padded.byte == 5)
        let source = #"{"padLeft":2,"padRight":4,"corners":[3,3,3,3],"borderWidth":0}"#
        let restored = try JSONDecoder().decode(SpanBox.self, from: Data(source.utf8))
        #expect(restored.bg(ink) == base)
        let open = base.vpad(3).withOpenEdges(start: true, end: false)
        let roundTripped = try JSONDecoder().decode(SpanBox.self, from: JSONEncoder().encode(open))
        #expect(roundTripped == open)
        let chained = open.withOpenEdges(start: false, end: true)
        #expect(chained.isOpenStart && chained.isOpenEnd)
        let invalid = base.padY(.nan, -.infinity).padX(-5, .infinity)
            .border(ink, width: .nan).radius(-2)
        #expect(invalid.padTop == 0 && invalid.padBottom == 0)
        #expect(invalid.padLeft == 0 && invalid.padRight == 0)
        #expect(invalid.borderColor == nil && invalid.corners == [0, 0, 0, 0])
    }

    @Test func wrappedBordersOmitOnlyTheOpenEdges() throws {
        let style = SpanBox().bg(ink).border(.black, width: 2).radius(4).pad(1)
        let complete = try #require(paint("one", style).first)
        #expect(complete.ringSides == nil)
        #expect(complete.corners == [4, 4, 4, 4])
        for input in ["one\ntwo", "one\ntwo\nthree"] {
            let boxes = paint(input, style)
            let count = input.split(separator: "\n").count
            try #require(boxes.count == count)
            #expect(boxes.map(\.line) == (0..<count).map(UInt32.init))
            #expect(boxes.first?.ringSides == SIMD4(2, 0, 2, 2))
            #expect(boxes.first?.corners == [4, 0, 0, 4])
            #expect(boxes.last?.ringSides == SIMD4(2, 2, 2, 0))
            #expect(boxes.last?.corners == [0, 4, 4, 0])
            #expect(boxes.last?.byte == UInt32(input.utf8.count - 1))
            if count == 3 {
                #expect(boxes[1].ringSides == SIMD4(2, 0, 2, 0))
                #expect(boxes[1].corners == [0, 0, 0, 0])
            }
        }
    }

    @Test func embeddedRightToLeftSpanMirrorsTheOuterEdges() throws {
        let prefix = "ltr "
        let phrase = "שלום 123 עולם"
        let input = prefix + phrase + " suffix"
        let bytes = prefix.utf8.count..<(prefix.utf8.count + phrase.utf8.count)
        let style = SpanBox().bg(ink).border(.black, width: 2).radius(3)
        let opened = paint(input, style.withOpenEdges(start: true, end: false), range: bytes)
        try #require(!opened.isEmpty)
        #expect(opened.contains { $0.ringSides == SIMD4(2, 0, 2, 2) })
        #expect(!opened.contains { $0.ringSides?.y == 2 })
    }

    @Test(arguments: [false, true]) func referenceNativeAndSnapshotShareFragments(srgb: Bool) throws {
        let input = "first\nmiddle\nlast"
        let box = SpanBox().bg(ink).pad(3, 5).padY(2, 4).radius(3).border(.black, width: 2)
        let rt = Runtime(state: (), viewport: Vec2(220, 150), pixelScale: 1) { _, _ in
            col().sizeFull().p(12).child(text(input).key("words").size(190, 115)
                .font(style).wrap().spanBox(0..<input.utf8.count, box))
        }
        rt.srgbBlend = srgb
        let paint = premulSIMD4(ink, srgb: srgb)
        let reference = rt.frame(at: 0).primitives.filter { $0.fill == paint }
        let native = rt.renderFrame(at: 0.01).instances.filter { $0.fill == paint }
        try #require(reference.count == 3 && native.count == 3)
        #expect(reference.map(\.rect) == native.map(\.rect))
        let snapshot = rt.frameSnapshot(at: 0.02).snapshot
        let fills = snapshot.commands.compactMap { command -> SIMD4<Float>? in
            if case .fill(let fill) = command, fill.role == "span_background" { return fill.shape.rect }
            return nil
        }
        let widths = snapshot.commands.compactMap { command -> SIMD4<Float>? in
            if case .border(let border) = command { return border.widths }
            return nil
        }
        #expect(fills == reference.map(\.rect))
        #expect(widths == [SIMD4(2, 0, 2, 2), SIMD4(2, 0, 2, 0), SIMD4(2, 2, 2, 0)])
    }
}
