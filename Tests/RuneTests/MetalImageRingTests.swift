#if canImport(Metal)
import Testing
@preconcurrency import Metal
@testable import Rune

@Suite("Shared Metal image publication")
struct MetalImageRingTests {
    private func bytes(_ texture: MTLTexture, _ rect: SIMD4<UInt32>) -> [UInt8] {
        var data = [UInt8](repeating: 0xff, count: Int(rect.z * rect.w) * 4)
        let region = MTLRegionMake2D(Int(rect.x), Int(rect.y), Int(rect.z), Int(rect.w))
        data.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: Int(rect.z) * 4, from: region, mipmapLevel: 0)
        }
        return data
    }

    @Test func copyReadsOnlyInitializedTexelsAndNeverOverwritesABusyDestination() throws {
        guard let device = MTLCreateSystemDefaultDevice(), usesSharedTextures(device) else { return }
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        func make() throws -> MetalTextureResource {
            try queue.makeTexture(.init(format: .rgba8Unorm, size: .init(width: 8, height: 8)),
                                  usage: [.textureBinding, .copyDst], features: [])
        }
        let source = try make(), destination = try make()
        let uses = try #require(source.uses), target = try #require(destination.uses)
        initSharedTextureZero(source)
        initSharedTextureZero(destination)
        initSharedTextureZero(destination)
        #expect(source.sharedZeroCount == 1 && destination.sharedZeroCount == 1)
        let color: [UInt8] = [43, 21, 76, 255]
        #expect(writeSharedTextureDisjoint(source, mipLevel: 0, origin: .init(x: 2, y: 3),
                                           data: color, layout: .init(), size: .init(width: 1, height: 1)))
        uses.increment()
        var captured = sharedTextureFence(source)
        #expect(!isSharedTextureFenceComplete(source, fence: &captured))
        target.increment()
        #expect(!copySharedTextureRect(from: source, to: destination, x: 2, y: 3, width: 1, height: 1))
        target.decrement()
        #expect(copySharedTextureRect(from: source, to: destination, x: 2, y: 3, width: 1, height: 1))
        #expect(!copySharedTextureRect(from: source, to: destination, x: 8, y: 3, width: 1, height: 1))
        #expect(bytes(destination.texture, [2, 3, 2, 1]) == color + [0, 0, 0, 0])
        uses.decrement()
        #expect(isSharedTextureFenceComplete(source, fence: &captured))
        #expect(captured == .idle)
    }

    @Test func streamingOverwritesReuseTheSameBoundedTextureSet() throws {
        guard let device = MTLCreateSystemDefaultDevice(), usesSharedTextures(device) else { return }
        let queue = try #require(device.makeCommandQueue())
        let uploader = AtlasUploader()
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let pixels = Pixels()
        var readers: [MTLCommandBuffer] = []
        var allocations = Set<ObjectIdentifier>()
        let initialWaits = metalSharedTextureWaits()
        for frame in 0..<600 {
            if readers.count == 3 {
                let oldest = readers.removeFirst()
                oldest.commit()
                oldest.waitUntilCompleted()
            }
            let color = [UInt8](repeating: UInt8(truncatingIfNeeded: frame), count: 16 * 16 * 4)
            pixels.set(width: 16, height: 16, rgba: color)
            let placed = atlas.place(pixels, drawnSize: [16, 16])
            let location = try #require(placed)
            _ = takeImageUploadThreadCounters()
            _ = try uploader.uploadDirect(device: device, images: &atlas, retainingCPU: false)
            let stats = takeImageUploadThreadCounters()
            let current = uploader.imageTextures[location.page]
            allocations.insert(ObjectIdentifier(current))
            #expect(bytes(current, location.rect) == color)
            #if DEBUG
            #expect(stats.ringCatchupBytes == 0)
            if frame > 0 { #expect(stats.ringRotations == 1) }
            if frame > 3 { #expect(stats.texturesCreated == 0) }
            #endif
            let next = try #require(queue.makeCommandBuffer())
            uploader.atlasesRead(by: next)
            readers.append(next)
            atlas.endFrame()
        }
        for command in readers {
            command.commit()
            command.waitUntilCompleted()
        }
        #expect(allocations.count == 3)
        #expect(metalSharedTextureWaits() == initialWaits)
        #expect(try uploader.pruneDirect(device: device, atlas: atlas))
        #expect(uploader.imageSpareUsage.count == 0 && uploader.imageTextures.count == 1)
    }

    @Test func fourSuccessiveSubrectanglesSurviveUncommittedReaders() throws {
        guard let device = MTLCreateSystemDefaultDevice(), usesSharedTextures(device) else { return }
        let queue = try #require(device.makeCommandQueue())
        let uploader = AtlasUploader()
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        var expected = [UInt8](repeating: 0, count: 32 * 32 * 4)
        let pixels = Pixels.fromRGBA(width: 32, height: 32, rgba: expected)
        var snapshots: [(MTLCommandBuffer, MTLTexture, [UInt8])] = []
        for frame in 0...4 {
            if frame > 0 {
                let x = ((frame - 1) % 2) * 16, y = ((frame - 1) / 2) * 16
                for row in y..<(y + 16) {
                    let start = (row * 32 + x) * 4
                    expected.replaceSubrange(start..<(start + 64), with: repeatElement(UInt8(frame), count: 64))
                }
                pixels.updateRects(width: 32, height: 32, src: expected,
                                   rects: [[UInt32(x), UInt32(y), 16, 16]])
            }
            let placed = atlas.place(pixels, drawnSize: [32, 32])
            let location = try #require(placed)
            _ = try uploader.uploadDirect(device: device, images: &atlas, retainingCPU: false)
            let command = try #require(queue.makeCommandBuffer())
            uploader.atlasesRead(by: command)
            snapshots.append((command, uploader.imageTextures[location.page], expected))
            for (_, texture, recorded) in snapshots {
                #expect(bytes(texture, location.rect) == recorded)
            }
            atlas.endFrame()
        }
    }
}
#endif
