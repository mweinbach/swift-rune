import Foundation
import Testing
@testable import Rune

@Suite @MainActor
struct WebClipboardTests {
    private struct Form {
        var edit: TextEdit
        var observed: String?
    }

    private func form(_ edit: TextEdit, secure: Bool = false) -> WebAppHost<Form> {
        let spec = AppSpec<Form>(title: "Clipboard", size: Vec2(200, 50), state: Form(edit: edit)) { _, _ in
            textInput(key: "entry", \.edit).w(150).h(45).secure(secure)
        }
        let host = WebAppHost(spec: spec)
        _ = host.runtime.frame(at: 0)
        _ = host.runtime.accessibilityAction("entry", .press, at: 0.01)
        host.syncField(activate: true)
        return host
    }

    private func requests(_ bytes: Data?) throws -> [[String: Any]] {
        let data = try #require(bytes)
        let json = try JSONSerialization.jsonObject(with: data)
        return try #require(json as? [[String: Any]])
    }

    @Test func selectingTextReadsBothOverridesOnDemand() throws {
        let spec = AppSpec<Bool>(title: "Copy", size: Vec2(300, 100), state: false) { plainOnly, _ in
            text("Hello world").key("content").size(260, 40).selectable(true)
                .selectionCopy { _ in "plain" }
                .selectionCopyHtml { _ in plainOnly ? nil : "<b>formatted</b>" }
        }
        let host = WebAppHost(spec: spec)
        let clipboard = WebClipboardSession(host)
        _ = host.runtime.renderFrame(at: 0)
        #expect(!clipboard.copySelection(forCut: false))
        let mods = KeyPlatform.current == .mac ? Mods(cmd: true) : Mods(ctrl: true)
        _ = host.runtime.keyDown(KeyEvent(key: .command("a"), mods: mods), at: 0.01)
        _ = host.runtime.renderFrame(at: 0.02)
        #expect(clipboard.copySelection(forCut: false))
        let first = try #require(try requests(clipboard.takeRequests()).first?["content"] as? [String: Any])
        #expect(first["text"] as? String == "plain")
        #expect(first["html"] as? String == "<b>formatted</b>")
        host.runtime.update(at: 0.03) { state, _ in state = true }
        _ = host.runtime.renderFrame(at: 0.03)
        #expect(clipboard.copySelection(forCut: false))
        let next = try #require(try requests(clipboard.takeRequests()).first?["content"] as? [String: Any])
        #expect(next["html"] == nil)
    }

    @Test func browserPrimaryChordsCopyBothSelectedParagraphs() throws {
        for mac in [true, false] {
            let host = WebAppHost(spec: AppSpec(title: "Selection", size: Vec2(400, 200), state: ()) { _, _ in
                col().key("doc").selectionGroup(true)
                    .child(text("First paragraph").key("p1").font(Tok.Typography.body).selectable(true))
                    .child(text("Second paragraph").key("p2").font(Tok.Typography.body).selectable(true))
            })
            let session = WebBrowserSession(host)
            _ = host.runtime.frame(at: 0)
            host.runtime.pointerDown(at: Vec2(12, 8), at: 0)
            host.runtime.pointerUp(at: Vec2(12, 8), at: 0)
            _ = host.runtime.frame(at: 0)
            for letter in ["a", "c"] {
                let event: [String: Any] = ["kind": "key", "key": letter, "code": "Key" + letter.uppercased(),
                                             "meta": mac, "ctrl": !mac, "isMac": mac, "repeat": false]
                let data = try JSONSerialization.data(withJSONObject: event)
                #expect(session.send(data, at: 0.1))
            }
            _ = host.runtime.frame(at: 0.1)
            let payload = try #require(try requests(session.takeClipboard()).first?["content"] as? [String: Any])
            #expect(payload["text"] as? String == "First paragraph\nSecond paragraph")
        }
    }

    @Test func cutOnlyMutatesAfterTheBrowserAcceptsTheCopy() throws {
        let host = form(TextEdit("Rune 🦦"))
        host.runtime.state.edit.selectAll()
        let clipboard = WebClipboardSession(host)
        #expect(!clipboard.finishCut(at: 0.02))
        #expect(clipboard.copySelection(forCut: true))
        _ = clipboard.takeRequests()
        clipboard.cancelCut()
        #expect(!clipboard.finishCut(at: 0.03))
        #expect(clipboard.copySelection(forCut: true))
        let copy = try #require(try requests(clipboard.takeRequests()).first)
        #expect(copy["operation"] as? String == "selection")
        #expect((copy["content"] as? [String: Any])?["text"] as? String == "Rune 🦦")
        #expect(host.runtime.state.edit.text == "Rune 🦦")
        #expect(clipboard.finishCut(at: 1))
        #expect(host.runtime.state.edit.text.isEmpty)
        #expect(clipboard.takeRequests() == nil)
    }

    @Test func secureCopyAndCutDoNotReleaseOrDeleteSelectedText() throws {
        let host = form(TextEdit("private"), secure: true)
        host.runtime.state.edit.selectAll()
        let clipboard = WebClipboardSession(host)
        #expect(!clipboard.copySelection(forCut: false))
        #expect(!clipboard.copySelection(forCut: true))
        #expect(!clipboard.finishCut(at: 1))
        #expect(clipboard.takeRequests() == nil)
        #expect(host.runtime.state.edit.text == "private")
        #expect(clipboard.paste(WebClipboardContent(ClipboardContent("replacement")), at: 2))
        #expect(host.runtime.state.edit.text == "replacement")
        #expect(host.fieldMirror?.text == "")
    }

    @Test func eventImagePasteUsesTheOrderedReadQueueAndIgnoresStaleFiles() throws {
        struct State {
            var edit = TextEdit("original")
            var pastedImages: [ClipboardImage] = []
        }
        let spec = AppSpec<State>(title: "Clipboard", size: Vec2(200, 50), state: State()) { _, _ in
            textInput(key: "entry", \.edit).w(150).h(45).onInputPaste { state, value, _ in
                if let image = value.image { state.pastedImages.append(image) }
                return true
            }
        }
        let host = WebAppHost(spec: spec)
        let rt = host.runtime
        let clipboard = WebClipboardSession(host)
        _ = rt.frame(at: 0)
        _ = rt.accessibilityAction("entry", .press, at: 0.01)
        let image = try #require(ClipboardImage.fromRGBA(width: 1, height: 1, rgba: Data([120, 40, 70, 255])))
        let payload = WebClipboardContent(ClipboardContent("", image: image))
        #expect(clipboard.prepareImagePaste())
        let op = try #require(try requests(clipboard.takeRequests()).first)
        #expect(op["operation"] as? String == "eventRead")
        #expect(op["forms"] as? String == "all")
        let id = try #require(op["id"] as? String)
        #expect(clipboard.finishRead(id, value: payload))
        #expect(!clipboard.finishRead(id, value: payload))
        _ = rt.frame(at: 0.02)
        #expect(rt.state.pastedImages == [image])
        #expect(clipboard.prepareImagePaste())
        let stale = try #require(try requests(clipboard.takeRequests()).first?["id"] as? String)
        rt.focusedPath = nil
        var stalePayload = payload
        stalePayload.files = [WebFileDescriptor(id: 100, name: "private", size: 12)]
        #expect(clipboard.finishRead(stale, value: stalePayload))
        _ = rt.frame(at: 0.03)
        #expect(clipboard.takePastedWebFiles().isEmpty)
        #expect(rt.state.pastedImages == [image])
        #expect(rt.state.edit.text == "original")
    }

    @Test func asyncPasteChecksItsOriginalFieldAndRefusedReadsAnswerOnce() throws {
        let host = form(TextEdit("before"))
        let clipboard = WebClipboardSession(host)
        let rt = host.runtime
        rt.clipboard = ClipboardContent("stale")
        var tx = Tx()
        tx.requestPaste()
        tx.readClipboard { (state: inout Form, content, _) in state.observed = content.text }
        rt.latchClipboardRequests(tx)
        let ops = try requests(clipboard.takeRequests())
        #expect(ops.count == 2)
        let paste = try #require(ops[0]["id"] as? String)
        let read = try #require(ops[1]["id"] as? String)
        rt.focusedPath = nil
        #expect(clipboard.finishRead(paste, value: WebClipboardContent(ClipboardContent("wrong target"))))
        #expect(!clipboard.finishRead(paste, value: WebClipboardContent(ClipboardContent("duplicate"))))
        #expect(clipboard.finishRead(read, value: nil))
        #expect(!clipboard.finishRead(read, value: WebClipboardContent(ClipboardContent("duplicate"))))
        _ = rt.frame(at: 2)
        #expect(rt.state.edit.text == "before")
        #expect(rt.state.observed == "")
    }
}
