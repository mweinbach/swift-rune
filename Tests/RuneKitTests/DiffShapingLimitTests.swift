import Rune
@testable import RuneKit
import Testing

struct DiffShapingLimitTests {
    private let limit = DiffViewHelpers.maxShapedLineBytes

    @Test func capsAtAUTF8BoundaryBeforeExpansion() {
        let exact = String(repeating: "a", count: limit)
        let (unchanged, cut) = DiffViewHelpers.truncateShapedLine(exact)
        #expect(unchanged == exact && !cut)
        let over = DiffViewHelpers.truncateShapedLine(exact + String(repeating: "a", count: 250))
        #expect(over.prefix == exact && over.truncated)
        let lead = String(repeating: "a", count: limit - 1)
        for suffix in ["é", "日", "🚀", "\u{301}"] {
            let (head, truncated) = DiffViewHelpers.truncateShapedLine(lead + suffix + "tail")
            #expect(truncated)
            #expect(head == lead)
            #expect(DiffMeasure.shapedUnwrappedLine(lead + suffix + "tail") == lead + "…")
        }
    }

    @Test func capsExpandedBytesAndExcludesEllipsesFromSpansAndCopy() throws {
        let tabs = String(repeating: "\t", count: 2000)
        let dotted = String(repeating: "a.", count: 1500)
        for (input, wrapped, tabSize) in [(tabs, false, 4), (dotted, true, 4), ("\tx", false, Int.max)] {
            let shown = DiffViewHelpers.prepareCode(input, tabSize: tabSize, wrap: wrapped)
            #expect(shown.truncated)
            #expect(shown.text.hasSuffix("…"))
            #expect(shown.body.utf8.count <= limit)
            #expect(shown.sourceOffsets?.count == shown.raw.utf8.count + 1)
            #expect(shown.sourceOffsets?.last == shown.body.utf8.count)
            #expect(shown.uncopied.last == shown.body.utf8.count..<shown.text.utf8.count)
            let range = 0..<input.utf8.count
            let projected = DiffRowHighlights.project(
                [TextHighlight(range, bg: .white)], code: shown.raw, offsets: shown.sourceOffsets)
            let end = try #require(projected.first?.byteRange.upperBound)
            #expect(end <= shown.body.utf8.count)
            let spans = shown.clamp([SyntaxHighlight(range: range, paint: .color(.white))])
            #expect(spans.first?.range == 0..<shown.raw.utf8.count)
        }
        #expect(DiffMeasure.shapedUnwrappedLine(tabs).utf8.count == limit + 3)
        #expect(DiffMeasure.tabbedColumns(tabs.utf8, monoFamily: false) == limit + 1)
    }

    @Test @MainActor func measuredWidthsMatchTheDisplayedLine() {
        var font = Kit.neutral(dark: true).ty.mono
        font.size = 13
        font.lineHeight = 20
        func width(_ bytes: Int) -> Float {
            let input = String(repeating: "x", count: bytes)
            let diff = DiffState(files: [.fromTexts(path: "large.js", old: "", new: input + "\n")])
            return diff.fileCodeWidth(file: 0, font: font)
        }
        #expect(abs(width(64 * 1024) - width(limit + 1)) < 0.01)
    }

    private struct Model { var diff: DiffState }

    @Test @MainActor func rawSelectionSurvivesDisplayTruncation() throws {
        let head = String(repeating: "a", count: limit - 1) + "🚀"
        let old = head + String(repeating: "b", count: 12_000) + "END_OLD_SENTINEL"
        let new = head + String(repeating: "c", count: 12_000) + "END_NEW_SENTINEL"
        let reference = DiffLineRef(side: .new, line: 1)
        let kit = Kit.neutral(dark: true)
        for (old, new, wrap) in [(old, new, false), ("", String(repeating: "a.", count: 1500), true)] {
            var diff = DiffState(files: [.fromTexts(path: "input.js", old: old, new: new)])
            diff.setWrap(wrap)
            diff.select(.line(reference))
            let rt = Runtime(state: Model(diff: diff), viewport: Vec2(800, 400)) { s, cx in
                col().wFull().hFull().child(DiffView<Model>(kit: kit, state: \.diff).key("dv").build(state: s, cx: cx))
            }
            _ = rt.frame(at: 0)
            _ = rt.frame(at: 1 / 60)
            #expect(rt.state.diff.lineText(file: 0, at: reference) == new)
            #expect(rt.state.diff.selectedText() == new)
            let shown = rt.elements().compactMap { e -> String? in
                guard !e.exiting, let key = e.key, key.hasPrefix("dv-"), key.hasSuffix("-text"),
                      key.contains("code-") else { return nil }
                return e.text
            }
            #expect(!shown.isEmpty)
            for text in shown {
                #expect(text.hasSuffix("…"))
                #expect(text.utf8.count <= limit + 3)
                #expect(!text.contains("SENTINEL"))
            }
        }
    }
}
