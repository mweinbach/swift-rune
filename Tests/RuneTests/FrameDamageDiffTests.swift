import Testing
@testable import Rune

@Suite("Surface damage prefix, sparse changes and bounded working set")
struct FrameDamageDiffTests {
    private let size: (UInt32, UInt32) = (1_600, 1_000)

    private func box(_ x: Float, _ y: Float, _ tag: Float) -> RenderInstance {
        RenderInstance(rect: SIMD4(x, y, 10, 14), fill: SIMD4(tag, 0.2, 0.5, 1), params: SIMD4(0, KIND_RECT, 0, 1))
    }

    private func glyph(_ i: Int) -> RenderInstance {
        let x = 120 + Float(i % 80) * 8
        let y = 80 + Float(i / 80) * 10
        return RenderInstance(rect: SIMD4(x, y, 8, 12), fill: SIMD4(Float(i + 100), 0.9, 0.9, 1),
                              params: SIMD4(0, KIND_GLYPH, 0, 1))
    }

    private func check(_ old: [RenderInstance], _ new: [RenderInstance],
                       _ scratch: inout FrameDamageScratch) -> FrameDamageArea {
        let fast = FrameDamage.changed(oldFull: old, newFull: new, size: size, scratch: &scratch)
        var reference = FrameDamageScratch()
        let general = FrameDamage.changedWithOcclusion(old: old, new: new, size: size, scratch: &reference,
                                                       allowOcclusion: true, allowFast: false)
        #expect(fast == general.area)
        return fast
    }

    @Test func unchangedDiffRecordsTheSyntheticPixelOnlyUntilResetOrANewFrame() {
        var damage = FrameDamage()
        let clear = SIMD4<Float>(0, 0, 0, 1)
        func draw(_ size: (UInt32, UInt32), fade: Float = 0) -> FrameDamagePlan {
            damage.planWithImages(previous: [], instances: [], size: size, clear: clear, swap: 1,
                                  fadeStops: SIMD2(fade, 0), forceWholeFrames: false).plan
        }
        _ = draw(size)
        #expect(!damage.syntheticPresent)
        let part = FrameDamagePlan.part(draw: [SIMD4(0, 0, 1, 1)], present: [SIMD4(0, 0, 1, 1)])
        #expect(draw(size, fade: -0.0) == part)
        #expect(damage.syntheticPresent && damage.seen == nil)
        #expect(draw((0, 0)) == .all("empty"))
        #expect(!damage.syntheticPresent)
        _ = draw(size)
        #expect(draw(size) == part)
        #expect(damage.syntheticPresent)
        damage.reset()
        #expect(!damage.syntheticPresent)
    }

    @Test func distantAndMediumEditsSkipTheFullHashMap() throws {
        var old = (0..<4_096).map(glyph)
        old[40] = box(20, 60, 1)
        old[4_076] = box(1_420, 920, 3)
        var new = old
        new[40].fill.x = 2
        new[4_076].fill.x = 4
        var scratch = FrameDamageScratch()
        guard case .rects(let rects) = check(old, new, &scratch) else {
            Issue.record("Two distant changes must fit in tight rectangles")
            return
        }
        #expect(rects.count == 2)
        #expect(scratch.counts.capacity == 0)
        #expect(scratch.oldHashes.capacity == 0 && scratch.newHashes.capacity == 0)
        for index in 800..<1_120 { new[index].fill.x += 1_000 }
        _ = check(old, new, &scratch)
        #expect(scratch.counts.capacity == 0)
        #expect(scratch.diffs.count == 322)
        for i in 0..<64 {
            new[1_600 + i] = box(10, 10, 99)
            old[1_600 + i] = box(10, 10, 98)
        }
        _ = check(old, new, &scratch)
        #expect(scratch.counts.capacity == 0)
    }

    @Test func reorderAndLayerBoundaryChangesUseTheGeneralPath() {
        let a = box(10, 10, 0), b = box(20, 10, 1)
        var scratch = FrameDamageScratch()
        guard case .rects(let rects) = check([a, b], [b, a], &scratch) else {
            Issue.record("A local reorder can be bounded by the middle union")
            return
        }
        #expect(rects.count == 1)
        #expect(scratch.counts.count == 2)
        var layer = RenderInstance(rect: SIMD4(0, 0, 60, 80), fill: SIMD4(1, 1, 1, 1),
                                   params: SIMD4(0, KIND_LAYER, 0, 0))
        let close = RenderInstance(params: SIMD4(0, KIND_LAYER_END, 0, 0))
        let old = [layer, a, b, close]
        layer.fill.w = 0.4
        _ = check(old, [layer, a, b, close], &scratch)
        #expect(scratch.oldHashes.count == 1)
        let blur = RenderInstance(rect: SIMD4(5, 5, 30, 30), params: SIMD4(1, KIND_BACKDROP_BLUR, 0, 1))
        let unsafe = check([a, blur], [blur, a], &scratch)
        #expect(unsafe == .all)
    }

    @Test func trimAcrossBlockAlignmentsCountsBytesInsteadOfFloatEquality() {
        let stream = (0..<513).map(glyph)
        var failures = 0
        for count in [0, 1, 2, 15, 31, 63, 64, 65, 127, 128, 129, 256, 511, 513] {
            let old = Array(stream.prefix(count))
            for position in 0...count {
                var new = old
                if position < count { new[position].params.x = -0.0 }
                let suffix = max(0, count - position - 1)
                let none = FrameDamage.trimCommonEdges(old, new, skipPrefix: 0)
                let trusted = FrameDamage.trimCommonEdges(old, new, skipPrefix: position)
                if none != (position, suffix) || none != trusted { failures += 1 }
                new.insert(box(23, 8, 9), at: position)
                let inserted = FrameDamage.trimCommonEdges(old, new, skipPrefix: position / 2)
                if inserted != (position, suffix) { failures += 1 }
            }
        }
        #expect(failures == 0)
    }

    @Test func lengthDeltaAndPaneSwapBoundTheAmountHashed() {
        let stream = (0..<8_192).map(glyph)
        var scratch = FrameDamageScratch()
        _ = check(stream, [], &scratch)
        _ = check([], stream, &scratch)
        #expect(scratch.counts.capacity == 0)
        #expect(scratch.oldHashes.capacity == 0 && scratch.newHashes.capacity == 0)
        var other = stream
        for i in other.indices { other[i].fill.z = 0.4 }
        _ = check(stream, other, &scratch)
        #expect(scratch.oldHashes.count <= FrameDamage.manyLimit + 1)
        #expect(scratch.newHashes.count <= FrameDamage.manyLimit)
        #expect(scratch.counts.count <= FrameDamage.manyLimit * 2 + 1)
    }

    @Test func capacitiesShrinkAfterExactlySixtyFourConsecutiveSmallFrames() {
        let middle = (0..<4_096).map(glyph)
        let before = [box(10, 10, 1)] + middle + [box(1_500, 900, 3)]
        let after = [box(10, 10, 2), box(10, 10, 2.5)] + middle + [box(1_500, 900, 4)]
        var scratch = FrameDamageScratch()
        func large() { _ = FrameDamage.changed(oldFull: before, newFull: after, size: size, scratch: &scratch) }
        func small() {
            _ = FrameDamage.changed(oldFull: [before[0]], newFull: [after[0]], size: size, scratch: &scratch)
        }
        large()
        let peak = scratch.counts.capacity
        #expect(peak > 2_048 && scratch.oldHashes.capacity > 2_048 && scratch.newHashes.capacity > 2_048)
        for _ in 0..<63 { small() }
        #expect(scratch.counts.capacity == peak)
        large()
        #expect(scratch.smallFrames == 0)
        for _ in 0..<63 { small() }
        #expect(scratch.counts.capacity == peak)
        small()
        let steady = scratch.counts.capacity
        #expect(steady < peak)
        #expect(scratch.oldHashes.count == 0 && scratch.counts.isEmpty)
        for _ in 0..<128 { small() }
        #expect(scratch.counts.capacity == steady)
        #expect(scratch.smallFrames == 0)
    }
}
