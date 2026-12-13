#if !RuneKitCoreOnly || RuneKitCodeEditor
import Testing
import Rune
import RuneKit

@Suite("Indexed fold byte projections")
struct FoldByteMapTests {
    private func verify(_ source: String, _ folds: [FoldRange], base: Int = 0) {
        let offsets = sourceLineStarts(source).map { $0 + base }
        let map = FoldMap(offsets.count, folds)
        let indexed = map.byteMap(source, lineStarts: offsets)
        let hidden = map.concealedByteRanges(source, lineStarts: offsets)
        let displayed = map.displayText(source, lineStarts: offsets)
        #expect(indexed.sourceLen == source.utf8.count)
        #expect(indexed.displayText(source) == displayed)
        #expect(indexed.displayLen == displayed.utf8.count)
        #expect(indexed.hiddenByteCount + indexed.displayLen == indexed.sourceLen)
        #expect(indexed.isEmpty == hidden.isEmpty)
        for byte in 0...(source.utf8.count + 3) {
            let expected = mapSourceToDisplayByte(hidden, min(byte, source.utf8.count))
            #expect(indexed.sourceToDisplayByte(byte) == expected)
        }
        for byte in 0...(displayed.utf8.count + 3) {
            let expected = mapDisplayToSourceByte(hidden, byte, source.utf8.count)
            #expect(indexed.displayToSourceByte(byte) == expected)
        }
        let snapshot = CodeLayoutSnapshot.build(
            source, folds: folds, options: .init(style: Kit.neutral(dark: true).ty.mono)
        )
        for byte in 0...(source.utf8.count + 3) {
            #expect(snapshot.sourceByteToDisplay(byte) == indexed.sourceToDisplayByte(byte))
            #expect(snapshot.displayByteToSource(byte) == indexed.displayToSourceByte(byte))
        }
    }

    @Test func emptyExpandedNestedAndAdjacentFolds() {
        verify("", [])
        verify("hello", [.expanded(0, 0)])
        let document = "0\n1\n2\n3\n4\n5\n6\n7\n8\n9"
        verify(document, [.collapsed(1, 5), .collapsed(3, 8)])
        verify(document, [.expanded(0, 8), .collapsed(1, 6), .collapsed(3, 5)])
        verify(document, [.collapsed(0, 2), .collapsed(3, 5), .collapsed(6, 9)])
        verify("\nline1\nline2\nline3", [.collapsed(0, 2)])
        verify("aa\r\nbb\r\ncc\ndd\r\nee", [.collapsed(0, 1), .collapsed(2, 4)])
        verify("你好\n世界🚀\n中\n完成\n🦀", [.collapsed(0, 3)])
        verify("a\nb\nc\nd\n", [.collapsed(1, 3)], base: 1_000)
        let empty = FoldByteMap.empty(10)
        #expect(empty.sourceToDisplayByte(.max) == 10)
        #expect(empty.displayToSourceByte(.max) == 10)
        #expect(empty.displayToSourceByte(-1) == 0)
    }

    @Test func concealedIntervalsAreSortedMergedAndRoundedAtUTF8ScalarBoundaries() {
        let source = "0123456789abcdefghij"
        let ranges = [12..<18, 2..<6, 4..<10, 10..<12, 5..<5, 25..<30, 19..<99]
        let map = FoldByteMap.fromConcealed(source, ranges)
        #expect(map.concealedRanges == [2..<18, 19..<20])
        #expect(map.spanCount == 2)
        #expect(map.hiddenByteCount == 17)
        #expect(map.displayText(source) == "01i")
        #expect(map.displayToSourceByte(2) == 2)
        #expect(map.displayToSourceByte(3) == 19)
        #expect(map.displayToSourceByte(.max) == source.utf8.count)
        #expect(FoldByteMap.fromConcealed("éx", [0..<1]).isEmpty)
        #expect(FoldByteMap.fromConcealed("éx", [1..<2]).displayText("éx") == "x")
        #expect(FoldByteMap.fromConcealed("éx", [1..<3]).displayText("éx").isEmpty)
        let multi = FoldByteMap.fromConcealed("🦀aé", [2..<5, 6..<7])
        #expect(multi.concealedRanges == [0..<7])
        #expect(multi.displayText("🦀aé").isEmpty)
        #expect(multi.displayText("🌲").isEmpty)
    }

    @Test func indexedLookupsAgreeWithLinearWalksForThousandsOfLines() {
        let count = 8_192
        let source = (0..<count).map { "line \($0) é 🚀" }.joined(separator: "\n")
        let starts = sourceLineStarts(source)
        let folds = stride(from: 0, to: count - 3, by: 4).map { FoldRange.collapsed($0, $0 + 2) }
        let indexed = FoldMap(count, folds).byteMap(source, lineStarts: starts)
        #expect(indexed.spanCount == folds.count)
        for offset in stride(from: 0, to: source.utf8.count, by: 641) {
            #expect(indexed.sourceToDisplayByte(offset) == mapSourceToDisplayByte(indexed.concealedRanges, offset))
            #expect(indexed.displayToSourceByte(offset) == mapDisplayToSourceByte(
                indexed.concealedRanges, offset, indexed.sourceLen
            ))
        }
    }

    @Test func linearProjectionSaturatesForeignSignedOffsets() {
        #expect(mapSourceToDisplayByte([Int.min..<3], 5) == 2)
        #expect(mapSourceToDisplayByte([Int.min..<Int.max], Int.max) == 0)
        #expect(mapDisplayToSourceByte([Int.min..<Int.max], 5, 12) == 12)
        #expect(mapDisplayToSourceByte([Int.min..<(-3)], 5, 12) == 5)
    }
}
#endif
