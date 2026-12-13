import Foundation
import Testing
@testable import Rune

@Suite struct CpuBootBinTests {
    private typealias V = SIMD4<Float>
    private typealias Bins = CpuBootBin.Bins
    private let red = V(1, 0, 0, 1), blue = V(0, 0, 1, 1)

    private func quad(_ r: V, _ color: V) -> RenderInstance {
        RenderInstance(rect: r, fill: color, params: V(0, KIND_RECT, 0, 1), clip: NO_CLIP)
    }

    private func blur() -> RenderInstance {
        RenderInstance(rect: V(64, 32, 64, 32), fill: V(0.2, 0.2, 0.2, 0.5),
                       params: V(4, KIND_BACKDROP_BLUR, 0, 1), clip: NO_CLIP)
    }

    private func layer() -> RenderInstance {
        .beginLayer(bounds: V(0, 0, 64, 32), clip: NO_CLIP, spec: .init(opacity: 0.5))
    }

    private func sameBins(_ a: Bins, _ b: Bins) {
        #expect(a.bounds == b.bounds)
        #expect(a.within == b.within)
        #expect(a.covered == b.covered)
        #expect(a.quiet == b.quiet)
        #expect(a.culled == b.culled)
        #expect(a.blurs.count == b.blurs.count)
        #expect(a.scope == b.scope)
        #expect(a.layers.count == b.layers.count)
        for (x, y) in zip(a.layers, b.layers) {
            #expect(x.begin == y.begin && x.end == y.end && x.show == y.show)
            #expect(x.bounds == y.bounds && x.hole == y.hole && x.additive == y.additive)
        }
        #expect(a.tileCount == b.tileCount)
        for i in 0..<min(a.tileCount, b.tileCount) { #expect(a.tile(i) == b.tile(i)) }
    }

    @Test func unclosedAndStrayLayerMarkersHideOnlyTheOpenSubtree() throws {
        let a = quad(V(0, 0, 16, 16), red), b = quad(V(32, 16, 16, 16), blue)
        let end = RenderInstance.endLayer()
        let cases = [[a, layer(), b], [a, layer(), layer(), b, end], [end, a, end, b]]
        for (i, instances) in cases.enumerated() {
            let scene = CpuBootScene(instances: instances, size: (64, 32), clear: V(0, 0, 0, 1))
            let bins = Bins.build(for: scene)
            if i != 2 {
                let open = try #require(bins.layers.first)
                #expect(open.show == .hidden)
                #expect(Int(open.end) == instances.count - 1)
            }
            let painter = CpuPainter(threads: 2)
            var target = CpuBootTarget(width: 64, height: 32)
            for run in 0...2 {
                if run == 2 { _ = try CpuBoot.paint(scene, into: &target, threads: 1) }
                else { _ = try painter.paint(scene, into: &target) }
                let left = 8 * target.stride + 8 * 4
                let right = 24 * target.stride + 40 * 4
                #expect(Array(target.pixels[left..<(left + 4)]) == [0, 0, 255, 255])
                let expected: [UInt8] = i == 2 ? [255, 0, 0, 255] : [0, 0, 0, 255]
                #expect(Array(target.pixels[right..<(right + 4)]) == expected)
            }
        }
    }

    @Test func refillAndReuseAfterShrinkingForgetAndEmptyFrames() throws {
        let rich = [quad(V(0, 0, 128, 64), red), blur(), layer(), quad(V(12, 8, 64, 32), blue), .endLayer()]
        let small = [quad(V(2, 2, 20, 10), blue)]
        var bins = Bins(), scratch = CpuBootBin.BinsScratch()
        let painter = CpuPainter(threads: 2)
        var retained = CpuBootTarget(width: 128, height: 64)
        for (i, instances) in [rich, small, [], rich, rich, small, [], small].enumerated() {
            let scene = CpuBootScene(instances: instances, size: (128, 64), clear: V(0, 0, 0, 1))
            bins.refill(for: scene, scratch: &scratch)
            sameBins(bins, Bins.build(for: scene))
            if i == 4 { painter.forget() }
            _ = try painter.paint(scene, into: &retained)
            var full = CpuBootTarget(width: 128, height: 64)
            _ = try CpuBoot.paint(scene, into: &full, threads: 1)
            #expect(retained.pixels.elementsEqual(full.pixels))
        }
    }

    @Test func parallelBinningAndDamageMatchSequentialOnPartialTiles() {
        var instances = [
            quad(V(0, 0, 270, 140), V(0.1, 0.1, 0.12, 1)),
            quad(V(256, 128, 64, 32), V(0.2, 0.3, 0.4, 1))
        ]
        for i in 0..<5_300 {
            if i == 1100 { instances.append(blur()); continue }
            if i == 1500 { instances.append(quad(V(128, 64, 64, 32), blue)); continue }
            let r = V(Float(i * 37 % 250), Float(i * 53 % 126), 8, 6)
            instances.append(quad(r, i % 2 == 0 ? red : blue))
        }
        instances.append(.beginLayer(bounds: V(10, 10, 200, 100), clip: V(10, 10, 210, 110)))
        instances.append(quad(V(20, 20, 80, 40), red))
        instances.append(.endLayer())
        let scene = CpuBootScene(instances: instances, size: (270, 140), clear: V(0, 0, 0, 1))
        var bins = Bins(), scratch = CpuBootBin.BinsScratch(), atlas = CpuBootAtlasDamage()
        let serial = Bins.build(for: scene)
        let parallel = CpuBootSpawnExec(4)
        bins.refill(for: scene, scratch: &scratch, cache: CpuLayerCache(), wide: parallel, atlas: &atlas)
        sameBins(bins, serial)
        #expect(bins.totalBinned >= CpuBootParallel.binnedThreshold)
        var a = [CpuBootDamage.InstanceHash](), b = a
        CpuBootDamage.hashes(scene, bins: serial, atlas: &atlas, into: &a)
        CpuBootDamage.hashes(scene, bins: bins, atlas: &atlas, into: &b, exec: parallel)
        #expect(a.elementsEqual(b))
        var ta: [UInt64] = [], tb: [UInt64] = []
        CpuBootDamage.tileHashes(scene, bins: serial, each: a, into: &ta, exec: CpuBootSpawnExec(1))
        CpuBootDamage.tileHashes(scene, bins: bins, each: b, into: &tb, exec: parallel)
        #expect(ta == tb)
    }

    @Test func emptyInvertedAndSubpixelClips() throws {
        let bounds = V(0, 0, 64, 64), body = quad(bounds, red)
        var instances: [RenderInstance] = []
        for clip in [V(10.4, 20.4, 10.4, 20.4), V(10.4, 20.6, 10.4, 50), V(10.6, 20.4, 10.4, 50)] {
            var clipped = body
            clipped.clip = clip
            #expect(clipped.pixelBounds(width: 64, height: 64) == .zero)
            instances.append(clipped)
            let flat = RenderInstance.beginLayer(bounds: bounds, clip: clip)
            var rounded = flat, cached = flat
            rounded.roundClipCorners(V(repeating: 6))
            cached.params.w = 1
            cached.radii = packU64ToFloat4(77)
            cached.uv = packU64ToFloat4(3)
            let translucent = RenderInstance.beginLayer(bounds: bounds, clip: clip, spec: .init(opacity: 0.5))
            let turned = flat.turned(angle: .pi / 2, pivot: SIMD2(32, 32))
            for marker in [translucent, rounded, turned, cached, flat] {
                instances += [marker, body, .endLayer()]
            }
        }
        let scene = CpuBootScene(instances: instances, size: (64, 64), clear: .zero)
        let bins = Bins.build(for: scene)
        #expect(bins.layers.count == 15)
        #expect(bins.layers.allSatisfy { $0.show == .hidden && $0.bounds == .zero })
        var target = CpuBootTarget(width: 64, height: 64)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        #expect(target.pixels.allSatisfy { $0 == 0 })
        var subpixel = body
        subpixel.clip = V(10.4, 20.4, 10.6, 20.6)
        let b = subpixel.pixelBounds(width: 64, height: 64)
        #expect(b.z > b.x && b.w > b.y)
        let positive = CpuBootScene(instances: [subpixel], size: (64, 64), clear: .zero)
        _ = try CpuBoot.paint(positive, into: &target, threads: 1)
        let at = 20 * target.stride + 10 * 4
        #expect(target.pixels[at + 2] > 0 && target.pixels[at + 3] > 0)
    }
}
