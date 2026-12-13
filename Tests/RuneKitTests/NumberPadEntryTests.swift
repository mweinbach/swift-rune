#if !RuneKitCoreOnly || RuneKitNumberPad
import Rune
@testable import RuneKit
import Testing

@Suite("Number pad input and hold reducers")
struct NumberPadEntryTests {
    @Test func editingAndLengthBoundaries() {
        var value = ""
        let config = NumericEntryConfig(maxLen: 6, allowDecimal: true, allowNegative: true)
        func apply(_ key: PadKey) -> StringEditOutcome { applyPadKeyToString(&value, key, config) }
        #expect(apply(.backspace) == .noop)
        #expect(apply(.clear) == .noop)
        #expect(apply(.digit(10)) == .rejected)
        #expect(apply(.digit(1)) == .changed)
        #expect(apply(.digit(2)) == .changed)
        #expect(apply(.decimal) == .changed)
        #expect(apply(.decimal) == .rejected)
        #expect(value == "12.")
        #expect(apply(.sign) == .changed)
        #expect(apply(.digit(5)) == .changed)
        #expect(apply(.digit(0)) == .completed)
        #expect(value == "-12.50")
        #expect(apply(.digit(2)) == .rejected)
        #expect(apply(.sign) == .changed)
        #expect(value == "12.50")
        #expect(apply(.action) == .submitted)
        #expect(apply(.backspace) == .changed)
        #expect(value == "12.5")
        #expect(apply(.clear) == .cleared)
        #expect(value.isEmpty)
    }

    @Test func localizedAndMultipleScalarSeparators() {
        var value = ""
        var config = NumericEntryConfig(
            maxLen: 5, allowDecimal: true, decimalSeparator: ",", leadingZeroOnDecimal: true
        )
        #expect(applyPadKeyToString(&value, .sign, config) == .rejected)
        #expect(applyPadKeyToString(&value, .decimal, config) == .changed)
        #expect(value == "0,")
        #expect(applyPadKeyToString(&value, .decimal, config) == .rejected)
        #expect(applyPadKeyToString(&value, .backspace, config) == .changed)
        #expect(value == "0")
        for separator in ["::", "٫٫", "a\u{301}"] {
            config.decimalSeparator = separator
            config.maxLen = 2
            #expect(applyPadKeyToString(&value, .decimal, config) == .rejected)
            config.maxLen = 3
            #expect(applyPadKeyToString(&value, .decimal, config) == .completed)
            #expect(value == "0" + separator)
            #expect(applyPadKeyToString(&value, .backspace, config) == .changed)
            #expect(value == "0")
        }
        config.allowNegative = true
        config.decimalSeparator = ""
        value = "-"
        #expect(applyPadKeyToString(&value, .decimal, config) == .completed)
        #expect(value == "-0.")
    }

    @Test func eventTranslationAndKeyLabels() throws {
        for digit: UInt8 in 0...9 {
            let key = try #require(PadKey(digit: digit))
            let event = try #require(padKeyToKeyEvent(key))
            #expect(event.key == .text(String(digit)))
            #expect(key.keySuffix == key.defaultLabel)
            #expect(key.asDigit == digit)
            #expect(keyEventToPadKey(event) == key)
        }
        #expect(PadKey(digit: 10) == nil)
        #expect(PadKey.digit(7).letters == "PQRS")
        #expect(PadKey.digit(9).letters == "WXYZ")
        #expect(padKeyToKeyEvent(.digit(255)) == nil)
        #expect(padKeyToKeyEvent(.clear) == nil)
        #expect(padKeyToKeyEvent(.decimal, decimalSeparator: ",")?.key == .text(","))
        #expect(keyEventToPadKey(.init(key: .text(",")), decimalSeparator: ",") == .decimal)
        #expect(keyEventToPadKey(.init(key: .text("-"))) == .sign)
        #expect(keyEventToPadKey(.init(key: .text("４"))) == nil)
        #expect(keyEventToPadKey(.init(key: .backspace)) == .backspace)
        #expect(keyEventToPadKey(.init(key: .delete)) == .clear)
        #expect(keyEventToPadKey(.init(key: .escape)) == .clear)
        #expect(keyEventToPadKey(.init(key: .enter)) == .action)
        #expect(keyEventToPadKey(.init(key: .text("1"), mods: .init(shift: true))) == .digit(1))
        for mods in [Mods(ctrl: true), Mods(cmd: true), Mods(alt: true), Mods(logo: true)] {
            #expect(keyEventToPadKey(.init(key: .text("1"), mods: mods)) == nil)
        }
    }

    @Test func clearHoldsIgnoreStaleTimersAndSuppressOnlyOneTrailingPress() throws {
        var state = NumberPadState()
        let config = NumberPadHoldConfig()
        #expect(config.mode == .clear)
        #expect(state.phase == .idle)
        #expect(state.step(.backspaceDown(now: .nan, config: config)).isEmpty)
        #expect(!state.isHolding)
        let effects = Array(state.step(.backspaceDown(now: 1, config: config)))
        let (token, due) = try #require(state.due)
        #expect(abs(due - 1.55) < 1e-9)
        #expect(effects == [.wakeAt(attempt: token, due: due)])
        #expect(state.poll(1.2).isEmpty)
        #expect(state.step(.timeout(attempt: AttemptToken(99), now: 9)).isEmpty)
        #expect(state.isHolding)
        #expect(state.poll(due) == [.clear])
        #expect(state.phase == .cleared)
        #expect(state.poll(10).isEmpty)
        state.endBackspace()
        #expect(!state.isHolding)
        #expect(state.takeSuppressPress() == true)
        #expect(state.takeSuppressPress() == false)
        _ = state.step(.backspaceDown(now: 11, config: config))
        let newToken = try #require(state.due?.attempt)
        #expect(newToken != token)
        #expect(state.step(.timeout(attempt: token, now: 12)).isEmpty)
        #expect(Array(state.step(.timeout(attempt: newToken, now: .nan))) == [.emit(.clear)])
        state.cancel()
        #expect(state.takeSuppressPress() == false)
        #expect(state.reset() == false)
    }

    @Test func repeatHoldsResynchronizeAfterSuspension() throws {
        var state = NumberPadState()
        let cfg = NumberPadHoldConfig(mode: .repeat)
        _ = state.step(.backspaceDown(now: 0, config: cfg))
        let (first, due) = try #require(state.due)
        #expect(due == 0.4)
        #expect(state.poll(0.39).isEmpty)
        let (keys, wake) = state.pollWithWake(due)
        #expect(keys == [.backspace])
        #expect(abs(try #require(wake) - 0.48) < 1e-9)
        #expect(state.step(.timeout(attempt: first, now: 500)).isEmpty)
        let burst = state.pollWithWake(500)
        #expect(burst.keys == Array(repeating: .backspace, count: 32))
        #expect(burst.wake == 500.08)
        state.endBackspace()
        #expect(state.reset() == true)
        #expect(state.takeSuppressPress() == false)
        #expect(state.step(.backspaceDown(now: 1, config: .init(mode: .off))).isEmpty)
        #expect(state.step(.backspaceDown(now: 1, config: .init(clearDelay: 0))).isEmpty)
        #expect(state.step(.backspaceDown(now: 1, config: .init(clearDelay: .infinity))).isEmpty)
        #expect(state.poll(10).isEmpty)
        _ = state.step(.backspaceDown(now: 0, config: .init(mode: .repeat, repeatInterval: 0)))
        #expect(state.poll(1) == [.backspace])
        #expect(state.due?.due == .infinity)
        state.endBackspace()
        #expect(state.takeSuppressPress() == true)
    }
}
#endif
