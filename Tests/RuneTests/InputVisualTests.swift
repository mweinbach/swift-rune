import Testing
@testable import Rune

@Suite("Visual caret lines at key dispatch")
struct InputVisualTests {
    private struct Seen: Equatable {
        var line: Int?
        var total: Int?
        var top: Bool?
        var bottom: Bool?
        var textFocused: Bool

        init(_ line: Int?, _ total: Int?, _ top: Bool?, _ bottom: Bool?, focused: Bool = true) {
            self.line = line
            self.total = total
            self.top = top
            self.bottom = bottom
            self.textFocused = focused
        }

        init(_ tx: Tx) {
            let result = tx.inputVisualLine("prompt")
            self.init(result?.line, result?.total, tx.inputAtVisualEdge("prompt", top: true),
                      tx.inputAtVisualEdge("prompt", top: false), focused: tx.textFocused())
        }
    }

    private struct Composer {
        var edit: TextEdit
        var mounted = true
        var preview: [Seen] = []
        var seen: [Seen] = []
        var pathLine: Int?
        var invalidMatched = false
        var history: String?
    }

    private func make(
        _ text: String, width: Float = 132, single: Bool = false, secure: Bool = false,
        placeholder: String = "", geometry: [TextGeometryLine]? = nil, frame: Bool = true
    ) -> Runtime<Composer> {
        let rt = Runtime(state: Composer(edit: TextEdit(text, multiline: !single)),
                         viewport: Vec2(width, 240), pixelScale: 1) { model, _ in
            let root: El<Composer> = col().key("composer").wFull().hFull()
                .onKeyPreview { state, _, tx in
                    state.preview.append(Seen(tx))
                    return false
                }
            guard model.mounted else { return root }
            var input = textInput(key: "prompt", \Composer.edit)
                .wFull().h(220).autofocus().singleLine(single)
                .secure(secure).placeholder(placeholder)
                .onInputKey { state, event, tx in
                    let seen = Seen(tx)
                    state.seen.append(seen)
                    state.pathLine = tx.inputVisualLine("composer/prompt")?.line
                    state.invalidMatched = tx.inputVisualLine("") != nil
                        || tx.inputVisualLine("missing") != nil
                        || tx.inputVisualLine("composer") != nil
                    if event.key == .arrowUp && seen.top == true {
                        state.history = state.edit.text
                        state.edit.setText("previous")
                    } else if event.key == .arrowDown, seen.bottom == true, let draft = state.history {
                        state.edit.setText(draft)
                        state.history = nil
                    } else { return false }
                    state.edit.setCaret(state.edit.text.utf8.count)
                    return true
                }
            if let geometry { input = input.textGeometry(geometry) }
            return root.child(input)
        }
        if frame { _ = rt.frame(at: 0) }
        return rt
    }

    @Test func emptyFieldAndWrappingPlaceholderReportOneLine() {
        for rt in [make(""), make("", placeholder: String(repeating: "Hint ", count: 100)),
                   make(String(repeating: "words ", count: 80), single: true)] {
            #expect(rt.inputVisualLine("prompt")?.line == 0)
            #expect(rt.inputVisualLine("composer/prompt")?.total == 1)
            #expect(rt.inputAtVisualEdge("prompt", top: true) == true)
            #expect(rt.inputAtVisualEdge("prompt", top: false) == true)
            _ = rt.keyDown(KeyEvent(key: .arrowUp), at: 0.1)
            #expect(rt.state.seen == [Seen(0, 1, true, true)])
            #expect(rt.state.preview == rt.state.seen)
            #expect(rt.state.pathLine == 0)
            #expect(!rt.state.invalidMatched)
            #expect(rt.state.edit.text == "previous")
        }
    }

    @Test func waitingRunsPreserveTheirExactLineNumbersAtInputDispatch() throws {
        let row = "row 0000"
        let content = Array(repeating: row, count: 8_000).joined(separator: "\n")
        let rt = make(content, width: 500)
        let record = try #require(rt.nodeTextLayouts.values.first(where: { $0.isInput }))
        let paragraphs = try #require(record.box.paragraphs)
        #expect(paragraphs.waiting)
        #expect(record.box.paragraphLayoutID == paragraphs.id)
        #expect(paragraphs.paragraphs.count < 8_000)
        for i in [0, 1, 513, 4_000, 7_999] {
            let byte = i * (row.utf8.count + 1)
            rt.state.edit.setCaret(byte)
            let pos = try #require(rt.inputVisualLine("prompt"))
            #expect(pos.line == i)
            #expect(pos.total == 8_000)
            #expect(rt.inputAtVisualEdge("prompt", top: true) == (i == 0))
            #expect(rt.inputAtVisualEdge("prompt", top: false) == (i == 7_999))
        }
        _ = rt.keyDown(KeyEvent(key: .arrowUp), at: 0.1)
        #expect(rt.state.seen == [Seen(7_999, 8_000, false, true)])
        #expect(rt.state.preview == rt.state.seen)
    }

    @Test func consecutiveKeysUseLiveCaretAndNavigateHistoryOnlyAtEdges() {
        let rt = make("one\ntwo")
        rt.state.edit.setCaret(5)
        #expect(rt.inputVisualLine("prompt")?.line == 1)
        _ = rt.keyDown(KeyEvent(key: .arrowUp), at: 0.1)
        #expect(rt.state.edit.text == "one\ntwo")
        _ = rt.keyDown(KeyEvent(key: .arrowUp), at: 0.1)
        #expect(rt.state.seen == [Seen(1, 2, false, true), Seen(0, 2, true, false)])
        #expect(rt.state.preview == rt.state.seen)
        #expect(rt.state.edit.text == "previous")
        _ = rt.frame(at: 0.2)
        _ = rt.keyDown(KeyEvent(key: .arrowDown), at: 0.3)
        #expect(rt.state.seen.last == Seen(0, 1, true, true))
        #expect(rt.state.edit.text == "one\ntwo")
    }

    @Test func visualLinesRequireMountedNonsecureInputsAndTxOnlyWorksForKeys() {
        let rt = make("one\ntwo", frame: false)
        #expect(rt.inputVisualLine("prompt") == nil)
        #expect(rt.inputAtVisualEdge("prompt", top: true) == nil)
        _ = rt.frame(at: 0)
        #expect(rt.inputVisualLine("") == nil)
        #expect(rt.inputVisualLine("composer") == nil)
        #expect(rt.inputVisualLine("prompt")?.total == 2)
        rt.update { state, tx in
            state.seen.append(Seen(tx))
            state.mounted = false
        }
        #expect(rt.state.seen == [Seen(nil, nil, nil, nil)])
        _ = rt.frame(at: 0.2)
        #expect(rt.inputVisualLine("prompt") == nil)

        let secret = make("one\ntwo", secure: true)
        #expect(secret.inputVisualLine("prompt") == nil)
        #expect(secret.textLine("prompt", byteOffset: 0) == nil)
        _ = secret.keyDown(KeyEvent(key: .arrowUp), at: 0.2)
        #expect(secret.state.seen == [Seen(nil, nil, nil, nil)])
        #expect(secret.state.preview == secret.state.seen)
    }

    @Test func softWrapRespectsAffinityForLTRAndRTLMultibyteParagraphs() throws {
        for paragraph in ["the quick brown fox jumps over the lazy dog",
                          "مرحبا بالعالم هذا نص عربي جديد للاختبار"] {
            let rt = make(paragraph + "\nlast", width: 82)
            let first = try #require(rt.textLine("prompt", byteOffset: 0))
            let next = try #require(first.next)
            #expect(next > 0)
            #expect(next < paragraph.utf8.count)
            rt.state.edit.setCaret(next)
            rt.state.edit.caretAffinity = .upstream
            #expect(rt.inputVisualLine("prompt")?.line == 0)
            rt.state.edit.caretAffinity = .downstream
            #expect(rt.inputVisualLine("prompt")?.line == 1)
            #expect(rt.textLine("prompt", byteOffset: next)?.prev == 0)

            rt.state.edit.setCaret(paragraph.utf8.count + 1)
            rt.state.edit.caretAffinity = .upstream
            #expect(rt.inputAtVisualEdge("prompt", top: false) == true)
        }
    }

    @Test func explicitGeometryKeepsNewlineOnItsOwnRowAndSplitsSoftWrapByAffinity() {
        let lines = [
            TextGeometryLine(range: 0..<6, rect: [0, 0, 60, 16], carets: [0, 10, 20, 30, 40, 50, 60]),
            TextGeometryLine(range: 6..<11, rect: [0, 16, 50, 16], carets: [0, 10, 20, 30, 40, 50])
        ]
        for hard in [true, false] {
            let rt = make(hard ? "hello\nworld" : "hello world", geometry: lines)
            rt.state.edit.setCaret(6)
            rt.state.edit.caretAffinity = .upstream
            #expect(rt.inputVisualLine("prompt")?.line == (hard ? 1 : 0))
            #expect(rt.inputVisualLine("prompt")?.total == 2)
            rt.state.edit.caretAffinity = .downstream
            #expect(rt.inputVisualLine("prompt")?.line == 1)
        }
    }
}
