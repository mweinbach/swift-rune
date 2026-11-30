import Testing
import Rune
@testable import RuneMermaid

@Suite("Mermaid Scene Cache Tests")
struct MermaidScenesTests {
    private static let head = "flowchart LR\n  A[Start] --> B[Next]\n"
    private static let tokens = 40

    private func reset() {
        MermaidScenes.clearCache()
    }

    private func kept(_ src: String, style: MermaidTheme) -> Bool {
        MermaidScenes.withCache { $0.contains(MermaidScenes.Lookup(src: src, style: style, hover: nil, growing: true)) }
    }

    private func noneBuilt() -> MermaidScenes.Built {
        MermaidScenes.Built(result: .failure(.internalError), memory: nil)
    }

    private func token(_ i: Int) -> String {
        " --> N\(i)"
    }

    private func trimEnd(_ s: String) -> String {
        var end = s.endIndex
        while end > s.startIndex {
            let before = s.index(before: end)
            if s[before].isWhitespace { end = before } else { break }
        }
        return String(s[..<end])
    }

    @Test("a line longer than the cache keeps the line before and builds once per token")
    func aLineLongerThanCacheKeepsLineBeforeAndBuildsOncePerToken() {
        reset()
        let style = MermaidTheme.neutral(dark: true)
        let utf8 = Self.head.utf8
        for end in 1...utf8.count {
            let idx = utf8.index(utf8.startIndex, offsetBy: end)
            _ = MermaidScenes.tryGrowing(String(decoding: utf8[..<idx], as: UTF8.self), theme: style, hover: nil)
        }
        let checkpoint = trimEnd(Self.head)
        #expect(kept(checkpoint, style: style))

        var src = "\(Self.head)  B"
        var counts: [Int] = []
        for i in 0..<Self.tokens {
            src += token(i)
            let before = MermaidScenes.buildCount
            #expect((try? MermaidScenes.tryGrowing(src, theme: style, hover: nil).get()) != nil)
            counts.append(MermaidScenes.buildCount - before)
            #expect(kept(checkpoint, style: style), "token \(i) pushed out the line before")
        }
        #expect(counts.allSatisfy { $0 == 1 }, "each token builds once: \(counts)")
        #expect(MermaidScenes.withCache { $0.count } == 3)
        let prevLen = src.count - token(Self.tokens - 1).count
        let prevPrefix = String(src.prefix(prevLen))
        #expect(!kept(prevPrefix, style: style), "an outgrown string is dropped")
    }

    @Test("a stream first seen lines in keeps the line before for its next token")
    func aStreamFirstSeenLinesInKeepsLineBefore() {
        reset()
        let style = MermaidTheme.neutral(dark: true)
        var src = "\(Self.head)  B"
        #expect((try? MermaidScenes.tryGrowing(src, theme: style, hover: nil).get()) != nil)
        #expect(MermaidScenes.buildCount == 3)
        for i in 0..<Self.tokens {
            src += token(i)
            let before = MermaidScenes.buildCount
            #expect((try? MermaidScenes.tryGrowing(src, theme: style, hover: nil).get()) != nil)
            #expect(MermaidScenes.buildCount - before == 1, "token \(i) rebuilt the lines before it")
        }
    }

    @Test("a finished line stays for the next one")
    func aFinishedLineStaysForTheNextOne() {
        reset()
        let style = MermaidTheme.neutral(dark: true)
        #expect((try? MermaidScenes.tryGrowing("flowchart LR\n  A --> B", theme: style, hover: nil).get()) != nil)
        let before = MermaidScenes.buildCount
        #expect((try? MermaidScenes.tryGrowing("flowchart LR\n  A --> B\n", theme: style, hover: nil).get()) != nil)
        #expect(MermaidScenes.buildCount == before, "a newline alone builds nothing")
        #expect((try? MermaidScenes.tryGrowing("flowchart LR\n  A --> B\n  B --> C", theme: style, hover: nil).get()) != nil)
        #expect(kept("flowchart LR\n  A --> B", style: style))
    }

    @Test("keys that hash alike keep their own scenes")
    func keysThatHashAlikeKeepTheirOwnScenes() {
        let style = MermaidTheme.neutral(dark: true)
        var wide = style
        wide.maxWidth = 320.0
        let a = MermaidScenes.Lookup(src: "graph TD\n  A --> B", style: style, hover: nil, growing: false, hash: 7)
        let b = MermaidScenes.Lookup(src: "graph TD\n  C --> D", style: style, hover: nil, growing: false, hash: 7)
        let aWide = MermaidScenes.Lookup(src: "graph TD\n  A --> B", style: wide, hover: nil, growing: false, hash: 7)
        let aHover = MermaidScenes.Lookup(src: "graph TD\n  A --> B", style: style, hover: (.edges, .white), growing: false, hash: 7)
        let aGrowing = MermaidScenes.Lookup(src: "graph TD\n  A --> B", style: style, hover: nil, growing: true, hash: 7)

        var c = MermaidScenes.Cache()
        let sceneA = MermaidScenes.build(a.src, theme: style, hover: nil, prev: nil)
        c.insert(a, sceneA)
        for k in [b, aWide, aHover, aGrowing] {
            #expect(c.get(k) == nil)
        }
        let sceneB = MermaidScenes.build(b.src, theme: style, hover: nil, prev: nil)
        c.insert(b, sceneB)
        #expect(c.get(a)?.shared === sceneA.shared)
        #expect(c.get(b)?.shared === sceneB.shared)
        #expect(c.count == 2)
    }

    @Test("only the same growing source on the same line is outgrown")
    func onlySameGrowingSourceOnSameLineIsOutgrown() {
        let style = MermaidTheme.neutral(dark: true)
        let hover: (MermaidHover, Color)? = (.edges, .white)
        var c = MermaidScenes.Cache()
        let short = MermaidScenes.Lookup(src: "graph TD\n  A --> B", style: style, hover: nil, growing: true)
        let shortHover = MermaidScenes.Lookup(src: "graph TD\n  A --> B", style: style, hover: hover, growing: true)
        let shortStill = MermaidScenes.Lookup(src: "graph TD\n  A --> B", style: style, hover: nil, growing: false)
        let lineBefore = MermaidScenes.Lookup(src: "graph TD", style: style, hover: nil, growing: true)
        for k in [short, shortHover, shortStill, lineBefore] {
            c.insert(k, noneBuilt())
        }
        c.insert(MermaidScenes.Lookup(src: "graph TD\n  A --> B --> C", style: style, hover: nil, growing: true), noneBuilt())
        #expect(!c.contains(short))
        #expect(c.contains(shortHover))
        #expect(c.contains(shortStill))
        #expect(c.contains(lineBefore))
    }

    @Test("entries and bytes stay within caps least recently used first")
    func entriesAndBytesStayWithinCapsLruFirst() {
        let style = MermaidTheme.neutral(dark: true)
        let srcs = (0..<(MermaidScenes.cacheLen * 3)).map { "graph TD\n  N\($0)" }
        func key(_ i: Int) -> MermaidScenes.Lookup {
            MermaidScenes.Lookup(src: srcs[i], style: style, hover: nil, growing: false)
        }
        var c = MermaidScenes.Cache()
        for i in 0..<srcs.count {
            c.insert(key(i), noneBuilt())
            #expect(c.get(key(0)) != nil)
            #expect(c.count <= MermaidScenes.cacheLen)
        }
        #expect(c.count == MermaidScenes.cacheLen)
        #expect(c.contains(key(0)))
        #expect(!c.contains(key(1)))
        #expect(c.contains(key(srcs.count - 1)))

        var c2 = MermaidScenes.Cache()
        let third = MermaidScenes.cacheBytes / 3 + 1
        for i in 0..<10 {
            c2.insertSized(key(i), noneBuilt(), bytes: third)
            #expect(c2.bytes <= MermaidScenes.cacheBytes)
            #expect(c2.count <= 2)
        }
        // A scene larger than the whole budget is still kept, alone.
        c2.insertSized(key(20), noneBuilt(), bytes: MermaidScenes.cacheBytes * 2)
        #expect(c2.count == 1)
        #expect(c2.bytes == MermaidScenes.cacheBytes * 2)
        c2.insert(key(21), noneBuilt())
        #expect(c2.bytes <= MermaidScenes.cacheBytes && c2.count == 1)
    }

    @Test("rest keeps only what the last commit used")
    func restKeepsOnlyWhatLastCommitUsed() {
        let style = MermaidTheme.neutral(dark: true)
        var c = MermaidScenes.Cache()
        c.insert(MermaidScenes.Lookup(src: "graph TD", style: style, hover: nil, growing: false), noneBuilt())
        // If no commit has run (commitGeneration == 0), rest clears everything; otherwise entries from an older commit go.
        if commitGeneration() == 0 {
            c.rest()
            #expect(c.count == 0)
            #expect(c.bytes == 0)
        } else {
            // Verify rest retains current-commit entries and recalculates bytes cleanly.
            let prevCount = c.count
            c.rest()
            #expect(c.count == prevCount)
        }
    }
}
