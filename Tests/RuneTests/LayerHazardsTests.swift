import Testing
@testable import Rune

@MainActor
@Suite("Partial layer redraw preserves dependent pixels")
struct LayerHazardsTests {
    private typealias Rect = SIMD4<Int32>
    private typealias Layer = DamageHazards.Layer
    private let target = Rect(20, 30, 80, 90)
    private let disjoint = Rect(0, 0, 10, 10)
    private let hit = Rect(20, 40, 30, 56)

    private func layer(_ mode: LayerPartialMode) -> Layer {
        Layer(local: target, screen: target, enclosing: nil, free: false, fade: .zero,
              count: 3, content: SIMD2(1, 2), envelope: SIMD2(3, 4), partialMode: mode, cached: false)
    }

    private func approve(_ old: [Layer]?, _ next: [Layer], _ rects: [Rect], scroll: Bool = false) -> Bool {
        DamageHazards.layersCanReplay(previous: old, current: next, rects: rects, allowLayerRedraw: !scroll)
    }

    @Test func oneScissorMustCoverTheEntireFootprint() {
        #expect(rectCovers([], Rect(10, 10, 10, 20)))
        #expect(rectCovers([], .zero))
        #expect(rectCovers([target], target))
        #expect(rectCovers([Rect(10, 20, 100, 100)], target))
        #expect(rectCovers([disjoint, target], target))
        for i in 0..<4 {
            var clipped = target
            clipped[i] += i < 2 ? 1 : -1
            #expect(!rectCovers([clipped], target))
        }
        #expect(!rectCovers([Rect(20, 30, 50, 90), Rect(50, 30, 80, 90)], target))
    }

    @Test func wholeShaderOutputRequiresBothCoordinateSpacesAndProhibitsScrollReplay() {
        let first = layer(.selfContained)
        #expect(approve(nil, [first], [disjoint]))
        #expect(approve(nil, [first], [target]))
        #expect(!approve(nil, [first], [hit]))
        #expect(approve([first], [first], [hit]))
        #expect(approve([first], [first], [disjoint], scroll: true))
        #expect(!approve([first], [first], [target], scroll: true))
        var edited = first
        edited.content.x += 1
        var changed = first
        changed.envelope.y += 1
        for next in [edited, changed] {
            #expect(!approve([first], [next], [disjoint]))
            #expect(!approve([first], [next], [hit]))
            #expect(approve([first], [next], [target]))
            #expect(!approve([first], [next], [target], scroll: true))
        }
        var moved = first
        moved.screen &+= Rect(100, 0, 100, 0)
        #expect(!approve([first], [moved], [target]))
        #expect(!approve([first], [moved], [moved.screen]))
        #expect(approve([first], [moved], [target, moved.screen]))
        #expect(approve([], [first], [target]))
        #expect(approve([first], [], [target]))
        #expect(!approve([first], [], [hit]))
    }

    @Test func maskAllowsChangedChildrenOnlyWithUnchangedEnvelopeAndNoCachedTexture() {
        let first = layer(.pointwise)
        var edited = first
        edited.content.y += 1
        edited.count += 1
        #expect(approve(nil, [first], [hit]))
        #expect(approve([first], [edited], [hit]))
        #expect(!approve([first], [edited], [hit], scroll: true))
        for key in [\Layer.cached, \Layer.free] {
            var changed = edited
            changed[keyPath: key] = true
            #expect(!approve([first], [changed], [hit]))
            #expect(approve([first], [changed], [target]))
        }
        edited.envelope.y += 1
        #expect(!approve([first], [edited], [hit]))
        #expect(approve([first], [edited], [target]))
        let turned = layer(.disjointOnly)
        #expect(!approve([turned], [turned], [hit]))
        #expect(approve([turned], [turned], [disjoint]))
        #expect(!approve([first, turned], [edited, turned], [target]))
    }

    private let shader = ShaderSpec("""
        @fragment
        fn fs_main(input: RuneShaderIn) -> @location(0) vec4<f32> {
            let c = rune_sample_srgb(vec2<f32>(1.0 - input.uv.x, input.uv.y));
            return rune_from_srgb(vec4<f32>(c.rgb * rune_param(0u), c.a));
        }
        """)

    private func make(blink: Float = 0, tint: Float = 1, child: Float = 1,
                      maskX: Float = 160, childUnderMask: Float = 1) -> RenderFrame {
        let sr = SIMD4<Float>(24, 32, 88, 96), mr = SIMD4<Float>(maskX, 32, 88, 96)
        let effect = ElementShaderDraw(layerInstance: 1, spec: shader, logicalSize: SIMD2(88, 96),
                                       elementRect: sr, scale: 1, time: 0,
                                       params: [SIMD4(tint, 0, 0, 0)], paramCount: 1)
        var sm = RenderInstance.beginLayer(bounds: sr, clip: NO_CLIP)
        sm.params.w = layerShaderParam
        sm.uv = packU64ToFloat4(effect.stateHash)
        let mask = LayerMaskDraw(layerInstance: 5, boxRect: mr, angle: .pi / 2, stops: [(0, 0), (1, 1)])
        var mm = RenderInstance.beginLayer(bounds: mr, clip: NO_CLIP)
        mm.params.w = layerMaskParam
        mm.uv = packU64ToFloat4(mask.stateHash)
        let background = SIMD4<Float>(0.26, 0.42, 0.51, 1)
        var frame = RenderFrame(width: 400, height: 256, srgbBlend: false, instances: [
            RenderInstance(rect: SIMD4(0, 0, 400, 256), fill: SIMD4(0.1, 0.1, 0.1, 1)),
            sm, RenderInstance(rect: sr, fill: background),
            RenderInstance(rect: SIMD4(32, 50, 12, 64), fill: SIMD4(child, 0, 0, 1)), .endLayer(),
            mm, RenderInstance(rect: mr, fill: background),
            RenderInstance(rect: SIMD4(maskX + 8, 44, 18, 68), fill: SIMD4(0, childUnderMask, 0, 1)), .endLayer(),
            RenderInstance(rect: SIMD4(310, 104, 4, 12), fill: SIMD4(0, 0, blink, 1))
        ])
        frame.elementShaders = [effect]
        frame.filters.layerMasks = [mask]
        frame.glyphPageRevisions = [1]
        frame.imagePageRevisions = [1]
        frame.imageDamage = .none
        frame.instanceStream = InstanceStream(paint: 1, generation: UploadSerial.next(),
                                               scaleBits: Float(1).bitPattern,
                                               viewportBits: SIMD2(Float(400).bitPattern, Float(256).bitPattern),
                                               textEmitKey: 0, glyphResets: 0)
        return frame
    }

    @Test func layerDependenciesIncludeProgramReadinessAndRejectUnboundSideTables() {
        var frame = make()
        let a = DamageHazards(frame: frame, packing: nil, shaderStatus: { _ in .pending })
        let b = DamageHazards(frame: frame, packing: nil, shaderStatus: { _ in .ready })
        #expect(a.layers.map(\.partialMode) == [.selfContained, .pointwise])
        #expect(!approve(a.layers, b.layers, [disjoint]))
        #expect(approve(a.layers, b.layers, [Rect(0, 0, 128, 160)]))
        frame.filters.layerMasks = []
        #expect(DamageHazards(frame: frame, packing: nil).blocked == "layer")
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func isolatedContentReplaysOnlyCoveredDamageAndRepairsNonlocalChildEdits() throws {
        guard !FrameDamage.wholeFrames else { return }
        let context = try OffscreenGLContext()
        defer { context.close() }
        let partial = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                             bundledShaderAssets: true, shaderSource: PortableGLRenderer.bundledShader)
        defer { partial.close() }
        let fresh = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                           shaderSource: PortableGLRenderer.bundledShader)
        defer { fresh.close() }
        partial.setSyncElementShaders(true)
        fresh.setSyncElementShaders(true)
        func check(_ frame: RenderFrame, whole: Bool, _ name: String) throws {
            let a = try context.withFramebuffer(width: frame.width, height: frame.height) { try partial.draw(frame) }
            let b = try context.withFramebuffer(width: frame.width, height: frame.height) { try fresh.draw(frame) }
            #expect(partial.shaderStatus(shader) == .ready)
            let largest = zip(a.rgba, b.rgba).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            #expect(largest <= 1, "Retained pixel mismatch in \(name)")
            let drewWhole = partial.presentedDamageRects() == nil
            #expect(drewWhole == whole, "Unexpected damage policy in \(name)")
        }
        try check(make(), whole: true, "first frame")
        try check(make(blink: 1), whole: false, "disjoint blinker")
        try check(make(blink: 1, tint: 0.6), whole: false, "animated shader")
        try check(make(blink: 1, tint: 0.6, maskX: 169), whole: false, "moving mask")
        try check(make(blink: 1, tint: 0.6, maskX: 169, childUnderMask: 0.5), whole: false, "masked child")
        try check(make(blink: 1, tint: 0.6, child: 0.1, maskX: 169, childUnderMask: 0.5),
                  whole: true, "nonlocal shader dependency")
    }
    #endif
}
