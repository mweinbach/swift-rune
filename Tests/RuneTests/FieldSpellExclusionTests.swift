import Testing
@testable import Rune

@Suite("Field spelling exclusions")
@MainActor
struct FieldSpellExclusionTests {
    private struct State {
        var edit = TextEdit("Hello wrnog world").rich()
        var secureField = false
        var secureParent = false
        var readOnly = false
        var skip: [Range<Int>] = []
    }

    private func runtime() -> Runtime<State> {
        let rt = Runtime(state: State(), viewport: Vec2(400, 120), pixelScale: 2) { s, _ in
            col().sizeFull().secure(s.secureParent).child(
                textInput(key: "field", \State.edit)
                    .size(380, 60).spellcheck().spellcheckSkip(s.skip).secure(s.secureField)
                    .readOnly(s.readOnly).autofocus(true))
        }
        rt.fieldSpelling.checker = SpellChecker(backend: CustomDictionarySpellChecker(words: ["hello", "world"]))
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func normalizesByteRangesAndAlwaysExcludesPills() {
        let field: El<State> = textInput(key: "field", \State.edit)
            .spellcheckSkip([2..<5, 3..<6, 1..<4, 11..<12, 9..<200])
            .spellcheckSkipRange(6..<7)
        let skipped = field.spellExclusions(for: .init("éabcde fg hi"))
        #expect(skipped.explicit == [2..<7, 9..<13])
        #expect(skipped.fullyCovers(2..<7))
        #expect(!skipped.fullyCovers(6..<9))
        #expect(!skipped.overlaps(7..<9))
        #expect(skipped.overlaps(6..<9))
        var edit = TextEdit().rich()
        edit.insertPill(id: "1", label: "mention")
        let pills = textInput(key: "pill", \State.edit).spellExclusions(for: edit)
        #expect(!pills.explicitlyOverlaps(1..<3))
        #expect(pills.fullyCovers(0..<edit.text.utf8.count))
        #expect(pills.overlaps(1..<3))
    }

    @Test func typingPauseAndSnapshotsUseTheSameRanges() throws {
        let rt = runtime()
        let initial = rt.frameSnapshot(at: 0.01).snapshot
        #expect(initial.commands.contains { if case .fill(let f) = $0 { f.role == "spelling" && f.textLineIndex == 0 } else { false } })
        let node = try #require(rt.flatNodes.first { $0.key == "field" })
        let field = node.el
        #expect(rt.activeMisspelledRanges(el: field, edit: rt.state.edit, readOnly: false, pauseCaret: nil) == [6..<11])
        #expect(rt.activeMisspelledRanges(el: field, edit: rt.state.edit, readOnly: false, pauseCaret: 11).isEmpty)
        #expect(rt.activeMisspelledRanges(el: field, edit: rt.state.edit, readOnly: true, pauseCaret: nil).isEmpty)
        #expect(rt.spellPauseSignature == 0)
        rt.update(at: 0.02) { s, _ in
            s.edit.setText("Hello wrnog world!")
            s.edit.setSelection(anchor: 6, focus: 6)
        }
        _ = rt.frameSnapshot(at: 0.02)
        #expect(rt.spellPauseSignature != 0)
        #expect(rt.spellPauseCaret(path: node.path, range: 6..<6) == 6)
        #expect(rt.spellPauseCaret(path: node.path, range: 5..<6) == nil)
        #expect(rt.spellPauseCaret(path: node.path + "/other", range: 6..<6) == nil)
        rt.update(at: 2) { s, _ in s.skip = [7..<8] }
        let hidden = rt.frameSnapshot(at: 2.01).snapshot
        #expect(!hidden.commands.contains { if case .fill(let f) = $0 { f.role == "spelling" } else { false } })
        #expect(rt.spellPauseSignature == 0)
    }

    @Test func cachedLearnAndSuggestionRevalidateTheMountedFieldAndWord() throws {
        let mutations: [(inout State) -> Void] = [
            { $0.secureField = true }, { $0.secureParent = true }, { $0.readOnly = true },
            { $0.skip = [7..<8] }, { $0.edit = TextEdit("Hello other world") },
            { $0.edit.replaceWithPill(range: 6..<11, id: "token", label: "wrnog") }
        ]
        for mutate in mutations {
            let rt = runtime()
            let field = try #require(rt.flatNodes.first { $0.key == "field" }?.path)
            rt.update(at: 0.01) { s, _ in mutate(&s) }
            _ = rt.frame(at: 0.02)
            let before = rt.state.edit.text
            var tx = Tx()
            for id in ["learn-spelling", "suggestion-0"] {
                rt.applyBuiltinFieldMenuPick(targetPath: field, pickedId: id, wordRange: 6..<11,
                    word: "wrnog", suggestions: ["wrong"], capturedLanguages: [], tx: &tx, at: 0.03)
            }
            #expect(rt.state.edit.text == before)
            #expect(rt.fieldSpelling.checker?.misspelledUTF8Ranges(in: "wrnog") == [0..<5])
        }
        let rt = runtime()
        let field = try #require(rt.flatNodes.first { $0.key == "field" }?.path)
        var tx = Tx()
        rt.applyBuiltinFieldMenuPick(targetPath: field, pickedId: "suggestion-0", wordRange: 6..<11,
            word: "wrnog", suggestions: ["wrong"], capturedLanguages: [], tx: &tx, at: 0.03)
        #expect(rt.state.edit.text == "Hello wrong world")
    }
}
