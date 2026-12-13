import Foundation
import Testing
import RuneMotion
@testable import Rune
#if !os(WASI) && canImport(Dispatch)
import Dispatch
#endif

@Suite("Presenter executors and resource retirement")
struct PresenterExecutorTests {
    private typealias F = PresenterFixture

    @Test func inFlightFencesReleaseIndependentlyOfHitHistory() throws {
        let p = F.inline(F.config.withMaxInFlightGpuFrames(3))
        let card = F.card().withResourceFence(88).withResourceFence(88)
        let first = try #require(p.applySnapshot(F.snapshot([card]), nowS: 0))
        #expect(first.resourceFences == [88])
        #expect(p.activeFenceCount == 1)
        p.applySnapshot(F.snapshot([card]), nowS: 0.01)
        #expect(p.drainReleasedFences().isEmpty)
        let removal = F.patch(1).withStructural(.remove(id: 1))
        let removed = try #require(try p.applyPatch(removal, nowS: 0.02))
        #expect(p.drainReleasedFences().isEmpty)
        p.retireGpuFrame(first.frameId)
        #expect(p.drainReleasedFences().isEmpty)
        #expect(p.confirmPresented(removed.frameId, actualPresentS: 0.025))
        #expect(p.drainReleasedFences() == [88])
        #expect(p.activeFenceCount == 0)
        #expect(p.frame(first.frameId) != nil)
        #expect(p.drainReleasedFences().isEmpty)
    }

    @Test func releaseBackpressureBatchingAndRepin() throws {
        let p = F.inline(F.config.withMaxInFlightGpuFrames(1))
        var card = F.card()
        card.resourceFences = (1...5_050).map { ResourceFence(UInt64($0)) }
        p.applySnapshot(F.snapshot([card]), nowS: 0)
        p.applySnapshot(F.snapshot([]), nowS: 0.01)
        #expect(p.hasFenceBackpressure)
        #expect(p.pendingReleasedFenceCount == 5_050)
        p.applySnapshot(F.snapshot([F.card().withResourceFence(99)]), nowS: 0.02)
        #expect(p.drainReleasedFencesBatch(0).isEmpty)
        var collected: [ResourceFence] = []
        while p.pendingReleasedFenceCount > 0 {
            let next = p.drainReleasedFencesBatch(256)
            try #require(!next.isEmpty && next.count <= 256)
            collected.append(contentsOf: next)
        }
        #expect(collected == card.resourceFences.filter { $0 != 99 })
        #expect(!p.hasFenceBackpressure)
        p.shutdown()
        #expect(p.drainReleasedFences() == [99])
    }

    @Test func drainingALargeReleaseBatchCompactsTheRemainingStorage() {
        var queue = ReleasedFenceQueue()
        let all = (1...1_024).map { ResourceFence(UInt64($0)) }
        queue.pushFiltering(all) { _ in true }
        #expect(queue.pendingCapacity >= all.count)
        let batch = queue.drainBatch(1_020) { _ in true }
        #expect(batch == Array(all.prefix(1_020)))
        #expect(queue.pendingCount == 4)
        #expect(queue.pendingCapacity <= 64)
        let tail = queue.drainAll { _ in true }
        #expect(tail == Array(all.suffix(4)))
        #expect(queue.pendingCapacity == 0)
    }

    @Test func boundedFeedbackRetainsCriticalRequests() {
        var feedback: [PresenterFeedback] = []
        let request = PresenterFeedback.snapshotRequested(reason: .explicit)
        pushPresenterFeedback(request, into: &feedback, limit: 2)
        for i in 0..<100 {
            pushPresenterFeedback(.settled(frameId: FrameId(UInt64(i)), atS: 0), into: &feedback, limit: 2)
        }
        #expect(feedback == [request, .settled(frameId: 99, atS: 0)])
        pushPresenterFeedback(.resourcesReleased(fences: [19]), into: &feedback, limit: 2)
        pushPresenterFeedback(.settled(frameId: 100, atS: 0), into: &feedback, limit: 2)
        #expect(feedback == [request, .resourcesReleased(fences: [19])])
    }

    #if !os(WASI) && canImport(Dispatch)
    @Test func manualWorkerAndInlineAgreeOnEveryTransition() throws {
        let threaded = ThreadedPresenter(config: F.config, viewport: F.viewport, dpiScale: 1, pacing: .manual)
        let inline = F.inline()
        defer { threaded.shutdown() }
        let snapshot = F.snapshot([F.card().withResourceFence(5)])
        try threaded.submitSnapshot(snapshot, nowS: 0)
        inline.applySnapshot(snapshot, nowS: 0)

        func check() throws {
            try #require(threaded.sync())
            #expect(threaded.state == inline.state)
            #expect(threaded.latestFrame == inline.latestFrame)
            #expect(threaded.stats.submittedFrames == inline.stats.submittedFrames)
            #expect(threaded.activeFenceCount == inline.activeFenceCount)
            #expect(threaded.drainFeedback() == inline.drainFeedback())
        }
        try check()
        let move = F.patch(1, .setTranslation(id: 1, target: Vec2(150, 20), spring: F.spring))
        try threaded.submitPatch(move, nowS: 0.01)
        try inline.applyPatch(move, nowS: 0.01)
        try check()
        for t in [0.075, 0.2, 0.5, 1, 4] {
            try threaded.advanceTo(t)
            inline.advanceTo(t)
            try check()
        }
        let last = try #require(inline.latestFrame)
        try threaded.confirmPresented(last.frameId, actualPresentS: 4)
        inline.confirmPresented(last.frameId, actualPresentS: 4)
        try check()
        #expect(threaded.frameTiming(last.frameId) == inline.frameTiming(last.frameId))
        #expect(threaded.recentFrames.last?.isConfirmed == true)
        let query = HitQuery.hover(Vec2(160, 40), eventTimeS: 4.5)
        #expect(threaded.hitTest(query) == inline.hitTest(query))
        try threaded.notifyDeviceLost(2)
        inline.notifyDeviceLost(2)
        try check()
        threaded.shutdown()
        #expect(threaded.state.isStopped)
        #expect(!threaded.sync())
        #expect(throws: SubmitError.disconnected) { try threaded.submitSnapshot(snapshot, nowS: 0) }
    }

    @Test func deterministicOverflowAndCoalescingBehindPausedObserver() throws {
        for structural in [false, true] {
            let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            let p = ThreadedPresenter(config: F.config.withChannelCapacity(1), viewport: F.viewport,
                                      dpiScale: 1, pacing: .manual) { frame in
                if frame.frameId == 1 {
                    started.signal()
                    _ = release.wait(timeout: .now() + 10)
                }
            }
            defer { release.signal(); p.shutdown() }
            try p.submitSnapshot(F.snapshot([F.card()]), nowS: 0)
            try #require(started.wait(timeout: .now() + 5) == .success)
            try p.submitPatch(F.patch(1, .setOpacity(id: 1, target: 0.5)), nowS: 0.05)
            if structural {
                #expect(throws: SubmitError.channelFullNeedsSnapshot) {
                    try p.submitPatch(F.patch(2).withStructural(.remove(id: 1)), nowS: 0.1)
                }
            } else {
                try p.submitPatch(F.patch(2, .setOpacity(id: 1, target: 0.3)), nowS: 0.1)
            }
            release.signal()
            try #require(p.sync())
            if structural {
                #expect(p.state.needsSnapshot)
                #expect(p.drainFeedback().contains(.snapshotRequested(reason: .channelOverflow(expectedSeq: 1))))
                try p.submitSnapshot(F.snapshot([], next: 3), nowS: 0.2)
                try #require(p.sync())
                #expect(p.isIdle && p.stats.snapshotRecoveries == 1)
            } else {
                #expect(p.latestFrame?.layer(1)?.opacity == 0.3)
                #expect(p.stats.submittedFrames == 2)
                #expect(p.stats.coalescedPropertyUpdates == 1)
            }
        }
    }

    @Test func observerFailureWakesWaitersAndDisconnects() throws {
        enum Failure: Error { case rejected }
        let p = ThreadedPresenter(config: F.config, viewport: F.viewport, dpiScale: 1,
                                  pacing: .manual) { _ in throw Failure.rejected }
        defer { p.shutdown() }
        try p.submitSnapshot(F.snapshot([F.card()]), nowS: 0)
        #expect(!p.sync())
        #expect(p.state.isStopped)
        #expect(throws: SubmitError.disconnected) { try p.advanceTo(1) }
    }

    @Test func threadedReleasesAreLosslessPastSoftCap() throws {
        let p = ThreadedPresenter(config: F.config.withMaxInFlightGpuFrames(1), viewport: F.viewport,
                                  dpiScale: 1, pacing: .manual)
        defer { p.shutdown() }
        var card = F.card()
        card.resourceFences = (1...4_420).map { ResourceFence(UInt64($0)) }
        try p.submitSnapshot(F.snapshot([card]), nowS: 0)
        try #require(p.sync())
        try p.submitSnapshot(F.snapshot([]), nowS: 0.1)
        try #require(p.sync())
        #expect(p.hasFenceBackpressure)
        #expect(p.drainReleasedFencesBatch(100) == Array(card.resourceFences.prefix(100)))
        #expect(p.drainReleasedFences() == Array(card.resourceFences.dropFirst(100)))
        #expect(p.pendingReleasedFenceCount == 0 && !p.hasFenceBackpressure)
    }
    #endif
}
