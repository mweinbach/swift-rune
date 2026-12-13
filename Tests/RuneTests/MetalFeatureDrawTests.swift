#if canImport(Metal)
@preconcurrency import Metal
import Testing
@testable import Rune

/// The backend draws are checked against exact integer/packed bit patterns
/// and analytic filter values so a device does not need a second GPU stack.
final class MetalDrawProbe {
    let device: MTLDevice
    let queue: MetalUploadQueue
    let features: GpuRequiredFeatures
    let limits: GpuDeviceLimits
    static let triangle = """
    float4 corner(uint id) {
        return float4(id == 1 ? 3.0f : -1.0f, id == 2 ? 3.0f : -1.0f, 0.0f, 1.0f);
    }
    """
    static let vs = "vertex float4 vs(uint id [[vertex_id]]) { return corner(id); }"

    init(_ device: MTLDevice) throws {
        self.device = device
        features = MetalCapabilities(device: device, includeCounters: false).features
        limits = .metal(device)
        queue = MetalUploadQueue(try #require(device.makeCommandQueue()))
    }

    func library(_ shader: String) throws -> MTLLibrary {
        try MetalShaderVersion.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        \(Self.triangle)
        \(shader)
        """, on: device)
    }

    func draw(
        _ shaders: MTLLibrary, _ formats: [GpuTextureFormat?],
        size: GpuExtent3D = .init(width: 1, height: 1),
        samples: UInt32 = 1, vertices: [MetalVertexLayout.Buffer?] = [], cache: MetalPipelineCache? = nil,
        configure: (Int, MTLRenderPipelineColorAttachmentDescriptor) -> Void = { _, _ in },
        bind: (MTLRenderCommandEncoder) throws -> Void = { _ in }
    ) throws -> [[UInt8]] {
        let context = GpuPassContext(colorFormats: formats, sampleCount: samples)
        let vertex = try #require(shaders.makeFunction(name: "vs"))
        let fragment = try #require(shaders.makeFunction(name: "fs"))
        let pipeline = try MetalBundlePipeline(
            device: device, context: context, layout: MetalBindingLayout(groups: [], features: features),
            vertex: vertex, fragment: fragment,
            vertexBuffers: vertices, cache: cache, configureTarget: configure
        )
        let pass = MTLRenderPassDescriptor()
        var targets: [(MetalTextureResource, MetalBufferStore, Int)] = []
        for (index, format) in formats.enumerated() {
            guard let format else { continue }
            let single = try queue.makeTexture(.init(format: format, size: size), usage: [.copySrc, .renderAttachment])
            let row = Int(try #require(format.blockCopySize())) * Int(size.width)
            try #require(row <= 256)
            let buffer = try MetalBufferStore(device: device, size: 256 * Int(size.height), usage: [.mapRead, .copyDst])
            targets.append((single, buffer, row))
            let target = try #require(pass.colorAttachments[index])
            target.loadAction = .clear
            target.storeAction = .store
            target.texture = single.texture
            if samples > 1 {
                let ms = try queue.makeTexture(.init(format: format, size: size, samples: samples), usage: .renderAttachment)
                target.texture = ms.texture
                target.resolveTexture = single.texture
                target.storeAction = .multisampleResolve
            }
        }
        let recording = try queue.makeRecording()
        let encoder = try #require(recording.commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(pipeline.state)
        try bind(encoder)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        try recording.withBlits { blit in
            for (texture, buffer, _) in targets {
                _ = texture.initialization?.step(.writeFull(.single(mip: 0, layer: 0)))
                try blit.copyTextureToBuffer(from: .init(texture), to: buffer,
                                              layout: .init(bytesPerRow: 256), size: size)
            }
        }
        let serial = try queue.submit([recording])
        #expect(queue.poll(wait: true) == serial)
        try #require(recording.commandBuffer.status == .completed)
        return targets.map { _, buffer, row in
            let bytes = buffer.snapshot().bytes
            return (0..<Int(size.height)).flatMap { y in bytes[y * 256..<(y * 256 + row)] }
        }
    }

    static func bytes<T>(_ values: [T]) -> [UInt8] {
        values.withUnsafeBytes { Array($0) }
    }

    static func floats(_ bytes: [UInt8]) -> [Float] {
        bytes.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Float.self) }
        }
    }
}

@Suite("Native Metal filter, resolve and half precision shader parity")
struct MetalFeatureDrawTests {
    typealias Probe = MetalDrawProbe

    @Test func rg11b10HDRBlendsAndResolvesWithoutClamping() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let p = try Probe(device)
        guard p.features.contains(.rg11b10UfloatRenderable) else { return }
        let lib = try p.library("""
        \(Probe.vs)
        fragment float4 fs() { return float4(2.0f, 1.0f, 6.0f, .5f); }
        """)
        let packed: UInt32 = (15 << 6) | ((14 << 6) << 11) | ((16 << 5 | 16) << 22)
        for samples: UInt32 in [1, 4] where samples == 1 || MetalSampleCounts(device: device).x4 {
            let bytes = try p.draw(lib, [.rg11b10Ufloat], size: .init(width: 4, height: 4),
                                   samples: samples, configure: { _, target in
                target.isBlendingEnabled = true
                target.sourceRGBBlendFactor = .sourceAlpha
                target.destinationRGBBlendFactor = .oneMinusSourceAlpha
            })[0]
            #expect(bytes == Probe.bytes(Array(repeating: packed, count: 16)))
        }
    }

    @Test func float32Filterable2DAndCubeUseFractionalMipsWithAndWithoutRenderTargets() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let p = try Probe(device)
        guard p.features.contains(.float32Filterable) else { return }
        let lib = try p.library("""
        \(Probe.vs)
        fragment float4 fs(float4 pos [[position]], texturecube<float> env [[texture(0)]],
                           texture2d<float> r [[texture(1)]], texture2d<float> rg [[texture(2)]]) {
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
            if (pos.y >= 1.0f) {
                float2 uv = float2(.5f);
                return float4(r.sample(s, uv, level(0)).r, rg.sample(s, uv, level(0)).rg, 1.0f);
            }
            const float3 dirs[6] = {
                float3(1,.25f,-.35f), float3(-1,-.25f,.35f), float3(.3f,1,-.2f),
                float3(-.3f,-1,.2f), float3(.2f,-.3f,1), float3(-.2f,.3f,-1)
            };
            return env.sample(s, dirs[uint(pos.x)], level(.5f));
        }
        """)
        for usage: GpuTextureUsage in [.sampleAndCopy, [.sampleAndCopy, .renderAttachment]] {
            let env = try p.queue.makeTexture(
                .init(format: .rgba32Float, size: .init(width: 4, height: 4, depthOrArrayLayers: 6), mips: 2),
                usage: usage
            )
            let array = try env.makeView()
            var expected: [Float] = []
            for face: UInt32 in 0..<6 {
                for mip: UInt32 in 0...1 {
                    let n = 4 >> mip
                    let color: [Float] = [Float(face), 2 * Float(mip), -0.25, 4]
                    let payload = Probe.bytes(Array(repeating: color, count: n * n).flatMap { $0 })
                    try p.queue.writeTexture(array, mip: mip, origin: .init(z: face),
                                             size: .init(width: UInt32(n), height: UInt32(n)),
                                             layout: .init(bytesPerRow: UInt32(n) * 16), data: payload)
                }
                expected += [Float(face), 1, -0.25, 4]
            }
            let cube = try env.makeView(dimension: .cube)
            let size = GpuExtent3D(width: 2, height: 2)
            let r = try p.queue.makeTexture(.init(format: .r32Float, size: size), usage: usage)
            let rg = try p.queue.makeTexture(.init(format: .rg32Float, size: size), usage: usage)
            try p.queue.writeTexture(r.makeView(), size: size, layout: .init(bytesPerRow: 8),
                                     data: Probe.bytes([Float](arrayLiteral: 1, 2, 3, 4)))
            try p.queue.writeTexture(rg.makeView(), size: size, layout: .init(bytesPerRow: 16),
                                     data: Probe.bytes([Float](arrayLiteral: 0, -2, 4, -4, 8, -6, 12, -8)))
            let bytes = try p.draw(lib, [.rgba32Float], size: .init(width: 6, height: 2), bind: { encoder in
                encoder.setFragmentTexture(cube.texture, index: 0)
                encoder.setFragmentTexture(r.texture, index: 1)
                encoder.setFragmentTexture(rg.texture, index: 2)
            })[0]
            expected += Array(repeating: [Float](arrayLiteral: 2.5, 6, -5, 1), count: 6).flatMap { $0 }
            #expect(Probe.floats(bytes) == expected)
        }
    }

    @Test func sharedExponentUploadPreservesHDRAndInterpolatesBothRows() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let p = try Probe(device)
        let lib = try p.library("""
        \(Probe.vs)
        fragment float4 fs(float4 pos [[position]], texture2d<float> src [[texture(0)]]) {
            constexpr sampler n(coord::normalized, address::clamp_to_edge, filter::nearest);
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
            if (pos.y < 1.0f) { return src.sample(n, pos.xy / float2(4, 2), level(0)); }
            return src.sample(s, float2((pos.x + .5f) / 4.0f, .5f), level(0));
        }
        """)
        func pack(_ r: UInt32, _ g: UInt32, _ b: UInt32, _ e: UInt32) -> UInt32 {
            r | (g << 9) | (b << 18) | (e << 27)
        }
        let a = pack(256, 96, 16, 18), b = pack(0, 192, 8, 20), c = pack(256, 1, 16, 21)
        let values = Probe.bytes([a, b, c, 0, 0, c, b, a])
        let size = GpuExtent3D(width: 4, height: 2)
        let expected: [Float] = [
            4, 1.5, 0.25, 1, 0, 12, 0.5, 1, 32, 0.125, 2, 1, 0, 0, 0, 1,
            9, 3.40625, 0.6875, 1, 16, 6.0625, 1.25, 1, 9, 3.40625, 0.6875, 1, 2, 0.75, 0.125, 1
        ]
        for shared in [false, true] {
            if shared && !MetalSharedTexturePolicy.sharedTextures(on: device) { continue }
            let plan = try GpuTexturePlan(.init(format: .rgb9e5Ufloat, size: size), usage: .sampleAndCopy,
                                          features: [], limits: p.limits, samples: .init(device: device),
                                          sharedTextures: shared)
            #expect(plan.shared == shared)
            let t = try MetalTextureResource(device: device, plan: plan, label: "RGB9E5")
            try p.queue.writeTexture(t.makeView(), size: size, layout: .init(bytesPerRow: 16), data: values)
            let result = try p.draw(lib, [.rgba32Float], size: size, bind: { encoder in
                encoder.setFragmentTexture(t.texture, index: 0)
            })[0]
            #expect(Probe.floats(result) == expected)
        }
    }

    @Test func wgslHalfVaryingsAndComputeFMAMatchExactIEEEHalfPatterns() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let p = try Probe(device)
        guard p.features.contains(.shaderF16) else { return }
        let translated = try WGSLToMSL.translateLibrary("""
        enable f16;
        fn makeColor() -> vec4<f16> { return vec4<f16>(0.5h, 0.25h, 0.75h, 1.0h); }
        fn shade(color: vec4<f16>) -> vec4<f32> {
            let tint = vec4<f16>(0.5h, 1.0h, 0.5h, 1.0h);
            return vec4<f32>(color * tint);
        }
        fn update(src: vec4<f16>) -> vec4<f16> {
            let scale = vec4<f16>(1.5h, 0.75h, 2.0h, 0.5h);
            let bias = vec4<f16>(0.25h, 0.5h, 0.125h, 1.0h);
            return fma(src, scale, bias);
        }
        """, requiring: "shade", features: p.features)
        let lib = try p.library("""
        struct RuneEnv { uint unused; };
        \(translated)
        struct Output { float4 position [[position]]; half4 color; };
        vertex Output vs(uint id [[vertex_id]]) {
            RuneEnv env{};
            return Output{ corner(id), makeColor(env) };
        }
        fragment float4 fs(Output v [[stage_in]]) {
            RuneEnv env{};
            return shade(env, v.color);
        }
        kernel void run(device const half4 *src [[buffer(0)]], device half4 *dst [[buffer(1)]],
                        uint i [[thread_position_in_grid]]) {
            RuneEnv env{};
            dst[i] = update(env, src[i]);
        }
        """)
        let bytes = try p.draw(lib, [.rgba16Float])[0]
        #expect(bytes == Probe.bytes([UInt16](arrayLiteral: 0x3400, 0x3400, 0x3600, 0x3c00)))
        let input: [UInt16] = [
            0x3c00, 0x4000, 0x3800, 0x4400, 0x4000, 0x4400, 0x3c00, 0,
            0xbc00, 0, 0x3400, 0x4000, 0x3800, 0x3c00, 0x3e00, 0xbc00
        ]
        let expected: [UInt16] = [
            0x3f00, 0x4000, 0x3c80, 0x4200, 0x4280, 0x4300, 0x4040, 0x3c00,
            0xbd00, 0x3800, 0x3900, 0x4000, 0x3c00, 0x3d00, 0x4240, 0x3800
        ]
        let src = try MetalBufferStore(device: device, size: 32, usage: [.storage, .copyDst])
        let dst = try MetalBufferStore(device: device, size: 32, usage: [.storage, .copySrc])
        try p.queue.writeBuffer(src, data: Probe.bytes(input))
        let fn = try #require(lib.makeFunction(name: "run"))
        let state = try device.makeComputePipelineState(function: fn)
        let rec = try p.queue.makeRecording()
        let compute = try #require(rec.commandBuffer.makeComputeCommandEncoder())
        compute.setComputePipelineState(state)
        compute.setBuffer(src.metalBuffer, offset: 0, index: 0)
        compute.setBuffer(dst.metalBuffer, offset: 0, index: 1)
        compute.dispatchThreadgroups(.init(width: 1, height: 1, depth: 1),
                                     threadsPerThreadgroup: .init(width: 4, height: 1, depth: 1))
        compute.endEncoding()
        let serial = try p.queue.submit([rec])
        #expect(p.queue.poll(wait: true) == serial)
        try #require(rec.commandBuffer.status == .completed)
        #expect(dst.snapshot().bytes == Probe.bytes(expected))
    }
}
#endif
