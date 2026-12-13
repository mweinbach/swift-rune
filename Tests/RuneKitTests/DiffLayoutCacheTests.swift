import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("DiffView compact keys and alternate layout")
struct DiffLayoutCacheTests {
    private func numbered(_ count: Int) -> String {
        (1...count).map { "line \($0)\n" }.joined()
    }

    private func files() -> [FileDiff] {
        let original = numbered(120)
        let updated = original.replacingOccurrences(of: "line 10\n", with: "line ten\nline ten_extra\n")
            .replacingOccurrences(of: "line 60\n", with: "line sixty\n")
            .replacingOccurrences(of: "line 110\n", with: "line one_ten\n")
        return ["a.rs", "b.rs"].map { FileDiff.fromTexts(path: $0, old: original, new: updated) }
    }

    private var repeated: String {
        """
        diff --git a/dup.rs b/dup.rs
        --- a/dup.rs
        +++ b/dup.rs
        @@ -1,2 +1,2 @@
         let a = 1;
        -old
        +new
        @@ -1,2 +1,2 @@
         let a = 1;
        -old2
        +new2
        diff --git a/bin.dat b/bin.dat
        Binary files a/bin.dat and b/bin.dat differ

        """
    }

    @Test func compactSpellingPreservesEveryBit() {
        #expect(MemoryLayout<CompactDiffKey>.stride == 16)
        let examples: [(CompactDiffKey, String)] = [
            (.init(10, .file), "df10"), (.init(1, .note), "df1.note"),
            (.init(7, .edit), "df7.edit"), (.init(3, .gap, 0), "df3.g0"),
            (.init(0, .old, 5, duplicate: 2), "df0.o5#2"),
            (.init(0, .context, 1, duplicate: 268_435_455), "df0.c1#268435455"),
            (.init(0, .context, 1, duplicate: 268_435_456), "df0.c1#268435456"),
            (.init(.max, .new, .max, duplicate: .max), "df4294967295.n4294967295#4294967295")
        ]
        for (key, expected) in examples {
            #expect(key.string == expected)
            let prefixes = ["df", String(repeating: "z", count: 92), String(repeating: "z", count: 93),
                            String(repeating: "名", count: 128), String(repeating: "y", count: 4096)]
            for prefix in prefixes {
                let emitted = key.withUTF8(prefix: prefix) { String(decoding: $0, as: UTF8.self) }
                #expect(emitted == "\(prefix)-\(expected)")
            }
        }
    }

    @Test func switchingRestoresExactArraysAndMovesTheVisibleAnchor() throws {
        var state = DiffState(files: files())
        let unified = state.rowIndex
        #expect(!state.hasAltLayout(.split) && !state.hasAltLayout(.unified))
        let anchor = unified.sections[1].first
        _ = state.setVisibleRows(anchor..<(anchor + 10))
        state.setMode(.split)
        let split = state.rowIndex
        #expect(state.hasAltLayout(.unified))
        #expect(split.keysRevision != unified.keysRevision)
        #expect(split.entries.count != unified.entries.count)
        #expect(state.visibleRows.lowerBound == split.sections[1].first)
        #expect(state.visibleRows.count == 10)

        for _ in 0..<3 {
            for (mode, expected) in [(DiffMode.unified, unified), (.split, split)] {
                state.mode = mode
                let actual = state.rowIndex
                let opposite = mode == .split ? unified : split
                #expect(state.keysRev == expected.keysRevision)
                #expect(actual.version == expected.version)
                #expect(actual.hunks == expected.hunks)
                #expect(actual.entries.map(\.identity) == expected.entries.map(\.identity))
                #expect(state.visibleRows.lowerBound == expected.sections[1].first)
                #expect(state.altLayoutAllocatedBytes == opposite.allocatedBytes)
                #expect(opposite.allocatedBytes <= DiffRowIndex.maxAlternateBytes)
                actual.entries.withUnsafeBufferPointer { a in
                    expected.entries.withUnsafeBufferPointer { b in
                        #expect(a.baseAddress == b.baseAddress)
                    }
                }
                for section in actual.sections.indices {
                    actual.sections[section].rows.withUnsafeBufferPointer { a in
                        expected.sections[section].rows.withUnsafeBufferPointer { b in
                            #expect(a.baseAddress == b.baseAddress)
                        }
                    }
                }
            }
        }
        let revision = state.rev
        state.setMode(.split)
        #expect(state.rev == revision)
        state.clearAltLayout()
        #expect(state.altLayoutAllocatedBytes == nil)
        #expect(state.rowIndex.version == split.version)
        state.setMode(.unified)
        #expect(state.hasAltLayout(.split))
        _ = state.setVisibleRows(0..<0)
        state.trimChunksToVisible()
        #expect(!state.hasAltLayout(.split))
        state.setMode(.split)
        #expect(state.hasAltLayout(.unified))
        state.rest()
        #expect(!state.hasAltLayout(.unified))
    }

    @Test func remappingSupportsHeaderlessViewsAndClearsMissingRows() throws {
        var state = DiffState(files: files())
        let before = state.rowIndex.withoutHeaders
        let anchor = try #require(before.firstIndex { $0.file == 1 })
        _ = state.setVisibleRows(anchor..<(anchor + 3), inlineHeaders: false)
        state.setMode(.split)
        let split = state.rowIndex.withoutHeaders
        #expect(split[state.visibleRows.lowerBound].key == before[anchor].key)
        #expect(state.visibleRows.count == 3)

        state.setMode(.unified)
        let added = try #require(state.rowIndex.findKeyRow(.init(0, .new, 61)))
        _ = state.setVisibleRows(added..<(added + 2))
        state.setMode(.split)
        #expect(state.visibleRows.isEmpty)
        #expect(state.firstVisibleRow == nil)
    }

    @Test func trimUsesTheVisibleRowsOfAHeaderlessLayout() throws {
        // New line 257 is the first line of chunk 2. Looking it up two
        // hidden file headers too early would evict the next chunk, 3.
        let old = numbered(512)
        let file = FileDiff.fromTextsWithContext(path: "a.rs", old: old, new: "changed\n" + old, context: 600)
        var state = DiffState(files: [file, file])
        let highlighter = SyntaxHighlighter(id: "plain") { _, _ in [] }
        state.setHighlighter(highlighter)
        for chunk: UInt32 in 0..<4 {
            _ = state.highlights(file: 1, side: .new, line: chunk * 128 + 1)
        }
        #expect(state.highlightCache.count == 4)
        let start = try #require(state.rowOfLine(file: 1, side: .new, line: 257)) - 2
        _ = state.setVisibleRows(start..<(start + 1), inlineHeaders: false)
        state.setMode(.split)
        #expect(state.hasAltLayout(.unified))
        #expect(state.visibleRows == start..<(start + 1))
        state.trimChunksToVisible()
        #expect(!state.hasAltLayout(.unified))
        let kept = (0..<4).filter {
            state.highlightCache.contains(file: 1, side: .new, chunk: UInt32($0), highlighterId: highlighter.id)
        }
        #expect(kept == [1, 2, 3])
    }

    @Test func malformedLinesAndAnnotationSuffixesRemainAddressable() throws {
        // Optional line numbers are legal in the Swift model. A missing
        // number has no line index, even when the numbered lines are sorted.
        var file = FileDiff.fromTexts(path: "a.rs", old: "", new: numbered(5))
        let missing = DiffLine(kind: .addition, oldNumber: nil, newNumber: nil, text: "without a number")
        file.hunks[0].lines.append(contentsOf: [missing, missing])
        let notes = ["review", "review", "review#1", "review#1", "review"].map {
            DiffAnnotation(id: $0, side: .new, line: 2, body: "note")
        }
        var state = DiffState(files: [file], annotations: notes)
        for mode in [DiffMode.unified, .split] {
            state.setMode(mode)
            let layout = state.rowIndex
            let keys = state.allRowKeys
            #expect(Set(keys).count == layout.entries.count)
            #expect(keys.contains("df0.n0"))
            #expect(keys.contains("df0.n0#1"))
            if mode == .unified {
                #expect(keys.filter { $0.hasPrefix("df0.a") } == [
                    "df0.areview", "df0.areview#2", "df0.areview#1", "df0.areview#1#1", "df0.areview#3"
                ])
            }
            for (index, entry) in layout.entries.enumerated() {
                #expect(layout.findRow(entry.identity) == index)
            }
        }
    }

    @Test(arguments: [false, true]) func visiblePageAndCaretUseTheDisplayedLayout(headers: Bool) throws {
        let first = FileDiff.fromTexts(path: "a.rs", old: "", new: numbered(8))
        let second = FileDiff.fromTexts(path: "b.rs", old: "", new: numbered(8))
        var state = DiffState(files: [first, second])
        func displayPage() throws {
            let start = try #require(state.rowOfLine(file: 1, side: .new, line: 1)) - (headers ? 0 : 2)
            _ = state.setVisibleRows(start..<(start + 4), inlineHeaders: headers)
        }
        try displayPage()
        let firstLine = DiffCursor(file: 1, side: .new, line: 1)
        state.setCursor(firstLine)
        var tx = Tx()
        #expect(state.handleKey(KeyEvent(key: .arrowDown), tx: &tx) == .handled)
        #expect(state.cursor?.at.line == 2)
        #expect(tx.scrollRevealRequests.isEmpty)
        state.setCursor(firstLine)
        #expect(state.handleKey(KeyEvent(key: .pageDown), tx: &tx) == .handled)
        #expect(state.cursor?.at.line == 4)
        #expect(tx.scrollRevealRequests.count == 1)
        let started = state.startEdit(1, line: 2)
        try #require(started)
        try displayPage()
        tx = Tx()
        #expect(state.editTyped(KeyEvent(key: .arrowDown), tx: &tx) == .moved)
        #expect(state.editLine?.line == 3)
        #expect(tx.scrollRevealRequests.isEmpty)
        #expect(state.editTyped(KeyEvent(key: .arrowDown), tx: &tx) == .moved)
        #expect(state.editLine?.line == 4)
        #expect(tx.scrollRevealRequests.count == 1)
    }

    @Test func lookupMatchesLinearScanForDuplicateHunksGapsAndEdits() throws {
        var state = DiffState(files: FileDiff.parseUnified(repeated) + files())
        try #require(state.files.count == 4)
        state.expand(file: 2, gapIndex: 1, direction: .down)
        state.expand(file: 2, gapIndex: 1, direction: .up)
        #expect(!state.isFileMonotonic(0))
        #expect(state.isFileMonotonic(2))
        let started = state.startEdit(3, line: 60)
        try #require(started)
        for mode in [DiffMode.unified, .split] {
            state.setMode(mode)
            let index = state.rowIndex
            for (row, entry) in index.entries.enumerated() {
                #expect(index.findRow(entry.identity) == row)
            }
            #expect(index.findKeyRow(.init(99, .file)) == nil)
            #expect(index.findKeyRow(.init(2, .gap, 99)) == nil)
            let added = index.findKeyRow(.init(2, .new, 61))
            #expect((added != nil) == (mode == .unified))
            #expect(state.allRowKeys.contains("df0.c1#1"))
            #expect(state.allRowKeys.contains("df1.note"))
            #expect(state.allRowKeys.contains("df3.edit"))
        }
    }

    @Test func mutationsCannotReuseStaleLayouts() {
        var state = DiffState(files: files())
        func change(_ mutation: (inout DiffState) -> Void) {
            state.setMode(.unified)
            state.setMode(.split)
            state.setMode(.unified)
            #expect(state.hasAltLayout(.split))
            mutation(&state)
            #expect(!state.hasAltLayout(.split))
            state.setMode(.split)
            let expected = DiffRowIndex(state)
            #expect(state.rowIndex.hunks == expected.hunks)
            #expect(state.rowIndex.entries.map(\.identity) == expected.entries.map(\.identity))
            #expect(state.rowIndex.sections.map(\.rows) == expected.sections.map(\.rows))
        }
        change { $0.expand(file: 0, gapIndex: 0, direction: .down) }
        change { $0.setGapsExpanded(true) }
        change { $0.setGapsExpanded(false) }
        change { $0.setCollapsed(file: 0, true) }
        change { $0.setCollapsed(file: 0, false) }
        change { $0.showOnly(1) }
        change { $0.showOnly(nil) }
        change { diff in
            let changed = diff.startEdit(0, line: 10)
            #expect(changed)
        }
        change { $0.editPlace(0, line: 60, column: 0) }
        change { $0.stopEdit() }
        change { diff in
            let changed = diff.startEdit(0, line: 10)
            #expect(changed)
        }
        change { diff in
            let changed = diff.cancelEdit()
            #expect(changed)
        }
        change { $0.setAnnotations([.init(id: "review α", side: .new, line: 10, body: "comment")]) }
        change { $0.setFiles([.fromTexts(path: "c.rs", old: "a\nb\n", new: "a\nB\nc\n")]) }
        change { _ = $0.adoptPrepared(PreparedDiff(files())) }
        change { _ = $0.takeFiles() }
        #expect(state.rowCount == 0)
        let patch = "--- a/p.rs\n+++ b/p.rs\n@@ -20,3 +20,3 @@\n line 20\n-line 21\n+line twenty-one\n line 22\n"
        state = DiffState(files: FileDiff.parseUnified(patch))
        change { diff in
            let changed = diff.attachFileText(file: 0, text: numbered(40))
            #expect(changed)
        }
        change { diff in #expect(diff.detachFileText(file: 0) != nil) }
        change { diff in
            let changed = diff.attachFileText(file: 0, text: numbered(40))
            #expect(changed)
        }
        change { diff in #expect(!diff.clearAttachedTexts().isEmpty) }
    }

    @Test func expandedAndEditTailLayoutsReserveTheirRowCounts() throws {
        var state = DiffState(files: files())
        // Compare with a single reservation on this platform. The system
        // allocator may round byte sizes up by more than one element.
        func checkReservation<Row>(_ rows: [Row]) {
            var reserved: [Row] = []
            reserved.reserveCapacity(rows.count)
            #expect(rows.capacity <= reserved.capacity)
        }
        func verify() {
            let index = state.rowIndex
            checkReservation(index.entries)
            checkReservation(index.withoutHeaders)
            for section in index.sections { checkReservation(section.rows) }
        }
        state.setGapsExpanded(true)
        #expect(state.rowCount > 200)
        verify()
        state.setGapsExpanded(false)
        state.expand(file: 0, gapIndex: 1, direction: .down)
        state.expand(file: 0, gapIndex: 1, direction: .up)
        verify()
        let started = state.startEdit(0, line: 10)
        try #require(started)
        state.setGapsExpanded(false)
        #expect(state.rowOfLine(file: 0, side: .new, line: 121) != nil)
        verify()
        state.mode = .split
        verify()
    }

    @Test @MainActor func viewEmitsCompactKeysWithTheSwiftViewPrefix() throws {
        var state = DiffState(files: FileDiff.parseUnified(repeated) + files())
        let started = state.startEdit(2, line: 6)
        try #require(started)
        state.annotations = [DiffAnnotation(id: "review α", file: 2, side: .new, line: 6, body: "comment")]
        for mode in [DiffMode.unified, .split] {
            state.mode = mode
            let rt = Runtime(state: state, viewport: Vec2(800, 500), pixelScale: 1) { value, cx in
                DiffView<DiffState>(key: "review", kit: .neutral(dark: false), get: { $0 }, set: { $0 = $1 })
                    .build(state: value, cx: cx)
            }
            _ = rt.frame(at: 0)
            let list = try #require(rt.virtualLists.values.first)
            #expect(list.lastKeys == state.allRowKeys.map { "review-" + $0 })
            #expect(list.overscanScreens == 0.6)
            #expect(list.edgeScreens == 0.3)
        }
    }
}
