import Testing
@testable import Rune

@Suite struct DecorationRangeBuildersTests {
    @Test func rangeAliasesComposeAndReplacingContentClearsDecorations() {
        let base: El<Void> = text("éclair").textDecoration(.overline(0..<2).dashed())
        let styled = base.overline(2..<5, .white).doubleUnderline(0..<2)
            .doubleUnderlines([(2..<5, .black), (5..<5, nil)])
        #expect(base.textDecorations == [.overline(0..<2).dashed()])
        #expect(styled.textDecorations == [
            .overline(0..<2).dashed(), .overline(2..<5).color(.white),
            .underline(0..<2).double(), .underline(2..<5).double().color(.black),
        ])
        #expect(styled.setContent("untagged").textDecorations.isEmpty)
    }

    @Test func doubleUnderlineAndOverlineEmitThreeSeparateColoredStrokes() {
        let red = Color.srgb(1, 0, 0)
        let green = Color.srgb(0, 1, 0)
        let view = Runtime(state: (), viewport: Vec2(180, 60), pixelScale: 2) { _, _ in
            text("north").font(TextStyle(size: 16).lh(28)).size(160, 50)
                .overline(0..<5, green).doubleUnderline(0..<5, red)
        }
        let frame = view.renderFrame(at: 0)
        let redLines = frame.instances.filter { $0.fill.x > 0.99 && $0.fill.y == 0 && $0.fill.z == 0 }
        let greenLines = frame.instances.filter { $0.fill.y > 0.99 && $0.fill.x == 0 && $0.fill.z == 0 }
        #expect(redLines.count == 2)
        #expect(greenLines.count == 1)
    }

    @Test func secureInputsNeverExposeAuthoredRanges() {
        struct Model { var edit = TextEdit("secret") }
        let entry: El<Model> = textInput(key: "secret", \Model.edit)
            .overline(0..<3).doubleUnderline(0..<6)
        #expect(entry.displayTextDecorations(Model().edit).count == 2)
        #expect(entry.secure().displayTextDecorations(Model().edit).isEmpty)
    }
}
