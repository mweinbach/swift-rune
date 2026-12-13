import Testing
@testable import Rune

@Suite("Layer working color and precision")
struct LayerPrecisionTests {
    @Test func alignedAndMismatchedSDRFormatsKeepTheRequestedTransfer() {
        typealias F = GpuTextureFormat
        for high in [F.rgba16Float, F.rgba32Float, F.rgb10a2Unorm] {
            #expect(LayerPolicy.format(for: high, srgbBlend: false) == .rgba16Float)
            #expect(LayerPolicy.format(for: high, srgbBlend: true) == .rgba16Float)
        }
        for (surface, gamma, wanted): (F, Bool, F) in [
            (.bgra8Unorm, true, .bgra8Unorm), (.rgba8Unorm, true, .rgba8Unorm),
            (.bgra8UnormSrgb, false, .bgra8UnormSrgb), (.rgba8UnormSrgb, false, .rgba8UnormSrgb),
            (.bgra8UnormSrgb, true, .rgba8Unorm), (.rgba8UnormSrgb, true, .rgba8Unorm),
            (.bgra8Unorm, false, .rgba8UnormSrgb), (.rgba8Unorm, false, .rgba8UnormSrgb),
        ] {
            let storage = LayerPolicy.format(for: surface, srgbBlend: gamma)
            #expect(storage == wanted && storage.blockCopySize(aspect: .all) == 4)
        }
        let bucket = LayerPlannerConstants.bucketOf(SIMD4(0, 0, 2780, 1439)).bucket
        #expect(bucket == SIMD2(2816, 1472))
        #expect(LayerHeld(size: bucket, bpp: 4).bytes == 16_580_608)
        #expect(LayerHeld(size: bucket, bpp: 8).bytes == 33_161_216)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test @MainActor func storedGreyIsDecodedOnceAcrossLayerAndRoot() throws {
        let renderer = try OffscreenGPURenderer()
        #expect(renderer.layerPrecision == .highPrecision)
        #expect(renderer.layerFormat == .rgba16Float)
        #expect(renderer.layerCacheBudget == 32 << 20)
        try renderer.setLayerPrecision(.matchSurface)
        let rect = SIMD4<Float>(4, 4, 24, 8)
        for gamma in [true, false, true] {
            let frame = RenderFrame(width: 32, height: 16, srgbBlend: gamma, clearColor: SIMD4(0, 0, 0, 1), instances: [
                .beginLayer(bounds: rect, clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)),
                RenderInstance(rect: rect, fill: SIMD4(0.5, 0.5, 0.5, 1), clip: NO_CLIP),
                .endLayer(),
            ])
            let output = try renderer.renderOffscreen(frame)
            let center = output.pixel(x: 16, y: 8)
            let expected = gamma ? 64 : 137
            #expect(abs(Int(center.x) - expected) <= 1)
            #expect(center.x == center.y && center.y == center.z && center.w == 255)
            #expect(renderer.layerCacheBudget == 16 << 20)
            #expect(renderer.layerStats().bytes == 64 * 64 * 4)
            #if canImport(Metal)
            #expect(renderer.layerFormat == (gamma ? .bgra8Unorm : .bgra8UnormSrgb))
            #else
            #expect(renderer.layerFormat == (gamma ? .rgba8Unorm : .rgba8UnormSrgb))
            #endif
        }
    }

    @Test @MainActor func switchingPrecisionRetiresResidentsBeforeRuntimePaint() throws {
        let renderer = try OffscreenGPURenderer()
        let rt = Runtime<Void>(state: (), viewport: Vec2(36, 36), pixelScale: 1) { _, _ in
            el().size(36, 36).child(el().size(32, 32).cache().bg(Color(r: 1, g: 0, b: 0, a: 1)))
        }
        rt.srgbBlend = false
        for (i, precision) in [LayerPrecision.highPrecision, .matchSurface, .highPrecision, .matchSurface].enumerated() {
            let now = Double(i)
            try renderer.setLayerPrecision(precision)
            #expect(rt.residentCacheTracker.isEmpty)
            rt.invalidate(at: now)
            let cold = try renderer.frame(rt, at: now)
            #expect(cold.elidedLayers.isEmpty)
            let pixel = try renderer.renderOffscreen(cold).pixel(x: 16, y: 16)
            #expect(pixel == SIMD4<UInt8>(255, 0, 0, 255))
            #expect(renderer.layerCacheBudget == (precision == .highPrecision ? 32 : 16) << 20)
            #expect(rt.residentCacheTracker.count == 1)
            rt.invalidate(at: now + 0.1)
            let warm = try renderer.frame(rt, at: now + 0.1)
            #expect(warm.elidedLayers.count == 1)
            let kept = try renderer.renderOffscreen(warm).pixel(x: 16, y: 16)
            #expect(kept == pixel)
        }
        try renderer.setLayerCacheBudget(7 << 20)
        try renderer.setLayerPrecision(.highPrecision)
        #expect(renderer.layerCacheBudget == 7 << 20)
        try renderer.setLayerPrecision(.matchSurface)
        #expect(renderer.layerCacheBudget == 7 << 20)
        #expect(rt.residentCacheTracker.isEmpty)
    }

    @Test @MainActor func cachedTargetCapAlsoAppliesWithAnOversizedBudget() throws {
        let renderer = try OffscreenGPURenderer()
        try renderer.setLayerPrecision(.matchSurface)
        try renderer.setLayerCacheBudget(64 << 20)
        var items: [RenderInstance] = []
        for i in 0..<2048 {
            let bounds = SIMD4<Float>(Float(i % 64) * 4, Float(i / 64) * 4, 32, 32)
            var scope = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP)
            scope.params.w = 1
            scope.radii = packU64ToFloat4(UInt64(i + 1))
            scope.uv = packU64ToFloat4(1)
            items += [scope, RenderInstance(rect: bounds, fill: SIMD4(0.2, 0.6, 0.9, 1)), .endLayer()]
        }
        let output = try renderer.renderOffscreen(RenderFrame(width: 256, height: 256, clearColor: .zero, instances: items))
        #expect(output.pixel(x: 200, y: 144).w == 255)
        #expect(renderer.layerStats().cachedLayers == MAX_RETAINED_TARGETS)
    }

    @Test @MainActor func aLargeLiveLayerBurstStaysWithinTheTextureLimit() throws {
        let renderer = try OffscreenGPURenderer()
        try renderer.setLayerPrecision(.matchSurface)
        var items: [RenderInstance] = []
        for i in 0..<1280 {
            let bounds = SIMD4<Float>(Float(i % 40) * 8, Float(i / 40) * 8, 8, 8)
            items += [
                .beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)),
                RenderInstance(rect: bounds, fill: SIMD4(0, 1, 0, 1)), .endLayer(),
            ]
        }
        let output = try renderer.renderOffscreen(RenderFrame(width: 320, height: 256, clearColor: .zero, instances: items))
        #expect(abs(Int(output.pixel(x: 316, y: 252).w) - 128) <= 1)
        #expect(renderer.layerStats().extraPasses == 1280)
    }

    @Test @MainActor func activeBlurAndBackdropSurviveStorageChanges() throws {
        let renderer = try OffscreenGPURenderer()
        let rect = SIMD4<Float>(4, 4, 24, 8)
        for precision in [LayerPrecision.matchSurface, .highPrecision, .matchSurface] {
            try renderer.setLayerPrecision(precision)
            for gamma in [true, false] {
                let frame = RenderFrame(width: 32, height: 16, srgbBlend: gamma, clearColor: SIMD4(0.2, 0.4, 0.6, 1),
                    instances: [
                        .beginLayer(bounds: rect, clip: NO_CLIP, spec: LayerSpec(opacity: 0.5, blur: 2)),
                        RenderInstance(rect: SIMD4(6, 6, 20, 4), fill: SIMD4(repeating: 1), clip: NO_CLIP),
                        .endLayer(),
                        RenderInstance(rect: SIMD4(0, 0, 32, 16), fill: SIMD4(0, 0, 0, 1),
                                       params: SIMD4(4, KIND_BACKDROP_BLUR, 0, 1), clip: NO_CLIP),
                    ])
                let output = try renderer.renderOffscreen(frame)
                let center = output.pixel(x: 16, y: 8)
                #expect(center.w == 255 && center.x > output.pixel(x: 0, y: 0).x)
                #expect(center.z > center.y && center.y > center.x)
            }
        }
    }

    @Test @MainActor func unbalancedMarkersKeepOnlyTheDrawsOutsideOpenGroups() throws {
        let renderer = try OffscreenGPURenderer()
        let red = RenderInstance(rect: SIMD4(0, 0, 16, 16), fill: SIMD4(1, 0, 0, 1), clip: NO_CLIP)
        let blue = RenderInstance(rect: SIMD4(32, 16, 16, 16), fill: SIMD4(0, 0, 1, 1), clip: NO_CLIP)
        let half = RenderInstance.beginLayer(bounds: SIMD4(0, 0, 64, 32), clip: NO_CLIP,
                                              spec: LayerSpec(opacity: 0.5))
        let end = RenderInstance.endLayer()
        func draw(_ instances: [RenderInstance]) throws -> SIMD4<UInt8> {
            let frame = RenderFrame(width: 64, height: 32, srgbBlend: true, instances: instances)
            let output = try renderer.renderOffscreen(frame)
            #expect(output.pixel(x: 4, y: 4) == SIMD4(255, 0, 0, 255))
            return output.pixel(x: 40, y: 20)
        }
        let black = SIMD4<UInt8>(0, 0, 0, 255)
        let first = try draw([red, half, blue])
        #expect(first == black)
        let nested = try draw([red, half, half, blue, end])
        #expect(nested == black)
        let stray = try draw([end, red, end, blue])
        #expect(stray == SIMD4(0, 0, 255, 255))
        let restored = try draw([red, half, blue, end])
        #expect(abs(Int(restored.z) - 128) <= 1 && restored.w == 255)
    }

    @Test @MainActor func integralRootScissorsAvoidIsolationAndKeepTheExactEdges() throws {
        let renderer = try OffscreenGPURenderer()
        let rect = SIMD4<Float>(0, 0, 64, 32)
        let frame = RenderFrame(width: 64, height: 32, srgbBlend: true, clearColor: .zero, instances: [
            .beginLayer(bounds: rect, clip: SIMD4(4, 5, 50, 30)),
            RenderInstance(rect: rect, fill: SIMD4(repeating: 1), clip: NO_CLIP), .endLayer(),
        ])
        let output = try renderer.renderOffscreen(frame)
        #expect(output.pixel(x: 3, y: 6) == .zero)
        #expect(output.pixel(x: 4, y: 4) == .zero)
        #expect(output.pixel(x: 4, y: 5) == SIMD4(repeating: 255))
        #expect(output.pixel(x: 49, y: 29) == SIMD4(repeating: 255))
        #expect(output.pixel(x: 50, y: 29) == .zero)
        #expect(renderer.layerStats().extraPasses == 0 && renderer.layerStats().targets == 0)
    }

    #if canImport(Metal)
    @Test @MainActor func secondaryHdrTargetPromotesMatchedLayers() throws {
        let renderer = try MetalRenderer()
        renderer.setLayerPrecision(.matchSurface)
        renderer.setFormat(.bgra8Unorm)
        #expect(renderer.layerFormat == .bgra8Unorm)
        renderer.setFormat(.rgba8Unorm_srgb)
        #expect(renderer.layerFormat == .rgba8UnormSrgb)
        renderer.addFormat(.rgb10a2Unorm)
        #expect(renderer.layerFormat == .rgba16Float)
        #expect(renderer.layerCacheBudget == 32 << 20)
        renderer.setFormat(.bgra8Unorm)
        #expect(renderer.layerFormat == .rgba16Float)
    }
    #endif
    #endif
}
