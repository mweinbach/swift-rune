import Testing
import Rune
import RunePerf
import RuneHighlights
@testable import RuneKit

@Suite("Incremental editor syntax sessions")
struct SyntaxSessionTests {
    @Test func beyondOneShotLimitAndMergedLineRuns() throws {
        let source = "/*\n" + String(repeating: "let value = 42;\n", count: 9_000)
            + "*/\nfn after() -> usize { 1 }\n"
        let session = SyntaxSession.forPath("src/large.rs", source: source)
        #expect(session.langName == "rust")
        let tail = session.lineCount - 2
        #expect(session.lineStatus(tail) == .pending)
        let range = tail..<session.lineCount
        for _ in 0..<100 where !session.isViewportReady(range) {
            _ = session.step(range, budget: .lines(512))
        }
        #expect(session.isViewportReady(range))
        let offset = try #require(session.lineByteOffset(tail))
        #expect(offset > Syntax.maxSourceBytes)
        let line = try #require(session.lineHighlights(tail))
        #expect(line.status == .ready && line.revision == 0)
        #expect(line.highlights.first?.paint == .kind(.keyword))
        #expect(line.highlights.first?.range.lowerBound == 0)
        for (a, b) in zip(line.highlights, line.highlights.dropFirst()) {
            #expect(a.range.upperBound != b.range.lowerBound || a.paint != b.paint)
        }
        let theme = SyntaxTheme.neutral(dark: false)
        let styled = try #require(session.lineCertifiedSpans(tail, theme: theme, baseOffset: offset))
        #expect(styled.spans == theme.certifiedSpans(line.highlights, offset: offset))
        #expect(styled.spans.isPaintOnlyAndDisjoint)
        #expect(session.lineSpans(tail, theme: theme, baseOffset: offset)?.spans == styled.spans.asSlice)
        #expect(session.viewportHighlights((tail - 1)..<(tail + 12)).count == 3)
    }

    @Test func unknownLanguageLineBudgetAndEviction() throws {
        for tag in [nil, "", "text", "plain", "log", "csv"] as [String?] {
            let plain = SyntaxSession(tag, "hello\nworld")
            #expect(plain.langName == "plain")
            #expect(!plain.isPending)
            #expect(plain.lineStatus(0) == .plain)
            #expect(plain.lineHighlights(0)?.highlights == [])
        }
        let unknown = SyntaxSession("not-a-real-language", "let x = 1\nworld")
        #expect(unknown.langName == "auto")
        unknown.flush()
        #expect(unknown.lineStatus(0) == .ready)
        #expect(unknown.lineHighlights(0)?.highlights.isEmpty == false)
        let source = "let x = " + String(repeating: "1 + ", count: 200) + "0; /* open\nstill */ let y = 1;\n"
        let session = SyntaxSession("rust", source, config: .init(maxLineBytes: 128))
        session.flush()
        #expect(session.lineStatus(0) == .plain)
        let line = try #require(session.lineHighlights(1))
        #expect(line.status == .ready)
        #expect(line.highlights.first == .init(range: 0..<9, paint: .kind(.comment)))
        #expect(line.highlights.dropFirst().first == .init(range: 9..<13, paint: .kind(.keyword)))
        #expect(session.memoryBytes > 0)
        #expect(session.leasedBytes == session.memoryBytes)
        session.evict()
        #expect(session.isEvicted)
        #expect(session.memoryBytes == 0)
        #expect(session.leasedBytes == 0)
    }

    @Test func editsKeepPriorTokensUntilSteppedAndSnapshotsStayStable() throws {
        let s = SyntaxSession("rust", "let a = 1;\nlet b = 2;\n")
        #expect(s.lineHighlights(1)?.highlights == [])
        s.flush()
        let ready = try #require(s.lineHighlights(1))
        #expect(!ready.highlights.isEmpty)
        let snapshot = s.inner
        _ = try s.applyByteEdit(0..<0, "/* ")
        let pending = try #require(s.lineHighlights(1))
        #expect(pending.status == .pending)
        #expect(pending.highlights == ready.highlights)
        s.flush()
        #expect(s.lineHighlights(1)?.highlights.first?.paint == .kind(.comment))
        #expect(snapshot.text == "let a = 1;\nlet b = 2;\n")
        #expect(snapshot.revision != s.revision)
        _ = try s.applyEdits([.fromUTF16(.init(0, 0), .init(0, 3), "")])
        s.flushThrough(2)
        #expect(s.lineHighlights(1)?.highlights == ready.highlights)
    }

    @Test func poolPromotesOnUseAndReportsReplacementsAndPressureEvictions() throws {
        var pool = SyntaxSessionPool<String>(maxSessions: 3)
        var evicted: [SyntaxSessionPool<String>.Element] = []
        for key in ["a", "b", "c"] {
            let session = SyntaxSession("rust", "fn \(key)() {}\n")
            #expect(pool.putSession(key, session, evicted: &evicted) == 0)
        }
        pool.peek("a")?.flush()
        #expect(pool.map(\.key) == ["a", "b", "c"])
        #expect(pool.oldestKey == "a")
        #expect(pool.contains("a") && !pool.contains("d"))
        let transfer = pool.takeSession("b")
        let checkedOut = try #require(transfer)
        let bytes = pool.totalBytes
        #expect(pool.putSession("b", checkedOut, evicted: &evicted) == 0)
        #expect(pool.totalBytes == bytes + checkedOut.memoryBytes)
        #expect(pool.keys == ["a", "c", "b"])
        #expect(pool.getMut("a") != nil)
        #expect(pool.keys == ["c", "b", "a"])
        #expect(pool.putSession("d", SyntaxSession("rust", ""), evicted: &evicted) == 1)
        #expect(evicted.map(\.key) == ["c"])
        #expect(pool.putSession("a", SyntaxSession("python", ""), evicted: &evicted) == 1)
        #expect(evicted.map(\.key) == ["c", "a"])
        #expect(pool.withSessionInto("b", evicted: &evicted) { $0.langName } == "rust")
        #expect(pool.keys == ["d", "a", "b"])
        #expect(pool.removeMatchingInto({ $0 == "a" }, evicted: &evicted) == 1)
        #expect(pool.popOldest()?.key == "d")
        #expect(pool.clearInto(&evicted) == 1)
        #expect(pool.capacity == 0)
        #expect(pool.totalBytes == 0)
    }

    @Test func growthEvictsOldSessionsAndHardCapAlsoEvictsTheNewest() throws {
        var pool = SyntaxSessionPool<Int>(maxSessions: 4, maxBytes: 2 * SyntaxSession("rust", "").memoryBytes + 64 * 1024)
        pool.open(1, language: "rust", source: "let x = 1;\n")
        pool.open(2, language: "rust", source: "let y = 2;\n")
        #expect(pool.count == 2)
        var evicted: [SyntaxSessionPool<Int>.Element] = []
        _ = try pool.withSessionInto(2, evicted: &evicted) {
            try $0.applyByteEdit(0..<0, String(repeating: "let value = 123456;\n", count: 12_000))
        }
        #expect(evicted.map(\.key) == [1])
        #expect(pool.keys == [2])
        #expect(pool.evictOverBudgetInto(&evicted) == 1)
        #expect(evicted.map(\.key) == [1, 2] && pool.isEmpty)
    }

    @Test func poolTrimReleasesScratchWithoutRelexingAndLeaseFollowsCheckout() throws {
        let gauge = MemoryGauge.heap("test.syntax.pool", registry: nil)
        var pool = SyntaxSessionPool<String>()
        var evicted: [SyntaxSessionPool<String>.Element] = []
        let source = "let x = " + String(repeating: "1 + ", count: 6_000) + "0;\nlet y = 1;\n"
        pool.putSession("x", SyntaxSession(
            language: "rust", source: source, config: .init(maxLineBytes: nil), gauge: gauge
        ), evicted: &evicted)
        pool.peek("x")?.flush()
        var out: [SyntaxHighlight] = []
        _ = pool.peek("x")?.lineHighlightsInto(0, &out)
        let peak = pool.totalBytes
        #expect(gauge.bytes == Int64(peak))
        _ = pool.peek("x")?.lineHighlightsInto(1, &out)
        #expect(pool.totalBytes < peak)
        let stamp = pool.peek("x")?.stamp
        pool.trimUnused()
        #expect(pool.peek("x")?.stamp == stamp)
        #expect(pool.peek("x")?.scratchCapacity == 0)
        #expect(pool.peek("x")?.isPending == false)
        var checkout = pool.takeSession("x")
        #expect(pool.isEmpty && pool.totalBytes == 0)
        #expect(checkout?.memoryBytes == Int(gauge.bytes))
        _ = try checkout?.applyByteEdit(0..<0, "let another = 2;\n")
        #expect(checkout?.memoryBytes == Int(gauge.bytes))
        checkout = nil
        #expect(gauge.bytes == 0)
    }
}
