import Testing
@testable import Rune

@Suite("Windows CPU presentation")
struct WindowsCPUUploadTests {
    @Test func acceptedUnchangedFramesAndFailuresDoNotCountAsDraws() {
        typealias Outcome = WindowsCPUUpload.Outcome
        #expect(Outcome(rawValue: -1) == .retry)
        #expect(Outcome(rawValue: 0) == .unavailable)
        #expect(Outcome(rawValue: 1) == .copied)
        #expect(Outcome(rawValue: 2) == .submitted)
        #expect(Outcome(rawValue: 3) == .unchanged)
        #expect(Outcome(rawValue: 4) == nil)
        for rejected in [Outcome.retry, .unavailable] {
            #expect(!rejected.accepted && !rejected.blitted)
        }
        #expect(Outcome.unchanged.accepted && !Outcome.unchanged.blitted)
        for copied in [Outcome.copied, .submitted] {
            #expect(copied.accepted && copied.blitted)
        }
    }

    @Test func packingClampsEdgesAndRejectsIncompleteRectangles() {
        var state = WindowsCPUUpload()
        state.prepare(visible: [[], [1, 2, .max, .max], [0, 1, 2, 3, 4]],
                      plan: CpuBootUploadPlan(blit: nil, uploads: []))
        #expect(state.damage == [1, 2, Int32.max, Int32.max])
        #expect(state.strips.isEmpty && state.scroll.isEmpty)
        state.prepare(visible: [], plan: CpuBootUploadPlan(blit: nil, uploads: []))
        #expect(state.damage.isEmpty && state.strips.isEmpty && state.scroll.isEmpty)
    }
}
