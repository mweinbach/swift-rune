import Foundation
import Testing
@testable import Rune

@Suite("Image page damage")
struct ImageDirtyPageTests {
    private func make(_ width: UInt32, _ height: UInt32) -> Pixels {
        Pixels.fromRGBA(width: width, height: height, rgba: [UInt8](repeating: 130, count: Int(width * height * 4)))
    }

    private func place(_ source: Pixels, in atlas: inout ImageAtlas) throws -> Int {
        let size = source.size
        let result = atlas.place(source, drawnSize: [Float(size.width), Float(size.height)])
        return try #require(result).page
    }

    private func fullPage(_ atlas: ImageAtlas, _ index: Int) -> DirtyImages {
        let page = atlas.pages[index]
        let bounds = SIMD4<UInt32>(0, 0, page.width, page.height)
        return .rects([DirtyAtlasRect(page: index, rect: bounds, slot: bounds)])
    }

    private func drain(_ atlas: inout ImageAtlas) {
        var pages: [Int] = []
        atlas.takeDirtyPages(&pages)
        for index in pages {
            atlas.drainPageUploads(at: index) { _, _, _, _, _ in }
        }
        #expect(atlas.dirtyImages.isNone)
    }

    @Test func creationGrowthAndDrop() throws {
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let small = make(64, 64)
        let first = try place(small, in: &atlas)
        try #require(first == 0)
        let h = atlas.pages[0].height
        #expect(atlas.dirtyImages == fullPage(atlas, 0))
        drain(&atlas)
        let tall = make(IMAGE_ATLAS_SIZE, 256)
        let grown = try place(tall, in: &atlas)
        try #require(grown == 0)
        #expect(atlas.pages[0].height > h)
        #expect(atlas.dirtyImages == fullPage(atlas, 0))
        drain(&atlas)

        do {
            let dedicated = make(IMAGE_ATLAS_SIZE + 16, 128)
            defer { withExtendedLifetime(dedicated) {} }
            let other = try place(dedicated, in: &atlas)
            try #require(other == 1)
            #expect(atlas.dirtyImages == fullPage(atlas, 1))
            atlas.endFrame()
            drain(&atlas)
        }

        _ = try place(small, in: &atlas)
        _ = try place(tall, in: &atlas)
        atlas.endFrame()
        #expect(atlas.dirtyImages.isWhole)
        drain(&atlas)
        atlas.invalidate()
        #expect(atlas.dirtyImages.isWhole)
        drain(&atlas)
        let cleared = atlas.clear()
        #expect(cleared && atlas.dirtyImages.isWhole)
        drain(&atlas)
        withExtendedLifetime((small, tall)) {}
    }

    @Test func emptyInvalidationAndRepeatedClear() throws {
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        atlas.invalidate()
        #expect(atlas.dirtyImages.isNone)
        let empty = atlas.clear()
        #expect(!empty && atlas.dirtyImages.isNone)
        let sample = make(32, 32)
        _ = try place(sample, in: &atlas)
        drain(&atlas)
        let cleared = atlas.clear()
        #expect(cleared && atlas.dirtyImages.isWhole)
        // Clearing a second time cannot discard the unconsumed invalidation.
        atlas.clear()
        #expect(atlas.dirtyImages.isWhole)
        drain(&atlas)
        atlas.invalidate()
        #expect(atlas.dirtyImages.isNone)
    }

    @Test func adoptedTextureReplacementDirtiesOnlyThatPage() throws {
        let lifetime = GpuImageLifetime()
        defer { withExtendedLifetime(lifetime) {} }
        let device: UInt64 = 0xa771_6615
        for compressed in [false, true] {
            var atlas = ImageAtlas()
            atlas.setBacking(.gpu)
            atlas.setGpuDeviceKey(device)
            let source = Pixels()
            let state = CachedImageState(id: ImageId(bytes: Array(repeating: compressed ? 1 : 2, count: 32)))
            source.cacheRetainOwner = state
            var original: Int?
            for byte: UInt8 in [18, 54] {
                let image: DecodedImage
                if compressed {
                    let block = Blocks(format: .bc7, size: [256, 128],
                                       levels: [Array(repeating: byte, count: 64 * 32 * 16)])
                    image = try DecodedImage(id: "blocks", blocks: block)
                } else {
                    let mip = ImageMipLevel(width: 256, height: 128, rgba: Data(repeating: byte, count: 256 * 128 * 4))
                    image = DecodedImage(id: "head", width: 256, height: 128, mips: [mip])
                }
                source.setDecoded(image)
                let stored = state.gpu.publishEntry(deviceKey: device, generation: source.generation,
                                                    alive: lifetime, handle: byte)
                try #require(stored)
                let index = try place(source, in: &atlas)
                if let original { #expect(index == original) } else { original = index }
                #expect(atlas.pages[index].dirty == nil)
                #expect(atlas.pages[index].imageTextureSource?.isUploaded == true)
                #expect((atlas.pages[index].imageTextureSource?.blockMeta != nil) == compressed)
                #expect(atlas.dirtyImages == fullPage(atlas, index))
                drain(&atlas)
                atlas.endFrame()
            }
        }
    }

    @Test func uploadsPreserveUnaffectedRevisionsAndRejectSkippedGrowth() throws {
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let uploads = ImagePageUploads()
        func snapshot() throws -> RenderFrame {
            let upload = try uploads.upload(&atlas, limit: 4096, retainingCPU: false,
                resize: { _ in }, prepare: { _, _, action in action == .keep },
                write: { _, _, _ in })
            return try uploads.withBinding(upload) {
                uploads.bindingFrame(RenderFrame(width: 20, height: 20, instances: []))
            }
        }

        let small = make(64, 64), tall = make(IMAGE_ATLAS_SIZE, 256), other = make(IMAGE_ATLAS_SIZE + 16, 128)
        defer { withExtendedLifetime((small, tall, other)) {} }
        _ = try place(small, in: &atlas)
        let first = try snapshot()
        _ = try place(tall, in: &atlas)
        let grown = try snapshot()
        #expect(HardwareFrameDamage.imageChanges(grown, previous: first.imagePageRevisions) == fullPage(atlas, 0))
        _ = try place(other, in: &atlas)
        let added = try snapshot()
        #expect(added.imagePageRevisions.first == grown.imagePageRevisions.first)
        let next = HardwareFrameDamage.imageChanges(added, previous: grown.imagePageRevisions)
        #expect(next == fullPage(atlas, 1))
        #expect(HardwareFrameDamage.imageChanges(added, previous: first.imagePageRevisions).isWhole)
    }
}
