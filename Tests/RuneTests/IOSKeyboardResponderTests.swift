#if canImport(UIKit) && os(iOS)
import Testing
import UIKit
import RuneMotion
@testable import Rune

@MainActor
@Suite("UIKit input session callbacks")
struct IOSKeyboardResponderTests {
    struct Model {
        var body = TextEdit("東京\nA😀B", multiline: true)
        var pin = TextEdit("1234")
        var mode = InputMode.text
    }

    private func make() throws -> RuneIOSView<Model> {
        var initial = Model()
        initial.body.setSelection(anchor: 8, focus: 12)
        let runtime = Runtime(state: initial, viewport: Vec2(360, 180)) { state, _ in
            col().size(360, 180)
                .child(textInput(key: "plain", \Model.body).size(330, 80).inputMode(state.mode))
                .child(textInput(key: "pin", \Model.pin).size(330, 50).singleLine().secure()
                    .inputMode(.numeric).autofill(.oneTimeCode))
        }
        let host = try RuneIOSView(frame: CGRect(x: 0, y: 0, width: 360, height: 180),
                                   runtime: runtime, backend: .software)
        _ = runtime.frame(at: 0)
        runtime.update(at: 0.01) { _, tx in tx.focus("plain") }
        _ = runtime.frame(at: 0.02)
        host.syncKeyboardSession(at: 0.02)
        return host
    }

    @Test func paragraphPositionsAndMarkedRanges() throws {
        let view = try make()
        let input = try #require(view.keyboardResponder)
        #expect(!input.isUserInteractionEnabled && input.accessibilityElementsHidden)
        let first = input.beginningOfDocument
        let last = input.endOfDocument
        #expect(input.offset(from: first, to: last) == 4)
        let all = try #require(input.textRange(from: last, to: first))
        #expect(input.text(in: all) == "A😀B")
        let selected = try #require(input.selectedTextRange)
        #expect(input.text(in: selected) == "😀")
        #expect(input.offset(from: first, to: selected.start) == 1)
        #expect(input.offset(from: selected.end, to: last) == 1)
        #expect(input.position(from: last, offset: Int.max) == nil)
        #expect(input.position(from: first, in: .left, offset: Int.min) == nil)
        #expect(input.caretRect(for: selected.start) == view.caretRect(for: RuneTextPosition(offset: 4)))
        #expect(input.firstRect(for: selected) == view.firstRect(for: RuneTextRange(range: 4..<6)))
        input.setMarkedText("漢🙂", selectedRange: NSRange(location: 1, length: 2))
        let mark = try #require(input.markedTextRange)
        #expect(input.text(in: mark) == "漢🙂")
        #expect(view.runtime.state.body.preedit?.cursor == 3..<7)
        view.runtime.update(at: 0.03) { state, _ in state.mode = .email }
        _ = view.runtime.frame(at: 0.04)
        view.syncKeyboardSession(at: 0.04)
        #expect(input.keyboardType == .default)
        input.unmarkText()
        #expect(view.runtime.state.body.text == "東京\nA漢🙂B")
        #expect(input.keyboardType == .emailAddress)
        #expect(input.markedTextRange == nil)
        #expect(view.keyboardResponder === input)
    }

    @Test func delayedMessagesCannotCrossAFieldSwitch() throws {
        let view = try make()
        let old = try #require(view.keyboardResponder)
        let previous = try #require(old.selectedTextRange)
        view.runtime.update(at: 0.03) { _, tx in tx.focus("pin") }
        _ = view.runtime.frame(at: 0.04)
        old.insertText("delayed")
        #expect(old.text(in: previous) == nil)
        view.syncKeyboardSession(at: 0.04)
        let pin = try #require(view.keyboardResponder)
        #expect(pin !== old && !old.canBecomeFirstResponder)
        #expect(pin.keyboardType == .numberPad && pin.returnKeyType == .done)
        #expect(pin.textContentType == .oneTimeCode && pin.isSecureTextEntry)
        #expect(pin.autocorrectionType == .no && pin.smartQuotesType == .no)
        #expect(pin.hasText && pin.offset(from: pin.beginningOfDocument, to: pin.endOfDocument) == 0)
        #expect(pin.textRange(from: previous.start, to: previous.end) == nil)
        pin.replace(previous, withText: "foreign")
        pin.selectedTextRange = previous
        old.setMarkedText("stale", selectedRange: NSRange(location: 1, length: 0))
        old.unmarkText()
        old.deleteBackward()
        pin.setMarkedText("secret", selectedRange: NSRange(location: 3, length: 0))
        #expect(view.runtime.state.pin.text == "1234" && pin.markedTextRange == nil)
        let empty = try #require(pin.selectedTextRange)
        #expect(pin.text(in: empty) == nil)
        pin.insertText("5")
        #expect(view.runtime.state.pin.text == "12345")
        pin.deleteBackward()
        #expect(view.runtime.state.pin.text == "1234")
        view.closeKeyboardSession()
        pin.insertText("late")
        #expect(view.keyboardResponder == nil && view.runtime.state.pin.text == "1234")
    }
}
#endif
