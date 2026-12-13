import Testing
@testable import Rune

@MainActor
@Suite("Disabled focus requests")
struct DisabledFocusRequestTests {
    private struct Form {
        var edit = TextEdit("draft")
        var disabled = true
        var edits = Array(repeating: TextEdit(""), count: 60)
    }

    @Test func explicitAndModelRequestsCannotReachDisabledInputs() {
        var form = Form()
        form.edit.focused = true
        let rt = Runtime(state: form, viewport: Vec2(200, 100)) { _, _ in
            col().sizeFull().child(textInput(key: "off", \Form.edit).size(160, 30).disabled())
                .child(el().key("on").size(160, 30).focusable())
        }
        _ = rt.frame(at: 0)
        #expect(rt.focusedKey != "off")
        rt.update { _, tx in tx.focus("off") }
        _ = rt.frame(at: 0.1)
        #expect(rt.focusedKey != "off")
    }

    @Test func storedVirtualModelRequestCanMoveFocusWithoutMounting() {
        var form = Form()
        form.disabled = false
        let rt = Runtime(state: form, viewport: Vec2(200, 200), pixelScale: 1) { state, _ in
            let rows = state.edits.indices.map { index in
                textInput(key: "row-" + String(index), \Form.edits[index]).size(200, 40)
            }
            return col().sizeFull()
                .child(col().key("viewport").size(200, 120).scroll(ScrollSpec(stickBottom: false))
                    .child(col().key("rows").wFull().virtualize(40).children(rows)))
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "row-55") == nil)
        rt.update { state, _ in state.edits[55].focused = true }
        _ = rt.frame(at: 0.01)
        #expect(rt.focusedKey == "row-55")
        #expect(rt.element(byKey: "row-55") == nil)
        rt.update { state, _ in state.edits[57].focused = true }
        _ = rt.frame(at: 0.02)
        #expect(rt.focusedKey == "row-57")
        #expect(!rt.state.edits[55].focused)
        #expect(rt.state.edits[57].focused)
    }

    @Test(arguments: [true, false])
    func disabledOffscreenFieldCannotOwnFocus(_ indexed: Bool) {
        var form = Form()
        form.disabled = !indexed
        form.edits[0].focused = indexed
        let rt = Runtime(state: form, viewport: Vec2(200, 200), pixelScale: 1) { state, _ in
            func field(_ i: Int) -> El<Form> {
                textInput(key: "row-\(i)", \Form.edits[i]).size(200, 40)
            }
            var rows: El<Form> = col().key("rows").wFull().growth(GrowthSpec())
            if indexed {
                rows = rows.disabled(state.disabled).virtualRows(count: state.edits.count, estimatedRowHeight: 40,
                        key: { _, i in "row-\(i)" }, build: { _, i in field(i) })
            } else {
                rows = rows.virtualize(40).children(state.edits.indices.map(field))
            }
            return col().sizeFull()
                .child(col().key("viewport").size(200, 120).scroll(ScrollSpec(stickBottom: false))
                    .disabled(!indexed && state.disabled).child(rows))
        }
        _ = rt.frame(at: 0)
        rt.wheel(WheelEvent(dy: -1000), at: Vec2(100, 60), now: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.element(byKey: "row-0") == nil)
        if indexed { #expect(rt.focusedKey == "row-0") }
        rt.update { state, _ in
            if indexed { state.disabled = true }
            else { state.edits[0].focused = true }
        }
        _ = rt.frame(at: 0.03)
        #expect(!rt.state.edits[0].focused)
        #expect(rt.focusedPath == nil)
    }
}
