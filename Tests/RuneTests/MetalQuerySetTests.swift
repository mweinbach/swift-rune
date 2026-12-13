#if canImport(Metal) && (os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
import Foundation
@preconcurrency import Metal
import Testing
@testable import Rune

@Suite("Metal query storage and readback")
struct MetalQuerySetTests {
    @Test func visibilityLifetimeAndAlignedResolve() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let queries = try MetalQuerySet(device: device, kind: .occlusion, count: 3)
        let texture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 8, height: 8, mipmapped: false)
        texture.usage = [.renderTarget]
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = try #require(device.makeTexture(descriptor: texture))
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        var slots = try queries.attachOcclusion(to: pass)
        #expect(pass.visibilityResultBuffer?.length == 24)
        let render = try #require(command.makeRenderCommandEncoder(descriptor: pass))
        try slots.begin(0, on: render)
        try slots.end(on: render)
        try slots.begin(2, on: render)
        let unfinished = slots.finish(on: render)
        #expect(unfinished == 2)
        render.endEncoding()
        let destination = try #require(device.makeBuffer(length: 512, options: .storageModeShared))
        memset(destination.contents(), 0xbb, destination.length)
        let blit = try #require(command.makeBlitCommandEncoder())
        #expect(throws: MetalWriteCheck.WriteError.self) {
            try queries.resolve(first: 0, count: 1, to: destination, offset: 8, usage: .queryResolve, on: blit)
        }
        try queries.resolve(first: 0, count: 1, to: destination, offset: 256, usage: .queryResolve, on: blit)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        #expect(command.status == .completed)
        let words = destination.contents().assumingMemoryBound(to: UInt64.self)
        #expect(words[31] == 0xbbbb_bbbb_bbbb_bbbb)
        #expect(words[32] == 0)
        #expect(words[33] == 0xbbbb_bbbb_bbbb_bbbb)
    }

    @Test func stageAndCommandTimestamps() throws {
        guard let device = MTLCreateSystemDefaultDevice(), MetalCounterCapabilities(device: device).timestampStage else { return }
        let queue = try #require(device.makeCommandQueue())
        let queries = try MetalQuerySet(device: device, kind: .timestamp, count: 3)
        let pass = MTLComputePassDescriptor()
        #expect(throws: GpuValidationError.self) {
            try queries.attachTimestamps(to: pass, beginning: 2, end: 2)
        }
        try queries.attachTimestamps(to: pass, beginning: 1, end: 2)
        #expect(pass.sampleBufferAttachments[0].startOfEncoderSampleIndex == 1)
        #expect(pass.sampleBufferAttachments[0].endOfEncoderSampleIndex == 2)
        let command = try #require(queue.makeCommandBuffer())
        try queries.writeTimestamp(0, into: command)
        let destination = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
        let blit = try #require(command.makeBlitCommandEncoder())
        try queries.resolve(first: 0, count: 1, to: destination, offset: 0, usage: .queryResolve, on: blit)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        #expect(command.status == .completed)
        #expect(destination.contents().load(as: UInt64.self) != UInt64.max)
    }
}
#endif
