import Testing
@testable import Rune
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("External texture stage bindings")
struct MetalExternalTextureTests {
    private func layout() throws -> MetalBindingLayout {
        try MetalBindingLayout(groups: [
            [.init(binding: 0, visibility: [.compute, .fragment], type: .externalTexture),
             .init(binding: 1, visibility: .fragment, type: .sampler())],
            [.init(binding: 0, visibility: .compute, type: .texture()),
             .init(binding: 1, visibility: .compute, type: .buffer(type: .uniform)),
             .init(binding: 2, visibility: .compute, type: .buffer(type: .storage(readOnly: false)))],
        ], features: .externalTexture)
    }

    @Test func externalTextureExpandsInsideTheDeclaredStageOnly() throws {
        let layout = try layout()
        let params = try layout.compute.externalArguments(group: 0, binding: 0)
        for index in 0...2 {
            #expect(params.declaration.contains("rune_external_0_0_\(index) [[texture(\(index))]]"))
        }
        #expect(params.declaration.contains("rune_external_0_0_params [[buffer(0)]]"))
        #expect(layout.compute.target(group: 1, binding: 0) == .texture(3, mutable: false))
        #expect(layout.compute.target(group: 1, binding: 1) == .buffer(1, mutable: false))
        #expect(layout.compute.target(group: 1, binding: 2) == .buffer(2, mutable: true))
        #expect(layout.compute.sizesBuffer == 3)
        #expect(layout.fragment.target(group: 0, binding: 1) == .sampler(0))
        #expect(throws: GpuValidationError.self) { try layout.vertex.externalArguments(group: 0, binding: 0) }
        #expect(throws: GpuValidationError.self) { try layout.compute.externalArguments(group: 1, binding: 0) }
    }

    #if canImport(Metal)
    @Test func rgbaBgraAndYuvPlanesSampleAndLoadOnDevice() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return }
        let queue = try #require(device.makeCommandQueue())
        let layout = try layout()
        let args = try layout.compute.externalArguments(group: 0, binding: 0)
        let source = MetalExternalTextureShader.source + """

        kernel void external_read(\(args.declaration),
            texture2d<float> tint [[texture(3)]], constant float4& scale [[buffer(1)]],
            device float4* result [[buffer(2)]]) {
            constexpr sampler smp(coord::normalized, address::clamp_to_edge, filter::nearest);
            float4 factor = tint.read(uint2(0u)) * scale;
            result[0] = rune_external_load(\(args.values), uint2(0u)) * factor;
            result[1] = rune_external_sample(\(args.values), smp, float2(0.5f)) * factor;
            result[2] = float4(float2(\(args.dimensions)), 0.0f, 0.0f);
            result[3] = rune_external_load(\(args.values), \(args.dimensions));
        }
        """
        let library = try MetalShaderVersion.makeLibrary(source: source, on: device)
        let function = try #require(library.makeFunction(name: "external_read"))
        let pipeline = try device.makeComputePipelineState(function: function)

        func plane(_ format: GpuTextureFormat, _ bytes: [UInt8]) throws -> MetalTextureBinding {
            let pixel = try #require(format.metalPixelFormat)
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixel, width: 1, height: 1, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = .shaderRead
            let texture = try #require(device.makeTexture(descriptor: desc))
            bytes.withUnsafeBytes {
                if let base = $0.baseAddress {
                    texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                                    withBytes: base, bytesPerRow: $0.count)
                }
            }
            return try MetalTextureBinding(texture, format: format)
        }

        let tint = try plane(.rgba8Unorm, [255, 255, 255, 255])
        let scale = try #require(device.makeBuffer(length: 16, options: .storageModeShared))
        scale.contents().storeBytes(of: SIMD4<Float>(repeating: 1), as: SIMD4<Float>.self)
        let output = try #require(device.makeBuffer(length: 64, options: .storageModeShared))
        let second = try MetalBindGroup(device: device, layout: layout, group: 1, resources: [
            0: .texture(tint), 1: .buffer(.init(scale, usage: .uniform)), 2: .buffer(.init(output, usage: .storage))
        ])

        func check(_ descriptor: ExternalTextureDescriptor, _ views: [MetalTextureBinding],
                   direct: Bool = false, expected: SIMD4<Float>) throws {
            let external = try MetalExternalTexture(device: device, descriptor: descriptor,
                                                    planes: views, features: .externalTexture)
            let resource: MetalBindingResource = direct ? .texture(views[0]) : .externalTexture(external)
            let first = try MetalBindGroup(device: device, layout: layout, group: 0, resources: [0: resource])
            external.destroy()
            #expect(external.isDestroyed)
            #expect(throws: GpuValidationError.self) {
                try MetalBindGroup(device: device, layout: layout, group: 0, resources: [0: .externalTexture(external)])
            }
            let command = try #require(queue.makeCommandBuffer())
            let pass = try MetalPassBindings(commandBuffer: command, layout: layout)
            try pass.setBindGroup(first, index: 0)
            try pass.setBindGroup(second, index: 1)
            let encoder = try #require(command.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            try pass.apply(to: encoder)
            let one = MTLSize(width: 1, height: 1, depth: 1)
            encoder.dispatchThreadgroups(one, threadsPerThreadgroup: one)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
            let values = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: 4)
            for i in 0...1 {
                for j in 0..<4 { #expect(abs(values[i][j] - expected[j]) < 0.001) }
            }
            #expect(values[2] == SIMD4<Float>(1, 1, 0, 0))
            #expect(values[3] == SIMD4<Float>.zero)
        }

        let rgba = try ExternalTextureDescriptor(width: 1, height: 1, format: .rgba)
        let packed = try plane(.rgba8Unorm, [255, 128, 64, 127])
        let values = SIMD4<Float>(255, 128, 64, 127) / 255
        try check(rgba, [packed], expected: values)
        try check(rgba, [packed], direct: true, expected: values)
        try check(rgba, [plane(.bgra8Unorm, [64, 128, 255, 127])], expected: values)

        for matrix in [SurfaceMatrix.bt601, .bt709] {
            let color = SurfaceColorInfo(matrix: matrix, transfer: .bt709)
            let nv = try ExternalTextureDescriptor(size: (2, 2), format: .nv12Video, color: color)
            let two = try ExternalTextureDescriptor(width: 1, height: 1, format: .nv12,
                yuvConversionMatrix: nv.yuvConversionMatrix, gamutConversionMatrix: nv.gamutConversionMatrix,
                srcTransferFunction: nv.srcTransferFunction, dstTransferFunction: nv.dstTransferFunction)
            let converted = two.convertYCbCr(SIMD3<Float>(98, 145, 132) / 255)
            let y = try plane(.r8Unorm, [98])
            try check(two, [y, plane(.rg8Unorm, [145, 132])], expected: SIMD4(converted, 1))
            let three = try ExternalTextureDescriptor(width: 1, height: 1, format: .yu12,
                yuvConversionMatrix: nv.yuvConversionMatrix, gamutConversionMatrix: nv.gamutConversionMatrix,
                srcTransferFunction: nv.srcTransferFunction, dstTransferFunction: nv.dstTransferFunction)
            try check(three, [y, plane(.r8Unorm, [145]), plane(.r8Unorm, [132])], expected: SIMD4(converted, 1))
            let p010 = try ExternalTextureDescriptor(size: (2, 2), format: .p010Video, color: color)
            let high = try ExternalTextureDescriptor(width: 1, height: 1, format: .nv12,
                yuvConversionMatrix: p010.yuvConversionMatrix, srcTransferFunction: p010.srcTransferFunction)
            let normalized = SIMD3<Float>(98, 145, 132) * (256 / 65535)
            try check(high, [plane(.r16Unorm, [0, 98]), plane(.rg16Unorm, [0, 145, 0, 132])],
                      expected: SIMD4(high.convertYCbCr(normalized), 1))
        }
    }
    #endif
}
