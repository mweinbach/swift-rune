import Foundation
import Testing
@testable import Rune

/// `positionedText` accessibility text runs (upstream 4713dca96, `a11y/text/positioned_tests.rs`):
/// run geometry, `characterLengths`/`Positions`/`Widths`, word starts, the bounded word-start
/// cache, `> 255`-character line chunking, view-box scaling, and empty/oversized/secure safety.
@Suite(.serialized)
struct Sync3355RuntimeA11yPositionedTests {

    private static func buildLinesPage(_ lines: [(String, Float, Float, Float, Float)], trailingNewlineLast: Bool) -> PositionedText {
        var s = ""
        var rects: [[Float]] = []
        for (idx, (line, x0, y, cw, ch)) in lines.enumerated() {
            var cx = x0
            for c in line.unicodeScalars {
                s.unicodeScalars.append(c)
                rects.append([cx, y, cw, ch])
                cx += cw
            }
            if idx + 1 < lines.count || trailingNewlineLast {
                s.append("\n")
                rects.append([0, 0, 0, 0])
            }
        }
        return PositionedText.new(s, rects: rects).viewBox(600, 400)
    }

    private static func find(_ node: AccessibilityNode, id: String) -> AccessibilityNode? {
        if node.id == id { return node }
        for child in node.children {
            if let hit = find(child, id: id) { return hit }
        }
        return nil
    }

    private static func allNodes(_ node: AccessibilityNode) -> [AccessibilityNode] {
        [node] + node.children.flatMap(allNodes)
    }

    private static func runs(_ node: AccessibilityNode) -> [AccessibilityNode] {
        node.children.filter { $0.roleNameOverride == "text-run" }
    }

    private static func snapshot(_ page: PositionedText, key: String) -> AccessibilityNode {
        let rt = Runtime<PositionedText>(state: page, viewport: Vec2(600, 400), pixelScale: 1.0) { p, _ in
            col().size(600, 400).child(positionedText(p).key(key).size(600, 400))
        }
        _ = rt.frame(at: 0)
        return rt.accessibilitySnapshot()
    }

    @Test func positionedTextEmitsTextRunsWithExactGeometryAndWordStarts() throws {
        let page = Self.buildLinesPage([
            ("Alpha beta", 10, 20, 8, 14),
            ("caf\u{00e9} \u{1f980}", 10, 40, 9, 14),
            ("", 10, 60, 8, 14),
            ("See docs", 10, 80, 8, 14),
        ], trailingNewlineLast: false)
        let tree = Self.snapshot(page, key: "pdf")
        let pdf = try #require(Self.find(tree, id: "pdf"), "pdf node")
        #expect(pdf.role == .text)
        #expect(pdf.value == page.text)

        let runs = Self.runs(pdf)
        try #require(runs.count == 4, "4 lines including blank line")

        // Line 0: "Alpha beta\n" at x=10, y=20, w=80, h=14.
        #expect(runs[0].value == "Alpha beta\n")
        #expect(runs[0].characterLengths == [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1])
        #expect(runs[0].characterPositions == [0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 80])
        #expect(runs[0].characterWidths == [8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0])
        #expect(runs[0].wordStarts?.contains(6) == true, "word start at 'beta': \(String(describing: runs[0].wordStarts))")
        #expect(runs[0].wordStarts?.contains(10) == false, "trailing newline is not a word start")
        let b0 = runs[0].frame
        #expect([b0.left, b0.top, b0.right, b0.bottom] == [10, 20, 90, 34])

        // Line 1: multi-byte UTF-8 "café 🦀\n" (c=1, a=1, f=1, é=2, ' '=1, 🦀=4, \n=1).
        #expect(runs[1].value == "caf\u{00e9} \u{1f980}\n")
        #expect(runs[1].characterLengths == [1, 1, 1, 2, 1, 4, 1])
        #expect(runs[1].characterLengths?.reduce(0) { $0 + Int($1) } == runs[1].value?.utf8.count)
        #expect(runs[1].wordStarts?.first == 0, "non-first line starts a word")

        // Line 2: blank line "\n".
        #expect(runs[2].value == "\n")
        #expect(runs[2].characterLengths == [1])
        #expect(runs[2].wordStarts?.isEmpty == true)

        // Line 3: "See docs" (no trailing newline).
        #expect(runs[3].value == "See docs")
        #expect(runs[3].characterLengths == [1, 1, 1, 1, 1, 1, 1, 1])
        #expect(runs[3].wordStarts?.contains(0) == true)
        #expect(runs[3].wordStarts?.contains(4) == true)
    }

    @Test func longLineOver255CharsSplitsIntoTextRunsWithExactWordStarts() throws {
        // 253 'a's + " " (idx 253) + "hello" (starts at idx 254, spans the 255-char chunk split).
        let lineMid = String(repeating: "a", count: 253) + " hello"
        // 254 'b's + " " (idx 254) + "world" (starts at idx 255, an exact word boundary).
        let lineWord = String(repeating: "b", count: 254) + " world"
        let page = Self.buildLinesPage([(lineMid, 0, 0, 4, 12), (lineWord, 0, 20, 4, 12)], trailingNewlineLast: false)
        let tree = Self.snapshot(page, key: "long")
        let long = try #require(Self.find(tree, id: "long"))
        let runs = Self.runs(long)
        try #require(runs.count == 4, "two >255-char lines split into 2 chunks each")
        for r in runs {
            #expect((r.characterLengths?.count ?? 0) <= 255)
            #expect(r.characterLengths?.reduce(0) { $0 + Int($1) } == r.value?.utf8.count)
        }
        // Chunk 1 ("ello\n") continues line 0 mid-word: no word start at 0.
        #expect(runs[1].wordStarts?.contains(0) == false, "mid-word chunk split must not add word start at 0: \(String(describing: runs[1].wordStarts))")
        // Chunk 3 ("world") continues line 1 right on a word boundary.
        #expect(runs[3].wordStarts?.first == 0, "word-boundary chunk split adds word start at 0: \(String(describing: runs[3].wordStarts))")

        // The continuation flags mirror AccessKit's previous/next-on-line links.
        let lines = try #require(A11yPositionedText.positionedLines(page, PositionedTransform(ox: 0, oy: 0, sx: 1, sy: 1)))
        #expect(lines.map(\.continuesLine) == [false, true, false, true])

        // Concatenated run values equal the original text byte-for-byte.
        #expect(runs.compactMap(\.value).joined() == page.text)
    }

    @Test func viewBoxScaleAndBoxOffsetUpdateTextRunBoundsAndReuseWordStartCache() throws {
        let page = Self.buildLinesPage([("Zoom me", 10, 20, 8, 14)], trailingNewlineLast: false)
        let cache = PositionedWordStartCache()
        let at1 = PositionedTransform.fromWindowBox(page, inset: [0, 0, 0, 0], rect: [0, 0, 600, 400], z: 1)
        let at2 = PositionedTransform.fromWindowBox(page, inset: [4, 6, 4, 6], rect: [100, 50, 1308, 862], z: 1)
        #expect(at1 == PositionedTransform(ox: 0, oy: 0, sx: 1, sy: 1))
        #expect(at2.ox == 104 && at2.oy == 56 && at2.sx == 2 && at2.sy == 2)
        let r1 = try #require(A11yPositionedText.positionedLines(page, at1, cache: cache))
        let r2 = try #require(A11yPositionedText.positionedLines(page, at2, cache: cache))
        #expect(r1[0].rect == [10, 20, 56, 14])
        #expect(r2[0].rect == [124, 96, 112, 28])
        #expect(r2[0].positions == r1[0].positions.map { $0 * 2 })
        #expect(r2[0].widths == r1[0].widths.map { $0 * 2 })
        #expect(r2[0].wordStarts == r1[0].wordStarts)
        #expect(cache.buildCount == 1, "rescaling re-uses the page's word starts")

        // Without a view box the page draws at the box scale `z`.
        let plain = PositionedText.new("ab", rects: [[0, 0, 5, 10], [5, 0, 5, 10]])
        let zoomed = PositionedTransform.fromWindowBox(plain, inset: [2, 2, 2, 2], rect: [10, 10, 110, 60], z: 3)
        #expect(zoomed == PositionedTransform(ox: 16, oy: 16, sx: 3, sy: 3))
        #expect(zoomed.toSource(31, 46) == [5, 10])
    }

    @Test func wordStartCacheBoundsEntriesAndBytesAndSkipsOversized() {
        func make(_ nWords: Int) -> PositionedText {
            let line = (0..<nWords).map { "w\($0) " }.joined()
            return PositionedText.new(line, rects: Array(repeating: [0, 0, 6, 12], count: line.unicodeScalars.count))
        }
        let cache = PositionedWordStartCache(maxEntries: 2, maxBytes: 1024)
        let a = make(5), b = make(5), c = make(5)
        _ = cache.getOrBuild(a.id, text: a.text, chunks: a.a11yLines())
        _ = cache.getOrBuild(a.id, text: a.text, chunks: a.a11yLines())
        #expect(cache.buildCount == 1, "second lookup hits cache")
        _ = cache.getOrBuild(b.id, text: b.text, chunks: b.a11yLines())
        #expect(cache.count == 2)
        // Third entry evicts the oldest (a).
        _ = cache.getOrBuild(c.id, text: c.text, chunks: c.a11yLines())
        #expect(cache.count == 2)
        #expect(cache.get(a.id) == nil, "oldest evicted by entry cap")
        #expect(cache.get(b.id) != nil)
        #expect(cache.get(c.id) != nil)

        // Byte cap: an entry larger than maxBytes is computed but never retained.
        let tight = PositionedWordStartCache(maxEntries: 16, maxBytes: 40)
        let big = make(60)
        let built = tight.getOrBuild(big.id, text: big.text, chunks: big.a11yLines())
        #expect(built.chunkCount == big.a11yLines().count)
        #expect(tight.count == 0, "oversized entry not retained")
        #expect(tight.bytes == 0)
        #expect(PositionedWordStartCache.maxEntries == 64)
        #expect(PositionedWordStartCache.maxBytes == 512 * 1024)
    }

    @Test func emptyOversizedUnselectableAndSecurePositionedTextSafety() throws {
        struct Safety {
            var empty: PositionedText
            var plain: PositionedText
            var secret: PositionedText
            var huge: PositionedText
        }
        let state = Safety(
            empty: PositionedText.new("", rects: []),
            plain: Self.buildLinesPage([("Unselectable", 0, 0, 8, 12)], trailingNewlineLast: false),
            secret: Self.buildLinesPage([("TOP-SECRET-TOKEN", 0, 0, 8, 12)], trailingNewlineLast: false),
            huge: PositionedText.new(String(repeating: "x", count: 70 * 1024), rects: Array(repeating: [0, 0, 5, 10], count: 70 * 1024))
        )
        let rt = Runtime<Safety>(state: state, viewport: Vec2(600, 400), pixelScale: 1.0) { s, _ in
            col()
                .size(600, 400)
                .child(positionedText(s.empty).key("empty").size(200, 40))
                .child(positionedText(s.plain).key("plain").size(200, 40).selectable(false))
                .child(positionedText(s.secret).key("secret").size(200, 40).secure())
                .child(positionedText(s.huge).key("huge").size(200, 40))
        }
        _ = rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        let json = AccessibilityDump.jsonString(from: tree)
        #expect(!json.contains("TOP-SECRET-TOKEN"), "secure positionedText must never leak")
        let textRuns = Self.allNodes(tree).filter { $0.roleNameOverride == "text-run" }.count
        #expect(textRuns == 0, "empty, unselectable, secure, and >64KB positionedText emit zero text runs")
        let plainNode = try #require(Self.find(tree, id: "plain"))
        #expect(plainNode.value == "Unselectable", "unselectable positionedText still exposes its value")
    }
}
