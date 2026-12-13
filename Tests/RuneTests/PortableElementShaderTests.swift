#if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
import Dispatch
import RuneRef
import Testing
@testable import Rune

@MainActor
@Suite("Portable element shader passes")
struct PortableElementShaderTests {
    private static let invert = ShaderSpec("""
        @fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4f {
            let source = rune_sample_srgb(in.uv);
            return rune_from_srgb(vec4f(1.0 - source.rgb, source.a));
        }
        """)

    private func frame(_ spec: ShaderSpec) -> RenderFrame {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(48, 48), pixelScale: 1) { _, _ in
            el().size(48, 48).p(8).child(
                el().size(32, 32).bg(Color(r: 1, g: 0, b: 0, a: 1)).shader(ElementShader(spec)))
        }
        runtime.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        runtime.setSrgbBlend(true)
        return runtime.renderFrame(at: 0)
    }

    @Test func liveDemandFallsBackThenWakesAndResolvesOnce() throws {
        try withTestGLTarget { renderer, render in
            let wake = DispatchSemaphore(value: 0)
            renderer.setFrameWake(Waker { wake.signal() })
            let frame = frame(Self.invert)
            let fallback = try render(48, 48) { try renderer.draw(frame) }
            #expect(fallback.pixel(x: 16, y: 16) == SIMD4(255, 0, 0, 255))
            #expect(renderer.asyncPipelinesPending && renderer.elementShadersPending)
            try #require(wake.wait(timeout: .now() + 10) == .success)
            #expect(renderer.takeElementShaderRefresh())
            #expect(!renderer.asyncPipelinesPending)
            let shaded = try render(48, 48) { try renderer.draw(frame) }
            #expect(shaded.pixel(x: 16, y: 16) == SIMD4(0, 255, 255, 255))
            #expect(shaded.pixel(x: 6, y: 16) == .zero)
            #expect(renderer.elementShaderCache?.count == 1)
            #expect(!renderer.takeElementShaderRefresh())
            #expect(wake.wait(timeout: .now()) == .timedOut)
        }
    }

    @Test(arguments: [false, true])
    func hiddenWhilePendingSuppressesNestedChildrenButSettlesOnFailure(invalid: Bool) throws {
        try withTestGLTarget { renderer, render in
            let wake = DispatchSemaphore(value: 0)
            renderer.setFrameWake(Waker { wake.signal() })
            let spec: ShaderSpec = invalid ? "invalid shader" : Self.invert
            let shader = ElementShader(spec).hideWhileCompiling()
            let runtime = Runtime(state: (), viewport: Vec2(16, 16), pixelScale: 1) { _, _ in
                el().size(16, 16).bg(.black).child(
                    el().size(16, 16).bg(.white).shader(shader)
                        .child(el().size(16, 16).bg(Color(r: 1, g: 0, b: 0, a: 1))))
            }
            runtime.setSrgbBlend(true)
            let frame = runtime.renderFrame(at: 0)
            let before = try render(16, 16) { try renderer.draw(frame) }
            #expect(before.pixel(x: 8, y: 8) == SIMD4(0, 0, 0, 255))
            renderer.waitElementShaders()
            #expect(renderer.takeElementShaderRefresh())
            #expect(wake.wait(timeout: .now()) == .success)
            let after = try render(16, 16) { try renderer.draw(frame) }
            let expected: SIMD4<UInt8> = invalid ? [255, 0, 0, 255] : [0, 255, 255, 255]
            #expect(after.pixel(x: 8, y: 8) == expected)
            #expect(renderer.shaderStatus(spec) == (invalid ? .failed : .ready))
        }
    }

    @Test func invalidLiveShaderSettlesAsBrokenAndRemainsUnshaded() throws {
        try withTestGLTarget { renderer, render in
            let wake = DispatchSemaphore(value: 0)
            renderer.setFrameWake(Waker { wake.signal() })
            let invalid: ShaderSpec = "@fragment fn fs_main(input: RuneShaderIn) -> @location(0) vec4f { return undeclared; }"
            let frame = frame(invalid)
            _ = try render(48, 48) { try renderer.draw(frame) }
            renderer.waitElementShaders()
            #expect(renderer.elementShaderCache?.isBroken(invalid.contentHash) == true)
            #expect(renderer.takeElementShaderRefresh())
            #expect(wake.wait(timeout: .now()) == .success)
            let image = try render(48, 48) { try renderer.draw(frame) }
            #expect(image.pixel(x: 16, y: 16) == SIMD4(255, 0, 0, 255))
            #expect(!renderer.elementShadersPending)
            #expect(wake.wait(timeout: .now()) == .timedOut)
        }
    }

    @Test func waitingLinksDemandProgramsWithoutRecompilingOrDiscardingTheWake() throws {
        try withTestGLTarget { renderer, render in
            let wake = DispatchSemaphore(value: 0)
            renderer.setFrameWake(Waker { wake.signal() })
            let frame = frame(Self.invert)
            _ = try render(48, 48) { try renderer.draw(frame) }
            renderer.waitElementShaders()
            #expect(renderer.elementShaderCache?.count == 1)
            #expect(wake.wait(timeout: .now()) == .success)
            #expect(renderer.takeElementShaderRefresh())
            #expect(!renderer.elementShadersPending)
            let image = try render(48, 48) { try renderer.draw(frame) }
            #expect(image.pixel(x: 16, y: 16) == SIMD4(0, 255, 255, 255))
            #expect(renderer.elementShaderCache?.count == 1)
            #expect(wake.wait(timeout: .now()) == .timedOut)
        }
    }

    @Test func transactionCompilesBeforeTheFirstVisibleUse() throws {
        try withTestGLTarget { renderer, render in
            let rt = Runtime<Int>(state: 0, viewport: Vec2(48, 48), pixelScale: 1) { _, _ in el() }
            renderer.setFrameWake(rt.waker)
            rt.update { _, tx in tx.prewarmShaders([Self.invert, Self.invert]) }
            _ = rt.serviceGpuResources(renderer, at: 0)
            #expect(renderer.prewarmShaders == [Self.invert])
            #expect(rt.takePrewarmShaders().isEmpty)
            renderer.waitElementShaders()
            #expect(renderer.elementShaderCache?.count == 1)
            let warmed = frame(Self.invert)
            let image = try render(48, 48) { try renderer.draw(warmed) }
            #expect(image.pixel(x: 16, y: 16) == SIMD4(0, 255, 255, 255))
            #expect(!renderer.elementShadersPending)
        }
    }

    @Test func explicitWarmupAndCaptureAreShadedOnTheFirstFrame() throws {
        try withTestGLTarget { renderer, render in
            let wake = DispatchSemaphore(value: 0)
            renderer.setFrameWake(Waker { wake.signal() })
            renderer.setPrewarmShaders([Self.invert, Self.invert])
            #expect(renderer.prewarmShaders == [Self.invert])
            renderer.warmElementShaders()
            renderer.waitElementShaders()
            #expect(renderer.elementShaderCache?.count == 1)
            let warmed = frame(Self.invert)
            let image = try render(48, 48) { try renderer.draw(warmed) }
            #expect(image.pixel(x: 16, y: 16) == SIMD4(0, 255, 255, 255))
            let green = frame("""
                @fragment fn fs_main() -> @location(0) vec4<f32> {
                    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
                }
                """)
            let snapshot = try render(48, 48) {
                try renderer.withSyncElementShaders { try renderer.draw(green) }
            }
            #expect(snapshot.pixel(x: 16, y: 16) == SIMD4(0, 255, 0, 255))
            #expect(wake.wait(timeout: .now()) == .timedOut)
            #expect(!renderer.elementShadersPending)
        }
    }

    @Test func shaderUpdatesNeighborsOutsideTheChangedChild() throws {
        let shift = ShaderSpec("""
            @fragment fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> {
                let src = vec2<f32>(in.uv.x - 0.5, in.uv.y);
                let c = rune_sample(clamp(src, vec2<f32>(0.0), vec2<f32>(1.0)));
                return select(vec4<f32>(0.0), c, src.x >= 0.0);
            }
            """)
        let runtime = Runtime<Bool>(state: false, viewport: Vec2(128, 64), pixelScale: 1) { green, _ in
            let fill = green ? Color(r: 0, g: 1, b: 0, a: 1) : Color(r: 1, g: 0, b: 0, a: 1)
            return el().size(128, 64).p(8).child(
                el().size(64, 32).shader(ElementShader(shift)).child(el().size(16, 16).bg(fill)))
        }
        runtime.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        runtime.setSrgbBlend(true)
        try withTestGLTarget { renderer, render in
            let previous = runtime.renderFrame(at: 0)
            let image = try render(128, 64) { try renderer.draw(previous) }
            #expect(image.pixel(x: 48, y: 16) == SIMD4(255, 0, 0, 255))
            runtime.update(at: 0) { state, _ in state = true }
            runtime.settleAll()
            let current = runtime.renderFrame(at: 1 / 60)
            let updated = try render(128, 64) { try renderer.draw(current) }
            #expect(renderer.presentedDamageRects() == nil)
            #expect(updated.pixel(x: 48, y: 16) == SIMD4(0, 255, 0, 255))
            #expect(updated.pixel(x: 16, y: 16) == .zero)
        }
    }

    @Test func forwardDeclarationLoopBitcastAndNativeTextureCoordinates() throws {
        let spec = ShaderSpec.withEntryPoint("""
            struct Wave { amount: f32, rate: vec2f, };
            alias Pair = vec2<f32>;
            @fragment fn show(@builtin(position) p: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
                var acc = vec4<f32>();
                let wave = Wave(0.0, vec2f(3.0, 5.0));
                for (var i: i32 = 0; i < 4; i++) {
                    if i == 2 { continue; }
                    acc += rune_sample(uv + vec2f(shift(uv, wave), 0.0)) * 0.25;
                }
                let dims = vec2f(textureDimensions(t_src));
                let pixel = textureSampleLevel(t_src, s_src, rune_src_uv(uv), 0.0);
                let bits = bitcast<u32>(pixel.a);
                loop { if bits == 0u { break; } break; }
                let deviceY = (p.y + u_rune.layer_offset.y) / u_rune.pixel_size.y;
                return select(vec4f(acc.r, deviceY, uv.y, 1.0), pixel, dims.x < u_rune.layer_size.x);
            }
            fn shift(uv: Pair, wave: Wave) -> f32 { return sin(dot(uv, wave.rate)) * wave.amount; }
            """, "show")
        try withTestGLTarget { renderer, render in
            let scene = frame(spec)
            let image = try render(48, 48) { try renderer.draw(scene) }
            let top = image.pixel(x: 14, y: 10), bottom = image.pixel(x: 14, y: 37)
            // Two independent coordinates must both address the 32px
            // element, even when its texture sits in a 64px bucket.
            #expect(top == SIMD4(191, 20, 20, 255))
            #expect(bottom == SIMD4(191, 235, 235, 255))
        }
    }
}
#endif
