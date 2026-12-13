import Testing
@testable import Rune
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("Direct Metal render pass commands")
struct MetalRenderPassTests {
    @Test func scissorAndViewportRespectTheSelectedMipExtent() throws {
        let extent = try MetalPassExtent(width: 16, height: 8)
        try extent.validateScissor(x: 1, y: 1, width: 15, height: 7)
        try extent.validateScissor(x: 16, y: 8, width: 0, height: 0)
        try extent.validateViewport(x: 0.5, y: 0, width: 15.5, height: 8)
        #expect(throws: GpuValidationError.self) { _ = try MetalPassExtent(width: 0, height: 8) }
        #expect(throws: GpuValidationError.self) { try extent.validateScissor(x: .max, y: 0, width: 1, height: 1) }
        #expect(throws: GpuValidationError.self) { try extent.validateScissor(x: 1, y: 0, width: .max, height: 1) }
        #expect(throws: GpuValidationError.self) { try extent.validateScissor(x: 3, y: 0, width: 12, height: 9) }
        #expect(throws: GpuValidationError.self) { try extent.validateViewport(x: 0, y: 0, width: .nan, height: 1) }
        #expect(throws: GpuValidationError.self) { try extent.validateViewport(x: 0, y: .infinity, width: 1, height: 1) }
        #expect(throws: GpuValidationError.self) {
            try extent.validateViewport(x: 0, y: 0, width: 1, height: 1, minDepth: 0.6, maxDepth: 0.3)
        }
    }

    #if canImport(Metal)
    @Test func midPassBufferRenameAndBundleResetAffectSeparatePixels() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let probe = try MetalDrawProbe(device)
        let library = try probe.library("""
        struct Input { float4 data [[attribute(0)]]; };
        struct Out { float4 pos [[position]]; float4 data; };
        vertex Out vs(uint id [[vertex_id]], Input v [[stage_in]]) { return Out{corner(id), v.data}; }
        fragment float4 fs(Out v [[stage_in]]) { return v.data; }
        """)
        let context = GpuPassContext(colorFormats: [.rgba8Unorm])
        let vs = try #require(library.makeFunction(name: "vs"))
        let fs = try #require(library.makeFunction(name: "fs"))
        let pipeline = try MetalBundlePipeline(device: device, context: context,
            layout: MetalBindingLayout(groups: [], features: []), vertex: vs, fragment: fs,
            vertexBuffers: [.init(stride: 0, attributes: [.init(format: .unorm8x4, location: 0)])])
        let vertex = try MetalBufferStore(device: device, size: 8, usage: [.vertex, .copyDst])
        #expect(try vertex.writeAhead(offset: 0, bytes: [255,0,0,255, 0,0,255,255], retiring: probe.queue.retirement))
        let bundle = try MetalRenderBundleEncoder(device: device, context: context)
        try bundle.setPipeline(pipeline)
        try bundle.setVertexBuffer(vertex, slot: 0, offset: 4)
        try bundle.draw(vertices: 0..<3)
        let blue = try bundle.finish()
        let size = GpuExtent3D(width: 4, height: 1)
        let target = try probe.queue.makeTexture(.init(format: .rgba8Unorm, size: size),
                                                  usage: [.copySrc, .renderAttachment])
        let read = try MetalBufferStore(device: device, size: 256, usage: [.copyDst, .mapRead])
        let desc = MTLRenderPassDescriptor()
        let color = try #require(desc.colorAttachments[0])
        color.texture = target.texture
        color.loadAction = .load
        color.storeAction = .store
        let commands = try probe.queue.makeRecording()
        var escaped: MetalRenderPass?
        try commands.withRenderPass(desc, context: context, targets: [target], bundles: [blue]) { pass in
            escaped = pass
            try pass.setViewport(x: 0, y: 0, width: 4, height: 1)
            try pass.setPipeline(pipeline)
            try pass.setVertexBuffer(vertex, slot: 0)
            try pass.setScissorRect(x: 0, y: 0, width: 1, height: 1)
            try pass.draw(vertices: 0..<3)
            let prepared = try vertex.writeAhead(offset: 0, bytes: [0,255,0,255], retiring: probe.queue.retirement)
            #expect(prepared && vertex.generation == 1)
            try pass.setScissorRect(x: 1, y: 0, width: 1, height: 1)
            try pass.draw(vertices: 0..<3)
            try pass.setScissorRect(x: 2, y: 0, width: 1, height: 1)
            try pass.executeBundles([blue])
            try pass.setScissorRect(x: 3, y: 0, width: 1, height: 1)
            try pass.draw(vertices: 0..<3)
            try pass.setPipeline(nil)
            try pass.draw(vertices: 0..<3)
        }
        let closed = try #require(escaped)
        #expect(throws: GpuValidationError.self) { try closed.draw(vertices: 0..<3) }
        #expect(color.loadAction == .load)
        #expect(target.initialization?.hasUninit != true)
        try commands.withBlits { batch in
            try batch.copyTextureToBuffer(from: .init(target), to: read,
                                          layout: .init(bytesPerRow: 256), size: size)
        }
        let serial = try probe.queue.submit([commands])
        #expect(probe.queue.poll(wait: true) == serial)
        #expect(commands.commandBuffer.status == .completed)
        #expect(Array(read.snapshot().bytes.prefix(16)) == [255,0,0,255, 0,255,0,255, 0,0,255,255, 0,0,0,0])
    }

    @Test func bundleAndFollowingDirectDrawRebindFragmentSlots() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let probe = try MetalDrawProbe(device)
        let library = try probe.library("""
            vertex float4 vs(uint id [[vertex_id]]) { return corner(id); }
            fragment float4 fs(constant float4 &color [[buffer(0)]]) { return color; }
            """)
        let context = GpuPassContext(colorFormats: [.rgba8Unorm])
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 0, visibility: .fragment, type: .buffer(type: .uniform, hasDynamicOffset: true))
        ]], features: [])
        let pipeline = try MetalBundlePipeline(device: device, context: context, layout: layout,
            vertex: #require(library.makeFunction(name: "vs")),
            fragment: #require(library.makeFunction(name: "fs")), vertexBuffers: [])
        let uniforms = try #require(device.makeBuffer(length: 512, options: .storageModeShared))
        let values = uniforms.contents().bindMemory(to: SIMD4<Float>.self, capacity: 32)
        values[0] = SIMD4(1, 0, 0, 1)
        values[16] = SIMD4(0, 1, 0, 1)
        let group = try MetalBindGroup(device: device, layout: layout, group: 0,
            resources: [0: .buffer(.init(uniforms, usage: .uniform, size: 16))])
        let builder = try MetalRenderBundleEncoder(device: device, context: context)
        try builder.setPipeline(pipeline)
        try builder.setBindGroup(group, index: 0, offsets: [256])
        try builder.draw(vertices: 0..<3)
        let bundle = try builder.finish()
        let size = GpuExtent3D(width: 3, height: 1)
        let target = try probe.queue.makeTexture(.init(format: .rgba8Unorm, size: size),
            usage: [.copySrc, .renderAttachment])
        let read = try MetalBufferStore(device: device, size: 256, usage: [.copyDst, .mapRead])
        let desc = MTLRenderPassDescriptor()
        let color = try #require(desc.colorAttachments[0])
        color.texture = target.texture
        color.loadAction = .clear
        color.storeAction = .store
        let commands = try probe.queue.makeRecording()
        try commands.withRenderPass(desc, context: context, targets: [target], reading: [group],
                                    bundles: [bundle]) { pass in
            for x in 0..<3 {
                try pass.setScissorRect(x: x, y: 0, width: 1, height: 1)
                if x == 1 {
                    try pass.executeBundles([bundle])
                } else {
                    try pass.setPipeline(pipeline)
                    try pass.setBindGroup(group, index: 0, offsets: [0])
                    try pass.draw(vertices: 0..<3)
                }
            }
        }
        try commands.withBlits { batch in
            try batch.copyTextureToBuffer(from: .init(target), to: read,
                                          layout: .init(bytesPerRow: 256), size: size)
        }
        let serial = try probe.queue.submit([commands])
        #expect(probe.queue.poll(wait: true) == serial)
        #expect(Array(read.snapshot().bytes.prefix(12)) == [255,0,0,255, 0,255,0,255, 255,0,0,255])
    }

    @Test func invalidAttachmentsAndOcclusionCannotLeakAnOpenPass() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let probe = try MetalDrawProbe(device)
        let commands = try probe.queue.makeRecording()
        let context = GpuPassContext(colorFormats: [.r8Unorm])
        let desc = MTLRenderPassDescriptor()
        #expect(throws: GpuValidationError.self) {
            try commands.withRenderPass(desc, context: context) { _ in }
        }
        let target = try probe.queue.makeTexture(.init(format: .r8Unorm, size: .init(width: 2, height: 2)),
                                                  usage: .renderAttachment)
        let color = try #require(desc.colorAttachments[0])
        color.texture = target.texture
        color.loadAction = .clear
        color.storeAction = .store
        let queries = try MetalQuerySet(device: device, kind: .occlusion, count: 2)
        #expect(throws: GpuValidationError.self) {
            try commands.withRenderPass(desc, context: context, targets: [target], occlusion: queries) {
                try $0.beginOcclusionQuery(0)
            }
        }
        try commands.withRenderPass(desc, context: context, targets: [target]) { _ in }
        try probe.queue.submit([commands])
        commands.commandBuffer.waitUntilCompleted()
        #expect(commands.commandBuffer.status == .completed)
    }
    #endif
}
