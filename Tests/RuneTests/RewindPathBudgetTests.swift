import RuneMotion
import Testing
@testable import Rune

@Suite("Stable rewind paths and retained storage")
struct RewindPathBudgetTests {
    private let view = Vec2(400, 300)
    private let pose: RewindTape.Quantized = (100, 200, 300, 400, 900)

    @Test func rawSyntheticAndExactPathNamespacesStaySeparateEvenOnPrimaryCollision() throws {
        let row = RewindStableKey.forPath("root/row", nodeID: 2)
        #expect(row == .forPath("root/row", nodeID: 99))
        #expect(row.primary >> 62 == 0)
        #expect(RewindStableKey.forPath("", nodeID: 4) == .raw(4))
        #expect(RewindStableKey.raw(4).primary >> 62 == 2)
        #expect(RewindStableKey.synthetic(4).primary >> 62 == 3)
        #expect(RewindStableKey.label("root/row") != row)
        #expect(RewindStableKey.forPath("root/é", nodeID: 1) != .forPath("root/e\u{301}", nodeID: 1))
        let other = RewindStableKey(primary: row.primary, secondary: ~row.secondary)
        var table = CaptureIDTable()
        let a = table.internKey(row)
        let b = table.internKey(other)
        #expect(a != b && table.getKey(row) == a && table.getKey(other) == b)

        var tape = RewindTape()
        tape.begin(at: 0, viewport: view)
        tape.sampleTaggedString(key: row, q: pose, secure: false, staticName: nil) { "alpha" }
        tape.sampleTaggedString(key: other, q: pose, secure: false, staticName: nil) { "beta" }
        tape.end(writerID: 5)
        #expect(tape.lookupPresentSlot(row) == 0 && tape.lookupPresentSlot(other) == 1)
        let duplicate = tape.recordStableSlotDeltas(writerID: 5, at: 1, viewport: view,
                                                   deltas: [(row, pose, true), (row, pose, false)])
        #expect(!duplicate && tape.frameCount == 1 && tape.names == ["alpha", "beta"])
        tape.scrubName(for: row)
        #expect(tape.names == ["", "beta"])
        let clip = RewindClip(tape.frozen())
        let restored = try RewindClip.importJSON(clip.exportJSON())
        #expect(restored.stableKey(0) == row && restored.stableKey(1) == other)
    }

    @Test func remountsReuseNamesAndSparseSlots() throws {
        var tape = RewindTape()
        var allocations = 0
        for step in 0..<50 {
            let tab = step % 7
            tape.begin(at: Double(step) / 60, viewport: view)
            for i in 0..<16 {
                let path = "tabs/\(tab)/row/\(i)"
                let key = RewindStableKey.forPath(path, nodeID: UInt64(step * 100 + i))
                tape.sampleTaggedString(key: key, q: pose, secure: false, staticName: nil) {
                    allocations += 1
                    return path
                }
            }
            tape.end(writerID: 1)
        }
        #expect(tape.names.count == 112 && allocations == 112)
        let heap = tape.nameHeapBytes
        let ring = tape.ringBytes
        tape.begin(at: 1, viewport: view)
        for i in 0..<16 {
            let key = RewindStableKey.forPath("tabs/0/row/\(i)", nodeID: UInt64(8_000 + i))
            tape.sampleTaggedString(key: key, q: pose, secure: false, staticName: nil) {
                Issue.record("Remount evaluated the dynamic label")
                return ""
            }
        }
        tape.end(writerID: 1)
        #expect(tape.nameHeapBytes == heap && tape.ringBytes == ring)
        let key = RewindStableKey.forPath("tabs/0/row/0", nodeID: .max)
        var moved = pose
        moved.0 += 1200
        let updated = tape.recordStableSlotDeltas(writerID: 1, at: 1.1, viewport: view,
                                                 deltas: [(key, moved, false)])
        #expect(updated)
        let clip = RewindClip(tape.frozen())
        let change = try #require(clip.changes(clip.len - 1).first)
        #expect(change.key == "tabs/0/row/0" && change.distance == 12)
    }

    @Test func capturesShareIdsAcrossTabRemountsAndSemanticHistory() throws {
        let runtime = Runtime(state: 0, viewport: view) { tab, _ in
            var pane: El<Int> = col().size(320, 240).key("pane-\(tab)")
            for i in 0..<12 {
                var item: El<Int> = el().size(280, 16).key("tab-\(tab)-row-\(i)")
                if tab == 0 && i == 0 { item = item.traceName("tab0_anchor_row") }
                pane = pane.child(item)
            }
            return col().key("root").size(320, 240).child(pane)
        }
        let rewind = RewindRecorder()
        runtime.rewindRecorder = rewind
        var recorder = CaptureRecorder()
        var anchorNames: [String] = []
        for step in 0...20 {
            if step > 0 {
                runtime.update { tab, tx in tab = step % 3; tx.settle() }
            }
            _ = runtime.frame(at: Double(step) / 60)
            recorder.recordSemantic(runtime)
            if step == 2 { anchorNames = rewind.snapshotClip().names }
        }
        runtime.update { tab, tx in tab = 0; tx.settle() }
        _ = runtime.frame(at: 1)
        recorder.recordSemantic(runtime)
        #expect(rewind.snapshotClip().names == anchorNames)
        let cap = Runecap.prepare(from: runtime, recorder: recorder, presentedFrame: 22)
        let anchor = try #require(cap.semantic.nodes.first { $0.staticName == "tab0_anchor_row" })
        let tracks = cap.timelineElements.filter { $0.staticName == "tab0_anchor_row" }
        #expect(tracks.map(\.id) == [anchor.id])
        #expect(cap.semanticDeltas.first?.removed.contains(anchor.id) == true)
        let arrivals = cap.semanticDeltas.flatMap(\.added).filter { $0.staticName == "tab0_anchor_row" }
        #expect(!arrivals.isEmpty && arrivals.allSatisfy { $0.id == anchor.id })
    }

    @Test func equalSizeChurnReclaimsDeadNamesWithoutDrainingHistory() {
        let cap = 160 * 1024
        var tape = RewindTape(maxBytes: cap)
        for frame in 0..<120 {
            tape.begin(at: Double(frame) / 60, viewport: view)
            for i in 1...20 {
                let path = "root/steady-bar/item-\(i)"
                let key = RewindStableKey.forPath(path, nodeID: UInt64(i))
                let q = RewindTape.quantize(xywh: SIMD4(Float(i * 20) + Float(frame) / 2,
                                                      Float(frame) * 1.25, 60, 20), opacity: 1)
                tape.sampleTaggedString(key: key, q: q, secure: false, staticName: nil) { path }
            }
            for i in 0..<150 {
                let path = "root/ephemeral-stream/frame-\(frame)/long-dynamic-row-key-\(i)"
                let key = RewindStableKey.forPath(path, nodeID: UInt64(10_000 + frame * 1_000 + i))
                let q = RewindTape.quantize(xywh: SIMD4(Float(i * 8), Float(frame * 2), 120, 24), opacity: 0.9)
                tape.sampleTaggedString(key: key, q: q, secure: false, staticName: nil) { path }
            }
            tape.end(writerID: 1)
            #expect(tape.heapBytes <= cap && tape.heapBytes == tape.gaugeBytes)
            if frame > 0 { #expect(tape.frameCount > 1 && tape.scratchCapacity >= 170) }
        }
        let clip = RewindClip(tape.frozen())
        #expect(clip.evictedFrames > 0 && clip.names.count < 2_000)
        let last = clip.frame(clip.len - 1)
        #expect(last.count == 170)
        for i in 1...20 {
            let row = last.first { $0.snapshot.key == "root/steady-bar/item-\(i)" }
            #expect(row?.snapshot.left == Float(i * 20) + 59.5)
            #expect(row?.snapshot.top == 148.75)
        }
    }

    @Test func markCapacityAndSubChunkBudgetsRetainNewestState() {
        var tape = RewindTape(maxBytes: 24 * 1024)
        for frame in 0..<600 {
            tape.begin(at: Double(frame) / 60, viewport: view)
            for i in 1...4 {
                let q = RewindTape.quantize(xywh: SIMD4(Float(frame % 60), Float(i * 24), 80, 20), opacity: 1)
                tape.sampleTagged(nodeID: UInt64(i), q: q, secure: false, staticName: "tight_row") { "" }
            }
            tape.end(writerID: 1)
            #expect(tape.heapBytes <= 24 * 1024)
        }
        #expect(tape.frameCount > 100)
        for cap in [0, 64, 4096] {
            var tiny = RewindTape(maxBytes: cap)
            for frame in 0..<16 {
                tiny.begin(at: Double(frame) * 0.016, viewport: view)
                tiny.sample(nodeID: UInt64(frame + 1), name: "fresh-\(frame)", q: pose)
                tiny.end(writerID: 1)
                #expect(tiny.frameCount == 1)
            }
            let kept = tiny.recordUnchanged(writerID: 1, at: 0.5, viewport: view)
            #expect(kept && tiny.frameCount == 1)
            #expect(RewindClip(tiny.frozen()).frame(0).first?.snapshot.key == "fresh-15")
        }
    }
}
