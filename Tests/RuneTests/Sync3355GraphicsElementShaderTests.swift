import Foundation
import Testing
@testable import Rune
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Ports `render/element_shader_tests.rs` (upstream 06df7e80e, `El::shader`) plus Swift-specific
/// coverage of the WGSL → MSL translator and the Metal pass.
@MainActor
@Suite("Sync3355 Graphics element shaders (06df7e80e)")
struct Sync3355GraphicsElementShaderTests {
    static let invertWGSL = """
    @fragment
    fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> {
        let c = rune_sample_srgb(in.uv);
        return rune_from_srgb(vec4<f32>(1.0 - c.rgb, c.a));
    }
    """

    static let liveTintWGSL = """
    @fragment
    fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> {
        let c = rune_sample_srgb(in.uv);
        let amount = clamp(rune_param(0u), 0.0, 1.0);
        let tint = vec3<f32>(rune_param(1u), rune_param(2u), rune_param(3u));
        let out_rgb = mix(c.rgb, tint, amount);
        return rune_from_srgb(vec4<f32>(out_rgb, c.a));
    }
    """

    static let clockRedWGSL = """
    @fragment
    fn fs_main(_in: RuneShaderIn) -> @location(0) vec4<f32> {
        let r = clamp(u_rune.time, 0.0, 1.0);
        return rune_from_srgb(vec4<f32>(r, 0.0, 0.0, 1.0));
    }
    """

    static func srgbDecode(_ u: Float) -> Float {
        u <= 0.04045 ? u / 12.92 : powf((u + 0.055) / 1.055, 2.4)
    }

    static func srgbColor(_ r: Float, _ g: Float, _ b: Float) -> Color {
        Color(r: srgbDecode(r), g: srgbDecode(g), b: srgbDecode(b), a: 1)
    }

    static func near(_ a: [UInt8], _ b: [UInt8], _ tol: Int) -> Bool {
        zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= tol }
    }

    // MARK: - API

    @Test("shader_spec_content_hash_and_equality")
    func shaderSpecContentHashAndEquality() {
        let a = ShaderSpec(Self.invertWGSL)
        let b = ShaderSpec(String(Self.invertWGSL))
        let c = ShaderSpec.withEntryPoint(Self.invertWGSL, "custom_fs")
        let d = ShaderSpec(Self.liveTintWGSL)
        let m = ShaderSpec.msl(Self.invertWGSL)
        #expect(a == b)
        #expect(a.contentHash == b.contentHash)
        #expect(a != c)
        #expect(a.contentHash != c.contentHash)
        #expect(a != d)
        #expect(a.contentHash != d.contentHash)
        #expect(a != m && a.contentHash != m.contentHash, "language is part of the content key")
        #expect(a.entryPoint == "fs_main")
        #expect(c.entryPoint == "custom_fs")
        let literal: ShaderSpec = "@fragment fn fs_main() -> @location(0) vec4<f32> { return vec4<f32>(1.0); }"
        #expect(literal.language == .wgsl)
    }

    @Test("shader_uniforms_packing_bytes_and_capacity")
    func shaderUniformsPackingBytesAndCapacity() {
        var raw: [UInt8] = []
        for f: Float in [0.25, 0.75] { withUnsafeBytes(of: f.bitPattern.littleEndian) { raw += $0 } }
        let u = ShaderUniforms()
            .f32(1.5)
            .vec2(Vec2(2, 3))
            .vec4(SIMD4(4, 5, 6, 7))
            .color(Color(r: 0.1, g: 0.2, b: 0.3, a: 0.9))
            .bytes(raw)
        #expect(u.count == 13)
        #expect(!u.isEmpty)
        #expect(!u.hasLive)
        let (params, count) = u.resolve()
        #expect(count == 13)
        #expect(params[0] == SIMD4(1.5, 2, 3, 4))
        #expect(params[1] == SIMD4(5, 6, 7, 0.1))
        #expect(params[2] == SIMD4(0.2, 0.3, 0.9, 0.25))
        #expect(params[3][0] == 0.75)

        var full = ShaderUniforms()
        for i in 0..<80 { full = full.f32(Float(i)) }
        #expect(full.count == maxShaderUniformFloats)
        let (fp, fc) = full.resolve()
        #expect(fc == UInt32(maxShaderUniformFloats))
        #expect(fp[15][3] == 63)
        #expect(maxShaderUniformBytes == 256)

        // A ragged byte tail zero-pads into one more float.
        let tail = ShaderUniforms().bytes([0x00, 0x00, 0x80])
        #expect(tail.count == 1 && tail.resolve().params[0].x == Float(bitPattern: 0x0080_0000))
    }

    @Test("uniform block ABI matches RuneShaderUniforms (496 bytes, std140 offsets)")
    func uniformBlockLayout() {
        let draw = ElementShaderDraw(
            layerInstance: 3, spec: ShaderSpec(Self.invertWGSL), logicalSize: SIMD2(20, 10),
            elementRect: SIMD4(10, 20, 40, 20), scale: 2, time: 1.5,
            params: [SIMD4(1, 2, 3, 4)], paramCount: 4
        )
        let words = draw.uniformBlock(layerRect: SIMD4(8, 18, 44, 24), srgbBlend: true)
        #expect(words.count * 4 == ElementShaderDraw.uniformBlockSize)
        #expect(ElementShaderDraw.uniformBlockSize == 496)
        func f(_ i: Int) -> Float { Float(bitPattern: words[i]) }
        #expect(f(0) == 20 && f(1) == 10)              // size @0
        #expect(f(2) == 40 && f(3) == 20)              // pixel_size @8
        #expect(f(4) == -2 && f(5) == -2)              // layer_offset @16
        #expect(f(6) == 44 && f(7) == 24)              // layer_size @24
        #expect(f(8) == 2 && f(9) == 1.5)              // scale @32, time @36
        #expect(words[10] == 4 && words[11] == 1)      // param_count @40, srgb_blend @44
        #expect(f(12) == 1 && f(15) == 4)              // params @48
        #expect(draw.params.count == 16)
    }

    // MARK: - Runtime

    final class LiveState: @unchecked Sendable {
        let mix = Live<Float>(0.25)
        let tint = Live<SIMD4<Float>>(SIMD4(1, 0, 0, 1))
    }

    @Test("live_uniforms_update_without_view_rebuild")
    func liveUniformsUpdateWithoutViewRebuild() {
        let state = LiveState()
        let rt = Runtime<LiveState>(
            state: state,
            viewport: Vec2(64, 64),
            pixelScale: 1.0,
            view: { s, _ in
                el().size(40, 30).bg(.white).shader(ElementShader(Self.liveTintWGSL).liveF32(s.mix).liveVec4(s.tint))
            }
        )
        let f0 = rt.renderFrame(at: 0)
        #expect(!rt.isAnimating, "static shader with Live values rests when unchanged")
        let commits = rt.viewCommitCount
        #expect(rt.elementShaders.count == 1)
        #expect(f0.elementShaders.count == 1)
        let d0 = rt.elementShaders[0]
        #expect(d0.paramCount == 5)
        #expect(d0.params[0] == SIMD4(0.25, 1, 0, 0))
        #expect(d0.params[1][0] == 1)
        if let marker = f0.instances.indices.first(where: { f0.instances[$0].params.y == KIND_LAYER && f0.instances[$0].params.w == layerShaderParam }) {
            #expect(Int(d0.layerInstance) == marker)
            #expect(unpackFloat4ToU64(f0.instances[marker].uv) == d0.stateHash & 0xFFFF_FFFF_FFFF_FFFF)
        } else {
            Issue.record("shaded element must emit a LAYER_SHADER_PARAM layer marker")
        }

        // Out-of-band Live::set wakes the live lane; the next paint reads it with no view rebuild.
        #expect(state.mix.set(0.8))
        #expect(state.tint.set(SIMD4(0.2, 0.6, 0.9, 1)))
        #expect(rt.livePending, "Live::set wakes the runtime live lane")
        _ = rt.renderFrame(at: 1.0 / 60.0)
        #expect(rt.viewCommitCount == commits, "Live shader uniform update must not rebuild view")
        let d1 = rt.elementShaders[0]
        #expect(d1.params[0] == SIMD4(0.8, 0.2, 0.6, 0.9))
        #expect(d1.params[1][0] == 1)
        #expect(d0.stateHash != d1.stateHash)
    }

    @Test("clock_is_opt_in_and_sleeps_when_static_or_hidden")
    func clockIsOptInAndSleepsWhenStaticOrHidden() {
        let rtStatic = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 1.0) { _, _ in
            el().size(32, 32).bg(.white).shader(ElementShader(Self.invertWGSL))
        }
        _ = rtStatic.renderFrame(at: 0.1)
        #expect(!rtStatic.isAnimating, "static shader must let the window go idle")
        #expect(rtStatic.elementShaders.first?.time == 0)
        #expect(rtStatic.animSources & AnimSource.shaderClock == 0)

        let rtClock = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 1.0) { _, _ in
            el().size(32, 32).bg(.white).shader(ElementShader(Self.clockRedWGSL).withClock())
        }
        _ = rtClock.renderFrame(at: 0.25)
        #expect(rtClock.isAnimating, "opt-in clock shader keeps animating while visible")
        #expect(rtClock.animSources & AnimSource.shaderClock != 0)
        #expect(AnimSource.names(AnimSource.shaderClock) == ["shader-clock"])
        let t0 = rtClock.elementShaders.first?.time ?? -1
        #expect(abs(t0 - 0.25) < 1e-4, "expected time ~0.25, got \(t0)")
        _ = rtClock.renderFrame(at: 0.75)
        #expect(rtClock.isAnimating)
        let t1 = rtClock.elementShaders.first?.time ?? -1
        #expect(abs(t1 - 0.75) < 1e-4, "expected time ~0.75, got \(t1)")

        let rtHidden = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 1.0) { _, _ in
            el().size(32, 32).bg(.white).opacity(0).shader(ElementShader(Self.clockRedWGSL).withClock())
        }
        _ = rtHidden.renderFrame(at: 0.25)
        #expect(!rtHidden.isAnimating, "zero-opacity clocked shader must sleep")
        #expect(rtHidden.elementShaders.isEmpty)
    }

    @Test("clocked shaders stop under ancestor opacity or past clip, including mounted children")
    func shaderClockRespectsTransformedAndInheritedVisibility() {
        func ticks(x: Float, opacity: Float = 1, angle: Float = 0, blur: Float = 0) -> Bool {
            let runtime = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 2) { _, _ in
                el().size(32, 32).clip().opacity(opacity).child(
                    el().size(24, 24).offset(x, 0).rotate(angle).blur(blur)
                        .shader(ElementShader(Self.clockRedWGSL).withClock())
                        .child(el().size(24, 24).bg(.white)))
            }
            _ = runtime.renderFrame(at: 0.25)
            return runtime.animSources & AnimSource.shaderClock != 0
        }
        #expect(ticks(x: 8))
        #expect(ticks(x: 8, angle: 0.25))
        #expect(!ticks(x: 80, angle: 0.25))
        #expect(!ticks(x: 40))
        #expect(ticks(x: 34, blur: 3))
        #expect(!ticks(x: 4, opacity: 0))
    }

    @Test("shader layers always isolate and are never mistaken for El.cache layers")
    func shaderLayersPlanAsIsolated() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 1.0) { _, _ in
            el().size(64, 64).p(8).child(el().size(32, 32).bg(.white).cache().shader(ElementShader(Self.invertWGSL)))
        }
        let frame = rt.renderFrame(at: 0)
        let markers = frame.instances.filter { $0.params.y == KIND_LAYER }
        #expect(markers.contains { $0.params.w == layerShaderParam }, "El.cache is ignored on a shaded element")
        #expect(!markers.contains { $0.params.w == 1.0 })
        var planner = LayerPlanner()
        let scope = LayerPlanScope(begin: 0, end: 2, edges: SIMD4(8, 8, 40, 40), vis: SIMD4(8, 8, 40, 40), shader: true)
        planner.decide(plan: [scope], pools: LayerPoolSnapshot<LayerHeld>(slots: [nil], retained: [], spare: []),
                       budget: 1 << 26, isolate: true, maxDim: 4096, maxTarget: 8192)
        #expect(planner.dispositions.first != .inline, "a shader scope must not draw inline")
        let plain = LayerPlanScope(begin: 0, end: 2, edges: SIMD4(8, 8, 40, 40), vis: SIMD4(8, 8, 40, 40))
        planner.decide(plan: [plain], pools: LayerPoolSnapshot<LayerHeld>(slots: [nil], retained: [], spare: []),
                       budget: 1 << 26, isolate: true, maxDim: 4096, maxTarget: 8192)
        #expect(planner.dispositions.first == .inline)
    }

    @Test("damage_plan_tracks_shader_uniform_changes_within_bounds")
    func damagePlanTracksShaderUniformChanges() {
        final class S: @unchecked Sendable { let amount = Live<Float>(0) }
        let state = S()
        let rt = Runtime<S>(state: state, viewport: Vec2(200, 200), pixelScale: 1.0) { s, _ in
            el().size(200, 200).p(10).child(el().size(20, 20).bg(.white).shader(ElementShader(Self.liveTintWGSL).liveF32(s.amount)))
        }
        rt.clearColor = Color(r: 0, g: 0, b: 0, a: 1)
        var damage = FrameDamage()
        let size: (UInt32, UInt32) = (200, 200)
        let f0 = rt.renderFrame(at: 0)
        _ = damage.plan(instances: f0.instances, size: size, clear: f0.clearColor, swap: 1)
        // Unchanged frame -> minimal 1x1 keepalive rect.
        let f1 = rt.renderFrame(at: 0)
        #expect(damage.plan(instances: f1.instances, size: size, clear: f1.clearColor, swap: 1)
            == .part(draw: [SIMD4(0, 0, 1, 1)], present: [SIMD4(0, 0, 1, 1)]))
        // Mutating the Live uniform damages only the shaded element (its marker carries the state hash).
        state.amount.set(0.5)
        let f2 = rt.renderFrame(at: 1.0 / 60.0)
        guard case .part(let draw, _) = damage.plan(instances: f2.instances, size: size, clear: f2.clearColor, swap: 1) else {
            Issue.record("expected partial damage for a Live shader uniform update")
            return
        }
        #expect(!draw.isEmpty)
        for r in draw {
            #expect(r.x >= 7 && r.y >= 7 && r.x + r.z <= 33 && r.y + r.w <= 33, "damage \(r) stays on the shaded element")
        }
        let x0 = draw.map(\.x).min() ?? 99, y0 = draw.map(\.y).min() ?? 99
        let x1 = draw.map { $0.x + $0.z }.max() ?? 0, y1 = draw.map { $0.y + $0.w }.max() ?? 0
        #expect(x0 <= 10 && y0 <= 10 && x1 >= 30 && y1 >= 30, "damage covers the 20x20 element at (10, 10): \(draw)")
    }

    @Test("CPU painter requests GPU handover and paints the unshaded element in degraded mode")
    func cpuPainterFallsBackToUnshadedElement() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 1.0) { _, _ in
            el().size(64, 64).p(8).child(el().size(32, 32).bg(Self.srgbColor(1, 0, 0)).shader(ElementShader(Self.invertWGSL)))
        }
        rt.clearColor = Color(r: 0, g: 0, b: 0, a: 1)
        let frame = rt.renderFrame(at: 0)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        let painter = CpuPainter(threads: 1)
        let scene = CpuBootScene(frame: frame)
        #expect(NeedsGpu.elementShader.isDegradable)
        #expect(scene.needsGpu() == .elementShader)
        #expect(throws: NeedsGpu.elementShader) { _ = try painter.paint(scene, into: &target) }
        _ = try painter.paint(scene.degraded(true), into: &target)
        let rgba = target.toRGBA8Tight()
        func px(_ x: Int, _ y: Int) -> [UInt8] { let at = (y * 64 + x) * 4; return Array(rgba[at..<(at + 4)]) }
        #expect(px(20, 20) == [255, 0, 0, 255], "CpuPainter must render shaded element unshaded")
        #expect(px(2, 2) == [0, 0, 0, 255], "background outside element must stay clear black")
        #expect(throws: NeedsGpu.elementShader) { _ = try painter.paint(scene, into: &target) }

        func requirement(visible: Bool) -> NeedsGpu? {
            let rotated = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 1) { _, _ in
                el().size(64, 64).p(16).child(
                    el().size(32, 32).bg(Self.srgbColor(1, 0, 0)).rotate(.pi / 2)
                        .opacity(visible ? 1 : 0).shader(ElementShader(Self.invertWGSL))
                )
            }
            return CpuBootScene(frame: rotated.renderFrame(at: 0)).needsGpu()
        }
        #expect(requirement(visible: true) == .elementShader)
        #expect(requirement(visible: false) == nil)
    }

    // MARK: - WGSL → MSL

    @Test("WGSL translator handles the upstream shaders and common constructs")
    func translatorHandlesUpstreamShaders() throws {
        for src in [Self.invertWGSL, Self.liveTintWGSL, Self.clockRedWGSL] {
            let msl = try ElementShaderMSL.source(for: ShaderSpec(src))
            #expect(msl.contains("fragment float4 rune_element_fs("))
            #expect(msl.contains("float4 fs_main(thread const RuneEnv& rune_env"))
        }
        let rich = """
        struct Wave { amp: f32, freq: vec2f, };
        const TAU: f32 = 6.2831853;
        alias V2 = vec2<f32>;
        fn wobble(p: V2, w: Wave) -> f32 { return sin(dot(p, w.freq) * TAU) * w.amp; }
        @fragment fn main_fs(@builtin(position) pos: vec4<f32>, @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
            var acc = vec4<f32>();
            var w = Wave(0.01, vec2f(3.0, 5.0));
            for (var i: i32 = 0; i < 4; i++) {
                if i == 2 { continue; }
                acc += rune_sample(uv + vec2<f32>(wobble(uv, w), 0.0)) * 0.25;
            }
            let dims = vec2<f32>(textureDimensions(t_src));
            let texel = textureSampleLevel(t_src, s_src, rune_src_uv(uv), 0.0);
            let bits = bitcast<u32>(texel.a);
            loop { if (bits == 0u) { break; } break; }
            return select(acc, texel, dims.x < 1.0 || pos.x < 0.0);
        }
        """
        let glsl = try ElementShaderGLSL.source(for: .withEntryPoint(rich, "main_fs"))
        #expect(glsl.contains("wg_main_fs(rune_in.pos, rune_in.uv)"))
        #expect(glsl.contains("textureLod(t_src, rune_gl_uv("))
        #expect(glsl.contains("floatBitsToUint(wg_texel.a)"))
        #expect(!glsl.contains("auto "))
        let out = try WGSLToMSL.translate(rich, entryPoint: "main_fs")
        #expect(out.entryArguments == ["in.pos", "in.uv"])
        #expect(out.source.contains("struct Wave {"))
        #expect(out.source.contains("constant float TAU = 6.2831853;"))
        #expect(out.source.contains("typedef float2 V2;"))
        #expect(out.source.contains("rune_env.t_src.sample(rune_env.s_src, rune_src_uv(rune_env, uv), level(0.0))"))
        #expect(out.source.contains("as_type<uint>"))
        #expect(out.source.contains("Wave{0.01, float2(3.0, 5.0)}"))
        // Prototypes come first so WGSL's any-order functions compile.
        let proto = try #require(out.source.range(of: "float wobble(thread const RuneEnv& rune_env, V2 p, Wave w);"))
        let body = try #require(out.source.range(of: "float wobble(thread const RuneEnv& rune_env, V2 p, Wave w) {"))
        #expect(proto.lowerBound < body.lowerBound)
    }

    @Test("WGSL translator rejects unsupported constructs and missing entry points")
    func translatorRejectsUnsupported() {
        let bad = [
            "this is not valid wgsl !!!",
            "@fragment fn wrong_entry_name(in: RuneShaderIn) -> @location(0) vec4<f32> { return rune_sample(in.uv); }",
            "fn f(p: ptr<function, f32>) {} @fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> { return vec4<f32>(0.0); }",
            "@fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> { switch 1 { default: {} } return vec4<f32>(0.0); }",
            "var<private> g: f32; @fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> { return vec4<f32>(g); }",
        ]
        for src in bad {
            #expect(throws: ElementShaderSourceError.self) { try ElementShaderMSL.source(for: ShaderSpec(src)) }
            #expect(throws: ElementShaderSourceError.self) { try ElementShaderGLSL.source(for: ShaderSpec(src)) }
        }
    }

    #if canImport(Metal)
    @Test("one frame keeps its unshaded siblings coherent after an asynchronous completion")
    func metalFramePinsTheFirstCheckingResult() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(), let command = queue.makeCommandBuffer() else { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                                  width: 8, height: 8, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let pool = LayersPool()
        pool.elementShaderWake = Waker {}
        let shader = ShaderSpec(Self.invertWGSL + "\n// one-frame shader pin")
        var frame = RenderFrame(width: 8, height: 8)
        frame.elementShaders = [0, 2].map {
            ElementShaderDraw(layerInstance: $0, spec: shader, logicalSize: SIMD2(8, 8),
                              elementRect: SIMD4(0, 0, 8, 8), scale: 1, time: 0, params: [], paramCount: 0)
        }
        func check(_ shaders: inout MetalFrameElementShaders, _ index: UInt32) -> (MTLTexture?, Bool) {
            shaders.encode(frame: frame, beginIndex: index, source: texture, layerOrigin: .zero,
                           contentSize: SIMD2(8, 8), device: device, commandBuffer: command, pool: pool)
        }
        var shaders = MetalFrameElementShaders(frame)
        let first = check(&shaders, 0)
        #expect(first.0 == nil && first.1)
        let cache = try #require(pool.elementShaderCache)
        cache.compiler.waitElementShaders()
        #expect(!cache.compiler.checking)
        let second = check(&shaders, 2)
        #expect(second.0 == nil && second.1)
        var next = MetalFrameElementShaders(frame)
        let ready = check(&next, 2)
        #expect(ready.0 != nil && !ready.1)
        command.commit()
        command.waitUntilCompleted()
        #expect(command.status == .completed)
    }

    @Test("translated and native MSL element shaders compile with Metal; bad shaders cache as broken")
    func metalCompilesAndCachesPipelines() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let cache = MetalElementShaderCache(device: device) else { return }
        let a = ShaderSpec(Self.invertWGSL)
        let b = ShaderSpec(String(Self.invertWGSL))
        #expect(cache.pipeline(for: a, device: device, format: .rgba16Float) != nil)
        #expect(cache.pipeline(for: b, device: device, format: .rgba16Float) != nil)
        #expect(cache.count == 1, "identical source shares one pipeline entry")
        for src in [Self.liveTintWGSL, Self.clockRedWGSL] {
            #expect(cache.pipeline(for: ShaderSpec(src), device: device, format: .rgba16Float) != nil, "\(src)")
        }
        let native = ShaderSpec.msl("""
        float4 fs_main(thread const RuneEnv& rune_env, RuneShaderIn in) {
            float4 c = rune_sample_srgb(rune_env, in.uv);
            return rune_from_srgb(rune_env, float4(1.0 - c.rgb, c.a)) * (rune_env.u->time + 1.0);
        }
        """)
        #expect(cache.pipeline(for: native, device: device, format: .rgba16Float) != nil)
        let missing = ShaderSpec("@fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> { return missing_ident; }")
        #expect(cache.pipeline(for: missing, device: device, format: .rgba16Float) == nil)
        #expect(cache.isBroken(missing.contentHash))

        let bounded = MetalElementShaderCache(device: device)!
        for i in 0..<(maxShaderPipelines + 8) {
            let src = "@fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> { let k = \(i).0 * 0.001; return rune_sample(in.uv) * (1.0 - k); }"
            #expect(bounded.pipeline(for: ShaderSpec(src), device: device, format: .rgba16Float) != nil)
        }
        #expect(bounded.count == maxShaderPipelines, "pipeline cache stays bounded")
    }

    #endif

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    private func renderGPU<S>(_ rt: Runtime<S>, at t: Double, _ renderer: OffscreenGPURenderer) throws -> (frame: RenderFrame, px: (Int, Int) -> [UInt8]) {
        let frame = rt.renderFrame(at: t)
        let img = try renderer.renderOffscreen(frame)
        return (frame, { x, y in let p = img.pixel(x: x, y: y); return [p.x, p.y, p.z, p.w] })
    }

    @Test("gpu_custom_wgsl_invert_shader_transforms_exact_pixels")
    func gpuInvertShader() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let rt = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 1.0) { _, _ in
            el().size(64, 64).p(8).child(el().size(32, 32).bg(Self.srgbColor(0.2, 0.4, 0.8)).shader(ElementShader(Self.invertWGSL)))
        }
        rt.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        rt.setSrgbBlend(true)
        let (_, px) = try renderGPU(rt, at: 0, renderer)
        // sRGB(0.2, 0.4, 0.8) inverted -> sRGB(0.8, 0.6, 0.2) -> (204, 153, 51, 255).
        #expect(Self.near(px(24, 24), [204, 153, 51, 255], 3), "inverted interior (srgb_blend): \(px(24, 24))")
        #expect(px(2, 2) == [0, 0, 0, 0], "transparent outside")

        rt.setSrgbBlend(false)
        let (_, linear) = try renderGPU(rt, at: 0, renderer)
        #expect(Self.near(linear(24, 24), [204, 153, 51, 255], 3), "inverted interior (linear): \(linear(24, 24))")
    }

    @Test("gpu_live_uniform_tint_shader_updates_pixels_without_view_rebuild")
    func gpuLiveTint() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        final class S: @unchecked Sendable {
            let amount = Live<Float>(0)
            let tint = Live<SIMD4<Float>>(SIMD4(0, 1, 0, 1))
        }
        let state = S()
        let rt = Runtime<S>(state: state, viewport: Vec2(64, 64), pixelScale: 1.0) { s, _ in
            el().size(64, 64).p(8).child(
                el().size(32, 32).bg(.white).shader(ElementShader(Self.liveTintWGSL).liveF32(s.amount).liveVec4(s.tint))
            )
        }
        rt.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        rt.setSrgbBlend(true)
        let (_, px1) = try renderGPU(rt, at: 0, renderer)
        let commits = rt.viewCommitCount
        #expect(Self.near(px1(24, 24), [255, 255, 255, 255], 2), "frame 1 white: \(px1(24, 24))")
        state.amount.set(1)
        let (_, px2) = try renderGPU(rt, at: 1.0 / 60.0, renderer)
        #expect(rt.viewCommitCount == commits, "Live uniform update must skip view rebuild")
        #expect(Self.near(px2(24, 24), [0, 255, 0, 255], 2), "frame 2 green: \(px2(24, 24))")
    }

    @Test("gpu_clocked_shader_advances_output_with_time")
    func gpuClockedShader() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let rt = Runtime<Int>(state: 0, viewport: Vec2(32, 32), pixelScale: 1.0) { _, _ in
            el().size(32, 32).shader(ElementShader(Self.clockRedWGSL).withClock())
        }
        rt.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        rt.setSrgbBlend(true)
        let (_, px1) = try renderGPU(rt, at: 0.25, renderer)
        #expect(rt.isAnimating)
        #expect(Self.near(px1(16, 16), [64, 0, 0, 255], 3), "t = 0.25: \(px1(16, 16))")
        let (_, px2) = try renderGPU(rt, at: 0.75, renderer)
        #expect(Self.near(px2(16, 16), [191, 0, 0, 255], 3), "t = 0.75: \(px2(16, 16))")
    }

    @Test("gpu_shader_respects_clip_and_opacity")
    func gpuShaderRespectsClipAndOpacity() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let rt = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 1.0) { _, _ in
            el().size(64, 64).child(
                el().size(24, 24).clip().child(
                    el().size(48, 48).bg(Self.srgbColor(1, 0, 0)).opacity(0.5).shader(ElementShader(Self.invertWGSL))
                )
            )
        }
        rt.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        rt.setSrgbBlend(true)
        let (_, px) = try renderGPU(rt, at: 0, renderer)
        // Red inverted -> cyan, composited at opacity 0.5 -> premultiplied (0, 128, 128, 128); the
        // offscreen readback is straight alpha, so that reads back as (0, 255, 255, 128).
        #expect(Self.near(px(12, 12), [0, 255, 255, 128], 4), "clipped shaded interior at 0.5 opacity: \(px(12, 12))")
        #expect(px(36, 36) == [0, 0, 0, 0], "outside parent clip")
    }

    @Test("gpu_invalid_wgsl_falls_back_gracefully_to_unshaded")
    func gpuInvalidWGSLFallsBack() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let badSources = [
            "this is not valid wgsl !!!",
            "@fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> { return missing_ident; }",
            "@fragment fn wrong_entry_name(in: RuneShaderIn) -> @location(0) vec4<f32> { return rune_sample(in.uv); }",
        ]
        for bad in badSources {
            let rt = Runtime<Int>(state: 0, viewport: Vec2(64, 64), pixelScale: 1.0) { _, _ in
                el().size(64, 64).p(8).child(el().size(32, 32).bg(Self.srgbColor(0, 0, 1)).shader(ElementShader(bad)))
            }
            rt.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
            rt.setSrgbBlend(true)
            let (_, px) = try renderGPU(rt, at: 0, renderer)
            #expect(Self.near(px(24, 24), [0, 0, 255, 255], 2), "invalid WGSL must fall back to unshaded blue: \(px(24, 24))")
        }
    }
    #endif
}
