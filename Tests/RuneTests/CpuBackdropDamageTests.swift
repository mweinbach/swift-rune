import Testing
@testable import Rune

@Suite("CPU backdrop damage")
struct CpuBackdropDamageTests {
    private typealias Quad = SIMD4<Float>

    private func rect(_ r: Quad, _ fill: Quad) -> RenderInstance {
        RenderInstance(rect: r, fill: fill, params: [0, KIND_RECT, 0, 1], clip: NO_CLIP)
    }

    private func blur(_ r: Quad, _ sigma: Float = 6) -> RenderInstance {
        RenderInstance(rect: r, radii: .init(repeating: 6), fill: [0, 0, 0, 0.92],
                       params: [sigma, KIND_BACKDROP_BLUR, 0, 1], clip: NO_CLIP)
    }

    private func check(_ target: CpuBootTarget, _ scene: CpuBootScene,
                       sourceLocation: SourceLocation = #_sourceLocation) throws {
        var reference = CpuBootTarget(width: scene.size.0, height: scene.size.1)
        _ = try CpuBoot.paint(scene, into: &reference, threads: 1)
        let identical = target.pixels == reference.pixels
        #expect(identical, sourceLocation: sourceLocation)
    }

    @Test("Reverse propagation reaches the whole connected chain while leaving a separate panel alone")
    func reverseChain() {
        let panels = [blur([8, 4, 96, 24]), blur([100, 4, 96, 24]),
                      blur([192, 4, 96, 24]), blur([408, 4, 80, 24])]
        let bins = CpuBootBin.Bins.build(for: .init(instances: panels, size: (512, 32)))
        var mask = [Bool](repeating: false, count: 8)
        CpuPainter.propagateBlurDamage(bins, dirty: &mask)
        #expect(!mask.contains(true))
        mask[4] = true
        CpuPainter.propagateBlurDamage(bins, dirty: &mask)
        #expect(mask == [true, true, true, true, true, false, false, false])
    }

    @Test("Forward, reverse and recolor changes never blur previous post-composition pixels")
    func overlappingPanels() throws {
        let painter = CpuPainter(threads: 2)
        var target = CpuBootTarget(width: 512, height: 64)
        var checkerboard = [RenderInstance]()
        for y in 0..<8 {
            for x in 0..<64 {
                let fill: Quad = (x + y).isMultiple(of: 2) ? [0.88, 0.14, 0.12, 1] : [0.1, 0.78, 0.86, 1]
                checkerboard.append(rect([Float(x * 8), Float(y * 8), 8, 8], fill))
            }
        }
        var panels = [RenderInstance]()
        for (i, x) in [8, 100, 192, 408].enumerated() {
            let bounds: Quad = [Float(x), 8, i == 3 ? 80 : 96, 48]
            let tint: Quad = i.isMultiple(of: 2) ? [0.35, 0.08, 0.05, 0.45] : [0.05, 0.32, 0.1, 0.45]
            panels += [blur(bounds), rect(bounds, tint)]
        }
        var badges = [rect([10, 14, 20, 20], [1, 1, 0, 1]),
                      rect([142, 18, 18, 18], [0.2, 0.2, 0.9, 1]),
                      rect([272, 16, 20, 20], [0.9, 0.1, 0.85, 1])]
        for step in 0...6 {
            switch step {
            case 1: badges[2].fill = [0.05, 0.95, 0.15, 1]
            case 2: badges[0].fill = [0.05, 0.15, 0.98, 1]
            case 3: badges[1].fill = [1, 1, 1, 1]
            case 4: badges[2].rect.x += 6
            case 5: badges.append(rect([2, 2, 14, 14], [1, 1, 1, 1]))
            case 6: badges.removeLast()
            default: break
            }
            let scene = CpuBootScene(instances: checkerboard + badges + panels, size: (512, 64))
            let result = try painter.paint(scene, into: &target)
            if step > 0 {
                #expect(result.dirtyTiles == 10)
                // A move confined to one tile also uses the local patch.
                // Inserting or deleting the badge still needs fresh bins.
                #expect((result.report.binned == 0) == (step <= 4))
            }
            try check(target, scene)
        }
    }

    @Test("Blur regions aligned to a tile boundary use half-open extents")
    func tileBoundary() throws {
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 256, height: 64)
        for step in 0...2 {
            let badge = rect([12, 8, 16, 20], step.isMultiple(of: 2) ? [1, 0, 0, 1] : [0, 1, 0, 1])
            let scene = CpuBootScene(instances: [badge, blur([12, 4, 54, 40], 4),
                                                  blur([78, 4, 66, 40], 4)], size: (256, 64))
            let result = try painter.paint(scene, into: &target)
            if step > 0 { #expect(result.dirtyTiles == 6) }
            try check(target, scene)
        }
    }

    @Test("Dense localized updates may use workers even when few tiles change")
    func workSizing() {
        let translucent = rect([2, 2, 200, 20], [0.1, 0.2, 0.3, 0.5])
        let sparse = CpuBootBin.Bins.build(for: .init(instances: [translucent], size: (256, 64)))
        let dense = CpuBootBin.Bins.build(for: .init(instances: .init(repeating: translucent, count: 600),
                                                     size: (256, 64)))
        let touched: [UInt32] = [0, 1, 2, 3]
        #expect(CpuPainter.rasterExtraThreads(8, dirty: touched, bins: sparse) == 0)
        #expect(CpuPainter.rasterExtraThreads(8, dirty: touched, bins: dense) == 3)
        #expect(CpuPainter.rasterExtraThreads(8, dirty: [0], bins: dense) == 0)
        #expect(CpuPainter.rasterExtraThreads(1, dirty: touched, bins: dense) == 0)
    }

    @Test("Replaced or stale backing storage forces a complete repaint")
    func retainedStorage() throws {
        let painter = CpuPainter(threads: 1)
        let first = CpuBootScene(instances: [rect([8, 12, 32, 32], [1, 0, 0, 1])], size: (128, 64))
        let second = CpuBootScene(instances: [rect([8, 12, 32, 32], [0, 1, 0, 1])], size: (128, 64))
        var target = CpuBootTarget(width: 128, height: 64)
        _ = try painter.paint(first, into: &target)
        var older = target
        _ = try painter.paint(second, into: &target)
        let stale = try painter.paint(second, into: &older)
        #expect(stale.dirtyTiles == stale.tiles)
        try check(older, second)
        let unchanged = try painter.paint(second, into: &older)
        #expect(unchanged.dirtyTiles == 0)
        older.pixels[0] = 200
        let invalidated = try painter.paint(second, into: &older)
        #expect(invalidated.dirtyTiles == invalidated.tiles)
        try check(older, second)
        var fresh = CpuBootTarget(width: 128, height: 64)
        let replaced = try painter.paint(second, into: &fresh)
        #expect(replaced.dirtyTiles == replaced.tiles)
        try check(fresh, second)
    }
}
