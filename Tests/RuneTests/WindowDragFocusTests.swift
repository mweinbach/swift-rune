import Testing
@testable import Rune

/// runtime/input/pointer/press_tests.rs
@Suite("Titlebar focus and selection")
struct WindowDragFocusTests {
    private struct Document {
        var prompt = TextEdit("hello")
        var changes: [Bool] = []
    }

    private func makeWindow(deferred: Bool = false, focused: Bool = true) -> Runtime<Document> {
        let rt = Runtime(state: Document(), viewport: Vec2(300, 240), pixelScale: 1) { _, _ -> El<Document> in
            let caption: El<Document> = row().key("caption").size(150, 40).windowDrag().preserveFocusOnPress()
                .child(text("label").key("label").size(50, 40))
                .child(el().key("stop").size(50, 40).focusable())
            return col().sizeFull()
                .child(row().size(300, 40).child(caption).child(el().key("plain").size(150, 40).windowDrag()))
                .child(col().size(300, 40).preserveFocusOnPress()
                    .child(el().key("child").size(200, 40).windowDrag()))
                .child(el().key("keep").size(200, 40).windowDrag().keepsTextSelection())
                .child(text("select these words").key("copy").size(280, 30).selectable())
                .child(textInput(key: "prompt", \Document.prompt).singleLine().size(200, 36)
                    .onFocusChange { doc, focus, _ in doc.changes.append(focus) })
        }
        rt.setDeferTitlebarDrag(deferred)
        _ = rt.frame(at: 0)
        if focused {
            rt.update(at: 0) { _, tx in tx.focus("prompt", focusVisible: false) }
            _ = rt.frame(at: 0)
            rt.update(at: 0) { state, _ in
                state.prompt.setSelection(anchor: 1, focus: 4)
                state.changes.removeAll()
            }
            _ = rt.frame(at: 0)
        }
        return rt
    }

    private func checkSelection(_ rt: Runtime<Document>) {
        #expect(rt.focusedKey == "prompt")
        #expect(rt.state.prompt.focused)
        #expect(rt.state.prompt.anchor == 1 && rt.state.prompt.cursor == 4)
        #expect(rt.state.prompt.selectedText == "ell")
        #expect(rt.state.changes.isEmpty)
    }

    @Test(arguments: [false, true])
    func captionDragsPreserveEditorAndExplicitFocusStopsWin(_ deferred: Bool) throws {
        let rt = makeWindow(deferred: deferred)
        checkSelection(rt)
        for (i, p) in [Vec2(130, 20), Vec2(18, 20), Vec2(80, 60), Vec2(80, 100)].enumerated() {
            let t = Double(i + 1)
            rt.pointerMove(to: p, at: t)
            rt.pointerDown(at: p, at: t)
            if deferred { #expect(rt.takeTitlebarAction() == nil) }
            let end = Vec2(p.x + 12, p.y)
            rt.pointerMove(to: end, at: t + 0.01)
            #expect(rt.takeTitlebarAction() == .drag)
            rt.pointerUp(at: end, at: t + 0.02)
            _ = rt.frame(at: t + 0.03)
            checkSelection(rt)
        }

        let p = Vec2(130, 20)
        for t in [5.0, 5.1] {
            rt.pointerDown(at: p, at: t)
            let expected: TitlebarAction? = t == 5.1 ? .doubleClick : (deferred ? nil : .drag)
            #expect(rt.takeTitlebarAction() == expected)
            rt.pointerUp(at: p, at: t + 0.01)
            _ = rt.frame(at: t + 0.02)
            checkSelection(rt)
        }

        _ = rt.ime(.commit("!"), at: 5.5)
        _ = rt.frame(at: 5.5)
        #expect(rt.state.prompt.text == "h!o")
        let stop = try #require(rt.find("stop"))
        rt.pointerDown(at: stop, at: 6)
        rt.pointerUp(at: stop, at: 6.01)
        _ = rt.frame(at: 6.02)
        #expect(rt.takeTitlebarAction() == nil)
        #expect(rt.focusedKey == "stop")
        #expect(rt.state.changes == [false])
    }

    @Test(arguments: [false, true])
    func plainCaptionBlursOnMouseDown(_ deferred: Bool) {
        let rt = makeWindow(deferred: deferred)
        let p = Vec2(220, 20)
        rt.pointerDown(at: p, at: 0.1)
        _ = rt.frame(at: 0.1)
        #expect(rt.focusedKey == nil && !rt.state.prompt.focused)
        #expect(rt.state.changes == [false])
        rt.pointerMove(to: Vec2(240, 20), at: 0.11)
        #expect(rt.takeTitlebarAction() == .drag)
        rt.pointerUp(at: Vec2(240, 20), at: 0.12)
    }

    @Test func touchTapUsesTheCaptionUnderTheInitialContact() {
        let rt = makeWindow()
        for (id, x, end) in [(UInt64(1), Float(120), Float(122)), (2, 148, 152), (3, 120, 135)] {
            let t = Double(id)
            rt.touch(id: id, phase: .started, at: Vec2(x, 20), time: t)
            _ = rt.frame(at: t)
            checkSelection(rt)
            if id == 3 {
                rt.touch(id: id, phase: .moved, at: Vec2(end, 20), time: t + 0.02)
                #expect(rt.takeTitlebarAction() == .drag)
            }
            rt.touch(id: id, phase: .ended, at: Vec2(end, 20), time: t + 0.03)
            _ = rt.frame(at: t + 0.04)
            checkSelection(rt)
        }
        rt.touch(id: 4, phase: .started, at: Vec2(152, 20), time: 4)
        _ = rt.frame(at: 4)
        checkSelection(rt)
        rt.touch(id: 4, phase: .ended, at: Vec2(148, 20), time: 4.03)
        _ = rt.frame(at: 4.04)
        #expect(!rt.state.prompt.focused && rt.focusedKey == nil)
        #expect(rt.state.changes == [false])
    }

    @Test func keepSelectionPreservesStaticText() throws {
        let rt = makeWindow(focused: false)
        let y = try #require(rt.find("copy")).y
        rt.pointerMove(to: Vec2(4, y), at: 0.01)
        rt.pointerDown(at: Vec2(4, y), at: 0.02)
        rt.pointerMove(to: Vec2(90, y), at: 0.03)
        rt.pointerUp(at: Vec2(90, y), at: 0.04)
        _ = rt.frame(at: 0.05)
        let selected = try #require(rt.selectedText())
        #expect(!selected.isEmpty)
        let caption = try #require(rt.find("keep"))
        rt.pointerDown(at: caption, at: 1)
        #expect(rt.takeTitlebarAction() == .drag)
        rt.pointerUp(at: caption, at: 1.01)
        _ = rt.frame(at: 1.02)
        #expect(rt.selectedText() == selected)
    }

    @Test func latestWindowRegionModifierWins() {
        let rt = Runtime(state: (), viewport: Vec2(150, 80)) { _, _ in
            row().sizeFull()
                .child(el().size(50, 80).noWindowDrag().windowResize(.west).windowDrag())
                .child(el().size(50, 80).windowDrag().noWindowDrag().windowResize(.north))
                .child(el().size(50, 80).windowDrag().windowResize(.east).noWindowDrag())
        }
        rt.setDeferTitlebarDrag(false)
        _ = rt.frame(at: 0)
        for i in 0..<3 {
            let p = Vec2(Float(i * 50 + 25), 40)
            #expect(rt.isBareTitlebarDragRegion(at: p) == (i == 0))
            rt.pointerDown(at: p, at: Double(i + 1))
            #expect(rt.takeTitlebarAction() == (i == 0 ? .drag : nil))
            #expect(rt.takeResizeAction() == (i == 1 ? .north : nil))
            rt.pointerUp(at: p, at: Double(i + 1))
        }
    }
}
