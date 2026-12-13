import RuneRef
import Testing
@testable import Rune

@Suite("Cleared full-target ground")
struct GroundFillTests {
    private let extent = SIMD2<UInt32>(320, 240)
    private let color = SIMD4<Float>(0.2, 0.3, 0.4, 1)

    private var rect: RenderInstance {
        RenderInstance(rect: SIMD4(0, 0, 320, 240), fill: color, params: SIMD4(0, KIND_RECT, 0, 1))
    }

    @Test func acceptsOverscanSoftEdgesExactClipAndExtendedLinearColors() {
        for gamma in [true, false] {
            var instance = rect
            let expected = GroundFill(fill: color, viewport: extent, srgbBlend: gamma)
            #expect(groundOf(instance, viewport: extent, srgbBlend: gamma) == expected)
            instance.clip = instance.rect
            instance.rect = SIMD4(-8, -4, 336, 248)
            instance.params.z = 0.5
            #expect(groundOf(instance, viewport: extent, srgbBlend: gamma) == expected)
            instance.fill = SIMD4(1.22, -0.04, 0.85, 1)
            #expect(groundOf(instance, viewport: extent, srgbBlend: gamma)?.fill == instance.fill)
            instance.rect = SIMD4(0, 0, 1, 1)
            #expect(groundOf(instance, viewport: SIMD2(1, 1), srgbBlend: gamma) != nil)
        }
    }

    @Test func rejectsNonPlainPixelsAndPartialCoverage() {
        #expect(groundOf(nil, viewport: extent, srgbBlend: true) == nil)
        #expect(groundOf(rect, viewport: SIMD2(320, 0), srgbBlend: true) == nil)
        #expect(groundOf(rect, viewport: SIMD2(0, 240), srgbBlend: true) == nil)
        func reject(_ edit: (inout RenderInstance) -> Void) {
            var i = rect
            edit(&i)
            #expect(groundOf(i, viewport: extent, srgbBlend: true) == nil)
        }
        for kind in (1...15).map(Float.init) + [Float.nan, -1] { reject { $0.params.y = kind } }
        for b: Float in [0.5, 2, -1, .nan] { reject { $0.params.x = b } }
        for soft: Float in [0.51, 2, -0.5, -10, .nan, .infinity] { reject { $0.params.z = soft } }
        for lane in 0..<4 {
            for radius: Float in [1, 12, -8, .nan] { reject { $0.radii[lane] = radius } }
            reject { $0.uv[lane] = 0.01 }
            reject { $0.fade[lane] = 1 }
            for invalid: Float in [.infinity, -.infinity, .nan] {
                reject { $0.fill[lane] = invalid }
                reject { $0.rect[lane] = invalid }
                reject { $0.clip[lane] = invalid }
            }
            reject { $0.rect[lane] += lane < 2 ? 0.25 : -0.25 }
            reject { $0.clip = $0.rect; $0.clip[lane] += lane < 2 ? 0.1 : -0.1 }
        }
        for alpha: Float in [0, 0.999, 1.01, .nan] { reject { $0.fill.w = alpha } }
        reject { $0.rect = SIMD4(-2_000_000, 0, 3_000_000, 240) }
        reject { $0.rect = SIMD4(0, 0, 0, -10) }
        // Float bounds round to the full width, but the shader still sees
        // a distance of -0.4999847 at the rightmost pixel.
        var edge = rect
        edge.rect = SIMD4(-0.0001, 0, 320.0001, 240)
        #expect(edge.rect.x + edge.rect.z == 320)
        #expect(groundOf(edge, viewport: extent, srgbBlend: false) == nil)
    }

    private func target(_ format: GpuTextureFormat) -> PassTarget {
        PassTarget(rendererFormat: format, passFormat: format, texFormat: format,
                   viewport: extent, texSize: extent, plainTex: true)
    }

    @Test func requiresTransferAndExactPreparedTarget() throws {
        let clear = SIMD4<Double>(color)
        for gamma in [true, false] {
            let format: GpuTextureFormat = gamma ? .bgra8Unorm : .bgra8UnormSrgb
            let good = target(format)
            let ground = try #require(groundOf(rect, viewport: extent, srgbBlend: gamma))
            func draw(_ pass: PassTarget, _ range: Range<Int> = 0..<9, surfaces: Bool = false,
                      vs: Bool = true, color: SIMD4<Double>? = clear, srgb: Bool? = nil) -> Range<Int> {
                clearedGroundRange(ground, srgbBlend: srgb ?? gamma, target: pass, hasActiveSurfaces: surfaces,
                                   vertexEntryIsVS: vs, clear: color, range: range)
            }
            #expect(draw(good) == 1..<9)
            #expect(draw(good, 0..<1) == 1..<1)
            #expect(draw(good, 0..<0) == 0..<0)
            #expect(draw(good, 2..<6) == 2..<6)
            #expect(draw(good, surfaces: true) == 0..<9)
            #expect(draw(good, vs: false) == 0..<9)
            #expect(draw(good, color: nil) == 0..<9)
            #expect(draw(good, srgb: !gamma) == 0..<9)
            #expect(clearedGroundRange(nil, srgbBlend: gamma, target: good, hasActiveSurfaces: false,
                                       vertexEntryIsVS: true, clear: clear, range: 0..<9) == 0..<9)
            for lane in 0..<4 {
                var close = clear
                close[lane] = close[lane].nextUp
                #expect(draw(good, color: close) == 0..<9)
            }
            for format: GpuTextureFormat in [.bgra8Unorm, .rgba8Unorm, .bgra8UnormSrgb, .rgba8UnormSrgb,
                                              .rgba16Float, .rgb10a2Unorm, .r8Unorm, .depth32Float] {
                let allowed: Bool
                switch format {
                case .bgra8Unorm, .rgba8Unorm: allowed = gamma
                case .bgra8UnormSrgb, .rgba8UnormSrgb, .rgba16Float, .rgb10a2Unorm: allowed = !gamma
                default: allowed = false
                }
                #expect(draw(target(format)).lowerBound == (allowed ? 1 : 0))
                if format != good.passFormat {
                    var mismatch = good
                    mismatch.passFormat = format
                    #expect(draw(mismatch) == 0..<9)
                    mismatch = good
                    mismatch.texFormat = format
                    #expect(draw(mismatch) == 0..<9)
                    mismatch = good
                    mismatch.rendererFormat = format
                    #expect(draw(mismatch) == 0..<9)
                }
            }
            var mismatch = good
            mismatch.plainTex = false
            #expect(draw(mismatch) == 0..<9)
            mismatch = good
            mismatch.texSize.x += 1
            #expect(draw(mismatch) == 0..<9)
            mismatch.viewport = mismatch.texSize
            #expect(draw(mismatch) == 0..<9)
        }
    }

    @Test func distinguishesNegativeZeroAndNonfiniteChannels() {
        let fill = SIMD4<Float>(0, 0, 0, 1)
        #expect(!clearMatchesGround(SIMD4(-0.0, 0, 0, 1), ground: fill))
        for v: Float in [.infinity, -.infinity, .nan] {
            #expect(!clearMatchesGround(SIMD4(Double(v), 0, 0, 1), ground: SIMD4(v, 0, 0, 1)))
        }
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    @MainActor @Test(arguments: [true, false])
    func readbackKeepsTheClearAndAllFollowingInstances(_ gamma: Bool) throws {
        let gpu = try OffscreenGPURenderer()
        gpu.setGlyphPackTelemetry(true)
        var frame = RenderFrame(width: 320, height: 240, srgbBlend: gamma, clearColor: color, instances: [rect])
        let clearOnly = try gpu.renderOffscreen(frame)
        #expect(gpu.takeGlyphPackStats().emittedInstances == 0)
        let patch = RenderInstance(rect: SIMD4(20, 30, 10, 12), fill: SIMD4(0, 1, 0, 1))
        // Require a fresh whole pass here. A retained damage redraw
        // loads old contents and must keep slot zero in its clipped range.
        gpu.releaseDamageCopy()
        frame.instances.append(patch)
        let both = try gpu.renderOffscreen(frame)
        let emitted = gpu.takeGlyphPackStats().emittedInstances
        #expect(emitted == 1)
        #expect(clearOnly.pixel(x: 3, y: 3) == both.pixel(x: 3, y: 3))
        #expect(both.pixel(x: 23, y: 35) == SIMD4(0, 255, 0, 255))
        frame.clearColor = .zero
        let explicit = try gpu.renderOffscreen(frame)
        #expect(gpu.takeGlyphPackStats().emittedInstances == 2)
        #expect(explicit.rgba == both.rgba)
        frame.clearColor = color
        _ = try gpu.renderOffscreen(frame)
        frame.instances.removeLast()
        let erased = try gpu.renderOffscreen(frame)
        #expect(erased.rgba == clearOnly.rgba)
    }

    @MainActor @Test func retainedPrefixRespectsMutableChromeAtSlotZero() throws {
        let gpu = try OffscreenGPURenderer()
        #if canImport(Metal)
        let driver = gpu.metal
        #else
        let driver = gpu.gl
        #endif
        let child = RenderInstance(rect: SIMD4(2, 0, 20, 80), fill: SIMD4(0, 0, 1, 1))
        let frame = RenderFrame(width: 320, height: 240, srgbBlend: true, clearColor: color, instances: [rect, child])
        var plan = PosePlan(encodedFrameId: 51, layerId: 7, contentKey: 16,
                            prefixEnd: 1, retainedStart: 1, retainedEnd: 2, totalInstances: 2,
                            projection: SIMD4(4, 5, 0, 0), scissorPx: SIMD4(0, 0, 320, 240))
        driver.stagePoseArm(PoseArmInput(frame: frame, plan: plan))
        let armed = try gpu.renderOffscreen(frame)
        #expect(driver.isPoseArmed())
        var replacement = rect
        replacement.fill = SIMD4(1, 0, 0, 1)
        plan.chrome = [PoseChromeQuad(slot: 0, instance: replacement)]
        plan.chromeCount = 1
        driver.stagePoseOp(.poseOnly(plan))
        let patched = try gpu.renderOffscreen(frame)
        #expect(patched.pixel(x: 80, y: 60) == SIMD4(255, 0, 0, 255))
        #expect(armed.rgba != patched.rgba)
        plan.chromeCount = 0
        driver.stagePoseOp(.poseOnly(plan))
        let unchanged = try gpu.renderOffscreen(frame)
        #expect(driver.lastPoseSubmit() == .projectionOnly)
        #expect(unchanged.rgba == patched.rgba)
    }

    @MainActor @Test func attachmentQuantizationMatchesExplicitGround() throws {
        let gpu = try OffscreenGPURenderer()
        let gammaFills: [SIMD4<Float>] = [
            SIMD4(0, 1, 254, 255) / 255, SIMD4(127.5, 127, 128, 255) / 255,
            SIMD4(127.49, 127.51, 0.51, 255) / 255
        ]
        let linearFills: [SIMD4<Float>] = [
            SIMD4(0, 0.0031308, 0.212, 1), SIMD4(0.216, 0.75, 0.99, 1), SIMD4(0.001, 0.18, 0.92, 1)
        ]
        for (gamma, colors) in [(true, gammaFills), (false, linearFills)] {
            for fill in colors {
                let instance = RenderInstance(rect: SIMD4(0, 0, 32, 24), fill: fill)
                var frame = RenderFrame(width: 32, height: 24, srgbBlend: gamma, clearColor: fill, instances: [instance])
                let cleared = try gpu.renderOffscreen(frame)
                frame.clearColor = .zero
                let full = try gpu.renderOffscreen(frame)
                #expect(cleared.rgba == full.rgba)
            }
        }
    }

    @MainActor @Test func blurAndIsolatedLayersKeepTheirOwnClears() throws {
        let gpu = try OffscreenGPURenderer()
        let blur = RenderInstance(rect: SIMD4(6, 6, 84, 60), params: SIMD4(4, KIND_BACKDROP_BLUR, 0, 0))
        let marker = RenderInstance.beginLayer(bounds: rect.rect, clip: NO_CLIP, spec: LayerSpec(opacity: 0.65))
        let overlay = RenderInstance(rect: SIMD4(0, 0, 64, 32), fill: SIMD4(0, 0, 1, 1))
        for contents in [[rect, overlay, blur], [marker, rect, overlay, .endLayer()]] {
            var frame = RenderFrame(width: 320, height: 240, srgbBlend: true, clearColor: color, instances: contents)
            let result = try gpu.renderOffscreen(frame)
            // An oversized rectangle with rounded corners disables the optimization
            // without changing the output of either pass.
            let redrawn = RenderInstance(rect: SIMD4(-4, -4, 328, 248), radii: .init(repeating: 1), fill: color)
            frame.instances[contents.count == 3 ? 0 : 1] = redrawn
            let reference = try gpu.renderOffscreen(frame)
            #expect(result.rgba == reference.rgba)
        }
    }
    #endif
}
