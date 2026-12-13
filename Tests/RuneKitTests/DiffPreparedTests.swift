import Foundation
import Testing
@testable import RuneKit

@Suite("Prepared diff documents, metadata and deferred context")
struct DiffPreparedTests {
    private func fixture(path: String = "a.rs", count: Int = 1_200, changes: Set<Int> = [50, 150]) -> (FileDiff, String) {
        let old = (1...count).map { "line \($0)\n" }.joined()
        let new = (1...count).map { changes.contains($0) ? "changed \($0)\n" : "line \($0)\n" }.joined()
        let diff = FileDiff.fromTextsWithContext(path: path, old: old, new: new, context: 3)
        return (diff.intoPatchOnly(), new)
    }

    @Test func workerPreparesAndViewerAdoptsOneIndexedLayout() async throws {
        let (file, text) = fixture()
        let prepared = await Task.detached {
            PreparedDiff([file], mode: .split, wrap: true, only: 0).withAttachedTexts([(0, text)])
        }.value
        var state = prepared.intoState()
        #expect(state.rev == 1 && state.keysRev != 0)
        #expect(state.mode == .split && state.wrap && state.only == 0)
        #expect(state.sharedFiles.first == file && state.diff.backing == .patchOnly)
        #expect(state.attachedText(file: 0) == text)
        #expect(state.digits() == 4)
        #expect(state.sideLine(file: 0, side: .old, line: 500) == "line 500")
        #expect(state.lineText(at: .init(side: .new, line: 50)) == "changed 50")
        let keys = state.keysRev
        let shared = state.sharedFiles
        let identity = state.filesPtr
        let duplicate = state.adoptPrepared(prepared)
        #expect(duplicate?.count == 1)
        #expect(state.filesPtr == identity && state.sharedFiles === shared)
        #expect(state.keysRev == keys && state.rev == 2)
        let fresh = PreparedDiff([fixture(path: "b.rs").0])
        #expect(state.adoptPrepared(fresh) == nil)
        #expect(shared[0] == file)
        let result = prepared.intoStateReusing(shared)
        #expect(result.state.sharedFiles === shared)
        #expect(result.discarded == [file])
        let drop = result.state.intoSendDrop()
        await Task.detached { withExtendedLifetime(drop) {} }.value
    }

    @Test func stripPreservesSoleSideAndFilteringRetainsFileIndices() {
        let added = FileDiff.fromTextsWithContext(path: "new", old: "", new: "a\nb\n", context: 3)
        let changed = FileDiff.fromTextsWithContext(path: "other", old: "1\n", new: "2\n", context: 3)
        var prepared = PreparedDiff([added, changed], mode: .split, only: 0)
        prepared.stripSources()
        #expect(!prepared.files[0].expandable)
        var state = prepared.intoState()
        #expect(state.soleSide() == .new && state.singleColumn() == .new)
        #expect(state.rowOfLine(file: 1, side: .new, line: 1) == nil)
        #expect(state.rowMeta(0)?.kind == .fileHeader)
        #expect(state.rowCount == 3)
        let original = state.keysRev
        state.showOnly(1)
        #expect(state.rowCount == 2 && state.keysRev != original)
        #expect(state.rowMeta(0)?.file == 1 && state.fileAtY(100) == 1)
        #expect(state.rowOfLine(file: 1, side: .new, line: 1) == 1)
        #expect(state.rowMeta(1) == DiffRowMeta(index: 1, file: 1, kind: .line, oldLine: 1, newLine: 1))
        state.showOnly(99)
        #expect(state.only == nil && state.rowCount == 5)
        #expect(state.rowOfLine(file: 1, side: .old, line: 1) == 4)
        let all = state.takeFiles()
        #expect(all.count == 2 && state.rowCount == 0)
        state.setSharedFiles(SharedFileDiffs(all))
        #expect(state.files == all)
    }

    @Test func requestsDeduplicateRecoverAndReplayOnSingleBatchAttachment() throws {
        let (file, text) = fixture()
        var state = DiffState(files: [file, file])
        #expect(state.hidden(file: 0, gap: 0) == nil)
        #expect(state.hidden(0, 0) == 46 && state.hidden(0, 1) == 93 && state.hidden(0, 2) == nil)
        let first = state.requestExpand(gap: 0, direction: .up)
        #expect(first)
        let repeatRequest = state.requestExpand(gap: 0, direction: .down)
        #expect(!repeatRequest)
        #expect(state.gapPending(gap: 0))
        state.failFileText(file: 0)
        #expect(!state.gapPending(gap: 0))
        let center = state.requestExpandAround(gap: 1)
        #expect(center)
        let leading = state.requestExpandAround(file: 1, gap: 0)
        #expect(leading)
        let invalid = state.requestExpandAround(file: 2, gap: 0)
        #expect(!invalid)
        let rev = state.rev
        #expect(state.attachFileTexts([(0, text), (-1, text), (1, text)]) == 2)
        #expect(state.rev == rev + 1)
        #expect(!state.gapPending(gap: 1) && state.hidden(0, 1) == 53)
        #expect(state.hidden(0, 2) == 1047 && state.hidden(1, 0) == 26)
        #expect(state.rowOfLine(side: .new, line: 72) != nil)
        #expect(state.rowOfLine(side: .new, line: 100) == nil)
        #expect(state.rowOfLine(side: .new, line: 130) != nil)
        let tail = state.requestExpandAround(gap: 2)
        #expect(!tail)
        #expect(state.hidden(0, 2) == 1027)
        state.setGapsExpanded(true)
        #expect((0...2).allSatisfy { state.hidden(0, $0) == 0 })
        #expect(state.rowOfLine(side: .new, line: 1200) != nil)
        state.setGapsExpanded(false)
        #expect(state.hidden(0, 1) == 93)
        #expect(state.detachFileText(file: 0) == text && !state.canExpand())
        #expect(state.hidden(0, 2) == nil)
        #expect(state.clearAttachedTexts() == [text])
        let removed = state.clearAttachedTexts()
        #expect(removed.isEmpty)
        #expect(state.files == [file, file])
    }

    @Test func rowLookupReturnsLastOverlapAndRejectsIllFormedMetrics() throws {
        var file = fixture().0
        var state = DiffState(diff: file)
        #expect(state.isFileMonotonic(0))
        file.hunks.reverse()
        state.setDiff(file)
        #expect(!state.isFileMonotonic(0))
        for mode in [DiffMode.unified, .split] {
            state.setMode(mode)
            let early = try #require(state.rowOfLine(side: .old, line: 150))
            let late = try #require(state.rowOfLine(side: .old, line: 50))
            #expect(early < late)
        }
        file.hunks.append(file.hunks[1])
        state.setDiff(file)
        let last = (0..<state.rowCount).last { state.rowMeta($0)?.newLine == 50 }
        #expect(state.rowOfLine(side: .new, line: 50) == last)
        #expect(!state.isFileMonotonic(0))
        #expect(state.rowOfLine(side: .new, line: 0) == nil)
        #expect(state.rowMeta(state.rowCount) == nil)
    }
}
