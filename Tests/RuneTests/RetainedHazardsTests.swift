import Testing
@testable import Rune

@MainActor
@Suite("Retained redraws intersect transformed scopes and blur sources")
struct RetainedHazardsTests {
    private let blur = RenderInstance(rect: SIMD4(40, 40, 80, 80), fill: SIMD4(0, 0, 0, 1),
                                      params: SIMD4(8, KIND_BACKDROP_BLUR, 0, 1))
    private let layer = RenderInstance(rect: SIMD4(210, 80, 40, 40), fill: SIMD4(0, 0, 0, 0.8),
                                       params: SIMD4(0, KIND_LAYER, 3, 0))
    private let end = RenderInstance(params: SIMD4(0, KIND_LAYER_END, 0, 0))
    private let content = RenderInstance(rect: SIMD4(215, 90, 14, 14), fill: SIMD4(0.2, 0.7, 0.4, 1))

    private func make(_ items: [RenderInstance], srgb: Bool = false) -> RenderFrame {
        var frame = RenderFrame(width: 400, height: 256, srgbBlend: srgb, instances: items)
        frame.glyphPageRevisions = [1]
        frame.imagePageRevisions = [1]
        frame.imageDamage = .none
        frame.instanceStream = InstanceStream(paint: 1, generation: UploadSerial.next(), scaleBits: Float(1).bitPattern,
                                              viewportBits: SIMD2(Float(400).bitPattern, Float(256).bitPattern),
                                              textEmitKey: 0, glyphResets: 0)
        return frame
    }

    private func hazards(_ items: [RenderInstance]) -> DamageHazards {
        let frame = make(items)
        return DamageHazards(frame: frame, packing: BackdropBlurPacking(frame, maxDimension: 8192))
    }

    @Test func hashAndPrefixUseEveryInstanceWord() {
        let items = [content, blur]
        let hash = DamageHazards.hashInstances(items[...])
        #expect(hash != DamageHazards.hashInstances(items[...0]))
        for lane in 0..<32 {
            var changed = items
            changed.withUnsafeMutableBytes { raw in raw.bindMemory(to: UInt32.self)[32 + lane] ^= 1 }
            #expect(hash != DamageHazards.hashInstances(changed[...]))
            #expect(DamageHazards.commonPrefix(items, changed, through: 2) == 1)
        }
        var changed = items
        changed[0].uv.y = -Float.zero
        #expect(DamageHazards.commonPrefix(items, changed, through: 2) == 0)
        #expect(DamageHazards.commonPrefix(items, items, through: 1) == 1)
    }

    @Test func filterDependenciesRespectPainterOrderAndPhysicalEpoch() {
        let h = hazards([content, blur])
        let halo = [SIMD4<Int32>(21, 50, 23, 54)]
        let quad = [SIMD4<Int32>(61, 50, 63, 54)]
        let outside = [SIMD4<Int32>(181, 50, 183, 54)]
        #expect(h.rejection(previous: h, rects: outside, firstChanged: 0) == nil)
        #expect(h.rejection(previous: h, rects: halo, firstChanged: 2) == nil)
        #expect(h.rejection(previous: h, rects: halo, firstChanged: 1) == "backdrop blur")
        #expect(h.rejection(previous: h, rects: quad, firstChanged: 2) == "backdrop blur")
        #expect(h.rejection(previous: h, rects: quad, firstChanged: 2, cachedBefore: 2) == nil)
        #expect(h.rejection(previous: h, rects: quad, firstChanged: 2, cachedBefore: 1) == "backdrop blur")
        #expect(h.rejection(previous: h, rects: outside, firstChanged: 2, destinationReadable: false) == "backdrop blur")
        #expect(h.rejection(previous: nil, rects: halo, firstChanged: nil, allowSeedHalo: true) == nil)
        let overlapping = hazards([blur, blur])
        #expect(overlapping.rejection(previous: overlapping, rects: quad, firstChanged: 2, cachedBefore: 2) == "backdrop blur")
        var edited = blur
        edited.params.x = 7
        #expect(hazards([content, edited]).rejection(previous: h, rects: outside, firstChanged: 2) == "backdrop blur")
        #expect(hazards([content]).rejection(previous: h, rects: outside, firstChanged: 1) == "backdrop blur")
        edited.params.x = .nan
        #expect(hazards([edited]).blocked == "backdrop blur")
    }

    @Test func layersProtectBothCoordinateSpacesAndAllDescendantPaint() {
        let moved = layer.affine([1, 0, 0, 1, 80, 10])
        let items = [moved, content, end, blur]
        let prior = hazards(items)
        let off = [SIMD4<Int32>(350, 218, 360, 225)]
        #expect(prior.rejection(previous: prior, rects: off, firstChanged: 0) == nil)
        #expect(prior.rejection(previous: prior, rects: [SIMD4(210, 80, 216, 94)], firstChanged: 0) == "layer")
        #expect(prior.rejection(previous: prior, rects: [SIMD4(290, 90, 296, 104)], firstChanged: 0) == "layer")
        var changed = items
        changed[1].fill.x += 0.01
        #expect(hazards(changed).rejection(previous: prior, rects: off, firstChanged: 1) == "layer")
        #expect(prior.checkSlots([1], current: items, previous: nil) == "layer")
        #expect(prior.checkSlots([3], current: items, previous: nil) == "backdrop blur")
        var invalid = layer
        for tag in [layerShaderParam, layerMaskParam, layerMotionBlurParam, layerScrollFadeBlurParam] {
            invalid.params.w = tag
            #expect(hazards([invalid, end]).blocked == "layer")
        }
        invalid.params.w = 0
        invalid.fill.w = .nan
        #expect(hazards([invalid, end]).blocked == "layer")
    }

    @Test func packedHistoryExpiresAfterExactlySixtyUnusedFrames() {
        var retention = BackdropRetention()
        func step(_ used: Bool) -> Bool { retention.shouldRelease(used: used) }
        for _ in 1..<60 { #expect(!step(false)) }
        #expect(!step(true))
        #expect(retention.idle == 0)
        for _ in 1..<60 { #expect(!step(false)) }
        #expect(step(false))
        #expect(retention.idle == 0)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func gpuReusesOnlyUnchangedBlurInputsAndReseedsAfterExpiry() throws {
        guard !FrameDamage.wholeFrames else { return }
        let context = try OffscreenGLContext()
        defer { context.close() }
        let partial = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                            bundledShaderAssets: true, shaderSource: PortableGLRenderer.bundledShader)
        defer { partial.close() }
        let fresh = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                          shaderSource: PortableGLRenderer.bundledShader)
        defer { fresh.close() }
        var index = 0
        func frame(_ items: [RenderInstance], srgb: Bool, whole: Bool = false, cached: Bool = false) throws {
            let frame = make(items, srgb: srgb)
            let a = try context.withFramebuffer(width: 400, height: 256) { try partial.draw(frame) }
            let b = try context.withFramebuffer(width: 400, height: 256) { try fresh.draw(frame) }
            let largest = zip(a.rgba, b.rgba).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            #expect(largest <= 1, "frame \(index)")
            let didWhole = partial.presentedDamageRects() == nil
            let stats = partial.backdropStats
            #expect(didWhole == whole, "frame \(index)")
            #expect((stats.cached > 0) == cached, "frame \(index)")
            #expect(stats.passes == (whole ? 5 : 0), "frame \(index)")
            index += 1
        }

        let bg = (0..<8).map { i in
            RenderInstance(rect: SIMD4(Float(i) * 50, 0, 50, 256), fill: i.isMultiple(of: 2) ? SIMD4(1, 0, 0, 1) : SIMD4(0, 0, 1, 1))
        }
        for srgb in [false, true] {
            var before = RenderInstance(rect: SIMD4(360, 36, 5, 14), fill: SIMD4(0, 1, 0, 1))
            var after = RenderInstance(rect: SIMD4(60, 66, 2, 16), fill: SIMD4(1, 1, 1, 1))
            func draw(whole: Bool = false, cached: Bool = false) throws {
                try frame(bg + [before, blur, after], srgb: srgb, whole: whole, cached: cached)
            }
            try draw(whole: true)
            after.rect.x += 4
            try draw(cached: true)
            after.rect.x += 6
            try draw(cached: true)
            before.fill.x = 0.5
            try draw()
            after.rect.x += 2
            try draw(whole: true)
            before.rect.x = 70
            try draw(whole: true)
            after.rect.x += 2
            try draw(cached: true)
            before.fill.z = 1
            try draw(whole: true)
            partial.giveBackForWindowRest(all: true)
            after.rect.x += 5
            try draw(whole: true)
        }
    }

    @Test func gpuOnlyReplaysDisjointTurnedLayersAndIndependentBackdrops() throws {
        guard !FrameDamage.wholeFrames else { return }
        let context = try OffscreenGLContext()
        defer { context.close() }
        let partial = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                            bundledShaderAssets: true, shaderSource: PortableGLRenderer.bundledShader)
        defer { partial.close() }
        let fresh = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                          shaderSource: PortableGLRenderer.bundledShader)
        defer { fresh.close() }
        var index = 0
        func compare(_ items: [RenderInstance], whole: Bool) throws {
            let frame = make(items)
            let a = try context.withFramebuffer(width: frame.width, height: frame.height) { try partial.draw(frame) }
            let b = try context.withFramebuffer(width: frame.width, height: frame.height) { try fresh.draw(frame) }
            let largest = zip(a.rgba, b.rgba).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            #expect(largest <= 1, "pixel comparison \(index)")
            let drewWhole = partial.presentedDamageRects() == nil
            #expect(drewWhole == whole, "damage plan \(index)")
            index += 1
        }
        let moved = layer.affine([1, 0, 0, 1, 80, 10])
        var dot = RenderInstance(rect: SIMD4(14, 100, 8, 12), fill: SIMD4(1, 0, 0, 1))
        try compare([moved, content, end, dot], whole: true)
        dot.rect.x = 21
        try compare([moved, content, end, dot], whole: false)
        dot.rect.x = 300
        try compare([moved, content, end, dot], whole: true)
        dot.fill.y = 1
        try compare([moved, content, end, dot], whole: true)
        var edited = content
        edited.fill.z += 0.1
        try compare([moved, edited, end, dot], whole: true)

        let bg = RenderInstance(rect: SIMD4(0, 0, 68, 150), fill: SIMD4(1, 0, 0, 1))
        var other = blur
        other.rect.x = 60
        try compare([bg, blur, other, dot], whole: true)
        dot.rect.y -= 7
        try compare([bg, blur, other, dot], whole: false)
        dot.rect.x = 66
        try compare([bg, blur, other, dot], whole: true)
        dot.fill.x = 0.25
        try compare([bg, blur, other, dot], whole: true)
        #expect(partial.backdropStats.cached == 0)
    }
    #endif
}
