import Testing
@testable import Rune

@Suite("Focused editors inside variable-height virtual growth stacks")
struct VirtualEditorFollowTests {
    private struct Document {
        var rows: [TextEdit]
        init(_ count: Int, focused: Int) {
            rows = (0..<count).map { i in
                let lines = 1 + (i * 5 + 2) % 7
                var row = TextEdit((0..<lines).map { "block \(i) line \($0) with prose words to vary height" }.joined(separator: "\n"))
                row.focused = i == focused
                row.setCaret(row.text.utf8.count)
                return row
            }
        }
    }

    private func runtime(_ state: Document) -> Runtime<Document> {
        let app = Runtime(state: state, viewport: Vec2(640, 500), pixelScale: 2) { doc, _ in
            let editors: [El<Document>] = doc.rows.indices.map { index in
                textInput(key: "b\(index)", \Document.rows[index])
                    .onEditOpt(get: { $0.rows.indices.contains(index) ? $0.rows[index] : nil },
                               set: { if $0.rows.indices.contains(index) { $0.rows[index] = $1 } })
                    .font(TextStyle(size: 15, weight: 400)).wFull()
                    .onSubmit { doc, _ in doc.rows[index].insert("\n") }
            }
            return col().sizeFull().p(20).child(
                col().key("viewport").wFull().grow(1).scrollY()
                    .child(col().key("rows").wFull().gap(10).children(editors).growth().virtualize(36))
            )
        }
        _ = app.frame(at: 0)
        return app
    }

    private func verify(_ app: Runtime<Document>, _ key: String) throws {
        let viewport = try #require(app.element(byKey: "viewport")?.rect)
        let field = try #require(app.element(byKey: key))
        #expect(field.focused)
        let bar = try #require(field.caret)
        #expect(bar[0] >= field.rect[0] - 1 && bar[0] + bar[2] <= field.rect[0] + field.rect[2] + 2)
        #expect(bar[1] >= field.rect[1] - 1 && bar[1] + bar[3] <= field.rect[1] + field.rect[3] + 1)
        #expect(bar[1] >= viewport[1] - 1 && bar[1] + bar[3] <= viewport[1] + viewport[3] + 1)
        let ime = try #require(app.imeArea)
        #expect(abs(ime[0] - bar[0]) <= 1 && abs(ime[1] - bar[1]) <= 1)
    }

    @Test(arguments: [false, true])
    func growthUsesTheRowGapInFramesAndScrollExtent(_ virtualize: Bool) throws {
        let app = Runtime(state: virtualize, viewport: Vec2(300, 120)) { virtual, _ in
            let rows: El<Bool> = col().key("rows").wFull().gaps(7, 19).growth()
                .children((0..<100).map { el().key("r\($0)").h(20).wFull() })
            return col().key("viewport").sizeFull().scrollY().child(virtual ? rows.virtualize(20) : rows)
        }
        _ = app.frame(at: 0)
        let r0 = try #require(app.element(byKey: "r0")?.rect)
        let r1 = try #require(app.element(byKey: "r1")?.rect)
        #expect(r1[1] - r0[1] - r0[3] == 7)
        #expect(abs(app.scrollMax64(forKey: "viewport").y - 2573) < 0.01)
        app.update(at: 0) { _, tx in tx.scrollIntoView("r99") }
        _ = app.frame(at: 0)
        let last = try #require(app.element(byKey: "r99")?.rect)
        #expect(abs(last[1] + last[3] - 120) < 0.01)
    }

    @Test func anOffscreenFocusRequestDoesNotReviveAfterBlurOrRemoval() {
        var doc = Document(240, focused: 180)
        doc.rows[190].focused = true
        let app = runtime(doc)
        #expect(app.state.rows[180].focused)
        #expect(!app.state.rows[190].focused)
        app.update(at: 0) { doc, _ in doc.rows[180].focused = false }
        _ = app.frame(at: 0)
        #expect(app.focusedKey == nil)
        app.update(at: 0) { doc, _ in doc.rows[190].focused = true }
        _ = app.frame(at: 0)
        #expect(app.state.rows[190].focused)
        app.update(at: 0) { doc, _ in doc.rows.removeLast(140) }
        _ = app.frame(at: 0)
        #expect(app.focusedKey == nil)
        app.update(at: 0) { doc, tx in
            doc.rows += Document(140, focused: -1).rows
            tx.scrollIntoView("b190")
        }
        _ = app.frame(at: 0)
        #expect(!app.state.rows[190].focused)
    }

    @Test func revealAndTypeInMiddleAndEndRows() throws {
        let app = runtime(Document(240, focused: 150))
        #expect(app.state.rows[150].focused)
        app.update(at: 0) { _, tx in tx.scrollIntoView("b150") }
        _ = app.frame(at: 1.0 / 120)
        try verify(app, "b150")
        for (row, suffix) in [(150, "!?#"), (239, "abc")] {
            let before = app.state.rows[row].text
            if row != 150 {
                app.update { doc, tx in
                    doc.rows[150].focused = false
                    doc.rows[row].focused = true
                    tx.scrollIntoView("b\(row)")
                }
            }
            for letter in suffix {
                let tick = app.currentTime + 1.0 / 120
                _ = app.ime(.commit(String(letter)), at: tick)
                _ = app.frame(at: tick)
                try verify(app, "b\(row)")
            }
            #expect(app.state.rows[row].text == before + suffix)
        }
    }

    @Test func arrowKeysTrackTheDrawnCaret() throws {
        var doc = Document(220, focused: -1)
        var tall = TextEdit((0..<16).map { "tall block line \($0)" }.joined(separator: "\n"))
        tall.focused = true
        tall.setCaret(0)
        doc.rows[160] = tall
        let app = runtime(doc)
        app.update(at: 0) { _, tx in tx.scrollIntoView("b160") }
        _ = app.frame(at: 1.0 / 120)
        app.wheel(WheelEvent(dy: 260), at: Vec2(320, 250), now: 2.0 / 120)
        _ = app.frame(at: 2.0 / 120)
        try verify(app, "b160")
        for i in 3..<18 {
            let now = Double(i) / 120
            _ = app.keyDown(KeyEvent(key: .arrowDown), at: now)
            _ = app.frame(at: now)
            try verify(app, "b160")
        }
    }
}
