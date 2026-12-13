import Foundation
import Testing
@testable import Rune

@Suite("Clipboard reads preserve edit order")
@MainActor
struct PasteQueueTests {
    private struct Model {
        var first = TextEdit("")
        var second = TextEdit("")
        var submitted: [String] = []
        var pasted: [String] = []
    }

    private static let paste = KeyEvent(key: .command("v"), mods: Mods(ctrl: true, cmd: true))

    private func make(hosted: Bool = true) -> Runtime<Model> {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            col().size(300, 200)
                .onPaste { model, text, _ in model.pasted.append(text) }
                .child(textInput(key: "first", \Model.first).size(200, 32).singleLine().autofocus()
                    .onSubmit { model, text, _ in model.submitted.append(text) })
                .child(textInput(key: "second", \Model.second).size(200, 32).singleLine())
        }
        rt.setKeyPlatform(.linux)
        rt.setSystemCaretBlink(nil)
        rt.clipboardRouting.hostAnswersRequests = hosted
        _ = rt.frame(at: 0)
        return rt
    }

    private func type(_ text: String, into rt: Runtime<Model>, at now: Double = 0) {
        for letter in text { _ = rt.keyDown(KeyEvent(key: .text(String(letter))), at: now) }
    }

    @Test func typingAcrossFramesAndImmediateNewDispatch() throws {
        let rt = make()
        #expect(rt.keyDown(Self.paste, at: 0))
        type("ab", into: rt)
        _ = rt.frame(at: 0.01)
        #expect(rt.state.first.text.isEmpty)
        let request = try #require(rt.takePasteRequests().first)
        #expect(request.target == rt.focusedPath)
        type("c", into: rt, at: 0.02)
        #expect(rt.clipboardRouting.pastes.bufferedCount == 3)
        #expect(rt.completePaste(request.id, ClipboardContent("clip:")))
        // The reply has arrived but a frame hasn't run. A later key cannot overtake it.
        type("d", into: rt, at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.first.text == "clip:abcd")
        #expect(!rt.completePaste(request.id, ClipboardContent("duplicate")))
        #expect(!rt.hasPendingPaste)
    }

    @Test func submitAndImeWaitForEarlierPaste() throws {
        let rt = make()
        _ = rt.keyDown(Self.paste, at: 0)
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0)
        _ = rt.frame(at: 0)
        #expect(rt.state.submitted.isEmpty)
        let paste = try #require(rt.takePasteRequests().first)
        #expect(rt.completePaste(paste.id, ClipboardContent("ship it")))
        _ = rt.frame(at: 0)
        #expect(rt.state.submitted == ["ship it"])

        let ime = make()
        _ = ime.keyDown(Self.paste, at: 0)
        _ = ime.ime(.commit("世界"), at: 0)
        _ = ime.frame(at: 0)
        #expect(ime.state.first.text.isEmpty)
        let request = try #require(ime.takePasteRequests().first)
        #expect(ime.completePaste(request.id, ClipboardContent("你好")))
        _ = ime.frame(at: 0)
        #expect(ime.state.first.text == "你好世界")
    }

    @Test func outOfOrderRepliesAndInterleavedCommands() throws {
        let rt = make()
        _ = rt.keyDown(Self.paste, at: 0)
        _ = rt.keyDown(Self.paste, at: 0)
        type("!", into: rt)
        let both = rt.takePasteRequests()
        try #require(both.count == 2)
        #expect(both[0].id < both[1].id)
        #expect(!rt.completePaste(both[1].id, ClipboardContent("[2]")))
        #expect(!rt.completePaste(both[1].id, ClipboardContent("duplicate")))
        _ = rt.frame(at: 0)
        #expect(rt.state.first.text.isEmpty)
        #expect(rt.completePaste(both[0].id, ClipboardContent("[1]")))
        _ = rt.frame(at: 0)
        #expect(rt.state.first.text == "[1][2]!")

        _ = rt.keyDown(Self.paste, at: 0)
        type("a", into: rt)
        _ = rt.keyDown(Self.paste, at: 0)
        type("b", into: rt)
        let first = rt.takePasteRequests()
        try #require(first.count == 1)
        #expect(rt.completePaste(first[0].id, ClipboardContent("x")))
        _ = rt.frame(at: 0)
        #expect(rt.state.first.text == "[1][2]!xa")
        let second = rt.takePasteRequests()
        try #require(second.count == 1)
        #expect(rt.completePaste(second[0].id, ClipboardContent("y")))
        _ = rt.frame(at: 0)
        #expect(rt.state.first.text == "[1][2]!xayb")
    }

    @Test func txAndFieldMenuRequestsHaveIndependentIDs() throws {
        let rt = make()
        rt.update { _, tx in tx.requestPaste() }
        rt.update { _, tx in tx.requestPaste() }
        #expect(rt.performEditAction(.paste, at: 0))
        #expect(rt.performEditAction(.paste, at: 0))
        let requests = rt.takePasteRequests()
        try #require(requests.count == 4)
        for i in requests.indices.reversed() {
            #expect(rt.completePaste(requests[i].id, ClipboardContent(String(i))) == (i == 0))
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.first.text == "0123")
    }

    @Test func cancelOnFocusChangeBlurOrKeysLost() throws {
        for expired in [false, true] {
            for edge in 0...3 {
                let rt = make()
                _ = rt.keyDown(Self.paste, at: 0)
                if !expired { type("stale", into: rt) }
                let request = try #require(rt.takePasteRequests().first)
                if expired {
                    _ = rt.frame(at: 0.5)
                    #expect(rt.clipboardRouting.pastes.expiredCount == 1)
                }
                switch edge {
                case 0:
                    rt.update { _, tx in tx.focus("second") }
                    _ = rt.frame(at: 0.6)
                    rt.update { _, tx in tx.focus("first") }
                    _ = rt.frame(at: 0.7)
                case 1:
                    rt.dispatchFocus(false, at: 0.6)
                    rt.dispatchFocus(true, at: 0.7)
                case 2: _ = rt.keysLost()
                default: _ = rt.dispatchClose()
                }
                #expect(!rt.hasPendingPaste && rt.clipboardRouting.pastes.expiredCount == 0)
                #expect(!rt.completePaste(request.id, ClipboardContent("wrong")))
                _ = rt.frame(at: 0.8)
                #expect(rt.state.first.text.isEmpty && rt.state.second.text.isEmpty && rt.state.pasted.isEmpty)
            }
        }
    }

    @Test func timeoutEmptyAndLateReplies() throws {
        let rt = make()
        _ = rt.keyDown(Self.paste, at: 0)
        type("abc", into: rt)
        let empty = try #require(rt.takePasteRequests().first)
        #expect(rt.completePaste(empty.id, nil))
        _ = rt.frame(at: 0)
        #expect(rt.state.first.text == "abc")
        _ = rt.keyDown(Self.paste, at: 0)
        type("xyz", into: rt)
        let late = try #require(rt.takePasteRequests().first)
        #expect(rt.wakeDeadline() == 0.5)
        _ = rt.frame(at: 0.25)
        #expect(rt.state.first.text == "abc")
        _ = rt.frame(at: 0.5)
        #expect(rt.state.first.text == "abcxyz")
        #expect(rt.wakeDeadline() == nil)
        #expect(rt.completePaste(late.id, ClipboardContent("-late")))
        #expect(!rt.completePaste(late.id, ClipboardContent("duplicate")))
        _ = rt.frame(at: 0.55)
        #expect(rt.state.first.text == "abcxyz-late")
    }

    @Test func boundsAndOverflowKeepAllTypingAndBoundLateReplies() throws {
        let rt = make()
        for _ in 0..<20 { _ = rt.keyDown(Self.paste, at: 0) }
        #expect(rt.clipboardRouting.pastes.pendingCount == 16)
        rt.cancelPendingPastes()
        _ = rt.keyDown(Self.paste, at: 0)
        let letters = "A" + String(repeating: "x", count: 63) + "Z"
        type(letters, into: rt)
        _ = rt.frame(at: 0)
        #expect(rt.state.first.text == letters)
        #expect(!rt.hasPendingPaste && rt.clipboardRouting.pastes.bufferedCount == 0)
        let late = try #require(rt.takePasteRequests().first)
        #expect(rt.completePaste(late.id, ClipboardContent("-late")))
        _ = rt.frame(at: 0)
        #expect(rt.state.first.text == letters + "-late")
        var queue = PasteQueue()
        let enqueued = queue.enqueue(target: nil, now: 0)
        let evicted = try #require(enqueued)
        for i in 1...16 {
            queue.expire(at: Double(i))
            queue.enqueue(target: nil, now: Double(i))
        }
        queue.expire(at: 17)
        #expect(queue.expiredCount == 16)
        let resolved = queue.resolve(id: evicted.id, content: ClipboardContent("old"))
        #expect(!resolved)
        #expect(queue.takeOutbound().count == 16)
    }

    @Test func physicalPressReleaseAndRepeatedPaste() throws {
        let rt = make()
        let v = PhysicalInput.key(key: .keyV, mods: Self.paste.mods, pressed: true, repeat: false)
        _ = rt.physicalInput(v, fallbackKey: Self.paste, at: 0)
        _ = rt.physicalInput(v, fallbackKey: Self.paste, at: 0)
        _ = rt.physicalInput(.key(key: .keyA, mods: .none, pressed: true, repeat: false),
                             fallbackKey: KeyEvent(key: .text("a")), at: 0)
        _ = rt.physicalInput(.key(key: .keyA, mods: .none, pressed: false, repeat: false), at: 0)
        let requests = rt.takePasteRequests()
        try #require(requests.count == 2)
        #expect(rt.clipboardRouting.pastes.bufferedCount == 2)
        for request in requests { _ = rt.completePaste(request.id, ClipboardContent("+")) }
        _ = rt.frame(at: 0)
        #expect(rt.state.first.text == "++a")
    }

    @Test func memoryBoardRetainsSynchronousOrdering() {
        let rt = make(hosted: false)
        let board = Clipboard(kind: .memory)
        rt.useClipboard(board)
        board.writeText("clip")
        _ = rt.keyDown(Self.paste, at: 0)
        _ = rt.keyDown(Self.paste, at: 0)
        type("!", into: rt)
        #expect(rt.state.first.text == "clipclip!")
        #expect(!rt.hasPendingPaste && rt.takePasteRequests().isEmpty)
    }
}
