// crates/rune/src/native_menu/{edit_actions_tests,fallback_tests}.rs
import Testing
@testable import Rune

@Suite struct StandardEditActionTests {
    private struct Editor {
        var substitutions = TextSubstitutions(smartQuotes: true, smartDashes: false, textReplacement: true)
        var spell = false
    }

    @Test func selectorsStableIDsAndLocalizedLabelsRoundTrip() {
        let names = [
            ("edit.substitutions.smart-quotes", "toggleAutomaticQuoteSubstitution:", "Smart Quotes"),
            ("edit.substitutions.smart-dashes", "toggleAutomaticDashSubstitution:", "Smart Dashes"),
            ("edit.substitutions.text-replacement", "toggleAutomaticTextReplacement:", "Text Replacement"),
            ("edit.spelling.check-while-typing", "toggleContinuousSpellChecking:", "Check Spelling While Typing")
        ]
        for (item, expected) in zip(StandardEditAction.allCases, names) {
            #expect(item.id == expected.0)
            #expect(item.selector == expected.1)
            #expect(item.label.englishDefault == expected.2)
            #expect(StandardEditAction.fromSelector(expected.1) == item)
        }
        #expect(StandardEditAction.fromSelector("toggleSmartDashes:") == nil)
    }

    @Test func submenusPreserveIndependentCheckedStatesAndDeliverCommands() throws {
        var state = Editor()
        var tx = Tx()
        let substitutions = NativeMenuItem<Editor>.substitutionsSubmenu(state.substitutions) { state, action, _ in
            action.toggleSubstitutions(&state.substitutions)
        }
        let spelling = NativeMenuItem<Editor>.spellingSubmenu(checkWhileTyping: state.spell) { state, _ in
            state.spell.toggle()
        }
        #expect(substitutions.itemId == "edit.substitutions")
        #expect(substitutions.location == .named("Edit"))
        #expect(spelling.itemId == "edit.spelling")
        #expect(spelling.location == .named("Edit"))
        let choices = try #require(substitutions.children)
        #expect(choices.map(\.checkedState) == [true, false, true])
        #expect(substitutions.actionHandle == nil)
        let invalid = substitutions.invoke(&state, &tx)
        #expect(!invalid)
        for choice in choices {
            let fired = choice.invoke(&state, &tx)
            #expect(fired)
        }
        #expect(state.substitutions == TextSubstitutions(smartDashes: true))
        let absent = StandardEditAction.checkSpellingWhileTyping.toggleSubstitutions(&state.substitutions)
        #expect(absent == nil)
        let toggle = try #require(spelling.children?.first)
        #expect(toggle.checkedState == false)
        let callback = try #require(toggle.actionHandle)
        callback.call(&state, &tx)
        #expect(state.spell)
    }

    @Test func readonlyItemMetadataAndInvocationDistinguishStructuralEntries() throws {
        typealias Item = NativeMenuItem<[String]>
        var saved = Item(id: "save", title: "Save", location: .named("File"), afterId: "new",
                         keyEquivalent: "mod+s", keysFirst: true, checked: true, isAlternate: true) { state, _ in
            state.append("saved")
        }.accessKey("s").menuAccessKey("f")
        #expect(saved.itemId == "save" && saved.afterAnchor == "new")
        #expect(saved.accessKeyChar == "s" && saved.menuAccessKeyChar == "f")
        #expect(saved.isKeysFirst && saved.isEnabled && saved.isChecked)
        #expect(saved.isAlternate && !saved.isAbout && !saved.isSeparator && !saved.isSubmenu)
        #expect(saved.children == nil)
        let shortcut = try Shortcut.parseOn("mod+s")
        #expect(saved.keyEquivalentShortcut == shortcut)
        var state: [String] = []
        var tx = Tx()
        let fired = saved.invoke(&state, &tx)
        #expect(fired)
        saved.enabled = false
        #expect(saved.actionHandle != nil)
        let refused = saved.invoke(&state, &tx)
        #expect(!refused)
        let plain = Item(title: "Open") { _, _ in }
        #expect(!plain.isChecked && plain.checkedState == nil)
        let separator = Item.separator(location: .dock)
        let ignored = separator.invoke(&state, &tx)
        #expect(!ignored && separator.actionHandle == nil && separator.location == .dock)
        #expect(state == ["saved"])
    }
}
