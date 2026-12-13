import Testing
@testable import Rune

@Suite("Damage from image atlases and surface presentation")
struct FrameImageDamageTests {
    private let image = RenderInstance(rect: SIMD4(300, 200, 100, 80), params: SIMD4(0, KIND_IMAGE, 0, 1),
                                       uv: SIMD4(0, 0, 100, 80))
    private let dirty = DirtyAtlasRect(page: 0, rect: SIMD4(10, 10, 30, 30), slot: SIMD4(0, 0, 100, 80))
    private let size: (UInt32, UInt32) = (800, 600)
    private let clear = SIMD4<Float>(0, 0, 0, 1)

    private func plan(_ instances: [RenderInstance], patches: [DirtyAtlasRect]) -> FrameImageDamagePlan {
        var damage = FrameDamage()
        _ = damage.plan(instances: instances, size: size, clear: clear, swap: 1, forceWholeFrames: false)
        return damage.planWithImages(instances: instances, size: size, clear: clear, swap: 1,
                                     forceWholeFrames: false, dirtyImages: patches, skipPrefix: instances.count)
    }

    @Test func dirtyImageMergesWithTwoDistantEdits() {
        let first = RenderInstance(rect: SIMD4(10, 10, 12, 12), fill: .one, params: SIMD4(0, KIND_RECT, 0, 1))
        let last = RenderInstance(rect: SIMD4(760, 560, 10, 14), fill: .one, params: SIMD4(0, KIND_RECT, 0, 1))
        let glyphs = (0..<200).map { i in
            RenderInstance(rect: SIMD4(40 + Float(i % 40) * 8, 40 + Float(i / 40) * 10, 8, 12),
                           fill: SIMD4(Float(i), 1, 1, 1), params: SIMD4(0, KIND_GLYPH, 0, 1))
        }
        let previous = [first, image] + glyphs + [last]
        var next = previous
        next[0].fill.x = 0.5
        next[next.count - 1].fill.x = 0.4
        var damage = FrameDamage()
        _ = damage.plan(instances: previous, size: size, clear: clear, swap: 1, forceWholeFrames: false)
        let mixed = damage.planWithImages(previous: previous, instances: next, size: size, clear: clear, swap: 1,
                                          forceWholeFrames: false, dirtyImages: [dirty])
        #expect(mixed.firstDirtyImage == 1)
        guard case let .part(draw, present) = mixed.plan else {
            Issue.record("The image and both isolated edits must stay partial")
            return
        }
        #expect(draw.count == 3)
        #expect(draw[1] == SIMD4(308, 208, 34, 34))
        #expect(present[1] == SIMD4(308, 208, 342, 242))
        // The shader's antialias fringe and the damage scissor each cover one extra pixel.
        #expect(damage.seen == SIMD4(8, 8, 772, 576))
    }

    @Test func pagesAndSlotsConstrainFilteredDamageEvenInAnUnchangedPrefix() {
        var clip = image
        clip.clip = SIMD4(316, 203, 327, 219)
        let clipped = plan([clip], patches: [dirty])
        #expect(clipped.firstDirtyImage == 0)
        #expect(clipped.plan == .part(draw: [SIMD4(315, 208, 13, 12)], present: [SIMD4(315, 208, 328, 220)]))
        var adjacent = dirty
        adjacent.rect = SIMD4(100, 0, 1, 20)
        adjacent.slot = SIMD4(100, 0, 20, 20)
        var otherPage = dirty
        otherPage.page = 1
        let clean = plan([image], patches: [adjacent, otherPage])
        #expect(clean.firstDirtyImage == nil)
        #expect(clean.plan == .part(draw: [SIMD4(0, 0, 1, 1)], present: [SIMD4(0, 0, 1, 1)]))
        var offscreen = image
        offscreen.rect.x = -500
        let hidden = plan([offscreen], patches: [dirty])
        #expect(hidden.firstDirtyImage == 0)
        #expect(hidden.plan == clean.plan)
    }

    @Test func tileWrapAndFullSlotRepaintTheWholeQuad() {
        var wrapped = image
        wrapped.params.w = 2
        var full = dirty
        full.rect = full.slot
        let entire = FrameDamagePlan.part(draw: [SIMD4(298, 198, 104, 84)], present: [SIMD4(298, 198, 402, 282)])
        #expect(plan([wrapped], patches: [dirty]).plan == entire)
        #expect(plan([image], patches: [full]).plan == entire)
    }

    @Test func unstableTransformsAndMalformedUVsFallBackOnlyWhenSampled() {
        var layer = RenderInstance(rect: SIMD4(0, 0, 800, 600), params: SIMD4(0, KIND_LAYER, 0, 0),
                                   clip: SIMD4(320, 216, 326, 221))
        let end = RenderInstance(params: SIMD4(0, KIND_LAYER_END, 0, 0))
        #expect(plan([layer, image, end], patches: [dirty]).plan ==
                .part(draw: [SIMD4(319, 215, 8, 7)], present: [SIMD4(319, 215, 327, 222)]))
        layer.params.z = 0.5
        #expect(plan([layer, image, end], patches: [dirty]).plan == .all("image"))
        #expect(plan([layer, end, image], patches: [dirty]).firstDirtyImage == 2)
        #expect(plan([layer, image], patches: [dirty]).plan == .all("image"))
        #expect(plan([end, image], patches: [dirty]).plan == .all("image"))
        var invalid = image
        invalid.uv.x = .nan
        #expect(plan([invalid], patches: [dirty]).plan == .all("image"))
        invalid.params.x = 1
        #expect(plan([invalid], patches: [dirty]).firstDirtyImage == nil)
    }

    @Test func absentPreviousFrameAndUnknownSurfaceStateInvalidatePlans() {
        var damage = FrameDamage()
        _ = damage.plan(instances: [image], size: size, clear: clear, swap: 1, forceWholeFrames: false)
        let missing = damage.planWithImages(previous: nil, instances: [image], size: size, clear: clear, swap: 1,
                                            forceWholeFrames: false)
        #expect(missing.plan == .all("no previous frame"))
        let patch = damage.canPatchLoop(previous: nil, instances: [image], patched: [], size: size, clear: clear,
                                        swap: 1, atlas: FrameDamageGlyphAtlas(), forceWholeFrames: false)
        #expect(throws: LoopDamageDecline("no previous frame")) { try patch.get() }
        #expect(PresentDamage.overlay(isLayer: false, surfacePresentsRects: true, forceWholeFrames: false) == nil)
        #expect(PresentDamage.overlay(isLayer: true, surfacePresentsRects: true, forceWholeFrames: true) == nil)
        var presentation = PresentDamage()
        var input = PresentInput(size: SIMD2(800, 600), swap: 1)
        let a = presentation.planAndCommit([image], input: input, forceWholeFrames: false)
        let b = presentation.planAndCommit([image], input: input, forceWholeFrames: false)
        #expect(a == nil && b == [SIMD4(0, 0, 1, 1)])
        input.instancesOnly = false
        let c = presentation.planAndCommit([image], input: input, forceWholeFrames: false)
        input.instancesOnly = true
        let d = presentation.planAndCommit([image], input: input, forceWholeFrames: false)
        #expect(c == nil && d == nil)
    }
}
