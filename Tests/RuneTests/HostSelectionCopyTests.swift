import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Host virtual selections and resumable clipboard reads")
struct HostSelectionCopyTests {
    typealias Fixture = VirtualDocumentCopyTests
    typealias Doc = Fixture.Doc
    let fixture = Fixture()

    private func endpoint(_ path: String, _ row: Int, _ byte: Int, _ child: String = "") -> VirtualSelectionEndpoint {
        .init(path, "chunk-\(row)", child, byte)
    }

    private func finish(_ rt: Runtime<Doc>, _ job: inout SelectionCopyJob, budget: SelectionCopyBudget) throws -> SelectionCopyResult {
        for _ in 0..<(job.progress().totalRows + 1) {
            switch rt.stepSelectionCopy(&job, budget: budget) {
            case .pending(let progress):
                #expect(progress == job.progress())
                #expect(progress.rowsProcessed > 0)
            case .complete(let result): return result
            case .invalidated(let why): throw Failure.invalidated(why)
            }
        }
        throw Failure.stalled
    }

    enum Failure: Error { case invalidated(SelectionCopyInvalidated), stalled }

    @Test func endpointRoundTripAndRawUTF8KeyIdentity() {
        #expect(MemoryLayout<VirtualSelectionEndpoint>.stride <= 56)
        #expect(MemoryLayout<SelectionCopyJob>.stride <= 176)
        let a = VirtualSelectionEndpoint("list", "é", "title", 24)
        let b = VirtualSelectionEndpoint("list", "e\u{301}", "title", 24)
        #expect(Set([a, b]).count == 2)
        #expect(VirtualSelectionEndpoint.fromDocumentEndpoint("list", a.toDocumentEndpoint(91)) == a)
        #expect(a.withByteOffset(0).byteOffset == 0)
        #expect(a.byteOffset == 24)
    }

    @Test func sparseHostRangeDoesNotBuildWhileSettingPaintingOrComparing() throws {
        var doc = Doc(rows: 500)
        doc.skip = true
        let rt = fixture.make(doc)
        let path = try #require(rt.element(byKey: "timeline")?.path)
        let start = endpoint(path, 17, 1), end = endpoint(path, 411, 5)
        #expect(rt.compareVirtualEndpoints(start, end) == .ready(.orderedAscending))
        #expect(rt.setVirtualSelection(end, start))
        let rev = rt.virtualSelectionRevision()
        #expect(rev > 0)
        #expect(rt.setVirtualSelection(end, start))
        #expect(rt.virtualSelectionRevision() == rev)
        fixture.settle(rt)
        #expect(doc.work.built.isEmpty)
        let active = try #require(rt.virtualSelection())
        #expect(active.hostOwned && active.backward == true)
        #expect(active.ordered()?.0 == start)
        #expect(active.ordered()?.1 == end)
        #expect(!rt.setVirtualSelection(start, endpoint(path, 502, 0)))
        #expect(rt.virtualSelection() == active)
        #expect(rt.virtualDocumentSelection()?.start.rowIndex == 17)
        #expect(doc.work.built.isEmpty)
        let text = try #require(rt.virtualSelectionText(end, start))
        let expected = String(doc.lines[17].dropFirst()) + "\n" + doc.lines[18...410].joined(separator: "\n")
            + "\n" + doc.lines[411].prefix(5)
        #expect(text == expected)
        #expect(rt.virtualSelection() == active)
        #expect(rt.selectedText() == expected)
        #expect(rt.copySelectionContent()?.text == text)
        #expect(rt.clearVirtualSelection())
        #expect(rt.virtualSelectionRevision() > rev)
        #expect(!rt.clearVirtualSelection())
        #expect(rt.virtualSelection() == nil)
    }

    @Test func nestedOffscreenOrderingDefersUntilReadOrMount() throws {
        var doc = Doc(rows: 100)
        doc.nested = true
        doc.skip = true
        let rt = fixture.make(doc)
        let list = try #require(rt.element(byKey: "timeline")?.path)
        let a = endpoint(list, 50, 1, "cells/head50"), b = endpoint(list, 50, 4, "cells/body50")
        #expect(rt.setVirtualSelection(b, a))
        #expect(rt.virtualSelection()?.backward == nil)
        #expect(rt.compareVirtualEndpoints(b, a).isUnmounted)
        #expect(doc.work.built.isEmpty)
        #expect(rt.virtualSelectionText(b, a) == "50\tline")
        #expect(rt.currentTextSelection()?.backward == true)
        var job = try #require(rt.beginSelectionCopy())
        let result = try finish(rt, &job, budget: .rows(1))
        #expect(result.text == "50\tline")
        #expect(result.selection.backward)
        fixture.scroll(rt, to: 50)
        #expect(rt.virtualSelection()?.backward == true)
        #expect(rt.compareVirtualEndpoints(a, b) == .ready(.orderedAscending))
        #expect(rt.compareVirtualEndpoints(a, endpoint(list, 50, 0, "bogus")).isMissing)
        #expect(rt.virtualSelectionText(b, a) == result.text)
        #expect(!rt.setVirtualSelection(b, endpoint(list, 50, 2, "cells/wrong")))
    }

    @Test func providerAndJobInvalidation() throws {
        let doc = Doc(rows: 500)
        let rt = fixture.make(doc)
        let list = try #require(rt.element(byKey: "timeline")?.path)
        let a = endpoint(list, 2, 1), b = endpoint(list, 410, 3)
        #expect(rt.setVirtualSelection(a, b))
        var job = try #require(rt.beginSelectionCopy())
        #expect(job.progress().totalRows == 409)
        #expect(rt.stepSelectionCopy(&job, .rows(0)) == .pending(job.progress()))
        #expect(doc.work.ranges.isEmpty)
        #expect(doc.work.built.isEmpty)
        var moved = job, cleared = job
        let result = try finish(rt, &job, budget: .bytes(1))
        #expect(doc.work.ranges.count == 1)
        #expect(result.text.hasPrefix("ine-00002") && result.text.hasSuffix("\nlin"))
        #expect(!result.truncated())
        #expect(doc.work.built.isEmpty)
        #expect(rt.stepSelectionCopy(&job) == .invalidated(.finished))
        #expect(rt.setVirtualSelection(a.withByteOffset(2), b))
        #expect(rt.stepSelectionCopy(&moved) == .invalidated(.endpointsMoved))
        var changed = try #require(rt.beginSelectionCopy())
        rt.update { state, _ in state.revision += 1 }
        fixture.settle(rt)
        #expect(rt.stepSelectionCopy(&changed) == .invalidated(.virtualKeysChanged))
        var probe = try #require(rt.beginSelectionCopy())
        rt.clearVirtualSelection()
        #expect(rt.stepSelectionCopy(&probe) == .invalidated(.selectionCleared))
        #expect(rt.stepSelectionCopy(&cleared) == .invalidated(.virtualKeysChanged))
    }

    @Test func budgetProgressCheckpointAndHardLimits() throws {
        var doc = Doc(rows: 220)
        doc.skip = true
        let rt = fixture.make(doc)
        let list = try #require(rt.element(byKey: "timeline")?.path)
        #expect(rt.setVirtualSelection(endpoint(list, 120, 5), endpoint(list, 70, 2)))
        var job = try #require(rt.beginSelectionCopy())
        let step = rt.stepSelectionCopy(&job, .rows(3))
        #expect(step == .pending(job.progress()))
        #expect(job.progress().unbuiltRowsBuilt == 3)
        #expect(job.progress().rowsProcessed == 3)
        #expect(job.progress().bytesCollected == doc.lines[70...72].joined(separator: "\n").utf8.count - 2)
        var checkpoint = job.withMaxUnbuiltRows(4)
        let limited = try finish(rt, &checkpoint, budget: .rows(20))
        #expect(limited.truncated() && limited.rowLimitReached && !limited.byteLimitReached)
        #expect(limited.text == String(doc.lines[70...73].joined(separator: "\n").dropFirst(2)))
        #expect(job.progress().rowsProcessed == 3)
        let full = try finish(rt, &job, budget: .bytes(8))
        #expect(full.selection.backward && !full.truncated())
        #expect(rt.selectedText() == full.text)
        var bytes = try #require(rt.beginSelectionCopy()).withMaxBytes(10)
        let capped = try finish(rt, &bytes, budget: .rows(2))
        #expect(capped.truncated() && capped.byteLimitReached && !capped.rowLimitReached)
        #expect(capped.text == String(full.text.prefix(10)))
    }
}
