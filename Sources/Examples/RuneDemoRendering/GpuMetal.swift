// examples/{lab,cursed-settings,site-scenes}/src/gfx/gpu.rs
#if canImport(Metal)
import Metal
import Rune
import RuneFX
import RuneLight

final class DemoMetalResources {
    let deviceKey: DeviceKey
    let size: (width: Int, height: Int)
    let format: MTLPixelFormat
    let fx: FxRenderer
    var maskTexture: MaskPyramid?
    var light: LightRenderer?
    var glass: GlassRenderer?
    var effectsDrawn: UInt32 = 0
    private var fallbackUI: MetalRenderer?
    let device: MTLDevice
    let combine: MTLRenderPipelineState
    let resolve: MTLRenderPipelineState
    private var targets: [DemoPlane: MTLTexture] = [:]

    init<State>(_ frame: CompositorFrame<State>, device: MTLDevice, fireSimulation: Bool,
                preserving previous: FxRenderer?) throws {
        self.device = device
        deviceKey = frame.deviceKey
        size = frame.pixelSize
        format = frame.pixelFormat
        // Shaders, simulations and warm pipelines belong to a device.
        // A size/format change only replaces the dependent targets.
        let renderer = try previous ?? FxRenderer(device: device, pixelFormat: .rgba16Float,
                                                  options: FxOptions(dither: false, srgbBlend: false))
        renderer.addFormat(frame.pixelFormat)
        if previous == nil {
            renderer.setFireSimSyncWarmup(Rune.isHeadless())
            renderer.setFireSim(fireSimulation)
        }
        fx = renderer
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        func pipeline(_ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "demo_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: "demo_fragment")
            descriptor.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        combine = try pipeline(.rgba16Float)
        resolve = try pipeline(frame.pixelFormat)
    }

    func ui<State>(_ frame: CompositorFrame<State>) throws -> MetalRenderer {
        if let ui = frame.renderer ?? fallbackUI { return ui }
        let renderer = try MetalRenderer(device: device)
        fallbackUI = renderer
        return renderer
    }

    func target(_ name: DemoPlane) throws -> MTLTexture {
        if let t = targets[name] { return t }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: size.width, height: size.height, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw DemoDrawError.missingTarget }
        texture.label = "lab.\(name)"
        targets[name] = texture
        return texture
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 demo_vertex(uint id [[vertex_id]]) {
        float2 p = float2(float(id & 1u), float(id >> 1u));
        return float4(p * 2.0f - 1.0f, 0.0f, 1.0f);
    }
    static inline uint pcg(uint v) {
        uint s = v * 747796405u + 2891336453u;
        uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
        return (w >> 22u) ^ w;
    }
    static inline float rand01(uint v) { return float(pcg(v) >> 8u) / 16777216.0f; }
    fragment float4 demo_fragment(float4 position [[position]], texture2d<float, access::read> src [[texture(0)]],
                                 texture2d<float, access::read> dst [[texture(1)]],
                                 constant float4& clip [[buffer(0)]], constant uint2& params [[buffer(1)]],
                                 constant float& opacity [[buffer(2)]]) {
        if (any(position.xy < clip.xy) || any(position.xy >= clip.zw)) discard_fragment();
        uint2 p = uint2(position.xy);
        float4 c = src.read(p);
        float a = saturate(c.a);
        if (params.x <= 1u) {
            return dst.read(p) * (1.0f - a) + (params.x == 0u ? float4(c.rgb, a) : float4(0.0f));
        }
        if (params.x == 2u) return float4(c.rgb / max(c.a, 1e-6f), 1.0f);
        if (params.x == 3u) return c;
        if (params.x == 4u) {
            float3 hi = pow((max(c.rgb, 0.0f) + 0.055f) / 1.055f, float3(2.4f));
            float4 lit = float4(select(hi, c.rgb / 12.92f, c.rgb <= 0.04045f), 1.0f);
            return opacity >= 1.0f ? lit : mix(dst.read(p), lit, opacity);
        }
        float n = rand01(p.x + pcg(p.y)) + rand01(p.x * 7919u + pcg(p.y + 104729u)) - 1.0f;
        float3 l = saturate(c.rgb);
        float3 s = select(1.055f * pow(l, float3(1.0f / 2.4f)) - 0.055f, l * 12.92f, l <= 0.0031308f);
        s = saturate(s + n / 255.0f);
        if (params.y != 0u) s = select(pow((s + 0.055f) / 1.055f, float3(2.4f)), s / 12.92f, s <= 0.04045f);
        return float4(s, 1.0f);
    }
    """
}

struct DemoMetalPasses<State>: DemoPasses {
    let frame: CompositorFrame<State>
    let output: MTLTexture
    let buffer: MTLCommandBuffer
    let resources: DemoMetalResources

    func pass(_ target: MTLTexture, load: ScaledTargetLoad) throws -> MTLRenderCommandEncoder {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].storeAction = .store
        switch load {
        case .clear(let c):
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(Double(c.x), Double(c.y), Double(c.z), Double(c.w))
        case .load:
            pass.colorAttachments[0].loadAction = .load
        }
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw DemoDrawError.missingTarget }
        return encoder
    }

    func paint(_ commands: ScaledPaint, range: Range<Int>, to dst: DemoPlane, load: ScaledTargetLoad) throws {
        let target = try resources.target(dst)
        if range.isEmpty {
            try pass(target, load: load).endEncoding()
            return
        }
        try resources.ui(frame).drawScaledTargetRangeWith(commands, into: target, commandBuffer: buffer,
            load: load, range: UInt32(range.lowerBound)..<UInt32(range.upperBound))
    }

    func combine(_ op: DemoCombine, _ source: DemoPlane, _ destination: DemoPlane,
                 to target: DemoPlane, clip: SIMD4<Float>, opacity: Float) throws {
        let dst = try target == .output ? output : resources.target(target)
        let a = try resources.target(source)
        let b = try resources.target(destination)
        let encoder = try pass(dst, load: op == .copy || op == .lit ? .load : .clear(.zero))
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(target == .output ? resources.resolve : resources.combine)
        encoder.setFragmentTexture(a, index: 0)
        encoder.setFragmentTexture(b, index: 1)
        var bounds = clip
        var params = SIMD2<UInt32>(UInt32(op.rawValue), dst.pixelFormat == .bgra8Unorm_srgb ||
            dst.pixelFormat == .rgba8Unorm_srgb || dst.pixelFormat == .rgba16Float ? 1 : 0)
        encoder.setFragmentBytes(&bounds, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
        var alpha = opacity
        encoder.setFragmentBytes(&alpha, length: MemoryLayout<Float>.stride, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    func glass(_ panes: [Glass], lights: [GlassLight], settings: GlassSettings,
               backdrop: DemoPlane, to dst: DemoPlane) throws {
        let renderer = try resources.glass ?? GlassRenderer(device: resources.device, pixelFormat: .rgba16Float)
        resources.glass = renderer
        try renderer.render(commandBuffer: buffer, glass: panes, lights: lights, settings: settings,
                            backdrop: resources.target(backdrop), target: resources.target(dst))
    }

    func light(_ scene: LightScene, base: DemoPlane, text: DemoPlane, to dst: DemoPlane) throws {
        guard let light = resources.light,
              try light.render(scene: scene, commandBuffer: buffer,
                               baseTexture: resources.target(base), textTexture: resources.target(text),
                               targetTexture: dst == .output ? output : resources.target(dst)) else { throw DemoDrawError.lighting }
    }

    func effects(_ layers: [FxLayer], scale: Float, clip: SIMD4<Float>, hasSource: Bool, mask: Bool,
                 blurBackdrop: Bool, before: (Int) throws -> Void) throws {
        let fx = resources.fx
        let viewport = SIMD2(UInt32(output.width), UInt32(output.height))
        let slots = Array(repeating: FxSlot(scale: scale, clip: clip), count: layers.count)
        var sources: [MTLTexture?] = []
        if mask {
            let pyramid = try resources.maskTexture ?? MaskPyramid(device: resources.device, width: viewport.x, height: viewport.y)
            resources.maskTexture = pyramid
            let source = try resources.target(.run)
            guard let blit = buffer.makeBlitCommandEncoder() else { throw DemoDrawError.missingTarget }
            blit.copy(from: source, to: pyramid.levels[0])
            blit.endEncoding()
            try fx.buildMips(commandBuffer: buffer, pyramid: pyramid)
            sources = [pyramid.view]
        } else if hasSource { sources = [try resources.target(.run)] }
        let backdrop = try layers.contains { $0.fx.needsBackdrop } ? resources.target(.base) : nil
        let scene = try resources.target(.scene)
        let input = FxFrame(viewport: viewport, scale: scale, layers: layers, backdrop: backdrop, sources: sources)
        let graph = fx.prepareWithEncoder(commandBuffer: buffer, frame: input, slots: slots)
        resources.effectsDrawn += graph.stats.drawn
        _ = try fx.simulate(commandBuffer: buffer)
        for (i, layer) in layers.enumerated() {
            try before(i)
            if let backdrop, layer.fx.needsBackdrop {
                guard let blit = buffer.makeBlitCommandEncoder() else { throw DemoDrawError.missingTarget }
                blit.copy(from: scene, to: backdrop)
                blit.endEncoding()
                if blurBackdrop {
                    _ = try fx.blurBackdrop(commandBuffer: buffer, backdrop: backdrop, layer: i)
                }
            }
            let encoder = try pass(scene, load: .load)
            defer { encoder.endEncoding() }
            try fx.drawLayer(encoder: encoder, layer: i)
        }
    }
}
#endif
