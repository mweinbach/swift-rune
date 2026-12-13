import Foundation
import Testing
@testable import Rune

@Suite("Byte-backed native surface slots")
struct ByteSurfaceRingTests {
    private typealias Rect = SIMD4<UInt32>
    private typealias Pool = ByteSurfacePool<Int>
    private let size: (UInt32, UInt32) = (64, 64)

    private func frame(_ id: UInt64, previous: UInt64? = nil, rects: [Rect]? = nil,
                       format: SurfacePixelFormat = .bgra) throws -> NativeSurfaceVideoFrame {
        let data = try format.planeByteSizes(width: size.0, height: size.1).map { Data(count: $0) }
        let source = try ByteFrame(width: size.0, height: size.1, format: format, color: .srgb, planes: data)
        var frame = NativeSurfaceVideoFrame(id: id, size: size, format: format, color: .srgb,
                                            orient: .up, source: .bytes(source))
        frame.byteDelta = ByteFrameDelta(predecessorFrameId: previous, dirtyRects: rects)
        return frame
    }

    @Test func ownedBuildersAndLatestFrameMailbox() throws {
        let base = try ByteFrame(width: 2, height: 2, format: .bgra, color: .srgb, planes: [Data(count: 16)])
        var regions: [Rect] = [[1, 0, 1, 1]]
        let dirty = base.withDirtyRects(regions).withPredecessorFrameId(41)
        regions.removeAll()
        let (image, delta) = dirty.intoParts()
        #expect(image == base)
        #expect(delta.dirtyRects == [[1, 0, 1, 1]] && delta.predecessorFrameId == 41)
        let cleared = dirty.withOptionalDirtyRects(nil).withOptionalPredecessorFrameId(nil)
        #expect(cleared.dirtyRects == nil && cleared.predecessorFrameId == nil)
        #expect(cleared.delta.isNone)
        #expect(!ByteFrameDelta(dirtyRects: []).isNone)
        let surface = NativeSurface()
        try surface.pushDirtyBytes(dirty, frameId: 42)
        let shot = try #require(surface.renderSnapshot())
        #expect(shot.frame.byteDelta == delta)
        try surface.pushBytes(base, frameId: 43)
        let next = try #require(surface.renderSnapshot())
        #expect(next.frame.byteDelta == nil && shot.frame.byteDelta == delta)
        #expect(shot.revision != next.revision)
    }

    @Test func twoLiveSlotsReplayTheInterveningDeltaAndTrimTheirStandby() throws {
        let pool = Pool()
        var newest: Pool.Upload?
        var created = 0
        for id in UInt64(1)...10 {
            let update = try frame(id, previous: id - 1, rects: [[UInt32(id), 4, 4, 4]])
            let next = pool.upload(surface: 9, frame: update, revision: id, generation: id) { slot, dirty in
                if id < 3 {
                    #expect(slot == nil && dirty == nil)
                } else {
                    #expect(slot != nil && slot != newest?.storage)
                    #expect(dirty == [[UInt32(id - 1), 4, 4, 4], [UInt32(id), 4, 4, 4]])
                }
                if let slot { return slot }
                created += 1
                return created
            }
            newest = next
        }
        #expect(pool.allocatedTextures == 2 && created == 2)
        #expect(pool.fullUploads == 2 && pool.subrectUploads == 8)
        #expect(pool.uploadedLumaTexels == 2 * 4096 + 16 * 16)
        var idle = ImportResidency()
        pool.includeIdle(in: &idle)
        #expect(idle.allocations == 1 && idle.evictableBytes == 16_384)
        pool.trimUnused(generation: 10, shown: [9])
        #expect(pool.slotCount(for: 9) == 2)
        pool.trimUnused(generation: 11, shown: [9])
        #expect(pool.slotCount(for: 9) == 1)
        #expect(pool.owns(10))
        withExtendedLifetime(newest) {}
        pool.retain([])
        #expect(!pool.owns(10))
    }

    @Test func aReusedIDCannotLeaveAnOlderPredecessorInTheStandbySlot() throws {
        let pool = Pool()
        let picture = try frame(0)
        func replacePicture() -> Pool.Upload {
            let first = pool.upload(surface: 1, frame: picture, revision: 1, generation: 1) { _, _ in 7 }
            let replacement = pool.upload(surface: 1, frame: picture, revision: 2, generation: 2) { old, dirty in
                #expect(old == nil && dirty == nil)
                return 8
            }
            let recalled = pool.upload(surface: 1, frame: picture, revision: 1, generation: 2) { _, _ in
                Issue.record("The earlier immutable picture remains available by revision")
                return 9
            }
            #expect(first.lease === recalled.lease && recalled.storage == 7)
            return replacement
        }
        let current = replacePicture()
        let update = try frame(1, previous: 0, rects: [[1, 0, 1, 1]])
        withExtendedLifetime(current) {
            _ = pool.upload(surface: 1, frame: update, revision: 3, generation: 3) { old, dirty in
                #expect(old == 7 && dirty == nil)
                return 7
            }
        }
        #expect(pool.allocatedTextures == 2 && pool.fullUploads == 3)
    }

    @Test func exactIdentityAndContextLossNeverConfuseAnEqualFrameId() throws {
        let pool = Pool()
        let blue = try frame(31)
        let first = pool.upload(surface: 1, frame: blue, revision: 1, generation: 1) { _, _ in 7 }
        let duplicate = pool.upload(surface: 1, frame: blue, revision: 1, generation: 2, exported: true) { _, _ in
            Issue.record("An exact immutable picture should be reused")
            return 8
        }
        #expect(first.lease === duplicate.lease && !duplicate.reusable)
        let red = try frame(31, previous: 31, rects: [[0, 0, 1, 1]])
        let second = pool.upload(surface: 1, frame: red, revision: 2, generation: 3) { old, dirty in
            #expect(old == nil && dirty == nil)
            return 8
        }
        #expect(second.storage == 8)
        let third = pool.upload(surface: 1, frame: red, revision: 2, generation: 4, stagingLost: 1) { _, dirty in
            #expect(dirty == nil)
            return 9
        }
        #expect(third.storage == 9)
        withExtendedLifetime((first, duplicate, second, third)) {
            let spill = pool.upload(surface: 1, frame: blue, revision: 4, generation: 5, stagingLost: 1) { old, dirty in
                #expect(old == nil && dirty == nil)
                return 10
            }
            #expect(spill.lease == nil && !spill.reusable)
            #expect(pool.slotCount(for: 1) == 3)
        }
        #expect(pool.allocatedTextures == 4 && pool.fullUploads == 4)
    }

    @Test func twoTransitionsAndSkippedOrVeryExpensiveDeltas() throws {
        let pool = Pool()
        func upload(_ id: UInt64, pred: UInt64, dirty: [Rect], expected: [Rect]?) throws -> Pool.Upload {
            let f = try frame(id, previous: pred, rects: dirty)
            return pool.upload(surface: 1, frame: f, revision: id, generation: id) { old, rects in
                #expect(rects == expected)
                return old ?? Int(id)
            }
        }
        let a: Rect = [4, 4, 4, 5], b: Rect = [10, 2, 6, 1]
        do {
            let first = try upload(1, pred: 0, dirty: [], expected: nil)
            let second = try upload(2, pred: 1, dirty: [a], expected: nil)
            let third = try upload(3, pred: 2, dirty: [b], expected: nil)
            withExtendedLifetime((first, second, third)) {}
        }
        let fourth = try upload(4, pred: 3, dirty: [], expected: [a, b])
        #expect(fourth.storage == 1)
        _ = try upload(5, pred: 3, dirty: [b], expected: nil)
        pool.clear()
        _ = try upload(6, pred: 5, dirty: [], expected: nil)
        _ = try upload(7, pred: 6, dirty: [[0, 0, 48, 64]], expected: nil)
        _ = try upload(8, pred: 7, dirty: Array(repeating: [0, 0, 1, 1], count: 65), expected: nil)
        _ = try upload(9, pred: 8, dirty: [[77, 10, 1, 1], [2, 3, 0, 1]], expected: [])
        _ = try upload(10, pred: 9, dirty: [[61, 63, .max, .max]], expected: [[61, 63, 3, 1]])
    }

    @Test func oddChromaDamageAndFailedUploadsLoseLineage() throws {
        let pool = Pool()
        enum WriteError: Error { case lost }
        for format in [SurfacePixelFormat.nv12Full, .p010Video] {
            let a = try frame(1, format: format)
            _ = pool.upload(surface: 1, frame: a, revision: 4, generation: 1) { old, _ in
                #expect(old == nil)
                return 1
            }
            let b = try frame(2, previous: 1, rects: [[1, 1, 2, 1]], format: format)
            #expect(throws: WriteError.lost) {
                _ = try pool.upload(surface: 1, frame: b, revision: 5, generation: 2) { old, dirty in
                    #expect(old == 1 && dirty == [[0, 0, 4, 2]])
                    throw WriteError.lost
                }
            }
            _ = pool.upload(surface: 1, frame: b, revision: 5, generation: 2) { old, dirty in
                #expect(old == nil && dirty == nil)
                return 2
            }
        }
    }
}
