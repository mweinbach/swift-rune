import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Runtime image compaction and retained presenter streams")
struct RuntimeImageShelfTests {
    private func bitmap(_ w: Int, _ h: Int, _ byte: UInt8) -> RGBA8Atlas {
        RGBA8Atlas(width: w, height: h, texels: [UInt8](repeating: byte, count: w * h * 4))
    }

    @Test func croppedSourcesMoveButScreenSpaceTilesRemainFixed() {
        let repair = ImageShelfRemap([
            .init(page: 1, old: [40, 320, 64, 96], new: [0, 64, 64, 96])
        ])
        let crop = RenderInstance(border: [40, 320, 104, 416], params: [1, KIND_IMAGE, 0, 1], uv: [48.5, 340.25, 12, 14])
        var tile = crop
        tile.params.w = Float(IMAGE_WRAP_MIRROR)
        let differentPage = RenderInstance(params: [0, KIND_IMAGE, 0, 1], uv: crop.uv)
        let fractional = RenderInstance(params: [1.5, KIND_IMAGE, 0, 1], uv: crop.uv)
        let neighbor = RenderInstance(params: crop.params, uv: [104, 340, 32, 32])
        let glyph = RenderInstance(params: [1, KIND_GLYPH, 0, 1], uv: crop.uv)
        let unaffected = [differentPage, fractional, neighbor, glyph]
        #expect(!repair.needsRemap(unaffected))
        var draws = [crop, tile] + unaffected
        let changed = repair.remap(&draws)
        #expect(changed)
        #expect(draws[0].uv == [8.5, 84.25, 12, 14] && draws[0].border == [0, 64, 64, 160])
        #expect(draws[1].uv == draws[0].uv && draws[1].border == tile.border)
        #expect(Array(draws.dropFirst(2)) == unaffected)
    }

    @Test(arguments: [false, true])
    func staticSlotVersionsFollowShelfRepackAcrossCpuAndSparseBacking(_ cpu: Bool) {
        var packer = WindowImageAtlas.Packer(backing: cpu ? .cpu : .gpu)
        let former = bitmap(640, 360, 7), active = bitmap(640, 360, 22), thumb = bitmap(200, 200, 44)
        packer.beginPaint()
        _ = packer.insert(former)
        let small = packer.insert(thumb)
        let large = packer.insert(active)
        packer.finishPixelPaint()
        let prior = packer.atlas
        let version = packer.version(at: large)
        packer.beginPaint()
        _ = packer.insert(active)
        _ = packer.insert(thumb)
        packer.finishPixelPaint()
        let changes = packer.restWithMoves()
        #expect(changes == [RelocatedSlot(page: 0, old: [0, 360, 640, 360], new: [0, 0, 640, 360])])
        #expect(packer.layoutGen == 1 && packer.dirtyImages.isWhole)
        #expect(packer.atlas.height == 512 && packer.atlas.texels[0] == 22)
        #expect(packer.atlas.texels[640 * 4] == 44)
        #expect(prior.height == 1_024 && prior.texels[360 * 4_096] == 22)
        packer.beginPaint()
        let sameSmall = packer.insert(thumb)
        let compacted = packer.insert(active)
        #expect(small == sameSmall)
        #expect(compacted.edges == [0, 0, 640, 360])
        #expect(packer.version(at: compacted) == version && packer.version(at: large) == 0)
        packer.finishPixelPaint()
    }

    @Test func activeTrimShrinksLargeSpareRowsWithoutMovingLiveTexels() {
        var packer = WindowImageAtlas.Packer(backing: .gpu)
        let pin = bitmap(1_024, 32, 22), burst = bitmap(1_024, 704, 44)
        packer.beginPaint()
        let before = packer.insert(pin)
        _ = packer.insert(burst)
        packer.finishPixelPaint()
        packer.beginPaint()
        _ = packer.insert(pin)
        packer.finishPixelPaint()
        #expect(packer.atlas.height == 1_024)
        packer.trimUnused()
        #expect(packer.atlas.height == 64 && packer.layoutGen == 0)
        let bounds = SIMD4<UInt32>(0, 0, IMAGE_ATLAS_SIZE, 64)
        #expect(packer.dirtyImages == .rects([DirtyAtlasRect(page: 0, rect: bounds, slot: bounds)]))
        let next = packer.insert(pin)
        #expect(next == before && packer.atlas.texels.first == 22)
    }

    @Test(arguments: [false, true])
    func restRepairsSavedBaseLayerAndRecompositedImageBeforeNextPaint(_ cpu: Bool) throws {
        let pixels = Pixels.fromRGBA(width: 640, height: 360, rgba: [UInt8](repeating: 179, count: 640 * 360 * 4))
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(240, 100), pixelScale: 1) { _, _ in
            row().sizeFull()
                .child(el().key("base").size(80, 45).pixels(pixels))
                .child(el().key("sliding").size(80, 45).pixels(pixels)
                    .retainedLayer(RetainedLayerSpec(id: 1, translation: Vec2(8, 4))))
        }
        runtime.setRendererKind(cpu ? .cpu : .gpu)
        _ = runtime.imagePacker.insert(bitmap(640, 360, 19))
        runtime.imagePacker.finishPixelPaint()
        let first = runtime.renderFrame(at: 0)
        let bridge = try #require(runtime.presentBridge)
        let saved = try #require(runtime.presentLayerContent(1))
        let baseRev = bridge.baseStreamRev
        let commits = runtime.commitCount
        #expect(first.images.height == 1_024)
        #expect(saved.instances.first { $0.params.y == KIND_IMAGE }?.uv.y == 360)
        let initialDraws = first.instances.filter { $0.params.y == KIND_IMAGE }
        #expect(initialDraws.count == 2 && initialDraws.allSatisfy { $0.uv.y == 360 })
        runtime.rest()
        let current = try #require(runtime.retainedFrame)
        let layer = try #require(runtime.presentLayerContent(1))
        #expect(current.images.height == 512 && current.images.texels.first == 179)
        #expect(current.imageRevision != first.imageRevision && current.imageDamage.isWhole)
        #expect(first.images.height == 1_024 && first.images.texels[360 * 4_096] == 179)
        #expect(current.instances.filter { $0.params.y == KIND_IMAGE }.allSatisfy { $0.uv.y == 0 })
        #expect(bridge.baseInstances.first { $0.params.y == KIND_IMAGE }?.uv.y == 0)
        #expect(layer.instances.first { $0.params.y == KIND_IMAGE }?.uv.y == 0)
        #expect(layer.contentHash != saved.contentHash && layer.contentHash == bridge.committed[1]?.contentHash)
        #expect(bridge.baseStreamRev == baseRev &+ 1)
        _ = try #require(runtime.presentSendProperty(.setTranslation(id: 1, target: Vec2(16, 8), spring: nil)))
        let updated = runtime.renderFrame(at: 0.1)
        let images = updated.instances.filter { $0.params.y == KIND_IMAGE }
        #expect(images.count == 2 && images.allSatisfy { $0.uv.y == 0 })
        #expect(updated.images.height == 512 && updated.images.texels.first == 179)
        #expect(runtime.commitCount == commits)
    }
}
