import Foundation
import Testing
@testable import RuneKit

@Suite("Headless diff source backing, folded patches and exact edits")
struct DiffSourceParityTests {
    @Test func originalSourcesLineLookupAndPatchOnlyLifetime() throws {
        let old = "one\r\ntwo\r\nthree\r\nfour\r\nlast\r"
        let new = "one\r\ntwo\r\nTHREE\r\nfour\r\nlast\r"
        var file = FileDiff.fromTextsWithContext(path: "a.swift", old: old, new: new, context: 0)
        #expect(file.text(.old) == old && file.text(.new) == new)
        #expect(file.text(side: .old) == "one\ntwo\nthree\nfour\nlast")
        #expect(file.oldLen() == 5 && file.newLen() == 5)
        #expect(file.lastLine == 5)
        #expect(file.backing == .sourceBacked && file.expandable)
        #expect(file.sourceBytes >= old.utf8.count + new.utf8.count)
        #expect(file.lineText(.init(side: .new, line: 0)) == nil)
        #expect(file.lineText(.init(side: .new, line: 3)) == "THREE")
        #expect(file.lineText(.init(side: .old, line: 5)) == "last")
        #expect(file.contextLine(old: 10, new: 4) == "four")
        let whole = file
        file.stripSources()
        #expect(file == whole.intoPatchOnly())
        #expect(file.sourceBytes == 0)
        #expect(file.backing == .patchOnly && !file.expandable)
        #expect(file.text(.old) == nil && file.text(.new) == nil)
        #expect(file.lineText(.init(side: .new, line: 3)) == "THREE")
        #expect(file.lineText(.init(side: .old, line: 5)) == nil)
        #expect(file.contextLine(old: 2, new: 2) == nil)
        #expect(file.oldLen() == nil && file.newLen() == nil)
        #expect(whole.hunks == file.hunks && whole.patch() == file.patch())
        #expect(whole.sourceBytes > 0)
        let oneSided = FileDiff.fromTexts(path: "empty", old: "", new: "added")
        #expect(oneSided.soleSide == .new)
        #expect(oneSided.oldLen() == 0)
        #expect(oneSided.intoPatchOnly().soleSide == nil)
        let removed = FileDiff.between(oldPath: "f", newPath: nil, old: "a", new: "")
        #expect(removed.intoPatchOnly().soleSide == .old)
        var lines: [String] = []
        let identical = FileDiff.fromTexts(path: "same", old: "x\ny\n", new: "x\ny\n")
        identical.forEachLine { lines.append($0) }
        #expect(lines.isEmpty)
        identical.forEachLine(includeZeroHunk: true) { lines.append($0) }
        #expect(lines == ["x", "y", "x", "y"])
    }

    @Test func lineNumbersWithNoContextCountThePrecedingLinesAndCompareByteExactText() throws {
        let a = "first\nsecond\nthird\n"
        let b = "first\nsecond\ninserted\nthird\n"
        let add = FileDiff.between(old: a, new: b, context: 0)
        let deletion = FileDiff.between(old: b, new: a, context: 0)
        #expect(add.hunks.first?.unifiedHeader == "@@ -2,0 +3 @@ second")
        #expect(deletion.hunks.first?.unifiedHeader == "@@ -3 +2,0 @@ second")
        #expect(add.hunks.first?.first(on: .old) == 3)
        #expect(deletion.hunks.first?.first(on: .new) == 3)
        let normalized = FileDiff.fromTexts(path: "unicode", old: "caf\u{e9}\n", new: "cafe\u{301}\n")
        #expect(normalized.additions == 1 && normalized.deletions == 1)
        let only = try #require(normalized.hunks.first)
        #expect(only.indexedSplitRows == [.pair(del: 0, add: 1)])
        #expect(only.lines.map(\.changes) == [[0..<5], [0..<6]])
    }

    @Test func patchRoundTripsQuotedPathsModeChangesAndBinaryMetadata() throws {
        var modified = FileDiff.fromTexts(path: "a.txt", old: "a\nb\n", new: "a\nx")
        modified.oldMode = "100644"
        modified.newMode = "100755"
        let added = FileDiff.between(oldPath: nil, newPath: "folder/new file.swift", old: "", new: "let n = 1\n")
        let deleted = FileDiff.between(oldPath: "old.txt", newPath: nil, old: "bye", new: "")
        var copied = FileDiff.between(oldPath: " source", newPath: "folder/\"new\"\t\\name ",
                                      old: "alpha\nbeta\n", new: "alpha\ngamma\n")
        copied.status = .copied
        copied.similarity = 75
        var binary = FileDiff.between(oldPath: "a b/old.bin", newPath: "new.bin", old: "x\0y", new: "x\0z")
        binary.similarity = 50
        let paths = ["\u{a0}leading", "name\u{2003}", "\u{3000}both\u{3000}", "dir b/new\tfile", "a\u{1f}b"]
        for file in [modified, added, deleted, copied, binary] + paths.map({
            FileDiff.fromTexts(path: $0, old: "left\n", new: "right\n")
        }) {
            let patch = file.patch()
            let parsed = FileDiff.parse(patch)
            #expect(parsed.count == 1)
            let got = try #require(parsed.first)
            #expect(got.oldPath == file.oldPath && got.newPath == file.newPath)
            #expect(got.status == file.status && got.similarity == file.similarity)
            #expect(got.hunks == file.hunks)
            #expect(got.isBinary == file.isBinary)
            #expect(got.backing == .patchOnly)
            #expect(got.patch() == patch)
        }
        let header = #"diff --git a/old.txt "b/dir b/new\tfile.txt""# + "\r\n"
        let parsed = try #require(FileDiff.parse(header).first)
        #expect(parsed.oldPath == "old.txt")
        #expect(parsed.newPath == "dir b/new\tfile.txt")
        #expect(parsed.status == .renamed(from: "old.txt"))
        let dos = modified.patch().replacingOccurrences(of: "\n", with: "\r\n")
        #expect(FileDiff.parse(dos) == FileDiff.parse(modified.patch()))
    }

    @Test func codableSourceBackedAndPatchOnlyRoundTrips() throws {
        let fromText = FileDiff.fromTexts(path: "f", old: "a\r\nb\n", new: "a\r\nc")
        let parsed = try #require(FileDiff.parse(fromText.patch()).first)
        for file in [fromText, parsed, fromText.intoPatchOnly()] {
            let json = try JSONEncoder().encode(file)
            let dictionary = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
            #expect(dictionary["old_path"] as? String == "f")
            #expect((dictionary["sources"] != nil) == file.expandable)
            let result = try JSONDecoder().decode(FileDiff.self, from: json)
            #expect(result == file)
            #expect(result.text(.old) == file.text(.old))
            #expect(result.text(.new) == file.text(.new))
        }
    }

    @Test func fullContextFoldingRepairsPublicPairEditsAndMatchesDirectParse() throws {
        let original = (1...48).map { "line \($0)\n" }.joined()
        let revised = (1...48).map { $0 % 12 == 0 ? "changed \($0)\n" : "line \($0)\n" }.joined()
        let patch = FileDiff.fromTextsWithContext(path: "large", old: original, new: revised, context: 48).patch()
        let parsed = try #require(FileDiff.parse(patch).first)
        for amount in [0, 1, 3, 8, 80, Int.max] {
            let folded = parsed.fold(context: amount)
            #expect(FileDiff.parseFolded(patch, context: amount) == [folded])
            #expect(folded.text(.old) == original && folded.text(.new) == revised)
            #expect(folded.hunks.count == (amount < 6 ? 4 : 1))
        }
        var damaged = parsed
        for i in damaged.hunks[0].lines.indices {
            damaged.hunks[0].lines[i].pair = 12345
            damaged.hunks[0].lines[i].changes = [100..<200]
        }
        let restored = try JSONDecoder().decode(FileDiff.self, from: JSONEncoder().encode(damaged))
        #expect(restored.fold(context: 2) == parsed.fold(context: 2))
        let mixed = patch + parsed.fold(context: 1).patch() + "diff --git a/bin b/bin\nGIT binary patch\n"
        #expect(FileDiff.parseFolded(mixed, context: 2) == FileDiff.parse(mixed).map { $0.fold(context: 2) })
    }

    @Test func foldingManySeparatedChangesProducesCompactPairedHunks() throws {
        var patch = "--- a/big\n+++ b/big\n@@ -1,10000 +1,10000 @@\n"
        for i in 1...10_000 {
            if i % 50 == 25 { patch += "-line \(i)\n+edit \(i)\n" }
            else { patch += " line \(i)\n" }
        }
        let folded = try #require(FileDiff.parseFolded(patch, context: 2).first)
        #expect(folded.hunks.count == 200)
        #expect(folded.oldLen() == 10_000 && folded.newLen() == 10_000)
        #expect(folded.hunks.allSatisfy { $0.lines.count == 6 && $0.indexedSplitRows.count == 5 })
        #expect(folded.hunks.last?.newStart == 9973)
        #expect(folded.lineText(.init(side: .new, line: 9975)) == "edit 9975")
        #expect(folded.lineText(.init(side: .old, line: 9975)) == "line 9975")
    }

    @Test func wordRangesBoundUtf16UnitsAndRetainByteOffsets() {
        let prefix = String(repeating: "a", count: 999)
        let exact = DiffWords.words(old: prefix + "x", new: prefix + "y")
        #expect(exact.old == 0..<1000 && exact.new == 0..<1000)
        let emoji = String(repeating: "😀", count: 499)
        let accepted = DiffWords.words(old: emoji + "😀", new: emoji + "😎")
        #expect(accepted.old == 1996..<2000 && accepted.new == 1996..<2000)
        let rejected = DiffWords.words(old: emoji + "😀a", new: emoji + "😎b")
        #expect(rejected.old == nil && rejected.new == nil)
        let huge = String(repeating: "x", count: 2 * 1024 * 1024)
        #expect(DiffWords.words(old: huge, new: "small").old == nil)
        #expect(DiffWords.words(old: "small", new: huge).new == nil)
    }
}
