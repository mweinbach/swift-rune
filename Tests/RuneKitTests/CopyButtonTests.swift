import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite
struct CopyButtonTests {
    @Test func timeoutIdentitySurvivesRearmingAndInvalidDurations() throws {
        var state = CopyButtonState()
        #expect(state.phase == .idle && !state.isCopied)
        for (now, duration) in [(Double.nan, 1.0), (1, .infinity), (1, 0), (1, -2),
                                (Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude)] {
            #expect(state.trigger(now, duration: duration).isEmpty)
            #expect(!state.isCopied)
        }
        let effects = state.trigger(1, duration: 2)
        let first = try #require(state.due)
        #expect(Array(effects) == [.wakeAt(attempt: first.attempt, due: 3)])
        let invalid = state.poll(.nan)
        let early = state.poll(2.999)
        #expect(!invalid && !early)
        state.trigger(2.5, duration: 2)
        let next = try #require(state.due)
        #expect(next.attempt != first.attempt && next.due == 4.5)
        state.step(.timeout(attempt: first.attempt))
        #expect(state.isCopied)
        let stale = state.poll(3)
        let currentExpired = state.poll(4.5)
        #expect(!stale && currentExpired)
        #expect(!state.isCopied && state.due == nil)
        state.trigger(5, duration: 2)
        let current = try #require(state.due)
        state.step(.timeout(attempt: current.attempt))
        let unchanged = state.reset()
        state.trigger(6, duration: 1)
        let changed = state.reset()
        #expect(!unchanged && changed)
    }

    @Test func boundButtonCopiesAnnouncesAndPollsAtItsDeadline() throws {
        struct Model {
            var feedback = CopyButtonState()
            var seen = 0
        }
        let rt = Runtime(state: Model(), viewport: Vec2(360, 100)) { state, _ in
            col().itemsStart().child(
                CopyButton<Model>(key: "copy-icon", "α\n  line 2")
                    .bind(state.feedback, \.feedback)
                    .duration(0.5)
                    .copiedLabel("Copied value")
                    .help("Copy this value")
                    .copiedHelp("On the clipboard")
                    .onCopy { state, _ in if state.feedback.isCopied { state.seen += 1 } }
                    .build(.neutral(dark: false))
            )
        }
        rt.poll = { state, now, _ in state.feedback.poll(now) }
        _ = rt.frame(at: 0)
        let before = try #require(rt.elements().first { $0.key == "copy-icon" })
        #expect(before.label == "Copy")
        #expect(before.rect[2] == 24 && before.rect[3] == 24)
        #expect(rt.accessibilityAction("copy-icon", .press, at: 0.1))
        // An unkeyed wake uses the clock of the frame applying its transaction.
        _ = rt.frame(at: 0.1)
        #expect(rt.clipboard.text == "α\n  line 2")
        #expect(rt.state.seen == 1)
        #expect(rt.a11yAnnouncement.words?.text == "Copied value")
        #expect(rt.elements().first { $0.key == "copy-icon" }?.label == "Copied value")
        let due = try #require(rt.state.feedback.due).due
        #expect(abs(due - 0.6) < 1e-6)
        #expect(rt.wakeDeadlines.contains { abs($0 - due) < 1e-6 })
        _ = rt.frame(at: due - 0.02)
        #expect(rt.state.feedback.isCopied)
        _ = rt.frame(at: due + 0.01)
        #expect(!rt.state.feedback.isCopied)
        #expect(rt.elements().first { $0.key == "copy-icon" }?.label == "Copy")
    }

    @Test func unboundTextButtonStaticFeedbackAndDisabledSuppression() {
        let k = Kit.neutral(dark: false)
        let spec = CopyButton<Int>("payload").showLabel().label("Copy data").announce(false)
            .onCopy { state, _ in state += 1 }
        let text = spec.build(k)
        let copied = spec.copied().copiedLabel("Saved").copiedColor(k.c.danger.fg).build(k)
        let disabled = spec.disabled().build(k)
        #expect(text.a11yLabel == "Copy data")
        #expect(copied.a11yLabel == "Saved")
        #expect(copied.children.first { $0.keyId == "icon" }?.textColor == k.c.danger.fg)
        #expect(disabled.a11yDisabled && disabled.handlers.onPress == nil)
        var model = 0, tx = Tx()
        text.handlers.onClick?(&model, &tx)
        #expect(model == 1)
        disabled.handlers.onClick?(&model, &tx)
        #expect(model == 1)
    }

    @Test func customActionGlyphsPreserveAuthoredTintAndReceiveInteractiveColors() {
        let k = Kit.neutral(dark: true)
        let fixed: El<Int> = text("!").color(k.c.warning.fg)
        let button = IconButton.fromEl(fixed).variant(.ghostDanger).label("Remove").build(k)
        #expect(button.children.first?.textColor == k.c.warning.fg)
        var colors: [Color] = []
        let danger = IconButton<Int>.fromElWith { tint in
            colors.append(tint)
            return text("!").color(tint)
        }.variant(.ghostDanger)
        let live = danger.build(k)
        #expect(live.children.compactMap(\.keyId) == ["glyph-rest", "glyph-hover"])
        #expect(colors == [k.c.iconMuted, k.c.danger.fg])
        #expect(danger.state(.pressed).build(k).children.first?.textColor == k.c.danger.fg)
        #expect(danger.expanded(true).build(k).children.first?.textColor == k.c.danger.fg)
    }
}
