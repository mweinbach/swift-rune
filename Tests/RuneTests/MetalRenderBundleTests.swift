#if canImport(Metal) && (os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
import Foundation
@preconcurrency import Metal
import Testing
@testable import Rune

@Suite("Metal render bundle replay")
struct MetalRenderBundleTests {
    private func pipeline(_ device: MTLDevice, context: GpuPassContext) throws -> MetalBundlePipeline {
        let library = try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 triangle(uint i [[vertex_id]]) {
            constexpr float2 p[3] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
            return i < 3 ? float4(p[i], 0, 1) : float4(3, 3, 0, 1);
        }
        fragment half4 red() { return half4(1, 0, 0, 1); }
        """, on: device)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try #require(library.makeFunction(name: "triangle"))
        descriptor.fragmentFunction = try #require(library.makeFunction(name: "red"))
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        return try .init(state: device.makeRenderPipelineState(descriptor: descriptor), context: context,
                         layout: MetalBindingLayout(groups: [], features: []))
    }

    private func target(_ device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 8, height: 8, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .private
        return try #require(device.makeTexture(descriptor: desc))
    }

    private func pass(_ target: MTLTexture) -> MTLRenderPassDescriptor {
        let desc = MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture = target
        desc.colorAttachments[0].loadAction = .clear
        desc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        desc.colorAttachments[0].storeAction = .store
        return desc
    }

    @Test func indexedReplayReadsTheCurrentGeneration() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let native = try #require(device.makeCommandQueue())
        let queue = MetalUploadQueue(native)
        let context = GpuPassContext(colorFormats: [.rgba8Unorm])
        let encoder = try MetalRenderBundleEncoder(device: device, context: context)
        try encoder.setPipeline(pipeline(device, context: context))
        let indices = try MetalBufferStore(device: device, size: 8, usage: [.copyDst, .index])
        try encoder.setIndexBuffer(indices, format: .uint16)
        try encoder.drawIndexed(indices: 0..<3)
        let bundle = try encoder.finish()
        let target = try self.target(device)
        for visible in [true, false, true] {
            let values: [UInt8] = visible ? [0, 0, 1, 0, 2, 0, 0, 0] : [3, 0, 4, 0, 5, 0, 0, 0]
            try queue.writeBuffer(indices, data: values)
            let recording = try queue.makeRecording()
            try MetalRenderBundle.encode([bundle, bundle], on: recording.commandBuffer,
                                          descriptor: pass(target), context: context)
            let pixel = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
            let blit = try #require(recording.commandBuffer.makeBlitCommandEncoder())
            blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 4, y: 4, z: 0),
                      sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: pixel, destinationOffset: 0,
                      destinationBytesPerRow: 256, destinationBytesPerImage: 0)
            blit.endEncoding()
            let serial = try queue.submit([recording])
            #expect(queue.poll(wait: true) == serial)
            #expect(recording.commandBuffer.status == .completed)
            let bytes = pixel.contents().assumingMemoryBound(to: UInt8.self)
            #expect(bytes[0] == (visible ? 255 : 0))
            #expect(bytes[1] == 0 && bytes[2] == 0 && bytes[3] == 255)
        }
    }

    @Test func validationRejectsMissingStateAndDoesNotPoisonTheDevice() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let context = GpuPassContext(colorFormats: [.rgba8Unorm])
        let missing = try MetalRenderBundleEncoder(device: device, context: context)
        #expect(throws: GpuValidationError.self) { try missing.draw(vertices: 0..<3) }
        #expect(throws: GpuValidationError.self) { try missing.finish() }
        let recorder = try MetalRenderBundleEncoder(device: device, context: context)
        try recorder.setPipeline(pipeline(device, context: context))
        #expect(throws: GpuValidationError.self) { try recorder.drawIndexed(indices: 0..<3) }
        let fresh = try MetalRenderBundleEncoder(device: device, context: context)
        try fresh.setPipeline(pipeline(device, context: context))
        try fresh.draw(vertices: 0..<3, instances: 0..<0)
        #expect(try fresh.finish().commandCount == 1)
        #expect(throws: GpuValidationError.self) { try fresh.finish() }
    }

    @Test func visibleAndClippedDrawsResolveToDifferentOcclusionValues() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = try #require(device.makeCommandQueue())
        let context = GpuPassContext(colorFormats: [.rgba8Unorm])
        let pipeline = try self.pipeline(device, context: context)
        let queries = try MetalQuerySet(device: device, kind: .occlusion, count: 2)
        let target = try self.target(device)
        let destination = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
        for firstVisible in [true, false] {
            let command = try #require(queue.makeCommandBuffer())
            let desc = pass(target)
            var slots = try queries.attachOcclusion(to: desc)
            let render = try #require(command.makeRenderCommandEncoder(descriptor: desc))
            render.setRenderPipelineState(pipeline.state)
            for index: UInt32 in 0..<2 {
                try slots.begin(index, on: render)
                let visible = (index == 0) == firstVisible
                render.drawPrimitives(type: .triangle, vertexStart: visible ? 0 : 3, vertexCount: 3)
                try slots.end(on: render)
            }
            render.endEncoding()
            let blit = try #require(command.makeBlitCommandEncoder())
            try queries.resolve(first: 0, count: 2, to: destination, offset: 0, usage: .queryResolve, on: blit)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            #expect(command.status == .completed)
            let words = destination.contents().assumingMemoryBound(to: UInt64.self)
            #expect((words[0] != 0) == firstVisible)
            #expect((words[1] != 0) != firstVisible)
        }
    }

    @Test func presentationTimestampUsesTheHostMonotonicClock() {
        let start = DispatchTime.now().uptimeNanoseconds
        let a = GpuQueryCheck.presentationTimestamp()
        let b = GpuQueryCheck.presentationTimestamp()
        let end = DispatchTime.now().uptimeNanoseconds
        #expect(start <= a && a <= b && b <= end)
    }
}
#endif
