import RuneMotion
import Testing
@testable import Rune

@Suite("Sampled interaction memory")
struct InteractionStorageTests {
    private func window() -> Runtime<Void> {
        let rt = Runtime(state: (), viewport: Vec2(120, 60), pixelScale: 1) { _, _ in
            el().key("sample").size(30, 30).bg(.white)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func countsSpareHitScrollAndMotionCapacityOnlyWhenSampled() {
        let rt = window()
        rt.syncCommitGauges()
        let before = rt.interactionEstimatedBytes
        let hits = rt.retainedOverlayHits.capacity
        let scrolls = rt.scrollOffsets.capacity
        let flights = rt.activeFlightIds.capacity
        rt.retainedOverlayHits.reserveCapacity(128)
        rt.scrollOffsets.reserveCapacity(128)
        rt.activeFlightIds.reserveCapacity(128)
        var extra = (rt.retainedOverlayHits.capacity - hits) * MemoryLayout<SIMD4<Float>>.stride
        extra += (rt.scrollOffsets.capacity - scrolls) * (MemoryLayout<(String, Vec2)>.stride + 1)
        extra += (rt.activeFlightIds.capacity - flights) * (MemoryLayout<NodeId>.stride + 1)
        #expect(extra > 0)
        #expect(rt.interactionEstimatedBytes == before + extra)
        #expect(rt.commitGauges.interaction.bytes == Int64(before))
        rt.syncCommitGauges()
        #expect(rt.commitGauges.interaction.bytes == Int64(before + extra))
        rt.trimUnused()
        #expect(rt.commitGauges.interaction.bytes == Int64(rt.interactionEstimatedBytes))
        rt.rest(at: 1)
        #expect(rt.commitGauges.interaction.bytes == Int64(rt.interactionEstimatedBytes))
        rt.releaseHidden()
        #expect(rt.commitGauges.interaction.bytes == Int64(rt.interactionEstimatedBytes))
    }

    @Test func includesNestedRevealAndGrowthBuffersButExcludesSharedTape() {
        let rt = window()
        let beforeTape = rt.interactionEstimatedBytes
        let tape = RewindRecorder()
        rt.rewindRecorder = tape
        rt.captureRewindFrame(at: 0.2)
        #expect(rt.interactionEstimatedBytes == beforeTape)

        let id = NodeId.hash("sample")
        rt.wordRevealStore.phases[id] = .idle(shown: 0)
        rt.growthStacks["stack"] = RuntimeGrowthStackState(width: 77)
        let empty = rt.motionStorageBytes
        var words = [FadingUnit(0, 0, 0.5)]
        var rows = ["sample"]
        words.reserveCapacity(80)
        rows.reserveCapacity(90)
        rt.wordRevealStore.phases[id] = .fading(shown: 0, words: words)
        rt.growthStacks["stack"]?.order = rows
        let buffers = words.capacity * MemoryLayout<FadingUnit>.stride + rows.capacity * MemoryLayout<String>.stride
        #expect(rt.motionStorageBytes == empty + buffers)
    }

    @Test func mountedExitSlotsBelongToTheNodeArena() {
        let rt = window()
        let nodes = rt.nodesEstimatedBytes
        let interaction = rt.interactionEstimatedBytes
        let before = rt.exitPaintSlots.capacity
        rt.exitPaintSlots.reserveCapacity(64)
        let extra = (rt.exitPaintSlots.capacity - before) * (MemoryLayout<(NodeId, ExitPaintSlot)>.stride + 1)
        #expect(extra > 0)
        #expect(rt.nodesEstimatedBytes == nodes + extra)
        #expect(rt.interactionEstimatedBytes == interaction)
    }

    @Test func mountedHandlersShareCapturesWithinOneCensus() {
        var calls = 0
        let shared = TxHandler.any { _ in calls += 1 }
        let unique = TxHandler.any { _ in calls += 2 }
        func size(_ same: Bool) -> Int {
            let rt = Runtime(state: (), viewport: Vec2(120, 60), pixelScale: 1) { _, _ in
                col().child(el().size(20, 20).onPress(shared))
                    .child(el().size(20, 20).onPress(same ? shared : unique))
            }
            _ = rt.frame(at: 0)
            return rt.nodesEstimatedBytes
        }
        #expect(size(true) < size(false))
        #expect(calls == 0)
    }
}
