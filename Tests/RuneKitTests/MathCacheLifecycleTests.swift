import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Per-window math and bounded bitmap caches", .serialized)
struct MathCacheLifecycleTests {
    private func key(_ source: String, size: Float = 14) -> MathKey {
        MathKey(src: source, bodyPt: size, ink: .white, scale: 2)
    }

    private func rendered(_ id: UInt64, bytes: Int = 16) -> MathCacheEntry {
        let pixels = Pixels.fromRGBA(width: 2, height: 2, rgba: [UInt8](repeating: 255, count: 16))
        return .ready(RenderedMath(id: id, pixels: pixels, widthPt: 1, heightPt: 1,
                                   baselinePt: 1, marginPt: 0, byteLen: bytes))
    }

    @Test func exactSourceKeysAndBorrowedHitsPreserveLruOrdering() throws {
        let first = key("é")
        let second = key("e\u{301}")
        #expect(first != second)
        #expect(first == key(String(decoding: [0xc3, 0xa9], as: UTF8.self)))
        #expect(first != key("é", size: 15))
        let failed = key("failed")
        var cache = MathCache()
        cache.insert(first, entry: rendered(1))
        cache.insert(second, entry: .pending)
        cache.insert(failed, entry: .failed)
        #expect(cache.lruKeys() == [first, second, failed])
        guard case .pending = cache.hit(second, commit: 19),
              case .failed = cache.hit(failed, commit: 20) else {
            Issue.record("Pending and failed entries must be distinct hits")
            return
        }
        #expect(cache.lruKeys() == [first, second, failed])
        #expect(cache.entries[second]?.used == 19)
        #expect(cache.entries[failed]?.used == 20)
        guard case .ready(let item) = cache.hit(first, commit: 22) else {
            Issue.record("The ready hit must preserve its texture")
            return
        }
        #expect(item.id == 1 && cache.entries[first]?.used == 22)
        #expect(cache.lruKeys() == [second, failed, first])
        #expect(cache.hit(key("missing"), commit: 23) == nil)

        var finished = MathFinished()
        finished.record(first.src)
        #expect(finished.get(second.src) == 0)
        finished.record(second.src)
        #expect(finished.get(first.src) == 1 && finished.get(second.src) == 2)
    }

    @Test func evictionTransfersBitmapOwnershipAndAccuratelyChargesBytes() {
        #expect(MathCacheLimits.maxCacheBytes == 8 << 20)
        #expect(MathCacheLimits.maxFinishedBytes == 1 << 20)
        let first = key("x")
        let other = key("x", size: 17)
        let pending = key("y")
        var cache = MathCache()
        cache.insert(first, entry: rendered(1, bytes: 5 << 20))
        cache.insert(other, entry: rendered(2, bytes: 4 << 20))
        #expect(cache.renderedSrcs[first.source] == 2)
        #expect(cache.totalBytes == 9 << 20 && cache.gaugeBytes == cache.totalBytes)
        cache.commit = 17
        let over = cache.insertReturningEvicted(pending, entry: .pending)
        #expect(over.map(\.id) == [1])
        #expect(cache.renderedSrcs[first.source] == 1)
        #expect(cache.totalBytes == 4 << 20 && cache.gaugeBytes == cache.totalBytes)
        let replaced = cache.insertReturningEvicted(other, entry: rendered(3, bytes: 48))
        #expect(replaced.map(\.id) == [2])
        #expect(cache.gaugeBytes == 48)
        let retained = cache
        let cooled = cache.takeBitmaps()
        #expect(cooled.map(\.id) == [3])
        #expect(cache.entries.count == 1 && cache.entries[pending] != nil)
        #expect(cache.totalBytes == 0 && cache.gaugeBytes == 0)
        #expect(cache.renderedSrcs.isEmpty)
        #expect(retained.gaugeBytes == 48)
    }

    @Test func runtimeBucketsAreBoundedEvenWhenKeysRepeat() {
        var rows = MathRows(limit: 3)
        for id in 1...3 { rows.setWaiting("row", [("src", 0)], runtimeID: UInt64(id)) }
        #expect(rows.runtimeBuckets == 3 && rows.len == 3)
        #expect(rows.version("row", runtimeID: 1) { _ in true } == 1)
        rows.setWaiting("row", [], runtimeID: 4)
        #expect(rows.contains("row", runtimeID: 1))
        #expect(!rows.contains("row", runtimeID: 2))
        #expect(rows.version("row", runtimeID: 1) { _ in false } == 1)
        #expect(rows.version("row", runtimeID: 4) { _ in false } == 0)
        #expect(rows.version("row", runtimeID: 3) { _ in false } == 0)
        #expect(rows.runtimeBuckets == 3 && rows.len == 3)
    }

    @Test func throwingCollectorsRestoreTheOuterScopeAndLeaveNoRows() throws {
        enum Aborted: Error { case row }
        let id = currentRuntimeId() ?? 0
        let key = "unwind-\(UUID())"
        let outer = key + "-outer"
        let state = KitMath.executionRows
        #expect(throws: Aborted.self) { try KitMath.collect(key) { throw Aborted.row } }
        #expect(state.collecting.isEmpty && !state.rows.contains(key, runtimeID: id))
        KitMath.collect(outer) {
            do {
                try KitMath.collect(key) {
                    state.collecting[1].append(("discarded", 0))
                    throw Aborted.row
                }
            } catch {
                #expect(state.collecting.count == 1 && state.collecting[0].isEmpty)
            }
            KitMath.collect(key + "-ok") {
                state.collecting[1].append(contentsOf: [("β", 1), ("α", 2), ("α", 0), ("é", 1), ("e\u{301}", 2)])
            }
            #expect(state.collecting[0].count == 4)
        }
        #expect(state.collecting.isEmpty && !state.rows.contains(key, runtimeID: id))
        var rows = state.rows
        let moved = rows.version(outer, runtimeID: id) { waiting in
            #expect(waiting.count == 4)
            #expect(waiting.first(where: { $0.0 == "α" })?.1 == 0)
            return true
        }
        #expect(moved == 1)
    }

    @Test func twoWindowsOnOneThreadKeepDifferentPendingSourcesForTheSameMemoRow() {
        final class Probe {
            var id: UInt64 = 0
            var version: UInt64 = .max
            var finished = MathFinished()
        }
        func window(_ source: String, _ probe: Probe) -> Runtime<Bool> {
            Runtime(state: true, viewport: .init(80, 40)) { collect, _ in
                probe.id = currentRuntimeId() ?? 0
                if collect {
                    KitMath.collect("shared-row") {
                        KitMath.executionRows.collecting[0].append((source, 0))
                    }
                }
                let rows = runtimeSlot { MathRows() }
                probe.version = rows.value.version("shared-row", runtimeID: probe.id) { waiting in
                    probe.finished.advance(&waiting)
                }
                return el()
            }
        }
        let a = Probe(), b = Probe()
        let first = window("a", a), second = window("b", b)
        first.frame(at: 0)
        second.frame(at: 0)
        #expect(a.id != b.id && a.id != 0 && b.id != 0)
        #expect(a.version == 0 && b.version == 0)
        a.finished.record("a")
        b.finished.record("a")
        first.update { state, _ in state = false }
        second.update { state, _ in state = false }
        second.frame(at: 1)
        first.frame(at: 1)
        #expect(a.version == 1 && b.version == 0)
        a.finished.record("b")
        b.finished.record("b")
        first.markNeedsCommit()
        second.markNeedsCommit()
        first.frame(at: 2)
        second.frame(at: 2)
        #expect(a.version == 1 && b.version == 1)
    }
}
