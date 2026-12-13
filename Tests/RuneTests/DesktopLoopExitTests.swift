#if os(macOS) || os(Linux) || os(Windows)
import Testing
@testable import Rune

@Suite("Desktop run-loop errors and GPU shutdown")
struct DesktopLoopExitTests {
    private struct RunFailure: Error, CustomStringConvertible {
        let description: String
    }

    @Test func drainedShutdownReturnsToTheUsualExitPath() {
        let failure: Result<Void, any Error> = .failure(RunFailure(description: "startup window"))
        #expect(DesktopLoopExit.action(.drained, result: .success(())) == .drained)
        #expect(DesktopLoopExit.action(.drained, result: failure) == .drained)
        #expect(DesktopLoopExit.action(.drained, result: .success(()), pixelCheckFailed: true) == .drained)
    }

    @Test func timedOutWorkersSkipDestructorsWithoutLosingTheRunStatus() {
        let timeout = Int(WarmMachine.shutdownTimeoutSeconds)
        let note = "rune: 2 GPU warm-up thread(s) did not finish within \(timeout) s before exit; ending process without destructors"
        let outcome = WarmMachine.ShutdownOutcome.timedOut(remaining: 2)
        #expect(DesktopLoopExit.action(outcome, result: .success(())) == .endProcess(code: 0, message: note))
        #expect(DesktopLoopExit.action(outcome, result: .success(()), pixelCheckFailed: true)
            == .endProcess(code: 3, message: note))
        let check = ToolingCheckFailed("pixel comparison failed")
        #expect(DesktopLoopExit.action(outcome, result: .failure(check)) == .endProcess(code: 3, message: note))
        let failure = RunFailure(description: "run: display connection lost")
        #expect(DesktopLoopExit.action(outcome, result: .failure(failure)) ==
            .endProcess(code: 1, message: "rune: \(failure)\n\(note)"))
        #expect(DesktopLoopExit.action(outcome, result: .failure(failure), pixelCheckFailed: true)
            == .endProcess(code: 1, message: "rune: \(failure)\n\(note)"))
    }

    #if os(Linux) || os(Windows)
    @Test func creationAndEventPumpFailuresKeepTheNativeCause() {
        #expect(DesktopWindowError.eventLoop("no available video device").description ==
            "event loop: no available video device")
        #expect(DesktopWindowError.run("GetMessageW failed").description == "run: GetMessageW failed")
        #expect(DesktopWindowError.run("event wait failed", displayError: "").description == "run: event wait failed")
        for reason in ["Protocol error 2 on object wl_surface@7", "Broken pipe (os error 32)"] {
            #expect(DesktopWindowError.run("quit", displayError: reason).description ==
                "run: the display connection failed: \(reason)")
        }
    }

    #if canImport(CRuneOffscreenGL)
    @Test func pendingWorkerCountIsCapturedBeforeTheSlotUnlocks() throws {
        let slot = OpenGLWarmup()
        do {
            let workers = try [#require(slot.registerWorker()), #require(slot.registerWorker())]
            withExtendedLifetime(workers) {
                #expect(slot.shutdownOutcome(timeout: 0) == .timedOut(remaining: 2))
                #expect(!slot.shutdown(timeout: 0))
                #expect(slot.registerWorker() == nil)
            }
        }
        #expect(slot.shutdownOutcome(timeout: 0) == .drained)
        slot.reopen()
        #expect(slot.registerWorker() != nil)
    }
    #endif
    #endif
}
#endif
