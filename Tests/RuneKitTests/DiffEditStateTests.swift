import Foundation
import Rune
import Testing
@testable import RuneKit

@Suite("Editing a diff recomputes only the active file")
struct DiffEditStateTests {
    private func sample() -> DiffState {
        let text = (1...100).map { "line \($0)\n" }.joined()
        return DiffState(files: [
            FileDiff.fromTexts(path: "a.rs", old: text, new: text.replacingOccurrences(of: "line 50\n", with: "line fifty\n")),
            FileDiff.fromTexts(path: "b.rs", old: "one\n", new: "two\n"),
        ])
    }

    @Test func startExpandsContextRecomputesLinesAndStopKeepsChanges() throws {
        var state = sample()
        let other = state.files[1]
        #expect(state.canEdit(0) && state.canEdit(1) && !state.canEdit(2))
        #expect(!state.computeGaps().isEmpty)
        let started = state.startEdit(0, line: 10)
        #expect(started && state.editing == 0 && state.editLine == DiffLineRef(side: .new, line: 10))
        #expect(state.editKey == "df0.edit" && state.computeGaps().isEmpty)
        let row = try #require(state.rowOfLine(side: .new, line: 10))
        #expect(state.rowIndex.entries[row].key == state.editKey && state.rowMeta(row)?.oldLine == 10)
        var tx = Tx()
        state.editField?.setText("ten")
        #expect(state.editInput(tx: &tx) == 0)
        #expect(state.files[0].additionsCount == 2 && state.files[0].deletionsCount == 2)
        let changed = try #require(state.rowOfLine(side: .new, line: 10))
        #expect(state.rowMeta(changed)?.oldLine == nil && state.rowIndex.entries[changed].key == "df0.edit")
        #expect(state.editTyped(KeyEvent(key: .arrowDown), tx: &tx) == .moved)
        #expect(state.editLine?.line == 11 && state.editField?.text == "line 11")
        let new = state.editText
        state.stopEdit()
        #expect(state.editing == nil && state.editField == nil && state.editText == nil && state.editKey == nil)
        #expect(state.files[0].text(.new) == new && state.files[1] == other)
        #expect(!state.rowIndex.entries.contains { $0.key.hasSuffix(".edit") })
    }

    @Test func cancelAndUndoPreserveContextInCleanFiles() throws {
        let source = "alpha\nbeta\n"
        var state = DiffState(diff: FileDiff.fromTexts(path: "a.rs", old: source, new: source))
        #expect(state.rows().isEmpty)
        _ = state.startEdit(line: 2)
        #expect(state.rows().count == 2)
        #expect(state.fileCodeWidth(file: 0, font: TextStyle()) > 0)
        var tx = Tx()
        state.editField?.insert("changed ")
        #expect(state.editInput(tx: &tx) == 0)
        #expect(state.files[0].hunks.count == 1)
        #expect(state.editTyped(KeyEvent(key: .command("z")), tx: &tx) == .changed)
        #expect(state.files[0].hunks.isEmpty && state.rows().count == 2)
        state.editField?.insert("replaced ")
        #expect(state.editInput(tx: &tx) == 0)
        let cancelled = state.cancelEdit()
        #expect(cancelled && state.files[0].text(.new) == source && state.rows().isEmpty)
        let again = state.cancelEdit()
        #expect(!again)
    }

    @Test func rejectsReadOnlyAndPreservesCurrentSession() throws {
        let writable = FileDiff.fromTexts(path: "ok.rs", old: "old\n", new: "new\n")
        var patch = writable
        patch.stripSources()
        var binary = writable
        binary.isBinary = true
        let deleted = FileDiff.between(oldPath: "gone.rs", newPath: nil, old: "x\n", new: "")
        let emptied = FileDiff.fromTexts(path: "empty.rs", old: "x\n", new: "")
        var state = DiffState(files: [writable, deleted, emptied, binary, patch])
        _ = state.startEdit(line: 1)
        for file in [-1, 1, 2, 3, 4, 5] {
            #expect(!state.canEdit(file))
            let started = state.startEdit(file, line: 1)
            #expect(!started && state.editing == 0 && !state.editPlaces(file))
        }
    }

    @Test func splitEmptyTailAndBreakKeepFieldAtDocumentEnd() throws {
        let diff = FileDiff.fromTexts(path: "a.rs", old: "a", new: "b")
        var state = DiffState(diff: diff, mode: .split)
        _ = state.startEdit(line: 1)
        var tx = Tx()
        state.editField?.setText("")
        #expect(state.editInput(tx: &tx) == 0)
        #expect(state.editText == "" && state.singleColumn() == nil)
        let row = try #require(state.rowOfLine(side: .new, line: 1))
        #expect(state.rowMeta(row)?.oldLine == nil && state.rowIndex.entries[row].key == state.editKey)
        _ = state.cancelEdit()
        _ = state.startEdit(line: 1)
        state.editField?.setCaret(1)
        #expect(state.editTyped(KeyEvent(key: .enter), tx: &tx) == .changed)
        #expect(state.editLine?.line == 2 && state.editText == "b\n")
        let tail = try #require(state.rowOfLine(side: .new, line: 2))
        #expect(state.rowIndex.entries[tail].key == state.editKey && state.editField?.text == "")
    }

    @Test func reloadFollowsPathOnlyForMatchingNewText() throws {
        var state = sample()
        _ = state.startEdit(1, line: 1)
        state.editField?.insert("saved ")
        var tx = Tx()
        #expect(state.editInput(tx: &tx) == 1)
        let saved = try #require(state.editText)
        state.setFiles([FileDiff.fromTexts(path: "b.rs", old: "different\r\n", new: "saved two\r\n")])
        #expect(state.editing == 0 && state.editText == saved && state.editKey == "df0.edit")
        #expect(state.editTyped(KeyEvent(key: .command("z")), tx: &tx) == .changed)
        #expect(state.editText == "two\n" && state.files[0].text(.old) == "different\r\n")
        state.setFiles([FileDiff.fromTexts(path: "b.rs", old: "different\n", new: "new content\n")])
        #expect(state.editing == nil && state.editField == nil)
    }
}
