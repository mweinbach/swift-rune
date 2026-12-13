#if canImport(Metal) || canImport(CRuneOffscreenGL)
import Foundation
import Testing
@testable import Rune

@Suite("Retained tile GPU readback")
@MainActor
struct LayerTileGPUTests {
    typealias Box = SIMD4<Float>

    private func marker(_ rect: Box, node: UInt64 = 1, signature: UInt64 = 2) -> RenderInstance {
        var item = RenderInstance.beginLayer(bounds: rect, clip: NO_CLIP)
        item.params.w = 1
        item.radii = packU64ToFloat4(node)
        item.uv = packU64ToFloat4(signature)
        return item
    }

    private func sheet(_ offset: Float, cached: Bool, tracker: ResidentLayerTracker?,
                       height: Float = 8000, node: UInt64 = 1) -> RenderFrame {
        let y = -offset
        let bounds = Box(-1, y - 1, 602, height + 2)
        var parent = cached ? marker(bounds, node: node) : .beginLayer(bounds: bounds, clip: NO_CLIP)
        parent.fill.w = 0.8
        parent.clip = Box(0, 0, 600, 600)
        parent.roundClip(14)
        var items: [RenderInstance] = [parent]
        func paint(_ rect: Box, _ color: Box) {
            items.append(RenderInstance(rect: rect, fill: color, params: Box(0, KIND_RECT, 0, 1)))
        }
        paint(Box(0, y, 600, height), Box(0.2, 0.3, 0.4, 1))
        for index in 0..<Int(height / 512) {
            let seam = Float(index * 512) + y - 1
            paint(Box(480, seam - 64, 90, 100), Box(0.6, 0.1, 0.2, 0.6))
            paint(Box(56, seam + 24, 111, 110), Box(0, 1, 0, 1))
            paint(Box(126, seam + 20, 240, 130), Box(0, 0, 0.5, 0.5))
            items.append(RenderInstance(rect: Box(496, seam - 8, 18, 16),
                fill: Box(0, 0, 0, 0.45), params: Box(0, KIND_SHADOW, 8, 1)))
            items.append(.beginLayer(bounds: Box(320, seam - 30, 264, 100),
                                     clip: Box(450, seam - 12, 538, seam + 46)))
            paint(Box(320, seam - 30, 264, 100), Box(0.1, 0.2, 0.6, 0.7))
            items.append(.endLayer())
        }
        items.append(.endLayer())
        return RenderFrame(width: 600, height: 600, srgbBlend: true, clearColor: Box(0.02, 0.02, 0.02, 1),
                           instances: items, residentTracker: tracker)
    }

    private func expectSamePixels(_ first: [UInt8], _ second: [UInt8], width: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(first.count == second.count, sourceLocation: sourceLocation)
        guard first.count == second.count, first != second,
              let i = first.indices.first(where: { first[$0] != second[$0] }) else { return }
        let x = i / 4 % width, y = i / 4 / width
        Issue.record("First mismatch at (\(x), \(y)) channel \(i % 4), got \(first[i]), expected \(second[i])",
                     sourceLocation: sourceLocation)
    }

    @Test func seamsShadowsAndInlineScissorsMatchUncachedReadback() throws {
        let cached = try OffscreenGPURenderer(), baseline = try OffscreenGPURenderer()
        let tracker = ResidentLayerTracker()
        for (i, offset) in [Float(0), 64, 512, 987, 512, 0].enumerated() {
            let test = sheet(offset, cached: true, tracker: tracker)
            let actual = try cached.renderOffscreen(test).rgba
            let expected = try baseline.renderOffscreen(sheet(offset, cached: false, tracker: nil)).rgba
            #expect(actual[4 * (350 * 600 + 100) + 2] > 20)
            expectSamePixels(actual, expected, width: 600)
            let stats = cached.layerStats()
            #expect(stats.cachedLayers >= 4)
            if i == 0 { #expect(stats.extraPasses == 4) }
            if i == 1 { #expect(stats.extraPasses == 0) }
            #expect(tracker.count == 1)
            let box = Box(-1, -offset - 1, 601, 8001 - offset)
            let coverage = tracker.coverage(nodeId: 1, signature: 2, edges: box,
                                           visible: Box(0, 0, 600, 600), allowTiles: true)
            #expect(coverage == .tiled)
        }
    }

    @Test func turnedGlyphAndShadowAcrossASeamRetainTheirPageBindings() throws {
        let renderer = try OffscreenGPURenderer()
        let tracker = ResidentLayerTracker()
        let glyph = R8Atlas(width: 16, height: 16, texels: (0..<256).map {
            UInt8(truncatingIfNeeded: ($0 % 16) * 15 + ($0 / 16) * 9)
        })
        let invisible = R8Atlas(width: 1, height: 1, texels: [0])
        let box = Box(0, 0, 1024, 6000)
        var items: [RenderInstance] = [
            marker(box),
            RenderInstance(rect: Box(2, 2, 1020, 5996), fill: Box(0.1, 0.14, 0.2, 1)),
            RenderInstance(rect: Box(485, 120, 20, 40), radii: Box(repeating: 4),
                           fill: Box(0, 0, 0, 0.85), params: Box(0, KIND_SHADOW, 12, 1)),
            RenderInstance(rect: Box(500, 240, 12, 48), fill: Box(0.95, 0.85, 0.2, 1),
                           params: Box(.pi / 2, KIND_GLYPH, 1, 1), uv: Box(0, 0, 16, 16)),
            .beginLayer(bounds: Box(460, 320, 104, 80), clip: Box(460, 320, 564, 400)),
            RenderInstance(rect: Box(420, 300, 180, 120), fill: Box(0.2, 0.8, 0.5, 1)),
            .endLayer(),
            .beginLayer(bounds: Box(40, 40, 100, 100), clip: NO_CLIP, spec: LayerSpec(opacity: 0)),
            RenderInstance(rect: Box(40, 40, 100, 100), fill: Box(1, 0, 0, 1)), .endLayer()
        ]
        for i in 0..<80 {
            items.append(RenderInstance(rect: Box(20, 900 + Float(i) * 50, 40, 30), fill: Box(0.8, 0.2, 0.2, 1)))
        }
        items.append(.endLayer())
        let scan = LayerScopeScan(instances: items, viewport: SIMD2(1024, 512))
        let candidate = try #require(TiledFramePlan(scan: scan, surfacePositions: [], retained: [:], monolithic: [:],
            budget: 16 << 20, maxDimension: 4096, bpp: 8).accepted.first)
        let work = candidate.work(instances: items, scopes: scan.scopes, retained: [:])
        let count = work.flatMap { $0.runs ?? [] }.reduce(0) { $0 + $1.range.count }
        #expect(count < 20 && 2 * items.count > 160)
        let test = RenderFrame(width: 1024, height: 512, srgbBlend: true, glyphs: invisible, glyphPages: [invisible, glyph],
                               instances: items, residentTracker: tracker)
        let cold = try renderer.renderOffscreen(test).rgba
        #expect(renderer.layerStats().extraPasses == 2)
        #expect(cold[(264 * 1024 + 514) * 4] > cold[(228 * 1024 + 514) * 4])
        let warm = try renderer.renderOffscreen(test).rgba
        #expect(renderer.layerStats().extraPasses == 0)
        try renderer.setLayerCacheBudget(0)
        let uncached = try renderer.renderOffscreen(test).rgba
        expectSamePixels(cold, uncached, width: 1024)
        expectSamePixels(warm, uncached, width: 1024)
    }

    @Test func tightlyBudgetedScrollingRecyclesExactBucketsAndRepaintsEvictions() throws {
        let renderer = try OffscreenGPURenderer()
        let tracker = ResidentLayerTracker()
        let bytes: UInt64 = 512 * 512 * 8
        try renderer.setLayerCacheBudget(Int(bytes) * 3)
        let rt = Runtime<Float>(state: 0, viewport: Vec2(500, 500), pixelScale: 1) { y, _ in
            el().size(500, 500).child(el().absolute(x: 0, y: -y).size(500, 12000).cache().bg(.white))
        }
        var previous: UInt64?
        var capacity: UInt64 = 0
        for index in 0..<7 {
            let offset = index == 6 ? Float(0) : Float(index * 512)
            rt.update(at: Double(index)) { y, tx in y = offset; tx.instant() }
            let frame = rt.renderFrame(at: Double(index))
            #expect(frame.elidedLayers.isEmpty)
            let rgba = try renderer.renderOffscreen(frame).rgba
            #expect(rgba[0] == 255 && rgba[4 * 499 * 500] == 255)
            let stats = renderer.layerStats()
            #expect(stats.cachedLayers <= 3 && stats.bytes <= 3 * bytes)
            #expect(stats.extraPasses == 1)
            #expect(rt.residentCacheTracker.count == 1)
            if index == 2 { capacity = stats.allocations }
            if index > 2 { #expect(stats.allocations == capacity) }
            if let previous { #expect(stats.misses > previous) }
            previous = stats.misses
            rt.invalidate(at: Double(index) + 0.05)
            let warm = rt.renderFrame(at: Double(index) + 0.05)
            #expect(warm.elidedLayers.count == 1)
            let hot = try renderer.renderOffscreen(warm).rgba
            expectSamePixels(hot, rgba, width: 500)
            #expect(renderer.layerStats().extraPasses == 0)
        }
        #expect(renderer.layerStats().evictions >= 4)
        _ = try renderer.renderOffscreen(sheet(0, cached: true, tracker: tracker))
        #expect(rt.residentCacheTracker.isEmpty)
    }

    @Test func insufficientBudgetDrawsWholeViewportAndEvictsPartialResidency() throws {
        let renderer = try OffscreenGPURenderer()
        let tracker = ResidentLayerTracker()
        let input = sheet(0, cached: true, tracker: tracker)
        let full = try renderer.renderOffscreen(input).rgba
        #expect(renderer.layerStats().cachedLayers == 4)
        try renderer.setLayerCacheBudget(512 * 512 * 4)
        let low = try renderer.renderOffscreen(input).rgba
        expectSamePixels(low, full, width: 600)
        #expect(renderer.layerStats().cachedLayers == 0)
        #expect(tracker.isEmpty)
    }

    @Test func paneTransitionsBetweenWholeAndTiledStorageWithoutStalePixels() throws {
        let renderer = try OffscreenGPURenderer()
        let tracker = ResidentLayerTracker()
        let input = sheet(0, cached: true, tracker: tracker, height: 2400)
        try renderer.setLayerCacheBudget(64 << 20)
        let full = try renderer.renderOffscreen(input).rgba
        #expect(tracker.isResident(nodeId: 1, signature: 2))
        #expect(renderer.layerStats().cachedLayers == 1)
        try renderer.setLayerCacheBudget(6 << 20)
        let reduced = try renderer.renderOffscreen(input).rgba
        expectSamePixels(reduced, full, width: 600)
        #expect(!tracker.isResident(nodeId: 1, signature: 2))
        #expect(renderer.layerStats().cachedLayers == 4)
        try renderer.setLayerCacheBudget(64 << 20)
        let restored = try renderer.renderOffscreen(input).rgba
        expectSamePixels(restored, full, width: 600)
        #expect(tracker.isResident(nodeId: 1, signature: 2))
        #expect(renderer.layerStats().cachedLayers == 1)
    }
}
#endif
