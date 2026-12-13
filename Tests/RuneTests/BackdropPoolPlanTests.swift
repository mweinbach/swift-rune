// crates/rune/src/render/backdrop_tests.rs
import Testing
@testable import Rune
#if canImport(Metal) && canImport(QuartzCore)
import Metal
#endif

@Suite("Backdrop allocation and retirement")
struct BackdropPoolPlanTests {
    private let viewport = SIMD2<UInt32>(1024, 768)
    private let region = SIMD4<Float>(460, 680, 100, 60)
    private var begin: RenderInstance { .beginLayer(bounds: region, clip: NO_CLIP, spec: .init(opacity: 0.8)) }
    private var blur: RenderInstance {
        .init(rect: [480, 700, 32, 16], fill: [0, 0, 0, 1], params: [2, KIND_BACKDROP_BLUR, 0, 1])
    }
    private var hook: RenderInstance {
        .init(rect: [0, 0, 32, 32], fill: [0, 0, 0, 1], params: [1, KIND_EFFECT, 0, 1])
    }

    private func plan(_ items: [RenderInstance], prior: SIMD2<UInt32>? = nil,
                      _ disposition: LayerDisposition? = nil) -> BackdropPoolPlan {
        BackdropPoolPlan(instances: items, viewport: viewport, retaining: prior) { _ in disposition }
    }

    @Test func rootAndVisibleLayerPoolOneCopyPerFormat() {
        let visible = LayerDisposition.render(rect: region, cache: nil)
        let layers = plan([begin, blur, .endLayer()], visible)
        #expect(layers.blur && layers.isolated && !layers.root)
        #expect(layers.formats(primary: 1, layer: 2, explicit: [3]) == [2])
        let root = plan([begin, .endLayer(), blur], visible)
        #expect(root.formats(primary: 1, layer: 2, explicit: []) == [1])
        #expect(root.formats(primary: 1, layer: 2, explicit: [2, 3]) == [1, 2, 3])
        let both = plan([blur, begin, blur, .endLayer()], visible)
        #expect(both.formats(primary: 1, layer: 2, explicit: []) == [1, 2])
        #expect(both.formats(primary: 1, layer: 1, explicit: []) == [1])
        #expect(both.formats(primary: 1, layer: 2, explicit: [2]) == [1, 2])
        let flattened = plan([begin, blur, .endLayer()], .inline)
        #expect(flattened.root && !flattened.isolated)
    }

    @Test func hiddenAndRetainedScopesDoNotPolluteTheRoot() {
        for disposition: LayerDisposition in [.skip, .cached(rect: region, cache: (37, 81))] {
            let hidden = plan([begin, begin, hook, blur, .endLayer(), .endLayer()], disposition)
            #expect(!hidden.used && !hidden.blur && hidden.window == nil)
            let root = plan([begin, hook, .endLayer(), blur], disposition)
            #expect(root.root && !root.isolated)
            #expect(root.window?.size == [64, 64])
        }
        var outside = blur
        outside.rect = [2000, 1200, 100, 200]
        var invisible = blur
        invisible.fill.w = 0
        var ordinary = hook
        ordinary.params.x = 0
        #expect(!plan([ordinary, outside, invisible]).used)
    }

    @Test func croppedCopiesShrinkButNearbySizesReuseTheTexture() {
        let tiny = plan([blur], prior: viewport)
        #expect(tiny.window == BackdropCopyWindow(origin: [472, 692], size: [64, 64]))
        let warm = plan([blur], prior: [128, 128])
        #expect(warm.window?.size == [128, 128])
        #expect(plan([blur], prior: [129, 128]).window == tiny.window)
        var shifted = blur
        shifted.rect.x -= 65.5
        #expect(plan([blur, shifted]).window == BackdropCopyWindow(origin: [406, 692], size: [128, 64]))
        #expect(plan([blur, hook]).window == BackdropCopyWindow(size: viewport))
    }

    @Test func idleRetentionIsMeasuredFromTheLastUse() {
        var state = BackdropRetention()
        func release(_ used: Bool) -> Bool { state.shouldRelease(used: used) }
        for _ in 1..<60 { #expect(!release(false)) }
        #expect(!release(true))
        for _ in 1..<60 { #expect(!release(false)) }
        #expect(release(false))
    }

    #if canImport(Metal) && canImport(QuartzCore)
    @Test func activeLayerSeedsAdditionalFormatsAndCooldownDoesNot() throws {
        let renderer = try MetalRenderer()
        renderer.setFormat(.bgra8Unorm_srgb)
        renderer.setLayerPrecision(.highPrecision)
        func prepare(_ items: [RenderInstance]) throws {
            let f = RenderFrame(width: 1024, height: 768, srgbBlend: false, instances: items)
            try renderer.prepare(frame: f, viewport: (1024, 768)).get()
        }
        try prepare([hook])
        let large = try #require(renderer.backdropTextures.first)
        #expect(large.width == 1024 && large.height == 768)
        try prepare([begin, blur, .endLayer()])
        let active = try #require(renderer.backdropTextures.first { $0.pixelFormat == .rgba16Float })
        #expect(active.width == 64 && active.height == 64)
        renderer.addFormat(.rgba8Unorm)
        let seeded = try #require(renderer.backdropTextures.first { $0.pixelFormat == .rgba8Unorm })
        #expect(seeded.width == active.width && seeded.height == active.height)
        renderer.trimUnused()
        #expect(!renderer.backdropTextures.contains { $0 === large })
        try prepare([])
        let count = renderer.backdropTextures.count
        renderer.addFormat(.bgra8Unorm)
        #expect(renderer.backdropTextures.count == count)
        for _ in 1..<60 { try prepare([]) }
        #expect(renderer.backdropTextures.isEmpty)
    }
    #endif
}
