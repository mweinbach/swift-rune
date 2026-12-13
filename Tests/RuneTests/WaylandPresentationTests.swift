#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
import Testing
@testable import Rune

@Suite("Wayland presentation feedback")
struct WaylandPresentationTests {
    @Test func timespecTranslationChecksNanosecondsOverflowAndClockSkew() {
        func convert(_ clock: Int64, _ nanoseconds: Int64, _ hi: UInt32, _ lo: UInt32, _ sub: UInt32) -> Double? {
            var output: Double = 0
            return rune_linux_presentation_translate(120, clock, nanoseconds, hi, lo, sub, &output) ? output : nil
        }
        #expect(convert(10, 750_000_000, 0, 11, 250_000_000) == 120.5)
        #expect(convert(10, 250_000_000, 0, 9, 750_000_000) == 119.5)
        #expect(convert(1 << 32, 0, 1, 1, 0) == 121)
        #expect(convert(100, 0, 0, 40, 0) == 60)
        #expect(convert(100, 0, 0, 160, 0) == 180)
        #expect(convert(100, 0, 0, 160, 1) == nil)
        #expect(convert(100, 1, 0, 40, 0) == nil)
        #expect(convert(10, -1, 0, 10, 0) == nil)
        #expect(convert(10, 1_000_000_000, 0, 10, 0) == nil)
        #expect(convert(10, 0, 0, 10, 1_000_000_000) == nil)
        #expect(convert(.min, 0, .max, .max, 0) == nil)
    }

    @Test func supersedingCommitDeliversPendingOneShotAndClearsDemand() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(4, 4)) { _, _ in el().sizeFull() }
        #expect(rt.presentationHost(nil) == nil)
        rt.update { _, tx in
            tx.afterPresented { (state: inout Int, result, _) in
                if result.presentedAt == 4 { state += 1 }
            }
        }
        let clock = try #require(rt.presentationHost(nil))
        clock.submitted(.waylandPresentation(1), frameSeq: nil)
        clock.completeWaylandPresentation(1, outcome: .discarded)
        #expect(clock.hasPending && clock.claimWaylandDiscardRetry())
        #expect(!clock.claimWaylandDiscardRetry())
        clock.submitted(.waylandPresentation(2), frameSeq: nil)
        clock.completeWaylandPresentation(2, outcome: .presented(4))
        _ = rt.frame(at: 4)
        #expect(rt.state == 1)
        #expect(!clock.hasPending && !clock.wantsFeedback)
        #expect(rt.presentationHost(nil) == nil)
    }
}
#endif
