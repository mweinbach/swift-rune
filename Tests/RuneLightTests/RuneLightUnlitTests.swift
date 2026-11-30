import Foundation
import Testing
@testable import RuneLight
#if canImport(Metal)
@preconcurrency import Metal
#endif
#if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
import CRuneGL
import CRuneOffscreenGL
import Rune
#endif

/// Tests for `Prim.unlit()` (`flagUnlit`): flag composition, hue preservation under direct light,
/// GI emission to neighbours, and unlit text immunity to `TextPolicy` clamping and specular.
/// Mirrors upstream `crates/rune-light/tests/render/unlit.rs`.
@Suite("RuneLight Unlit Parity Tests")
struct RuneLightUnlitTests {
    private static let width = 128
    private static let height = 96

    private static func rgbToHSV(_ rgb: SIMD3<Float>) -> (h: Float, s: Float, v: Float) {
        let r = rgb.x
        let g = rgb.y
        let b = rgb.z
        let hi = max(r, max(g, b))
        let lo = min(r, min(g, b))
        let d = hi - lo
        let h: Float
        if d < 1e-6 {
            h = 0.0
        } else if abs(hi - r) < 1e-6 {
            var q = (g - b) / d
            q = q.truncatingRemainder(dividingBy: 6.0)
            if q < 0 { q += 6.0 }
            h = 60.0 * q
        } else if abs(hi - g) < 1e-6 {
            h = 60.0 * ((b - r) / d + 2.0)
        } else {
            h = 60.0 * ((r - g) / d + 4.0)
        }
        let s: Float = hi > 1e-6 ? d / hi : 0.0
        return (h, s, hi)
    }

    private static func hueDiffDeg(_ a: Float, _ b: Float) -> Float {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return d > 180.0 ? 360.0 - d : d
    }

    private static func pxAt(_ buf: [SIMD4<Float>], x: Int, y: Int) -> SIMD3<Float> {
        let p = buf[y * Self.width + x]
        return SIMD3<Float>(p.x, p.y, p.z)
    }

    @Test("Prim.unlit sets flagUnlit without clearing existing flags or emission")
    func primUnlitSetsFlagWithoutClearingOthers() {
        let p = Prim.rect(10.0, 20.0, 80.0, 40.0)
            .raised(8.0)
            .emissive(SIMD3<Float>(0.06, 0.32, 1.7))
            .unlit()
        #expect((p.flags & flagOccluder) == flagOccluder)
        #expect((p.flags & flagEmissive) == flagEmissive)
        #expect((p.flags & flagUnlit) == flagUnlit)
        #expect(p.emit == SIMD4<Float>(0.06, 0.32, 1.7, 0.0))
    }

    #if canImport(Metal)
    private func rgba16fTexture(
        device: MTLDevice,
        fill: (Int, Int) -> SIMD4<Float>
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: Self.width,
            height: Self.height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .renderTarget]
        desc.storageMode = .shared
        let tex = try #require(device.makeTexture(descriptor: desc))
        var words = [UInt16](repeating: 0, count: Self.width * Self.height * 4)
        var i = 0
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let c = fill(x, y)
                words[i + 0] = RuneLightTestSupport.f32ToF16(c.x)
                words[i + 1] = RuneLightTestSupport.f32ToF16(c.y)
                words[i + 2] = RuneLightTestSupport.f32ToF16(c.z)
                words[i + 3] = RuneLightTestSupport.f32ToF16(c.w)
                i += 4
            }
        }
        words.withUnsafeBytes { raw in
            tex.replace(
                region: MTLRegionMake2D(0, 0, Self.width, Self.height),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: Self.width * 8
            )
        }
        return tex
    }

    private func outTexture(device: MTLDevice, format: MTLPixelFormat) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: Self.width,
            height: Self.height,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        return try #require(device.makeTexture(descriptor: desc))
    }

    private func readRGBA16F(from tex: MTLTexture) -> [SIMD4<Float>] {
        var words = [UInt16](repeating: 0, count: Self.width * Self.height * 4)
        words.withUnsafeMutableBytes { raw in
            tex.getBytes(
                raw.baseAddress!,
                bytesPerRow: Self.width * 8,
                from: MTLRegionMake2D(0, 0, Self.width, Self.height),
                mipmapLevel: 0
            )
        }
        var out: [SIMD4<Float>] = []
        out.reserveCapacity(Self.width * Self.height)
        for i in stride(from: 0, to: words.count, by: 4) {
            out.append(SIMD4<Float>(
                RuneLightTestSupport.f16ToF32(words[i + 0]),
                RuneLightTestSupport.f16ToF32(words[i + 1]),
                RuneLightTestSupport.f16ToF32(words[i + 2]),
                RuneLightTestSupport.f16ToF32(words[i + 3])
            ))
        }
        return out
    }

    @Test("Unlit emissive prim preserves its hue and saturation under strong direct light")
    func unlitEmissiveKeepsHueUnderStrongPointLight() throws {
        guard let (device, queue) = RuneLightTestSupport.requireMetalDevice() else { return }

        // Saturated linear blue.
        let baseBlue = SIMD3<Float>(0.03, 0.16, 0.85)
        let (baseHue, baseSat, _) = Self.rgbToHSV(baseBlue)

        let baseTex = try rgba16fTexture(device: device) { x, y in
            if (24..<64).contains(x) && (24..<72).contains(y) {
                return SIMD4<Float>(baseBlue.x, baseBlue.y, baseBlue.z, 1.0)
            }
            return SIMD4<Float>(0.04, 0.04, 0.05, 1.0)
        }
        let textTex = try rgba16fTexture(device: device) { _, _ in .zero }
        let outTex = try outTexture(device: device, format: .rgba16Float)
        let renderer = try LightRenderer(
            device: device,
            width: UInt32(Self.width),
            height: UInt32(Self.height),
            outputFormat: .rgba16Float
        )

        let emitter = Prim.rect(24.0, 24.0, 40.0, 48.0).emissive(SIMD3<Float>(0.06, 0.32, 1.7))
        let lamp = Light.point(44.0, 48.0, 58.0).intensity(2.1).radius(11.0).range(900.0)

        for (label, gi) in [("gi=off", Optional<GIParams>.none), ("gi=default", Optional.some(GIParams()))] {
            let settings = LightSettings(gi: gi)

            // Without .unlit(): strong point light pushes the saturated blue toward cyan-white.
            let litScene = LightScene(prims: [emitter], lights: [lamp], settings: settings)
            let cmdLit = try #require(queue.makeCommandBuffer())
            #expect(renderer.render(scene: litScene, commandBuffer: cmdLit, baseTexture: baseTex, textTexture: textTex, targetTexture: outTex))
            cmdLit.commit()
            cmdLit.waitUntilCompleted()
            #expect(cmdLit.status == .completed)
            let litPx = Self.pxAt(readRGBA16F(from: outTex), x: 44, y: 48)
            let (litHue, litSat, _) = Self.rgbToHSV(litPx)
            let litDrift = Self.hueDiffDeg(litHue, baseHue)

            // With .unlit(): the same element keeps its designed hue and saturation.
            let unlitPrim = emitter.unlit()
            let unlitScene = LightScene(prims: [unlitPrim], lights: [lamp], settings: settings)
            let cmdUnlit = try #require(queue.makeCommandBuffer())
            #expect(renderer.render(scene: unlitScene, commandBuffer: cmdUnlit, baseTexture: baseTex, textTexture: textTex, targetTexture: outTex))
            cmdUnlit.commit()
            cmdUnlit.waitUntilCompleted()
            #expect(cmdUnlit.status == .completed)
            let unlitPx = Self.pxAt(readRGBA16F(from: outTex), x: 44, y: 48)
            let (unlitHue, unlitSat, _) = Self.rgbToHSV(unlitPx)
            let unlitDrift = Self.hueDiffDeg(unlitHue, baseHue)

            #expect(
                litDrift > 30.0 && litSat < baseSat - 0.3,
                "\(label): expected lit emissive prim to wash toward cyan-white under strong point light, got \(litPx) (drift=\(litDrift)deg, sat=\(litSat))"
            )
            #expect(
                unlitDrift < 3.0 && abs(unlitSat - baseSat) < 0.05,
                "\(label): expected unlit emissive prim to preserve hue & saturation, got \(unlitPx) (drift=\(unlitDrift)deg, sat=\(unlitSat), baseSat=\(baseSat))"
            )
        }
    }

    @Test("Unlit emissive prim still illuminates neighbouring surfaces through GI")
    func unlitEmissiveStillLightsNeighboursThroughGI() throws {
        guard let (device, queue) = RuneLightTestSupport.requireMetalDevice() else { return }

        let baseTex = try rgba16fTexture(device: device) { x, y in
            if (16..<48).contains(x) && (24..<72).contains(y) {
                return SIMD4<Float>(0.03, 0.16, 0.85, 1.0)
            }
            return SIMD4<Float>(0.10, 0.10, 0.10, 1.0)
        }
        let textTex = try rgba16fTexture(device: device) { _, _ in .zero }
        let outTex = try outTexture(device: device, format: .rgba16Float)
        let renderer = try LightRenderer(
            device: device,
            width: UInt32(Self.width),
            height: UInt32(Self.height),
            outputFormat: .rgba16Float
        )

        let settings = LightSettings(ambient: SIMD3<Float>(0.2, 0.2, 0.2), gi: GIParams())
        let emitter = Prim.rect(16.0, 24.0, 32.0, 48.0).emissive(SIMD3<Float>(0.15, 0.8, 4.25)).unlit()
        let neighbour = Prim.rect(56.0, 24.0, 48.0, 48.0)

        // Baseline: neighbour with no emitter under a zero-intensity lamp.
        let dimLamp = Light.point(120.0, 90.0, 500.0).intensity(0.0)
        let baseScene = LightScene(prims: [neighbour], lights: [dimLamp], settings: settings)
        let cmdBase = try #require(queue.makeCommandBuffer())
        #expect(renderer.render(scene: baseScene, commandBuffer: cmdBase, baseTexture: baseTex, textTexture: textTex, targetTexture: outTex))
        cmdBase.commit()
        cmdBase.waitUntilCompleted()
        #expect(cmdBase.status == .completed)
        let darkNb = Self.pxAt(readRGBA16F(from: outTex), x: 62, y: 48)

        // With unlit emitter: neighbour receives blue GI light even with no point lights.
        let giScene = LightScene(prims: [emitter, neighbour], lights: [], settings: settings)
        let cmdGI = try #require(queue.makeCommandBuffer())
        #expect(renderer.render(scene: giScene, commandBuffer: cmdGI, baseTexture: baseTex, textTexture: textTex, targetTexture: outTex))
        cmdGI.commit()
        cmdGI.waitUntilCompleted()
        #expect(cmdGI.status == .completed)
        let litNb = Self.pxAt(readRGBA16F(from: outTex), x: 62, y: 48)

        #expect(
            litNb.z > darkNb.z + 0.05 && litNb.z > litNb.x * 2.0,
            "expected neighbour next to unlit blue emitter to receive blue GI light: dark=\(darkNb) lit=\(litNb)"
        )
    }

    @Test("Text on an unlit prim bypasses TextPolicy clamping and specular")
    func unlitTextIgnoresTextPolicyClampingAndSpecular() throws {
        guard let (device, queue) = RuneLightTestSupport.requireMetalDevice() else { return }

        let baseTex = try rgba16fTexture(device: device) { _, _ in SIMD4<Float>(0.05, 0.05, 0.05, 1.0) }
        let textColor = SIMD3<Float>(0.4, 0.5, 0.6)
        let textTex = try rgba16fTexture(device: device) { x, y in
            if (24..<104).contains(x) && (24..<72).contains(y) {
                return SIMD4<Float>(textColor.x, textColor.y, textColor.z, 1.0)
            }
            return .zero
        }
        let outTex = try outTexture(device: device, format: .rgba16Float)
        let renderer = try LightRenderer(
            device: device,
            width: UInt32(Self.width),
            height: UInt32(Self.height),
            outputFormat: .rgba16Float
        )

        let lamp = Light.point(64.0, 48.0, 50.0).intensity(2.0).radius(10.0).range(800.0)
        // Test both ceiling < 1.0 and floor > 1.0 so clamping lightf=1.0 would visibly move the text colour.
        let policies: [(String, TextPolicy)] = [
            ("ceiling<1", TextPolicy(floor: 0.3, ceiling: 0.7, lit: 1.0, specular: 0.5)),
            ("floor>1", TextPolicy(floor: 1.25, ceiling: 1.5, lit: 1.0, specular: 0.5)),
        ]
        for (name, policy) in policies {
            let settings = LightSettings(text: policy, gi: nil)

            // Lit prim: text is shifted by TextPolicy clamping + specular.
            let litPrim = Prim.rect(24.0, 24.0, 80.0, 48.0).gloss(0.8, roughness: 0.25)
            let litScene = LightScene(prims: [litPrim], lights: [lamp], settings: settings)
            let cmdLit = try #require(queue.makeCommandBuffer())
            #expect(renderer.render(scene: litScene, commandBuffer: cmdLit, baseTexture: baseTex, textTexture: textTex, targetTexture: outTex))
            cmdLit.commit()
            cmdLit.waitUntilCompleted()
            #expect(cmdLit.status == .completed)
            let litPx = Self.pxAt(readRGBA16F(from: outTex), x: 64, y: 48)
            #expect(
                abs(litPx.x - textColor.x) > 0.05,
                "\(name): expected lit prim text to be shifted by TextPolicy, got \(litPx)"
            )

            // Unlit prim: text stays at its exact designed colour regardless of TextPolicy or specular.
            let unlitPrim = litPrim.unlit()
            let unlitScene = LightScene(prims: [unlitPrim], lights: [lamp], settings: settings)
            let cmdUnlit = try #require(queue.makeCommandBuffer())
            #expect(renderer.render(scene: unlitScene, commandBuffer: cmdUnlit, baseTexture: baseTex, textTexture: textTex, targetTexture: outTex))
            cmdUnlit.commit()
            cmdUnlit.waitUntilCompleted()
            #expect(cmdUnlit.status == .completed)
            let unlitPx = Self.pxAt(readRGBA16F(from: outTex), x: 64, y: 48)
            #expect(abs(unlitPx.x - textColor.x) < 0.005, "\(name): red drifted: expected \(textColor.x), got \(unlitPx)")
            #expect(abs(unlitPx.y - textColor.y) < 0.005, "\(name): green drifted: expected \(textColor.y), got \(unlitPx)")
            #expect(abs(unlitPx.z - textColor.z) < 0.005, "\(name): blue drifted: expected \(textColor.z), got \(unlitPx)")
        }
    }
    #endif

    #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
    @Test("GL composite shader preserves unlit colour and bypasses TextPolicy clamping")
    func glUnlitSurfaceAndTextBypassLightingAndTextPolicy() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let renderer = try LightGLRenderer(resolve: OffscreenGLContext.resolve)
        defer { renderer.close() }

        var errors = [CChar](repeating: 0, count: 512)
        let cap = errors.count
        let passes = try #require(rune_gl_pass_open(OffscreenGLContext.resolve, &errors, cap))
        defer { rune_gl_pass_close(passes) }

        let w = Self.width
        let h = Self.height
        // Upload linear float RGBA32F base and text textures (bottom-up for GL framebuffer coordinates).
        var baseFloats = [Float](repeating: 0, count: w * h * 4)
        var textFloats = [Float](repeating: 0, count: w * h * 4)
        let baseBlue = SIMD3<Float>(0.03, 0.16, 0.85)
        let textColor = SIMD3<Float>(0.4, 0.5, 0.6)
        for y in 0..<h {
            let glY = h - 1 - y
            for x in 0..<w {
                let idx = (glY * w + x) * 4
                if (24..<64).contains(x) && (24..<72).contains(y) {
                    baseFloats[idx + 0] = baseBlue.x
                    baseFloats[idx + 1] = baseBlue.y
                    baseFloats[idx + 2] = baseBlue.z
                    baseFloats[idx + 3] = 1.0
                } else {
                    baseFloats[idx + 0] = 0.04
                    baseFloats[idx + 1] = 0.04
                    baseFloats[idx + 2] = 0.05
                    baseFloats[idx + 3] = 1.0
                }
                if (24..<104).contains(x) && (24..<72).contains(y) {
                    textFloats[idx + 0] = textColor.x
                    textFloats[idx + 1] = textColor.y
                    textFloats[idx + 2] = textColor.z
                    textFloats[idx + 3] = 1.0
                }
            }
        }
        let baseTex = baseFloats.withUnsafeBytes {
            rune_gl_pass_texture(passes, RuneGLPassRGBA32F, Int32(w), Int32(h), $0.baseAddress, 0, &errors, cap)
        }
        let textTex = textFloats.withUnsafeBytes {
            rune_gl_pass_texture(passes, RuneGLPassRGBA32F, Int32(w), Int32(h), $0.baseAddress, 0, &errors, cap)
        }
        try #require(baseTex != 0 && textTex != 0)
        defer {
            rune_gl_pass_delete_texture(passes, baseTex)
            rune_gl_pass_delete_texture(passes, textTex)
        }

        let lamp = Light.point(44.0, 48.0, 58.0).intensity(2.1).radius(11.0).range(900.0)
        let emitter = Prim.rect(24.0, 24.0, 40.0, 48.0).emissive(SIMD3<Float>(0.06, 0.32, 1.7))

        // 1. Hue preservation without text (linear output, encodeSRGB: false).
        let litFrame = try context.withFramebuffer(width: w, height: h) {
            let rendered = try renderer.render(scene: LightScene(prims: [emitter], lights: [lamp]), width: w, height: h, baseTexture: baseTex, textTexture: 0, encodeSRGB: false)
            #expect(rendered)
        }
        let unlitFrame = try context.withFramebuffer(width: w, height: h) {
            let rendered = try renderer.render(scene: LightScene(prims: [emitter.unlit()], lights: [lamp]), width: w, height: h, baseTexture: baseTex, textTexture: 0, encodeSRGB: false)
            #expect(rendered)
        }
        let litPx = litFrame.pixel(x: 44, y: 48)
        let unlitPx = unlitFrame.pixel(x: 44, y: 48)
        let (baseHue, baseSat, _) = Self.rgbToHSV(baseBlue)
        let (litHue, litSat, _) = Self.rgbToHSV(SIMD3<Float>(Float(litPx.x), Float(litPx.y), Float(litPx.z)) / 255.0)
        let (unlitHue, unlitSat, _) = Self.rgbToHSV(SIMD3<Float>(Float(unlitPx.x), Float(unlitPx.y), Float(unlitPx.z)) / 255.0)
        #expect(Self.hueDiffDeg(litHue, baseHue) > 30.0 && litSat < baseSat - 0.3)
        #expect(Self.hueDiffDeg(unlitHue, baseHue) < 3.0 && abs(unlitSat - baseSat) < 0.05)

        // 2. Unlit text ignores TextPolicy ceiling < 1.0 and floor > 1.0 clamping.
        let textLamp = Light.point(64.0, 48.0, 50.0).intensity(2.0).radius(10.0).range(800.0)
        let prim = Prim.rect(24.0, 24.0, 80.0, 48.0).gloss(0.8, roughness: 0.25)
        for policy in [
            TextPolicy(floor: 0.3, ceiling: 0.7, lit: 1.0, specular: 0.5),
            TextPolicy(floor: 1.25, ceiling: 1.5, lit: 1.0, specular: 0.5),
        ] {
            let settings = LightSettings(text: policy, gi: nil)
            let litTextFrame = try context.withFramebuffer(width: w, height: h) {
                let rendered = try renderer.render(scene: LightScene(prims: [prim], lights: [textLamp], settings: settings), width: w, height: h, baseTexture: baseTex, textTexture: textTex, encodeSRGB: false)
                #expect(rendered)
            }
            let unlitTextFrame = try context.withFramebuffer(width: w, height: h) {
                let rendered = try renderer.render(scene: LightScene(prims: [prim.unlit()], lights: [textLamp], settings: settings), width: w, height: h, baseTexture: baseTex, textTexture: textTex, encodeSRGB: false)
                #expect(rendered)
            }
            let lt = litTextFrame.pixel(x: 64, y: 48)
            let ut = unlitTextFrame.pixel(x: 64, y: 48)
            #expect(abs(Float(lt.x) / 255.0 - textColor.x) > 0.05)
            #expect(abs(Float(ut.x) / 255.0 - textColor.x) < 0.02)
            #expect(abs(Float(ut.y) / 255.0 - textColor.y) < 0.02)
            #expect(abs(Float(ut.z) / 255.0 - textColor.z) < 0.02)
        }
    }
    #endif
}
