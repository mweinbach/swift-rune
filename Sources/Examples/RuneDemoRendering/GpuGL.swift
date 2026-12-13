// examples/{lab,cursed-settings,site-scenes}/src/gfx/gpu.rs
#if canImport(CRuneGL) && !canImport(Metal)
import CRuneGL
import Rune
import RuneFX
import RuneLight

final class DemoGLResources {
    let deviceKey: DeviceKey
    private(set) var size: (width: Int, height: Int)
    let device: OpaquePointer
    let program: OpaquePointer
    var targets: [DemoPlane: RuneGLPassTarget] = [:]
    var maskTexture: UInt32?
    let fireSimulation: Bool
    var fx: FxGLRenderer?
    var light: LightGLRenderer?
    var glass: GlassGLRenderer?
    var effectsDrawn: UInt32 = 0

    init<State>(_ frame: CompositorFrame<State>, target: OpenGLCompositorTarget, fireSimulation: Bool) throws {
        self.fireSimulation = fireSimulation
        deviceKey = frame.deviceKey
        size = frame.pixelSize
        var error = [CChar](repeating: 0, count: 4096)
        let count = error.count
        guard let device = rune_gl_pass_open(target.resolve, &error, count) else {
            throw DemoDrawError.shader(String(decoding: error.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        self.device = device
        let vertex = """
        void main() {
            vec2 uv = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1));
            gl_Position = vec4(uv * 2.0 - 1.0, 0.0, 1.0);
        }
        """
        let fragment = """
        uniform sampler2D uTex0;
        uniform sampler2D uTex1;
        layout(std140) uniform RunePass { vec4 clip; vec4 params; };
        out vec4 color;
        uint pcg(uint v) {
            uint s = v * 747796405u + 2891336453u;
            uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
            return (w >> 22u) ^ w;
        }
        float rand01(uint v) { return float(pcg(v) >> 8u) / 16777216.0; }
        void main() {
            vec2 xy = vec2(gl_FragCoord.x, params.y - gl_FragCoord.y);
            if (any(lessThan(xy, clip.xy)) || any(greaterThanEqual(xy, clip.zw))) discard;
            ivec2 pos = ivec2(gl_FragCoord.xy);
            vec4 c = texelFetch(uTex0, pos, 0);
            float a = clamp(c.a, 0.0, 1.0);
            if (params.x < 1.5) {
                vec4 previous = texelFetch(uTex1, pos, 0);
                color = previous * (1.0 - a) + (params.x < 0.5 ? vec4(c.rgb, a) : vec4(0.0));
            } else if (params.x < 2.5) {
                color = vec4(c.rgb / max(c.a, 1e-6), 1.0);
            } else if (params.x < 3.5) {
                color = c;
            } else if (params.x < 4.5) {
                vec3 hi = pow((max(c.rgb, vec3(0)) + 0.055) / 1.055, vec3(2.4));
                vec4 lit = vec4(mix(hi, c.rgb / 12.92, lessThanEqual(c.rgb, vec3(0.04045))), 1.0);
                color = params.z >= 1.0 ? lit : mix(texelFetch(uTex1, pos, 0), lit, params.z);
            } else {
                uvec2 p = uvec2(xy);
                float n = rand01(p.x + pcg(p.y)) + rand01(p.x * 7919u + pcg(p.y + 104729u)) - 1.0;
                vec3 l = clamp(c.rgb, 0.0, 1.0);
                vec3 srgb = mix(1.055 * pow(l, vec3(1.0 / 2.4)) - 0.055, l * 12.92, lessThanEqual(l, vec3(0.0031308)));
                color = vec4(clamp(srgb + n / 255.0, 0.0, 1.0), 1.0);
            }
        }
        """
        guard let program = rune_gl_pass_program(device, vertex, fragment, &error, count) else {
            rune_gl_pass_close(device)
            throw DemoDrawError.shader(String(decoding: error.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        self.program = program
    }

    func target(_ plane: DemoPlane) throws -> RuneGLPassTarget {
        if let target = targets[plane] { return target }
        var t = RuneGLPassTarget()
        var error = [CChar](repeating: 0, count: 1024)
        let count = error.count
        guard rune_gl_pass_target(device, RuneGLPassRGBA16F, Int32(size.width), Int32(size.height),
                                  1, &t, &error, count) != 0 else { throw DemoDrawError.shader(String(decoding: error.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)) }
        targets[plane] = t
        return t
    }

    // Keep programs and the running FX simulation on the current context.
    // The lighting renderers manage their own viewport-dependent targets.
    func resize(to pixels: (width: Int, height: Int)) {
        if let maskTexture { fx?.removeMaskPyramid(maskTexture) }
        maskTexture = nil
        for var target in targets.values { rune_gl_pass_delete_target(device, &target) }
        targets.removeAll(keepingCapacity: true)
        size = pixels
    }

    private var lost = false

    func abandon() {
        lost = true
        fx?.abandon()
        light?.abandon()
        glass?.abandon()
    }

    deinit {
        if lost {
            rune_gl_pass_delete_program(nil, program)
            rune_gl_pass_abandon(device)
            return
        }
        fx?.close()
        light?.close()
        glass?.close()
        for var target in targets.values { rune_gl_pass_delete_target(device, &target) }
        rune_gl_pass_delete_program(device, program)
        rune_gl_pass_close(device)
    }
}

struct DemoGLPasses<State>: DemoPasses {
    let frame: CompositorFrame<State>
    let output: OpenGLCompositorTarget
    let resources: DemoGLResources

    func paint(_ commands: ScaledPaint, range: Range<Int>, to dst: DemoPlane, load: ScaledTargetLoad) throws {
        let t = try resources.target(dst)
        if range.isEmpty {
            if case .clear(let c) = load { rune_gl_pass_clear(resources.device, t, c.x, c.y, c.z, c.w) }
            return
        }
        let target = OpenGLCompositorTarget(framebuffer: t.framebuffer, pixelSize: frame.pixelSize, resolve: output.resolve)
        try frame.drawScaledRange(commands, into: target, format: .rgba16Float, load: load,
                                  range: UInt32(range.lowerBound)..<UInt32(range.upperBound))
    }

    func combine(_ op: DemoCombine, _ source: DemoPlane, _ destination: DemoPlane,
                 to target: DemoPlane, clip: SIMD4<Float>, opacity: Float) throws {
        let framebuffer = try target == .output ? output.framebuffer : resources.target(target).framebuffer
        let (w, h) = frame.pixelSize
        let textures = try [resources.target(source).texture, resources.target(destination).texture]
        let uniforms = [clip, SIMD4(Float(op.rawValue), Float(h), opacity, 0)]
        var error = [CChar](repeating: 0, count: 1024)
        let count = error.count
        let ok = uniforms.withUnsafeBytes { bytes in
            rune_gl_pass_draw(resources.device, resources.program, framebuffer, Int32(w), Int32(h),
                              textures, textures.count, bytes.baseAddress, bytes.count, RuneGLPassReplace, &error, count)
        }
        guard ok != 0 else { throw DemoDrawError.shader(String(decoding: error.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)) }
    }

    func glass(_ panes: [Glass], lights: [GlassLight], settings: GlassSettings,
               backdrop: DemoPlane, to dst: DemoPlane) throws {
        let renderer = try resources.glass ?? GlassGLRenderer(resolve: output.resolve)
        resources.glass = renderer
        let (w, h) = frame.pixelSize
        try renderer.render(glass: panes, lights: lights, settings: settings, width: w, height: h,
                            backdrop: resources.target(backdrop).texture, framebuffer: resources.target(dst).framebuffer)
    }

    func light(_ scene: LightScene, base: DemoPlane, text: DemoPlane, to dst: DemoPlane) throws {
        let light = try resources.light ?? LightGLRenderer(resolve: output.resolve)
        resources.light = light
        let (w, h) = frame.pixelSize
        guard try light.render(scene: scene, width: w, height: h,
                               baseTexture: resources.target(base).texture, textTexture: resources.target(text).texture,
                               framebuffer: dst == .output ? output.framebuffer : resources.target(dst).framebuffer,
                               outputFormat: dst == .output ? .rgba8Unorm : .rgba16Float)
        else { throw DemoDrawError.lighting }
    }

    func effects(_ layers: [FxLayer], scale: Float, clip: SIMD4<Float>, hasSource: Bool, mask: Bool,
                 blurBackdrop: Bool, before: (Int) throws -> Void) throws {
        let fx = try resources.fx ?? FxGLRenderer(resolve: output.resolve)
        if resources.fx == nil {
            fx.setFireSimSyncWarmup(Rune.isHeadless())
            fx.setFireSim(resources.fireSimulation)
            resources.fx = fx
        }
        let viewport = SIMD2(UInt32(frame.pixelSize.width), UInt32(frame.pixelSize.height))
        let slot = FxSlot(scale: scale, clip: clip)
        var sources: [UInt32] = []
        if mask {
            let texture = try resources.maskTexture ?? fx.makeMaskPyramid(size: viewport)
            resources.maskTexture = texture
            try fx.buildMaskMips(texture, from: resources.target(.run).framebuffer)
            sources = [texture]
        } else if hasSource { sources = [try resources.target(.run).texture] }
        let scene = try resources.target(.scene)
        let graph = fx.prepare(viewport: viewport, layers: layers, scale: scale,
                               slots: Array(repeating: slot, count: layers.count), hasBackdrop: true)
        resources.effectsDrawn += graph.stats.drawn
        for (i, layer) in layers.enumerated() {
            try before(i)
            var backdrop: UInt32?
            if layer.fx.needsBackdrop {
                try combine(.copy, .scene, .scene, to: .base, clip: NO_CLIP)
                backdrop = try resources.target(.base).texture
            }
            try fx.encode(graph: graph, viewport: viewport, framebuffer: scene.framebuffer,
                          backdrop: backdrop, sources: sources, layer: i, blurBackdrop: blurBackdrop)
        }
    }
}
#endif
