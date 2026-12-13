import Testing
@testable import Rune

@Suite("Frame presentation results")
struct AfterPresentedTests {
    typealias State = [PresentedOutcome]
    private func runtime() -> Runtime<State> {
        Runtime(state: [], viewport: Vec2(12, 8), pixelScale: 1) { _, _ in el().sizeFull() }
    }

    @Test func oneShotDeduplicatesCopiedTransactionsAndSurvivesFalseUpdate() throws {
        let rt = runtime()
        _ = rt.frame(at: 0)
        #expect(rt.afterPresentedQueue == nil)
        var tx = Tx()
        tx.afterPresented { (state: inout State, outcome, _) in state.append(outcome) }
        let copy = tx
        rt.applyTx(tx, at: 0)
        rt.applyTx(copy, at: 0)
        let ids = rt.takeAfterPresented()
        #expect(ids.count == 1)
        let id = try #require(ids.first)
        #expect(!rt.hasPendingAfterPresented && rt.state.isEmpty)
        rt.answerAfterPresented(id, .presented(1))
        rt.answerAfterPresented(id, .discarded)
        #expect(rt.hasAfterPresentedAnswers)
        _ = rt.frame(at: 1)
        #expect(rt.state == [.presented(1)])
        #expect(rt.afterPresentedQueue == nil)
        let changed = rt.updateIf { _, request in
            request.afterPresentedErased { access, outcome, _ in
                access.cast(State.self) { $0.append(outcome) }
            }
            return false
        }
        #expect(changed && rt.hasPendingAfterPresented)
        rt.submittedWithoutClock()
        #expect(rt.state == [.presented(1)])
        _ = rt.frame(at: 1.1)
        #expect(rt.state == [.presented(1), .presented(nil)])
        #expect(PresentedOutcome.presented(nil).isPresented && !PresentedOutcome.presented(nil).isDiscarded)
        #expect(PresentedOutcome.discarded.isDiscarded && PresentedOutcome.discarded.presentedAt == nil)
    }

    @Test func teardownDeliversActualAnswersThenDiscardsAndBoundsReregistration() {
        let rt = runtime()
        func install(_ tx: inout Tx) {
            tx.afterPresented { (state: inout State, result, next) in
                state.append(result)
                install(&next)
            }
        }
        rt.update { _, tx in install(&tx) }
        rt.submittedWithoutClock()
        rt.cancelAfterPresented()
        #expect(rt.state.count == 64 && rt.state.first == .presented(nil))
        #expect(rt.state.dropFirst().allSatisfy { $0 == .discarded })
        #expect(rt.afterPresentedQueue == nil)
    }

    @Test func waylandKeepsEverySupersedingCommitUntilFirstPresentation() {
        typealias Wait = AfterPresentedTracker.Wait
        #expect(Wait.waylandLayer(presentation: 5, frame: 7) == .waylandPresentation(5))
        #expect(Wait.waylandLayer(presentation: nil, frame: 7) == .waylandFrame(7))
        #expect(Wait.waylandLayer(presentation: nil, frame: nil) == nil)
        var tracker = AfterPresentedTracker()
        var answers: [AfterPresentedTracker.Answer] = []
        #expect(tracker.push(.waylandPresentation(1), ids: [10, 11]).isEmpty)
        tracker.rearmWaylandPresentation(2)
        tracker.rearmWaylandPresentation(2)
        _ = tracker.push(.waylandPresentation(2), ids: [12])
        tracker.completeWaylandPresentation(2, outcome: .discarded, into: &answers)
        #expect(answers.isEmpty && tracker.hasInFlightWaylandPresentation)
        let retryWhilePending = tracker.claimWaylandDiscardRetry()
        #expect(!retryWhilePending)
        tracker.completeWaylandPresentation(1, outcome: .presented(1.25), into: &answers)
        #expect(answers.map(\.id) == [10, 11])
        #expect(answers.map(\.outcome) == [.presented(1.25), .presented(1.25)])
        #expect(tracker.hasPendingWaylandPresentation && !tracker.hasInFlightWaylandPresentation)
        let retry = tracker.claimWaylandDiscardRetry()
        let repeatRetry = tracker.claimWaylandDiscardRetry()
        #expect(retry && !repeatRetry)
        tracker.rearmWaylandPresentation(3)
        tracker.completeWaylandPresentation(3, outcome: .discarded, into: &answers)
        let exhausted = tracker.claimWaylandDiscardRetry()
        #expect(!exhausted)
        tracker.rearmWaylandPresentation(4)
        tracker.completeWaylandPresentation(4, outcome: .presented(nil), into: &answers)
        #expect(answers.map(\.id) == [10, 11, 12] && answers.last?.outcome == .presented(nil))
        #expect(tracker.isEmpty)
    }

    @Test func nextTurnFallbackDrawableDiscardAndOverflowRemainDistinct() {
        var tracker = AfterPresentedTracker()
        var answers: [AfterPresentedTracker.Answer] = []
        _ = tracker.push(.nextTurn(ready: false), ids: [1, 2])
        _ = tracker.push(.waylandFrame(10), ids: [3])
        _ = tracker.push(.drawable(11), ids: [4])
        _ = tracker.push(.drawable(12), ids: [5])
        var drawables: [UInt64] = [11]
        tracker.extendWaitingDrawables(&drawables)
        #expect(drawables == [11, 12])
        tracker.takeReadyNextTurn(into: &answers)
        #expect(answers.isEmpty)
        tracker.onNewTurn()
        tracker.takeReadyNextTurn(into: &answers)
        tracker.completeWaylandFrame(10, into: &answers)
        tracker.completeDrawable(12, outcome: .discarded, into: &answers)
        tracker.resolveDrawablesWithoutClock(into: &answers)
        #expect(answers.map(\.id) == [1, 2, 3, 5, 4])
        #expect(answers.map(\.outcome) == [.presented(nil), .presented(nil), .presented(nil), .discarded, .presented(nil)])
        #expect(tracker.isEmpty)
        for token in UInt64(0)..<64 {
            #expect(tracker.push(.drawable(token), ids: [token]).isEmpty)
        }
        #expect(tracker.push(.drawable(64), ids: []) == [])
        #expect(tracker.push(.drawable(64), ids: [64]) == [0])
        answers.removeAll()
        tracker.discardAll(into: &answers)
        #expect(answers.count == 64 && answers.allSatisfy { $0.outcome == .discarded })
    }

    @Test func oneShotsAndContinuousPresentationShareFeedbackWithOrderedStream() throws {
        let rt = runtime()
        var observed: [FramePresented] = []
        let reports = FrameReports<State>(app: App<State>(state: []) { _, _ in el() }
            .onFramePresented { observed.append($0) }, windowKey: "scene")
        let clock = try #require(rt.presentationHost(reports))
        for seq in UInt64(0)..<2 {
            rt.update { _, tx in tx.afterPresented { (state: inout State, outcome, _) in state.append(outcome) } }
            clock.submitted(.drawable(seq + 7), frameSeq: seq)
        }
        clock.completeDrawable(8, outcome: .discarded)
        #expect(observed.isEmpty)
        clock.completeDrawable(7, outcome: .presented(2.4))
        #expect(observed.map(\.window) == ["scene", "scene"])
        #expect(observed.map(\.seq) == [0, 1] && observed.map(\.presentedAt) == [2.4, nil])
        _ = rt.frame(at: 2.5)
        #expect(rt.state == [.discarded, .presented(2.4)])
        #expect(!clock.hasPending)
    }

    @Test func headlessFrameAnswersWithoutInventingScanoutTimes() throws {
        var continuous = 0
        let app = App<State>(size: Vec2(12, 8), state: []) { _, _ in el().sizeFull() }
            .gpuBackend(.software)
            .onFramePresented { _ in continuous += 1 }
        let stepper = try app.headlessStepper()
        stepper.update { _, tx in
            tx.afterPresented { (state: inout State, result, _) in state.append(result) }
        }
        _ = try stepper.stepFrame()
        #expect(stepper.state.isEmpty)
        _ = try stepper.stepFrame()
        #expect(stepper.state == [.presented(nil)] && continuous == 0)
    }

    @Test func hiddenOverlayDefersUntilShownAndDiscardsOnHideAndClose() {
        let overlay = OverlayHandle(spec: OverlaySpec(name: "after", size: Vec2(12, 8),
            makeState: { State() }, view: { _, _ in el().sizeFull() }))
        overlay.afterPresented { state, outcome, _ in state.append(outcome) }
        overlay.hide()
        #expect(overlay.runtime.state.isEmpty && overlay.runtime.hasPendingAfterPresented)
        overlay.show()
        _ = overlay.present(at: 0)
        #expect(overlay.runtime.state.isEmpty)
        _ = overlay.present(at: 1)
        #expect(overlay.runtime.state == [.presented(nil)])
        overlay.afterPresented { state, outcome, _ in state.append(outcome) }
        overlay.hide()
        #expect(overlay.runtime.state == [.presented(nil), .discarded])
        overlay.afterPresented { state, outcome, _ in state.append(outcome) }
        overlay.close()
        #expect(overlay.runtime.state == [.presented(nil), .discarded, .discarded])
    }
}
