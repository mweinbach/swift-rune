// crates/rune/examples/gradient_triangle_parity/pipeline.rs
#if canImport(Metal)
import Metal
import Rune

final class BandedPipeline {
    private let device: GpuFrameDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    init(device: GpuFrameDevice, format: GpuTextureFormat) throws {
        self.device = device
        let gpu = device.metalDevice
        guard let queue = gpu.makeCommandQueue() else { throw ProbeFailure("No Metal command queue") }
        self.queue = queue
        let edges = try BandShader.section(RenderShaders.shaderMSL,
                                           from: "static inline float edge_fn(",
                                           to: "static inline float4 srgb_encode(")
        let shader = """
        #include <metal_stdlib>
        using namespace metal;
        \(RenderShaders.clipMSL)
        \(edges)
        \(BandShader.interpolation)
        struct Triangle {
            float4 rect, radii, fill, border, params, uv, clip;
            uint4 fade;
        };
        struct Sample {
            float4 pos [[position]];
            uint index [[flat]];
        };
        vertex Sample band_vs(uint vi [[vertex_id]], uint idx [[instance_id]],
                              const device Triangle *instances [[buffer(0)]],
                              constant float4 &globals [[buffer(1)]]) {
            Triangle t = instances[idx];
            float2 lo = t.rect.xy - float2(1.0);
            float2 hi = lo + (t.rect.zw + float2(2.0));
            lo = max(lo, t.clip.xy - float2(1.0));
            hi = min(hi, t.clip.zw + float2(1.0));
            if (any(t.clip.zw <= t.clip.xy) || any(hi <= lo)) hi = lo;
            float2 p = float2((vi & 1u) != 0u ? hi.x : lo.x, vi > 1u ? hi.y : lo.y);
            Sample out;
            out.pos = float4(p.x / globals.x * 2.0 - 1.0, 1.0 - p.y / globals.y * 2.0, 0.0, 1.0);
            out.index = idx;
            return out;
        }
        fragment float4 band_fs(Sample i [[stage_in]], const device Triangle *instances [[buffer(0)]],
                                constant float4 &globals [[buffer(1)]]) {
            Triangle t = instances[i.index];
            float2 screen = i.pos.xy;
            uint bits = uint(max(t.params.x, 0.0) + 0.5);
            float cov = triangle_fn(screen, t.radii.xy, t.radii.zw, t.uv.xy, bits & 7u);
            float4 fill = band_color(screen, t.params, t.uv, t.fill, t.border, bits);
            return (fill * cov) * clip_alpha_stops(screen, t.clip, t.fade, globals.zw);
        }
        """
        let library = try gpu.makeLibrary(source: shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "band_vs")
        descriptor.fragmentFunction = library.makeFunction(name: "band_fs")
        let color = descriptor.colorAttachments[0]!
        switch format {
        case .rgba8Unorm: color.pixelFormat = .rgba8Unorm
        case .rgba8UnormSrgb: color.pixelFormat = .rgba8Unorm_srgb
        case .rgba16Float: color.pixelFormat = .rgba16Float
        default: throw ProbeFailure("Unsupported Metal target \(format)")
        }
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try gpu.makeRenderPipelineState(descriptor: descriptor)
    }

    func render(_ instances: [RenderInstance], into target: GpuFrameTexture,
                clear: RGBA, stops: Point2) throws -> [UInt8] {
        precondition(device === target.device && MemoryLayout<RenderInstance>.stride == 128)
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = target.metalTexture
        color.loadAction = .clear
        color.storeAction = .store
        color.clearColor = MTLClearColor(red: Double(clear.x), green: Double(clear.y),
                                         blue: Double(clear.z), alpha: Double(clear.w))
        let buffer = instances.withUnsafeBytes { bytes -> MTLBuffer? in
            guard let base = bytes.baseAddress, !bytes.isEmpty else { return nil }
            return device.metalDevice.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
        }
        guard buffer != nil || instances.isEmpty, let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw ProbeFailure("Cannot encode the Metal triangle pass")
        }
        if let buffer {
            var globals = RGBA(Float(target.width), Float(target.height), stops.x, stops.y)
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setFragmentBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&globals, length: 16, index: 1)
            encoder.setFragmentBytes(&globals, length: 16, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances.count)
        }
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        return try target.readRaw()
    }
}
#endif
