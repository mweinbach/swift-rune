import Testing
@testable import Rune

@Suite("Field decorations projected through concealment and preedit")
struct FieldPreeditProjectionTests {
    private let red = Color.srgb(1, 0, 0)
    private let blue = Color.srgb(0, 0, 1)
    private let green = Color.srgb(0, 1, 0)

    @Test func oneCompositionSplitsOnlyTheOverlappingRanges() throws {
        let count = 512
        let content = String(repeating: "**tok**\n", count: count)
        let hidden = (0..<count).map { ($0 * 8)..<($0 * 8 + 2) }
        let ranges = hidden.map { $0.upperBound..<($0.upperBound + 3) }
        var edit = TextEdit(content, multiline: true).withConcealed(hidden)
        edit.setCaret(ranges[256].lowerBound + 1)
        _ = edit.applyIme(.preedit("日本語", cursorUTF8: 0..<9, clauses: []))
        let before = ranges[10].lowerBound
        let after = ranges[400].lowerBound
        let marked = Array(ranges[240..<272])
        let bandRanges = Array(ranges[250..<266])
        let fills: [LineFill] = bandRanges.map { .new($0.lowerBound, $0.upperBound).bg(blue) }
        let styled = textInput(key: "field", \TextEdit.self)
            .font(TextStyle(size: 14).lh(20)).spans(ranges.map { RichSpan($0).color(red) })
            .strikes(ranges.prefix(64).map { ($0, blue) })
            .doubleStrikes(marked.map { ($0, red) })
            .doubleUnderlines(marked.map { ($0, green) })
            .overlines(marked.map { ($0, blue) })
        let field = styled.textDecorations(marked.map { .underline($0).wavy().color(red) })
            .lineFills(fills).noWrapRanges(bandRanges)
            .lineWidget(at: before, height: 20, child: el())
            .lineWidget(at: after, height: 20, child: el())
        let resolved = ElDisplayResolver.resolveInput(el: field, edit: edit)
        func map(_ range: Range<Int>) -> [Range<Int>] {
            edit.mapRangeToDisplay(range.lowerBound, range.upperBound)
        }
        var position = 0
        var ink: [Range<Int>] = []
        for span in resolved.spans ?? [] {
            let end = position + span.text.utf8.count
            if span.color == red { ink.append(position..<end) }
            position = end
        }
        #expect(ink.count == count + 1)
        #expect(ink == ranges.flatMap(map))
        #expect(position == resolved.displayString.utf8.count)
        let split = marked.flatMap(map)
        #expect(split.count == marked.count + 1)
        var expected = ranges.prefix(64).flatMap(map).map { TextDecoration.strikethrough($0).color(blue) }
        expected += split.map { TextDecoration.strikethrough($0).double().color(red) }
        expected += split.map { TextDecoration.underline($0).double().color(green) }
        expected += split.map { TextDecoration.overline($0).color(blue) }
        expected += split.map { TextDecoration.underline($0).wavy().color(red) }
        #expect(field.displayTextDecorations(edit) == expected)
        let projected = try #require(field.projectFieldLineFills(fills, edit))
        let expectedBands = try bandRanges.map { range in
            let parts = map(range)
            let first = try #require(parts.first)
            let last = try #require(parts.last)
            return first.lowerBound..<last.upperBound
        }
        #expect(projected.map { $0.start..<$0.end } == expectedBands)
        #expect(resolved.style.noWrapRanges == bandRanges.flatMap(map))
        let display = edit.displayMap()
        #expect(resolved.lineWidgets.map(\.at) == [display.modelToDisplay(before), display.modelToDisplay(after)])
    }

    @Test func maskingRemovesStyleAndDisplayRangesWhileRevealAllowsAuthoredSpans() {
        var edit = TextEdit("secret token")
        edit.isSecure = true
        let fills: [LineFill] = [.new(0, 6).bg(blue)]
        let field = textInput(key: "editor", \TextEdit.self)
            .spans([RichSpan(0..<6).color(red)]).strike(0..<6, blue)
            .doubleStrike(0..<6, red).doubleUnderline(0..<6, green).overline(0..<6, blue)
            .textDecoration(.underline(0..<6).color(red))
            .lineFills(fills).noWrapRanges([0..<6])
        let masked = ElDisplayResolver.resolveInput(el: field, edit: edit)
        #expect(masked.spans == nil)
        #expect(masked.style.noWrapRanges.isEmpty)
        #expect(field.displayTextDecorations(edit).isEmpty)
        #expect(field.projectFieldLineFills(fills, edit) == nil)
        edit.isRevealed = true
        let shown = ElDisplayResolver.resolveInput(el: field, edit: edit)
        #expect(shown.spans?.first?.text == "secret")
        #expect(shown.spans?.first?.color == red)
        #expect(shown.style.noWrapRanges == [0..<6])
    }

    @Test func placeholderUsesItsOwnBytesAndStyleWithoutInheritingMaskProvenance() {
        let base = TextStyle(size: 14).lh(16)
        let hint = TextStyle(size: 12).lh(16)
        let entry = textInput(key: "editor", \TextEdit.self).font(base)
        let field = entry.placeholder("Search...").placeholderFont(hint)
        let blank = TextEdit()
        let empty = ElDisplayResolver.resolveInput(el: field, edit: blank)
        #expect(empty.showingPlaceholder && empty.displayString.isEmpty)
        #expect(empty.renderedString == "Search..." && empty.style.size == 12)
        #expect(!empty.isSecure && !empty.maskedDisplay)
        let normal = ElDisplayResolver.resolveInput(el: field, edit: TextEdit("value"))
        #expect(!normal.showingPlaceholder && normal.renderedString == "value")
        #expect(normal.style.size == 14 && field.textStyle == entry.textStyle)
        let protected = field.singleLine().secure().placeholder("••••")
        let privateHint = ElDisplayResolver.resolveInput(el: protected, edit: blank)
        #expect(privateHint.showingPlaceholder && privateHint.isSecure && !privateHint.maskedDisplay)
        #expect(privateHint.renderedString == "••••" && privateHint.style.size == 12)
        let privateMask = ElDisplayResolver.resolveInput(el: protected, edit: TextEdit("ab12"))
        #expect(privateMask.maskedDisplay && !privateMask.showingPlaceholder)
        #expect(privateMask.renderedString == privateHint.renderedString)
    }

    @Test func singleStrikeUsesFieldOverridesInBothPaintPaths() {
        let field = textInput(key: "editor", \TextEdit.self).size(220, 40)
            .conceal([0..<2]).strike(2..<7, blue).strike(0..<2, red)
        let app = Runtime(state: TextEdit("**alpha"), viewport: Vec2(220, 40)) { _, _ in field }
        let native = app.renderFrame(at: 0)
        let reference = app.frame(at: 0.1)
        #expect(native.instances.contains { $0.fill.z > 0.98 && $0.fill.x < 0.01 })
        #expect(!native.instances.contains { $0.fill.x > 0.98 && $0.fill.z < 0.01 })
        #expect(reference.primitives.contains { $0.fill.z > 0.98 && $0.fill.x < 0.01 })
        #expect(!reference.primitives.contains { $0.fill.x > 0.98 && $0.fill.z < 0.01 })
    }
}
