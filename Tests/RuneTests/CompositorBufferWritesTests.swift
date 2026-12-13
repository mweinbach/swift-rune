#if canImport(Metal) && canImport(QuartzCore)
import Foundation
import Testing
@preconcurrency import Metal
@testable import Rune

@MainActor
@Suite("Metal compositor buffer writes")
struct CompositorBufferWritesTests {
    @Test func stagedWritesPreserveOrderAcrossBlitCommands() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        let runtime = Runtime(state: false, viewport: Vec2(64, 32), pixelScale: 1) { _, _ in el() }
        let privateBuffer = try #require(device.makeBuffer(length: 16, options: .storageModePrivate))
        let target = try #require(device.makeBuffer(length: 16, options: .storageModeShared))
        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        let frame = CompositorFrame(deviceKey: renderer.deviceKey, pixelSize: (64, 32),
                                    dt: 0, updateMilliseconds: 0, srgbBlend: false, runtime: runtime,
                                    device: device, commandQueue: renderer.commandQueue,
                                    commandBuffer: command, renderer: renderer)
        for i in 0..<4 {
            var value = UInt32(i + 10)
            withUnsafeBytes(of: &value) { raw in
                frame.writeBuffer(privateBuffer, offset: 4, bytes: raw.baseAddress!, length: 4)
            }
            let blit = try #require(command.makeBlitCommandEncoder())
            blit.copy(from: privateBuffer, sourceOffset: 4, to: target, destinationOffset: i * 4, size: 4)
            blit.endEncoding()
        }
        let active = renderer.windowResidency()[.stagingRings]
        #expect(active.pinnedBytes > 0 && active.evictableBytes == 0)
        frame.endFrame()
        let submitted = renderer.windowResidency()[.stagingRings]
        #expect(submitted.inFlightBytes == active.pinnedBytes && submitted.pinnedBytes == 0)
        command.commit()
        command.waitUntilCompleted()
        #expect(command.status == .completed)
        let output = target.contents().bindMemory(to: UInt32.self, capacity: 4)
        #expect(Array(UnsafeBufferPointer(start: output, count: 4)) == [10, 11, 12, 13])
        let stats = renderer.uploader.frameWriteStats
        #expect(stats.chunks == 1 && stats.writes == 4 && stats.bytes == 16 && stats.submits == 0)
        let done = renderer.windowResidency()[.stagingRings]
        #expect(done.inFlightBytes == 0 && done.evictableBytes == active.pinnedBytes)
        renderer.uploader.trimUploads()
        #expect(renderer.gpuResourceUsage().bytes(.stagingBuffers) == 0)
    }

    @Test func standaloneByteWritesValidateBoundsAndLifetime() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        let runtime = Runtime(state: false, viewport: Vec2(64, 32), pixelScale: 1) { _, _ in el() }
        let frame = CompositorFrame(deviceKey: renderer.deviceKey, pixelSize: (64, 32),
                                    dt: 0, updateMilliseconds: 0, srgbBlend: false, runtime: runtime)
        let target = try #require(device.makeBuffer(length: 8, options: .storageModeShared))
        var value: UInt8 = 21
        frame.writeBuffer(target, offset: 3, bytes: &value, length: 1)
        value = 99
        frame.writeBuffer(target, offset: Int.max, bytes: &value, length: 1)
        frame.writeBuffer(target, offset: 3, bytes: &value, length: .max)
        frame.endFrame()
        frame.writeBuffer(target, offset: 3, bytes: &value, length: 1)
        #expect(target.contents().load(fromByteOffset: 3, as: UInt8.self) == 21)
    }
}
#endif
