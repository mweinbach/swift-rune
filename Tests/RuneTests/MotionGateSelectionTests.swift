import Testing
@testable import Rune

@Suite("Motion diagnostics path identity and sample selection")
struct MotionGateSelectionTests {
    @Test func upperMedianAgreesWithOrderedSamplesAcrossRepeatsAndUnevenSizes() {
        var seed: UInt64 = 0xC011AB1E
        for n in 1...100 {
            var sample = (0..<n).map { _ -> Float in
                seed = seed &* 6_364_136_223_846_793_005 &+ 1
                return Float((seed >> 48) % 29) * 0.0625
            }
            let sorted = sample.sorted()
            let expected = sorted[n / 2]
            #expect(motionGateMedianStep(&sample) == expected)
            #expect(sample.sorted() == sorted)
        }
        var ascending = (0..<4096).map { Float($0) }
        var descending = Array(ascending.reversed())
        var tied = [Float](repeating: 0.25, count: 4096)
        #expect(motionGateMedianStep(&ascending) == 2048)
        #expect(motionGateMedianStep(&descending) == 2048)
        #expect(motionGateMedianStep(&tied) == 0.25)
    }

    @Test func shortNamesKeepAnonymousSegmentsAndExactComponents() {
        for path in ["", "/", "#1", "root", "#1/item", "#1/#2/#3",
                     "root/child/#0/leaf/#4", "/a///b/#5", "r/a/#x/b/あ"] {
            let segments = path.split(separator: "/", omittingEmptySubsequences: false)
            let begin = segments.indices.filter { !segments[$0].hasPrefix("#") }.suffix(2).first ?? 0
            #expect(motionGateShort(path) == segments[begin...].joined(separator: "/"))
        }
        #expect(motionGateRekeyed("x/e\u{301}/#a", "x/é/#a"))
        #expect(motionGateRekeyed("x/old/y (leaving)", "x/new/y"))
        #expect(!motionGateRekeyed("x/old/y", "x/old/y (leaving)"))
        #expect(!motionGateRekeyed("x/old/y", "x/new/y/"))
        #expect(!motionGateRekeyed("x/old/y", "x/new/z"))
        #expect(motionGateHead("e\u{301}abc", 1) == "e")
        #expect(motionGateHead("a🦊bc", 2) == "a🦊")
    }
}
