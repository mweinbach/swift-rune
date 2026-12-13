import Foundation
import Testing
@testable import Rune

@Suite("Retained layer tiles")
struct LayerTileTests {
    typealias Box = SIMD4<Float>

    private func marker(_ rect: Box, node: UInt64 = 1, signature: UInt64 = 2) -> RenderInstance {
        var item = RenderInstance.beginLayer(bounds: rect, clip: NO_CLIP)
        item.params.w = 1
        item.radii = packU64ToFloat4(node)
        item.uv = packU64ToFloat4(signature)
        return item
    }

    private func paint(_ rect: Box, kind: Float = KIND_RECT, clip: Box = NO_CLIP,
                       sigma: Float = 0, angle: Float = 0) -> RenderInstance {
        RenderInstance(rect: rect, fill: Box(repeating: 1), params: Box(angle, kind, sigma, 1), clip: clip)
    }

    @Test func effectiveTileSizeAndBoundsRespectLimits() {
        for (limit, size) in [(0, 0), (63, 0), (64, 64), (127, 64), (256, 256), (511, 448),
                              (512, 512), (4096, 512), (16384, 512)] {
            let result = TileGrid.effectiveTileSize(maxDimension: UInt32(limit))
            #expect(result == (size == 0 ? nil : UInt32(size)))
        }
        let edge = Float(MAX_TILED_CACHE_DIM)
        #expect(canTileCacheBounds(Box(0, 0, 1000, 20_000)))
        #expect(canTileCacheBounds(Box(0, 0, edge, 64)))
        #expect(canTileCacheBounds(Box(-MAX_TILED_COORD, -100, 5000 - MAX_TILED_COORD, 100)))
        for edges in [Box(0, 0, 0, 5000), Box(10, 0, 5, 5000), Box(0, 0, edge + 1, 64),
                      Box(0, 0, 64, edge + 1), Box(-MAX_TILED_COORD - 1, 0, -MAX_TILED_COORD + 10, 64),
                      Box(.nan, 0, 5000, 64), Box(0, -.infinity, 5000, 64), Box(0, 0, .infinity, 64)] {
            #expect(!canTileCacheBounds(edges))
            #expect(TileGrid.compute(edges: edges, visible: NO_CLIP, tileSize: 512) == nil)
        }
    }

    @Test func twentyThousandPixelSheetPartitionsWithoutSeams() throws {
        let grid = try #require(TileGrid.compute(edges: Box(0, -10_300, 1000, 9700),
                                                visible: Box(0, 0, 1000, 720), tileSize: 512))
        #expect(grid.layerSize == SIMD2(1000, 20_000))
        #expect(grid.cols == 2 && grid.rows == 40)
        #expect(grid.rowStart == 20 && grid.rowEnd == 22)
        let tiles = Array(grid.visibleTiles())
        #expect(tiles.map { $0.rect } == [Box(0, -60, 512, 512), Box(512, -60, 488, 512),
                                          Box(0, 452, 512, 512), Box(512, 452, 488, 512)])
        #expect(tiles[0].rect.z + tiles[0].rect.x == tiles[1].rect.x)
        #expect(tiles[1].rect.w + tiles[1].rect.y == tiles[3].rect.y)
        for (i, tile) in tiles.enumerated() {
            for other in tiles.dropFirst(i + 1) {
                let a = tile.rect, b = other.rect
                let overlap = a.x < b.x + b.z && b.x < a.x + a.z && a.y < b.y + b.w && b.y < a.y + a.w
                #expect(!overlap)
            }
        }
        let narrow = try #require(TileGrid.compute(edges: Box(0, 0, 200, 20_000),
                                                   visible: Box(0, 19_900, 200, 20_000), tileSize: 512))
        let last = narrow.placement(col: 0, row: 39)
        #expect(last.rect == Box(0, 19968, 200, 32))
        #expect(last.bucket == SIMD2(256, 64))
    }

    @Test func wideCanvasRejectsInvalidClipsAndCullsOffscreenTiles() throws {
        let edges = Box(0, 0, 5120, 1440)
        let vis = Box(4800, 1100, 5120, 1440)
        let grid = try #require(TileGrid.compute(edges: edges, visible: vis, tileSize: 512))
        #expect(grid.cols == 10 && grid.rows == 3 && grid.visibleCount == 1)
        let last = grid.placement(col: 9, row: 2)
        #expect(last.rect == Box(4608, 1024, 512, 416))
        #expect(last.bucket == SIMD2(512, 448))
        let off = try #require(TileGrid.compute(edges: edges, visible: Box(6000, 0, 7000, 500), tileSize: 512))
        #expect(off.visibleCount == 0)
        #expect(Array(off.visibleTiles()).isEmpty)
        for size: UInt32 in [0, 32, 100] {
            #expect(TileGrid.compute(edges: edges, visible: vis, tileSize: size) == nil)
        }
        #expect(TileGrid.compute(edges: edges, visible: Box(.nan, 0, 500, 500), tileSize: 512) == nil)
        #expect(TileGrid.compute(edges: edges, visible: Box(0, 0, .infinity, 500), tileSize: 512) == nil)
    }

    @Test func residencyRequiresAllVisibleTilesWithCurrentGeometryAndCurrentOwner() throws {
        let edges = Box(0, 0, 1500, 8000), vis = Box(0, 512, 1500, 1536)
        let grid = try #require(TileGrid.compute(edges: edges, visible: vis, tileSize: 512))
        #expect(grid.visibleCount == 6)
        var entry = ResidentTileEntry(signature: 3, tileSize: 512, layerSize: grid.layerSize,
            coordinates: [0] + grid.visibleTiles().map { packTileCoord($0.col, $0.row) })
        #expect(entry.covers(signature: 3, edges: edges, visible: vis))
        #expect(!entry.covers(signature: 4, edges: edges, visible: vis))
        #expect(!entry.covers(signature: 3, edges: Box(0, 0, 1500, 8001), visible: vis))
        #expect(!entry.covers(signature: 3, edges: edges, visible: Box(0, 512, 1500, 1537)))
        let tracker = ResidentLayerTracker()
        let old = NSObject(), fresh = NSObject()
        #expect(tracker.acquire(for: old))
        tracker.publish([1: 7], tiles: [2: entry], from: old)
        #expect(tracker.count == 2)
        #expect(tracker.isResident(nodeId: 1, signature: 7))
        #expect(!tracker.isResident(nodeId: 2, signature: 3))
        func check() -> ResidentLayerTracker.Coverage {
            tracker.coverage(nodeId: 2, signature: 3, edges: edges, visible: vis, allowTiles: true)
        }
        #expect(check() == .tiled)
        tracker.setAvailability({ false }, from: old)
        #expect(check() == .missing)
        tracker.setAvailability(nil, from: old)
        #expect(tracker.acquire(for: fresh))
        tracker.publish([:], tiles: [2: entry], from: old)
        #expect(check() == .missing)
        tracker.publish([:], tiles: [2: entry], from: fresh)
        tracker.release(old)
        #expect(check() == .tiled)
        entry.coordinates.remove(at: 2)
        #expect(!entry.covers(signature: 3, edges: edges, visible: vis))
        tracker.publish([:], tiles: [2: entry], from: fresh)
        #expect(check() == .missing)
        tracker.evict(nodeId: 2)
        #expect(tracker.isEmpty)
    }

    @Test func admissionUsesActualRetainedSizesAndHonorsElidedFrames() throws {
        let edges = Box(0, 0, 1024, 8000)
        let grid = try #require(TileGrid.compute(edges: edges, visible: Box(0, 0, 1024, 512), tileSize: 512))
        let bytes: UInt64 = 512 * 512 * 4
        var retained: [TileKey: RetainedTileInfo] = [:]
        func admit(_ hasContents: Bool, _ limit: UInt64, _ count: Int) -> TileAdmission {
            TileAdmission.evaluate(node: 1, signature: 2, grid: grid, hasContents: hasContents,
                                   bpp: 4, retained: retained, remainingBytes: limit, remainingTargets: count)
        }
        #expect(admit(true, 2 * bytes, 2) == .admit(bytes: 2 * bytes, targetCount: 2, hits: 0, misses: 2, complete: true))
        #expect(admit(true, 2 * bytes - 1, 2) == .fallback)
        #expect(admit(true, 2 * bytes, 1) == .fallback)
        #expect(admit(false, 2 * bytes, 2) == .fallback)
        let first = TileKey(node: 1, signature: 2, col: 0, row: 0)
        for stale in [RetainedTileInfo(key: first, tileSize: 256, layerSize: grid.layerSize, contentSize: SIMD2(512, 512), bytes: bytes),
                      RetainedTileInfo(key: first, tileSize: 512, layerSize: SIMD2(1024, 7999), contentSize: SIMD2(512, 512), bytes: bytes),
                      RetainedTileInfo(key: first, tileSize: 512, layerSize: grid.layerSize, contentSize: SIMD2(511, 512), bytes: bytes)] {
            retained[first] = stale
            #expect(admit(false, 2 * bytes, 2) == .fallback)
        }
        for tile in grid.visibleTiles() {
            let key = TileKey(node: 1, signature: 2, col: tile.col, row: tile.row)
            retained[key] = RetainedTileInfo(key: key, tileSize: 512, layerSize: grid.layerSize,
                                            contentSize: tile.contentSize, bytes: bytes + 16)
            if tile.col == 0 {
                #expect(admit(false, 0, 0) == .admit(bytes: bytes + 16, targetCount: 1, hits: 1, misses: 0, complete: false))
            }
        }
        #expect(admit(true, 2 * bytes, 2) == .fallback)
        #expect(admit(false, 0, 0) == .admit(bytes: 2 * bytes + 32, targetCount: 2, hits: 2, misses: 0, complete: false))
        #expect(admit(false, 2 * bytes + 32, 2) == .admit(bytes: 2 * bytes + 32, targetCount: 2, hits: 2, misses: 0, complete: true))
    }

    @Test func exactMarkerRangesCannotCacheEmptyMisses() {
        let box = Box(0, 0, 32, 32)
        let layers = [
            LayerPlanScope(begin: 0, end: 1, edges: box, vis: box, cache: (1, 1)),
            LayerPlanScope(begin: 2, end: 4, edges: box, vis: box, cache: (2, 1)),
            LayerPlanScope(begin: 5, end: 7, edges: box, vis: box, cache: (3, 1))
        ]
        let snapshot = LayerPoolSnapshot<LayerHeld>(slots: [nil, nil, nil], retained: [], spare: [])
        var planner = LayerPlanner()
        planner.decide(plan: layers, pools: snapshot, budget: 1 << 20, isolate: true, maxDim: 4096,
                       maxCaches: 1, rangesIncludeContents: true)
        #expect(planner.dispositions[0] == .inline)
        #expect(planner.dispositions[1] == .render(rect: box, cache: (2, 1)))
        #expect(planner.dispositions[2] == .inline)
    }

    @Test func lruUsesBothLimitsAndStableInsertionOrder() {
        let m: UInt64 = 1024 * 1024
        let entries: [(UInt64, UInt64)] = [(5, m), (2, m), (2, m), (9, m), (4, m)]
        #expect(LayerPolicy.evictions(entries, budget: 2 * m, targetLimit: 10) == [1, 2, 4])
        #expect(LayerPolicy.evictions(entries, budget: 10 * m, targetLimit: 2) == [1, 2, 4])
        #expect(LayerPolicy.evictions(entries, budget: 5 * m, targetLimit: 5) == [])
        #expect(LayerPolicy.evictions([(1, .max), (2, 1)], budget: .max, targetLimit: 3) == [0])
        #expect(LayerPolicy.defaultCacheBudget(bpp: 8) == 32 * m)
        #expect(LayerPolicy.defaultCacheBudget(bpp: 4) == 16 * m)
        #expect(LayerPolicy.spareBytes(bpp: 4) == 8 * m)
    }

    @Test func clippedBoundsCoverShadowsTurnedGlyphsAndUnknownGeometry() throws {
        #expect(paint(Box(10, 20, 40, 30)).tileBounds() == .box(Box(8, 18, 52, 52)))
        #expect(paint(Box(490, 490, 15, 15), kind: KIND_SHADOW, sigma: 10).tileBounds() == .box(Box(458, 458, 537, 537)))
        let glyph = paint(Box(500, 100, 12, 40), kind: KIND_GLYPH, angle: .pi / 2)
        guard case .box(let b) = glyph.tileBounds() else { Issue.record("Rotated glyph must have bounded coverage"); return }
        #expect(b.x <= 485.1 && b.z >= 526.9)
        #expect(paint(Box(0, 0, 1024, 1024), clip: Box(600, 600, 700, 700)).tileBounds() == .box(Box(599, 599, 701, 701)))
        #expect(paint(Box(0, 0, 100, 100), clip: Box(200, 0, 100, 100)).tileBounds() == .empty)
        #expect(paint(Box(1, 2, 3, 4), kind: 99).tileBounds() == .unbounded)
        #expect(paint(Box(.nan, 0, 1, 1)).tileBounds() == .unbounded)
    }

    @Test func dirtyRunsCullDisjointInstancesAndRespectInlineScissors() throws {
        let v = SIMD2<Float>(1024, 1024)
        let instances: [RenderInstance] = [
            marker(Box(0, 0, 1024, 6000)),
            paint(Box(16, 16, 64, 64)), paint(Box(120, 40, 64, 64)),
            paint(Box(600, 40, 64, 64)), paint(Box(600, 600, 64, 64)), paint(Box(40, 1200, 64, 64)),
            paint(Box(490, 490, 15, 15), kind: KIND_SHADOW, sigma: 10),
            paint(Box(500, 100, 12, 40), kind: KIND_GLYPH, angle: .pi / 2),
            .beginLayer(bounds: Box(0, 520, 400, 200), clip: Box(0, 520, 400, 720)),
            paint(Box(40, 560, 80, 80)), .endLayer(),
            .beginLayer(bounds: Box(0, 0, 200, 200), clip: NO_CLIP, spec: LayerSpec(opacity: 0)),
            paint(Box(20, 20, 50, 50)), .endLayer(), paint(Box(10, 10, 10, 10), kind: 99), .endLayer()
        ]
        let scan = LayerScopeScan(instances: instances, viewport: v)
        #expect(TiledFramePlan.scopeIsTileable(index: 0, plan: scan.scopes, effects: [], surfacePositions: []))
        #expect(!TiledFramePlan.scopeIsTileable(index: 0, plan: scan.scopes, effects: [5], surfacePositions: []))
        #expect(!TiledFramePlan.scopeIsTileable(index: 0, plan: scan.scopes, effects: [], surfacePositions: [15]))
        var isolated = scan.scopes
        isolated[1].opacity = 0.5
        #expect(!TiledFramePlan.scopeIsTileable(index: 0, plan: isolated, effects: [], surfacePositions: []))
        let plan = TiledFramePlan(scan: scan, surfacePositions: [], retained: [:], monolithic: [:],
                                  budget: 16 << 20, maxDimension: 4096, bpp: 4)
        let grid = try #require(plan.accepted.first?.grid)
        let dirty = Array(grid.visibleTiles())
        let runs = grid.dirtyRuns(instances: instances, plan: scan.scopes, layerIndex: 0, dirty: dirty)
        #expect(runs.count == 4)
        #expect(runs[0].map { $0.range } == [1..<3, 6..<8, 14..<15])
        #expect(runs[1].map { $0.range } == [3..<4, 6..<8, 14..<15])
        #expect(runs[2].map { $0.range } == [6..<7, 9..<10, 14..<15])
        #expect(runs[3].map { $0.range } == [4..<5, 6..<7, 14..<15])
        #expect(runs[2][1].scissor(in: dirty[2]) == SIMD4(0, 8, 400, 200))
    }

    @Test func overBudgetPaneAndOversizedLayerShareAdmission() {
        func pane(_ w: Float, _ h: Float, _ id: UInt64) -> [RenderInstance] {
            [marker(Box(0, 0, w, h), node: id), paint(Box(0, 0, w, h)), .endLayer()]
        }
        let instances = pane(3072, 3072, 1) + pane(600, 20_000, 2) + pane(64, 64, 3)
        let scan = LayerScopeScan(instances: instances, viewport: SIMD2(600, 600))
        func plan(_ bytes: UInt64, _ targets: Int) -> TiledFramePlan {
            TiledFramePlan(scan: scan, surfacePositions: [], retained: [:], monolithic: [:],
                           budget: bytes, maxDimension: 4096, bpp: 4, targetLimit: targets)
        }
        let accepted = plan(16 << 20, MAX_RETAINED_TARGETS)
        #expect(accepted.accepted.map { $0.node } == [1, 2])
        #expect(accepted.reservedTargets == 8)
        #expect(accepted.reservedBytes == 4 * 512 * (512 + 128) * 2 + 4 * 512 * 512 * 4)
        let limited = plan(16 << 20, 4)
        #expect(limited.accepted.map { $0.node } == [2])
        #expect(limited.rejectedNodes.contains(1))
        #expect(plan(1024, 64).accepted.isEmpty)
    }

    private func findMarker(_ frame: RenderFrame) -> RenderInstance? {
        frame.instances.first { $0.params.y == KIND_LAYER && $0.params.w == 1 }
    }

    @Test @MainActor func runtimeElidesOnlyWhenAllVisibleTilesAreResident() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(600, 600), pixelScale: 1) { _, _ in
            let sheet: El<Int> = el().size(600, 8000).cache().bg(.white)
                .child(el().absolute(x: 0, y: 0).size(600, 400).bg(Color(r: 1, g: 0, b: 0, a: 1)))
                .child(el().absolute(x: 0, y: 600).size(600, 400).bg(Color(r: 0, g: 1, b: 0, a: 1)))
                .child(el().absolute(x: 0, y: 1200).size(600, 400).bg(Color(r: 0, g: 0, b: 1, a: 1)))
            return el().key("list").size(600, 600).scroll().child(sheet)
        }
        let cold = rt.renderFrame(at: 0)
        let item = try #require(findMarker(cold))
        #expect(cold.elidedLayers.isEmpty)
        #expect(item.rect == Box(-1, -1, 602, 8002))
        let node = unpackFloat4ToU64(item.radii), sig = unpackFloat4ToU64(item.uv)
        let tracker = rt.residentCacheTracker
        let owner = NSObject()
        #expect(tracker.acquire(for: owner))
        var tile = ResidentTileEntry(signature: sig, tileSize: 512, layerSize: SIMD2(602, 8002),
                                     coordinates: [packTileCoord(0, 0), packTileCoord(1, 0)])
        func draw(_ n: Int) -> RenderFrame {
            let t = Double(n) / 60
            rt.invalidate(at: t)
            return rt.renderFrame(at: t)
        }
        tracker.publish([:], tiles: [node: tile], from: owner)
        let partial = draw(1)
        #expect(partial.elidedLayers.isEmpty)
        #expect(findMarker(partial)?.uv == item.uv)
        tile.coordinates += [packTileCoord(0, 1), packTileCoord(1, 1)]
        tracker.publish([:], tiles: [node: tile], from: owner)
        let hot = draw(2)
        #expect(hot.elidedLayers.first?.node == node)
        #expect(hot.instances.count < cold.instances.count)
        tracker.evict(nodeId: node)
        #expect(draw(3).elidedLayers.isEmpty)
        tracker.publish([:], tiles: [node: tile], from: owner)
        rt.update(at: 4.0 / 60) { _, tx in tx.scrollToInstant("list", x: 0, y: 600) }
        let scrolled = rt.renderFrame(at: 4.0 / 60)
        #expect(scrolled.elidedLayers.isEmpty)
        #expect(findMarker(scrolled)?.uv == item.uv)
        #expect(findMarker(scrolled)?.rect.y == -601)
    }

    @Test @MainActor func signatureChangesWithFractionalPhaseOnly() throws {
        for height: Float in [8000, 2048] {
            let rt = Runtime<Vec2>(state: .zero, viewport: Vec2(600, 600), pixelScale: 1) { p, _ in
                el().size(600, 600).child(
                    el().absolute(x: p.x, y: p.y).size(600, height).pixelSnap(false).cache().bg(.white)
                        .child(el().absolute(x: 16, y: 520).size(120, 80).bg(.black)))
            }
            let start = try #require(findMarker(rt.renderFrame(at: 0)))
            func offset(_ x: Float, _ y: Float, _ tick: Double) throws -> RenderInstance {
                rt.update(at: tick) { value, tx in value = Vec2(x, y); tx.instant() }
                return try #require(findMarker(rt.renderFrame(at: tick)))
            }
            let integer = try offset(-12, -250, 0.1)
            #expect(integer.uv == start.uv)
            let half = try offset(-12, -250.5, 0.2)
            #expect(half.rect.y == -252)
            #expect(half.uv != start.uv)
            let same = try offset(-12, -512.5, 0.3)
            #expect(same.uv == half.uv)
            let quarter = try offset(-12.25, -250, 0.4)
            #expect(quarter.rect.x == -14)
            #expect(quarter.uv != start.uv)
        }
    }
}
