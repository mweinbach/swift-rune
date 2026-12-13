import Testing
@testable import Rune

@Suite struct CpuImageStampTests {
    private typealias V = SIMD4<Float>

    private func image(_ x: Int, width: Int = 1) -> RenderInstance {
        RenderInstance(rect: V(2, 2, 16, 16), fill: V(repeating: 1), params: V(0, KIND_IMAGE, 0, 1),
                       uv: V(Float(x), 0, Float(width), 1), clip: NO_CLIP)
    }

    @Test func stableAndLocallyEditedCropsCarryNoUnrelatedUploadDebt() throws {
        let page = CpuBootImage(width: 4, height: 1, data: Array(repeating: 255, count: 16), dirty: (0, 1))
        var scene = CpuBootScene(instances: [image(0, width: 2)], images: [page], size: (80, 32))
        scene.imageRevisions = [12]
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 80, height: 32)
        _ = try painter.paint(scene, into: &target)
        #expect(painter.imageStampStats().bytesHashed == 8)
        #expect(painter.imageStampStats().cacheMisses == 1)
        painter.resetImageStampStats()
        #expect(try painter.paint(scene, into: &target).dirtyTiles == 0)
        #expect(painter.imageStampStats().bytesHashed == 0)
        scene.instances[0].rect.x += 1
        _ = try painter.paint(scene, into: &target)
        #expect(painter.imageStampStats().cacheHits > 0)
        #expect(painter.imageStampStats().bytesHashed == 0)
        scene.images[0].data[12] = 0
        scene.imageRevisions = [13]
        scene.imagePatches = [ImageAtlasPatch(fromRevision: 12, edges: SIMD4(3, 0, 4, 1))]
        #expect(try painter.paint(scene, into: &target).dirtyTiles == 0)
        #expect(painter.imageStampStats().bytesHashed == 0)
        scene.images[0].data[0] = 0
        scene.imageRevisions = [14]
        scene.imagePatches = [ImageAtlasPatch(fromRevision: 13, edges: SIMD4(0, 0, 1, 1))]
        #expect(try painter.paint(scene, into: &target).dirtyTiles == 1)
        #expect(painter.imageStampStats().bytesHashed == 8)
        #expect(scene.images[0].dirty?.1 == 1)
        _ = painter.giveBack(all: true)
        #expect(painter.imageStampStats().cachedEntries == 0)
    }

    @Test func boundedDigestsRetireColdEntriesAndSupersededPages() {
        var atlas = CpuBootAtlasDamage()
        let page = CpuBootImage(width: 800, height: 1, data: (0..<3200).map { UInt8(truncatingIfNeeded: $0) })
        var scene = CpuBootScene(instances: [], images: [page], size: (32, 32))
        _ = atlas.update(scene)
        for i in 0..<600 { _ = atlas.sample(image(i)) }
        #expect(atlas.imageStats.cachedEntries == 512)
        #expect(atlas.imageStats.bytesHashed == 600 * 4)
        for _ in 0..<5 {
            _ = atlas.update(scene)
            _ = atlas.sample(image(599))
        }
        atlas.trimImageStamps()
        #expect(atlas.imageStats.cachedEntries == 1)
        scene.images[0].data[2396] ^= 0xff
        _ = atlas.update(scene)
        #expect(atlas.imageStats.cachedEntries == 0)
    }
}
