import Testing
import RuneRef
@testable import Rune

@Suite struct InlineCutoutTests {
    private typealias V = SIMD4<Float>

    private func markers(_ mode: Int) -> [RenderInstance] {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(140, 100), pixelScale: 2) { _, _ in
            var item: El<Void> = el().absolute(x: 10, y: 12).size(100, 60).clipRounded(8).bg(.white)
            if mode > 0 {
                item = item.cutoutCircle(Vec2(0, 30), inner: 5, outer: 6)
                    .cutoutCircles([(Vec2(100, 30), 7, 8), (Vec2(.nan, 10), 1, 3), (Vec2(0, 0), 3, .infinity)])
            }
            if mode == 2 { item = item.cutoutCircle(Vec2(50, 30), inner: 3, outer: 4) }
            if mode == 3 { item = item.cutoutCircles([(Vec2(15, 10), -1, 0.25), (Vec2(7, 8), 3, 1)]) }
            return el().size(140, 100).child(item)
        }
        return runtime.renderFrame(at: 0).instances.filter { $0.params.y == KIND_LAYER && $0.radii.w > 0 }
    }

    @Test func holeOrderRoundedClipsAndReplacement() throws {
        #expect(markers(0).isEmpty)
        let pair = markers(1)
        try #require(pair.count == 2)
        #expect(pair[0].fade.w != 0)
        #expect(pair[0].radii == V(20, 84, 10, 12))
        #expect(pair[1].clip == NO_CLIP && pair[1].fade == .zero)
        #expect(pair[1].radii == V(220, 84, 14, 16))
        let replaced = markers(2)
        try #require(replaced.count == 1)
        #expect(replaced[0].radii == V(120, 84, 6, 8))
        let appended = markers(3)
        try #require(appended.count == 4)
        #expect(appended[2].radii == V(50, 44, 0, 0.5))
        #expect(appended[3].radii == V(34, 40, 6, 6))
    }

    private func chain(image: Bool = false) -> [RenderInstance] {
        let bounds = V(0, 0, 64, 48)
        var outer = RenderInstance.beginLayer(bounds: bounds, clip: V(3, 1, 61, 46))
        outer.radii = V(10, 12, 4, 6)
        outer.roundClip(6)
        var inner = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP)
        inner.radii = V(41, 30, 3, 6)
        var leaf = RenderInstance(rect: bounds, fill: V(0.3, 0.6, 0.9, 0.85),
                                  params: V(0, KIND_RECT, 0, 1), clip: V(4, 4, 60, 43))
        if image {
            leaf.params = V(0, KIND_IMAGE, 0, 0)
            leaf.uv = V(0, 0, 1, 1)
            leaf.fill = V(repeating: 1)
        }
        return [outer, inner, leaf, .endLayer(), .endLayer()]
    }

    @Test func uniformABIAndIndependentBarriers() throws {
        #expect(MemoryLayout<InlineCutoutUniforms>.stride == 112)
        let stream = chain(image: true)
        let bounds = V(0, 0, 64, 48)
        var scopes = [LayerPlanScope(begin: 0, end: 4, edges: bounds, vis: bounds,
                                     clip: stream[0].clip, fade: stream[0].fade, hole: stream[0].radii),
                      LayerPlanScope(begin: 1, end: 3, parent: 0, edges: bounds, vis: bounds, hole: stream[1].radii)]
        var output: [InlineCutoutDraw] = []
        detectInlineCutouts(&scopes, instances: stream, out: &output)
        #expect(scopes.map(\.inlineCutout) == [.root(0), .child])
        let draw = try #require(output.first)
        #expect(draw.leafInstance == 2 && draw.leafIsImage && draw.holeCount == 2)
        let u = draw.toUniforms()
        #expect(u.holeMeta == SIMD4<UInt32>(2, 0, 0, 0))
        #expect(u.holes[0] == stream[0].radii && u.holes[1] == stream[1].radii)
        #expect(u.holes[2] == .zero && u.holes[3] == .zero)
        detectInlineCutouts(&scopes, instances: stream, surfacePositions: [2], out: &output)
        #expect(output.isEmpty && scopes.allSatisfy { $0.inlineCutout == .none })
        detectInlineCutouts(&scopes, instances: stream, excluding: [1], out: &output)
        #expect(output.isEmpty)
        scopes[1].shader = true
        detectInlineCutouts(&scopes, instances: stream, out: &output)
        #expect(output.isEmpty)
    }

    @Test(arguments: [false, true]) func maskProductAndRepaintHash(image: Bool) throws {
        var stream = chain(image: image)
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 64, height: 48)
        let page = CpuBootImage(width: 1, height: 1, data: [29, 211, 83, 247])
        for n in 0...3 {
            switch n {
            case 1: stream[1].radii.x += 13
            case 2: stream[2].fill.w = 0.4
            case 3: stream[0].radii.x += 19
            default: break
            }
            let scene = CpuBootScene(instances: stream, images: [page], size: (64, 48), clear: .zero)
            let painted = try painter.paint(scene, into: &target)
            #expect(painted.report.inlineCutoutLayers == 1 && painted.report.isolatedLayers == 0)
            #expect(painted.dirtyTiles > 0)
            // Add an invisible second child. Both layers must now render in
            // isolation, and the extra half-float round trips allow one byte.
            var isolated = scene
            isolated.instances.insert(RenderInstance(rect: V(1, 1, 1, 1), fill: .zero,
                                                     params: V(0, KIND_RECT, 0, 1), clip: NO_CLIP), at: 3)
            var reference = CpuBootTarget(width: 64, height: 48)
            let report = try CpuBoot.paint(isolated, into: &reference, threads: 1)
            #expect(report.inlineCutoutLayers == 0 && report.isolatedLayers == 2)
            let error = zip(target.pixels, reference.pixels).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            #expect(error <= 1)
            let unchanged = try painter.paint(scene, into: &target)
            #expect(unchanged.dirtyTiles == 0 && unchanged.report.inlineCutoutLayers == 1)
        }
    }
}

#if canImport(Metal) || canImport(CRuneOffscreenGL)
extension InlineCutoutTests {
    @MainActor @Test(arguments: [false, true])
    func hardwareFusesNestedHolesWithTheVisibleLeaf(image: Bool) throws {
        let renderer = try OffscreenGPURenderer()
        let reference = try OffscreenGPURenderer()
        let base = RGBA8Atlas(width: 1, height: 1, texels: [255, 0, 0, 255])
        let page = RGBA8Atlas(width: 1, height: 1, texels: [29, 211, 83, 247])
        var stream = chain(image: image)
        if image { stream[2].params.x = 1 }
        for n in 0...2 {
            if n == 1 { stream[1].radii.x -= 5 }
            if n == 2 { stream[0].radii.y += 7 }
            var scene = RenderFrame(width: 64, height: 48, srgbBlend: true, images: base, imagePages: [base, page], instances: stream)
            let fused = try renderer.renderOffscreen(scene)
            #expect(renderer.layerEncodePasses() == 0)
            #expect(fused.pixel(x: 10, y: 12 + (n == 2 ? 7 : 0)).y == 0)
            #expect(fused.pixel(x: n == 0 ? 41 : 36, y: 30).y == 0)
            #expect(fused.pixel(x: 24, y: 17).y >= 118)
            scene.instances.insert(RenderInstance(rect: V(1, 1, 1, 1), fill: .zero,
                                                  params: V(0, KIND_RECT, 0, 1), clip: NO_CLIP), at: 3)
            let isolated = try reference.renderOffscreen(scene)
            // A later edit to the outer hole can composite a retained
            // inner raster directly without encoding another pass.
            if n == 0 { #expect(reference.layerEncodePasses() > 0) }
            #expect(renderer.layerStats().targets == 0)
            let largest = zip(fused.rgba, isolated.rgba).map { abs(Int($0) - Int($1)) }.max() ?? 0
            #expect(largest <= 2)
        }
    }
}
#endif
