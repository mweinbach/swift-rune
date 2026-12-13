import Testing
@testable import Rune

@Suite("Caret tracking after keyboard callbacks")
struct FieldKeyFollowTests {
    private let font = TextStyle(size: 13, weight: 400, lineHeight: 20)

    private struct Editor {
        var edit: TextEdit
        var noops = 0
    }

    private func column(margin: Float = 0) -> Runtime<Editor> {
        var edit = TextEdit((0..<40).map { "line \($0)" }.joined(separator: "\n"))
        edit.focused = true
        edit.setCaret(edit.text.utf8.count)
        let app = Runtime(state: Editor(edit: edit), viewport: Vec2(300, 400), pixelScale: 2) { _, _ in
            col().sizeFull().child(
                col().key("viewport").wFull().h(160).scrollY().scrollMargin(margin)
                    .child(textInput(key: "field", \Editor.edit).font(font).wFull()
                        .onInputKey { state, key, _ in
                            switch key.key {
                            case .enter: state.edit.insert("\n")
                            case .command("k"): state.edit.setCaret(0)
                            case .escape, .command("p"): state.noops += 1
                            default: return false
                            }
                            return true
                        })
            )
        }
        _ = app.frame(at: 0)
        return app
    }

    private func key<S>(_ key: Key, _ app: Runtime<S>, mods: Mods = .none) {
        let next = app.currentTime + 1.0 / 120.0
        _ = app.keyDown(KeyEvent(key: key, mods: mods), at: next)
        _ = app.frame(at: next)
    }

    private func caret<S>(_ app: Runtime<S>) throws -> [Float] {
        try #require(app.element(byKey: "field")?.caret)
    }

    @Test func callbacksFollowChangedEditsAndCaretsOnceAndIgnoreNoops() throws {
        let app = column()
        for action: Key in [.text("!"), .enter, .enter] {
            key(action, app)
            let rect = try caret(app)
            #expect(rect[1] >= -0.5 && rect[1] + rect[3] <= 160.5)
        }
        func wheel(_ y: Float) {
            let now = app.currentTime + 1.0 / 120.0
            app.wheel(WheelEvent(dx: 0, dy: y), at: Vec2(150, 80), now: now)
            _ = app.frame(at: now)
        }
        wheel(400)
        let outside = try caret(app)
        #expect(outside[1] > 160)
        key(.enter, app)
        let back = try caret(app)
        #expect(back[1] >= -0.5 && back[1] + back[3] <= 160.5)
        key(.command("k"), app, mods: Mods(cmd: true))
        #expect(app.scrollOffset64(forKey: "viewport").y < 1)
        wheel(-400)
        let offset = app.scrollOffset64(forKey: "viewport").y
        #expect(offset > 100)
        key(.escape, app)
        #expect(app.state.noops == 1)
        #expect(app.scrollOffset64(forKey: "viewport").y == offset)
        key(.command("p"), app, mods: Mods(cmd: true))
        #expect(app.state.noops == 2)
        #expect(app.scrollOffset64(forKey: "viewport").y == offset)
    }

    @Test func endClampsAtTheContentAndInteriorLinesKeepTheirMargin() throws {
        let app = column(margin: 16)
        key(.text("!"), app)
        let final = try caret(app)
        #expect(abs(final[1] + final[3] - 160) < 1)
        for _ in 0..<20 {
            key(.arrowUp, app)
            let line = try caret(app)
            #expect(line[1] >= 15.5 && line[1] + line[3] <= 160.5)
        }
    }

    @Test func callbackCanRemoveItsOwnEditor() {
        struct Model { var rename: TextEdit? = TextEdit("draft") }
        let app = Runtime(state: Model(), viewport: Vec2(300, 200)) { model, _ in
            guard model.rename != nil else { return col().sizeFull() }
            return col().sizeFull().child(
                textInput(key: "rename", \Model.rename).autofocus(true)
                    .inputBudget(.chars(80)).onInputKey { state, ev, _ in
                        guard ev.key == .escape else { return false }
                        state.rename = nil
                        return true
                    }
            )
        }
        _ = app.frame(at: 0)
        #expect(app.focusedKey == "rename")
        key(.escape, app)
        #expect(app.state.rename == nil)
        #expect(app.focusedKey == nil)
        #expect(app.selectionState.inputKeyCheck == nil)
    }

    @Test func nowrapEditorScrollsAndHitTestsOnBothAxes() throws {
        var edit = TextEdit((0..<10).map { _ in String(repeating: "0123456789", count: 8) }.joined(separator: "\n"))
        edit.focused = true
        edit.setCaret(0)
        let app = Runtime(state: edit, viewport: Vec2(240, 120), pixelScale: 2) { _, _ in
            col().sizeFull().child(
                col().key("viewport").size(200, 80).scrollXY().scrollMargin(8)
                    .child(textInput(key: "field", \TextEdit.self).font(font.mono()).nowrap().px(8))
            )
        }
        _ = app.frame(at: 0)
        #expect(app.scrollMax64(forKey: "viewport").x > 300)
        #expect(app.scrollMax64(forKey: "viewport").y >= 120)
        key(.end, app)
        let end = app.scrollOffset64(forKey: "viewport").x
        #expect(end > 300)
        for scalar in "_more_text" { key(.text(String(scalar)), app) }
        #expect(app.scrollOffset64(forKey: "viewport").x > end + 30)
        let line = try caret(app)
        #expect(line[0] >= -1 && line[0] + line[2] <= 202)
        key(.home, app)
        #expect(app.scrollOffset64(forKey: "viewport").x == 0)
        for _ in 0..<7 { key(.arrowDown, app) }
        #expect(app.scrollOffset64(forKey: "viewport").y > 40)
        app.update(at: 0.25) { _, tx in tx.scrollToInstant("viewport", x: 300, y: 0) }
        _ = app.frame(at: 0.25)
        let point = Vec2(120, 30)
        app.pointerMove(to: point, at: 0.26)
        app.pointerDown(at: point, at: 0.26)
        app.pointerUp(at: point, at: 0.27)
        _ = app.frame(at: 0.28)
        #expect(app.state.cursor > 91 + 40 && app.state.cursor <= 91 + 80)
    }
}
