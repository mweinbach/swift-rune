import Testing
@testable import Rune

@Suite("Layer surface input method cancellation")
struct LayerShellComposeTests {
    private typealias Input = LayerShellTextInput

    @Test func cancellingComposeDoesNotManufactureWireRequests() {
        var state = Input.State.initial
        func send(_ event: Input.Event) -> [Input.Effect] { Input.step(state: &state, event: event).array }
        #expect(send(.sync(.init(cancel: true))) == [.resetCompose])
        #expect(send(.enter(ours: true)).isEmpty)
        #expect(send(.sync(.init(cancel: true))) == [.resetCompose])
        #expect(send(.sync(.init(setAllowed: true, cancel: true))) ==
                [.resetCompose, .enable, .setContentType(.normal), .commit, .ime(.enabled)])
        #expect(send(.sync(.init(cancel: true))) == [.resetCompose])
        #expect(send(.sync(.init(cancel: true, setPurpose: .password))) ==
                [.resetCompose, .setContentType(.password), .commit])
        #expect(send(.sync(.init(cancel: true, setPurpose: .password))) == [.resetCompose])
        #expect(send(.gone).isEmpty)
        #expect(state == .initial)
    }

    @Test func cancellationBeforeRefocusDropsStalePreeditAndCommitsTheNewCursor() {
        var state = Input.State.initial
        func send(_ event: Input.Event) -> [Input.Effect] { Input.step(state: &state, event: event).array }
        _ = send(.enter(ours: true))
        _ = send(.sync(.init(setAllowed: true)))
        _ = send(.preedit(text: "old", cursorBegin: 0, cursorEnd: 3))
        _ = send(.commit(text: "stale"))
        let step = Input.ImeSyncStep(setAllowed: true, cancel: true, cursorArea: [80, 100, 2, 18])
        #expect(send(.sync(step)) == [
            .resetCompose, .disable, .commit, .enable, .setContentType(.normal),
            .setCursorRectangle(.init(x: 80, y: 100, width: 2, height: 18)), .commit,
        ])
        #expect(send(.done).isEmpty)
        #expect(send(.sync(.init(setAllowed: false, cancel: true))) ==
                [.resetCompose, .disable, .commit, .ime(.disabled)])
    }
}
