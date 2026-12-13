#if canImport(Metal)
import Testing
@preconcurrency import Metal
@testable import Rune

@Suite("Metal acceleration structure builds, refits and residency")
struct MetalRayQueryTests {
    private let ray: GpuRequiredFeatures = [.experimentalRayQuery]

    private func drawTriangle(on command: MTLCommandBuffer, tlas: MetalTlas, residency: Bool,
                              bundle: Bool) throws -> MTLTexture {
        let device = command.device
        let library = try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        #include <metal_raytracing>
        using namespace metal;
        using namespace metal::raytracing;
        vertex float4 covering(uint vertexID [[vertex_id]]) {
            constexpr float2 v[] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
            return float4(v[vertexID], 0, 1);
        }
        fragment float4 castRay(float4 position [[position]], instance_acceleration_structure scene [[buffer(0)]]) {
            float2 xy = (position.xy - 8.0f) * float2(0.125f, -0.125f);
            ray r;
            r.origin = float3(xy, -2.0f);
            r.direction = float3(0, 0, 1);
            r.min_distance = 0.01f;
            r.max_distance = 10.0f;
            intersection_params parameters;
            intersection_query<instancing, triangle_data> query;
            query.reset(r, scene, 0xffu, parameters);
            while (query.next()) {}
            if (query.get_committed_intersection_type() == intersection_type::triangle) {
                float red = float(query.get_committed_user_instance_id() & 255u) / 255.0f;
                float green = float(query.get_committed_geometry_id() + 1u) * (80.0f / 255.0f);
                return float4(red, green, query.get_committed_distance() / 4.0f, 1.0f);
            }
            return float4(0, 0, 0, 1);
        }
        """, on: device)
        let descriptor = MTLRenderPipelineDescriptor()
        let vertex = try #require(library.makeFunction(name: "covering"))
        let fragment = try #require(library.makeFunction(name: "castRay"))
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .fragment, type: .accelerationStructure())
        ]], features: ray)
        let group = try MetalBindGroup(device: device, layout: layout, group: 0,
                                       resources: [0: .tlas(tlas, useResidencySets: residency)])
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 16, height: 16, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: desc))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        if bundle {
            let context = GpuPassContext(colorFormats: [.rgba8Unorm])
            let encoder = try MetalRenderBundleEncoder(device: device, context: context)
            try encoder.setPipeline(.init(state: pipeline, context: context, layout: layout))
            try encoder.setBindGroup(group, index: 0)
            try encoder.draw(vertices: 0..<3)
            try MetalRenderBundle.encode([encoder.finish()], on: command, descriptor: pass, context: context)
        } else {
            let bindings = try MetalPassBindings(commandBuffer: command, layout: layout)
            try bindings.setBindGroup(group, index: 0)
            let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
            encoder.setRenderPipelineState(pipeline)
            try bindings.apply(to: encoder)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        return texture
    }

    private func pixels(_ texture: MTLTexture) -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        rgba.withUnsafeMutableBytes { bytes in
            if let data = bytes.baseAddress {
                texture.getBytes(data, bytesPerRow: texture.width * 4,
                                 from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
        }
        return rgba
    }

    private func traceBoxes(on command: MTLCommandBuffer, tlas: MetalTlas) throws -> MTLBuffer {
        let device = command.device
        let library = try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        #include <metal_raytracing>
        using namespace metal;
        using namespace metal::raytracing;
        kernel void traceBoxes(instance_acceleration_structure scene [[buffer(0)]], device uint *out [[buffer(1)]],
                               uint i [[thread_position_in_grid]]) {
            ray r;
            r.origin = float3(-1.5f + float(i), 0, -2);
            r.direction = float3(0, 0, 1);
            r.min_distance = 0.01f;
            r.max_distance = 10.0f;
            intersection_params parameters;
            intersection_query<instancing, triangle_data> query;
            query.reset(r, scene, 0xffu, parameters);
            while (query.next()) {
                if (query.get_candidate_intersection_type() == intersection_type::bounding_box)
                    query.commit_bounding_box_intersection(1.5f);
            }
            if (query.get_committed_intersection_type() == intersection_type::bounding_box)
                out[i] = (query.get_committed_user_instance_id() << 8) | (query.get_committed_primitive_id() + 1);
            else
                out[i] = 0;
        }
        """, on: device)
        let pipeline = try device.makeComputePipelineState(function: #require(library.makeFunction(name: "traceBoxes")))
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .compute, type: .accelerationStructure())
        ]], features: ray)
        let group = try MetalBindGroup(device: device, layout: layout, group: 0, resources: [0: .tlas(tlas)])
        let output = try #require(device.makeBuffer(length: 16, options: .storageModeShared))
        let bindings = try MetalPassBindings(commandBuffer: command, layout: layout)
        try bindings.setBindGroup(group, index: 0)
        let compute = try #require(command.makeComputeCommandEncoder())
        compute.setComputePipelineState(pipeline)
        try bindings.apply(to: compute)
        compute.setBuffer(output, offset: 0, index: 1)
        compute.dispatchThreadgroups(.init(width: 1, height: 1, depth: 1),
                                    threadsPerThreadgroup: .init(width: 4, height: 1, depth: 1))
        compute.endEncoding()
        return output
    }

    @Test(arguments: [false, true])
    func triangleHitMovesWithTheRefittedInstance(residency: Bool) throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              MetalCapabilities(device: device, includeCounters: false).supportsRayQuery else { return }
        let query = try MetalRayQuery(device: device, features: ray, useResidencySets: residency)
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let buffer = try MetalBufferStore(device: device, size: 36, usage: [.copyDst, .blasInput])
        let values: [Float] = [-1, -1, 0, 1, -1, 0, 0, 1, 0]
        _ = try values.withUnsafeBytes { try queue.writeBuffer(buffer, data: $0) }
        let geometry = GpuBlasTriangleSize(vertexCount: 3, flags: .opaque)
        let blas = try query.makeBlas(sizes: .triangles([geometry]), flags: .allowUpdate, updateMode: .preferUpdate)
        let tlas = try query.makeTlas(maxInstances: 1, flags: .allowUpdate, updateMode: .preferUpdate)
        let library = try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        #include <metal_raytracing>
        using namespace metal;
        using namespace metal::raytracing;
        kernel void intersect_triangle(instance_acceleration_structure scene [[buffer(0)]],
                                       device uint *hit [[buffer(1)]]) {
            ray r;
            r.origin = float3(0, 0, 2);
            r.direction = float3(0, 0, -1);
            r.min_distance = 0.0f;
            r.max_distance = 4.0f;
            intersector<triangle_data, instancing> trace;
            trace.assume_geometry_type(geometry_type::triangle);
            auto result = trace.intersect(r, scene, 0xffu);
            hit[0] = uint(result.type == intersection_type::triangle);
        }
        """, on: device)
        let pipeline = try device.makeComputePipelineState(function: #require(library.makeFunction(name: "intersect_triangle")))
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .compute, type: .accelerationStructure())
        ]], features: ray)
        let group = try MetalBindGroup(device: device, layout: layout, group: 0,
                                       resources: [0: .tlas(tlas, useResidencySets: residency)])
        let result = try #require(device.makeBuffer(length: 4, options: .storageModeShared))
        for translate: Float in [0, 5] {
            result.contents().storeBytes(of: UInt32.max, as: UInt32.self)
            var transform = GpuRayTransform.identity
            transform.x.w = translate
            let recording = try queue.makeRecording()
            let command = recording.commandBuffer
            try query.build(
                blas: [.init(blas, geometry: .triangles([.init(size: geometry, vertices: buffer)]))],
                tlas: [.init(tlas, instances: [.init(blas, transform: transform, customData: 43)])], on: command
            )
            let bindings = try MetalPassBindings(commandBuffer: command, layout: layout)
            #expect(try bindings.setBindGroup(group, index: 0))
            let compute = try #require(command.makeComputeCommandEncoder())
            compute.setComputePipelineState(pipeline)
            try bindings.apply(to: compute)
            compute.setBuffer(result, offset: 0, index: 1)
            let one = MTLSize(width: 1, height: 1, depth: 1)
            compute.dispatchThreadgroups(one, threadsPerThreadgroup: one)
            compute.endEncoding()
            let direct = try drawTriangle(on: command, tlas: tlas, residency: residency, bundle: false)
            let replay = try drawTriangle(on: command, tlas: tlas, residency: residency, bundle: true)
            let serial = try queue.submit([recording])
            #expect(queue.poll(wait: true) == serial)
            try #require(command.status == .completed)
            #expect(result.contents().load(as: UInt32.self) == (translate == 0 ? 1 : 0))
            let colors = pixels(direct)
            #expect(colors == pixels(replay))
            let center = (8 * 16 + 8) * 4
            #expect(Array(colors[center..<(center + 4)]) == (translate == 0 ? [43, 80, 128, 255] : [0, 0, 0, 255]))
            #expect(Array(colors.prefix(4)) == [0, 0, 0, 255])
            #expect(blas.lastBuildWasRefit == (translate != 0))
            #expect(tlas.lastBuildWasRefit == (translate != 0))
        }
    }

    @Test func batchPreflightRetainsNoPartialBuildAndCompactionPreservesOriginal() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              MetalCapabilities(device: device, includeCounters: false).supportsRayQuery else { return }
        let query = try MetalRayQuery(device: device, features: ray)
        let queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
        let box = GpuBlasAABBSize(primitiveCount: 1)
        let buffer = try MetalBufferStore(device: device, size: 24, usage: [.copyDst, .blasInput])
        let bounds: [Float] = [-1, -1, -1, 1, 1, 1]
        _ = try bounds.withUnsafeBytes { try queue.writeBuffer(buffer, data: $0) }
        let b = try query.makeBlas(sizes: .aabbs([box]), flags: .allowCompaction)
        let t = try query.makeTlas(maxInstances: 1)
        let bottom = MetalBlasBuild(b, geometry: .aabbs([.init(size: box, boxes: buffer)]))
        let recording = try queue.makeRecording()
        let commands = recording.commandBuffer
        #expect(throws: GpuValidationError.self) {
            try query.build(blas: [bottom], tlas: [.init(t, instances: [.init(b), .init(b)])], on: commands)
        }
        #expect(!b.isBuilt && !t.isBuilt)
        try query.build(blas: [bottom], tlas: [.init(t, instances: [.init(b)])], on: commands)
        #expect(throws: GpuValidationError.self) { try b.compact(on: commands) }
        _ = try queue.submit([recording])
        try b.prepareCompaction(on: queue) { success in #expect(success) }
        _ = queue.poll(wait: true)
        try #require(commands.status == .completed)
        try #require(b.readyForCompaction)
        let copy = try queue.makeRecording()
        let compacted = try b.compact(on: copy.commandBuffer)
        try query.build(tlas: [.init(t, instances: [.init(compacted, customData: 7)])], on: copy.commandBuffer)
        let words = try traceBoxes(on: copy.commandBuffer, tlas: t)
        _ = try queue.submit([copy])
        _ = queue.poll(wait: true)
        #expect(copy.commandBuffer.status == .completed)
        let result = UnsafeBufferPointer(start: words.contents().assumingMemoryBound(to: UInt32.self), count: 4)
        #expect(Array(result) == [0, 0x701, 0x701, 0])
        #expect(b.resourceID != compacted.resourceID)
        #expect(b.isBuilt && compacted.isBuilt)
        #expect(!t.lastBuildWasRefit)
        #expect(throws: GpuValidationError.self) { try b.compact(on: copy.commandBuffer) }
    }
}
#endif
