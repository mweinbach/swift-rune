import Foundation
#if canImport(Metal)
import Metal
#endif
#if canImport(CRuneGL)
import CRuneGL
#endif

/// The native texture pass implements the same BT.2100 transfer functions
/// as CaptureEncode. One fragment body serves both Metal and GL.
final class GpuFrameConversion {
    private static let transform = """
    float finiteChannel(float c) {
        return c > 0.0 ? min(65504.0, c) : (c < 0.0 ? max(-65504.0, c) : 0.0);
    }
    float pq(float c) {
        if (c <= 0.0) return 0.0;
        if (c >= 1.0) return 1.0;
        float y = pow(c, 2610.0 / 16384.0);
        float ratio = (3424.0 / 4096.0 + 2413.0 / 128.0 * y) / (1.0 + 2392.0 / 128.0 * y);
        return clamp(pow(ratio, 2523.0 / 32.0), 0.0, 1.0);
    }
    float hlg(float c) {
        if (c <= 0.0) return 0.0;
        if (c <= 1.0 / 12.0) return sqrt(3.0 * c);
        return clamp(0.17883277 * log(12.0 * c - 0.28466892) + 0.5599107, 0.0, 1.0);
    }
    vec4 captureColor(vec4 value, vec4 params) {
        float a = value.a > 0.0 ? min(1.0, value.a) : 0.0;
        vec3 c = value.rgb;
        if (params.w > 0.0) c = a > 0.0 ? c / a : vec3(0.0);
        if (params.x == 0.0) return vec4(c, a);
        c = vec3(finiteChannel(c.r), finiteChannel(c.g), finiteChannel(c.b));
        vec3 rgb = vec3(
            dot(c, vec3(0.6274039, 0.32928303, 0.043313067)),
            dot(c, vec3(0.06909729, 0.9195404, 0.011362315)),
            dot(c, vec3(0.01639144, 0.08801331, 0.89559525))
        );
        if (params.x == 1.0) {
            vec3 y = clamp(rgb * params.y, vec3(0.0), vec3(params.z));
            return vec4(pq(y.r), pq(y.g), pq(y.b), a);
        }
        vec3 d = clamp(rgb / 4.922419, vec3(0.0), vec3(1.0));
        float luma = dot(vec3(0.2627, 0.6780, 0.0593), d);
        if (luma <= 0.0) return vec4(0.0, 0.0, 0.0, a);
        vec3 scene = clamp(d * pow(luma, -1.0 / 6.0), vec3(0.0), vec3(1.0));
        return vec4(hlg(scene.r), hlg(scene.g), hlg(scene.b), a);
    }
    """

    private let device: GpuFrameDevice
    private let format: GpuTextureFormat
    private let over: Bool
    #if canImport(Metal)
    private let pipeline: MTLRenderPipelineState
    #elseif canImport(CRuneOffscreenGL)
    private let program: OpaquePointer
    #endif

    init(device: GpuFrameDevice, format: GpuTextureFormat, over: Bool = false) throws {
        self.device = device
        self.format = format
        self.over = over
        #if canImport(Metal)
        pipeline = try Self.makeMetalPipeline(device.metalDevice, format: format, over: over)
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        program = try Self.makeGLProgram(device.pass)
        #else
        throw OffscreenRenderError.unavailable("This platform has no GPU conversion pass")
        #endif
    }

    #if canImport(Metal)
    static func makeMetalPipeline(_ device: MTLDevice, format: GpuTextureFormat,
                                  over: Bool = false) throws -> MTLRenderPipelineState {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        typedef float3 vec3;
        typedef float4 vec4;
        \(Self.transform)
        vertex float4 runeCaptureVertex(uint i [[vertex_id]]) {
            return float4((i & 1u) ? 3.0 : -1.0, (i & 2u) ? 3.0 : -1.0, 0.0, 1.0);
        }
        fragment float4 runeCaptureColor(float4 pos [[position]],
                                         texture2d<float, access::read> input [[texture(0)]],
                                         constant float4 &params [[buffer(0)]]) {
            return captureColor(input.read(uint2(pos.xy)), params);
        }
        """
        let library = try MetalShaderVersion.makeLibrary(source: source, on: device) { options in
            options.fastMathEnabled = false
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "runeCaptureVertex")
        desc.fragmentFunction = library.makeFunction(name: "runeCaptureColor")
        desc.colorAttachments[0].pixelFormat = try GpuFrameTexture.metalFormat(format)
        if over {
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: desc)
    }
    #endif

    #if canImport(CRuneGL)
    static func makeGLProgram(_ pass: OpaquePointer) throws -> OpaquePointer {
        let vertex = """
        void main() {
            vec2 xy = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1));
            gl_Position = vec4(xy * 2.0 - 1.0, 0.0, 1.0);
        }
        """
        let fragment = """
        uniform highp sampler2D uTex0;
        layout(std140) uniform RunePass { vec4 params; };
        out vec4 color;
        \(Self.transform)
        void main() { color = captureColor(texelFetch(uTex0, ivec2(gl_FragCoord.xy), 0), params); }
        """
        var error = [CChar](repeating: 0, count: 1024)
        guard let program = rune_gl_pass_program(pass, vertex, fragment, &error, 1024) else {
            throw ToolingError.invalidArgument(String(decoding: error.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
        }
        return program
    }
    #endif

    func encode(_ commands: GpuFrameCommands, from source: GpuFrameTexture, into output: GpuFrameTexture? = nil,
                encode: CaptureEncode, straight: Bool) throws {
        let target = output ?? commands.target
        guard source !== target, source.device === device, target.device === device, target.format == format,
              source.width == target.width, source.height == target.height, source.usage.contains(.textureBinding) else {
            throw OffscreenRenderError.capture("Incompatible GPU capture conversion targets")
        }
        var params = SIMD4<Float>(0, 0, 0, straight ? 1 : 0)
        switch encode {
        case .native: break
        case .hlg: params.x = 2
        case let .pq(white, peak):
            let normalized = CaptureEncode.sanitizePQ(white: white, peak: peak)
            params.x = 1
            params.y = normalized.white / SurfaceHDR.pqPeakNits
            params.z = normalized.peak / SurfaceHDR.pqPeakNits
        }
        #if canImport(Metal)
        let desc = MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture = target.metalTexture
        desc.colorAttachments[0].loadAction = over ? .load : .dontCare
        desc.colorAttachments[0].storeAction = .store
        guard let encoder = commands.commandBuffer.makeRenderCommandEncoder(descriptor: desc) else {
            throw OffscreenRenderError.capture("Cannot encode Metal capture conversion")
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source.metalTexture, index: 0)
        encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        let previous = rune_gl_pass_current_framebuffer(device.pass)
        defer { rune_gl_bind_draw_framebuffer(device.renderer.gl.handle, previous) }
        let srgb = format == .rgba8UnormSrgb || format == .bgra8UnormSrgb
        let blend = over ? (srgb ? RuneGLPassPremultipliedOverSRGB : RuneGLPassPremultipliedOver)
                         : (srgb ? RuneGLPassReplaceSRGB : RuneGLPassReplace)
        var texture = source.glTexture
        var error = [CChar](repeating: 0, count: 512)
        guard rune_gl_pass_draw(device.pass, program, target.glFramebuffer,
                                Int32(target.width), Int32(target.height), &texture, 1,
                                &params, MemoryLayout<SIMD4<Float>>.stride,
                                blend,
                                &error, 512) != 0 else {
            throw GpuFrameDevice.glError(error)
        }
        #endif
    }

    #if !canImport(Metal) && canImport(CRuneOffscreenGL)
    deinit {
        do {
            try device.renderer.context.makeCurrent()
            rune_gl_pass_delete_program(device.pass, program)
        } catch {
            rune_gl_pass_delete_program(nil, program)
        }
    }
    #endif
}
