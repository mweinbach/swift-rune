import Testing
@testable import Rune

struct RenderFrameProfileTests {
    @Test func onlyExplicitValuesForcePipelineSelection() {
        let quiet = RenderFrameProfile([:])
        #expect(quiet.pinned == nil)
        #expect(!quiet.reportPack && !quiet.reportPins)
        quiet.record(split: 91, whole: 42)
        #expect(quiet.takeReports().isEmpty)
        #expect(RenderFrameProfile(["RUNE_PINNED": "off"]).pinned == false)
        #expect(RenderFrameProfile(["RUNE_PINNED": "all"]).pinned == true)
        let passive = RenderFrameProfile(["RUNE_PINNED": ""])
        #expect(passive.pinned == nil && passive.reportPins)
    }

    @Test func countersAreDrainedOnFirstAndEverySixtiethFrame() {
        let profile = RenderFrameProfile(["RUNE_PINNED": "off", "RUNE_GLYPH_PACK_STATS": "0"])
        #expect(profile.takeReports() == ["rune-pinned: 0 instances split into runs, 0 drawn unsplit (frame 0)"])
        var local = GlyphPackStats()
        local.actualUploadSpans = 1
        local.actualUploadBytes = 96
        profile.record(split: 2, whole: 10)
        profile.merge(local)
        for _ in 1..<60 { #expect(profile.takeReports().isEmpty) }
        profile.record(split: 3, whole: 4)
        profile.merge(local)
        var expected = local
        expected.merge(local)
        #expect(profile.takeReports() == [
            "rune-pinned: 5 instances split into runs, 14 drawn unsplit (frame 60)",
            "rune-glyph-pack (frame 60): \(expected.formatSummary())"
        ])
        for _ in 61..<120 { #expect(profile.takeReports().isEmpty) }
        #expect(profile.takeReports() == ["rune-pinned: 0 instances split into runs, 0 drawn unsplit (frame 120)"])
    }

    @Test func emptyPacksAreSilentAndDrawsWithoutUploadsStillReport() {
        let profile = RenderFrameProfile(["RUNE_GLYPH_PACK_STATS": ""])
        profile.record(split: 120, whole: 0)
        var local = GlyphPackStats()
        local.emittedDraws = 1
        profile.merge(local)
        #expect(profile.takeReports() == ["rune-glyph-pack (frame 0): \(local.formatSummary())"])
        for _ in 1...60 { #expect(profile.takeReports().isEmpty) }
    }
}
