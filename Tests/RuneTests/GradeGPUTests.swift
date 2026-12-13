#if canImport(Metal) || canImport(CRuneOffscreenGL)
import Foundation
import Testing
#if canImport(Metal)
import Metal
#endif
@testable import Rune

@Suite("Video grading GPU passes", .serialized)
@MainActor
struct GradeGPUTests {
    private func withRunner(_ config: GradeConfig? = nil,
                            _ body: (GradeRunner, SurfaceImporter) throws -> Void) throws {
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let runner = try GradeRunner(device: device, config: config ?? .init())
        try body(runner, SurfaceImporter(device: device))
        #else
        let context = try OffscreenGLContext()
        defer { context.close() }
        let runner: GradeRunner
        if let config {
            runner = try GradeRunner(glResolver: OffscreenGLContext.resolve, config: config)
        } else {
            runner = try GradeRunner.forAdapter(glResolver: OffscreenGLContext.resolve)
        }
        try body(runner, SurfaceImporter(glResolver: OffscreenGLContext.resolve))
        withExtendedLifetime(runner) {}
        #endif
    }

    private func gradient(_ w: UInt32, _ h: UInt32) throws -> RGBAImageF32 {
        var pixels: [SIMD4<Float>] = []
        for y in 0..<h {
            for x in 0..<w {
                let u = (Float(x) + 0.5) / Float(w), v = (Float(y) + 0.5) / Float(h)
                pixels.append([0.1 + 0.7 * u, 0.15 + 0.65 * v, 0.2 + 0.5 * (1 - u), 1])
            }
        }
        return try RGBAImageF32(width: w, height: h, pixels: pixels)
    }

    private func close(_ actual: RGBAImageF32, _ expected: RGBAImageF32, _ tolerance: Float, _ label: String) throws {
        try #require(actual.size == expected.size)
        for i in actual.pixels.indices {
            for channel in 0..<4 {
                let value = actual.pixels[i][channel], reference = expected.pixels[i][channel]
                guard abs(value - reference) <= tolerance else {
                    Issue.record("\(label) pixel \(i), channel \(channel) had \(value) on GPU and \(reference) on CPU")
                    return
                }
            }
        }
    }

    @Test func primaryCDLLUTGrainBlurWipeMatchCPU() throws {
        try withRunner { runner, _ in
            let a = try gradient(16, 12)
            let b = try RGBAImageF32.solid(width: 16, height: 12, rgba: [0.15, 0.75, 0.25, 1])
            let primary = try runner.upload(a), secondary = try runner.upload(b)
            let output = try runner.makeTarget(width: 16, height: 12)
            var data: [SIMD3<Float>] = []
            for p in try LUT3D.identity(size: 5).data {
                data.append([p.x * 0.85 + p.y * 0.1, p.y * 0.9 + p.z * 0.08, p.z * 0.8 + p.x * 0.12])
            }
            let lut = try LUT3D(size: 5, data: data)
            let controls = PrimaryGrade.identity.withExposure(0.35).withLift([0.02, -0.01, 0.01])
                .withGamma([1.1, 0.95, 1.05]).withGain([1.05, 1, 0.95]).withTemperature(0.25)
                .withTint(-0.1).withContrast(1.15).withSaturation(1.2)
            let cdl = ASCCDL.identity.withSlope([1.05, 0.98, 1.02]).withOffset([0.01, -0.02, 0.03])
                .withPower([1.08, 1, 0.94]).withSaturation(0.9)
            let chains: [(String, GradeChain, Float)] = [
                ("primary + CDL", GradeChain().withPrimary(controls).withCDL(cdl), 0.005),
                ("trilinear", GradeChain().withLUT(LUTStage(lut, intensity: 0.85, interpolation: .trilinear)), 0.005),
                ("tetrahedral", GradeChain().withLUT(LUTStage(lut, intensity: 0.9)), 0.005),
                ("film grain", GradeChain().withGrain(.init(amount: 0.75, seed: 1337, size: 2, roughness: 0.35,
                                                            monochrome: false)), 0.003),
                ("separable blur", GradeChain().withBlur(.init(radius: 1.8)), 0.005),
                ("vertical", GradeChain().withWipe(.vertical(0.5).withFeather(0.15)
                    .withDivider(width: 0.03, color: [1, 1, 1, 0.8])), 0.004),
                ("blend", GradeChain().withWipe(.blend(0.35)), 0.003),
                ("difference", GradeChain().withWipe(.difference(2)), 0.003),
            ]
            for (label, chain, tolerance) in chains {
                let reference = try evaluateChain(primary: a, secondary: chain.usesSecondary ? b : nil, chain: chain)
                let report = try runner.encode(primary: .texture2D(primary),
                                               secondary: chain.usesSecondary ? .texture2D(secondary) : nil,
                                               chain: chain, output: GradeOutput(output))
                #expect(report.passesExecuted == chain.totalGPUPasses)
                #expect(report.poolStats.inUseBytes == 0)
                try close(runner.readback(output), reference, tolerance, label)
            }
            #expect(runner.cachedLUTCount == 1)
        }
    }

    @Test func stageOrderUniformUpdatesAndPoolReuse() throws {
        try withRunner(.init()) { runner, _ in
            let a = try runner.upload(.solid(width: 16, height: 16, rgba: [0.25, 0.4, 0.6, 1]))
            let b = try runner.upload(.solid(width: 16, height: 16, rgba: [0.8, 0.2, 0.1, 1]))
            let out = try runner.makeTarget(width: 16, height: 16)
            func run(_ chain: GradeChain) throws -> GradePassReport {
                try runner.encode(primary: .texture2D(a), secondary: chain.usesSecondary ? .texture2D(b) : nil,
                                  chain: chain, output: GradeOutput(out))
            }
            let identity = try run(GradeChain())
            #expect(identity.bypassed && identity.passesExecuted == 1 && identity.poolStats.allocations == 0)
            func chain(_ exposure: Float, _ pos: Float) -> GradeChain {
                GradeChain().withPrimary(.identity.withExposure(exposure)).withCDL(.identity.withOffset([0.05, 0, 0]))
                    .withBlur(.init(radius: 1)).withWipe(.vertical(pos))
            }
            let initial = try run(chain(0.5, 0.5))
            #expect(initial.poolStats.allocations == 2)
            for frame in 1...5 {
                let r = try run(chain(0.2 * Float(frame), 0.15 * Float(frame)))
                #expect(r.pipelineStats.compiles == initial.pipelineStats.compiles)
                #expect(r.poolStats.allocations == 2)
                #expect(r.poolStats.cacheHits >= UInt64(frame * 2))
            }
            let p = PrimaryGrade(exposure: 1), c = ASCCDL(offset: [0.2, 0.2, 0.2])
            _ = try run(GradeChain().withPrimary(p).withCDL(c))
            let ab = try runner.readback(out).pixel(x: 4, y: 4)
            _ = try run(GradeChain().withCDL(c).withPrimary(p))
            let ba = try runner.readback(out).pixel(x: 4, y: 4)
            #expect(abs(ab.x - 0.7) < 0.003 && abs(ba.x - 0.9) < 0.003)
            runner.setPoolBudgetBytes(16 * 16 * 8)
            #expect(throws: GradeError.poolBudgetExceeded(required: 4096, budget: 2048)) {
                try run(chain(1, 0.5))
            }
            #expect(runner.poolStats.inUseBytes == 0)
            runner.clearPool()
            #expect(runner.poolStats.allocatedBytes == 0)
        }
    }

    @Test func customWGSLUsesUniformsAndCachesVariants() throws {
        try withRunner(.init()) { runner, _ in
            let a = try runner.upload(.solid(width: 8, height: 8, rgba: [0.25, 0.5, 0.75, 1]))
            let out = try runner.makeTarget(width: 8, height: 8)
            let shader = """
            fn grade_custom(
                primary: vec4<f32>, _secondary: vec4<f32>, _uv: vec2<f32>, params: array<vec4<f32>, 4>,
            ) -> vec4<f32> {
                return vec4<f32>(primary.rgb * SCALE + params[0].rgb, primary.a);
            }
            """
            func run(_ scale: String, _ offset: Float, _ reference: Float) throws -> PipelineCacheStats {
                let stage = CustomPass(shader).withDefine("SCALE", scale).withParams([[offset, 0, 0, 0]])
                let r = try runner.encode(primary: .texture2D(a), chain: GradeChain().withCustom(stage),
                                          output: GradeOutput(out))
                let sample = try runner.readback(out).pixel(x: 2, y: 2)
                #expect(abs(sample.x - reference) < 0.003)
                return r.pipelineStats
            }
            let s1 = try run("2.0", 0.1, 0.6)
            let s2 = try run("2.0", 0.25, 0.75)
            let s3 = try run("0.5", 0, 0.125)
            #expect(s2.compiles == s1.compiles && s2.hits >= 1)
            #expect(s3.compiles == s1.compiles + 1)
            #expect(throws: GradeError.self) { try run("2.0; discard", 1, 0) }
            #expect(runner.pipelineStats == s3)
        }
    }

    @Test func singleTurnNV12AndRGBA8Intermediates() throws {
        try withRunner(.init(intermediateFormat: .rgba8Unorm, lutFormat: .rgba8Unorm)) { runner, importer in
            let surface = NativeSurface()
            let picture = try ByteFrame(width: 8, height: 8, format: .nv12Video, color: .init(),
                                        planes: [Data(repeating: 126, count: 64), Data(repeating: 128, count: 32)])
            let out = try runner.makeTarget(width: 8, height: 8, format: .rgba16Float)
            let chain = GradeChain().withPrimary(.identity.withExposure(0.5)).withCDL(.identity.withSlope([1.1, 1, 0.9]))
            let empty = try runner.runExternalSingleTurn(importer: importer, primary: surface, chain: chain,
                                                         output: GradeOutput(out))
            #expect(empty == nil)
            try surface.pushBytes(picture, frameId: 1)
            let result = try runner.runExternalSingleTurn(importer: importer, primary: surface, chain: chain,
                                                          output: GradeOutput(out))
            let report = try #require(result)
            #expect(!report.bypassed && report.passesExecuted == 3)
            #expect(report.intermediateFormat == .rgba8Unorm)
            #expect(!importer.hasPendingSubmit)
            let px = try runner.readback(out).pixel(x: 4, y: 4)
            #expect(px.x > px.y && px.y > px.z)
        }
    }

    @Test func importedAndExternalFramesHonorOrientationRangeAndSecondary() throws {
        try withRunner { runner, importer in
            let src = NativeSurface()
            let ref = NativeSurface()
            let packed = try ByteFrame(width: 2, height: 2, format: .bgra, color: .init(), planes: [
                Data([0, 0, 255, 255, 0, 255, 0, 255, 255, 0, 0, 255, 255, 255, 255, 255]),
            ])
            let rotate = Orient(m00: 0, m01: 1, m10: -1, m11: 0)
            try src.pushBytesOriented(packed, orient: rotate, frameId: 1)
            let neutral = try ByteFrame(width: 2, height: 2, format: .rgba, color: .init(),
                                        planes: [Data(repeating: 255, count: 16)])
            try ref.pushBytes(neutral, frameId: 1)
            let out = try runner.makeTarget(width: 2, height: 2)
            let ext = try #require(try importer.importExternal(src))
            let external = GradeInput.rawExternal(texture: ext.externalTexture, size: out.size)
            let result = try runner.encode(primary: external, chain: GradeChain(), output: GradeOutput(out))
            #expect(result.bypassed && result.passesExecuted == 1)
            let expected = try RGBAImageF32(width: 2, height: 2,
                                             pixels: [[0, 0, 1, 1], [1, 0, 0, 1], [1, 1, 1, 1], [0, 1, 0, 1]])
            try close(runner.readback(out), expected, 0.002, "external BGRA")
            ext.destroy()
            #expect(throws: GradeError.self) {
                try runner.encode(primary: external, chain: GradeChain(), output: GradeOutput(out))
            }
            let image = try #require(try importer.import(src))
            let direct = try runner.encode(primary: .imported(image), chain: GradeChain(), output: GradeOutput(out))
            #expect(direct.bypassed)
            try close(runner.readback(out), expected, 0.002, "imported BGRA")
            let mix = GradeChain().withWipe(.blend(0.25))
            #expect(throws: GradeError.missingSecondaryInput) {
                try runner.encode(primary: .imported(image), chain: mix, output: GradeOutput(out))
            }
            let blended = try runner.runExternalSingleTurn(importer: importer, primary: src, secondary: ref,
                                                           chain: mix, output: GradeOutput(out))
            #expect(blended?.passesExecuted == 3)
            let white = try RGBAImageF32.solid(width: 2, height: 2, rgba: .one)
            let cpu = try evaluateChain(primary: expected, secondary: white, chain: mix)
            try close(runner.readback(out), cpu, 0.002, "second ingest")
        }
    }

    @Test func p010PackedSamplesAndHDRFallback() throws {
        try withRunner { runner, importer in
            let src = NativeSurface()
            let out = try runner.makeTarget(width: 2, height: 2)
            func words(_ samples: [UInt16]) -> Data {
                samples.map { $0.littleEndian }.withUnsafeBytes { Data($0) }
            }
            for (i, transfer) in [SurfaceTransfer.srgb, .bt709, .hlg, .pq].enumerated() {
                let color = SurfaceColorInfo(matrix: .bt2020, transfer: transfer, gamut: .bt2020)
                let y: UInt16 = 500 << 6, cb: UInt16 = 545 << 6, cr: UInt16 = 482 << 6
                let frame = try ByteFrame(width: 2, height: 2, format: .p010Video, color: color,
                                          planes: [words([y, y, y, y]), words([cb, cr])])
                try src.pushBytes(frame, frameId: UInt64(i + 1))
                let report = try runner.runExternalSingleTurn(importer: importer, primary: src, chain: GradeChain(),
                                                              output: GradeOutput(out))
                #expect(report?.bypassed == true)
                let rgb = ByteFrame.p010Reference(y: y, cb: cb, cr: cr, format: .p010Video, color: color)
                let cpu = try RGBAImageF32.solid(width: 2, height: 2, rgba: SIMD4(rgb, 1))
                try close(runner.readback(out), cpu, 0.005, "P010 \(transfer)")
            }
        }
    }

    @Test func customWGSLWithHelpersSecondaryAndSampling() throws {
        try withRunner { runner, _ in
            let a = try runner.upload(.solid(width: 8, height: 8, rgba: [0.3, 0.25, 0.5, 1]))
            let b = try runner.upload(.solid(width: 8, height: 8, rgba: [0.7, 0.75, 1, 1]))
            let out = try runner.makeTarget(width: 8, height: 8)
            let shader = """
            fn combine(x: vec4f, y: vec4f, scale: f32) -> vec4f {
                return mix(x, y, scale);
            }
            fn grade_custom(a: vec4f, b: vec4f, uv: vec2f, params: array<vec4f,4>) -> vec4f {
                let source = textureSampleLevel(t_a, s_lin, uv, 0.0);
                let color = combine(source, b, params[0].x);
                return vec4f(color.rgb, a.a);
            }
            """
            let pass = CustomPass(shader).withParams([[0.5, 0, 0, 0]]).withUsesSecondary(true)
            try runner.encode(primary: .texture2D(a), secondary: .texture2D(b),
                              chain: GradeChain().withCustom(pass), output: GradeOutput(out))
            let expected = try RGBAImageF32.solid(width: 8, height: 8, rgba: [0.5, 0.5, 0.75, 1])
            try close(runner.readback(out), expected, 0.002, "custom sample")
        }
    }
}
#endif
