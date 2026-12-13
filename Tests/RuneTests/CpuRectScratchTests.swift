import Testing
@testable import Rune

@Suite("CPU damage rectangle scratch")
struct CpuRectScratchTests {
    private let size = (512, 256)
    private let checker: [UInt32] = (0..<64).compactMap { n in
        (n / 8 + n % 8).isMultiple(of: 2) ? UInt32(n) : nil
    }

    @Test func commonRowsStayInlineAndSpillCapacityExpiresWhenIdle() {
        var storage = CpuBootDamage.RectScratch()
        func paint(_ tiles: [UInt32]) -> [[UInt32]] {
            CpuBootDamage.rects(dirtyTiles: tiles, cols: 8, size: size, maxRects: 8, scratch: &storage)
        }
        #expect(paint([]).isEmpty)
        let pair: [UInt32] = [0, 1, 8, 9, 18, 26]
        #expect(paint(pair) == [[0, 0, 128, 64], [128, 64, 192, 128]])
        #expect(storage.capacity == 0)
        let first = paint(checker)
        let peak = storage.capacity
        #expect(first.count == 8)
        #expect(peak >= checker.count)
        #expect(paint(checker) == first)
        #expect(storage.capacity == peak)
        storage.trimUnused()
        #expect(storage.capacity >= checker.count)
        #expect(paint(pair).count == 2)
        storage.trimUnused()
        #expect(storage.capacity == 0)
    }

    // Deliberately search every pair on every merge. Production keeps nearest
    // candidates across swaps and must make the same choice when costs tie.
    private func merge(_ boxes: inout [[UInt32]], limit: Int) {
        func area(_ box: [UInt32]) -> Int {
            Int(box[2] - box[0]) * Int(box[3] - box[1])
        }
        func enclosing(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
            [min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3])]
        }
        while boxes.count > limit {
            var best = (a: 0, b: 1, cost: Int.max)
            for a in boxes.indices {
                for b in (a + 1)..<boxes.count {
                    let cost = max(0, area(enclosing(boxes[a], boxes[b])) - area(boxes[a]) - area(boxes[b]))
                    if cost < best.cost { best = (a, b, cost) }
                }
            }
            boxes[best.a] = enclosing(boxes[best.a], boxes[best.b])
            boxes.swapAt(best.b, boxes.count - 1)
            boxes.removeLast()
        }
    }

    @Test func spillsAndAddedScrollRegionsMatchExhaustiveMerges() {
        var storage = CpuBootDamage.RectScratch()
        let eight: [UInt32] = (0..<8).map { UInt32($0 * 9) }
        let nine: [UInt32] = [0, 2, 4, 6, 9, 11, 13, 15, 16]
        for limit in [8, 3, 1, 12] {
            for tiles in [eight, nine, checker, [], [0]] {
                var expected = tiles.map { tile -> [UInt32] in
                    let x = tile % 8 * 64, y = tile / 8 * 32
                    return [x, y, x + 64, y + 32]
                }
                merge(&expected, limit: limit)
                var actual = CpuBootDamage.rects(dirtyTiles: tiles, cols: 8, size: size,
                                                 maxRects: limit, scratch: &storage)
                #expect(actual == expected)
                let extra: [UInt32] = [32, 16, 160, 112]
                expected.append(extra)
                merge(&expected, limit: limit)
                CpuBootDamage.add(extra, to: &actual, maxRects: limit)
                #expect(actual == expected)
            }
        }
    }

    @Test func localRehashNeedsOnlyTheStoredFlatBoundsAndColors() {
        func rect(_ r: SIMD4<Float>, _ c: SIMD4<Float>) -> RenderInstance {
            .init(rect: r, fill: c, params: [0, KIND_RECT, 0, 1], clip: NO_CLIP)
        }
        let scene = CpuBootScene(instances: [
            rect([0, 0, 256, 128], [0.1, 0.2, 0.3, 1]),
            rect([0, 0, 128, 64], [0.8, 0.2, 0.1, 1]),
            rect([16, 16, 24, 24], [0.2, 0.9, 0.4, 0.5]),
        ], size: (256, 128))
        let bins = CpuBootBin.Bins.build(for: scene)
        var atlas = CpuBootAtlasDamage()
        var each = [CpuBootDamage.InstanceHash]()
        var full = [UInt64]()
        CpuBootDamage.hashes(scene, bins: bins, atlas: &atlas, into: &each)
        CpuBootDamage.tileHashes(scene, bins: bins, each: each, into: &full, exec: CpuBootSpawnExec(1))
        #expect(full.count == 16)
        for tile in full.indices {
            #expect(CpuBootDamage.rehashTile(scene: scene, bins: bins, each: each, tile: tile) == full[tile])
        }
    }
}
