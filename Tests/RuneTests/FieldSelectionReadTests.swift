import Testing
@testable import Rune

@Suite
struct FieldSelectionReadTests {
    private final class Seen {
        var editor: [[Float]] = []
        var ancestor: [[Float]] = []
        var suffix: [[Float]] = []
        var unrelated: [[Float]] = []
        var memo: [[Float]] = []
        var builds = 0
    }

    private struct Model {
        var edit = TextEdit("alpha\nbeta\ngamma", multiline: true)
        var hidden = false
        var concealed = false
        var offset: Float = 15
    }

    @Test(arguments: [Float(1), 2, 3])
    func fractionalLineHeightUsesThePaintedPixelExtent(_ scale: Float) throws {
        let seen = Seen()
        var initial = Model()
        initial.edit.focused = true
        initial.edit.setSelection(anchor: 0, focus: 5)
        let runtime = Runtime(state: initial, viewport: Vec2(320, 140), pixelScale: scale) { _, cx in
            seen.editor = cx.fieldSelectionRects("body")
            let field: El<Model> = textInput(key: "body", \Model.edit)
                .size(300, 130).p(8).alignY(.start).font(TextStyle(size: 13).lh(16.25))
            return col().sizeFull().child(field)
        }
        _ = runtime.renderFrame(at: 0)
        let selection = try #require(seen.editor.first)
        #expect(selection[1] == 8)
        #expect(abs(selection[3] * scale - (16.25 * scale).rounded()) < 0.001)
    }

    @Test(arguments: [false, true])
    func selectedFieldIsReadOnTheFirstFrameAndMemosTrackEveryRange(_ native: Bool) throws {
        let seen = Seen()
        var initial = Model()
        initial.edit.focused = true
        initial.edit.setSelection(anchor: 15, focus: 11)
        let second = initial.edit.addSelection(anchor: 1, focus: 4)
        let caret = initial.edit.addCaret(9)
        #expect(second && caret)

        let runtime = Runtime(state: initial, viewport: Vec2(420, 250), pixelScale: 2) { state, cx in
            seen.editor = cx.fieldSelectionRects("body")
            seen.ancestor = cx.fieldSelectionRects("article")
            seen.suffix = cx.fieldSelectionRects("article/body")
            seen.unrelated = cx.fieldSelectionRects("other")
            let label: El<Model> = memo("tool", deps: 0) {
                seen.builds += 1
                seen.memo = cx.fieldSelectionRects("body")
                return text("tool").key("tool")
            }
            let field: El<Model> = textInput(key: "body", \Model.edit)
                .size(300, 132).p(6).alignY(.center).font(TextStyle(size: 16).lh(24))
                .secure(state.hidden).conceal(state.concealed ? [0..<5] : [])
            return col().size(420, 250).key("article").child(
                col().size(310, 144).absolute(x: state.offset, y: 24).child(field)
            ).child(label)
        }
        func frame(_ time: Double) {
            if native { _ = runtime.renderFrame(at: time) } else { _ = runtime.frame(at: time) }
        }
        frame(0)
        let first = try #require(seen.editor.first)
        let last = try #require(seen.editor.last)
        #expect(seen.editor.count == 2)
        #expect(first[0] > 15 && first[1] > 30)
        #expect(first[1] < last[1])
        #expect(seen.editor == seen.ancestor)
        #expect(seen.editor == seen.suffix)
        #expect(seen.editor == seen.memo)
        #expect(seen.unrelated.isEmpty)

        let oldBuilds = seen.builds
        runtime.state.offset += 30
        runtime.invalidate(at: 1)
        frame(1)
        let shifted = try #require(seen.editor.first)
        #expect(abs(shifted[0] - first[0] - 30) < 0.01)
        #expect(seen.memo == seen.editor)
        #expect(seen.builds > oldBuilds)

        runtime.state.concealed = true
        runtime.invalidate(at: 2)
        frame(2)
        #expect(seen.editor.count == 1)
        #expect(seen.memo == seen.editor)
        runtime.state.hidden = true
        runtime.invalidate(at: 3)
        frame(3)
        #expect(seen.editor.isEmpty)
        #expect(seen.memo.isEmpty)
    }

    @Test(arguments: [false, true])
    func horizontalScrollIsPredictedWithoutMutatingThePublishedOffset(_ native: Bool) throws {
        var initial = Model()
        initial.edit = TextEdit(String(repeating: "abcde ", count: 20) + "tail")
        initial.edit.focused = true
        initial.edit.setSelection(anchor: 120, focus: 124)
        let seen = Seen()
        let runtime = Runtime(state: initial, viewport: Vec2(240, 60)) { _, cx in
            seen.editor = cx.fieldSelectionRects("body")
            return textInput(key: "body", \Model.edit).singleLine().autofocus(true).size(160, 36)
                .font(TextStyle(size: 15).lh(20)).p(4)
        }
        if native { _ = runtime.renderFrame(at: 0) } else { _ = runtime.frame(at: 0) }
        let tail = try #require(seen.editor.first)
        #expect(tail[0] > 50 && tail[0] + tail[2] <= 160)
        let scroll = runtime.inputScroll
        runtime.state.edit.setSelection(anchor: 0, focus: 3)
        let start = try #require(runtime.fieldSelectionGeometry().read("body").first)
        #expect(start[0] < 10)
        #expect(runtime.inputScroll == scroll)
    }

    @Test func caretAndSelectionSupportKeyedSuffixesAndIgnoreEmptySelectors() {
        let path = "@parent/1/@form/#0/@editor"
        let field = FieldSelectionGeometry(path: path, boxes: [[2, 3, 4, 5]])
        for key in ["parent", "form/editor", "editor", path] {
            #expect(field.read(key) == field.boxes)
            #expect(caretRectForKey((path, [2, 3, 4, 5]), key: key) != nil)
        }
        for key in ["", "form/other", "1", "#0"] {
            #expect(field.read(key).isEmpty)
            #expect(caretRectForKey((path, [2, 3, 4, 5]), key: key) == nil)
        }
        let numbered = FieldSelectionGeometry(path: "@1/#p2/@editor", boxes: field.boxes)
        #expect(numbered.read("1") == field.boxes)
        #expect(numbered.read("#p2").isEmpty)
        #expect(caretRectForKey((numbered.path, [2, 3, 4, 5]), key: "1") != nil)
    }
}
