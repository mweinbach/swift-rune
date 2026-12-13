import Foundation
import Rune
import Testing
@testable import RuneLight
#if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
import CRuneGL
#endif

@Suite("RuneLight dynamic-range and alpha resolve", .serialized)
struct OutputResolveTests {
    @Test func defaultsAndInvalidHeadroom() {
        #expect(OutputResolve() == .sdrOpaque)
        #expect(OutputResolve.sdr() == .sdrOpaque)
        #expect(OutputResolve.linear().withAlpha(.premultiplied) == .linearPremultiplied)
        for h: Float in [.infinity, -.infinity, .nan, -8, 0, 1] {
            #expect(OutputResolve.headroom(h) == .sdrOpaque)
            let raw = OutputResolve(mode: .headroom(h), alpha: .premultiplied)
            #expect(raw.sanitized() == .sdr().withAlpha(.premultiplied))
        }
        #expect(OutputResolve.headroom(1.001).mode == .headroom(1.001))
    }

    @Test func uniformFlagsAndHeadroom() {
        for format in LightOutputFormat.allCases {
            let float = format == .rgba16Float || format == .rgba32Float
            #expect(format.isFloat == float)
            let shaderEncode = format == .rgba8Unorm || format == .bgra8Unorm
            for alpha: OutputAlpha in [.opaque, .premultiplied] {
                let common: UInt32 = (shaderEncode ? 4 : 0) | (alpha == .opaque ? 0 : 64)
                for mode: ResolveMode in [.sdr, .linear, .headroom(3.25)] {
                    let request = OutputResolve(mode: mode, alpha: alpha)
                    let effective = request.effective(for: format)
                    #expect(effective.mode == (float ? mode : .sdr))
                    #expect(effective.alpha == alpha)
                    let packed = packFrameResolve(format: format, resolve: request)
                    #expect(packed.flags == common | (effective.mode == .linear ? 32 : 0))
                    #expect(packed.headroom == (effective.mode == .headroom(3.25) ? 3.25 : 1))
                    let scene = LightScene(prims: [], lights: [], settings: LightSettings(contactAO: 1))
                    let uniforms = LightFrameUniforms.make(scene: scene, width: 64, height: 64,
                        fieldSize: (32, 32), giSize: (16, 16), resolve: packed, extraEmission: false)
                    #expect(uniforms.counts.w == packed.flags | 8)
                    #expect(uniforms.ext.z == packed.headroom)
                }
            }
        }
    }

    @Test func shoulderIsContinuousAndMonotone() {
        for h: Float in [1, 1.5, 2, 4, 8] {
            let resolve: (Float) -> Float = { RuneLightCPU.resolveChannel($0, mode: .headroom(h)) }
            let k = 0.8 * h
            let step: Float = 0.0001 * h
            var previous: Float = 0
            for i in 0...4096 {
                let x = Float(i) * h / 512
                let y = resolve(x)
                if h == 1 {
                    let historical = min(x, k) + (1 - k) * (1 - expf(-max(x - k, 0) / (1 - k)))
                    if y.bitPattern != historical.bitPattern { Issue.record("SDR shoulder changed at \(x)") }
                }
                if y < previous || y > h || (x <= k && y != x) {
                    Issue.record("Invalid shoulder value \(x) -> \(y) for peak \(h)")
                    return
                }
                previous = y
            }
            #expect(abs((resolve(k + step) - resolve(k)) / step - 1) < 0.002)
            #expect(RuneLightCPU.resolveChannel(8 * h, mode: .linear) == 8 * h)
        }
    }

    #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
    @Test func floatOutputAndCoverageReadback() throws {
        let probe = try LightGLProbe()
        let renderer = try LightGLRenderer(resolve: OffscreenGLContext.resolve)
        defer { renderer.close() }
        let target = try probe.target()
        let lit = Light.point(16, 32, 20).intensity(4).radius(8).range(800)
        let direct = LightScene(prims: [], lights: [lit], settings: LightSettings(ambient: SIMD3(repeating: 1)))
        func render(_ scene: LightScene, _ base: UInt32, text: UInt32 = 0) throws -> (Int, Int) -> SIMD4<Float> {
            let drawn = try renderer.render(scene: scene, width: 64, height: 64, baseTexture: base, textTexture: text,
                                             framebuffer: target.framebuffer, outputFormat: .rgba16Float)
            try #require(drawn)
            return try probe.read(target)
        }
        #expect(renderer.outputResolve == .sdrOpaque)
        let initial = try render(direct, probe.input { x, _ in x < 32 ? SIMD4(2,2,2,1) : .zero })
        let bright = initial(16, 32)
        for i in 0..<3 { #expect(bright[i] > 0.95 && bright[i] <= 1.001) }
        #expect(bright.w == 1)
        #expect(initial(48, 32).x > 0.001 && initial(48, 32).w == 1)

        let highlights = try probe.input { _, _ in SIMD4(2, 1, 0.5, 1) }
        let scene = LightScene(prims: [Prim.rect(0, 0, 64, 64).unlit()],
                               lights: [Light.point(32, 32, 50).intensity(0)], settings: LightSettings(exposure: 1.5))
        for request: OutputResolve in [.sdrOpaque, .headroom(2.5), .linearOpaque] {
            renderer.setOutputResolve(request)
            let read = try render(scene, highlights)
            #expect(renderer.effectiveOutputResolve == request)
            let px = read(32, 32)
            for (i, x) in [Float(3), 1.5, 0.75].enumerated() {
                let reference = RuneLightCPU.resolveChannel(x, mode: request.mode)
                #expect(abs(px[i] - reference) < 0.01)
            }
            #expect(px.w == 1)
        }

        let base = try probe.input { x, y in
            if x < 32 { return .zero }
            return y < 32 ? SIMD4(0.2,0.1,0.05,0.5) : SIMD4(0.2,0.2,0.2,0.5)
        }
        let text = try probe.input { x, y in
            if y < 32 { return .zero }
            return x < 32 ? SIMD4(0.4,0.3,0.2,0.8) : SIMD4(0.3,0.3,0.3,0.5)
        }
        renderer.setOutputResolve(.linearPremultiplied)
        let alpha = try render(direct, base, text: text)
        #expect(alpha(8, 8) == .zero)
        #expect(abs(alpha(48, 8).w - 0.5) < 0.01)
        #expect(abs(alpha(8, 48).w - 0.8) < 0.01 && alpha(8, 48).x > 0.1)
        #expect(abs(alpha(48, 48).w - 0.75) < 0.01)
        let bulb = Light.point(8.5, 8.5, 40).color(SIMD3(1,0.5,0.25)).intensity(2).radius(10).bulb(1.5)
        let air = try render(LightScene(prims: [], lights: [bulb]), base, text: text)(8, 8)
        #expect(air.w == 0 && air.x > 2.5 && air.y > 1.2 && air.z > 0.5)

        let unorm = try probe.target(RuneGLPassRGBA8)
        let bytes = try renderer.render(scene: direct, width: 64, height: 64, baseTexture: base,
                                        textTexture: 0, framebuffer: unorm.framebuffer, outputFormat: .rgba8Unorm)
        try #require(bytes)
        #expect(renderer.outputResolve == .linearPremultiplied)
        #expect(renderer.effectiveOutputResolve == .sdr().withAlpha(.premultiplied))
        let output = try probe.read8(unorm)
        for y in 0..<64 {
            for x in 0..<32 where output(x, y) != .zero {
                Issue.record("Dither in transparent pixel (\(x), \(y))")
                return
            }
        }
        #expect(output(48, 32).x > 0 && output(48, 32).w == 128)

        // sRGB destinations apply the transfer in fixed-function hardware.
        let srgb = try probe.target(RuneGLPassSRGBA8)
        let hardware = try renderer.render(scene: direct, width: 64, height: 64, baseTexture: base,
                                           textTexture: 0, framebuffer: srgb.framebuffer, outputFormat: .rgba8UnormSRGB)
        try #require(hardware)
        let encoded = try probe.read8(srgb)
        #expect(encoded(8, 8) == .zero)
        for i in 0..<4 {
            #expect(abs(Int(encoded(48, 32)[i]) - Int(output(48, 32)[i])) <= 2)
        }
    }
    #endif
}
