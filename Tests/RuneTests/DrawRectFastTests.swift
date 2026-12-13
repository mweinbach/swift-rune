import RuneRef
import Testing
@testable import Rune

@Suite("Rectangle pipeline selection")
struct DrawRectFastTests {
    private func opaque(_ rect: SIMD4<Float>) -> RenderInstance {
        RenderInstance(rect: rect, fill: SIMD4(0.8, 0.35, 0.2, 1))
    }

    private func changing(_ input: RenderInstance, _ edit: (inout RenderInstance) -> Void) -> RenderInstance {
        var copy = input
        edit(&copy)
        return copy
    }

    @Test func coverageAndBlendDetermineEligibility() {
        let small = opaque(SIMD4(10, 20, 32, 32))
        let large = opaque(SIMD4(0, 0, 1920, 1080))
        for i in [small, large, changing(large) { $0.clip = SIMD4(0, 48, 1920, 1080) },
                  changing(large) { $0.fill = SIMD4(1.5, 0.25, 2, 1) }, opaque(SIMD4(0, 0, 64, 64))] {
            #expect(isOpaqueFlatRect(i) && isFastRect(i))
            #expect(RunKind.of(i) == (i.rect.z < 64 ? .rectOpaqueFlat : .rectOpaqueFlatLarge))
        }
        var blended = [changing(large) { $0.fill.w = 0.95 }, changing(large) { $0.fill = .zero },
                       changing(large) { $0.fill.w = 1.2 }, changing(large) { $0.radii = SIMD4(repeating: 10) },
                       changing(small) { $0.radii = SIMD4(0, 8, 12, 4) },
                       changing(large) { $0.border = SIMD4(repeating: 1); $0.params.x = 1 },
                       changing(small) { $0.border = SIMD4(1, 0, 0, 1) }, changing(large) { $0.params.z = 1.5 },
                       changing(large) {
                           $0.fill = .zero
                           $0.border = SIMD4(0.8, 0.8, 0.8, 1)
                           $0.params.x = 1
                           $0.uv = SIMD4(-1, -1, -1921, 20)
                       },
                       changing(large) { $0.rect.x = 2_000_000 }, changing(large) { $0.clip.x = -2_000_000 },
                       changing(small) { $0.rect.z = 0 }]
        var ordinary = [changing(large) { $0.radii.x = -8 }, changing(small) { $0.radii.z = -6 },
                        changing(large) { $0.uv = SIMD4(0.25, 0, 0, -1) },
                        changing(large) { $0.fade.x = 16 }, changing(large) { $0.fade.w = 12 },
                        changing(small) { $0.radii.x = .nan }, changing(small) { $0.clip.x = -.infinity },
                        changing(small) { $0.params.x = -1 }, changing(small) { $0.params.y = KIND_GLYPH }]
        for n in 0..<4 {
            blended.append(changing(large) { $0.rect[n] += 0.5 })
            blended.append(changing(large) { $0.clip[n] += 0.5 })
            ordinary.append(changing(large) { $0.params.x = 2; $0.uv[n] = 2 })
        }
        for i in blended {
            #expect(!isOpaqueFlatRect(i) && isFastRect(i))
            let big = i.rect.z * i.rect.w >= 4096
            #expect(RunKind.of(i) == (big ? .rectFastLarge : .rectFast))
        }
        for i in ordinary {
            #expect(!isOpaqueFlatRect(i) && !isFastRect(i))
            if i.params.y == KIND_RECT {
                #expect(RunKind.of(i) == (i.rect.z * i.rect.w >= 4096 ? .rectLarge : .rect))
            }
        }
    }

    @Test func cascadeAndTinyRectCoalescing() {
        for mask in 0..<8 {
            var pins: RenderPipelinePins = []
            if mask & 1 != 0 { pins.insert(.rect) }
            if mask & 2 != 0 { pins.insert(.rectFast) }
            if mask & 4 != 0 { pins.insert(.rectOpaque) }
            let plain: RunPipeline = mask & 1 != 0 ? .pinnedRect : .general
            let fast: RunPipeline = mask & 2 != 0 ? .pinnedRectFast : plain
            let opaque: RunPipeline = mask & 4 != 0 ? .pinnedRectOpaque : fast
            for lcd in [false, true] {
                #expect(RunKind.rectLarge.pipeline(pinned: pins, lcdPass: lcd) == plain)
                #expect(RunKind.rectFast.pipeline(pinned: pins, lcdPass: lcd) == fast)
                #expect(RunKind.rectOpaqueFlat.pipeline(pinned: pins, lcdPass: lcd) == opaque)
            }
        }
        let alternating = (0..<80).map { $0.isMultiple(of: 2) ? RunKind.rectOpaqueFlat : .rectFast }
        let merged = pipelineRuns(alternating, span: alternating.indices, pinned: .draw, lcdPass: false, coalescing: true)
        #expect(merged.count == 1)
        #expect(merged.first?.0 == alternating.indices)
        #expect(merged.first?.1 == .pinnedRectFast)
        var count = 0
        emitSpanDraws(alternating, span: alternating.indices, pinned: .draw, lcdPass: false,
                      forceSplit: true) { range, pipeline in
            #expect(range == count..<(count + 1))
            #expect(pipeline == (count.isMultiple(of: 2) ? .pinnedRectOpaque : .pinnedRectFast))
            count += 1
        }
        #expect(count == alternating.count)
        let large = Array(repeating: RunKind.rectOpaqueFlat, count: MIN_OPAQUE_RECT_RUN)
            + [.rectFast, .rectOpaqueFlatLarge, .rectFast, .rectOpaqueFlat]
        let grouped = pipelineRuns(large, span: large.indices, pinned: .draw, lcdPass: false, coalescing: true)
        #expect(grouped.map(\.1) == [.pinnedRectOpaque, .pinnedRectFast, .pinnedRectOpaque, .pinnedRectFast])
    }

    @Test func samePagesRebatchOnCoverageTransition() {
        let flat = opaque(SIMD4(0, 0, 64, 64))
        let rounded = changing(flat) { $0.radii.x = 5 }
        let continuous = changing(rounded) { $0.radii.x = -5 }
        let pages = SIMD2(1, 1)
        var batches = InstanceBatchTables(glBindings: true)
        var previous = [flat]
        batches.prepare(previous, counts: pages)
        for i in [rounded, continuous, flat, changing(flat) { $0.clip.x = 0.5 }, flat,
                  changing(flat) { $0.fill.w = 0.5 }, flat, changing(flat) { $0.border.y = 0.5 }, flat] {
            let rebatched = batches.prepare([i], counts: pages, previous: previous)
            #expect(rebatched)
            #expect(batches.kinds == [RunKind.of(i)])
            previous = [i]
        }
    }

    #if canImport(CRuneOffscreenGL)
    @MainActor @Test(arguments: [false, true])
    func mixedBlendOrderingMatchesOrdinaryDraws(_ gamma: Bool) throws {
        try withTestGLTarget { renderer, capture in
            try renderer.prepareFrameProgram()
            renderer.preparePinned(.draw)
            let programs = renderer.pinnedPrograms
            #expect(programs.errors.isEmpty)
            try #require(programs.ready == .draw)
            programs.forceSplit = true
            let panel = opaque(SIMD4(-4, 2, 100, 84))
            let ring = changing(panel) {
                $0.rect = SIMD4(10.25, 9, 65, 52.75)
                $0.fill = SIMD4(0.1, 0.5, 0.7, 0.65)
                $0.radii = SIMD4(1, 6, 9, 0)
                $0.params.x = 3
                $0.border = SIMD4(0.1, 0.25, 0.35, 0.75)
            }
            let clipped = changing(panel) { $0.clip = SIMD4(14, 16, 66, 28); $0.fill = SIMD4(0, 0.6, 1, 1) }
            let card = changing(ring) { $0.rect.x += 8; $0.rect.y += 4; $0.radii = SIMD4(repeating: -6) }
            let inner = changing(ring) { $0.params.z = 1.5; $0.rect.w = 43; $0.rect.z = 54 }
            let strip = changing(ring) {
                $0.uv = SIMD4(-1, -1, -70, 14)
                $0.fill = .zero
            }
            let frame = RenderFrame(width: 92, height: 84, srgbBlend: gamma,
                                    instances: [panel, ring, clipped, card, inner, strip])
            func read(_ mask: RenderPipelinePins) throws -> Frame {
                programs.enabled = mask
                return try capture(92, 84) {
                    renderer.releaseDamageCopy()
                    try renderer.draw(frame)
                }
            }
            let reference = try read([])
            for pins: RenderPipelinePins in [.draw, [.rectFast], [.rectOpaque], [.rectOpaque, .rect]] {
                let actual = try read(pins)
                #expect(actual.rgba == reference.rgba)
                for slot: PinnedPipelineSlot in [.rect, .rectFast, .rectOpaque] where pins.contains(slot.mask) {
                    #expect(renderer.pinnedDraws(slot) > 0)
                }
            }
        }
    }
    #endif
}
