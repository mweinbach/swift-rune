import Testing
@testable import Rune

@Suite("GPU recovery across native drawing turns")
struct WindowRecoveryTests {
    private struct Unavailable: Error {}

    @Test func replacingResetsNeitherLossBudgetNorNeedForARealPaint() {
        var recovery = WindowDeviceRecovery()
        var modes: [GpuMode] = []
        for t in [0.0, 1.0, 2.0] {
            let result = recovery.step(at: t, policy: .automatic, software: true) { modes.append($0) }
            #expect(result == .ready)
            #expect(recovery.attempts.recoveryPaintDue(lost: false, waiting: false))
            recovery.presented()
            #expect(!recovery.attempts.recoveryPaintDue(lost: false, waiting: false))
        }
        #expect(modes == [.hardware, .hardware, .software])
        #expect(recovery.attempts.mode == .software)
    }

    @Test func noEarlyWakeRetriesAndTheLastErrorIsPermanent() throws {
        var recovery = WindowDeviceRecovery()
        var tries = 0
        func fail(_ mode: GpuMode) throws { tries += 1; throw Unavailable() }
        let first = recovery.step(at: 2, policy: .automatic, software: false, replace: fail)
        #expect(first == .retry(at: 2.1))
        for _ in 0..<24 {
            let early = recovery.step(at: 2.09, policy: .automatic, software: false, replace: fail)
            #expect(early == first)
        }
        #expect(tries == 1)
        let final = recovery.step(at: 2.1, policy: .automatic, software: false, replace: fail)
        let message = try #require(recovery.failure)
        #expect(final == .giveUp(message))
        #expect(tries == 2 && recovery.deadline == nil)
        let later = recovery.step(at: 302, policy: .automatic, software: true, replace: fail)
        #expect(later == final)
        #expect(tries == 2)
    }

    @Test func repeatedHardwareLossGivesUpUnlessQuietTimeEarnsAnotherAttempt() {
        for delay in [2.0, 301.0] {
            var recovery = WindowDeviceRecovery()
            var attempts = 0
            for t in [0.0, 1.0, delay] {
                _ = recovery.step(at: t, policy: .pinned, software: true) { _ in attempts += 1 }
                recovery.presented()
            }
            #expect((recovery.failure != nil) == (delay < 300))
            #expect(attempts == (delay < 300 ? 2 : 3))
        }
    }
}
