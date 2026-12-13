import Testing
@testable import Rune
@testable import RuneKit

@Suite("Delayed clipboard values and acknowledgements")
struct LazyCopyButtonTests {
    private struct Model {
        var payload: String?
        var copy = CopyButtonState()
        var calls = 0
        var successes = 0
    }
    private typealias Spec = CopyButton<Model>

    @Test func lazyOnlyComputesWhenPressedAndNilSkipsAllAutomaticEffects() throws {
        let runtime = Runtime(state: Model(), viewport: Vec2(420, 240)) { state, _ in
            let k = Kit.neutral(dark: true)
            let live = Spec.lazy(key: "live") { state in
                state.calls += 1
                return state.payload
            }.bind(state.copy, \.copy).duration(0.75).copiedLabel("Just copied").onCopy { state, _ in
                if state.copy.isCopied { state.successes += 1 }
            }
            return col()
                .child(live.build(k))
                .child(live.disabled().build(k).key("off"))
                .child(Spec.lazyAny(key: "any") { "independent" }.showLabel().build(k))
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.state.calls == 0)
        _ = runtime.accessibilityAction("off", .press, at: 0.01)
        #expect(runtime.state.calls == 0)
        #expect(runtime.accessibilityAction("live", .press, at: 0.1))
        _ = runtime.frame(at: 0.1)
        #expect(runtime.state.calls == 1 && runtime.state.successes == 0)
        #expect(!runtime.state.copy.isCopied && runtime.a11yAnnouncement.words == nil)
        #expect(runtime.takeClipboardWrite() == nil)
        runtime.update { state, _ in state.payload = "ready\nβ" }
        _ = runtime.frame(at: 0.2)
        #expect(runtime.state.calls == 1)
        #expect(runtime.accessibilityAction("live", .press, at: 0.3))
        _ = runtime.frame(at: 0.3)
        #expect(runtime.state.calls == 2 && runtime.state.successes == 1)
        #expect(runtime.clipboard.text == "ready\nβ")
        #expect(runtime.a11yAnnouncement.words?.text == "Just copied")
        let due = try #require(runtime.state.copy.due).due
        #expect(abs(due - 1.05) < 1e-6)
        #expect(runtime.accessibilityAction("any", .press, at: 0.4))
        _ = runtime.frame(at: 0.4)
        #expect(runtime.clipboard.text == "independent")
    }

    @Test func deferredNeverCopiesOrConfirmsUnlessRequestedByTheHandler() {
        let runtime = Runtime(state: Model(), viewport: Vec2(320, 200)) { state, _ in
            let k = Kit.neutral(dark: false)
            let handler = TxHandler { (state: inout Model, _: inout Tx) in state.calls += 1 }
            let manual = Spec.deferred(key: "manual").onCopyHandler(handler)
                .bind(state.copy, \.copy).showLabel()
            let copy = Spec.onPressTx(key: "acknowledge") { state, tx in
                state.calls += 1
                tx.copyThen("ack") { (state: inout Model, status, tx) in
                    if case .success = status {
                        state.successes += 1
                        state.copy.triggerTx(1, &tx)
                        tx.announce("Confirmed", .polite)
                    }
                }
            }.bind(state.copy, \.copy)
            return col().child(manual.build(k)).child(copy.build(k)).child(Spec.deferred(key: "empty").build(k))
        }
        runtime.useClipboard(.memory())
        _ = runtime.frame(at: 0)
        _ = runtime.accessibilityAction("empty", .press, at: 0.01)
        #expect(runtime.accessibilityAction("manual", .press, at: 0.1))
        _ = runtime.frame(at: 0.1)
        #expect(runtime.state.calls == 1 && runtime.state.successes == 0)
        #expect(!runtime.state.copy.isCopied && runtime.a11yAnnouncement.words == nil)
        #expect(runtime.clipboard.text != "ack")
        #expect(runtime.accessibilityAction("acknowledge", .press, at: 0.2))
        _ = runtime.frame(at: 0.2)
        #expect(runtime.state.calls == 2 && runtime.state.successes == 1)
        #expect(runtime.state.copy.isCopied)
        #expect(runtime.clipboard.text == "ack")
        #expect(runtime.a11yAnnouncement.words?.text == "Confirmed")
    }
}
