#if canImport(Metal)
import Foundation
import Testing
@preconcurrency import Metal
@testable import Rune

@Suite("Metal ordered queue uploads")
struct MetalUploadQueueTests {
    @Test func recordedBufferReadsSeeStagedWritesAndSwapOnlyWhenIdle() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let native = try #require(device.makeCommandQueue())
        let queue = MetalUploadQueue(native)
        let store = try MetalBufferStore(device: device, size: 16, usage: [.copySrc, .copyDst])
        #expect(try queue.writeBuffer(store, data: []) == .empty)
        #expect(try queue.writeBuffer(store, data: [1, 2, 3, 4]) == .inPlace)
        let previous = store.snapshot()
        #expect(try queue.writeBuffer(store, data: [5, 6, 7, 8]) == .renamed)
        #expect(Array(previous.bytes.prefix(4)) == [1, 2, 3, 4])
        let copy = try queue.makeRecording()
        let destination = try #require(device.makeBuffer(length: 16, options: .storageModeShared))
        let source = store.snapshot()
        let input = try #require(source.metalBuffer)
        let blit = try #require(copy.commandBuffer.makeBlitCommandEncoder())
        blit.copy(from: input, sourceOffset: 0, to: destination, destinationOffset: 0, size: 16)
        blit.endEncoding()
        #expect(try queue.writeBuffer(store, offset: 8, data: [9, 10, 11, 12]) == .staged)
        #expect(queue.hasPendingUploads && queue.recordingCount == 1)
        #expect(throws: GpuValidationError.self) { try queue.submit([copy, copy]) }
        #expect(!copy.submitted && queue.hasPendingUploads)
        let submitted = try queue.submit([copy])
        #expect(copy.submitted && !queue.hasPendingUploads && queue.recordingCount == 0)
        #expect(throws: GpuValidationError.self) { try queue.submit([copy]) }
        let ready = MetalResourceUseCounter()
        queue.onSubmittedWorkDone { ready.increment() }
        #expect(ready.activeCount == 0)
        #expect(queue.poll(wait: true) == submitted)
        try #require(copy.commandBuffer.status == .completed)
        #expect(ready.activeCount == 1)
        let bytes = UnsafeRawBufferPointer(start: destination.contents(), count: 16)
        #expect(Array(bytes[0..<4]) == [5, 6, 7, 8])
        #expect(Array(bytes[8..<12]) == [9, 10, 11, 12])
        withExtendedLifetime(source) {}
    }

    @Test func sharedPartialTextureWriteClearsUninitializedNeighborsAndHonorsStride() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let native = try #require(device.makeCommandQueue())
        let queue = MetalUploadQueue(native)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                  width: 3, height: 2, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let tracker = LazyTextureInit.Tracker(mips: 1, layers: 1)
        let uses = MetalResourceUseCounter()
        let binding = try MetalTextureBinding(texture, format: .rgba8Unorm, usage: [.copyDst, .textureBinding],
                                              uses: uses, initialization: tracker)
        let bytes: [UInt8] = [1, 2, 3, 4, 50, 100, 150, 255, 0, 0, 0, 0, 75, 125, 175, 255]
        let write = try queue.writeTexture(binding, origin: .init(x: 1, y: 0), size: .init(width: 1, height: 2),
                                           layout: .init(offset: 4, bytesPerRow: 8), data: bytes)
        #expect(write == .staged && queue.hasPendingUploads)
        let serial = try queue.submit()
        #expect(queue.poll(wait: true) == serial && !tracker.hasUninit)
        var pixels = [UInt8](repeating: 200, count: 24)
        pixels.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress {
                texture.getBytes(base, bytesPerRow: 12, from: MTLRegionMake2D(0, 0, 3, 2), mipmapLevel: 0)
            }
        }
        #expect(pixels == [0, 0, 0, 0, 50, 100, 150, 255, 0, 0, 0, 0,
                           0, 0, 0, 0, 75, 125, 175, 255, 0, 0, 0, 0])
        let replacement = [UInt8](repeating: 100, count: 24)
        let direct = try queue.writeTexture(binding, size: .init(width: 3, height: 2),
                                            layout: .init(bytesPerRow: 12), data: replacement)
        #expect(direct == .inPlace)
        #expect(uses.activeCount == 0 && !queue.hasPendingUploads)
    }
}
#endif
