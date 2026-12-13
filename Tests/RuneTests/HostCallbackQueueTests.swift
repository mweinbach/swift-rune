import Testing
@testable import Rune

@Suite
@MainActor
struct HostCallbackQueueTests {
    private struct Log {
        var frames: [Int] = []
        var outcomes: [PresentedOutcome] = []
        var subtrees = 0
    }

    private func runtime() -> Runtime<Log> {
        let rt = Runtime(state: Log(), viewport: Vec2(20, 20)) { _, _ in el().sizeFull() }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func teardownDeliversFinishedReadbackBeforeCancellingOutstandingWork() throws {
        let rt = runtime()
        rt.setCaptureHosted(true)
        defer { rt.setCaptureHosted(false) }
        rt.update { _, tx in
            tx.captureFrame { (state: inout Log, result, _) in
                if result == .failure(.windowClosed) { state.frames.append(1) }
            }
            tx.captureFrame { (state: inout Log, result, _) in
                if case .success = result { state.frames.append(2) }
            }
            tx.captureSubtree("missing") { (state: inout Log, _, _) in state.subtrees += 1 }
        }
        let ids = rt.takeFrameCaptures()
        try #require(ids.count == 2)
        rt.cancelPendingSubtreeCaptures("overlay gone")
        let pixel = FramePixels(width: 1, height: 1, scale: 1, rgba: [0, 0, 0, 255])
        rt.answerFrameCapture(id: ids[1].id, result: .success(pixel))
        rt.cancelFrameCaptures(.windowClosed)
        #expect(rt.state.frames == [2, 1])
        #expect(rt.state.subtrees == 0)
        rt.answerFrameCapture(id: ids[0].id, result: .success(pixel))
        rt.deliverCaptureAnswers(at: 0.1)
        #expect(rt.state.subtrees == 1)
        #expect(rt.state.frames == [2, 1])
    }

    @Test func teardownBoundsActionsEvenWhenEveryCallbackSchedulesTwoMore() {
        let rt = runtime()
        func register(_ tx: inout Tx) {
            tx.captureFrame { (state: inout Log, result, next) in
                if result == .failure(.deviceLost) { state.frames.append(state.frames.count) }
                register(&next)
                register(&next)
            }
        }
        rt.update { _, tx in register(&tx) }
        rt.cancelFrameCaptures(.deviceLost)
        #expect(rt.state.frames == Array(0..<64))
        #expect(!rt.hasPendingFrameCaptures)
        #expect(!rt.hasCaptureAnswers)
    }

    @Test func mergedTransactionsPreserveRequestOrderAndShareOneShotSlots() throws {
        let rt = runtime()
        var merged = Tx()
        for i in 1...3 {
            var tx = Tx()
            tx.captureFrame { (state: inout Log, _, _) in state.frames.append(i) }
            tx.afterPresented { (state: inout Log, _, _) in state.outcomes.append(.presented(Double(i))) }
            merged.merge(tx)
        }
        let copy = merged
        rt.applyTx(merged, at: 0)
        rt.applyTx(copy, at: 0)
        let ids = rt.takeFrameCaptures()
        #expect(ids.count == 3)
        rt.cancelFrameCaptures(.windowClosed)
        rt.cancelAfterPresented()
        #expect(rt.state.frames == [1, 2, 3])
        #expect(rt.state.outcomes == [.presented(1), .presented(2), .presented(3)])
    }

    @Test func oldHostResponsesCannotCompleteFreshRequests() throws {
        let rt = runtime()
        func register(_ tx: inout Tx) {
            tx.captureFrame { (state: inout Log, _, _) in state.frames.append(1) }
            tx.afterPresented { (state: inout Log, outcome, _) in state.outcomes.append(outcome) }
        }
        rt.update { _, tx in register(&tx) }
        let oldFrame = try #require(rt.takeFrameCaptures().first?.id)
        let oldPresent = try #require(rt.takeAfterPresented().first)
        rt.cancelFrameCaptures(.deviceLost)
        rt.cancelAfterPresented()
        let active = rt.updateIf { _, tx in register(&tx); return false }
        #expect(active)
        let newFrame = try #require(rt.takeFrameCaptures().first?.id)
        let newPresent = try #require(rt.takeAfterPresented().first)
        #expect(newFrame != oldFrame)
        #expect(newPresent != oldPresent)
        rt.answerFrameCapture(id: oldFrame, result: .failure(.deviceLost))
        rt.answerAfterPresented(oldPresent, .presented(1))
        rt.deliverCaptureAnswers(at: 1)
        rt.deliverAfterPresentedAnswers(at: 1)
        #expect(rt.state.frames == [1])
        #expect(rt.state.outcomes == [.discarded])
        rt.answerFrameCapture(id: newFrame, result: .failure(.windowClosed))
        rt.answerAfterPresented(newPresent, .presented(2))
        rt.deliverCaptureAnswers(at: 2)
        rt.deliverAfterPresentedAnswers(at: 2)
        #expect(rt.state.frames == [1, 1])
        #expect(rt.state.outcomes == [.discarded, .presented(2)])
    }
}
