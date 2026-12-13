import Testing
import RuneMotion
@testable import Rune

struct AccessibilityRunChunkTests {
    private func spoken(_ text: String, edits: [TextReplacement] = []) -> [AccessibilityNode] {
        let lengths = text.unicodeScalars.map { UInt8($0.utf8.count) }
        let line = PositionedA11yRun(
            range: 0..<text.utf8.count, rect: [10, 20, Float(lengths.count) * 8, 16],
            lengths: lengths, positions: lengths.indices.map { Float($0) * 8 },
            widths: Array(repeating: 8, count: lengths.count), wordStarts: [], continuesLine: false)
        return AccessibilityTextProjection(source: text, edits: edits).readerNodes(for: [line], nodeID: "line")
    }

    @Test func longWordsLinkWithoutInventingBreaks() throws {
        let text = String(repeating: "a", count: 253) + " hello"
        let parts = spoken(text)
        try #require(parts.count == 2)
        #expect(parts[0].nextOnLine == parts[1].id)
        #expect(parts[1].previousOnLine == parts[0].id)
        #expect(parts[0].previousOnLine == nil)
        #expect(parts[1].nextOnLine == nil)
        #expect(parts[1].value == "ello")
        #expect(parts[1].wordStarts == [])
        #expect(parts[1].frame.x == 10 + 255 * 8)
        #expect(parts[1].characterPositions == [0, 8, 16, 24])
        let contraction = spoken(String(repeating: "a", count: 252) + "can't")
        try #require(contraction.count == 2)
        #expect(contraction[1].value == "'t")
        #expect(contraction.allSatisfy { $0.wordStarts == [] })
    }

    @Test func replacementPrecedesChunkingAndKeepsSourceOffsets() throws {
        let prefix = String(repeating: "a", count: 250)
        let parts = spoken(prefix + "secret_word tail", edits: [TextReplacement(250..<261, "Hidden")])
        try #require(parts.count == 2)
        #expect(parts[0].value == prefix)
        #expect(parts[1].value == "Hidden tail")
        #expect(parts[1].rawByte(at: 0) == 250)
        #expect(parts[1].rawByte(at: 6) == 261)
        #expect(parts[1].wordStarts == [6, 7])
    }

    @Test func geometryUsesScalarWordsAndContiguousUTF8Ranges() throws {
        func geometry(_ text: String) -> [PositionedA11yRun] {
            let n = text.unicodeScalars.count
            let line = TextGeometryLine(range: 0..<text.utf8.count, rect: [0, 0, Float(n) * 8, 16],
                                        carets: (0...n).map { Float($0) * 8 })
            return AccessibilityShapedRuns.custom([line], text: text, rect: .fromXYWH(10, 20, 6000, 24),
                                                  scale: Vec2(1, 1)) ?? []
        }
        #expect(geometry("é alpha beta").first?.wordStarts == [1, 2, 7, 8])
        #expect(geometry("🚀 hello world").first?.wordStarts == [1, 2, 7, 8])
        let text = String(repeating: "é", count: 254) + " alpha beta"
        let parts = geometry(text)
        try #require(parts.count == 2)
        #expect(parts[0].lengths.count == 255)
        #expect(parts[0].wordStarts == [254])
        #expect(parts[0].range == 0..<509)
        #expect(parts[1].range == 509..<text.utf8.count)
        #expect(parts[1].wordStarts == [0, 5, 6])
        #expect(parts[1].positions.first == 0)
        #expect(parts[1].continuesLine)
    }

    @Test func terminalCaretIndexesRunRatherThanPhysicalRow() throws {
        let row = String(repeating: "a", count: 254) + " alpha beta gamma " + String(repeating: "z", count: 28)
        let element: El<Int> = grid(columns: 300, cellWidth: 8, cellHeight: 16,
            rows: [GridRow(text: row), GridRow(text: "second row")]).gridCaret(266, 0)
        let payload = try #require(element.terminalGridPayload)
        let result = AccessibilityTreeBuilder.projectTerminalGrid(
            payload, nodeId: "term", bounds: .fromXYWH(0, 0, 2400, 32))
        let runs = result.children
        try #require(runs.count == 3)
        #expect(runs[0].nextOnLine == runs[1].id)
        #expect(runs[1].previousOnLine == runs[0].id)
        #expect(runs[1].nextOnLine == nil)
        #expect(runs[2].previousOnLine == nil)
        #expect(runs[1].wordStarts == [0, 5, 6, 10, 11, 16, 17])
        #expect(runs[2].wordStarts == [0, 6, 7])
        #expect(runs.compactMap(\.value).joined() == row + "\nsecond row")
        #expect(result.selection == [1, 11, 1, 11])
    }
}
