// crates/rune/src/platform/ime_tests.rs and vendor/winit/src/platform_impl/macos_ime.rs
import Testing
@testable import Rune

@Suite("AppKit marked text and keyboard routing")
struct MacOSKeyPassTests {
    private func key(_ text: String?, marked: Bool = false, ignoring: String? = nil, option: Bool = false,
                     alt: Bool = false, control: Bool = false, command: Bool = false) -> MacOSKeyPass {
        MacOSKeyPass(characters: text, ignoringModifiers: ignoring ?? text, control: control, command: command,
                     option: option, optionAsAlt: alt, beganMarked: marked)
    }

    @Test func fullWidthPunctuationIsOneCommitInsteadOfTheOriginalKey() {
        for (ascii, inserted) in [(",", "，"), (".", "。"), ("?", "？"), ("!", "！"), (":", "："),
                                  (";", "；"), ("\"", "“"), ("'", "‘"), ("^", "……"), ("_", "——"),
                                  ("\\", "、"), ("[", "【"), (" ", "\u{3000}")] {
            var pass = key(ascii)
            #expect(pass.insert(inserted, marked: false) == false)
            #expect(!pass.forwardsKey(marked: false))
            #expect(pass.direct == inserted)
        }
        var nested = key("[")
        #expect(nested.insert("「", marked: false) == false)
        #expect(nested.insert("」", marked: false) == false)
        #expect(nested.direct == "「」")
        #expect(key("é").substitutes("e\u{301}", marked: false))
    }

    @Test func ordinaryTypingControlChordsAndTheUnselectedOptionKey() {
        for text in ["a", "A", ",", ".", "?", " ", "ü", "й"] {
            var pass = key(text)
            #expect(pass.insert(text, marked: false) == false)
            #expect(pass.direct.isEmpty && pass.forwardsKey(marked: false))
        }
        for text in ["", "\r", "\n", "\t", "\u{1b}", "\u{7f}", "\u{85}", "，\n"] {
            #expect(!key(",").substitutes(text, marked: false))
        }
        #expect(!key(",").substitutes("，", marked: true))
        #expect(!key("c", control: true).substitutes("ç", marked: false))
        #expect(!key("c", command: true).substitutes("ç", marked: false))
        let option = key("å", ignoring: "a", option: true)
        #expect(!option.substitutes("å", marked: false))
        #expect(!option.substitutes("a", marked: false))
        #expect(option.substitutes("α", marked: false))
        #expect(!key("å", ignoring: "a", option: true, alt: true).substitutes("α", marked: false))
    }

    @Test func telexLetsOnlyASeparateTriggerThrough() {
        for leading in ["việt", "한"] {
            for trigger in [" ", ".", "1"] {
                var pass = key(trigger, marked: true)
                #expect(pass.insert(leading, marked: true) == true)
                pass.mark("")
                #expect(!pass.forwardsKey(marked: false))
                #expect(pass.insert(trigger, marked: false) == false)
                #expect(pass.direct.isEmpty && pass.forwardsKey(marked: false))
                var combined = key(trigger, marked: true)
                #expect(combined.insert(leading + trigger, marked: true) == true)
                #expect(!combined.forwardsKey(marked: false))
            }
        }
        var enter = key("\r", marked: true)
        #expect(enter.insert("việt", marked: true) == true)
        enter.selector("insertNewline:", field: true)
        #expect(enter.forwardsKey(marked: false))
        #expect(enter.commands.cmds == [.insertNewline])
    }

    @Test func candidatesEscapesAndSyllableHandoff() {
        for trigger in [" ", "1", "\r"] {
            var conversion = key(trigger, marked: true)
            #expect(conversion.insert("你好", marked: true) == true)
            conversion.selector("noop:", field: true)
            #expect(!conversion.forwardsKey(marked: false))
            #expect(conversion.commands.isEmpty && conversion.direct.isEmpty)
        }
        var escape = key("\u{1b}", marked: true)
        escape.mark("")
        #expect(!escape.forwardsKey(marked: false))
        var korean = key(" ")
        korean.mark(" ")
        #expect(korean.insert(" ", marked: true) == true)
        korean.mark("")
        #expect(!korean.forwardsKey(marked: false))
        var handoff = key("a", marked: true)
        #expect(handoff.insert("한", marked: true) == true)
        handoff.mark("ㅁ")
        #expect(!handoff.forwardsKey(marked: true))
    }

    @Test func initialEmptyPreeditAndDeadKeyFallback() {
        var first = key("a")
        first.beganEnabled = false
        first.mark("")
        #expect(!first.deliversInput(marked: false))
        first.selector("moveBackward:", field: true)
        #expect(first.forwardsKey(marked: false))

        var dead = key("x", marked: true)
        #expect(dead.insert("´", marked: true) == true)
        #expect(dead.insert("x", marked: false) == false)
        #expect(dead.forwardsKey(marked: false))
        dead.mark("ㅁ")
        #expect(!dead.forwardsKey(marked: true))
    }

    @Test func selectorsAndReplacementRangesDoNotReinsertText() {
        var macro = key("[")
        #expect(macro.insert("()", marked: false) == false)
        macro.selector("moveBackward:", field: true)
        #expect(!macro.forwardsKey(marked: false))
        #expect(macro.direct == "()" && macro.commands.cmds == [.moveBackward(extend: false)])
        var replacement = key("x")
        #expect(replacement.insert("x", marked: false, replacement: true) == true)
        #expect(!replacement.forwardsKey(marked: false))
        #expect(replacement.direct.isEmpty)
    }
}
