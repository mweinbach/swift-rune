import Foundation
import Testing
@testable import Rune

@Suite("Browser image preflight and animation limits")
struct BrowserImagePolicyTests {
    private func header(_ width: UInt32, _ height: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82]
        for element in [width, height] {
            withUnsafeBytes(of: element.bigEndian) { bytes += $0 }
        }
        return bytes
    }

    @Test func scaledStillUsesRaisedSourceBudgetWhileAnimationNeedsCanvasBytes() throws {
        let source = header(10_000, 8_000)
        let limits = ImageLimits.new().withMaxSide(100).withMaxSourceSide(10_000)
            .withMaxSourcePixels(80_000_000).withMaxSourceAlloc(1)
        let still = try BrowserRasterPlan(source, maxRasterPx: 100, limits: limits)
        #expect(still.resize == SIMD2(100, 80))
        #expect(!still.animate)
        #expect(throws: ImageLoadError.self) { try BrowserRasterPlan(source, maxRasterPx: nil, limits: limits) }
        #expect(throws: ImageLoadError.self) { try BrowserRasterPlan(source, maxRasterPx: 101, limits: limits) }
        let bounded = limits.withStreamAnimationsOver(500_000)
        let noCanvas = try BrowserRasterPlan(source, maxRasterPx: 100, limits: bounded)
        #expect(!noCanvas.animate)
        let enough = bounded.withMaxSourceAlloc(320_000_000)
        let animation = try BrowserRasterPlan(source, maxRasterPx: 100, limits: enough)
        #expect(animation.animate)
    }

    @Test func imageCachePolicyRespectsFirstFrameAndScaledOptIn() {
        let defaults = ImageLimits.new()
        #expect(WebAnimatedImage.allowBrowserAnimation(maxRasterPx: nil, limits: defaults))
        #expect(!WebAnimatedImage.allowBrowserAnimation(maxRasterPx: 64, limits: defaults))
        let streaming = defaults.withStreamAnimationsOver(10_000)
        #expect(WebAnimatedImage.allowBrowserAnimation(maxRasterPx: 64, limits: streaming))
        let first = streaming.withFirstFrameOnly(true)
        #expect(!WebAnimatedImage.allowBrowserAnimation(maxRasterPx: nil, limits: first))
        #expect(!WebAnimatedImage.allowBrowserAnimation(maxRasterPx: 64, limits: first))
    }

    @Test func browserAnimationEnforcesOutputAndSourceBudgetsIndependently() throws {
        let limits = ImageLimits.new().withMaxSide(8).withMaxPixels(32).withMaxAlloc(128)
            .withMaxSourceSide(128).withMaxSourcePixels(8192).withMaxSourceAlloc(32768)
        var builder = BrowserAnimationBuilder(frameCount: 2, repetitionCount: 1, limits: limits, maxRasterPx: 8)
        let checked = try builder.checkFrame(srcWidth: 128, srcHeight: 64)
        #expect(checked == .continue)
        let stopped = try builder.checkFrame(srcWidth: 127, srcHeight: 64)
        #expect(stopped == .stop)
        for invalid in [limits.withMaxAlloc(127), limits.withMaxSourceAlloc(32767),
                        limits.withMaxPixels(31), limits.withMaxSourcePixels(8191)] {
            var bad = BrowserAnimationBuilder(frameCount: 2, repetitionCount: 1, limits: invalid, maxRasterPx: 8)
            #expect(throws: ImageLoadError.self) { try bad.checkFrame(srcWidth: 128, srcHeight: 64) }
        }
        #expect(WebAnimatedImage.eagerFrameBytes(width: .max, height: .max) == .max)
        #expect(WebAnimatedImage.fitsEagerBudget(frameCount: 2, perFrame: .max, eagerBudget: .max))
        #expect(!WebAnimatedImage.fitsEagerBudget(frameCount: 2, perFrame: .max, eagerBudget: .max - 1))
    }

    @Test func builderStopsAtPosterEvenWhenAnimationFits() throws {
        let pixels: [UInt8] = [12, 34, 56, 255]
        let mips = DecodedImage.generateMipChain(width: 1, height: 1, rgba: Data(pixels))
        var builder = BrowserAnimationBuilder(
            frameCount: 2, repetitionCount: .infinity, limits: .new().withFirstFrameOnly(true)
        )
        #expect(try builder.checkFrame(srcWidth: 1, srcHeight: 1) == .continue)
        #expect(builder.pushFrame(durationUs: 125_000, mips: mips) == .fallBackToStill)
        let poster = try #require(builder.finish())
        #expect(!poster.isAnimated)
        #expect(poster.frameRGBA(0)?.rgba == pixels)
        #expect(poster.frameRGBA(1) == nil)
    }

    @Test func slicedMipsYieldBetweenRowsAndFramesAndMatchEagerFiltering() throws {
        let first = AnimatedImageFrame(width: 31, height: 17,
            rgba: Data((0..<(31 * 17 * 4)).map { UInt8(truncatingIfNeeded: $0) }), durationSeconds: 0.05)
        let next = AnimatedImageFrame(width: 31, height: 17,
            rgba: Data(repeating: 233, count: 31 * 17 * 4), durationSeconds: 0.25)
        let frames = [first, next]
        let work = BrowserMipWork(name: "frames", frames: frames, plays: 4, intrinsicSize: (8, 4))
        var result: DecodedImage?
        var passes = 0
        while result == nil && passes < 100 {
            result = try work.step(budgetPixels: 3)
            passes += 1
        }
        let decoded = try #require(result)
        #expect(passes > 10)
        let eager = DecodedImage(id: "frames", width: 31, height: 17, mips: [], frames: frames,
                                 loopCount: 4, intrinsicSize: (8, 4))
        #expect(decoded == eager)
        #expect(decoded.decodedBytes == eager.decodedBytes)
        let invalid = BrowserMipWork(width: .max, height: 20, bytes: Data())
        #expect(throws: ImageLoadError.self) { try invalid.step() }
    }
}
