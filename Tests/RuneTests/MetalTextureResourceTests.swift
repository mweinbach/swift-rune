#if canImport(Metal)
@preconcurrency import Metal
import Testing
@testable import Rune

@Suite("Metal texture storage and transfer encoders")
struct MetalTextureResourceTests {
    @Test func disjointPartialWriteWaitsForInitialClearAndNeverOpensABlitEncoder() throws {
        guard let device = MTLCreateSystemDefaultDevice(), usesSharedTextures(device) else { return }
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let tex = try queue.makeTexture(.init(format: .rgba8Unorm, size: .init(width: 8, height: 8)),
                                        usage: [.textureBinding, .copyDst], features: [])
        let uses = try #require(tex.uses)
        func write(_ x: UInt32) -> Bool {
            writeSharedTextureDisjoint(tex, mipLevel: 0, origin: .init(x: x, y: 1),
                                       data: [1, 2, 3, 4], layout: .init(), size: .init(width: 1, height: 1))
        }
        let encoders = metalDeviceBlitEncodersCreated(device)
        uses.increment()
        #expect(!isSharedTextureIdle(tex))
        #expect(!write(0))
        uses.decrement()
        #expect(isSharedTextureIdle(tex) && write(0))
        uses.increment()
        #expect(write(1))
        #expect(!write(8))
        uses.decrement()
        #expect(!queue.hasPendingUploads)
        #expect(metalDeviceBlitEncodersCreated(device) == encoders)
        var row = [UInt8](repeating: 255, count: 32)
        row.withUnsafeMutableBytes {
            tex.texture.getBytes($0.baseAddress!, bytesPerRow: 32,
                                 from: MTLRegionMake2D(0, 1, 8, 1), mipmapLevel: 0)
        }
        #expect(row == [1,2,3,4,1,2,3,4] + Array(repeating: 0, count: 24))
    }

    @Test func allCoreFormatsAllocateAndEveryColorFormatRoundTripsItsExactBytes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let extent = GpuExtent3D(width: 4, height: 4)
        let formats = GpuTextureFormat.allCases.filter { $0.requiredFeatures.isEmpty }
        #expect(formats.count == 42)
        for format in formats {
            let usage: GpuTextureUsage = format.isDepthStencil ? [.textureBinding, .renderAttachment] : .sampleAndCopy
            let tex = try queue.makeTexture(.init(format: format, size: extent), usage: usage, features: [])
            let view = try tex.makeView()
            #expect(view.texture === tex.texture)
            if format.isDepthStencil {
                #expect(tex.plan.lazyClear == !format.isCombinedDepthStencil)
                if format.isCombinedDepthStencil {
                    let stencil = try tex.makeView(range: .init(aspect: .stencilOnly))
                    #expect(stencil.texture.pixelFormat.rawValue == 261)
                }
                continue
            }
            let pitch = try #require(format.blockCopySize()) * extent.width
            let payload = (0..<Int(pitch * extent.height)).map { UInt8(($0 * 29 + 7) & 63) }
            let result = try MetalBufferStore(device: device, size: 1024, usage: [.mapRead, .copyDst])
            let upload = try queue.writeTexture(view, size: extent, layout: .init(bytesPerRow: pitch), data: payload)
            #expect(upload == .staged)
            let rec = try queue.makeRecording()
            try rec.withBlits {
                try $0.copyTextureToBuffer(from: .init(tex), to: result, layout: .init(bytesPerRow: 256), size: extent)
            }
            let serial = try queue.submit([rec])
            #expect(queue.poll(wait: true) == serial)
            try #require(rec.commandBuffer.status == .completed)
            let bytes = result.snapshot().bytes
            for y in 0..<4 {
                let row = Int(pitch)
                #expect(bytes[(y * 256)..<(y * 256 + row)] == payload[(y * row)..<((y + 1) * row)])
            }
        }
        _ = try queue.submit()
        _ = queue.poll(wait: true)
    }

    @Test func lazyAliasedViewsRespectPartialWritesCopiesAndDiscardedLayers() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let tex = try queue.makeTexture(
            .init(format: .rgba8Unorm, size: .init(width: 16, height: 16, depthOrArrayLayers: 3), mips: 3),
            usage: [.sampleAndCopy, .renderAttachment], viewFormats: [.rgba8UnormSrgb]
        )
        #expect(tex.plan.lazyClear && !queue.hasPendingUploads)
        let one = try tex.makeView(format: .rgba8UnormSrgb, dimension: .d2,
                                   range: .init(baseMipLevel: 1, mipLevelCount: 1, baseArrayLayer: 2, arrayLayerCount: 1))
        let tracker = try #require(tex.initialization)
        #expect(one.texture.width == 8 && one.texture.mipmapLevelCount == 1)
        #expect(one.initialization?.hasUninit == true)
        _ = try queue.writeTexture(one, origin: .init(x: 1), size: .init(width: 1, height: 1), layout: .init(),
                                   data: [30, 40, 50, 60])
        #expect(!tracker.isUninit(.init(mip: 1, layer: 2)))
        #expect(tracker.isUninit(.init(mip: 0, layer: 2)))
        #expect(tracker.isUninit(.init(mip: 1, layer: 1)))
        let result = try MetalBufferStore(device: device, size: 512, usage: [.copyDst, .mapRead])
        for discard in [false, true] {
            if discard { one.initialization?.markDiscarded(.init(mip: 0, layer: 0)) }
            let rec = try queue.makeRecording()
            try rec.withBlits { batch in
                let size = GpuExtent3D(width: 8, height: 8)
                let alias = MetalTextureCopy(tex, mip: 1, origin: .init(z: 2))
                let dest = MetalTextureCopy(tex, mip: 1, origin: .init(z: 1))
                try batch.copyTexture(from: alias, to: dest, size: size)
                try batch.copyTextureToBuffer(from: dest, to: result, layout: .init(bytesPerRow: 256),
                                              size: .init(width: 3, height: 2))
            }
            _ = try queue.submit([rec])
            _ = queue.poll(wait: true)
            try #require(rec.commandBuffer.status == .completed)
            let read = result.snapshot().bytes
            #expect(Array(read[0..<4]) == [0, 0, 0, 0])
            #expect(Array(read[4..<8]) == (discard ? [0, 0, 0, 0] : [30, 40, 50, 60]))
            #expect(Array(read[8..<12]) == [0, 0, 0, 0])
            #expect(read[256..<268].allSatisfy { $0 == 0 })
            #expect(!tracker.isUninit(.init(mip: 1, layer: 1)))
            #expect(tracker.isUninit(.init(mip: 1, layer: 0)))
        }
    }

    @Test func blitsPreserveGenerationApplyBufferBoundsAndRejectExpiredCommands() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let source = try MetalBufferStore(device: device, size: 32, usage: [.copySrc, .copyDst])
        let output = try MetalBufferStore(device: device, size: 16, usage: [.copyDst, .mapRead])
        _ = try queue.writeBuffer(source, data: Array(0..<32))
        let rec = try queue.makeRecording()
        let expired = try rec.withBlits { batch in
            #expect(throws: MetalWriteCheck.WriteError.sameBuffer) {
                try batch.copyBuffer(from: source, to: source, size: 4)
            }
            #expect(throws: MetalWriteCheck.WriteError.unalignedBuffer) {
                try batch.copyBuffer(from: source, offset: 3, to: output, size: 4)
            }
            #expect(throws: MetalWriteCheck.WriteError.outOfBounds) {
                try batch.clearBuffer(output, offset: 16, size: 4)
            }
            try batch.copyBuffer(from: source, offset: 16, to: output)
            try batch.clearBuffer(output, offset: 4, size: 8)
            return batch
        }
        #expect(throws: GpuValidationError.self) { try expired.clearBuffer(output) }
        #expect(output.isPinned)
        _ = try queue.submit([rec])
        _ = queue.poll(wait: true)
        #expect(output.snapshot().bytes == [16, 17, 18, 19, 0, 0, 0, 0, 0, 0, 0, 0, 28, 29, 30, 31])
        #expect(throws: GpuValidationError.self) { try rec.withBlits { _ in } }
    }

    @Test func importUsesNativeExtentHoldsOwnerAndNeverReinitializes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let original = try queue.makeTexture(.init(format: .r8Unorm, size: .init(width: 3, height: 2)),
                                             usage: [.textureBinding, .copyDst])
        final class Owner {}
        weak var weakOwner: Owner?
        var view: MetalTextureBinding?
        do {
            let owner = Owner()
            weakOwner = owner
            let imported = try MetalTextureResource(importing: original.texture, format: .r8Unorm,
                                                     usage: .textureBinding, owner: owner)
            view = try imported.makeView()
        }
        #expect(weakOwner != nil)
        #expect(view?.texture === original.texture)
        #expect(view?.texture.mipmapLevelCount == 1)
        #expect(view?.texture.arrayLength == 1)
        #expect(view?.initialization == nil && view?.uses == nil)
        view = nil
        #expect(weakOwner == nil)
        #expect(throws: GpuValidationError.self) {
            try MetalTextureResource(importing: original.texture, format: .rgba8Unorm, usage: .textureBinding)
        }
        #expect(throws: GpuValidationError.self) {
            try MetalTextureResource(importing: original.texture, format: .r8Unorm, usage: .renderAttachment)
        }
        _ = try queue.submit()
        _ = queue.poll(wait: true)
    }

    @Test func externalWaitAndDeferredSignalSurroundTheWholeRecording() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let event = device.makeSharedEvent() else { return }
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let rec = try queue.makeRecording()
        let storage = try MetalBufferStore(device: device, size: 4, usage: .copyDst)
        _ = try queue.writeBuffer(storage, data: [1, 2, 3, 4])
        event.signaledValue = 1
        try rec.waitForEvent(event, value: 1)
        try rec.signalOnFinish(event, value: 2)
        try rec.withBlits { try $0.clearBuffer(storage) }
        #expect(rec.hasExternalWait && event.signaledValue == 1)
        _ = try queue.submit([rec])
        _ = queue.poll(wait: true)
        #expect(rec.commandBuffer.status == .completed)
        #expect(event.signaledValue == 2)
        #expect(storage.snapshot().bytes == [0, 0, 0, 0])
        #expect(throws: GpuValidationError.self) { try rec.waitForEvent(event, value: 2) }
        #expect(throws: GpuValidationError.self) { try rec.signalOnFinish(event, value: 3) }
    }

    @Test func r8SharedAtlasZerosDiscardedBytesAndStagesOpenRecordingWrites() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let tex = try queue.makeTexture(.init(format: .r8Unorm, size: .init(width: 8, height: 8)),
                                        usage: [.renderAttachment, .textureBinding, .copyDst])
        #expect(tex.plan.shared == MetalSharedTexturePolicy.sharedTextures(on: device))
        let view = try tex.makeView()
        func write(_ byte: UInt8) throws -> MetalUploadQueue.Write {
            try queue.writeTexture(view, size: .init(width: 1, height: 1), layout: .init(), data: [byte])
        }
        let idle = try write(17)
        #expect(idle == (tex.plan.shared ? .inPlace : .staged))
        let recording = try queue.makeRecording()
        #expect(try write(18) == .staged)
        _ = try queue.submit([recording])
        _ = queue.poll(wait: true)
        view.initialization?.markDiscarded(.init(mip: 0, layer: 0))
        #expect(try write(19) == (tex.plan.shared ? .inPlace : .staged))
        _ = try queue.submit()
        _ = queue.poll(wait: true)
        #expect(view.initialization?.hasUninit == false)
        if tex.plan.shared {
            var pixels = [UInt8](repeating: 255, count: 64)
            pixels.withUnsafeMutableBytes {
                tex.texture.getBytes($0.baseAddress!, bytesPerRow: 8,
                                     from: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0)
            }
            #expect(pixels[0] == 19)
            #expect(pixels.dropFirst().allSatisfy { $0 == 0 })
        }
    }
}
#endif
