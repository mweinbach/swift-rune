import Testing
@testable import Rune

@MainActor
@Suite("Layout measurement snapshots")
struct LayoutMeasurementSnapshotTests {
    @Test func successiveMeasurementsKeepIndependentReadsAndShareRectStorage() throws {
        let runtime = Runtime(state: 90, viewport: Vec2(300, 120), pixelScale: 1) { width, cx in
            _ = cx.layout("panel")
            return col().sizeFull().itemsStart().child(el().key("panel").size(Float(width), 18))
        }
        _ = runtime.frame(at: 0)
        let snapshot = LayoutReadCollector(rects: runtime.layoutSeen.rects)
        let panel = try #require(snapshot.seenRect(for: "panel"))
        let live = try #require(runtime.layoutSeen.rects["panel"] ?? nil)
        #expect(panel[2] == 90)
        let shared = panel.withUnsafeBufferPointer { a in
            live.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
        }
        #expect(shared)
        snapshot.noteRead(key: "panel", same: nil)
        runtime.update { width, tx in width = 140; tx.instant() }
        _ = runtime.frame(at: 0.1)
        let updated = LayoutReadCollector(rects: runtime.layoutSeen.rects)
        #expect(updated.seenRect(for: "panel")?[2] == 140)
        #expect(snapshot.seenRect(for: "panel")?[2] == 90)
        #expect(snapshot.reads.count == 1 && updated.reads.isEmpty)

        let empty = LayoutReadCollector()
        #expect(empty.rects.isEmpty && empty.seenRect(for: "panel") == nil)
        #expect(empty.reads.isEmpty)
    }
}
