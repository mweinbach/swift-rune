import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("UIKit text geometry from the focused Rune field")
struct IOSFieldGeometryTests {
    private typealias Bridge = IOSTextInputBridge
    private struct Form { var edit: TextEdit }

    private func field(
        _ content: String, custom: [TextGeometryLine]? = nil, zoom: Float = 1, secure: Bool = false
    ) -> Runtime<Form> {
        let rt = Runtime(state: Form(edit: TextEdit(content, multiline: true)),
                         viewport: Vec2(320, 240), pixelScale: 2) { _, cx in
            cx.zoom(zoom)
            var prompt = textInput(key: "input", \Form.edit).w(150).h(112).autofocus().secure(secure)
            if let custom { prompt = prompt.textGeometry(custom) }
            return col().wFull().hFull().child(prompt)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func emojiCaretSelectionAndFirstRectUseUTF16AndPreserveLineBoundaries() throws {
        let rt = field("hi😀\nab", custom: [
            .init(range: 0..<7, rect: [10, 20, 36, 20], carets: [10, 18, 24, 46, 46]),
            .init(range: 7..<9, rect: [10, 40, 16, 20], carets: [10, 18, 26])
        ])
        let lines = try #require(rt.focusedFieldLines())
        #expect(lines.map(\.range) == [0..<5, 5..<7])
        for (offset, x) in [Float(10), 18, 24, 24, 46, 10, 18, 26].enumerated() {
            let y: Float = offset < 5 ? 20 : 40
            #expect(Bridge.caretRect(in: rt, atUTF16Offset: offset) == .fromXYWH(x, y, 2, 20))
        }
        let first = MotionRect.fromXYWH(18, 20, 28, 20)
        let last = MotionRect.fromXYWH(10, 40, 8, 20)
        let rects = Bridge.geometry(in: rt).selection(1..<6)
        #expect(rects.map(\.rect) == [first, last])
        #expect(rects.map(\.containsStart) == [true, false])
        #expect(rects.map(\.containsEnd) == [false, true])
        #expect(Bridge.firstRect(in: rt, forUTF16Range: 1..<6) == first)
        #expect(Bridge.firstRect(in: rt, forUTF16Range: 5..<5) == .fromXYWH(10, 40, 2, 20))
        #expect(Bridge.firstRect(in: rt, forUTF16Range: 4..<5) == .fromXYWH(46, 20, 4, 20))
        #expect(Bridge.characterRange(in: rt, at: Vec2(33, 25)) == 2..<4)
        #expect(Bridge.characterRange(in: rt, at: Vec2(135, 25)) == nil)
        #expect(Bridge.characterRange(in: rt, at: Vec2(15, 5)) == nil)
    }

    @Test func closestPositionClampsAndNeverSplitsSurrogatesOrSkipsAcrossABreak() {
        let rt = field("a😀b\nxy", custom: [
            .init(range: 0..<7, rect: [10, 20, 40, 20], carets: [10, 20, 40, 50, 50]),
            .init(range: 7..<9, rect: [10, 40, 20, 20], carets: [10, 20, 30])
        ])
        let view = Bridge.geometry(in: rt)
        #expect(view.closest(to: Vec2(24, 30)) == 1)
        #expect(view.closest(to: Vec2(36, 30)) == 3)
        #expect(view.closest(to: Vec2(200, 30)) == 4)
        #expect(view.closest(to: Vec2(28, 90)) == 7)
        #expect(view.closest(to: Vec2(28, 90), within: 1..<4) == 4)
        #expect(view.closest(to: Vec2(.nan, 30)) == view.focus)
        #expect(view.character(at: Vec2(30, 30)) == 1..<3)
        #expect(view.character(at: Vec2(15, 50)) == 5..<6)
        #expect(view.character(at: Vec2(30, .infinity)) == nil)
    }

    @Test func rtlCaretsAndZoomMatchTheWindow() {
        for k in [Float(1), 2] {
            let rt = field("אב", custom: [
                .init(range: 0..<4, rect: [20, 10, 20, 20], carets: [40, 30, 20])
            ], zoom: k)
            let view = Bridge.geometry(in: rt)
            #expect(view.selection(0..<2).first?.rtl == true)
            for (offset, x) in [Float(40), 30, 20].enumerated() {
                #expect(Bridge.caretRect(in: rt, atUTF16Offset: offset).x == x * k)
            }
            #expect(view.closest(to: Vec2(38 * k, 20 * k)) == 0)
            #expect(view.closest(to: Vec2(22 * k, 20 * k)) == 2)
        }
    }

    @Test func shapedInputKeepsTheTrailingEmptyLineAndWholeEmoji() throws {
        let rt = field("a😀\n漢字\n")
        let lines = try #require(rt.focusedFieldLines())
        #expect(lines.map(\.range) == [0..<4, 4..<7, 7..<7])
        let first = try #require(lines.first)
        let last = try #require(lines.last)
        #expect(last.cells.isEmpty)
        #expect(last.rect.y > first.rect.y)
        #expect(Bridge.caretRect(in: rt, atUTF16Offset: 7).y == last.rect.y)
        #expect(Bridge.closestUTF16Offset(in: rt, to: Vec2(100, 120)) == 7)
        let emoji = try #require(first.cells.first { $0.range == 1..<3 })
        let center = Vec2((emoji.left + emoji.right) * 0.5, first.rect.y + first.rect.height * 0.5)
        #expect(Bridge.characterRange(in: rt, at: center) == 1..<3)
        #expect(Bridge.selectionRects(in: rt, forUTF16Range: 0..<6).count == 2)
    }

    @Test func replacementGlyphsShareOneHitTargetForTheSourceRange() throws {
        let rt = field("hi #1!")
        rt.update { state, _ in state.edit.setReplacements([(3..<5, "identifier")]) }
        _ = rt.frame(at: 0.1)
        let lines = try #require(rt.focusedFieldLines())
        let replacements = lines.flatMap(\.cells).filter { $0.range == 3..<5 }
        #expect(replacements.count == 1)
        let cell = try #require(replacements.first)
        #expect(cell.right > cell.left + 10)
        #expect(Bridge.characterRange(in: rt, at: Vec2(cell.left + 2, lines[0].rect.y + 4)) == 3..<5)
        #expect(lines.last?.range.upperBound == 6)
    }

    @Test func preeditAndSecurityFollowCurrentEditorState() throws {
        let rt = field("a")
        rt.state.edit.setCaret(1)
        #expect(Bridge.setMarkedText(in: rt, "日本語", selectedUTF16Range: NSRange(location: 2, length: 0), at: 0.1))
        _ = rt.frame(at: 0.2)
        let lines = try #require(rt.focusedFieldLines())
        #expect(lines.last?.range.upperBound == 4)
        #expect(lines.flatMap(\.cells).map(\.range) == [0..<1, 1..<2, 2..<3, 3..<4])
        let secure = field("secret", secure: true)
        #expect(secure.focusedFieldLines() == nil)
        #expect(Bridge.characterRange(in: secure, at: Vec2(10, 10)) == nil)
        #expect(Bridge.geometry(in: secure).selection(0..<3).isEmpty)
    }
}
