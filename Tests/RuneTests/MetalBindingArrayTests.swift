#if canImport(Metal)
import Foundation
import Testing
@preconcurrency import Metal
@testable import Rune

@Suite("Metal argument buffer draws and dispatches")
struct MetalBindingArrayTests {
    private func texture(_ device: MTLDevice, _ value: [UInt8],
                         usage: MTLTextureUsage = .shaderRead) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1,
                                                                  height: 1, mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        value.withUnsafeBytes { bytes in
            if let source = bytes.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: source, bytesPerRow: 4)
            }
        }
        return texture
    }

    private func read(_ texture: MTLTexture) -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: texture.width * 4)
        rgba.withUnsafeMutableBytes { bytes in
            if let output = bytes.baseAddress {
                texture.getBytes(output, bytesPerRow: bytes.count, from: MTLRegionMake2D(0, 0, texture.width, 1), mipmapLevel: 0)
            }
        }
        return rgba
    }

    @Test func samplesWritableTexturesAddressesAndRuntimeStorageLengths() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let caps = MetalCapabilities(device: device)
        guard caps.features.contains(GpuBindingArrays.metalFeatures) else { return }
        let queue = try #require(device.makeCommandQueue())
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .compute, type: .texture(), count: 2),
            .init(binding: 1, visibility: .compute, type: .sampler(), count: 2),
            .init(binding: 2, visibility: .compute, type: .buffer(type: .storage(readOnly: true)), count: 2),
            .init(binding: 3, visibility: .compute, type: .storageTexture(access: .writeOnly, format: .rgba8Unorm), count: 2),
            .init(binding: 4, visibility: .compute, type: .buffer(type: .storage(readOnly: false)))
        ]], features: caps.features, limits: .init(caps))
        let library = try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        struct Images { array<texture2d<float>, 2> images [[id(0)]]; };
        struct Samplers { array<sampler, 2> filters [[id(0)]]; };
        struct Buffers { device const uint* values[2] [[id(0)]]; };
        struct Writable { array<texture2d<float, access::write>, 2> images [[id(0)]]; };
        kernel void copy_values(constant Images& source [[buffer(0)]],
                                constant Samplers& filters [[buffer(1)]],
                                constant Buffers& data [[buffer(2)]],
                                constant Writable& dest [[buffer(3)]],
                                device uint* sums [[buffer(4)]],
                                constant uint* lengths [[buffer(5)]],
                                uint idx [[thread_position_in_grid]]) {
            float4 color = source.images[idx].sample(filters.filters[idx], float2(0.5f), level(0.0f));
            dest.images[1u - idx].write(color, uint2(0));
            sums[idx] = data.values[idx][0] + lengths[idx];
        }
        """, on: device)
        let function = try #require(library.makeFunction(name: "copy_values"))
        let pipeline = try device.makeComputePipelineState(function: function)
        let sampler = try MetalSamplerBinding(device: device, descriptor: MTLSamplerDescriptor(), features: caps.features)
        let a = try texture(device, [80, 10, 90, 255])
        let b = try texture(device, [12, 110, 240, 255])
        let first = try texture(device, [0, 0, 0, 0], usage: .shaderWrite)
        let second = try texture(device, [0, 0, 0, 0], usage: .shaderWrite)
        let input = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
        let output = try #require(device.makeBuffer(length: 8, options: .storageModeShared))
        input.contents().storeBytes(of: UInt32(41), toByteOffset: 16, as: UInt32.self)
        input.contents().storeBytes(of: UInt32(71), toByteOffset: 128, as: UInt32.self)
        let use = MetalResourceUseCounter()
        let group = try MetalBindGroup(device: device, layout: layout, group: 0, resources: [
            0: .textures([try .init(a, format: .rgba8Unorm, uses: use), try .init(b, format: .rgba8Unorm)]),
            1: .samplers([sampler, sampler]),
            2: .buffers([.init(input, usage: .storage, offset: 16, size: 32),
                         .init(input, usage: .storage, offset: 128)]),
            3: .textures([try .init(first, format: .rgba8Unorm, usage: .storageBinding),
                          try .init(second, format: .rgba8Unorm, usage: .storageBinding)]),
            4: .buffer(.init(output, usage: .storage))
        ])
        #expect(group.indirectResourceCount == 5)
        #expect(group.indirectSamplerCount == 1)
        let command = try #require(queue.makeCommandBuffer())
        let pass = try MetalPassBindings(commandBuffer: command, layout: layout)
        #expect(try pass.setBindGroup(group, index: 0))
        #expect(try !pass.setBindGroup(group, index: 0))
        #expect(use.activeCount == 1)
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        try pass.apply(to: encoder, sizes: [.init(group: 0, binding: 2), .init(group: 0, binding: 2, arrayIndex: 1)])
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 2, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed)
        #expect(use.activeCount == 0)
        let results = output.contents().bindMemory(to: UInt32.self, capacity: 2)
        #expect(results[0] == 73 && results[1] == 199)
        #expect(read(first) == [12, 110, 240, 255])
        #expect(read(second) == [80, 10, 90, 255])
    }

    @Test func renderSharedVertexFragmentArrayOf64TexturesAndZeroDiscardedSlot() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let caps = MetalCapabilities(device: device)
        guard caps.features.contains([.textureBindingArray, .sampledTextureAndStorageBufferArrayNonUniformIndexing])
        else { return }
        let queue = try #require(device.makeCommandQueue())
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .vertexFragment, type: .texture(), count: 64),
        ]], features: caps.features, limits: .init(caps))
        let library = try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        struct Source { array<texture2d<float>, 64> images [[id(0)]]; };
        struct Varying { float4 position [[position]]; uint index [[flat]]; float red; };
        vertex Varying emit(uint vid [[vertex_id]], uint iid [[instance_id]], constant Source& src [[buffer(0)]]) {
            float2 xy = float2(vid == 1u ? 2.0f : 0.0f, vid == 2u ? 2.0f : 0.0f);
            xy.x = (xy.x + float(iid)) / 64.0f;
            Varying v;
            v.position = float4(xy * 2.0f - 1.0f, 0.0f, 1.0f);
            v.index = iid;
            v.red = src.images[iid].read(uint2(0)).r;
            return v;
        }
        fragment float4 sample_value(Varying v [[stage_in]], constant Source& src [[buffer(0)]]) {
            return float4(v.red, src.images[v.index].read(uint2(0)).gba);
        }
        """, on: device)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "emit")
        descriptor.fragmentFunction = library.makeFunction(name: "sample_value")
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let target = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 64, height: 1, mipmapped: false)
        target.storageMode = .shared
        target.usage = .renderTarget
        let output = try #require(device.makeTexture(descriptor: target))
        let tracker = LazyTextureInit.Tracker(mips: 1, layers: 1)
        var expected: [UInt8] = []
        var views: [MetalTextureBinding] = []
        for i in 0..<64 {
            let pixel: [UInt8] = [UInt8(i * 3), UInt8(255 - i), UInt8(i), 255]
            let source = try texture(device, pixel)
            views.append(try MetalTextureBinding(source, format: .rgba8Unorm, initialization: i == 20 ? tracker : nil))
            expected += i == 20 ? [0, 0, 0, 0] : pixel
        }
        let group = try MetalBindGroup(device: device, layout: layout, group: 0, resources: [0: .textures(views)])
        let command = try #require(queue.makeCommandBuffer())
        let pass = try MetalPassBindings(commandBuffer: command, layout: layout)
        try pass.setBindGroup(group, index: 0)
        #expect(!tracker.hasUninit)
        let attachments = MTLRenderPassDescriptor()
        attachments.colorAttachments[0].texture = output
        attachments.colorAttachments[0].loadAction = .clear
        attachments.colorAttachments[0].storeAction = .store
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: attachments))
        encoder.setRenderPipelineState(pipeline)
        try pass.apply(to: encoder)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3, instanceCount: 64)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed)
        #expect(read(output) == expected)
    }

    @Test func missingArraySupportAndInvalidRangesFailBeforeDispatch() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let caps = MetalCapabilities(device: device)
        guard caps.features.contains(GpuBindingArrays.metalFeatures) else { return }
        let limits = GpuBindingArrayLimits(caps)
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .compute, type: .sampler(), count: 2),
            .init(binding: 1, visibility: .compute, type: .buffer(type: .uniform, hasDynamicOffset: true)),
        ]], features: caps.features, limits: limits)
        let buffer = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
        let valid = try MetalSamplerBinding(device: device, descriptor: MTLSamplerDescriptor(), features: caps.features)
        let unsupported = try MetalSamplerBinding(device: device, descriptor: MTLSamplerDescriptor(), features: [])
        func make(_ samplers: [MetalSamplerBinding]) throws -> MetalBindGroup {
            try MetalBindGroup(device: device, layout: layout, group: 0, resources: [
                0: .samplers(samplers), 1: .buffer(.init(buffer, usage: .uniform, size: 16))])
        }
        #expect(throws: GpuValidationError.self) { try make([unsupported]) }
        #expect(throws: GpuValidationError.self) { try make([]) }
        #expect(throws: GpuValidationError.self) { try make([valid, valid, valid]) }
        let group = try make([valid])
        let queue = try #require(device.makeCommandQueue())
        let commands = try #require(queue.makeCommandBuffer())
        let pass = try MetalPassBindings(commandBuffer: commands, layout: layout)
        #expect(throws: GpuValidationError.self) { try pass.setBindGroup(group, index: 0) }
        #expect(throws: GpuValidationError.self) { try pass.setBindGroup(group, index: 0, offsets: [241]) }
        #expect(try pass.setBindGroup(group, index: 0, offsets: [0]))
        #expect(try pass.setBindGroup(group, index: 0, offsets: [128]))
        #expect(try !pass.setBindGroup(group, index: 0, offsets: [128]))
    }
}
#endif
