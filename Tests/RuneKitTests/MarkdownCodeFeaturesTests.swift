import Testing
@testable import Rune
@testable import RuneKit
#if canImport(CRuneDesktopText)
import CRuneDesktopText
#endif

@MainActor
@Suite("Markdown code and prose OpenType features")
struct MarkdownCodeFeaturesTests {
    private let document = """
    # Head 3 `head_a0`

    Para 3 `para_a0` tail

    - List 3 `list_a0`

    > Quote 3 `quote_a0`

    | Col 3 `th_a0` |
    |---|
    | Cell 3 `td_a0` |

    ```
    fence_a0
    ```
    """
    private let prose = TextStyle(size: 14, weight: 400, lineHeight: 22).features("'ss01' 1")
    private let code = TextStyle(size: 13, weight: 400, lineHeight: 20).mono()

    private func markdownStyle(_ font: TextStyle) -> MarkdownStyle {
        MarkdownStyle.neutral(dark: true).bodyFont(prose).tableFont(prose)
            .headingFont(1, prose).codeBlockFont(font)
    }

    @Test func snapshotShowsSeparateProseAndMonoFeaturesAcrossAllBlocks() throws {
        let source = document
        let plain = markdownStyle(code)
        let explicit = markdownStyle(code.features("'zero' 1"))
        #expect(plain != explicit)
        let rt = Runtime(state: plain, viewport: Vec2(640, 900), pixelScale: 1) { style, _ in
            col().w(640).child(Markdown(source).render(style).key("doc"))
        }
        for (time, value) in [plain, explicit].enumerated() {
            rt.update(at: Double(time)) { style, _ in style = value }
            let runs = rt.frameSnapshot(at: Double(time)).snapshot.commands.compactMap {
                if case .text(let run) = $0 { return run }
                return nil
            }
            func style(_ token: String) throws -> TextStyle {
                let run = try #require(runs.first {
                    String(decoding: Array($0.display.utf8)[$0.bytes], as: UTF8.self).contains(token)
                }, "missing \(token)")
                return run.style
            }
            for token in ["head", "para", "list", "quote", "th", "td", "fence"] {
                let mono = try style(token + "_a0")
                #expect(mono.family.isMonospace)
                #expect(SpanStyle.parseCSSFeatures(mono.features) == (time == 0 ? [] : [FontFeature("zero")]), "\(token) got \(mono.features)")
            }
            for token in ["Head", "Para", "List", "Quote", "Col", "Cell"] {
                let regular = try style(token + " 3")
                #expect(!regular.family.isMonospace)
                #expect(regular.features.contains("ss01"))
                #expect(!regular.features.contains("zero"))
            }
        }
    }

    #if canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
    @Test func mixedLinesMatchGlyphIDsShapedInEachOwnFace() throws {
        struct Sample { let id: UInt32; let owner: Int32 }
        func glyph(_ text: String, byte: Int = 0, style: TextStyle, spans: [TextSpan] = []) throws -> UInt32 {
            var ends: [(Int, TextSpan)] = []
            var end = 0
            for span in spans {
                end += span.text.utf8.count
                ends.append((end, span))
            }
            let typography = RunTypography(text: text, spans: spans, style: style)
            let line = try #require(DesktopTextLine(text: text, start: 0, style: style,
                families: ("Inter", "IBM Plex Mono"), language: nil, scale: 1, typography: typography,
                span: { byte in ends.first { $0.0 > byte }?.1 }))
            let source = try #require(line.cells[byte]?.qualityGlyphSource)
            var samples: [Sample] = []
            let ok = withUnsafeMutablePointer(to: &samples) { ptr in
                rune_desktop_line_quality_glyphs(source.handle, ptr) { context, id, owner, _, _, _ in
                    context!.assumingMemoryBound(to: [Sample].self).pointee.append(Sample(id: id, owner: owner))
                }
            }
            #expect(ok != 0)
            return try #require(samples.first { source.bytes.contains($0.owner) }?.id)
        }
        let slashed = code.features("'zero' 1")
        let plainA = try glyph("a", style: code)
        let plainZero = try glyph("0", style: code)
        let styledZero = try glyph("0", style: slashed)
        let styledThree = try glyph("3", style: prose)
        let tabularThree = try glyph("3", style: prose.tabularNums(true))
        #expect(plainZero != styledZero)
        #expect(try glyph("a", style: code.features("'ss01' 1")) != plainA)
        #expect(try glyph("3", style: prose.features("")) != styledThree)
        for codeFont in [code, slashed] {
            let node: El<Int> = Markdown(document).render(markdownStyle(codeFont))
            var tested: [String] = []
            func inspect(_ node: El<Int>) throws {
                for child in node.children { try inspect(child) }
                guard let spans = node.richSpans else { return }
                let text = spans.map(\.text).joined()
                guard let a = text.range(of: "_a0"), let three = text.range(of: " 3 ") else { return }
                tested.append(text)
                func at(_ index: String.Index) throws -> UInt32 {
                    try glyph(text, byte: text.utf8.distance(from: text.startIndex, to: index),
                              style: node.textStyle, spans: spans)
                }
                #expect(try at(text.index(after: a.lowerBound)) == plainA)
                #expect(try at(text.index(before: a.upperBound)) == (codeFont == code ? plainZero : styledZero))
                let found = try at(text.index(after: three.lowerBound))
                let table = text.hasPrefix("Col") || text.hasPrefix("Cell")
                #expect(found == (table ? tabularThree : styledThree), "\(text) \(node.textStyle.features)")
            }
            try inspect(node)
            #expect(tested.count == 6)
        }
    }
    #endif
}
