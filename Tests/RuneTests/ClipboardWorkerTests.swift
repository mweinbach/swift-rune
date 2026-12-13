#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Clipboard worker retirement and detached native ownership", .serialized)
struct ClipboardWorkerTests {
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var owned = false
        private var connection: UInt64 = 0
        private var releases = 0
        private var calls = 0
        var releaseCount: Int { lock.withLock { releases } }
        var callCount: Int { lock.withLock { calls } }
        func setOwner(_ flag: Bool) { lock.withLock { owned = flag } }
        func countRequest() { lock.withLock { calls += 1 } }
        func disconnect() { lock.withLock { connection &+= 1 } }
        func open() -> ClipboardWorker.Session {
            let generation = lock.withLock { connection }
            return .init(pump: { [self] in lock.withLock { owned } },
                         close: { [self] in lock.withLock { releases += 1 } },
                         alive: { [self] in lock.withLock { connection == generation } })
        }
    }

    private func waitUntil(_ test: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + 3
        while !test(), ProcessInfo.processInfo.systemUptime < end {
            Thread.sleep(forTimeInterval: 0.002)
        }
        return test()
    }

    @Test func noDeadlineDefersBackendCreationAndKeepsItOpen() {
        let state = State(), worker = ClipboardWorker()
        let probe = ClipboardWorker(open: state.open)
        defer { probe.shutdown() }
        #expect(!probe.running && !worker.running)
        #expect(probe.keepAlive == nil)
        #expect(probe.perform { probe.isCurrent && probe.perform { true } })
        let empty: String? = probe.performSync { nil }
        #expect(empty == nil && probe.running)
        #expect(state.releaseCount == 0 && probe.starts == 1)
        probe.shutdown()
        #expect(!probe.running && state.releaseCount == 1)
    }

    @Test func deadlineRetiresIdleSessionAndRestartsOnNextPaste() {
        let state = State(), worker = ClipboardWorker(open: state.open)
        defer { worker.shutdown() }
        worker.keepAlive = .milliseconds(15)
        for generation in 1...2 {
            #expect(worker.perform { worker.starts } == UInt64(generation))
            #expect(waitUntil { !worker.running })
            #expect(state.releaseCount == generation)
        }
    }

    @Test func selectionAndPendingSecretPreventRetirementIndependently() {
        let state = State(), worker = ClipboardWorker(open: state.open)
        defer { worker.shutdown() }
        worker.keepAlive = .zero
        state.setOwner(true)
        worker.perform { state.countRequest() }
        Thread.sleep(forTimeInterval: 0.03)
        #expect(worker.running && state.releaseCount == 0)
        worker.setSecretHold(true)
        state.setOwner(false)
        worker.wake()
        Thread.sleep(forTimeInterval: 0.03)
        #expect(worker.running && state.releaseCount == 0)
        worker.setSecretHold(false)
        #expect(waitUntil { !worker.running })
        #expect(state.releaseCount == 1)
    }

    @Test func ownershipLossAloneWakesAnIdleOwner() {
        let state = State(), worker = ClipboardWorker(open: state.open)
        defer { worker.shutdown() }
        state.setOwner(true)
        worker.keepAlive = .milliseconds(15)
        worker.perform { state.countRequest() }
        Thread.sleep(forTimeInterval: 0.04)
        #expect(worker.running && state.releaseCount == 0)
        state.setOwner(false)
        worker.wake()
        #expect(waitUntil { !worker.running })
        #expect(worker.starts == 1 && state.releaseCount == 1)
    }

    @Test func enablingKeepAliveOnAlreadyParkedWorkerHonorsPriorIdleTime() {
        let state = State(), worker = ClipboardWorker(open: state.open)
        defer { worker.shutdown() }
        worker.perform { state.countRequest() }
        Thread.sleep(forTimeInterval: 0.03)
        #expect(worker.running)
        worker.keepAlive = .milliseconds(10)
        #expect(waitUntil { !worker.running })
        #expect(state.releaseCount == 1)
    }

    @Test func maximumTimeoutAndDeadConnectionDoNotLoseTheNextRequest() {
        let state = State(), worker = ClipboardWorker(open: state.open)
        defer { worker.shutdown() }
        worker.keepAlive = .seconds(Int64.max)
        worker.perform { state.countRequest() }
        state.disconnect()
        worker.perform { state.countRequest() }
        #expect(waitUntil { state.releaseCount == 1 })
        #expect(worker.running && worker.starts == 1)
        #expect(state.callCount == 2)
    }

    @Test func zeroTimeoutCompetingRequestsAllRunExactlyOnce() {
        let state = State(), worker = ClipboardWorker(open: state.open)
        defer { worker.shutdown() }
        worker.keepAlive = .zero
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            for _ in 0..<8 { worker.perform { state.countRequest() } }
        }
        #expect(state.callCount == 512)
        #expect(waitUntil { !worker.running })
        #expect(worker.starts == UInt64(state.releaseCount))
    }

    @Test func stalledBackendCannotBlockShutdownOrRunExpiredDirectRequests() {
        let state = State()
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let worker = ClipboardWorker {
            started.signal()
            _ = release.wait(timeout: .now() + 5)
            return state.open()
        }
        defer { release.signal(); worker.shutdown() }
        worker.submit { state.countRequest() }
        #expect(started.wait(timeout: .now() + 2) == .success)
        let tooLate: Int? = worker.direct(timeout: 0.02) { state.countRequest(); return 10 }
        #expect(tooLate == nil)
        worker.shutdown()
        #expect(worker.running && state.releaseCount == 0)
        release.signal()
        #expect(waitUntil { !worker.running })
        #expect(state.releaseCount == 1 && state.callCount == 1)
    }

    @Test func reentrantShutdownFinishesTheCurrentBatch() {
        let state = State(), worker = ClipboardWorker(open: state.open)
        defer { worker.shutdown() }
        let answer = worker.perform {
            worker.shutdown()
            return worker.performSync { 37 }
        }
        #expect(answer == 37)
        #expect(waitUntil { !worker.running })
        #expect(state.releaseCount == 1)
    }

    #if os(Linux)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_DETACHED_CLIPBOARD"] == "1"))
    func detachedSelectionKeepsWorkerUntilReplacementAndResolvesOnlyRequestedMIME() throws {
        let state = State(), board = Clipboard.shared
        let previous = Clipboard.keepAlive
        defer {
            board.clear()
            Clipboard.shutdownNative()
            Clipboard.setKeepAlive(previous)
        }
        Clipboard.setKeepAlive(.milliseconds(15))
        let offer = ClipboardOffer().text("clipboard")
            .mimeLazy("application/x-payload") {
                state.countRequest()
                return Data([0, 1, 2, 3])
            }
            .onLost { state.disconnect() }
        try clipboardWriteFormats(offer).get()
        #expect(clipboardAvailableFormats() == offer.formats)
        #expect(clipboardReadFormat(ClipboardMIME.textPlain) == Data("clipboard".utf8))
        #expect(state.callCount == 0)
        #expect(clipboardReadFormat("application/x-payload") == Data([0, 1, 2, 3]))
        #expect(state.callCount == 1)
        board.setPrimaryOffer(ClipboardOffer().text("selection").mime("application/x-type", Data([4, 5])))
        #expect(clipboardReadPrimary() == "selection")
        #expect(clipboardReadPrimaryFormat("application/x-type") == Data([4, 5]))
        board.clear()
        #expect(clipboardReadPrimary() == "selection")
        #expect(Clipboard.workerStarted)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_DETACHED_CLIPBOARD"] == "1"))
    func secretExpiresAndWorkerRetiresAfterTheWipe() {
        let previous = Clipboard.keepAlive
        defer {
            Clipboard.shutdownNative()
            Clipboard.setKeepAlive(previous)
        }
        Clipboard.setKeepAlive(.zero)
        let hold = Clipboard.shared.writeSecret("temporary", ttlSeconds: 0.1)
        #expect(hold.state == .holding)
        #expect(Clipboard.workerStarted)
        #expect(waitUntil { hold.state == .cleared })
        #expect(waitUntil { !Clipboard.workerStarted })
    }
    #endif
}
#endif
