import Foundation
import Testing
@testable import Rune

@Suite("Retained CPU worker scratch")
struct CpuScratchPoolTests {
    private final class Slots: @unchecked Sendable {
        private let lock = NSLock()
        private var slots: [Int] = []
        func record(_ slot: Int) {
            lock.lock()
            slots.append(slot)
            lock.unlock()
        }
        func drain() -> [Int] {
            lock.lock()
            defer { lock.unlock() }
            defer { slots.removeAll() }
            return slots.sorted()
        }
    }

    @Test func indexedDispatchIncludesTheCallerAndNestedDispatchRunsInline() {
        let pool = CpuBootPool(threads: 4)
        let slots = Slots(), nested = Slots()
        for extra in [0, 1, 2, 9, -1, 3] {
            pool.runIndexed(extra: extra) { slot in
                slots.record(slot)
                if extra > 0 {
                    pool.runIndexed(extra: 2) { nested.record($0) }
                }
            }
            let count = min(pool.threads, max(1, extra + 1))
            #expect(slots.drain() == Array(0..<count))
            #expect(nested.drain() == Array(repeating: 0, count: extra > 0 ? count : 0))
        }
    }

    private func nestedScene(_ color: SIMD4<Float>) -> CpuBootScene {
        let rect: SIMD4<Float> = [0, 0, 512, 256]
        var spec = LayerSpec()
        spec.opacity = 0.8
        let begin = RenderInstance.beginLayer(bounds: rect, clip: NO_CLIP, spec: spec)
        let fill = RenderInstance(rect: rect, fill: color, params: [0, KIND_RECT, 0, 1], clip: NO_CLIP)
        return CpuBootScene(instances: [begin, begin, begin, fill, .endLayer(), .endLayer(), .endLayer()],
                            size: (512, 256))
    }

    @Test func persistentWorkersBoundLayersAndRestWithoutChangingPixels() throws {
        let painter = CpuPainter(threads: 3)
        var target = CpuBootTarget(width: 512, height: 256)
        let first = nestedScene([1, 0, 0, 1]), second = nestedScene([0, 1, 0, 1])
        _ = try painter.paint(first, into: &target)
        let initial = painter.scratchStats
        #expect(initial.slots >= 1 && initial.slots <= 3)
        #expect(initial.populated == initial.slots)
        #expect(initial.misses == initial.slots)
        #expect(initial.layers > 0 && initial.layers <= initial.slots * 2)
        #expect(initial.retainedBytes > 0)
        _ = try painter.paint(second, into: &target)
        let hot = painter.scratchStats
        #expect(hot.hits >= initial.populated)
        #expect(hot.misses == initial.misses)
        var fresh = CpuBootTarget(width: 512, height: 256)
        _ = try CpuBoot.paint(second, into: &fresh)
        #expect(fresh.pixels == target.pixels)
        painter.trimUnused()
        let trimmed = painter.scratchStats
        #expect(trimmed.layers <= trimmed.slots)
        #expect(trimmed.retainedBytes < hot.retainedBytes)
        painter.giveBack()
        let rest = painter.scratchStats
        #if DEBUG
        #expect(painter.retainedBins == nil)
        #endif
        #expect(rest.retainedBytes == 0)
        #expect(rest.populated == rest.slots)
        let repeated = try painter.paint(second, into: &target)
        #expect(repeated.dirtyTiles == 0)
        _ = try painter.paint(first, into: &target)
        _ = try CpuBoot.paint(first, into: &fresh)
        #expect(fresh.pixels == target.pixels)
        painter.giveBack(all: true)
        #expect(painter.scratchStats.retainedBytes == 0)
        #expect(painter.scratchStats.populated == 0)
        let restored = try painter.paint(first, into: &target)
        #expect(restored.dirtyTiles == restored.tiles)
        #expect(fresh.pixels == target.pixels)
    }
}
