import Testing
import Rune
@testable import RuneKit

@Suite
struct NumberFieldCodecTests {
    @Test
    func integerChangesDistinguishValuesAboveDoublePrecision() {
        let base: Int64 = 9_007_199_254_740_992
        let codec = Int64Codec().range(base...(base + 2))
        var value = NumberFieldState.withCodec(String(base), codec)
        #expect(codec.atMin(value.committedText))
        let first = stepCodecBy(codec, &value, delta: 1)
        #expect(first.changedText == .some("9007199254740993"))
        #expect(first.committedText == .some("9007199254740993"))
        #expect(first.approxValue == Double(base))
        #expect(codec.parse(value.text) == base + 1)
        #expect(!codec.atMax(value.text))
        let second = stepCodecBy(codec, &value, delta: 1)
        #expect(second.changedText == .some("9007199254740994"))
        #expect(codec.atMax(value.text))
        value.edit.replaceText(String(repeating: "9", count: 100))
        #expect(applyCodecInputChange(codec, &value) == nil)
        #expect(value.isInvalid)
        #expect(value.committedText == "9007199254740994")
        let commit = commitCodec(codec, &value, force: true)
        #expect(commit.changedText == nil)
        #expect(commit.committedText == .some("9007199254740994"))
        #expect(!value.isInvalid)
        value.edit.replaceText("-999999999999999999999999")
        #expect(applyCodecInputChange(codec, &value) == nil)
        let lower = commitCodec(codec, &value, force: false)
        #expect(lower.changedText == .some("9007199254740992"))
        #expect(value.text == "9007199254740992")
    }

    @Test
    func integerSignsOverflowAndFullWidthStepping() {
        let signed = Int64Codec()
        #expect(signed.parseDraft("-0") == .valid("0"))
        #expect(signed.parseDraft("+0042") == .valid("42"))
        #expect(signed.parseDraft("-") == .intermediate)
        #expect(signed.parseDraft("1.5") == .invalid)
        #expect(signed.step(String(Int64.max), steps: 5) == String(Int64.max))
        #expect(signed.step(String(Int64.min), steps: -5) == String(Int64.min))
        #expect(signed.step(String(Int64.max), steps: .min) == "-1")
        #expect(signed.step(Int64.max).step(String(Int64.min), steps: 2) == "9223372036854775806")
        let unsigned = UInt64Codec()
        #expect(unsigned.parseDraft("-") == .invalid)
        #expect(unsigned.parseDraft("+") == .intermediate)
        #expect(unsigned.parseDraft("18446744073709551615") == .valid(String(UInt64.max)))
        #expect(unsigned.parseDraft("18446744073709551616") == .invalid)
        #expect(unsigned.commit("18446744073709551616", previous: nil) == String(UInt64.max))
        #expect(unsigned.commit("-5", previous: "10") == "0")
        #expect(unsigned.atMin("0"))
        #expect(unsigned.atMax(String(UInt64.max)))
        #expect(unsigned.step("18446744073709551614", steps: 1) == String(UInt64.max))
        #expect(unsigned.step("0", steps: -1) == "0")
        #expect(unsigned.step(UInt64.max).step("5", steps: .max) == String(UInt64.max))
        #expect(unsigned.numericRange == nil)
    }

    @Test
    func exactDecimalDraftCommitAndRounding() {
        let tenths = FixedDecimalCodec(1)
        var state = NumberFieldState.withCodec("0.1", tenths)
        let next = stepCodecBy(tenths, &state, delta: 2)
        #expect(next.changedText == .some("0.3"))
        #expect(tenths.parseScaled64(state.text) == 3)
        let cents = FixedDecimalCodec(2).rangeScaled(0...10_000).stepScaled(25).fixedDecimals().allowEmpty(false)
        var price = NumberFieldState.withCodec("1.5", cents)
        #expect(price.text == "1.50")
        price.edit.replaceText("1.2")
        let change = applyCodecInputChange(cents, &price)
        #expect(change?.text == "1.20")
        #expect(price.text == "1.2")
        #expect(price.committedText == "1.20")
        for draft in ["1.", "1.235"] {
            price.edit.replaceText(draft)
            #expect(applyCodecInputChange(cents, &price) == nil)
            #expect(price.isInvalid == (draft == "1.235"))
        }
        let rounded = commitCodec(cents, &price, force: false)
        #expect(rounded.committedText == .some("1.24"))
        #expect(price.text == "1.24")
        #expect(!price.isInvalid)
        price.edit.replaceText("")
        #expect(applyCodecInputChange(cents, &price) == nil)
        #expect(price.isInvalid)
        let reverted = commitCodec(cents, &price, force: true)
        #expect(reverted.changedText == nil)
        #expect(reverted.committedText == .some("1.24"))
        let signed = FixedDecimalCodec(2)
        #expect(signed.commit("-1.235", previous: nil) == "-1.24")
        #expect(signed.commit("-0.00", previous: nil) == "0")
        #expect(FixedDecimalCodec(0).parseDraft("1.") == .invalid)
        #expect(FixedDecimalCodec(0).parseDraft(".") == .invalid)
    }

    @Test
    func decimalFullSignedWidthAndExtremes() {
        let lower = "-170141183460469231731687303715884105728"
        let upper = "170141183460469231731687303715884105727"
        let whole = FixedDecimalCodec(0)
        #expect(whole.parseDraft(lower) == .valid(lower))
        #expect(whole.parseDraft(upper) == .valid(upper))
        #expect(whole.step(upper, steps: 1) == upper)
        #expect(whole.step(lower, steps: -1) == lower)
        #expect(whole.step(lower, steps: 1) == "-" + upper)
        #expect(whole.step("-18446744073709551616", steps: 1) == "-18446744073709551615")
        #expect(whole.commit(String(repeating: "9", count: 50_000), previous: nil) == upper)
        let scaled = FixedDecimalCodec(18)
        #expect(scaled.commit("-170141183460469231731.687303715884105728", previous: nil) ==
                "-170141183460469231731.687303715884105728")
        if #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *) {
            #expect(whole.parseScaled(lower) == Int128.min)
            #expect(whole.parseScaled(upper) == Int128.max)
            #expect(whole.formatScaled(Int128.min) == lower)
            #expect(scaled.parseScaled(scaled.formatScaled(Int128.max)) == Int128.max)
            #expect(whole.stepScaled(Int128.max).step(lower, steps: 3) == "-1")
        }
    }

    @Test
    func localeAndAccessibilityProjections() {
        let codec = FixedDecimalCodec(2).rangeScaled(-500...500).stepScaled(25)
            .decimalSeparator(",").alternateDecimalSeparator("٫")
        for good in ["1,25", "1.25", "1٫25"] {
            #expect(codec.parseScaled64(good) == 125)
            #expect(codec.toDouble(good) == 1.25)
            #expect(codec.parseDraft(good) == .valid("1,25"))
            #expect(codec.step(good, steps: 1) == "1,5")
        }
        for bad in ["1,2,3", "1.2.3", "1.2,3", "1٫2.3", "1.000,5", ".,"] {
            #expect(codec.parseDraft(bad) == .invalid)
            #expect(codec.parseScaled64(bad) == nil)
        }
        #expect(codec.fixedDecimals().formatScaled(150) == "1,50")
        #expect(codec.parseScaledRounded64("1,235") == 124)
        #expect(codec.parseDraft("-,") == .intermediate)
        #expect(codec.commit("bad", previous: "1.25") == "1,25")
        #expect(codec.fromDouble(2.5) == "2,5")
        #expect(codec.fromDouble(.infinity) == nil)
        #expect(codec.numericRange == -5.0...5.0)
        #expect(codec.numericStep == 0.25)
        #expect(FixedDecimalCodec(2).decimalSeparator("5").formatScaled(125) == "1.25")
        #expect(FixedDecimalCodec(2).decimalSeparator("٫").formatScaled(125) == "1٫25")
    }

    @Test
    func discreteScrubAccumulatesTenthsAndClearsRemainderAtBounds() {
        let codec = Int64Codec().range(0...10)
        var scrub = CodecScrubState.idle
        func send(_ event: NumberScrubEvent, _ text: String) -> [CodecScrubEffect] {
            let context = CodecScrubContext(codec: codec, rate: 4, committedText: text,
                                            currentValue: Double(text), currentText: text)
            return Array(stepCodecScrub(&scrub, event, context))
        }
        #expect(send(.down(point: Vec2(20, 10)), "5").isEmpty)
        #expect(send(.up(point: Vec2(22, 10), cancelled: false, escaped: false), "5") == [.focusInput])
        #expect(send(.down(point: .zero), "5").isEmpty)
        var effects: [CodecScrubEffect] = []
        for n in 1...10 {
            effects += send(.move(point: Vec2(Float(n * 4), 0), shift: false, alt: true), "5")
        }
        #expect(effects == [.began("5"), .changed("6")])
        #expect(send(.move(point: Vec2(46, 0), shift: true, alt: false), "6") == [.changed("10")])
        #expect(send(.move(point: Vec2(50, 0), shift: false, alt: false), "10").isEmpty)
        #expect(send(.move(point: Vec2(46, 0), shift: false, alt: false), "10") == [.changed("9")])
        #expect(send(.move(point: Vec2(42, 0), shift: true, alt: true), "9") == [.changed("8")])
        #expect(send(.up(point: Vec2(42, 0), cancelled: true, escaped: true), "8") ==
                [.cancelled(restoreCommitted: "5", restoreValue: 5, changed: true)])
        #expect(scrub.isIdle)
    }
}
