#if canImport(Metal)
import Foundation
import Testing
@preconcurrency import Metal
@testable import Rune

@Suite("Metal shared textures initialize at first use")
struct MetalSharedInitTests {
    private func queue() -> MetalUploadQueue? {
        guard let device = MTLCreateSystemDefaultDevice(), usesSharedTextures(device),
              let native = device.makeCommandQueue() else { return nil }
        return MetalUploadQueue(native)
    }

    private func atlas(_ queue: MetalUploadQueue, mips: UInt32 = 1) throws -> MetalTextureResource {
        let image = try queue.makeTexture(.init(format: .r8Unorm, size: .init(width: 8, height: 8), mips: mips),
                                          usage: [.copyDst, .textureBinding, .renderAttachment])
        try #require(image.plan.shared)
        return image
    }

    private func pollute(_ image: MetalTextureResource, mip: Int = 0, stride: Int = 1) {
        let texture = image.texture, width = texture.width >> mip, height = texture.height >> mip
        [UInt8](repeating: 238, count: width * height * stride).withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: mip,
                            withBytes: $0.baseAddress!, bytesPerRow: stride * width)
        }
    }

    private func read(_ image: MetalTextureResource, mip: Int = 0, stride: Int = 1) -> [UInt8] {
        let texture = image.texture, width = texture.width >> mip, height = texture.height >> mip
        var bytes = [UInt8](repeating: 197, count: width * height * stride)
        bytes.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: width * stride,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: mip)
        }
        return bytes
    }

    private func load(_ image: MetalTextureResource, into commands: MetalRecordedCommands,
                      mip: Int = 0, discard: Bool = false) throws {
        let descriptor = MTLRenderPassDescriptor()
        let target = try #require(descriptor.colorAttachments[0])
        target.texture = image.texture
        target.level = mip
        target.loadAction = .load
        target.storeAction = discard ? .dontCare : .store
        try commands.withRenderPass(descriptor, context: .init(colorFormats: [.r8Unorm]), targets: [image]) { _ in }
    }

    @Test func changingOnlyAnOffsetChecksDiscardedTextureViewsAgain() throws {
        guard let queue = queue() else { return }
        let image = try atlas(queue)
        let view = try image.makeView()
        let tracker = try #require(view.initialization)
        let commands = try queue.makeRecording()
        let device = image.texture.device
        let buffer = try #require(device.makeBuffer(length: 512, options: .storageModeShared))
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .fragment, type: .buffer(type: .uniform, hasDynamicOffset: true)),
            .init(binding: 1, visibility: .fragment, type: .texture())
        ]], features: [])
        let group = try MetalBindGroup(device: device, layout: layout, group: 0, resources: [
            0: .buffer(.init(buffer, usage: .uniform, size: 256)), 1: .texture(view)
        ])
        let bindings = try MetalPassBindings(commandBuffer: commands.commandBuffer, layout: layout)
        #expect(tracker.hasUninit)
        #expect(try bindings.setBindGroup(group, index: 0, offsets: [0]))
        #expect(!tracker.hasUninit)
        tracker.markDiscarded(.init(mip: 0, layer: 0))
        #expect(tracker.hasUninit)
        #expect(try bindings.setBindGroup(group, index: 0, offsets: [256]))
        #expect(!tracker.hasUninit)
        try queue.submit([commands])
        commands.commandBuffer.waitUntilCompleted()
        #expect(commands.commandBuffer.status == .completed)
    }

    @Test func freshFullAndPartialWritesDoNotClearOtherMips() throws {
        guard let queue = queue() else { return }
        let image = try atlas(queue, mips: 2)
        pollute(image)
        pollute(image, mip: 1)
        let bytes = (0..<64).map { UInt8($0 + 1) }
        let view = try image.makeView()
        #expect(try queue.writeTexture(view, size: .init(width: 8, height: 8),
                                        layout: .init(bytesPerRow: 8), data: bytes) == .inPlace)
        #expect(read(image) == bytes)
        #expect(read(image, mip: 1) == [UInt8](repeating: 238, count: 16))
        #if DEBUG
        #expect(image.sharedZeroCount == 0)
        #endif
        let second = try image.makeView(range: .init(baseMipLevel: 1, mipLevelCount: 1))
        #expect(try queue.writeTexture(second, origin: .init(x: 1, y: 1), size: .init(width: 1, height: 1),
                                        layout: .init(), data: [35]) == .inPlace)
        var expected = [UInt8](repeating: 0, count: 16)
        expected[5] = 35
        #expect(read(image, mip: 1) == expected)
        #expect(read(image) == bytes)
        #if DEBUG
        #expect(image.sharedZeroCount == 1)
        #endif
    }

    @Test func dropOrSubmitFullCopyBeforeIndependentLoad() throws {
        guard let queue = queue() else { return }
        let buffer = try MetalBufferStore(device: queue.device, size: 2048, usage: [.copySrc, .copyDst])
        _ = try queue.writeBuffer(buffer, data: [UInt8](repeating: 29, count: 2048))
        for submitCopy in [false, true] {
            let image = try atlas(queue)
            pollute(image)
            let readback = try queue.makeRecording()
            try load(image, into: readback)
            var upload: MetalRecordedCommands? = try queue.makeRecording()
            try upload?.withBlits { batch in
                try batch.copyBufferToTexture(from: buffer, layout: .init(bytesPerRow: 256),
                                              to: .init(image), size: .init(width: 8, height: 8))
            }
            #expect(image.initialization?.hasUninit == true)
            let serial: UInt64
            if submitCopy {
                serial = try queue.submit([try #require(upload), readback])
            } else {
                upload = nil
                serial = try queue.submit([readback])
            }
            #expect(queue.poll(wait: true) == serial)
            #expect(readback.commandBuffer.status == .completed)
            #expect(read(image) == [UInt8](repeating: submitCopy ? 29 : 0, count: 64))
            #if DEBUG
            #expect(image.sharedZeroCount == (submitCopy ? 0 : 1))
            #endif
            #expect(image.initialization?.hasUninit == false)
        }
    }

    @Test func discardedPassIsClearedBeforeLoadInTheSameStream() throws {
        guard let queue = queue() else { return }
        let image = try atlas(queue)
        _ = try queue.writeTexture(image.makeView(), size: .init(width: 8, height: 8),
                                   layout: .init(bytesPerRow: 8), data: [UInt8](repeating: 134, count: 64))
        let commands = try queue.makeRecording()
        try load(image, into: commands, discard: true)
        try load(image, into: commands)
        let serial = try queue.submit([commands])
        #expect(queue.poll(wait: true) == serial)
        #expect(commands.commandBuffer.status == .completed)
        #expect(read(image) == [UInt8](repeating: 0, count: 64))
        #if DEBUG
        #expect(image.sharedZeroCount == 0)
        #endif
    }

    @Test func copyWithoutCopySourceGrowsAndZeroesUnusedRows() throws {
        guard let queue = queue() else { return }
        func image(_ height: UInt32) throws -> MetalTextureResource {
            try queue.makeTexture(.init(format: .rgba8Unorm, size: .init(width: 64, height: height)),
                                  usage: [.copyDst, .textureBinding])
        }
        let original = try image(64), grown = try image(128)
        let fill = [UInt8](repeating: 132, count: 64 * 64 * 4)
        let zeroes = [UInt8](repeating: 0, count: fill.count)
        pollute(original, stride: 4)
        pollute(grown, stride: 4)
        #expect(queue.tryCopySharedTextureRows(from: original, to: grown, rows: 64))
        #expect(read(grown, stride: 4) == zeroes + zeroes)
        #expect(original.initialization?.hasUninit == true)
        let view = try original.makeView()
        #expect(try queue.writeTexture(view, size: .init(width: 64, height: 64),
                                        layout: .init(bytesPerRow: 256), data: fill) == .inPlace)
        pollute(grown, stride: 4)
        #expect(queue.tryCopySharedTextureRows(from: original, to: grown, rows: 64))
        #expect(!queue.hasPendingUploads)
        #expect(grown.initialization?.hasUninit == false)
        #expect(read(grown, stride: 4) == fill + zeroes)
    }
}
#endif
