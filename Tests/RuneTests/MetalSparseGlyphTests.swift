#if canImport(Metal) && canImport(QuartzCore)
import Metal
import Testing
@testable import Rune

@Suite("Metal sparse glyph pages")
struct MetalSparseGlyphTests {
    @Test func replayAndUnsubmittedReadersKeepTheirPackedPixels() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let uploader = AtlasUploader()
        let atlas = GlyphAtlas(width: 128, height: 513)
        atlas.releaseCPUPages()
        let slot = try #require(atlas.putBordered(px: 12, coverage: [UInt8](repeating: 233, count: 144)))
        func packet() -> RenderFrame {
            let snapshot = atlas.framePages()
            var frame = RenderFrame(width: 1, height: 1, glyphPages: snapshot.bases)
            frame.glyphPageRevisions = snapshot.revisions
            return frame
        }
        func read(_ texture: MTLTexture) -> [UInt8] {
            var data = [UInt8](repeating: 255, count: texture.width * texture.height)
            data.withUnsafeMutableBytes { bytes in
                texture.getBytes(bytes.baseAddress!, bytesPerRow: texture.width,
                                 from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
            return data
        }

        let first = packet()
        let original = try #require(try uploader.syncGlyphPages(device: device, frame: first).first)
        #expect(first.baseGlyphPages[0].materializedByteCount == nil)
        #expect(read(original) == first.baseGlyphPages[0].sparseMasks?.makeTexels())
        #expect(!atlas.pageNeedsUpload(0))
        let initialBytes = uploader.glyphUploadBytes
        #expect(atlas.writeBordered(slot: slot, px: 12, coverage: [UInt8](repeating: 125, count: 144)))
        let second = packet()
        let next = try #require(try uploader.syncGlyphPages(device: device, frame: second).first)
        #expect(original === next)
        #expect(uploader.glyphUploadBytes == initialBytes + 256)
        #expect(second.baseGlyphPages[0].materializedByteCount == nil)
        let old = read(next)
        #expect(old == second.baseGlyphPages[0].sparseMasks?.makeTexels())
        let command = try #require(queue.makeCommandBuffer())
        uploader.atlasesRead(by: command)
        _ = try uploader.syncGlyphPages(device: device, frame: second)
        #expect(uploader.glyphUploadBytes == initialBytes + 256)
        #expect(atlas.writeBordered(slot: slot, px: 12, coverage: [UInt8](repeating: 12, count: 144)))
        let third = packet()
        let fresh = try #require(try uploader.syncGlyphPages(device: device, frame: third).first)
        #expect(next !== fresh)
        #expect(read(next) == old)
        #expect(read(fresh) == third.baseGlyphPages[0].sparseMasks?.makeTexels())
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        let replay = try #require(try uploader.syncGlyphPages(device: device, frame: first).first)
        #expect(read(replay) == first.baseGlyphPages[0].sparseMasks?.makeTexels())
        #expect(first.baseGlyphPages[0].materializedByteCount == nil)
    }
}
#endif
