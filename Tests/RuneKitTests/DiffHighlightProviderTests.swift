import Foundation
import Rune
import Testing
@testable import RuneKit

@Suite("Diff deferred source loading and syntax results")
struct DiffHighlightProviderTests {
    private final class Provider: DiffHighlightProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var done: Set<DiffLineRef> = []
        private var calls: [DiffLineRef: Int] = [:]

        func settle(_ line: DiffLineRef) {
            lock.withLock { _ = done.insert(line) }
        }

        func count(_ line: DiffLineRef) -> Int { lock.withLock { calls[line] ?? 0 } }

        func lineVersion(file: Int, at: DiffLineRef) -> UInt64 {
            lock.withLock { done.contains(at) ? 2 : 1 }
        }

        func lineHighlights(file: Int, at: DiffLineRef, text: String) -> ProvidedHighlights {
            lock.withLock {
                calls[at, default: 0] += 1
                let ready = done.contains(at)
                let paint: SyntaxPaint = ready ? .kind(.keyword) : .kind(.comment)
                return ProvidedHighlights(runs: [SyntaxHighlight(range: 0..<min(3, text.utf8.count), paint: paint)], pending: !ready)
            }
        }
    }

    @Test func providerStatePreservesPendingAndRefreshesOnlyChangedRow() throws {
        let file = FileDiff.fromTexts(path: "a.rs", old: "one\nold\nthree\n", new: "one\nnew\nthree\n")
        var state = DiffState(diff: file)
        let provider = Provider()
        let target = DiffLineRef(side: .new, line: 2)
        let untouched = DiffLineRef(side: .new, line: 3)
        state.setHighlighter(SyntaxHighlighter(id: "forbidden") { _, _ in
            Issue.record("Provider-backed rows must not run the synchronous lexer")
            return []
        })
        state.setHighlightProvider(provider)
        let pending = state.providedHighlights(at: target, text: "new")
        #expect(pending.pending && pending.runs.first?.paint == .kind(.comment))
        let rt = Runtime(state: state, viewport: Vec2(580, 300)) { model, cx in
            DiffView<DiffState>(kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                .build(state: model, cx: cx)
        }
        for frame in 0..<4 { rt.frame(at: Double(frame) * 0.016) }
        let targetBefore = provider.count(target)
        let otherBefore = provider.count(untouched)
        #expect(targetBefore > 1 && otherBefore > 0)
        let rev = rt.state.rev
        provider.settle(target)
        rt.update(at: 0.1) { state, _ in state.invalidateHighlights() }
        rt.frame(at: 0.1)
        #expect(rt.state.rev == rev + 1)
        #expect(provider.count(target) > targetBefore)
        #expect(provider.count(untouched) == otherBefore)
        let settled = rt.state.providedHighlights(at: target, text: "new")
        #expect(!settled.pending && settled.runs.first?.paint == .kind(.keyword))
        #expect(rt.state.highlightCache.count == 0)
        state.clearHighlightProvider()
        state.setHighlighter(.builtin)
        #expect(!state.providedHighlights(at: target, text: "new").pending)
    }

    @Test func trimRetainsVisibleNeighborsAndAttachmentPreservesOtherFiles() throws {
        let old = (1...768).map { "line \($0)\n" }.joined()
        let file = FileDiff.fromTextsWithContext(path: "a.rs", old: old, new: "changed\n" + old, context: 800)
        var state = DiffState(files: [file, file])
        let plain = SyntaxHighlighter(id: "plain") { _, _ in [] }
        state.setHighlighter(plain)
        for file in 0..<2 {
            for chunk: UInt32 in 0..<6 { _ = state.highlights(file: file, side: .new, line: 1 + 128 * chunk) }
        }
        #expect(state.highlightCache.count == 12)
        let oldCache = state.highlightCache
        let other = try #require(oldCache.cachedChunk(file: 1, side: .new, chunk: 2, highlighterId: plain.id))
        state.attachFileText(file: 0, text: old)
        #expect(state.highlightCache.count == 6)
        #expect(state.highlightCache.cachedChunk(file: 1, side: .new, chunk: 2, highlighterId: plain.id) === other)
        #expect(oldCache.count == 12)
        state.trimChunksToVisible()
        #expect(state.highlightCache.count == 6)
        let row = try #require(state.rowOfLine(file: 1, side: .new, line: 300))
        state.visibleRows = row..<(row + 1)
        state.trimChunksToVisible()
        #expect(state.highlightCache.count == 3)
        #expect((1...3).allSatisfy { state.highlightCache.contains(file: 1, side: .new, chunk: UInt32($0), highlighterId: plain.id) })
        #expect(ChunkCache.defaultMaxBytes == 3 << 19)
        state.rest()
        #expect(state.highlightCache.count == 0 && state.highlightCache.bytes == 0)
    }

    private struct App: Sendable {
        var state: DiffState
        var requests: [Int] = []
    }

    @Test func deferredButtonRequestsOnceThenFetchCanRetryAndExpand() throws {
        let patch = "diff --git a/a.rs b/a.rs\n--- a/a.rs\n+++ b/a.rs\n@@ -50 +50 @@\n-old\n+new\n"
        let file = try #require(FileDiff.parse(patch).first)
        let rt = Runtime(state: App(state: DiffState(diff: file)), viewport: Vec2(620, 400)) { app, cx in
            DiffView<App>(key: "review", kit: .neutral(dark: true), state: \.state)
                .foldRow(.lineInfo).onFetchText { app, file, _ in app.requests.append(file) }
                .build(state: app, cx: cx)
        }
        rt.frame(at: 0)
        func click(_ time: Double) throws {
            let button = try #require(rt.element(byKey: "review-gap-0-up"))
            let point = Vec2(button.rect[0] + button.rect[2] / 2, button.rect[1] + button.rect[3] / 2)
            rt.pointerDown(at: point, at: time)
            rt.pointerUp(at: point, at: time + 0.010)
            rt.frame(at: time + 0.015)
        }
        try click(0.1)
        try click(0.3)
        #expect(rt.state.requests == [0] && rt.state.state.gapPending(gap: 0))
        rt.update(at: 0.4) { app, _ in app.state.failFileText(file: 0) }
        rt.frame(at: 0.4)
        try click(0.5)
        #expect(rt.state.requests == [0, 0])
        rt.update(at: 0.6) { app, _ in
            app.state.attachFileText(file: 0, text: String(repeating: "line\n", count: 49) + "new\n")
        }
        rt.frame(at: 0.6)
        #expect(!rt.state.state.gapPending(gap: 0))
        #expect(rt.state.state.hidden(0, 0) == 29)
        #expect(rt.state.state.lineText(at: .init(side: .old, line: 30)) == "line")
    }
}
