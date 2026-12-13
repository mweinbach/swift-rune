import Foundation
import Testing
@testable import Rune

@Suite("Native surface damage relative to the last submitted frame")
struct SurfaceDamageTrackerTests {
    private typealias Rect = SIMD4<UInt32>
    private let viewport: (UInt32, UInt32) = (800, 600)

    private func shot(_ surface: NativeSurface, _ id: UInt64, previous: UInt64? = nil, dirty: [Rect]? = nil,
                      format: SurfacePixelFormat = .bgra, origin: Float = 4, side: Float = 64, index: UInt32 = 8,
                      mirrored: Bool = false, punch: Bool = false) throws -> TrackedSurfaceDraw {
        let planes = try format.planeByteSizes(width: 64, height: 64).map { Data(count: $0) }
        let bytes = try ByteFrame(width: 64, height: 64, format: format, color: .srgb, planes: planes)
        try surface.pushBytesWithDelta(bytes, delta: .init(predecessorFrameId: previous, dirtyRects: dirty), frameId: id)
        let snap = try #require(surface.renderSnapshot())
        let draw = SurfaceDraw(surface: surface, fit: .stretch, beforeInstance: index,
                               rect: [origin, 4, side, side])
        return TrackedSurfaceDraw(draw, frame: snap.frame, revision: snap.revision,
                                  mirrored: mirrored, punch: punch, viewport: viewport)
    }

    @Test func onlyCommittedChangesAffectTheDamageBaseline() throws {
        let owner = NativeSurface()
        let changes = NativeSurfaceDamageTracker()
        let first = try shot(owner, 1)
        #expect(!changes.update([first], srgb: true, headroom: 1, viewport: viewport))
        #expect(changes.activeRects == [[3, 3, 69, 69]] && !changes.forceWhole)
        changes.markCommitted()
        #expect(changes.update([first], srgb: true, headroom: 1, viewport: viewport))
        #expect(changes.activeRects.isEmpty && changes.changedBefores.isEmpty)
        let skipped = try shot(owner, 2, previous: 1, dirty: [[0, 0, 4, 4]])
        changes.update([skipped], srgb: true, headroom: 1, viewport: viewport)
        #expect(changes.activeRects == [[3, 3, 9, 9]])
        #expect(changes.changedBefores == [8])
        let next = try shot(owner, 3, previous: 2, dirty: [[3, 4, 1, 1]])
        changes.update([next], srgb: true, headroom: 1, viewport: viewport)
        #expect(changes.activeRects == [[3, 3, 69, 69]])
        changes.markCommitted()
        let again = try shot(owner, 3, previous: 3, dirty: [])
        changes.update([again], srgb: true, headroom: 1, viewport: viewport)
        #expect(changes.activeRects == [[3, 3, 69, 69]])
        let noChanges = try shot(owner, 4, previous: 3, dirty: [])
        changes.update([noChanges], srgb: true, headroom: 1, viewport: viewport)
        #expect(changes.activeRects.isEmpty && changes.removedRects.isEmpty)
        #expect(changes.anyDrawOverlaps([[15, 15, 16, 18]]))
        #expect(!changes.anyDrawOverlaps([[69, 12, 78, 18]]))
        changes.markCommitted()
        changes.update([], srgb: true, headroom: 1, viewport: viewport)
        #expect(changes.activeRects.isEmpty && changes.removedRects == [[3, 3, 69, 69]])
    }

    @Test func conservativeChromaAndFilteredEdges() throws {
        let owner = NativeSurface()
        let changes = NativeSurfaceDamageTracker()
        for format in [SurfacePixelFormat.nv12Video, .p010Full] {
            let base = try shot(owner, 1, format: format)
            changes.update([base], srgb: true, headroom: 1, viewport: viewport)
            changes.markCommitted()
            let patch = try shot(owner, 2, previous: 1, dirty: [[1, 1, 1, 1]], format: format)
            changes.update([patch], srgb: true, headroom: 1, viewport: viewport)
            #expect(changes.activeRects == [[3, 3, 7, 7]])
            let scaled = try shot(owner, 3, format: format, side: 128)
            changes.update([scaled], srgb: true, headroom: 1, viewport: viewport)
            changes.markCommitted()
            let update = try shot(owner, 4, previous: 3, dirty: [[9, 9, 1, 1]], format: format, side: 128)
            changes.update([update], srgb: true, headroom: 1, viewport: viewport)
            #expect(changes.activeRects == [[16, 16, 28, 28]])
        }
    }

    @Test func repeatedPlacementsMovementAndIsolatedScopes() throws {
        let owner = NativeSurface()
        let changes = NativeSurfaceDamageTracker()
        let first = try shot(owner, 1)
        let second = try shot(owner, 2, origin: 100, index: 11)
        changes.update([first, second], srgb: true, headroom: 1, viewport: viewport)
        changes.markCommitted()
        let moved = try shot(owner, 3, origin: 200, index: 9)
        changes.update([first, moved], srgb: true, headroom: 1, viewport: viewport)
        #expect(changes.activeRects == [[199, 3, 265, 69]])
        #expect(changes.removedRects == [[99, 3, 165, 69]])
        #expect(changes.changedBefores == [9, 11])
        #expect(!changes.syncScopes([(0, true), (123, false)]))
        #expect(changes.forceWhole)
        changes.markCommitted()
        changes.update([first, moved], srgb: true, headroom: 1, viewport: viewport)
        #expect(changes.syncScopes([(0, true), (123, false)]))
        changes.markCommitted()
        changes.update([first, moved], srgb: false, headroom: 2, viewport: viewport)
        #expect(changes.forceWhole)
        let punch = try shot(owner, 4, punch: true)
        changes.update([punch], srgb: true, headroom: 1, viewport: viewport)
        #expect(changes.forceWhole)
    }

    @Test func surfaceMovementMergesWithAnOtherwiseQuietFrame() {
        var history = FrameDamage()
        let items = [RenderInstance(rect: [30, 50, 12, 32], fill: .one, params: [0, KIND_RECT, 0, 1])]
        _ = history.plan(instances: items, size: viewport, clear: .zero, swap: 1, forceWholeFrames: false)
        let result = history.planWithImagesAndSurfacesInline(previous: items, instances: items, size: viewport,
            clear: .zero, swap: 1, forceWholeFrames: false, dirtySurfaces: [[3, 3, 9, 9], [199, 3, 265, 69]])
        guard case .part(let draw, let present) = result.plan else {
            Issue.record("Moving a surface must publish both small regions")
            return
        }
        #expect(draw == [[3, 3, 6, 6], [199, 3, 66, 66]])
        #expect(present == [[3, 3, 9, 9], [199, 3, 265, 69]])
    }
}
