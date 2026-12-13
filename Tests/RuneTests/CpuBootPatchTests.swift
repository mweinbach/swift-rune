import Testing
@testable import Rune

@Suite("Bounded CPU tile edits")
struct CpuBootPatchTests {
    private let blue: SIMD4<Float> = [0.05, 0.2, 0.8, 1]

    private func rect(_ bounds: SIMD4<Float>, _ fill: SIMD4<Float>) -> RenderInstance {
        RenderInstance(rect: bounds, fill: fill, params: [0, KIND_RECT, 0, 1], clip: NO_CLIP)
    }

    @discardableResult
    private func check(_ scene: CpuBootScene, _ painter: CpuPainter, _ target: inout CpuBootTarget,
                       patch: Bool, sourceLocation: SourceLocation = #_sourceLocation) throws -> CpuBootPainted {
        let painted = try painter.paint(scene, into: &target)
        var fresh = CpuBootTarget(width: scene.size.0, height: scene.size.1)
        _ = try CpuBoot.paint(scene, into: &fresh, threads: 1)
        #expect(target.pixels.elementsEqual(fresh.pixels), sourceLocation: sourceLocation)
        if patch { #expect(painted.report.binned == 0, sourceLocation: sourceLocation) }
        #if DEBUG
        let expected = CpuBootBin.Bins.build(for: scene)
        let retained = try #require(painter.retainedBins, sourceLocation: sourceLocation)
        #expect(retained.start == expected.start, sourceLocation: sourceLocation)
        #expect(retained.index == expected.index, sourceLocation: sourceLocation)
        #expect(retained.bounds == expected.bounds, sourceLocation: sourceLocation)
        #expect(retained.covered == expected.covered, sourceLocation: sourceLocation)
        #expect(retained.culled == expected.culled, sourceLocation: sourceLocation)
        #expect((painter.lastPatchCount > 0) == patch, sourceLocation: sourceLocation)
        #endif
        return painted
    }

    @Test func barsCrossTileBoundariesAndHideWithoutRebinning() throws {
        let painter = CpuPainter(threads: 2)
        var target = CpuBootTarget(width: 321, height: 151)
        for step in [0, 1, 2, 3, 4, 5, 4, 5, 4, 5] {
            var instances: [RenderInstance] = []
            for bar in 0..<48 {
                let x = 5 + Float(bar) * 6
                let h = Float((bar * 19 + step * 13) % 130)
                instances.append(rect([x, 144 - h, 4, h], blue))
                instances.append(h > 90 ? rect([x, 144 - h, 4, h - 90], [0.9, 0.2, 0, 1])
                                         : rect(.zero, .zero))
            }
            try check(CpuBootScene(instances: instances, size: (321, 151)), painter, &target,
                      patch: step > 0)
        }
    }

    @Test func independentGlyphImageAndCulledMovementsKeepPainterOrder() throws {
        let painter = CpuPainter(threads: 2)
        var target = CpuBootTarget(width: 259, height: 96)
        let sample = CpuBootImage(width: 1, data: [255, 128, 0, 255])
        let glyph = [UInt8](repeating: 137, count: 8 * 8)
        for (step, x) in [Float(20), 60, 65, 135, 176, 248, 32].enumerated() {
            let fixed = rect([64, 0, 64, 96], blue)
            var image = rect([x, 4, 23, 23], [1, 1, 1, 1])
            image.params.y = KIND_IMAGE
            image.uv = [0, 0, 1, 1]
            var mask = rect([252 - x, 35, 8, 8], [0, 1, 0, 1])
            mask.params.y = KIND_GLYPH
            mask.uv = [0, 0, 8, 8]
            let moved = rect([x, 67, 17, 22], [0.8, 0.05, 0.1, 0.9])
            let scene = CpuBootScene(instances: [image, moved, fixed, mask], glyphPages: [glyph],
                                     glyphPageWidth: 8, glyphPageHeight: 8, images: [sample], size: (259, 96))
            try check(scene, painter, &target, patch: step > 0)
        }
    }

    @Test func opacityLayerPartialEdgeTileAndClearChangesTakeTheFullPlanner() throws {
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 259, height: 96)
        let size = (259, 96)
        let under = rect([250, 12, 9, 31], blue)
        var cover = rect([256, 0, 3, 32], [1, 0, 0, 1])
        let first = CpuBootScene(instances: [under, cover], size: size)
        try check(first, painter, &target, patch: false)
        #if DEBUG
        #expect(painter.retainedBins?.covered[4] == true)
        #endif
        cover.fill *= 0.75
        try check(CpuBootScene(instances: [under, cover], size: size), painter, &target, patch: false)
        let marker = RenderInstance.beginLayer(bounds: [0, 0, 259, 96], clip: NO_CLIP)
        var layered = CpuBootScene(instances: [marker, under, .endLayer()], size: size)
        try check(layered, painter, &target, patch: false)
        layered.instances[1].rect.x -= 23
        try check(layered, painter, &target, patch: false)
        layered.clear = [0.3, 0.1, 0.3, 1]
        try check(layered, painter, &target, patch: false)
    }

    @Test func widespreadMovementAndLargeTileEditsDeclineBeforeMutating() throws {
        let width = 17 * 64, height = 9 * 32
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: width, height: height)
        var scene = CpuBootScene(instances: [rect([0, 0, Float(width), Float(height)], [0, 0.3, 0.4, 0.6])],
                                 size: (width, height))
        try check(scene, painter, &target, patch: false)
        scene.instances[0].rect.x += 1
        try check(scene, painter, &target, patch: false)
        let small = rect([0, 0, 7, 5], blue)
        scene.instances = Array(repeating: small, count: CpuBootPatch.limit + 1)
        try check(scene, painter, &target, patch: false)
        for n in scene.instances.indices { scene.instances[n].rect.y += 1 }
        try check(scene, painter, &target, patch: false)
    }
}
