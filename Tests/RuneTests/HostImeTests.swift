import Testing
@testable import Rune

@Suite("Host IME wake and composition ownership")
@MainActor
struct HostImeTests {
    struct Field {
        var edit = TextEdit()
    }

    private func makeField() -> Runtime<Field> {
        let runtime = Runtime(state: Field(), viewport: Vec2(300, 60)) { _, _ in
            textInput(key: "field", \Field.edit).w(280).h(40)
        }
        _ = runtime.frame(at: 0)
        runtime.update { _, tx in tx.focus("field") }
        _ = runtime.frame(at: 0.01)
        return runtime
    }

    @Test func emptyAcksDoNotQueueWorkOrBreakIdle() {
        let runtime = makeField()
        let count = runtime.commitCount
        let clear = ImeEvent.preedit("", cursorUTF8: nil, clauses: [])
        for _ in 0..<100 {
            #expect(!runtime.dispatchImeEvent(clear, recordReleaseGuard: true, at: 0.02, hostArrival: true))
            #expect(!runtime.dispatchImeEvent(.commit(""), at: 0.02))
            #expect(!runtime.dispatchImeEvent(.enabled, at: 0.02))
            #expect(!runtime.dispatchImeEvent(.disabled, at: 0.02))
        }
        #expect(runtime.commitCount == count)
        #expect(!runtime.hasPendingInput)
        #expect(!runtime.hasPendingCommit)
        #expect(runtime.state.edit.text.isEmpty)
    }

    @Test func disableCancelsDirectAndHostPreeditAndRestoresTheDocumentFeed() {
        let runtime = makeField()
        #expect(runtime.dispatchImeEvent(.commit("A😀中"), at: 0.02))
        let document = runtime.focusedImeSnapshot()
        #expect(document?.text == "A😀中")
        for direct in [true, false] {
            let pre = ImePreedit(text: "에", cursorUTF8: 0..<3, clauses: [ImeClause(utf8Range: 0..<3, isTarget: true)])
            let began = direct ? runtime.ime(.preedit(pre), at: 0.03) :
                runtime.dispatchImeEvent(.preedit(pre.text, cursorUTF8: pre.cursorUTF8, clauses: pre.clauses), at: 0.03)
            #expect(began && runtime.isAnyImeComposing)
            #expect(runtime.focusedImeSnapshot() == nil)
            #expect(runtime.dispatchImeEvent(.disabled, at: 0.04))
            #expect(!runtime.isAnyImeComposing)
            #expect(runtime.focusedImeSnapshot() == document)
            #expect(!runtime.dispatchImeEvent(.disabled, at: 0.05))
        }
    }

    @Test func applicationGetsOneClearBeforeDisable() {
        let runtime = Runtime(state: [Ime](), viewport: Vec2(300, 60)) { _, _ in
            el().size(2, 20).imeCursor()
        }
        runtime.onIme = { state, ime, _ in state.append(ime); return true }
        _ = runtime.frame(at: 0)
        let composing = ImeEvent.preedit("ka", cursorUTF8: 2..<2, clauses: [])
        for event in [ImeEvent.enabled, .enabled, composing, .disabled, .disabled] {
            _ = runtime.dispatchImeEvent(event, at: 0.01)
        }
        #expect(runtime.state == [.enabled, composing.shellEvent, .preedit(ImePreedit(text: "")), .disabled])
        #expect(!runtime.isAnyImeComposing)
    }
}

@Suite("AppKit marked text and mouse focus handoff")
struct MacOSMarkedPressTests {
    @Test func onlyAnOpenCompositionUsesTheInputContext() {
        var state = MacOSMarkedPress()
        let idle = state.begin(marked: false)
        #expect(!idle && !state.handling)
        let active = state.begin(marked: true)
        let reentrant = state.begin(marked: true)
        #expect(active && !reentrant)
        state.cancel()
        let action = state.finish(marked: true, fallback: "가")
        #expect(action == .none && !state.handling)
    }

    @Test func insertionUnmarkAndFallbackNeverCommitTwice() {
        for marked in [true, false] {
            for inserted in [true, false] {
                for fallback in ["", "にほん", "a\u{7f}", "\n", "é"] {
                    var state = MacOSMarkedPress()
                    _ = state.begin(marked: true)
                    if inserted { state.inserted() }
                    let result = state.finish(marked: marked, fallback: fallback)
                    let commit = !inserted && ["にほん", "é"].contains(fallback)
                    #expect((result == .clear || result == .clearAndCommit) == marked)
                    #expect((result == .commit || result == .clearAndCommit) == commit)
                    let repeatFinish = state.finish(marked: marked, fallback: fallback)
                    #expect(repeatFinish == .none)
                }
            }
        }
    }
}
