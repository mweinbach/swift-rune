import Foundation
import Rune
import Testing

@Suite("GPU frame counters and asynchronous samples")
struct FrameGpuStatsTests {
    @Test func wholeReasonsClassifyAndCheckMonotonicity() throws {
        var reasons = DamageWholeReasons()
        for reason in [
            "most of it changed", "many changed", "reordered", "surface forces whole",
            "legacy intel dx12", "dx12 warp", "whole frames", "not in place", "alpha",
            "compositor", "translucent clear", "drag resize sync", "kept behind",
            "no previous frame", "a new swap chain", "first", "size", "clear", "no copy or blit",
            "empty", "glyph atlas", "glyph atlas reset", "glyph atlas fill", "fade stops", "image",
            "retained pose", "retained pose arm", "whole",
            "layer", "backdrop blur", "effect", "surface", "damage gate", "apple tbdr area",
            "apple tbdr size", "low fill rate uma area", "new size, colour or swap chain",
            "scroll", "scroll blit", "mobile tbdr area", "mobile tbdr size",
        ] {
            reasons.recordReason(reason)
        }
        #expect(reasons == DamageWholeReasons(
            mostChanged: 4, manyChanged: 1, reordered: 1, layerOrEffect: 4, surfaceForcesWhole: 12,
            keptBehindOrInit: 11, glyphAtlas: 4, image: 1, retainedPose: 2, other: 1
        ))
        #expect(reasons.total == 41)
        var next = reasons
        next.recordReason("most of it changed")
        next.recordReason("many changed")
        let delta = try #require(next.checkedDelta(since: reasons))
        #expect(delta == DamageWholeReasons(mostChanged: 1, manyChanged: 1))
        #expect(delta.total == 2)
        #expect(reasons.checkedDelta(since: next) == nil)
        var full = DamageWholeReasons(mostChanged: .max, manyChanged: 1)
        full.recordReason("most of it changed")
        #expect(full.total == .max && full.mostChanged == .max)
    }

    @Test func producerChangeInvalidatesIntervals() throws {
        var old = DamageFastPathSnapshot().withProducer(10)
        old.recordFrame(damagePct: 12, wholeWhy: nil)
        old.recordFrame(damagePct: 100, wholeWhy: "most of it changed")
        #expect(old.partialFrames == 1 && old.wholeFrames == 1)
        #expect(old.totalFrames == 2 && old.damagePctSum == 112)
        var next = old
        next.recordFrame(damagePct: 8, wholeWhy: nil)
        next.recordFrame(damagePct: 150, wholeWhy: "surface forces whole")
        let delta = try #require(next.checkedDelta(since: old))
        #expect(delta.producerId == 0)
        #expect(delta.partialFrames == 1 && delta.wholeFrames == 1)
        #expect(delta.damagePctSum == 108 && delta.wholeReasons.surfaceForcesWhole == 1)
        #expect(next.withProducer(11).checkedDelta(since: old) == nil)
        #expect(old.checkedDelta(since: next) == nil)
        let encoded = try JSONEncoder().encode(next)
        #expect(try JSONDecoder().decode(DamageFastPathSnapshot.self, from: encoded) == next)
    }

    @Test func damageAreaClipsReversedAndOffscreenRectangles() {
        let size: (UInt32, UInt32) = (1000, 1000)
        let full = SIMD4<Int32>(0, 0, 1000, 1000)
        let quarter = SIMD4<Int32>(0, 0, 500, 500)
        #expect(damageAreaPct([], size: size) == 0)
        #expect(damageAreaPct([SIMD4(0, 0, 1, 1)], size: (1000, 1000)) == 1)
        #expect(damageAreaPct([SIMD4(0, 0, .max, .max)], size: (.max, .max)) == 25)
        #expect(damageAreaPct([SIMD4(0, 0, .max, .max)], size: (UInt32(Int32.max), UInt32(Int32.max))) == 100)
        #expect(damageAreaPct([full], size: (0, 1000)) == 0)
        #expect(damageAreaPct([full], size: size) == 100)
        #expect(damageAreaPct([quarter], size: size) == 25)
        #expect(damageAreaPct([quarter, SIMD4(500, 500, 1000, 1000)], size: size) == 50)
        #expect(damageAreaPct([SIMD4(-50, -50, 2000, 2000)], size: size) == 100)
        #expect(damageAreaPct([SIMD4(200, 200, 100, 100)], size: size) == 0)
        #expect(damageAreaPct([full, full], size: size) == 100)
        #expect(damageAreaPct([SIMD4(0, 0, 1, 1)], size: (1, 8)) == 13)
        let stats = FrameGpuStats(gpuUs: 420, drawCalls: 12, renderPasses: 2, damagePct: 180)
        #expect(stats.damagePct == 100)
    }
}
