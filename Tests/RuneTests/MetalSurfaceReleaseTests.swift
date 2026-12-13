#if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
import CoreVideo
import Dispatch
import Foundation
import IOSurface
import Metal
import Testing
@testable import Rune

@Suite("CoreVideo producer recycling")
struct MetalSurfaceReleaseTests {
    private final class History: @unchecked Sendable {
        private var values: [Int] = []
        private let lock = NSLock()
        let signal = DispatchSemaphore(value: 0)
        var released: [Int] { lock.withLock { values } }

        func mark(_ frame: Int) {
            lock.withLock { values.append(frame) }
            signal.signal()
        }
    }

    private func picture() throws -> CoreVideoPixelBuffer {
        let bytes = try ByteFrame(width: 8, height: 8, format: .bgra, color: .srgb,
                                  planes: [Data(repeating: 255, count: 8 * 8 * 4)])
        return try CoreVideoPixelBuffer.fromBytes(bytes)
    }

    @Test func undrawnViewsReturnImmediatelyWithoutSharingAReleaseSlot() throws {
        let log = History()
        let base = try picture()
        func publish() throws {
            let surface = NativeSurface()
            try surface.push(base.onRelease { log.mark(1) }, frameId: 1)
            #expect(!base.hasRelease)
            #expect(log.released.isEmpty)
            try surface.push(base.onRelease { log.mark(2) }, frameId: 2)
            #expect(log.released == [1])
            surface.clear()
            #expect(log.released == [1, 2])
            try surface.push(base.onRelease { log.mark(3) }, frameId: 3)
        }
        try publish()
        #expect(log.released == [1, 2, 3])
        func reject() throws {
            let surface = NativeSurface()
            let invalid = Orient(m00: 2, m01: 1, m10: 0, m11: 1)
            #expect(throws: FrameError.invalidOrient) {
                try surface.pushOriented(base.onRelease { log.mark(4) }, orient: invalid, frameId: 4)
            }
            #expect(surface.currentFrame() == nil)
        }
        try reject()
        #expect(log.released == [1, 2, 3, 4])
        _ = base.onRelease { log.mark(5) }.onRelease { log.mark(6) }
        #expect(log.released == [1, 2, 3, 4, 6])
    }

    @Test func callbacksReenterMailboxAndIsolateErrors() throws {
        let surface = NativeSurface()
        let base = try picture()
        let log = History()
        try surface.push(base.onRelease {
            _ = surface.counts()
            log.mark(1)
            try surface.push(base.onRelease { log.mark(2) }, frameId: 2)
            surface.clear()
            throw FrameError.invalidCrop
        }, frameId: 1)
        surface.clear()
        #expect(log.released == [1, 2])
        #expect(surface.currentFrame() == nil)
        #expect(surface.counts() == (0, 0))
    }

    @Test func planeOwnersFlushBeforeRecycling() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let importer = try CVPixelBufferImporter(device: device)
        let log = History()
        let buffer = try CoreVideoPixelBuffer.fromBytes(.synthetic(width: 16, height: 8, index: 0))
        try autoreleasepool {
            let publication = buffer.onRelease { log.mark(importer.livePlanes) }
            let planes = try importer.import(publication, format: publication.surfaceFormat(), size: publication.size)
            #expect(importer.livePlanes == 2)
            #expect(log.released.isEmpty)
            withExtendedLifetime(planes) {}
        }
        #expect(log.signal.wait(timeout: .now() + 5) == .success)
        #expect(log.released == [0])
    }

    @Test func sharedEventsSupportDeferredOrQueuedWaits() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let event = device.makeSharedEvent() else { return }
        let importer = try SurfaceImporter(device: device)
        let surface = NativeSurface()
        let buffer = try picture()
        let awakened = DispatchSemaphore(value: 0)
        let fence = ProducerFence.fromMetalSharedEvent(event, value: 1)
        #expect(fence.tryIsSignaled() == false)
        try surface.push(buffer.withProducerFence(fence.withWaitMode(.deferUntilSignaled)), frameId: 1)
        surface.setWaker { awakened.signal() }
        #expect(try importer.import(surface) == nil)
        event.signaledValue = 1
        #expect(awakened.wait(timeout: .now() + 5) == .success)
        #expect(fence.tryIsSignaled() == true)
        #expect(try importer.import(surface)?.frameId == 1)

        try surface.push(buffer.readyAfter(event, value: 2), frameId: 2)
        let next = try #require(try importer.import(surface))
        #expect(next.frameId == 2 && next.hasProducerFence)
        #expect(importer.hasPendingSubmit)
        // Importing a replacement does not remove waits for the earlier
        // revision already handed to this compositor.
        try surface.push(try picture(), frameId: 3)
        let replaced = try #require(try importer.import(surface))
        #expect(replaced.frameId == 3 && !replaced.hasProducerFence)
        #expect(importer.hasPendingSubmit)
        let cb = try #require(queue.makeCommandBuffer())
        importer.encodeWaits(on: cb)
        let done = DispatchSemaphore(value: 0)
        cb.addCompletedHandler { _ in done.signal() }
        importer.submit(cb)
        #expect(done.wait(timeout: .now() + 0.02) == .timedOut)
        event.signaledValue = 2
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(cb.status == .completed)
        #expect(!importer.hasPendingSubmit)
    }

    @Test func replacedReleaseWakeTransfersUntilSubmitOrClear() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let importer = try SurfaceImporter(device: device)
        let renderer = try SurfaceRenderer(device: device)
        let surface = NativeSurface()
        let log = History()
        let base = try picture()
        try autoreleasepool {
            try surface.push(base.onRelease { log.mark(11) }, frameId: 11)
            let earlier = try #require(try importer.import(surface))
            try surface.push(try picture(), frameId: 12)
            #expect(try importer.import(surface)?.frameId == 12)
            #expect(importer.hasPendingSubmit)
            try renderer.adoptImporter(importer)
            #expect(!importer.hasPendingSubmit)
            #expect(renderer.hasPendingSubmit && !renderer.drawsNothing)
            renderer.noteFrameSubmitted()
            #expect(!renderer.hasPendingSubmit && renderer.drawsNothing)
            try surface.push(try picture().onRelease { log.mark(13) }, frameId: 13)
            #expect(try renderer.surfaceTexture(for: surface)?.frameId == 13)
            #expect(renderer.hasPendingSubmit)
            renderer.clear()
            #expect(!renderer.hasPendingSubmit)
            surface.clear()
            withExtendedLifetime(earlier) {}
        }
        #expect(log.signal.wait(timeout: .now() + 5) == .success)
        #expect(log.signal.wait(timeout: .now() + 5) == .success)
        #expect(log.released.sorted() == [11, 13])
    }

    @Test func buildOnceAndShareDirectCacheWithPlacements() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let done = DispatchSemaphore(value: 0)
        let building = SurfaceRenderer.build(device: device) { done.signal() }
        #expect(done.wait(timeout: .now() + 30) == .success)
        let renderer = try #require(try SurfaceRenderer.finish(building))
        #expect(try SurfaceRenderer.finish(building) == nil)
        try renderer.addFormat(.rgba16Float)
        try renderer.addPlusLighter(.rgba16Float)
        let importer = try SurfaceImporter(device: device)
        let surface = NativeSurface()
        let log = History()
        let buffer = try picture()
        try autoreleasepool {
            try surface.push(buffer.onRelease { log.mark(7) }, frameId: 7)
            let first = try #require(try importer.import(surface))
            #expect(importer.hasPendingSubmit)
            try renderer.adoptImporter(importer)
            #expect(!importer.hasPendingSubmit && importer.livePlanes == 0)
            #expect(renderer.hasPendingSubmit && !renderer.drawsNothing)
            #expect(try renderer.surfaceTexture(for: surface)?.texture === first.texture)
            let draw = SurfaceDraw(surface: surface, beforeInstance: 3, rect: [0, 0, 8, 8])
            try renderer.prepare(draws: [draw, draw], viewport: (8, 8)).get()
            #expect(renderer.count == 2 && renderer.beforeInstance(at: 1) == 3)
            #expect(renderer.livePlanes == 1)
            #expect(renderer.residency().inFlightBytes == 8 * 8 * 4)
            let cb = try #require(queue.makeCommandBuffer())
            renderer.submit(cb)
            cb.waitUntilCompleted()
            #expect(renderer.residency().pinnedBytes == 8 * 8 * 4)
            try renderer.prepare(draws: [], viewport: (8, 8)).get()
            #expect(renderer.residency().evictableBytes == 8 * 8 * 4)
            renderer.noteFrameSubmitted()
            renderer.pruneStale()
            #expect(renderer.residency() == ImportResidency())
            surface.clear()
            withExtendedLifetime(first) {}
        }
        #expect(log.signal.wait(timeout: .now() + 5) == .success)
        #expect(log.released == [7])
    }

    @Test func zeroCopyValidationRejectsNonSurfaceStorage() throws {
        var raw: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, 8, 8, kCVPixelFormatType_32BGRA,
                                         [:] as CFDictionary, &raw)
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(raw)
        try #require(CVPixelBufferGetIOSurface(buffer) == nil)
        #expect(throws: NativeSurfaceError.self) { try CoreVideoPixelBuffer(validating: buffer) }
        #expect(throws: NativeSurfaceError.self) { try CoreVideoPixelBuffer(validating: buffer, color: .srgb) }
        #expect(try CoreVideoPixelBuffer.fromRaw(buffer).info().format == .bgra)
    }

    @Test func ioSurfaceAndPlaneFormats() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let importer = try SurfaceImporter(device: device)
        let surface = NativeSurface()
        for format in [SurfacePixelFormat.nv12Video, .p010Video, .p010Full, .rgba16Float] {
            let color = SurfaceColorInfo(matrix: .bt2020, transfer: .hlg, gamut: .bt2020)
            let planes = try format.planeByteSizes(width: 32, height: 16).map { Data(count: $0) }
            let bytes = try ByteFrame(width: 32, height: 16, format: format, color: color, planes: planes)
            let original = try CoreVideoPixelBuffer.fromBytes(bytes)
            let iosurface = try #require(CVPixelBufferGetIOSurface(original.cvBuffer)?.takeUnretainedValue())
            let borrowed = try CoreVideoPixelBuffer.fromIOSurface(iosurface, color: color)
            #expect(try CoreVideoPixelBuffer.fromRaw(borrowed.cvBuffer).validatedColorInfo() == color)
            try surface.push(borrowed.withHDRPeakNits(1_600), frameId: 4)
            let image = try #require(try importer.import(surface))
            #expect(image.format == format && image.color == color)
            #expect(image.hdrPeakNits == 1_600)
            if format.isBiplanar {
                #expect(image.texture.pixelFormat == (format.isP010 ? .r16Unorm : .r8Unorm))
                #expect(image.chroma?.pixelFormat == (format.isP010 ? .rg16Unorm : .rg8Unorm))
                #expect(image.chroma?.width == 16 && image.chroma?.height == 8)
            } else {
                #expect(image.texture.pixelFormat == .rgba16Float)
                #expect(image.chroma == nil)
            }
            for tag in ["YCbCrMatrix#5", "YCbCrMatrix#6"] {
                CVBufferSetAttachment(original.cvBuffer, kCVImageBufferYCbCrMatrixKey,
                                      tag as CFString, .shouldPropagate)
                #expect(try original.validatedColorInfo().matrix == .bt601)
            }
            CVBufferSetAttachment(original.cvBuffer, kCVImageBufferYCbCrMatrixKey,
                                  "YCbCrMatrix#13" as CFString, .shouldPropagate)
            #expect(throws: NativeSurfaceError.self) { try original.info() }
            let override = try CoreVideoPixelBuffer(validating: original.cvBuffer, color: .srgb)
            #expect(try override.validatedColorInfo() == .srgb)
            #expect(throws: NativeSurfaceError.self) { try original.info() }
            withExtendedLifetime(original) {}
        }
    }

    @Test func directAndExternalSubmissionsHoldUntilGPUCompletion() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let ready = device.makeSharedEvent() else { return }
        let importer = try SurfaceImporter(device: device)
        let surface = NativeSurface()
        let pool = try (0..<3).map { _ in try picture() }
        for turn in 1...12 {
            let log = History()
            try autoreleasepool {
                let ticket = UInt64(turn)
                let cb = try #require(queue.makeCommandBuffer())
                cb.encodeWaitForEvent(ready, value: ticket)
                defer { ready.signaledValue = ticket }
                let base = pool[turn % pool.count]
                try surface.push(base.onRelease {
                    _ = surface.revision
                    log.mark(turn)
                }, frameId: ticket)
                do {
                    let image = try #require(try importer.import(surface))
                    #expect(importer.hasPendingSubmit)
                    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: image.texture.pixelFormat,
                                                                       width: 8, height: 8, mipmapped: false)
                    desc.storageMode = .private
                    let copy = try #require(device.makeTexture(descriptor: desc))
                    let blit = try #require(cb.makeBlitCommandEncoder())
                    blit.copy(from: image.texture, to: copy)
                    blit.endEncoding()
                }
                if turn.isMultiple(of: 2) {
                    importer.submit(cb)
                    #expect(!importer.hasPendingSubmit)
                } else {
                    cb.commit()
                }
                surface.clear()
                #expect(try importer.import(surface) == nil)
                #expect(log.released.isEmpty)
                ready.signaledValue = ticket
                cb.waitUntilCompleted()
                #expect(cb.status == .completed)
            }
            #expect(log.signal.wait(timeout: .now() + 5) == .success)
            #expect(log.released == [turn])
            #expect(importer.livePlanes == 0)
        }
        importer.clear()
    }
}
#endif
