import Testing
@testable import Rune

@Suite("Streaming atlas and effect batches")
struct InstanceBatchTests {
    let counts = SIMD2(3, 3)

    private func item(_ kind: Float, page: Int = 0, x: Float = 0) -> RenderInstance {
        let image = kind == KIND_IMAGE ? Float(page) : 0
        let glyph = kind == KIND_GLYPH ? Float(page) : 0
        return RenderInstance(rect: SIMD4(x, 2, 8, 5), fill: SIMD4(0.6, 0.8, 0.3, 1),
                              params: SIMD4(image, kind, glyph, 1))
    }

    private func fixture() -> [RenderInstance] {
        [
            item(KIND_RECT), item(KIND_GLYPH), item(KIND_IMAGE, page: 1), item(KIND_GLYPH),
            item(KIND_EFFECT), item(KIND_GLYPH, page: 2), item(KIND_RECT), item(KIND_LAYER),
            item(KIND_IMAGE, page: 2), item(KIND_LAYER), item(KIND_BACKDROP_BLUR),
            item(KIND_GLYPH, page: 1), item(KIND_GLYPH), .endLayer(), item(KIND_EFFECT),
            item(KIND_IMAGE, page: 9), .endLayer(), item(KIND_RECT), item(KIND_IMAGE),
        ]
    }

    private func compare(_ tables: InstanceBatchTables, _ instances: [RenderInstance], pages: SIMD2<Int>) {
        var full = InstanceBatchTables(glBindings: true)
        full.batch(instances, counts: pages)
        let sameBatches = tables.imageBatches.elementsEqual(full.imageBatches) { a, b in
            a.0 == b.0 && a.1 == b.1
        }
        let sameEffects = tables.effects.elementsEqual(full.effects) { a, b in
            a.0 == b.0 && a.1 == b.1
        }
        #expect(sameBatches && sameEffects)
        #expect(tables.firstLayer == full.firstLayer)
        #expect(tables.firstMissingImage == full.firstMissingImage)
        #expect(tables.firstMissingGlyph == full.firstMissingGlyph)
        #expect(tables.kinds == full.kinds)
        #expect(tables.packed == full.packed)
    }

    @Test func releasedGlyphPageDoesNotSampleThePrimaryPage() {
        let kinds: [RunKind] = [.atlasGlyph, .lcdGlyph, .outlineGlyph, .lcdOutlineGlyph, .rect, .other]
        for i in 0..<4 {
            #expect(RunKind.resolveGlyphPage(1, available: 1, kinds: kinds, span: i..<(i + 1)) == nil)
        }
        #expect(RunKind.resolveGlyphPage(1, available: 1, kinds: kinds, span: 4..<6) == 0)
        #expect(RunKind.resolveGlyphPage(1, available: 2, kinds: kinds, span: 0..<6) == 1)
        var tables = InstanceBatchTables()
        tables.batch([item(KIND_RECT), item(KIND_GLYPH, page: 1)], counts: SIMD2(1, 1))
        #expect(tables.firstMissingGlyph == 1)
        tables.batch([item(KIND_RECT), item(KIND_GLYPH, page: 1)], counts: SIMD2(2, 1))
        #expect(tables.firstMissingGlyph == nil)
    }

    @Test func everyCutAndSuffixMatchesFullBindingAndEffectDiscovery() {
        let old = fixture()
        var original = InstanceBatchTables(glBindings: true)
        original.batch(old, counts: counts)
        #expect(original.firstLayer == 7 && original.firstMissingImage == 15)
        #expect(original.effects.map { $0.0 } == [4, 10, 14])
        let expected: [SIMD4<UInt32>] = [
            SIMD4(0, 2, 0, 0), SIMD4(2, 5, 0, 1), SIMD4(5, 7, 2, 0),
            SIMD4(7, 8, 0, 0), SIMD4(8, 9, 0, 2), SIMD4(9, 11, 0, 0),
            SIMD4(11, 12, 1, 0), SIMD4(12, 15, 0, 0),
            SIMD4(15, 16, 0, 9), SIMD4(16, 19, 0, 0),
        ]
        #expect(original.packed == expected)
        let tails: [[RenderInstance]] = [
            [], [item(KIND_IMAGE, page: 2)], [item(KIND_EFFECT, x: 99)], old,
            [item(KIND_LAYER), item(KIND_GLYPH, page: 1), item(KIND_BACKDROP_BLUR), .endLayer()],
        ]
        for cut in 0...old.count {
            for tail in tails {
                let next: [RenderInstance] = Array(old.prefix(cut)) + tail
                var tables = original
                let incremental = tables.batchFrom(firstChanged: cut, previousCount: old.count,
                                                   instances: next, counts: counts)
                #expect(incremental == (cut > 0))
                #expect(tables.resumedAt == cut)
                compare(tables, next, pages: counts)
            }
        }
    }

    @Test func badBoundariesAndChangedAtlasCountsRebuild() {
        let old = fixture()
        var tables = InstanceBatchTables(glBindings: true)
        let first = tables.batchFrom(firstChanged: 2, previousCount: old.count, instances: old, counts: counts)
        #expect(!first)
        for (index, length) in [(-1, old.count), (3, -2), (3, old.count + 1), (old.count + 1, old.count)] {
            let invalid = tables.batchFrom(firstChanged: index, previousCount: length, instances: old, counts: counts)
            #expect(!invalid)
            compare(tables, old, pages: counts)
        }
        let larger = SIMD2(3, 10)
        let expanded = tables.prepare(old, counts: larger, previous: old)
        #expect(expanded)
        #expect(tables.firstMissingImage == nil)
        compare(tables, old, pages: larger)
        tables.invalidate()
        let empty = tables.prepare([], counts: larger)
        #expect(empty)
        #expect(tables.imageBatches.isEmpty && tables.effects.isEmpty)
    }

    @Test func movedEffectsAndPatchedRotationsDoNotInvalidatePageBindings() {
        var tables = InstanceBatchTables(glBindings: true)
        let old = fixture()
        var moved = old
        moved[4].rect.x += 7
        moved[5].params.x = 0.25
        moved[10].params.x += 3
        let initial = tables.prepare(old, counts: counts)
        #expect(initial)
        let movedOnly = tables.prepare(moved, counts: counts, previous: old)
        #expect(!movedOnly)
        compare(tables, moved, pages: counts)
        var changed = moved
        changed[10].fill.w = 0.5
        changed[15].params.x = 2
        let rebound = tables.prepare(changed, counts: counts, previous: moved)
        #expect(rebound)
        #expect(tables.resumedAt == 15 && !tables.usesMissingImagePage)
        compare(tables, changed, pages: counts)
    }

    @Test func shadowAndHashDiffHintsPreserveEveryPrefixTable() {
        let old = Array(repeating: fixture(), count: 12).flatMap { $0 }
        let env = UploadEnvironment(RenderFrame(width: 100, height: 100), device: 1, bufferGen: 3, bufferSize: 65536)
        for shadow in [true, false] {
            let previous = InstanceWritePlan(previous: nil, instances: old, stream: nil,
                                             environment: env, keepShadow: shadow)
            for index in [63, 64, 126, 128, 160, old.count - 1, old.count] {
                var tables = InstanceBatchTables(glBindings: true)
                tables.batch(old, counts: counts)
                var next = old
                if index == old.count { next.append(item(KIND_GLYPH, page: 2)) }
                else { next[index] = item(KIND_EFFECT, x: 0.75) }
                let delta = InstanceWritePlan(previous: previous.baseline, instances: next, stream: nil,
                                              environment: env, keepShadow: shadow)
                tables.prepare(next, counts: counts, diff: delta.outcome)
                compare(tables, next, pages: counts)
                if index > 64 && delta.outcome.rebatch { #expect(tables.resumedAt > 0) }
            }
        }
    }
}
