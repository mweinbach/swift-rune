import Testing
@testable import Rune

@MainActor
@Suite("Select the whole field on a non-pointer focus move")
struct SelectAllOnFocusTests {
    struct Form {
        var name = TextEdit("☕ café")
        var other = TextEdit("more")
        var optional: TextEdit?
        var seen: [String] = []
    }

    private func makeForm(auto: Bool = false, state: Form = Form()) -> Runtime<Form> {
        let rt = Runtime<Form>(state: state, viewport: Vec2(300, 240)) { _, _ in
            col().children([
                textInput(key: "first", \Form.name).singleLine().size(200, 32)
                    .selectAllOnFocus().autofocus(auto).onFocusChange { state, focus, _ in
                        if focus { state.seen.append(state.name.selectedText) }
                    },
                textInput(key: "second", \Form.other).singleLine().size(200, 32)
                    .selectAllOnFocus().readOnly(),
                textInput(key: "optional", \Form.optional).singleLine().size(200, 32)
                    .selectAllOnFocus(),
            ])
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func focusRequestSelectsBeforeCallbacksAndOnlyOnAMove() {
        let rt = makeForm()
        rt.update(at: 0.1) { _, tx in tx.focus("first", focusVisible: false) }
        _ = rt.frame(at: 0.11)
        #expect(rt.state.name.selectedText == "☕ café")
        #expect(rt.state.seen.last == "☕ café")
        rt.update(at: 0.2) { state, tx in
            state.name.setCursor(utf8Offset: 3)
            tx.focus("first")
        }
        _ = rt.frame(at: 0.21)
        #expect(rt.state.name.cursor == 3)
        #expect(rt.state.name.anchor == 3)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.3)
        _ = rt.frame(at: 0.31)
        #expect(rt.state.other.selectedText == "more")
    }

    @Test func autofocusSelectionAndPointerPlacementAreDistinct() throws {
        let rt = makeForm(auto: true)
        #expect(rt.state.name.selectedText == "☕ café")
        let point = try #require(rt.find("second"))
        rt.pointerDown(at: point, at: 0.1)
        rt.pointerUp(at: point, at: 0.12)
        _ = rt.frame(at: 0.13)
        #expect(rt.state.other.anchor == rt.state.other.cursor)
    }

    @Test func optionalEditorsAndCompositionAreLeftAlone() {
        var form = Form()
        form.name.setCursor(utf8Offset: 3)
        form.name.setPreedit("候補")
        let rt = makeForm(state: form)
        rt.update(at: 0.1) { _, tx in tx.focus("first") }
        _ = rt.frame(at: 0.11)
        #expect(rt.state.name.selectedText.isEmpty)
        rt.update(at: 0.2) { _, tx in tx.focus("optional") }
        _ = rt.frame(at: 0.21)
        #expect(rt.state.optional == nil)
    }
}
