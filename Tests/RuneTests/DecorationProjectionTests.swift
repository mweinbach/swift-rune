import Testing
@testable import Rune

@Suite("Authored decoration ranges across display changes")
struct DecorationProjectionTests {
    private let red = Color.srgb(1, 0, 0)
    private let green = Color.srgb(0, 1, 0)
    private let blue = Color.srgb(0, 0, 1)

    private func painted(_ frame: RenderFrame, channel: Int) -> [RenderInstance] {
        frame.instances.filter {
            $0.fill[channel] > 0.98 && $0.fill[(channel + 1) % 3] < 0.02 && $0.fill[(channel + 2) % 3] < 0.02
        }
    }

    @Test func shiftedAndSplitPreeditsNeverDecorateSecureBytes() {
        let wave = TextDecoration.overline(2..<8).wavy().color(blue)
        let field: El<TextEdit> = textInput(key: "field", \TextEdit.self)
            .size(240, 48).font(TextStyle(size: 14).lh(20))
            .doubleUnderline(2..<8, red).doubleStrike(8..<11, green)
            .textDecoration(wave)
        var edit = TextEdit("hello world")
        edit.focused = true
        func ranges() -> [Range<Int>] { field.displayTextDecorations(edit).map(\.range) }
        #expect(ranges() == [2..<8, 8..<11, 2..<8])
        edit.setCaret(0)
        _ = edit.applyIme(.preedit("abc", cursorUTF8: 3..<3, clauses: []))
        #expect(ranges() == [5..<11, 11..<14, 5..<11])
        _ = edit.applyIme(.preedit("", cursorUTF8: nil, clauses: []))
        edit.setCaret(5)
        _ = edit.applyIme(.preedit("日", cursorUTF8: 3..<3, clauses: []))
        #expect(ranges() == [2..<5, 8..<11, 11..<14, 2..<5, 8..<11])
        #expect(field.secure().displayTextDecorations(edit).isEmpty)
        _ = edit.applyIme(.preedit("", cursorUTF8: nil, clauses: []))
        for secure in [false, true] {
            let app = Runtime(state: edit, viewport: Vec2(240, 48)) { _, _ in field.secure(secure) }
            let frame = app.renderFrame(at: 0)
            #expect(painted(frame, channel: 0).count == (secure ? 0 : 2))
            #expect(painted(frame, channel: 1).count == (secure ? 0 : 2))
            #expect(painted(frame, channel: 2).count == (secure ? 0 : 1))
        }
    }

    @Test func equalParagraphRangesAndTruncatedTails() throws {
        let label = "english\nمرحبا"
        let first = 0..<7, second = 8..<label.utf8.count
        let el: El<Void> = text(label)
            .doubleUnderline(first, red).doubleStrike(second, green)
            .textDecoration(.underline(first).dashed().color(blue))
            .textDecoration(.overline(second).dotted().color(red))
            .dirByParagraph()
        try #require(el.children.count == 2)
        #expect(el.children[0].textDecorations.map(\.range) == [first, first])
        let local = 0..<"مرحبا".utf8.count
        #expect(el.children[1].textDecorations.map(\.range) == [local, local])
        let byLine = Runtime(state: (), viewport: Vec2(240, 100)) { _, _ in
            col().child(text("first line\nsecond line").w(200).font(TextStyle(size: 14).lh(20))
                .byLine().doubleUnderline(0..<5, red).doubleStrike(11..<17, green))
        }
        let lines = byLine.renderFrame(at: 0)
        #expect(painted(lines, channel: 0).count == 2)
        #expect(painted(lines, channel: 1).count == 2)
        let cut = Runtime(state: (), viewport: Vec2(240, 100)) { _, _ in
            col().child(text("first and a very long line with hidden tail")
                .size(90, 32).font(TextStyle(size: 14).lh(20)).ellipsis()
                .doubleUnderline(0..<5, red).doubleStrike(32..<40, green))
        }
        let clipped = cut.renderFrame(at: 0)
        #expect(painted(clipped, channel: 0).count == 2)
        #expect(painted(clipped, channel: 1).isEmpty)
    }

    @Test func independentHoverTintAlongsideStyledAndDoubleLines() {
        let hover = LinkPaint().underline(green)
        #expect(hover.underline == true && hover.underlineColor == green && hover.color == nil)
        #expect(hover.underline(false).underlineColor == nil)
        #expect(LinkPaint().ring(red, width: .infinity).isEmpty)
        let app = Runtime(state: (), viewport: Vec2(240, 64)) { _, _ in
            col().child(text("hello").font(TextStyle(size: 16).lh(24))
                .link(TextLink(0..<5, id: "link").hover(hover)).onLink { _, _ in }
                .doubleUnderline(0..<5, red).textDecoration(.underline(0..<5).wavy().color(blue))
                .textCase(.uppercase).isolate(0..<5, .ltr))
        }
        let before = app.renderFrame(at: 0)
        #expect(painted(before, channel: 0).count == 2)
        app.pointerMove(to: Vec2(12, 10), at: 0.01)
        _ = app.renderFrame(at: 0.01)
        let active = app.renderFrame(at: 0.02)
        #expect(painted(active, channel: 1).count == 1)
        #expect(painted(active, channel: 0).count == 2)
        #expect(painted(active, channel: 2).first?.params.y == KIND_DASHED)
    }

    @Test(arguments: [Float(1), Float(2)])
    func styleChangesInvalidatePaintWithoutReshaping(_ scale: Float) throws {
        let app = Runtime(state: 0, viewport: Vec2(300, 60), pixelScale: scale) { step, _ in
            let label: El<Int> = text("Diagnostic squiggle test").key("diag")
                .size(260, 56).font(TextStyle(size: 14).lh(20))
            let mark = TextDecoration.underline(0..<10).wavy().color(red)
            return step == 0 ? label : label.textDecoration(step == 1 ? mark : mark.thickness(2.5).offset(3))
        }
        _ = app.renderFrame(at: 0)
        let shapes = app.textSystem.shapedCount
        app.update(at: 0.01) { step, _ in step = 1 }
        let first = try #require(painted(app.renderFrame(at: 0.01), channel: 0).first)
        #expect(app.textSystem.shapedCount == shapes)
        app.update(at: 0.02) { step, _ in step = 2 }
        let next = try #require(painted(app.renderFrame(at: 0.02), channel: 0).first)
        #expect(app.textSystem.shapedCount == shapes)
        // Thickness and offset are authored in points. The render
        // instance carries both values in physical pixels.
        #expect(abs(next.params.x - 2.5 * scale) < 0.001)
        #expect(abs(next.rect.y - first.rect.y - 3 * scale) <= 1)
    }
}
