import Foundation
import Testing
@testable import Rune
import RuneMotion

@Suite("Spelling in the exposed accessibility text")
struct AccessibilitySpellingTests {
    private struct Field {
        var text = TextEdit("Hello wrnog world")
        var skipped = [Range<Int>]()
        var secure = false
        var readOnly = false
    }

    static func check(_ text: String) -> [Range<Int>] {
        var offset = 0
        var result: [Range<Int>] = []
        for word in text.split(whereSeparator: \.isWhitespace) where word == "wrnog" {
            offset = text.utf8.distance(from: text.startIndex, to: word.startIndex)
            result.append(offset..<(offset + 5))
        }
        return result
    }

    @Test func nativeOffsetsCountTheTextUnitsEachPlatformUses() {
        Spell.withTestMisspelled(Self.check) {
            let value = "😀 wrnog e\u{301}🙂 wrnog"
            let rt = Runtime(state: Field(text: TextEdit(value)), viewport: Vec2(440, 80), pixelScale: 1) { _, _ in
                textInput(key: "field", \Field.text).sizeFull().spellcheck()
            }
            _ = rt.frame(at: 0)
            let field = rt.accessibilitySnapshot()
            #expect(field.spellingErrorRanges == Self.check(value))
            #expect(field.nativeSpellingOffsets(.unicodeScalars) == [2, 7, 12, 17])
            #expect(field.nativeSpellingOffsets(.utf16) == [3, 8, 14, 19])
        }
    }

    @Test func visibleRunsAndSnapshotsShareSkipRulesAndTypingPause() throws {
        try Spell.withTestMisspelled(Self.check) {
            let rt = Runtime(state: Field(), viewport: Vec2(300, 60), pixelScale: 2) { state, _ in
                textInput(key: "field", \Field.text).sizeFull().label("Editor").autofocus(true)
                    .spellcheck().spellcheckSkip(state.skipped).secure(state.secure).readOnly(state.readOnly)
            }
            _ = rt.frame(at: 0)
            let field = rt.accessibilitySnapshot()
            #expect(field.spellingErrors == ["wrnog"])
            #expect(field.spellingErrorRanges == [6..<11])
            let runs = field.children.filter { $0.runMap != nil }
            #expect(runs.compactMap(\.value).joined() == "Hello wrnog world")
            let error = try #require(runs.first { $0.isSpellingError })
            #expect(error.value == "wrnog")
            #expect(error.previousOnLine != nil && error.nextOnLine != nil)
            #expect(error.characterPositions?.first == 0)
            for run in runs {
                let bytes = (run.characterLengths ?? []).reduce(0) { $0 + Int($1) }
                #expect(bytes == run.value?.utf8.count)
                #expect(run.characterWidths?.count == run.characterLengths?.count)
                #expect(run.characterPositions?.count == run.characterLengths?.count)
            }
            let summary = AccessibilityDump.toolingDictionary(from: field)
            #expect(summary["spellingErrors"] as? [String] == ["wrnog"])
            #expect((AccessibilityDump.dictionary(from: error)["states"] as? [String])?.contains("spelling-error") == true)

            rt.update(at: 0.01) { state, _ in
                state.text.setText("Hello wrnog world now")
                state.text.setCaret(11)
            }
            _ = rt.frame(at: 0.01)
            #expect(rt.accessibilitySnapshot().spellingErrors.isEmpty)
            _ = rt.frame(at: 2)
            #expect(rt.accessibilitySnapshot().spellingErrors == ["wrnog"])
            rt.update { state, _ in state.skipped = [7..<8] }
            _ = rt.frame(at: 3)
            #expect(rt.accessibilitySnapshot().spellingErrors.isEmpty)
            rt.update { state, _ in state.skipped = []; state.readOnly = true }
            _ = rt.frame(at: 4)
            #expect(rt.accessibilitySnapshot().spellingErrors.isEmpty)
            rt.update { state, _ in state.readOnly = false; state.secure = true }
            _ = rt.frame(at: 5)
            #expect(rt.accessibilitySnapshot().spellingErrors.isEmpty)
            let output = String(decoding: try rt.treeJSONData(), as: UTF8.self)
            #expect(!output.contains("spelling-error") && !output.contains("wrnog") && !output.contains("Editor"))
        }
    }

    @Test func windowedEditorPublishesVisibleSpansAndNoDuplicateRunValues() throws {
        try Spell.withTestMisspelled(Self.check) {
            let body = "Hello wrnog world\n" + String(repeating: "filler long enough to defer shaping\n", count: 2100)
                + "end wrnog"
            var edit = TextEdit(body, multiline: true)
            edit.setCaret(0)
            let rt = Runtime(state: Field(text: edit), viewport: Vec2(440, 140), pixelScale: 1) { state, _ in
                textInput(key: "field", \Field.text).size(420, 120).spellcheck().spellcheckSkip(state.skipped)
            }
            _ = rt.frame(at: 0)
            let field = rt.accessibilitySnapshot()
            let lines = try #require(field.drawnLines)
            #expect(lines.count < 100)
            #expect(field.value == body)
            #expect(field.spellingErrorRanges == [6..<11])
            #expect(field.spellingErrors == ["wrnog"])
            #expect(field.children.allSatisfy { $0.runMap == nil })
            let index = try #require(lines.firstIndex { $0.spellingError })
            #expect(lines[index].continuesLine && index + 1 < lines.count && lines[index + 1].continuesLine)
            rt.update { state, _ in state.skipped = [6..<11] }
            _ = rt.frame(at: 1)
            #expect(rt.accessibilitySnapshot().spellingErrors.isEmpty)
        }
    }

    @Test func elisionNeverAssignsErrorsToTheMarkerOrHiddenText() {
        Spell.withTestMisspelled(Self.check) {
            let text = "wrnog hello abcdefghijklmnopqrst wrnog"
            let rt = Runtime(state: Field(text: TextEdit(text)), viewport: Vec2(140, 38), pixelScale: 1) { _, _ in
                var field = textInput(key: "field", \Field.text).singleLine().sizeFull().spellcheck()
                field.textStyle.wrap = .ellipsis
                field.textStyle.elide = .end
                return field
            }
            _ = rt.frame(at: 0)
            let field = rt.accessibilitySnapshot()
            #expect(field.value == text)
            #expect(field.drawnLines != nil)
            #expect(field.spellingErrors == ["wrnog"])
            #expect(field.spellingErrorRanges == [0..<5])
        }
        let cut = TextElision(head: 3, tail: 12)
        #expect(cut.visibleSpellingParts(2..<14) == [2..<3, 6..<8])
        #expect(cut.visibleSpellingParts(5..<8).isEmpty)
        #expect(cut.accessibilityContentRange(6..<8) == 12..<14)
    }

    @Test func rightToLeftGeometryAndBudgetRetainWholeCells() {
        let line = PositionedA11yRun(range: 0..<10, rect: [10, 12, 60, 14], lengths: [2, 2, 2, 2, 2],
            positions: [0, 11, 24, 34, 46], widths: [11, 13, 10, 12, 14], wordStarts: [1, 3],
            continuesLine: false, rtl: true)
        let split = AccessibilitySpelling.split([line], content: "אבגדה", misspelled: [2..<4, 7..<8], limit: 4)
        #expect(split.map(\.range) == [0..<2, 2..<4, 4..<10])
        #expect(split.map(\.spellingError) == [false, true, false])
        #expect(split[1].rect == [46, 12, 13, 14])
        #expect(split[2].positions == [0, 10, 22])
        #expect(split[2].continuesLine && split[2].rtl)
        #expect(AccessibilitySpelling.expandedWord(2..<3, in: " café  end") == 1..<6)
        #expect(AccessibilitySpelling.expandedWord(3..<4, in: " 💡 end") == 1..<5)
    }

    @Test func secureToolingRedactsEditorAndDescendantMetadataWithoutChangingItsSpokenName() throws {
        let child = AccessibilityNode(id: "nested", role: .text, label: "inner", value: "content")
        let secure = AccessibilityNode(id: "pin", role: .textInput, label: "Private code", value: "000",
            help: "hint", placeholder: "example", url: "https://invalid.test/", characterCount: 3,
            isSecure: true, children: [child])
        #expect(AccessibilityDump.dictionary(from: secure)["name"] as? String == "Private code")
        let dump = AccessibilityDump.toolingDictionary(from: secure)
        let data = try JSONSerialization.data(withJSONObject: dump)
        let serialized = String(decoding: data, as: UTF8.self)
        for word in ["Private code", "inner", "hint", "example", "invalid.test", "chars"] {
            #expect(!serialized.contains(word))
        }
    }
}
