import Testing
import RuneHeadless

@Suite("Direct headless diff imports")
struct HeadlessDiffImportTests {
    @Test func parseFoldNavigateAndRender() {
        let file = FileDiff.fromTexts(path: "f", old: "a\n", new: "b\n")
        var patch = parse(file.patch())
        #expect(patch.first?.backing == .patchOnly)
        pairLines(&patch[0].hunks)
        #expect(patch.first?.hunks[0].indexedSplitRows == [.pair(del: 0, add: 1)])
        let folded = parseFolded(file.patch(), context: 0)
        var state = DiffState(files: folded)
        state.setMode(.split)
        state.stepLine(1)
        #expect(state.cursor == DiffLineRef(file: 0, hunk: 0, line: 1, side: .new))
        #expect(state.selectedText() == "b")
        #expect(wordDiff("a", "b").old == 0..<1)
        let doc = HeadlessDiff<DiffState>("review").state(\.self).build(state)
        #expect(doc.keyId == "review")
    }
}
