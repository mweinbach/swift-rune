import Testing
import RuneMotion
@testable import Rune

@Suite("Paint record ranges and working storage")
struct RetainedPaintMemoryTests {
    @Test func sparseSideRangesRebaseWithoutMutatingTheSource() {
        #expect(MemoryLayout<PaintRec>.stride <= 56)
        var rec = PaintRec(id: NodeId(7), end: 3, inst: (10, 14), fits: true, keep: true)
        rec.storeRanges([(5, 5), (2, 2), (1, 1), (3, 3), (0, 0), (4, 4), (7, 7)])
        #expect(rec.rangeMask == 0 && rec.extraBytes == 0)
        #expect(rec.hits == (0, 0) && rec.overlay == (0, 0))
        rec.glyphs = 12
        rec.hasOwnHit = true
        rec.captureSlot = 4
        rec.storeRanges([(42, 42), (0, 0), (0, 0), (3, 4), (0, 0), (8, 10), (0, 0)])
        #expect(rec.rangeMask.nonzeroBitCount == 3)
        #expect(rec.hits == (42, 42) && rec.help == (3, 4) && rec.pages == (8, 10))
        let result = rec.rebased(from: rec, bases: [100, 200, 300, 400, 500, 600, 700, 800],
                                 old: 1, new: 5, up: 2, inherited: 0xcafe)
        #expect(result.end == 7 && result.up == 2 && result.inh == 0xcafe && result.inst == (100, 104))
        #expect(result.keep && result.fits && result.hasOwnHit && result.glyphs == 12)
        #expect(result.captureSlot == .max && rec.captureSlot == 4)
        #expect(result.hits == (200, 200) && result.help == (500, 501) && result.pages == (700, 702))
        #expect(rec.hits == (42, 42) && rec.help == (3, 4))

        rec.storeRanges([(10, 14), (4, 6), (2, 3), (5, 7), (0, 0), (9, 11), (1, 2)])
        rec.rebaseRetainedHits([10, 4, 2, 5, 0])
        #expect(rec.hits == (0, 4) && rec.wheel == (0, 2) && rec.overlay == (0, 1))
        #expect(rec.help == (0, 2) && rec.pages == (9, 11) && rec.images == (1, 2))
        rec.rebaseRetainedHits([3, 1, 1, 0, 0], clampingEnds: true)
        #expect(rec.hits == (0, 3) && rec.wheel == (0, 1) && rec.help == (0, 0))
        #expect(rec.pages == (9, 11) && rec.images == (1, 2))
    }

    @Test func everyRangeMaskSupportsIndependentEditsAndCopyOnWrite() {
        for mask in 0...127 {
            var rec = PaintRec()
            var ranges: [(UInt32, UInt32)] = []
            for index in 0..<7 {
                let x = UInt32(index + 1)
                ranges.append(mask & (1 << index) == 0 ? (x, x) : (x, x + 10))
            }
            rec.storeRanges(ranges)
            let expected = UInt8(mask & 0x18 == 0 ? mask : mask | 1)
            #expect(rec.rangeMask == expected)
            let original = rec
            rec.glyphs = .max
            rec.wheel = (.max - 4, .max)
            rec.drop = (1, 6)
            rec.help = (0, 0)
            rec.hits.0 = 0
            #expect(rec.glyphs == .max && rec.wheel == (.max - 4, .max) && rec.drop == (1, 6))
            let copied = [original.hits, original.wheel, original.overlay, original.help,
                          original.drop, original.pages, original.images]
            for i in 0..<7 {
                let wanted: (UInt32, UInt32) = expected & (1 << i) == 0 ? (0, 0) : ranges[i]
                #expect(copied[i] == wanted)
            }
            #expect(original.glyphs == 0 && original.rangeMask == expected)
        }
    }

    @Test func activeTrimKeepsAWorkingTwinAndIdleTrimReleasesIt() {
        var keep = PaintKeep()
        keep.recs = Array(repeating: PaintRec(), count: 200)
        keep.shift = Array(repeating: ShiftRec(), count: 200)
        keep.recs.reserveCapacity(12_000)
        keep.shift.reserveCapacity(12_000)
        keep.prev = Array(repeating: PaintRec(), count: 200)
        keep.prevShift = Array(repeating: ShiftRec(), count: 200)
        let peak = keep.retainedBytes
        keep.trimUnused(liveNodes: 200)
        #expect(keep.retainedBytes < peak / 4)
        #expect(keep.recs.count == 200 && keep.shift.count == 200)
        #expect(keep.prev.isEmpty && keep.prev.capacity >= 200)
        #expect(keep.prevShift.isEmpty && keep.prevShift.capacity >= 200)
        keep.trimUnused(liveNodes: 200, idleRest: true)
        #expect(keep.prev.capacity <= 64 && keep.prevShift.capacity <= 64)
    }

    @MainActor
    @Test func shrinkingARealPaintReclaimsSpareCommandsAndPreservesTheLiveFrame() throws {
        let rt = Runtime(state: 512, viewport: Vec2(256, 128), pixelScale: 1) { count, _ in
            var root: El<Int> = el().sizeFull()
            for i in 0..<count {
                root = root.child(el().key("card-\(i)").size(7, 7)
                    .absolute(x: Float(i % 32) * 8, y: Float(i / 32) * 8)
                    .bg(.white).border(1, .black))
            }
            return root
        }
        rt.setPaintKeepCopies(true)
        func paint(_ time: Double) -> RenderFrame {
            let poses = rt.stepToFrameOutput(at: time)
            return rt.buildRenderFrame(frameOut: poses, now: time, publishHitGeometry: true, fromMountedScene: true)
        }
        _ = paint(0)
        _ = paint(0.1)
        let commands = try #require(rt.paintCommands)
        let peak = commands.boxes.retainedBytes
        #expect(peak > 512 * MemoryLayout<RenderInstance>.stride)
        rt.update { count, tx in count = 3; tx.instant() }
        let small = paint(0.2)
        rt.trimUnused()
        #expect(commands.boxes.retainedBytes < peak / 3)
        #expect(rt.paintStorageBytes > 0)
        #expect(rt.commitGauges.paint.bytes == Int64(rt.paintStorageBytes))
        let next = paint(0.3)
        #expect(next.instances == small.instances && next.marks == small.marks)
        #expect(rt.paintKeepLastKept > 0)
        rt.rest(at: 0.4)
        #expect(rt.paintCommands == nil)
        #expect(rt.commitGauges.paint.bytes == Int64(rt.paintStorageBytes))
        let fresh = paint(0.5)
        #expect(fresh.instances == small.instances && fresh.marks == small.marks)
    }
}

extension RetainedPaintMemoryTests {
    @Test func coldShapePayloadsDoNotBloatChartSegments() {
        if MemoryLayout<Int>.size == 8 {
            #expect(MemoryLayout<Shape.Op>.stride <= 48)
        }
    }
    @Test func quantizedBucketsRespectFloorsThresholdsAndArithmeticBounds() {
        #expect(PaintKeep.twinLimit(0, floor: 8, idle: false) == 8)
        #expect(PaintKeep.twinLimit(6, floor: 8, idle: false) == 8)
        #expect(PaintKeep.twinLimit(7, floor: 8, idle: false) == 64)
        #expect(PaintKeep.twinLimit(32_000, idle: false) == 36_032)
        #expect(PaintKeep.twinLimit(32_000, idle: false, stride: 8) == 65_536)
        #expect(PaintKeep.twinLimit(.max, idle: false, stride: 8) == Int.max / 8)
        #expect(PaintKeep.twinLimit(.max, idle: false) == Int.max)
        var empty: [UInt32] = []
        PaintKeep.reserveTwin(&empty, live: 0)
        #expect(empty.capacity == 0)
        PaintKeep.reserveTwin(&empty, live: 32_000)
        #expect(empty.capacity >= 65_536)
    }

    @Test func reserveTightSmallSpareAndAvoidReallocatingLargeSpare() {
        // 32,000 live => 36,032 quantized slots. A byte array stays below
        // 128 KiB, a UInt64 array qualifies for the 65,536-element bucket.
        var small: [UInt8] = []
        small.reserveCapacity(43_000)
        PaintKeep.trimSpare(&small, live: 32_000, idle: false)
        #expect(small.capacity < 43_000)
        var large: [UInt64] = []
        large.reserveCapacity(54_000)
        PaintKeep.trimSpare(&large, live: 32_000, idle: false)
        #expect(large.capacity >= 54_000)
        PaintKeep.trimSpare(&large, live: 32_000, idle: true)
        #expect(large.capacity <= 64)
    }
}
