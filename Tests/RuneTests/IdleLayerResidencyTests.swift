import Foundation
import Testing
@testable import Rune

@Suite("Cached layers on quiet frames")
struct IdleLayerResidencyTests {
    private func card() -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(100, 80), pixelScale: 1) { _, _ in
            el().sizeFull().child(el().key("card").size(48, 32).cache().bg(.white))
        }
    }

    @Test func publishedAndEvictedLayersRefreshPaintWithoutInput() throws {
        let rt = card()
        let first = rt.renderFrame(at: 0)
        let cache = try #require(rt.elSliceRenderState.nodeCaches.first)
        let tracker = rt.residentCacheTracker
        let id = cache.key.rawValue, sig = cache.value.signature
        #expect(first.elidedLayers.isEmpty)

        tracker.markResident(nodeId: id, signature: sig)
        let retained = rt.renderFrame(at: 0.01)
        #expect(retained.elidedLayers.count == 1)
        #expect(rt.idleBuildSkips == 0)

        // Re-publishing an unchanged upload should not force a paint walk.
        tracker.markResident(nodeId: id, signature: sig)
        let same = rt.renderFrame(at: 0.02)
        #expect(same.elidedLayers.count == 1)
        #expect(rt.idleBuildSkips == 1)

        tracker.evict(nodeId: id)
        let restored = rt.renderFrame(at: 0.03)
        #expect(restored.elidedLayers.isEmpty)
        #expect(restored.instances == first.instances)
        #expect(rt.idleBuildSkips == 1)
        tracker.evict(nodeId: id)
        _ = rt.renderFrame(at: 0.04)
        #expect(rt.idleBuildSkips == 2)
    }

    @Test func ownerTransferAndSubmissionAvailabilityPreventStaleElision() throws {
        let rt = card()
        _ = rt.renderFrame(at: 0)
        let cache = try #require(rt.elSliceRenderState.nodeCaches.first)
        let tracker = rt.residentCacheTracker
        let id = cache.key.rawValue, sig = cache.value.signature
        let a = NSObject(), b = NSObject()
        #expect(tracker.acquire(for: a))
        tracker.publish([id: sig], from: a)
        #expect(rt.renderFrame(at: 0.01).elidedLayers.count == 1)
        tracker.setAvailability({ false }, from: a)
        #expect(rt.renderFrame(at: 0.02).elidedLayers.isEmpty)
        tracker.setAvailability({ true }, from: a)
        #expect(rt.renderFrame(at: 0.03).elidedLayers.count == 1)
        #expect(tracker.acquire(for: b))
        tracker.publish([id: sig], from: a)
        #expect(rt.renderFrame(at: 0.04).elidedLayers.isEmpty)

        let skips = rt.idleBuildSkips
        tracker.release(a)
        tracker.evict(nodeId: id, from: a)
        _ = rt.renderFrame(at: 0.05)
        #expect(rt.idleBuildSkips == skips + 1)
        tracker.publish([id: sig], from: b)
        #expect(rt.renderFrame(at: 0.06).elidedLayers.count == 1)
        tracker.release(b)
        #expect(rt.renderFrame(at: 0.07).elidedLayers.isEmpty)
    }

    @Test func changingOnlyTileCoverageRefreshesAnOtherwiseIdleScene() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(600, 600), pixelScale: 1) { _, _ in
            el().size(600, 600).scroll().child(el().size(600, 8000).cache().bg(.white))
        }
        _ = rt.renderFrame(at: 0)
        let cache = try #require(rt.elSliceRenderState.nodeCaches.first)
        let id = cache.key.rawValue, sig = cache.value.signature
        let tracker = rt.residentCacheTracker
        let owner = NSObject()
        #expect(tracker.acquire(for: owner))
        var tiles = ResidentTileEntry(signature: sig, tileSize: 512, layerSize: SIMD2(602, 8002),
            coordinates: [packTileCoord(0, 0), packTileCoord(1, 0), packTileCoord(0, 1), packTileCoord(1, 1)])
        tracker.publish([:], tiles: [id: tiles], from: owner)
        #expect(rt.renderFrame(at: 0.01).elidedLayers.count == 1)
        tracker.publish([:], tiles: [id: tiles], from: owner)
        #expect(rt.renderFrame(at: 0.02).elidedLayers.count == 1)
        #expect(rt.idleBuildSkips == 1)
        tiles.coordinates.removeLast()
        tracker.publish([:], tiles: [id: tiles], from: owner)
        #expect(rt.renderFrame(at: 0.03).elidedLayers.isEmpty)
        #expect(rt.idleBuildSkips == 1)
    }

    @Test func aFrameWithoutLayerCachesKeepsSkippingPaint() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(32, 32), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
        }
        _ = rt.renderFrame(at: 0)
        rt.residentCacheTracker.markResident(nodeId: 42, signature: 1)
        _ = rt.renderFrame(at: 0.01)
        rt.residentCacheTracker.clear()
        _ = rt.renderFrame(at: 0.02)
        #expect(rt.idleBuildSkips == 2)
    }
}
