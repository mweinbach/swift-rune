import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#elseif canImport(CRuneOffscreenGL)
import CRuneGL
#endif

@Suite("Mipmap generation strategies")
struct MipmapGeneratorTests {
    private func select(
        _ format: GpuTextureFormat, metal: Bool = true, dimension: GpuTextureDimension = .d2,
        samples: UInt32 = 1, count: UInt32 = 2, usage: GpuTextureUsage = RENDER_DOWNSAMPLE_USAGES,
        features: GpuRequiredFeatures = []
    ) throws -> MipmapGenerator.Strategy? {
        try MipmapGenerator.selectStrategy(nativeMetal: metal, format: format, dimension: dimension,
                                           sampleCount: samples, mipLevelCount: count, usage: usage, features: features)
    }

    @Test func linearColorsUseHardwareBlitsAndSRGBRequiresDownsampling() throws {
        let linear: [GpuTextureFormat] = [.r8Unorm, .r8Snorm, .rg8Unorm, .rg8Snorm, .rgba8Unorm,
                                         .rgba8Snorm, .bgra8Unorm, .r16Float, .rg16Float, .rgba16Float,
                                         .rgb10a2Unorm]
        for f in linear {
            #expect(try select(f, usage: []) == .metalBlit)
            #expect(try select(f, dimension: .d3) == .metalBlit)
            #expect(try select(f, metal: false) == .renderPass)
            #expect(try select(f, count: 1, usage: []) == nil)
        }
        for f in [GpuTextureFormat.rgba8UnormSrgb, .bgra8UnormSrgb] {
            #expect(try select(f) == .renderPass)
            #expect(try select(f, metal: false) == .renderPass)
            #expect(try select(f, count: 1, usage: []) == nil)
            #expect(throws: MipmapError.unsupportedFormat(f)) {
                try MipmapGenerator.validateMetalBlit(format: f, dimension: .d2, sampleCount: 1, features: .metal)
            }
            #expect(throws: MipmapError.missingUsage(required: RENDER_DOWNSAMPLE_USAGES, actual: .textureBinding)) {
                _ = try select(f, usage: .textureBinding)
            }
            #expect(throws: MipmapError.unsupportedDimension(.d3)) { _ = try select(f, dimension: .d3) }
        }
    }

    @Test func floatAndNormalizedGatesAreIndependent() throws {
        for f in [GpuTextureFormat.r32Float, .rg32Float, .rgba32Float, .rg11b10Ufloat] {
            let feature: GpuRequiredFeatures = f == .rg11b10Ufloat ? .rg11b10UfloatRenderable : .float32Filterable
            #expect(throws: MipmapError.unsupportedFormat(f)) { _ = try select(f) }
            #expect(try select(f, features: feature) == .metalBlit)
            #expect(try select(f, metal: false, features: feature) == .renderPass)
        }
        for f in [GpuTextureFormat.r16Unorm, .rg16Unorm, .rgba16Unorm, .r16Snorm, .rg16Snorm, .rgba16Snorm] {
            #expect(throws: MipmapError.unsupportedFormat(f)) { _ = try select(f) }
            #expect(try select(f, metal: false, features: .textureFormat16bitNorm) == .renderPass)
        }
    }

    @Test func validationPrecedesSingleMipAndUsageFastPaths() {
        let rejected: [GpuTextureFormat] = [
            .r32Uint, .rgba8Uint, .rgba16Sint, .rgb9e5Ufloat, .rgb10a2Uint, .r64Uint, .nv12, .p010,
            .depth24Plus, .depth32FloatStencil8, .stencil8, .bc6hRgbFloat, .astc12x12Hdr, .etc2Rgb8Unorm,
        ]
        for format in rejected {
            #expect(throws: MipmapError.unsupportedFormat(format)) {
                _ = try select(format, count: 1, features: .metal)
            }
        }
        #expect(throws: MipmapError.multisampled(4)) {
            _ = try select(.depth24Plus, dimension: .d1, samples: 4, count: 1)
        }
        #expect(throws: MipmapError.unsupportedDimension(.d1)) { _ = try select(.rgba8Unorm, dimension: .d1) }
        #expect(throws: MipmapError.unsupportedDimension(.d3)) {
            _ = try select(.rgba16Float, metal: false, dimension: .d3, count: 1)
        }
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    private func read(_ texture: GpuFrameTexture, mip: Int) throws -> [UInt8] {
        let device = texture.device
        #if canImport(Metal)
        let view = try #require(texture.metalTexture.makeTextureView(
            pixelFormat: texture.metalTexture.pixelFormat, textureType: .type2D,
            levels: mip..<(mip + 1), slices: 0..<1))
        return try device.wrap(view, usage: .copySrc).readRaw()
        #else
        try device.renderer.context.makeCurrent()
        let copy = try device.makeTexture(width: max(1, texture.width >> mip), height: max(1, texture.height >> mip),
                                          format: texture.format, usage: [.copySrc, .renderAttachment])
        let vertex = """
        void main() {
            float x = float((gl_VertexID & 1) * 2 - 1);
            float y = float((gl_VertexID & 2) - 1);
            gl_Position = vec4(x, y, 0., 1.);
        }
        """
        let fragment = """
        out vec4 outColor;
        uniform sampler2D uTex0;
        void main() { outColor = texelFetch(uTex0, ivec2(gl_FragCoord.xy), \(mip)); }
        """
        var error = [CChar](repeating: 0, count: 512)
        guard let program = rune_gl_pass_program(device.pass, vertex, fragment, &error, 512) else {
            throw GpuFrameDevice.glError(error)
        }
        defer { rune_gl_pass_delete_program(device.pass, program) }
        var name = texture.glTexture
        guard rune_gl_pass_draw(device.pass, program, copy.glFramebuffer, Int32(copy.width), Int32(copy.height),
                                &name, 1, nil, 0, texture.format.isSRGB ? RuneGLPassReplaceSRGB : RuneGLPassReplace,
                                &error, 512) != 0 else { throw GpuFrameDevice.glError(error) }
        return try copy.readRaw()
        #endif
    }

    @Test func deviceDownsamplesInLinearLightAndCachesByFormat() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(renderer)
        let generator = MipmapGenerator(device: device)
        #expect(generator.cachedPipelineCount == 0)
        for format in [GpuTextureFormat.rgba8Unorm, .rgba8UnormSrgb] {
            let target = try device.makeTexture(width: 8, height: 4, format: format,
                                                usage: [.copySrc, .copyDst, .textureBinding, .renderAttachment],
                                                mipLevelCount: 4)
            var source: [UInt8] = []
            for y in 0..<4 {
                for x in 0..<8 {
                    let value: UInt8 = (x + y).isMultiple(of: 2) ? 255 : 0
                    source += [value, value, value, 255]
                }
            }
            for _ in 0..<2 {
                let commands = try GpuFrameCommands(target)
                try commands.upload(source, into: target)
                try generator.generate(commands, texture: target)
                try commands.commit()
                try commands.complete(wait: true)
                #expect(throws: MipmapError.invalidTexture) { try generator.generate(commands, texture: target) }
            }
            #expect(try target.readRaw() == source)
            let expected = format.isSRGB ? 188 : 128
            for mip in 1..<4 {
                let bytes = try read(target, mip: mip)
                #expect(bytes.count == max(1, 8 >> mip) * max(1, 4 >> mip) * 4)
                for i in stride(from: 0, to: bytes.count, by: 4) {
                    #expect(abs(Int(bytes[i]) - expected) <= 2)
                    #expect(bytes[i] == bytes[i + 1] && bytes[i] == bytes[i + 2])
                    #expect(bytes[i + 3] == 255)
                }
            }
        }
        #if canImport(Metal)
        #expect(generator.cachedPipelineCount == 1)
        #else
        #expect(generator.cachedPipelineCount == 2)
        #endif
    }

    @Test func hdrAndOddTexturesPreserveOutOfRangeColorAndStartAtZero() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(renderer)
        let target = try device.makeTexture(width: 7, height: 3, format: .rgba16Float,
                                            usage: [.copySrc, .copyDst, .textureBinding, .renderAttachment],
                                            mipLevelCount: 3)
        let first = try GpuFrameCommands(target)
        try generateMipmaps(device: device, commands: first, texture: target)
        try first.commit()
        try first.complete(wait: true)
        #expect(try read(target, mip: 2) == [UInt8](repeating: 0, count: 8))
        let sample: [UInt8] = [0, 0x44, 0, 0x40, 0, 0xbc, 0, 0x3c] // 4, 2, -1, 1
        let second = try GpuFrameCommands(target)
        try second.upload(Array(repeating: sample, count: 21).flatMap { $0 }, into: target)
        try generateMipmaps(device: device, commands: second, texture: target)
        try second.commit()
        try second.complete(wait: true)
        #expect(try read(target, mip: 2) == sample)
        #expect(throws: ToolingError.self) {
            _ = try device.makeTexture(width: 7, height: 3, format: .rgba8Unorm, usage: [], mipLevelCount: 4)
        }
    }
    #endif
}
