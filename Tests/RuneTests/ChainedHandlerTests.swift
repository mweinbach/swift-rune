import Testing
@testable import Rune

@Suite("Typed handler chains")
struct ChainedHandlerTests {
    struct State {
        var edit = TextEdit("value")
        var events: [String] = []
        var boxes: [[Float]] = []
        var layered = false
    }

    @Test func pressPromotesEmptySlotAndPreservesStatelessCallback() {
        let button: El<State> = el().chainOnPressTx { state, _ in state.events.append("first") }
        #expect(button.role == .button && button.focusable)
        let toggle: El<State> = el().role(.checkbox).chainOnPressTx { _, _ in }
        #expect(toggle.role == .checkbox)
        var calls = 0
        let stacked: El<State> = el().onPressTxAny { tx in
            calls += 1
            tx.liveOnly()
        }.chainOnPressTx { state, tx in
            state.events.append("second")
            tx.localOnly()
        }.chainOnPressTx { state, tx in
            state.events.append("third")
            tx.liveOnly()
        }
        var state = State(), tx = Tx()
        stacked.handlers.onClick?(&state, &tx)
        #expect(calls == 1)
        #expect(state.events == ["second", "third"])
        #expect(tx.localOnlyRequested && !tx.liveOnlyRequested)
    }

    @MainActor @Test func chainingDoesNotAddAWrapperOrChangeTheNodeID() throws {
        let rt = Runtime(state: State(), viewport: Vec2(200, 100), pixelScale: 1) { state, _ in
            let child: El<State> = el().key("node").size(80, 20).focusable()
            if !state.layered { return child }
            return child.chainOnKey { state, _, _ in state.events.append("key"); return false }
                .chainOnKey { state, _, _ in state.events.append("more"); return true }
        }
        _ = rt.frame(at: 0)
        let before = try #require(rt.flatNodes.first { $0.key == "node" })
        rt.update { state, tx in state.layered = true; tx.focus("node") }
        _ = rt.frame(at: 0.1)
        let after = try #require(rt.flatNodes.first { $0.key == "node" })
        #expect(before.path == after.path)
        #expect(rt.flatNodes.count == 1)
        #expect(rt.focusedKey == "node")
        #expect(rt.keyDown(KeyEvent(key: .enter), at: 0.2))
        #expect(rt.state.events == ["key", "more"])
    }

    @Test func previewRunsOutermostFirstAndBubbleRunsInnermostFirst() {
        var state = State(), tx = Tx()
        let button: El<State> = el()
            .chainOnKeyPreview { _, _, _ in Issue.record("inner preview after consumption"); return true }
            .chainOnKeyPreview { state, _, tx in
                state.events.append(tx.staysLocal ? "dirty" : "middle preview")
                return true
            }
            .chainOnKeyPreview { state, _, tx in
                state.events.append("outer preview")
                tx.liveOnly()
                return false
            }
            .chainOnKey { state, _, tx in state.events.append("inner key"); tx.localOnly(); return false }
            .chainOnKey { state, _, tx in state.events.append(tx.staysLocal ? "dirty" : "middle key"); return true }
            .chainOnKey { _, _, _ in Issue.record("outer key after consumption"); return false }
        let event = KeyEvent(key: .enter)
        #expect(button.handlers.onKeyPreview?(&state, event, &tx) == true)
        #expect(button.handlers.onKey?(&state, event, &tx) == true)
        #expect(state.events == ["outer preview", "middle preview", "inner key", "middle key"])
    }

    @Test func keyUpAndInputChainsDropDeclinedFlagsAndHonorConsumption() {
        typealias KeyFn = (inout State, KeyEvent, inout Tx) -> Bool
        let first: KeyFn = { state, _, tx in
            state.events.append("first")
            tx.liveOnly()
            tx.localOnly()
            return false
        }
        let second: KeyFn = { state, _, tx in
            state.events.append(tx.staysLocal ? "dirty" : "second")
            tx.liveOnly()
            return true
        }
        let third: KeyFn = { _, _, _ in Issue.record("third after consumption"); return false }
        let field = textInput(key: "field", \State.edit)
            .chainOnInputKey(first).chainOnInputKey(second).chainOnInputKey(third)
            .chainOnKeyUp(first).chainOnKeyUp(second).chainOnKeyUp(third)
        for fn in [field.handlers.onInputKey, field.handlers.onKeyUp] {
            var state = State(), tx = Tx()
            #expect(fn?(&state, .init(key: .enter), &tx) == true)
            #expect(state.events == ["first", "second"])
            #expect(tx.liveOnlyRequested && !tx.localOnlyRequested)
        }
        let other: El<State> = el().chainOnInputKey(first)
            .chainOnSubmit { _, _ in Issue.record("not an editor") }
            .chainOnSubmit { _, _, _ in Issue.record("not an editor") }
        #expect(other.handlers.onInputKey == nil && other.handlers.onTextSubmit == nil)
    }

    @Test func focusAndLayoutForwardArgumentsWithoutDeduplicatingObservers() {
        var state = State(), tx = Tx()
        let field: El<State> = el()
            .chainOnFocusChange { state, on, _ in state.events.append("one \(on)") }
            .chainOnFocusChange { state, on, _ in state.events.append("two \(on)") }
            .chainOnFocusWithinChange { state, on, _ in state.events.append("three \(on)") }
            .chainOnFocusWithinChange { state, on, _ in state.events.append("four \(on)") }
            .chainOnLayoutTx { state, rect, _ in state.boxes.append(rect) }
            .chainOnLayoutTx { state, rect, _ in state.boxes.append(rect) }
            .chainOnDrawnLayoutTx { state, rect, _ in state.boxes.append(rect) }
            .chainOnDrawnLayoutTx { state, rect, _ in state.boxes.append(rect) }
        field.handlers.onFocusChange?(&state, true, &tx)
        field.handlers.onFocusWithinChange?(&state, false, &tx)
        #expect(state.events == ["one true", "two true", "three false", "four false"])
        let target: [Float] = [8, 9, 18, 19], drawn: [Float] = [2, 3, 12, 13]
        field.handlers.onLayout?(&state, target, &tx)
        field.handlers.onDrawnLayout?(&state, drawn, &tx)
        #expect(state.boxes == [target, target, drawn, drawn])
    }

    @Test func escapeAndSubmitRequireUnanimousUpdateScope() {
        func apply(_ mode: Int, _ tx: inout Tx) {
            if mode == 0 { tx.liveOnly() }
            if mode == 1 { tx.localOnly() }
        }
        for first in 0...2 {
            for second in 0...2 {
                let field = textInput(key: "name", \State.edit)
                    .chainOnEscape { state, tx in state.events.append("escape"); apply(first, &tx) }
                    .chainOnEscape { state, tx in state.events.append("again"); apply(second, &tx) }
                    .onSubmit { state, tx in state.events.append("submit"); apply(first, &tx) }
                    .chainOnSubmit { state, value, tx in state.events.append(value); apply(second, &tx) }
                var state = State(), exit = Tx(), commit = Tx()
                field.handlers.onEscape?(&state, &exit)
                field.handlers.onTextSubmit?(&state, "value", &commit)
                #expect(state.events == ["escape", "again", "submit", "value"])
                for tx in [exit, commit] {
                    #expect(tx.liveOnlyRequested == (max(first, second) == 0))
                    #expect(tx.localOnlyRequested == (max(first, second) == 1))
                }
            }
        }
    }
}
