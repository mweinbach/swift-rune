import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Image damage and retained placements")
struct ImageAtlasDamageTests {
    private typealias Rect = SIMD4<UInt32>

    private func pixels(_ width: UInt32, _ height: UInt32, byte: UInt8 = 0) -> Pixels {
        Pixels.fromRGBA(width: width, height: height, rgba: [UInt8](repeating: byte, count: Int(width * height * 4)))
    }

    private func drain(_ atlas: inout ImageAtlas, page: Int = 0, full: Bool = false) -> [(Rect, [UInt8])] {
        var uploads: [(Rect, [UInt8])] = []
        atlas.drainPageUploads(at: page, forceFull: full) { x, y, w, h, bytes in
            uploads.append((Rect(x, y, w, h), bytes))
        }
        return uploads
    }

    @Test func slowAndFastWindowsKeepIndependentDamageCursors() throws {
        let source = pixels(128, 128)
        let size = SIMD2<Float>(128, 128)
        let original = source.rgbaStorageObjectIdentifierForTest
        var fast = ImageAtlas(), slow = ImageAtlas(), stalled = ImageAtlas()
        fast.setBacking(.gpu)
        slow.setBacking(.gpu)
        stalled.setBacking(.gpu)
        let fastSlot = fast.place(source, drawnSize: size)
        let slowSlot = slow.place(source, drawnSize: size)
        let stalledSlot = stalled.place(source, drawnSize: size)
        #expect(fastSlot == slowSlot && fastSlot == stalledSlot)
        let rect = try #require(fastSlot?.rect)
        let bounds = Rect(0, 0, fast.pages[0].width, fast.pages[0].height)
        let page = DirtyAtlasRect(page: 0, rect: bounds, slot: bounds)
        #expect(fast.dirtyImages == .rects([page]))
        #expect(slow.dirtyImages == .rects([page]))
        _ = drain(&fast)
        _ = drain(&slow)
        _ = drain(&stalled)
        var fb = [UInt8](repeating: 0, count: 128 * 128 * 4)
        func paint(_ rect: Rect, _ b: UInt8) {
            for row in Int(rect.y)..<Int(rect.y + rect.w) {
                let offset = (128 * row + Int(rect.x)) * 4
                for i in 0..<Int(rect.z) * 4 { fb[offset + i] = b }
            }
            source.updateRects(width: 128, height: 128, src: fb, rects: [rect, rect])
        }
        let dirty: [Rect] = [Rect(0, 0, 4, 4), Rect(10, 10, 4, 4)]
        for (i, rect) in dirty.enumerated() {
            paint(rect, UInt8(i + 1))
            _ = fast.place(source, drawnSize: size)
            #expect(fast.dirtyImages.asRects.map(\.rect) == [rect])
            let writes = drain(&fast)
            #expect(writes.map(\.0) == [rect])
            #expect(writes.first?.1 == Array(repeating: UInt8(i + 1), count: 64))
        }
        #expect(source.rgbaStorageObjectIdentifierForTest == original)
        _ = slow.place(source, drawnSize: size)
        #expect(slow.dirtyImages.asRects.map(\.slot) == [rect, rect])
        let both = drain(&slow)
        #expect(both.map(\.0) == dirty && slow.dirtyImages.isNone)
        for i in 0..<100 { paint(Rect(20, 20, 4, 4), UInt8(i)) }
        _ = slow.place(source, drawnSize: size)
        let blink = drain(&slow)
        #expect(blink.map(\.0) == [Rect(20, 20, 4, 4)])
        #expect(blink.first?.1 == Array(repeating: 99, count: 64))
        for i in 0..<70 {
            paint(Rect(UInt32(i % 16) * 8, UInt32(i / 16) * 8, 2, 2), UInt8(i + 10))
        }
        _ = stalled.place(source, drawnSize: size)
        let full = drain(&stalled)
        #expect(full.map(\.0) == [rect] && full.first?.1 == fb)
    }

    @Test func holdAllAndRefreshShownRejectPartialIncompatibleUpdates() throws {
        for backing in [ImageAtlas.Backing.cpu, .gpu] {
            var atlas = ImageAtlas()
            atlas.setBacking(backing)
            let a = pixels(8, 8), b = pixels(8, 8)
            let size = SIMD2<Float>(8, 8)
            let pa = atlas.placeAtFilteredHeld(a, drawnSize: size)
            let pb = atlas.placeAtFilteredHeld(b, drawnSize: size)
            var ha = try #require(pa?.held)
            var hb = try #require(pb?.held)
            atlas.endFrame()
            _ = drain(&atlas)
            #expect(atlas.canHold(ha) && atlas.allShownCurrent)
            let source = [UInt8](repeating: 172, count: 8 * 8 * 4)
            a.updateRects(width: 8, height: 8, src: source, rects: [Rect(2, 1, 3, 4)])
            b.setGamut(width: 8, height: 8, rgba: source, gamut: .displayP3)
            #expect(!atlas.allShownCurrent && !atlas.canHold(ha))
            let failed = atlas.tryRefreshShownInPlace()
            #expect(failed == nil && atlas.dirtyImages.isNone && atlas.copies == 2)
            b.set(width: 8, height: 8, rgba: source)
            let updated = atlas.tryRefreshShownInPlace()
            #expect(updated?.count == 2)
            #expect(atlas.allShownCurrent && !atlas.canHold(ha) && !atlas.canHold(hb))
            for change in updated ?? [] {
                ha.refreshGeneration(id: change.id, generation: change.generation)
                hb.refreshGeneration(id: change.id, generation: change.generation)
            }
            #expect(atlas.canHold(ha) && atlas.canHold(hb))
            let held = atlas.holdAll([ha, hb])
            #expect(held && atlas.copies == 4)
            let damage = atlas.dirtyImages.asRects
            #expect(damage.contains(.init(page: ha.placed.page, rect: Rect(2, 1, 3, 4), slot: ha.placed.rect)))
            #expect(damage.contains(.init(page: hb.placed.page, rect: hb.placed.rect, slot: hb.placed.rect)))
            _ = drain(&atlas)
            atlas.endFrame()
            b.set(width: 1, height: 1, rgba: [0, 0, 0, 255])
            let resized = atlas.tryRefreshShownInPlace()
            #expect(resized == nil)
            let rejected = atlas.holdAll([ha, hb])
            #expect(!rejected)
            atlas.endFrame()
            atlas.trimUnused()
            #expect(!atlas.hasSlot(a) && !atlas.hasSlot(b))
        }
    }

    @Test func stillMipsCanBeHeldAndAnimationsAlwaysNeedSelection() {
        let still = pixels(1, 1), motion = Pixels()
        let frames = (0..<2).map {
            AnimatedImageFrame(width: 4, height: 4, rgba: Data(repeating: UInt8($0), count: 64), durationSeconds: 0.5)
        }
        still.setDecoded(DecodedImage(id: "still", width: 4, height: 4, mips: [], frames: [frames[0]]))
        motion.setDecoded(DecodedImage(id: "animated", width: 4, height: 4, mips: [], frames: frames))
        var atlas = ImageAtlas()
        let held = atlas.placeAtFilteredHeld(still, drawnSize: SIMD2(2, 2), at: 0)
        #expect(held?.held != nil && held?.placed.rect.z == 2)
        let animated = atlas.placeAtFilteredHeld(motion, drawnSize: SIMD2(4, 4), at: 0)
        #expect(animated?.held == nil && animated?.nextDeadline == 0.5)
        atlas.endFrame()
        #expect(!atlas.allShownCurrent)
        let refresh = atlas.tryRefreshShownInPlace()
        #expect(refresh == nil)
    }

    @Test func pendingPatchesAreScopedToTheirSlotAndFullRecreationSeesCurrentPixels() throws {
        let a = pixels(16, 16), b = pixels(16, 16)
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let size = SIMD2<Float>(16, 16)
        _ = atlas.place(a, drawnSize: size)
        let other = atlas.place(b, drawnSize: size)
        let r = try #require(other?.rect)
        #expect(r.x == 16)
        _ = drain(&atlas)
        let bytes = [UInt8](repeating: 249, count: 16 * 16 * 4)
        b.updateRects(width: 16, height: 16, src: bytes, rects: [Rect(2, 3, 1, 2)])
        _ = atlas.place(b, drawnSize: size)
        b.updateRects(width: 16, height: 16, src: bytes, rects: [Rect(1, 2, 4, 4)])
        _ = atlas.place(b, drawnSize: size)
        #expect(atlas.dirtyImages.asRects == [.init(page: 0, rect: Rect(17, 2, 4, 4), slot: r)])
        let uploads = drain(&atlas, full: true)
        #expect(uploads.count == 2 && uploads.first { $0.0 == r }?.1 == b.rgbaBytes())
        b.updateRects(width: 16, height: 16, src: bytes, rects: [Rect(15, 15, .max, .max)])
        _ = atlas.place(b, drawnSize: size)
        b.set(width: 16, height: 16, rgba: bytes)
        _ = atlas.place(b, drawnSize: size)
        let final = drain(&atlas)
        #expect(final.map(\.0) == [r] && final.first?.1 == bytes)
    }

    @Test func runtimePatchEdgesAndRevisionDescribeTheChangedAreaOnly() throws {
        let source = pixels(64, 48)
        let runtime = Runtime(state: (), viewport: Vec2(64, 48), pixelScale: 1) { _, _ in
            el().size(64, 48).pixels(source)
        }
        let old = runtime.renderFrame(at: 0)
        var bytes = source.rgbaBytes()
        let idx = (4 * 64 + 3) * 4
        bytes.replaceSubrange(idx..<(idx + 4), with: [80, 120, 160, 200])
        source.updateRects(width: 64, height: 48, src: bytes, rects: [Rect(3, 4, 1, 1)])
        let next = runtime.renderFrame(at: 0.1)
        let patch = try #require(next.imagePatch)
        #expect(patch.fromRevision == old.imageRevision)
        #expect(patch.edges == SIMD4<Int>(3, 4, 4, 5))
        #expect(next.imagePagePatches.first??.edges == patch.edges)
        let offset = (4 * next.images.width + 3) * 4
        #expect(Array(next.images.texels[offset..<(offset + 4)]) == [80, 120, 160, 200])
        #expect(Array(old.images.texels[offset..<(offset + 4)]) == [0, 0, 0, 0])
    }
}
