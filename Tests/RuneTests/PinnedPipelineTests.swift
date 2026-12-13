import RuneRef
import Testing
@testable import Rune

@Suite("Specialized frame pipelines")
struct PinnedPipelineTests {
    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    @Test @MainActor func explicitVariantPreparationIsRepeatable() throws {
        let renderer = try OffscreenGPURenderer()
        let wide = renderer.makeGlyphLCDAtlas()
        let compact = renderer.makeCompactGlyphLCD()
        #expect(renderer.makeGlyphLCDAtlas() == wide)
        #expect(renderer.makeCompactGlyphLCD() == compact)
        #if canImport(CRuneOffscreenGL) && !canImport(Metal)
        #expect(renderer.makeRectOpaque())
        #expect(renderer.makeRectFast())
        #expect(renderer.gl.pinnedPrograms.ready.contains([.rectFast, .rectOpaque]))
        #endif
    }
    #endif

    @Test func triangleHasIndependentSlotAndWindowsScatterKeepsFailuresLocal() {
        let slots = PinnedPipelineSlot.scatter([0, nil, 2, 6, 2, 7, 8] as [Int?], slots: PinnedPipelineSlot.windows)
        #expect(slots == [0, nil, 2, 7, nil, 2, 8, 6, nil, nil])
        #expect(PinnedPipelineSlot.triangle.kind == .triangle)
        #expect(PinnedPipelineSlot.triangle.mask == .triangle)
        #expect(PinnedPipelineSlot.layer.mask == .layer)
        for backend: GpuBackend in [.metal, .dx12, .gl, .webGpu, .vulkan, .software, .auto] {
            for type: GpuDeviceType in [.integratedGpu, .discreteGpu, .virtualGpu, .other, .cpu] {
                let enabled = shouldBuildVulkanPinned(backend: backend, deviceType: type)
                #expect(enabled == (backend == .vulkan && type != .cpu))
            }
        }
    }

    @Test func cancellationBetweenCompilesAlsoChecksTheLastSlot() {
        for stop in [0, 1, 3, 4, 5, 6, 7, 8] {
            var visited: [PinnedPipelineSlot] = []
            let slots = PinnedPipelineSlot.compile(PinnedPipelineSlot.windows,
                                                  cancelled: { visited.count >= stop }) { slot -> Int? in
                visited.append(slot)
                return slot == .glyph ? nil : slot.rawValue
            }
            #expect(visited == Array(PinnedPipelineSlot.windows.prefix(stop)))
            if stop > 7 { #expect(slots == [0, 1, nil, 7, 5, 3, 6]) }
            else { #expect(slots == nil) }
        }
    }

    @Test func lcdRecognitionFollowsTheGlyphShader() {
        var i = RenderInstance(radii: SIMD4(1, 0, 0, 0))
        for kind in RenderPrimitiveKind.allCases where kind != .glyph {
            i.params.y = Float(kind.rawValue)
            #expect(!i.isLCDGlyph)
        }
        for kind: Float in [.nan, -1, 2.1] {
            i.params.y = kind
            #expect(!i.isLCDGlyph)
        }
        i.params.y = KIND_GLYPH
        i.radii.x = 0.5
        #expect(!i.isLCDGlyph)
        i.radii.x = 0.501
        #expect(i.isLCDGlyph)
        i.uv.z = 12
        #expect(!i.isLCDGlyph)
        i.uv.z = 0
        for rotation: Float in [-0.25, 0.25] {
            i.params.x = rotation
            #expect(!i.isLCDGlyph)
        }
        i.params.x = -0.0
        i.radii.w = .nan
        #expect(i.isLCDGlyph)
        i.uv.z = .nan
        #expect(i.isLCDGlyph)
        i.radii.w = 1
        for mode: Float in [0, 1, 1.49, 1.5, 2, 2.49, 2.5, 3, .nan] {
            i.border.w = mode
            #expect(i.isLCDGlyph == (mode >= 1.5 && mode < 2.5))
        }
    }

    @Test func fallbackCoalescesAndKeepsLCDOnlyWhereRequired() {
        let kinds: [RunKind] = [.rect, .shadow, .atlasGlyph, .other, .lcdGlyph].flatMap {
            Array(repeating: $0, count: 10)
        }
        var calls: [RunPipeline] = []
        var ranges: [Range<Int>] = []
        func draw(_ mask: RenderPipelinePins?, lcd: Bool) -> Bool {
            calls.removeAll()
            ranges.removeAll()
            return emitSpanDraws(kinds, span: kinds.indices, pinned: mask, lcdPass: lcd) {
                ranges.append($0); calls.append($1)
            }
        }
        #expect(draw([.rect, .shadow], lcd: true))
        #expect(ranges == [0..<10, 10..<20, 20..<40, 40..<50])
        #expect(calls == [.pinnedRect, .pinnedShadow, .general, .lcd])
        #expect(draw(.rect, lcd: true))
        #expect(ranges == [0..<10, 10..<40, 40..<50])
        #expect(!draw(.layer, lcd: true) && calls == [.lcd])
        #expect(!draw(nil, lcd: false) && calls == [.general])
        #expect(!emitSpanDraws(kinds, span: 0..<0, pinned: .draw, lcdPass: true) { _, _ in Issue.record("empty") })
        let withLCD = emitSpanDraws(kinds, span: 0..<42, pinned: nil, lcdPass: true) { _, slot in
            #expect(slot == .lcd)
        }
        let plain = emitSpanDraws(kinds, span: 0..<40, pinned: nil, lcdPass: true) { _, slot in
            #expect(slot == .general)
        }
        #expect(!withLCD && !plain)
    }

    @Test func tinyTriangleIslandsFoldIntoGeneralAndForceSplitKeepsOriginalOrder() {
        let kinds = (0..<1024).map { $0 % 2 == 0 ? RunKind.other : .triangle }
        var ranges: [Range<Int>] = []
        emitSpanDraws(kinds, span: kinds.indices, pinned: .draw, lcdPass: true) { span, slot in
            #expect(slot == .general)
            ranges.append(span)
        }
        #expect(ranges == [kinds.indices])
        ranges.removeAll()
        emitSpanDraws(kinds, span: kinds.indices, pinned: .draw, lcdPass: true, forceSplit: true) { span, slot in
            #expect(slot == (span.lowerBound % 2 == 0 ? .general : .pinnedTriangle))
            ranges.append(span)
        }
        #expect(ranges.count == kinds.count)
        let triangles = Array(repeating: RunKind.triangle, count: MIN_TRIANGLE_PINNED_RUN)
        let long = kinds + triangles
        let runs = pipelineRuns(long, span: long.indices, pinned: .triangle, lcdPass: true, coalescing: true)
        #expect(runs.count == 2 && runs[1].1 == .pinnedTriangle)
        #expect(runs[1].0 == (kinds.count - 1)..<long.count)
    }

    @Test func denseLabelsAndImageGridStayWithinTheSpanBudget() {
        let labels: [RunKind] = (0..<680).map { $0 % 2 == 0 ? .rect : .atlasGlyph }
        let tiles: [RunKind] = (0..<32).flatMap { _ in [RunKind.fastImageLarge, .rectLarge, .shadow] }
        let kinds = labels + tiles + labels
        var calls: [RunPipeline] = []
        var position = 0
        let split = emitSpanDraws(kinds, span: kinds.indices, pinned: .draw, lcdPass: false,
                                  policy: .vulkanWide) { span, slot in
            #expect(span.lowerBound == position)
            position = span.upperBound
            calls.append(slot)
        }
        #expect(split && position == kinds.count)
        #expect(calls.count <= MAX_IMAGE_SPAN_RUNS)
        #expect(calls.filter { $0 == .pinnedImageFast }.count == 32)
        #expect(calls.filter { $0 == .pinnedRect }.count == 32)
        #expect(calls.filter { $0 == .pinnedShadow }.count == 32)
        var over = PinnedFrameRuns()
        over.prepare(kinds: Array(repeating: tiles, count: 12).flatMap { $0 },
                     rebatched: true, available: .draw, lcd: false)
        #expect(over.words.isEmpty)
    }

    @Test func rebatchEvidenceReclassifiesAreaLCDAndNearestFlags() {
        var rect = RenderInstance(rect: SIMD4(0, 0, 64, 64))
        let image = RenderInstance(rect: rect.rect, fill: SIMD4(repeating: 1), params: SIMD4(0, KIND_IMAGE, 1, 0))
        var items = [rect, image, RenderInstance(rect: rect.rect, params: SIMD4(0, KIND_GLYPH, 0, 1))]
        var table = InstanceBatchTables(glBindings: true)
        let pages = SIMD2(1, 1)
        table.prepare(items, counts: pages)
        #expect(table.kinds == [.rectFastLarge, .fastImageLarge, .atlasGlyph])
        let previous = items
        rect.rect.z = 63.99
        items[0] = rect
        items[1].params.z = Float(IMAGE_FLAG_PREMULTIPLIED | IMAGE_FLAG_NEAREST)
        items[2].radii.x = 1
        let changed = table.prepare(items, counts: pages, previous: previous)
        #expect(changed)
        #expect(table.kinds == [.rectFast, .imageLarge, .lcdGlyph])
        var draws = PinnedFrameRuns()
        draws.prepare(kinds: table.kinds, rebatched: true, available: .draw, lcd: true, forceSplit: true)
        #expect(draws.words == [SIMD4(0, 1, 9, 0), SIMD4(1, 2, 3, 0)])
        draws.prepare(kinds: table.kinds, rebatched: false, available: .draw, lcd: false, forceSplit: true)
        #expect(draws.words.last == SIMD4(2, 3, 2, 0))
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @MainActor @Test func pageChangesAndCompactMasksIntersectTheOriginalSpan() throws {
        try withTestGLTarget { renderer, capture in
            try renderer.prepareFrameProgram()
            renderer.preparePinned(.draw)
            let programs = renderer.pinnedPrograms
            try #require(programs.ready == .draw)
            programs.forceSplit = true
            renderer.setGlyphPackTelemetry(true)
            let channels = (0..<256).map { UInt8(($0 * 71 + 23) & 255) }
            let glyphs = [R8Atlas(width: 16, height: 16, texels: channels),
                          R8Atlas(width: 16, height: 16, texels: channels.map { 255 - $0 })]
            let pages = [RGBA8Atlas(width: 1, height: 1, texels: [255, 0, 0, 255]),
                         RGBA8Atlas(width: 1, height: 1, texels: [0, 255, 0, 255])]
            var commands = [RenderInstance(rect: SIMD4(0, 0, 108, 80), fill: SIMD4(0.1, 0.2, 0.3, 1))]
            for page in 0..<2 {
                for index in 0..<20 {
                    let item = RenderInstance(
                        rect: SIMD4(Float(index * 5) + 0.5, Float(page * 10) + 0.25, 4, 5),
                        fill: SIMD4(0.4, 0.1, 0.3, 0.9), params: SIMD4(0, KIND_GLYPH, Float(page), 0.85),
                        uv: SIMD4(Float(index % 8), Float(index % 6), 0, 0), clip: SIMD4(1.25, 0, 97.5, 80))
                    commands.append(item)
                }
            }
            for page in 0..<2 {
                let item = RenderInstance(rect: SIMD4(Float(8 + page * 40), 28, 32, 30), fill: SIMD4(repeating: 1),
                                          params: SIMD4(Float(page), KIND_IMAGE, 1, 1), uv: SIMD4(0, 0, 1, 1))
                commands.append(item)
            }
            var frame = RenderFrame(width: 108, height: 80, srgbBlend: true, glyphPages: glyphs,
                                    imagePages: pages, instances: commands)
            func read(_ pinned: Bool) throws -> Frame {
                programs.enabled = pinned ? .draw : []
                renderer.setCompactGlyphsEnabled(pinned)
                renderer.resetGlyphPackStats()
                return try capture(frame.width, frame.height) {
                    renderer.releaseDamageCopy()
                    try renderer.draw(frame)
                }
            }
            let baseline = try read(false)
            let compressed = try read(true)
            #expect(baseline.rgba == compressed.rgba)
            #expect(renderer.pinnedDraws(.imageFast) == 2)
            #expect(renderer.glyphPackStats().compactDrawnGlyphs == 40)
            #expect(compressed.pixel(x: 23, y: 40) == SIMD4(255, 0, 0, 255))
            #expect(compressed.pixel(x: 60, y: 40) == SIMD4(0, 255, 0, 255))
            frame.instances[41].params.z = 0
            let changed = try read(true)
            #expect(renderer.pinnedDraws(.image) == 1)
            #expect(renderer.pinnedDraws(.imageFast) == 3)
            let reference = try read(false)
            #expect(changed.rgba == reference.rgba)
        }
    }

    @MainActor @Test(arguments: [false, true]) func pinnedFragmentsMatchTheGeneralShader(_ gamma: Bool) throws {
        try withTestGLTarget { renderer, capture in
            try renderer.prepareFrameProgram()
            renderer.preparePinned(.draw)
            let programs = renderer.pinnedPrograms
            #expect(programs.errors.isEmpty)
            try #require(programs.ready == .draw)
            renderer.setCompactGlyphsEnabled(false)
            programs.forceSplit = true
            let fill = SIMD4<Float>(0.3, 0.2, 0.7, 0.9)
            let glyph = RenderInstance(rect: SIMD4(6, 40, 8, 8), fill: fill, params: SIMD4(0, KIND_GLYPH, 0, 1))
            let triangle = RenderInstance(rect: SIMD4(38, 2, 20, 24), radii: SIMD4(38, 2, 58, 2),
                                          fill: fill, params: SIMD4(7, KIND_TRIANGLE, 0, 1), uv: SIMD4(49, 26, 0, 0))
            let image = RenderInstance(rect: SIMD4(26, 35, 8, 8), fill: SIMD4(repeating: 1),
                                       params: SIMD4(0, KIND_IMAGE, 1, 1), uv: SIMD4(0, 0, 8, 8))
            var ordinary = image
            ordinary.params.z = 0
            ordinary.rect.x += 15
            let commands = [
                RenderInstance(rect: SIMD4(6, 4, 20, 17), radii: SIMD4(repeating: 3), fill: fill),
                RenderInstance(rect: SIMD4(9, 17, 21, 19), fill: fill, params: SIMD4(0, KIND_SHADOW, 4, 1)),
                triangle, glyph, image, ordinary,
            ]
            let pixels = (0..<64).flatMap { index -> [UInt8] in [UInt8(index * 3), 19, 63, 255] }
            let frame = RenderFrame(width: 64, height: 60, srgbBlend: gamma,
                                    glyphs: R8Atlas(width: 8, height: 8, texels: [UInt8](repeating: 180, count: 64)),
                                    images: RGBA8Atlas(width: 8, height: 8, texels: pixels), instances: commands)
            func read(_ mask: RenderPipelinePins) throws -> Frame {
                programs.enabled = mask
                return try capture(64, 60) {
                    renderer.releaseDamageCopy()
                    try renderer.draw(frame)
                }
            }
            let reference = try read([])
            let all = try read(.draw)
            #expect(all.rgba == reference.rgba)
            for slot: PinnedPipelineSlot in [.rectFast, .shadow, .triangle, .glyphAtlas, .imageFast, .image] {
                #expect(renderer.pinnedDraws(slot) > 0)
            }
            let outlines = try read([.glyph, .image])
            #expect(renderer.pinnedDraws(.glyph) > 0)
            #expect(outlines.rgba == reference.rgba)
            try renderer.reloadShaders()
            #expect(programs.ready.isEmpty)
            #expect(renderer.pinnedDraws(.triangle) == 0)
            let reloaded = try read(.draw)
            #expect(reloaded.rgba == reference.rgba)
        }
    }
    #endif
}
