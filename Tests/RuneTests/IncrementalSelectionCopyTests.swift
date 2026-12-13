import Testing
@testable import Rune

@MainActor
@Suite("Incremental clipboard reads on native text selections")
struct IncrementalSelectionCopyTests {
    private let fixture = VirtualDocumentCopyTests()

    @Test func validateProbeAndReadRowsAcrossMountedWindow() throws {
        var doc = VirtualDocumentCopyTests.Doc(rows: 160)
        doc.skip = true
        let rt = fixture.make(doc)
        fixture.scroll(rt, to: 74)
        fixture.all(rt)
        doc.work.reset()
        var job = try #require(rt.beginSelectionCopy())
        #expect(job.progress() == .init(rowsProcessed: 0, totalRows: 160, unbuiltRowsBuilt: 0, bytesCollected: 0))
        #expect(rt.stepSelectionCopy(&job, .rows(0)) == .pending(job.progress()))
        #expect(rt.stepSelectionCopy(&job, .bytes(0)) == .pending(job.progress()))
        #expect(doc.work.built.isEmpty)
        #expect(rt.stepSelectionCopy(&job, .rows(3)) == .pending(job.progress()))
        #expect(job.progress().rowsProcessed == 3)
        #expect(job.progress().bytesCollected == doc.lines[0...2].joined(separator: "\n").utf8.count)
        #expect(rt.stepSelectionCopy(&job, .bytes(1)) == .pending(job.progress()))
        #expect(job.progress().rowsProcessed == 4)
        var checkpoint = job.withMaxUnbuiltRows(12)
        guard case .complete(let partial) = rt.stepSelectionCopy(&checkpoint) else {
            Issue.record("Reading 64 rows should reach the 12 unbuilt row limit")
            return
        }
        #expect(partial.truncated() && partial.rowLimitReached && !partial.byteLimitReached)
        #expect(partial.text.hasPrefix(doc.lines[0...11].joined(separator: "\n")))
        #expect(doc.content.hasPrefix(partial.text))
        #expect(job.progress().rowsProcessed == 4)
        for _ in 0..<24 {
            let before = job.progress()
            switch rt.stepSelectionCopy(&job, .rows(9)) {
            case .pending(let progress):
                #expect(progress.rowsProcessed == before.rowsProcessed + 9)
                #expect(progress.bytesCollected > before.bytesCollected)
                #expect(progress.unbuiltRowsBuilt - before.unbuiltRowsBuilt <= 9)
                if progress.rowsProcessed > 100 {
                    #expect(progress.unbuiltRowsBuilt < progress.rowsProcessed)
                }
            case .complete(let full):
                #expect(full.text == doc.content)
                #expect(full.selection.text == doc.content)
                #expect(!full.truncated())
                #expect(full.selection.texts.count == doc.lines.count)
                #expect(rt.stepSelectionCopy(&job) == .invalidated(.finished))
                return
            case .invalidated(let why):
                Issue.record("Unexpected invalidation \(why)")
                return
            }
        }
        Issue.record("A 9-row budget should have finished in 18 steps")
    }

    @Test func middleKeyChangesInvalidateUnfinishedJobEvenOnProbe() throws {
        let rt = Runtime(state: false, viewport: Vec2(500, 140), pixelScale: 1) { changed, _ in
            col().sizeFull().scrollY().child(col().key("doc").wFull().selectionGroup()
                .virtualSelectionSkipEager(true)
                .virtualRows(180, 20, key: { _, row in
                    changed && row == 73 ? "new-row" : "line\(row)"
                }, build: { _, row in text("row \(row)").h(20).wFull().selectable() }))
        }
        for _ in 0..<5 { _ = rt.frame(at: 0) }
        rt.update { _, tx in tx.selectAllText("doc") }
        for _ in 0..<5 { _ = rt.frame(at: 0) }
        var job = try #require(rt.beginSelectionCopy())
        #expect(rt.stepSelectionCopy(&job, .rows(2)) == .pending(job.progress()))
        rt.update { app, _ in app = true }
        _ = rt.frame(at: 1)
        #expect(rt.stepSelectionCopy(&job, .rows(0)) == .invalidated(.virtualKeysChanged))
        #expect(rt.stepSelectionCopy(&job) == .invalidated(.finished))
    }

    @Test func declinedProviderRunsOnlyOnceAndFallsBackToBoundedCopy() throws {
        var doc = VirtualDocumentCopyTests.Doc(rows: 143)
        doc.decline = true
        doc.alternate = true
        let rt = fixture.make(doc)
        fixture.all(rt)
        doc.work.reset()
        var job = try #require(rt.beginSelectionCopy()).withMaxBytes(150)
        #expect(doc.work.ranges.isEmpty)
        #expect(rt.stepSelectionCopy(&job, .bytes(0)) == .pending(job.progress()))
        #expect(doc.work.ranges.isEmpty)
        #expect(rt.stepSelectionCopy(&job, .rows(2)) == .pending(job.progress()))
        #expect(doc.work.ranges.count == 1)
        guard case .complete(let full) = rt.stepSelectionCopy(&job) else {
            Issue.record("Fallback should hit the byte limit within seven rows")
            return
        }
        #expect(full.text == "FALLBACK:" + String(doc.content.prefix(150)))
        #expect(full.truncated() && full.byteLimitReached && !full.rowLimitReached)
        #expect(doc.work.ranges.count == 1)
    }

    @Test func immediateReadUsesUTF8BoundariesAndHookPaths() throws {
        let rt = Runtime(state: 0, viewport: Vec2(500, 140), pixelScale: 1) { _, _ in
            col().key("p").sizeFull().selectionGroup()
                .selectionCopy { "COPY:" + $0.text }
                .selectionCopyHtml { "<b>\($0.text)</b>" }
                .child(text("é🐝flower").key("title").wFull().h(30).selectable())
        }
        _ = rt.frame(at: 0)
        #expect(rt.beginSelectionCopy() == nil)
        rt.update { _, tx in tx.selectText("title", range: 0..<12) }
        _ = rt.frame(at: 0)
        var job = try #require(rt.beginSelectionCopy())
        var moved = job, cleared = job, tiny = job.withMaxBytes(5)
        #expect(job.progress().totalRows == 0)
        #expect(rt.stepSelectionCopy(&job, .rows(0)) == .pending(job.progress()))
        guard case .complete(let full) = rt.stepSelectionCopy(&job, .rows(1)) else {
            Issue.record("A single mounted selection reads in one step")
            return
        }
        #expect(full.text == "COPY:é🐝flower")
        #expect(full.html == "<b>é🐝flower</b>")
        // Swift uses @ for a keyed segment in the provider-relative path.
        #expect(full.selection.texts.map(\.path) == ["@title"])
        #expect(!full.truncated())
        guard case .complete(let prefix) = rt.stepSelectionCopy(&tiny) else {
            Issue.record("Byte limits must preserve UTF-8 validity")
            return
        }
        #expect(prefix.text == "COPY:é")
        #expect(prefix.truncated() && prefix.byteLimitReached)
        rt.update { _, tx in tx.selectText("title", range: 2..<7) }
        _ = rt.frame(at: 1)
        #expect(rt.stepSelectionCopy(&moved) == .invalidated(.endpointsMoved))
        rt.update { _, tx in tx.clearTextSelection() }
        _ = rt.frame(at: 2)
        #expect(rt.stepSelectionCopy(&cleared) == .invalidated(.selectionCleared))
    }
}
