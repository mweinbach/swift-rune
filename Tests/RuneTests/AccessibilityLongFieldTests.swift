import Testing
@testable import Rune

@Suite("Long and transformed accessibility fields")
@MainActor
struct AccessibilityLongFieldTests {
    private func firstEditor(_ node: AccessibilityNode) -> AccessibilityNode? {
        if node.id == "note" { return node }
        for child in node.children {
            if let field = firstEditor(child) { return field }
        }
        return nil
    }

    @Test func directionalSelectionUsesDisplayedBytesAndReadOnlyFieldsRemainSelectable() throws {
        struct Form {
            var note = TextEdit("### é😀e\u{301} rest")
            var secure = false
        }
        let rt = Runtime(state: Form(), viewport: Vec2(260, 90)) { state, _ in
            textInput(key: "note", \Form.note).singleLine().size(240, 30)
                .conceal([0..<4]).readOnly(true).secure(state.secure)
        }
        rt.frame(at: 0)
        let visible = "é😀e\u{301} rest"
        let field = try #require(firstEditor(rt.accessibilitySnapshot()))
        #expect(field.value == visible)
        #expect(field.characterCount == visible.count)
        let right = "é😀e\u{301}".utf8.count
        #expect(rt.accessibilitySelectText("note", anchor: right, focus: 2, at: 0.01))
        rt.frame(at: 0.02)
        #expect(rt.state.note.anchor == right + 4)
        #expect(rt.state.note.cursor == 6)
        #expect(rt.state.note.selectedText == "😀e\u{301}")
        let selection = try #require(firstEditor(rt.accessibilitySnapshot()))
        #expect(selection.textSelection == [0, right, 0, 2])
        rt.update(at: 0.03) { state, _ in state.secure = true }
        rt.frame(at: 0.03)
        let secure = try #require(firstEditor(rt.accessibilitySnapshot()))
        #expect(secure.isSecure && secure.value == nil && secure.textSelection == nil && secure.characterCount == nil)
        #expect(!rt.accessibilitySelectText("note", anchor: 3, focus: 0, at: 0.04))
        #expect(rt.accessibilityTextLayout(target: "note", clip: .fromXYWH(0, 0, 260, 90)) == nil)
    }

    @Test func selectionAndOffsetsRemainAbsoluteAcrossTheRunBudget() {
        let suffix = "é 🦀e\u{301}"
        for count in [12, 65528, 65536, 70000, 8] {
            var text = TextEdit(String(repeating: "x", count: count) + suffix)
            let anchor = count + suffix.utf8.count
            text.setSelection(anchor: anchor, focus: count)
            #expect(text.a11yExposedSelection == [0, anchor, 0, count])
            let next = text.modelSelection(forDisplayAnchor: anchor, focus: count + 3)
            #expect(next.anchor == anchor && next.focus == count + 3)
        }
    }

    @Test func visibleLinesAndUnseenCaretRetainAbsoluteUnicodeOffsets() throws {
        let prefix = String(repeating: "é😀\n", count: 9400)
        let sample = "e\u{301}🦀"
        let text = prefix + sample + "\nZ"
        let p = prefix.utf8.count
        var shaped = ShapedText(size: Vec2(40, 140), lineCount: 2, lineHeight: 14,
                                glyphs: [], underlines: [], backgrounds: [])
        shaped.portableLines = [(p, sample, 0, 0, [0, 0, 0, 9, 9, 9, 9, 25]),
                                (p + 8, "Z", 126, 0, [0, 12])]
        let clip = MotionRect.fromXYWH(0, 0, 40, 14)
        let cells = try #require(AccessibilityTextGeometry.cells(
            for: text, shaped: shaped, origin: .zero, scale: Vec2(1, 1), pixelScale: 1, clip: clip,
            unit: .unicodeScalars, caret: text.utf8.count))
        #expect(cells.map(\.start) == [28200, 28202, 28203, 28204])
        #expect(cells.map(\.end) == [28202, 28203, 28204, 28205])
        #expect(cells.map(\.height) == [14, 14, 14, 0])
        let windows = try #require(AccessibilityTextGeometry.cells(
            for: text, shaped: shaped, origin: .zero, scale: Vec2(1, 1), pixelScale: 1, clip: clip))
        #expect(windows.map(\.start) == [37600, 37602, 37604])
        #expect(windows.map(\.end) == [37602, 37604, 37605])
    }

    @Test func lazyParagraphsNeverAttachMissingBytesToThePreviousLine() throws {
        let text = "a\nwaiting\nb"
        var shaped = ShapedText(size: Vec2(20, 42), lineCount: 2, lineHeight: 14,
                                glyphs: [], underlines: [], backgrounds: [])
        shaped.portableLines = [(0, "a", 0, 0, [0, 9]), (10, "b", 28, 0, [0, 9])]
        shaped.paragraphSpans = [
            .init(start: 0, end: 1, firstLine: 0, lineCount: 1, rtl: false, shaped: true),
            .init(start: 2, end: 9, firstLine: 1, lineCount: 0, rtl: false, shaped: false),
            .init(start: 10, end: 11, firstLine: 1, lineCount: 1, rtl: false, shaped: true)
        ]
        let cells = try #require(AccessibilityTextGeometry.cells(
            for: text, shaped: shaped, origin: .zero, scale: Vec2(1, 1), pixelScale: 1,
            clip: .fromXYWH(0, 0, 60, 60)))
        #expect(cells.map(\.start) == [0, 10])
        #expect(cells.map(\.end) == [1, 11])
    }

    @Test func largeViewportStillLimitsTheNumberOfDrawnLines() throws {
        let count = 900
        let prefix = String(repeating: "a", count: 65536)
        let text = prefix + String(repeating: "b\n", count: count)
        var shaped = ShapedText(size: Vec2(16, 15000), lineCount: count, lineHeight: 14,
                                glyphs: [], underlines: [], backgrounds: [])
        for i in 0..<count {
            shaped.portableLines.append((65536 + i * 2, "b", Float(i * 14), 0, [0, 8]))
        }
        let cells = try #require(AccessibilityTextGeometry.cells(
            for: text, shaped: shaped, origin: .zero, scale: Vec2(1, 1), pixelScale: 1,
            clip: .fromXYWH(0, 0, 60, 15000)))
        #expect(cells.count == 1024)
        #expect(cells.last?.line == 511)
    }

    #if os(Linux)
    @Test func linuxScalarOffsetsPreserveDirectionAndRejectStaleRanges() throws {
        let text = "é😀e\u{301}"
        let endpoints = try #require(LinuxAccessibilityHost.displayOffsets(in: text, anchor: 4, focus: 1))
        #expect(endpoints.anchor == 9 && endpoints.focus == 2)
        #expect(LinuxAccessibilityHost.displayOffsets(in: text, anchor: -1, focus: 4) == nil)
        #expect(LinuxAccessibilityHost.displayOffsets(in: text, anchor: 5, focus: 2) == nil)
    }
    #endif
}
