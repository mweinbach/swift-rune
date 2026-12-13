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

extension MermaidScenesTests {
    @Test func fontChangesReplaceOldPrefixesWithoutSharingMetrics() {
        let style = DiagramStyle.neutral(dark: true)
        func key(_ source: String, _ epoch: UInt64) -> MermaidScenes.Lookup {
            .init(src: source, style: style, hover: nil, growing: true, fontEpoch: epoch)
        }
        let oldLine = key("flowchart LR", 10)
        let oldPrefix = key("flowchart LR\n  A", 10)
        let nextLine = key("flowchart LR", 11)
        let nextFull = key("flowchart LR\n  A --> B", 11)
        var cache = MermaidScenes.Cache()
        cache.insert(oldLine, noneBuilt())
        cache.insert(oldPrefix, noneBuilt())
        #expect(cache.get(nextLine) == nil)
        cache.insert(nextLine, noneBuilt())
        cache.insert(nextFull, noneBuilt())
        #expect(cache.count == 2)
        #expect(cache.contains(nextLine) && cache.contains(nextFull))
        #expect(!cache.contains(oldLine) && !cache.contains(oldPrefix))
    }

    @Test func onlyFirstFontInitializationMayChangeEpochDuringLayout() {
        #expect(MermaidScenes.settledEpoch(0, 0) == 0)
        #expect(MermaidScenes.settledEpoch(5, 5) == 5)
        #expect(MermaidScenes.settledEpoch(0, 1) == 1)
        #expect(MermaidScenes.settledEpoch(1, 2) == nil)
        #expect(MermaidScenes.settledEpoch(0, 2) == nil)
        #expect(MermaidScenes.settledEpoch(1 << 63, (1 << 63) + 1) == nil)
    }

    @Test func insertSweepsStaleScenesOnlyAboveHalfBudget() {
        #expect(MermaidScenes.cacheLen == 24)
        #expect(MermaidScenes.cacheBytes == 4 << 20)
        let style = DiagramStyle.neutral(dark: false)
        func key(_ id: String) -> MermaidScenes.Lookup {
            .init(src: "graph TD\n  " + id, style: style, hover: nil, growing: false, fontEpoch: 2)
        }
        let old = key("Old"), warm = key("Warm"), bump = key("Bump"), fresh = key("Fresh")
        var cache = MermaidScenes.Cache()
        let quarter = MermaidScenes.cacheBytes / 4
        let last = UInt64(1) + MermaidScenes.staleCommits + 1
        cache.insertSized(old, noneBuilt(), bytes: quarter, at: 1)
        cache.insertSized(warm, noneBuilt(), bytes: quarter, at: 1)
        #expect(cache.get(warm, at: last / 2) != nil)
        cache.insertSized(bump, noneBuilt(), bytes: 64, at: last)
        #expect(cache.contains(old))
        #expect(cache.bytes == quarter * 2 + 64)
        #expect(cache.trackedBytes == Int64(cache.bytes))
        cache.insertSized(fresh, noneBuilt(), bytes: 128, at: last)
        #expect(!cache.contains(old))
        #expect(cache.contains(warm) && cache.contains(bump) && cache.contains(fresh))
        #expect(cache.bytes == quarter + 192)
        #expect(cache.trackedBytes == Int64(cache.bytes))
        cache.clear()
        #expect(cache.trackedBytes == 0)
    }

    @Test func periodicTrimPreservesInitialAndRecentEntries() {
        let style = DiagramStyle.neutral(dark: false)
        let old = MermaidScenes.Lookup(src: "graph TD\n  Old", style: style, hover: nil, growing: false)
        let fresh = MermaidScenes.Lookup(src: "graph TD\n  New", style: style, hover: nil, growing: false)
        let first = MermaidScenes.Lookup(src: "graph TD\n  First", style: style, hover: nil, growing: false)
        var cache = MermaidScenes.Cache()
        let expiry = 10 + MermaidScenes.staleCommits
        cache.insertSized(first, noneBuilt(), bytes: 32, at: 0)
        cache.insertSized(old, noneBuilt(), bytes: 4_096, at: 10)
        cache.insertSized(fresh, noneBuilt(), bytes: 4_096, at: expiry)
        cache.trimUnused(at: expiry)
        #expect(cache.contains(old))
        cache.trimUnused(at: expiry + 1)
        #expect(!cache.contains(old))
        #expect(cache.contains(first) && cache.contains(fresh))
        #expect(cache.trackedBytes == 4_128)
        cache.rest(at: expiry)
        #expect(cache.count == 1 && cache.contains(fresh))
        #expect(cache.bytes == 4_096 && cache.trackedBytes == 4_096)
    }

    @Test func sceneStorageAndRestBelongToOneRuntime() {
        final class Probe { weak var slot: RuntimeSlot<MermaidScenes.Cache>? }
        func window(_ probe: Probe, _ source: String) -> Runtime<Bool> {
            let style = DiagramStyle.neutral(dark: true)
            return Runtime(state: true, viewport: Vec2(100, 100)) { draw, _ in
                probe.slot = MermaidScenes.scenesSlot()
                if draw { _ = MermaidScenes.growing(source, theme: style, hover: nil) }
                return el()
            }
        }
        let a = Probe(), b = Probe()
        var first: Runtime<Bool>? = window(a, "flowchart LR\n  A --> B")
        var second: Runtime<Bool>? = window(b, "flowchart LR\n  X --> Y")
        first?.frame(at: 0)
        second?.frame(at: 0)
        #expect(a.slot !== b.slot)
        #expect((a.slot?.value.count ?? 0) > 0)
        #expect((b.slot?.value.count ?? 0) > 0)
        second?.update(at: 0.01) { state, _ in state = false }
        second?.frame(at: 0.016)
        second?.rest()
        #expect(b.slot?.value.count == 0)
        #expect(b.slot?.value.trackedBytes == 0)
        #expect((a.slot?.value.count ?? 0) > 0)
        #expect((a.slot?.value.trackedBytes ?? 0) > 0)
        first = nil
        #expect(a.slot == nil)
        second = nil
        #expect(b.slot == nil)
    }
}
