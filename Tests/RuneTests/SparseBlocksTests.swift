import Foundation
import Testing
@testable import Rune

@Suite("Sparse rich paragraph runs and shared undo metadata")
struct SparseBlocksTests {
    private func identity<Element>(_ values: [Element]) -> UInt {
        values.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
    }

    private func payload(_ e: TextEdit, maxBytes: Int = 1 << 20) throws -> [String: Any] {
        let data = try #require(e.historyJson(maxSteps: 128, maxBytes: maxBytes))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func denseViewIsLazyAndPreservedOnlyAcrossCompatibleEdits() {
        let lineCount = 10_000
        let text = String(repeating: "a\n", count: lineCount - 1) + "b"
        var e = TextEdit(text, multiline: true)
        #expect(e.blockStorage.isPlain)
        #expect(!e.hasCachedBlocks)
        for i in 0..<60 { e.insert(i % 9 == 0 ? "\n" : "z", kind: .text) }
        #expect(!e.hasCachedBlocks)
        #expect(e.historyLen().undo == 1)
        #expect(e.undo() == true)
        #expect(e.text == text)
        for _ in 0..<TextEdit.maxHistorySteps {
            e.breakHistoryGroup()
            e.insert("a", kind: .text)
        }
        #expect(e.historyLen().undo == TextEdit.maxHistorySteps)
        #expect(e.historyBytes == TextEdit.maxHistorySteps)
        #expect(!e.hasCachedBlocks)
        let dense = e.blocks
        #expect(dense.count == lineCount)
        #expect(dense.allSatisfy { $0 == .paragraph })
        #expect(e.hasCachedBlocks)
        var fork = e
        fork.insert("z", kind: .text)
        #expect(fork.hasCachedBlocks)
        #expect(identity(fork.blocks) == identity(dense))
        fork.breakHistoryGroup()
        fork.insert("\n")
        #expect(!fork.hasCachedBlocks)
        #expect(fork.blocks.count == lineCount + 1)
        #expect(e.blocks.count == lineCount)
        #expect(fork.undo() == true)
        #expect(fork.blocks.count == lineCount)
        fork.isSecure = true
        #expect(!fork.hasCachedBlocks)
        #expect(fork.blocks.isEmpty)
    }

    @Test func paragraphMutationsMatchDenseOracle() {
        var seed: UInt32 = 0xab72_1413
        func next(_ n: Int) -> Int {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Int(seed % UInt32(n))
        }
        let kinds: [Block] = [.paragraph, .quote, .code, .bullet(1), .heading(3), .numbered(0), .rule]
        func kind() -> Block { kinds[next(kinds.count)] }
        var dense = (0..<61).map { _ in kind() }
        var sparse = SparseBlocks(dense)
        for _ in 0..<1_500 {
            let a = next(dense.count)
            let end = a + next(dense.count - a)
            switch next(4) {
            case 0:
                let new = kind()
                dense[a] = new
                sparse[a] = new
            case 1:
                let first = kind(), rest = kind(), inserted = next(31)
                dense.replaceSubrange(a...end, with: [first] + Array(repeating: rest, count: inserted))
                sparse.spliceLines(a...end, merged: first, inserted: inserted, continuation: rest)
            case 2:
                let fragment = (0..<27).map { _ in kind() }
                let start = next(26)
                for i in start..<27 where a + i - start < dense.count { dense[a + i - start] = fragment[i] }
                sparse.overlay(SparseBlocks(fragment), start..<27, at: a)
            default:
                let new = kind()
                for i in a...end where dense[i] != .code { dense[i] = new }
                sparse.update(a...end) { $0 == .code ? $0 : new }
            }
            #expect(sparse.dense() == dense)
            #expect(sparse == SparseBlocks(dense))
            let first = next(dense.count)
            let selection = first...(first + next(dense.count - first))
            #expect(sparse.all(in: selection) { $0 != .code } == dense[selection].allSatisfy { $0 != .code })
        }
    }

    @Test func rulesAndPolicyNormalizationOperateOnRuns() {
        var sparse: SparseBlocks = [.rule, .paragraph, .rule, .rule, .quote, .rule]
        #expect(sparse.nextLine(from: 1, skipping: .rule) == 1)
        #expect(sparse.nextLine(from: 2, skipping: .rule) == 4)
        #expect(sparse.nextLine(from: 5, skipping: .rule) == nil)
        #expect(sparse.previousLine(before: 1, skipping: .rule) == nil)
        #expect(sparse.previousLine(before: 4, skipping: .rule) == 1)
        #expect(sparse.previousLine(before: 6, skipping: .rule) == 4)
        sparse.update(0...5) { _ in .rule }
        #expect(sparse.runs.count == 1)
        #expect(sparse.nextLine(from: 1, skipping: .rule) == nil)
        sparse.sync(lines: 5, allowed: nil, text: "\nπ\n\n🪶\n")
        #expect(sparse.dense() == [.rule, .paragraph, .rule, .paragraph, .rule])
        sparse.sync(lines: 5, allowed: .paragraph, text: "\nπ\n\n🪶\n")
        #expect(sparse.isPlain)
    }

    @Test func compactPlainHistoryAlsoAcceptsValidatedLegacyBlocks() throws {
        let doc = "a\nb\nc\nd"
        var e = TextEdit(doc, multiline: true)
        e.insert("!")
        var json = try payload(e)
        var undo = try #require(json["undo"] as? [[String: Any]])
        for side in ["b","a"] {
            var meta = try #require(undo[0][side] as? [String: Any])
            #expect((meta["k"] as? [String]) == [])
            meta["k"] = ["p","p","p","p"]
            undo[0][side] = meta
        }
        var compact = TextEdit(e.text, multiline: true)
        #expect(compact.restoreHistoryJson(try JSONSerialization.data(withJSONObject: json)))
        #expect(compact.undo() == true)
        #expect(compact.text == doc)
        #expect(compact.blockStorage.isPlain)
        json["undo"] = undo
        var legacy = TextEdit(e.text, multiline: true)
        #expect(legacy.restoreHistoryJson(try JSONSerialization.data(withJSONObject: json)))
        #expect(legacy.undo() == true)
        #expect(legacy.blocks == Array(repeating: .paragraph, count: 4))
        var bad = try #require(undo[0]["b"] as? [String: Any])
        bad["k"] = ["p","p","p"]
        undo[0]["b"] = bad
        json["undo"] = undo
        var rejected = TextEdit(e.text, multiline: true)
        #expect(!rejected.restoreHistoryJson(try JSONSerialization.data(withJSONObject: json)))
        #expect(rejected.historyLen().undo == 0)
    }

    @Test func jsonBudgetsSerializedSidesEvenIfAllMetadataIsShared() throws {
        let doc = String(repeating: "x\n", count: 9_999) + "y"
        var styled = TextEdit.fromRichParts(text: doc, blocks: [.heading(1)])
        var plain = TextEdit(doc, multiline: true)
        for _ in 0..<80 {
            styled.insert("!")
            plain.insert("!")
        }
        #expect(styled.historyLen().undo == 80)
        #expect(styled.blockStorage.runs.count == 1)
        let json = try payload(styled, maxBytes: 65_536)
        let undo = try #require(json["undo"] as? [[String: Any]])
        #expect(undo.count == 1)
        let before = try #require(undo[0]["b"] as? [String: Any])
        #expect((before["k"] as? [Any])?.count == 10_000)
        let plainJSON = try payload(plain, maxBytes: 65_536)
        #expect((plainJSON["undo"] as? [Any])?.count == 80)
        #expect(!styled.hasCachedBlocks)
        #expect(!plain.hasCachedBlocks)
    }

    @Test func undoBudgetDeduplicatesStorageAndEvictsDistinctEdits() {
        var doc = "Heading\n"
        var marks: [RichMarkRange] = []
        for _ in 0..<500 {
            let start = doc.utf8.count
            marks.append(.init(start: start, end: start + 4, mark: .bold))
            doc += "bold plain\n"
        }
        doc += "tail "
        var e = TextEdit.fromRichParts(text: doc, richMarks: marks, blocks: [.heading(1)])
        let initial = e
        for _ in 0..<80 {
            e.breakHistoryGroup()
            e.insert("!", kind: .text)
        }
        #expect(e.historyLen().undo == 80)
        #expect(identity(e.richMarks) == identity(initial.richMarks))
        #expect(identity(e.blockStorage.runs) == identity(initial.blockStorage.runs))
        #expect(e.historyBytes > TextEdit.maxHistoryBytes)
        #expect(e.uniqueHistoryBytes == 500 * 40 + 12 + 80)
        let mark = e.historyTrimAfterBytes
        #expect(mark > e.historyBytes)
        let raw = e.historyBytes
        for _ in 0..<20 { e.insert("b", kind: .text) }
        #expect(e.historyBytes == raw + 20)
        #expect(e.historyTrimAfterBytes == mark)
        for _ in 0..<40 { #expect(e.undo() == true) }
        #expect(identity(e.richMarks) == identity(initial.richMarks))
        #expect(identity(e.blockStorage.runs) == identity(initial.blockStorage.runs))
        for _ in 0..<60 {
            e.setCaret(0)
            e.breakHistoryGroup()
            e.insert("z", kind: .text)
        }
        #expect(e.historyLen().redo == 0)
        #expect(e.historyLen().undo < 60)
        #expect(e.historyLen().undo > 0)
        #expect(e.uniqueHistoryBytes <= TextEdit.maxHistoryBytes)
        let result = e.text
        #expect(e.undo() == true)
        #expect(e.text.utf8.count == result.utf8.count - 1)
        #expect(e.redo() == true)
        #expect(e.text == result)
    }
}
