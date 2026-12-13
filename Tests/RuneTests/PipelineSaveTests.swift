#if os(Linux) || os(Android) || canImport(Darwin)
import Foundation
import Dispatch
import Testing
@testable import Rune

@Suite("Pipeline cache save and release coordination")
struct PipelineSaveTests {
    private typealias Coordinator = PipelineCache.SaveCoordinator

    @Test func handleBorrowReleaseAndContendedReopen() {
        var state: PipelineCache.HandleState<Int> = .open(1)
        #expect(state.step(.acquire) == .use(1, discard: nil))
        #expect(state.step(.release(canReleaseNow: false)) == .deferUntilSaved)
        #expect(state.step(.saveDrained) == .dropOutsideLock(1))
        #expect(state.step(.saveDrained) == .noop)
        #expect(state.step(.release(canReleaseNow: true)) == .noop)
        #expect(state.step(.acquire) == .reopen)
        #expect(state.step(.installReopened(2, stale: true)) == .retryReopen(discard: 2))
        #expect(state.step(.installReopened(3, stale: false)) == .use(3, discard: nil))
        #expect(state.step(.installReopened(4, stale: true)) == .use(3, discard: 4))
        #expect(state.step(.installReopened(5, stale: false)) == .use(3, discard: 5))
        #expect(state.step(.release(canReleaseNow: true)) == .dropOutsideLock(3))
    }

    @Test func coalescesChangesSkipsKnownContentAndRetriesAborts() throws {
        let hash = Array(repeating: UInt8(3), count: 32)
        let c = Coordinator(initialHash: hash)
        #expect(c.tryBeginFlush() == nil)
        #expect(!c.shouldWrite(hash))
        c.markDirty()
        let first = try #require(c.tryBeginFlush())
        #expect(!c.hasPending && c.tryBeginFlush() == nil)
        c.markDirty()
        c.markDirty()
        let next = c.finishStep(generation: first, outcome: .persisted(hash: hash, wroteDisk: false))
        #expect(next == .again(first + 2))
        #expect(c.reopenGeneration == 0)
        #expect(c.finishStep(generation: first + 2, outcome: .persisted(hash: hash, wroteDisk: true))
                == .done(ticket: nil))
        #expect(!c.hasPending && !c.shouldWrite(hash))
        #expect(c.reopenGeneration == 1)
        c.markDirty()
        let dirty = try #require(c.tryBeginFlush())
        c.abortFlush()
        #expect(c.tryBeginFlush() == dirty)
        #expect(c.finishStep(generation: dirty, outcome: .failed) == .done(ticket: nil))
        #expect(c.hasPending && c.shouldWrite([1]))
        #expect(c.tryBeginFlush() == dirty)
        #expect(c.finishStep(generation: dirty, outcome: .cleared) == .done(ticket: nil))
        #expect(c.tryBeginFlush() == nil)
        c.clearLastHash()
        #expect(c.shouldWrite(hash) && c.reopenGeneration == 2)
    }

    @Test func dirtyReleaseTicketsCancelWhenSomeoneBorrowsOrPins() throws {
        let c = Coordinator()
        #expect(c.requestRelease() == .releaseNow)
        c.beginBorrow()
        c.markDirty()
        #expect(c.requestRelease() == .pinned)
        c.endBorrow()
        guard case .flushThenRelease(let ticket) = c.requestRelease() else {
            Issue.record("Dirty cache did not request a save"); return
        }
        #expect(!c.canRelease(ticket))
        let generation = try #require(c.tryBeginFlush())
        #expect(c.requestRelease() == .deferredToSave)
        c.beginBorrow()
        c.endBorrow()
        #expect(c.finishStep(generation: generation, outcome: .cleared) == .done(ticket: nil))
        #expect(!c.canRelease(ticket))
        #expect(c.requestRelease() == .releaseNow)
        c.markDirty()
        guard case .flushThenRelease(let current) = c.requestRelease() else {
            Issue.record("Second dirty generation lost its release ticket"); return
        }
        #expect(c.clearUnpersistableDirty(ticket) == false)
        #expect(c.clearUnpersistableDirty(current))
        #expect(c.canRelease(current))
        if case .alreadyClean(let cleanTicket) = c.tryBeginSpawn(ticket: current) {
            #expect(cleanTicket == current)
        } else { Issue.record("Expected an immediate release for a clean cache") }
        c.pinExternal()
        #expect(c.requestRelease() == .pinned && !c.canRelease(current))
    }

    @Test func staleReopenNeverClearsANewerPersistedHash() throws {
        let hash = Array(repeating: UInt8(7), count: 32)
        let c = Coordinator(initialHash: hash)
        c.markDirty()
        let generation = try #require(c.tryBeginFlush())
        #expect(c.finishStep(generation: generation, outcome: .persisted(hash: hash, wroteDisk: true))
                == .done(ticket: nil))
        c.noteReopened(loadedHash: nil, expectedGeneration: 0, external: false)
        #expect(!c.shouldWrite(hash))
        #expect(c.requestRelease() == .pinned)
        c.endBorrow()
        c.noteReopened(loadedHash: nil, expectedGeneration: 1, external: true)
        #expect(c.shouldWrite(hash) && c.requestRelease() == .pinned)
    }

    @Test func fastWorkerCompletingBeforePublicationDoesNotLoseDirtyChanges() {
        let c = Coordinator()
        c.markDirty()
        guard case .start(let first, _) = c.tryBeginSpawn() else {
            Issue.record("Could not start cache worker"); return
        }
        #expect(c.finishStep(generation: first, outcome: .cleared) == .done(ticket: nil))
        #expect(c.requestRelease() == .releaseNow)
        c.markDirty()
        #expect(c.requestRelease() == .deferredToSave)
        guard case .respawn(let ticket) = c.finishSpawn(PipelineCache.Worker({})) else {
            Issue.record("Pending writes were dropped by a fast worker"); return
        }
        guard case .start(let next, let previous) = c.tryBeginSpawn(ticket: ticket) else {
            Issue.record("Save did not restart"); return
        }
        previous?.join()
        #expect(c.finishSpawn(PipelineCache.Worker({})) == .done)
        #expect(c.finishStep(generation: next, outcome: .cleared) == .done(ticket: ticket))
        #expect(ticket.map { c.canRelease($0) } == true)
        c.shutdownAndJoin()
    }

    @Test func deadlineIncludesFinalReleaseAndReportsFailedWrites() {
        let c = Coordinator()
        c.markDirty()
        guard case .start(let generation, _) = c.tryBeginSpawn() else {
            Issue.record("Missing worker"); return
        }
        let waiting = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let worker = PipelineCache.Worker {
            _ = c.finishStep(generation: generation, outcome: .cleared)
            waiting.signal()
            release.wait()
        }
        #expect(c.finishSpawn(worker) == .done)
        #expect(waiting.wait(timeout: .now() + 5) == .success)
        #expect(!c.waitForDrain(until: .distantPast))
        release.signal()
        #expect(c.waitForDrain(until: Date(timeIntervalSinceNow: 5)))
        c.markDirty()
        guard let retry = c.tryBeginFlush() else {
            Issue.record("A normal drain must leave the coordinator reusable"); return
        }
        #expect(c.finishStep(generation: retry, outcome: .failed) == .done(ticket: nil))
        #expect(!c.waitForDrain(until: Date(timeIntervalSinceNow: 5)))
        c.shutdownAndJoin()
    }

    @Test func failedCreationAndShutdownDoNotStrandALateWorker() {
        let c = Coordinator()
        c.markDirty()
        guard case .start = c.tryBeginSpawn() else { Issue.record("Missing worker"); return }
        #expect(c.finishSpawn(nil) == .done)
        #expect(c.hasPending)
        guard case .start = c.tryBeginSpawn() else { Issue.record("Missing retry"); return }
        let released = DispatchSemaphore(value: 0)
        let joined = DispatchSemaphore(value: 0)
        let worker = PipelineCache.Worker { released.wait() }
        c.markShutdown()
        let joiner = PipelineCache.Worker {
            c.shutdownAndJoin()
            joined.signal()
        }
        #expect(c.finishSpawn(worker) == .done)
        #expect(joined.wait(timeout: .now()) == .timedOut)
        released.signal()
        #expect(joined.wait(timeout: .now() + 5) == .success)
        joiner.join()
        #expect(c.isShutdown)
        #expect(c.requestRelease() == .shuttingDown)
        c.markDirty()
        #expect(c.tryBeginFlush() == nil)
        if case .skip = c.tryBeginSpawn() {} else { Issue.record("Spawned a worker after shutdown") }
    }
}
#endif
