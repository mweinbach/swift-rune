// crates/rune/tests/public_api/paste_requests.rs
import Rune
import Testing

@Suite("Public clipboard requests for custom hosts")
@MainActor
struct PasteRequestAPITests {
    private struct Model {
        var edit = TextEdit()
        var submissions: [String] = []
        var received: [ClipboardContent] = []
        var reads: [String] = []
    }

    private let paste = KeyEvent(key: .command("v"), mods: Mods(ctrl: true, cmd: true))

    private func make(focused: Bool = true) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            var input = textInput(key: "field", \Model.edit).size(200, 32).singleLine()
                .onSubmit { state, value, _ in state.submissions.append(value) }
            if focused { input = input.autofocus() }
            return col().size(300, 200)
                .onPasteContent { state, content, _ in state.received.append(content) }
                .child(input)
        }
        rt.setKeyPlatform(.linux)
        rt.setSystemCaretBlink(nil)
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func keysUpdatesAndMergedTransactionsDrainOnceInOrder() throws {
        let rt = make()
        #expect(rt.takePasteRequests().isEmpty)
        #expect(rt.keyDown(paste, at: 0))
        _ = rt.frame(at: 0)
        let first: PasteRequest = try #require(rt.takePasteRequests().first)
        #expect(first.id > 0 && first.target != nil)
        #expect(rt.takePasteRequests().isEmpty)
        rt.update { _, tx in
            tx.requestPaste()
            var other = Tx()
            other.requestPaste()
            other.requestPaste()
            tx.merge(other)
        }
        let batch = rt.takePasteRequests()
        #expect(batch.map(\.id) == [first.id + 1, first.id + 2, first.id + 3])
        #expect(batch.allSatisfy { $0.target == first.target })
        #expect(rt.takePasteRequests().isEmpty)
        #expect(!rt.completePaste(0, ClipboardContent("unknown")))
        for req in batch.reversed() {
            #expect(!rt.completePaste(req.id, ClipboardContent(String(req.id))))
        }
        #expect(rt.completePaste(first.id, ClipboardContent("first")))
        #expect(!rt.completePaste(first.id, ClipboardContent("duplicate")))
        #expect(rt.hasPendingInput && !rt.hasPendingPaste)
        _ = rt.frame(at: 0)
        #expect(rt.state.edit.text == "first" + batch.map { String($0.id) }.joined())
    }

    @Test(arguments: [false, true])
    func replyReleasesTypingImeAndSubmit(denied: Bool) throws {
        let rt = make()
        _ = rt.keyDown(paste, at: 0)
        _ = rt.keyDown(KeyEvent(key: .text("a")), at: 0)
        _ = rt.ime(.commit("!"), at: 0)
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0)
        _ = rt.frame(at: 0)
        #expect(rt.state.edit.text.isEmpty && rt.state.submissions.isEmpty)
        #expect(rt.nextWake() == 0.5)
        let req = try #require(rt.takePasteRequests().first)
        #expect(rt.completePaste(req.id, denied ? nil : ClipboardContent("before-")))
        #expect(!rt.hasPendingPaste && rt.hasPendingInput)
        #expect(rt.nextWake() == nil)
        _ = rt.frame(at: 0)
        #expect(rt.state.submissions == [denied ? "a!" : "before-a!"])
        rt.update { _, tx in tx.requestPaste() }
        let idle = try #require(rt.takePasteRequests().first)
        #expect(!rt.completePaste(idle.id, nil))
        #expect(!rt.hasPendingPaste)
    }

    @Test func logicalDeadlineReleasesKeysAndKeepsOneLateReply() throws {
        let rt = make()
        _ = rt.keyDown(paste, at: 0)
        _ = rt.keyDown(KeyEvent(key: .text("w")), at: 0)
        _ = rt.frame(at: 0)
        let req = try #require(rt.takePasteRequests().first)
        #expect(rt.wakeDeadline() == 0.5)
        _ = rt.frame(at: 0.25)
        #expect(rt.nextWake() == 0.25 && rt.state.edit.text.isEmpty)
        _ = rt.frame(at: 0.5)
        #expect(!rt.hasPendingPaste && rt.nextWake() == nil)
        #expect(rt.state.edit.text == "w")
        #expect(rt.completePaste(req.id, ClipboardContent("-late")))
        #expect(!rt.completePaste(req.id, ClipboardContent("-twice")))
        _ = rt.frame(at: 0.5)
        #expect(rt.state.edit.text == "w-late")
    }

    @Test func rootRepliesAreSanitizedAndOrdered() throws {
        let rt = make(focused: false)
        rt.update { _, tx in
            tx.requestPaste()
            tx.requestPaste()
        }
        let req = rt.takePasteRequests()
        try #require(req.count == 2)
        #expect(req.allSatisfy { $0.target == nil })
        #expect(!rt.completePaste(req[1].id, ClipboardContent("second")))
        #expect(rt.hasPendingPaste)
        let payload = ClipboardContent("hi", html: "<script>alert(1)</script><b>hi</b>")
        #expect(rt.completePaste(req[0].id, payload))
        _ = rt.frame(at: 0)
        #expect(rt.state.received.map(\.text) == ["hi", "second"])
        #expect(rt.state.received.first?.html == "<b>hi</b>")
    }

    @Test func localClipboardReadsNeverConsumeHostPastes() throws {
        let rt = make(focused: false)
        let board = Clipboard(kind: .memory)
        board.writeText("local")
        rt.useClipboard(board)
        rt.useHostPasteRequests()
        rt.update { _, tx in tx.requestPaste() }
        rt.useHostPasteRequests(false)
        rt.update { _, tx in
            tx.requestPaste()
            tx.readClipboard { (state: inout Model, content, _) in state.reads.append(content.text) }
        }
        let host = rt.takePasteRequests()
        try #require(host.count == 1)
        #expect(rt.completePaste(host[0].id, ClipboardContent("host")))
        _ = rt.frame(at: 0)
        #expect(rt.state.received.map(\.text) == ["host", "local"])
        #expect(rt.state.reads == ["local"])
    }
}
