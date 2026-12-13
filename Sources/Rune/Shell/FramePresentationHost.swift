import Foundation
#if canImport(Metal) && canImport(QuartzCore)
import Metal
import QuartzCore
#endif

/// The displayed-frame stream and one-shot waits share the platform clock,
/// while retaining their own lifetimes and discard semantics. All mutations
/// run on the host's owner thread. Metal only posts messages from its callback.
final class FramePresentationHost<State>: @unchecked Sendable {
    private weak var runtime: Runtime<State>?
    private weak var stream: FramePresentReports?
    private var tracker = AfterPresentedTracker()
    private var sequence: UInt64 = 0

    init(_ runtime: Runtime<State>, reports: FramePresentReports? = nil) {
        self.runtime = runtime
        self.stream = reports
    }

    var hasPending: Bool {
        !tracker.isEmpty || stream?.hasPending == true || runtime?.hasPendingPresentConfirmations == true
    }
    var waitingDrawables: [UInt64] {
        var drawables = stream?.waitingDrawables() ?? []
        tracker.extendWaitingDrawables(&drawables)
        runtime?.presentBridge?.extendWaitingDrawables(&drawables)
        return drawables
    }
    var wantsFeedback: Bool {
        stream?.wanted == true || runtime?.hasPendingAfterPresented == true || tracker.hasPendingWaylandPresentation
            || runtime?.wantsPresentFeedback == true
    }

    func nextToken() -> UInt64 {
        sequence = max(sequence &+ 1, 1)
        return sequence
    }

    func submitted(_ wait: AfterPresentedTracker.Wait, frameSeq: UInt64?, presentsAt: Double? = nil) {
        let drawable: UInt64?
        switch wait {
        case .waylandPresentation(let seq):
            drawable = seq
            tracker.rearmWaylandPresentation(seq)
            if let frameSeq { stream?.pushPending(drawableSeq: seq, frameSeq: frameSeq) }
        case .drawable(let seq):
            drawable = seq
            if let frameSeq { stream?.pushPending(drawableSeq: seq, frameSeq: frameSeq) }
        case .waylandFrame, .nextTurn: drawable = nil
        }
        runtime?.noteRetainedFrameEncoded(frameSeq: frameSeq, drawableSeq: drawable, presentsAt: presentsAt)
        guard let runtime, runtime.hasPendingAfterPresented else { return }
        let evicted = tracker.push(wait, ids: runtime.takeAfterPresented())
        for id in evicted { runtime.answerAfterPresented(id, .discarded) }
        if !evicted.isEmpty { runtime.waker.wake() }
    }

    func completeDrawable(_ seq: UInt64, outcome: PresentedOutcome) {
        runtime?.presentBridge?.applyDrawableOutcome(seq, outcome: outcome)
        var answers: [AfterPresentedQueue.Answer] = []
        tracker.completeDrawable(seq, outcome: outcome, into: &answers)
        stream?.applyCompletions([(seq, outcome.presentedAt)])
        deliver(answers)
    }

    func completeWaylandPresentation(_ seq: UInt64, outcome: PresentedOutcome) {
        runtime?.presentBridge?.applyDrawableOutcome(seq, outcome: outcome)
        var answers: [AfterPresentedQueue.Answer] = []
        tracker.completeWaylandPresentation(seq, outcome: outcome, into: &answers)
        stream?.applyCompletions([(seq, outcome.presentedAt)])
        deliver(answers)
    }

    func claimWaylandDiscardRetry() -> Bool { tracker.claimWaylandDiscardRetry() }

    func completeWaylandFrame(_ id: UInt64) {
        var answers: [AfterPresentedQueue.Answer] = []
        tracker.completeWaylandFrame(id, into: &answers)
        deliver(answers)
    }

    func resolveWithoutClock() {
        if let bridge = runtime?.presentBridge {
            var pending: [UInt64] = []
            bridge.extendWaitingDrawables(&pending)
            for seq in pending { bridge.applyDrawableOutcome(seq, outcome: .presented(nil)) }
            bridge.clearPendingConfirmations()
        }
        var answers: [AfterPresentedQueue.Answer] = []
        tracker.resolveDrawablesWithoutClock(into: &answers)
        stream?.reset()
        deliver(answers)
    }

    func newTurn() {
        guard !tracker.isEmpty else { return }
        tracker.onNewTurn()
        var answers: [AfterPresentedQueue.Answer] = []
        tracker.takeReadyNextTurn(into: &answers)
        deliver(answers)
    }

    func discard() {
        tracker.clear()
        stream?.reset()
        runtime?.presentBridge?.clearPendingConfirmations()
        #if canImport(Metal) && canImport(QuartzCore) && !targetEnvironment(simulator)
        drawableLog.setAfterPresentedActive(false)
        drawableLog.setCallbackWatch(false)
        _ = drawableLog.pollAndWatch(false)
        drawableLog.clearPacing()
        #endif
        runtime?.cancelAfterPresented()
    }

    private func deliver(_ answers: [AfterPresentedQueue.Answer]) {
        guard !answers.isEmpty, let runtime else { return }
        for (id, outcome) in answers { runtime.answerAfterPresented(id, outcome) }
        runtime.waker.wake()
    }

    #if canImport(Metal) && canImport(QuartzCore) && !targetEnvironment(simulator)
    var drawableLog = DrawablePresentLog(traced: false)

    private func drainDrawableCallbacks() {
        for completion in drawableLog.pollAndWatch(true) {
            completeDrawable(completion.seq, outcome: MetalPresentationTime.outcome(completion.at))
        }
        drawableLog.setAfterPresentedActive(hasPending || wantsFeedback)
    }

    func watch(_ drawable: CAMetalDrawable) -> UInt64 {
        let log = drawableLog
        log.setAfterPresentedActive(hasPending || wantsFeedback)
        let token = log.claimDrawable()
        drawable.addPresentedHandler { [weak self, log] completed in
            guard log.presented(token, hostTime: completed.presentedTime) else { return }
            DispatchQueue.main.async { [weak self] in
                self?.drainDrawableCallbacks()
                log.onLanding?()
            }
        }
        return token
    }
    #endif
}

extension Runtime {
    func presentationHost(_ reports: FrameReports<State>?) -> FramePresentationHost<State>? {
        if let presentationClock { return presentationClock.wantsFeedback ? presentationClock : nil }
        guard reports?.presentations != nil || hasPendingAfterPresented || wantsPresentFeedback else { return nil }
        let clock = FramePresentationHost(self, reports: reports?.presentations)
        presentationClock = clock
        return clock
    }

    func discardPresentations() {
        if let presentationClock { presentationClock.discard() }
        else {
            presentBridge?.clearPendingConfirmations()
            cancelAfterPresented()
        }
    }

    #if canImport(Metal) && canImport(QuartzCore)
    func watchPresentation(_ drawable: CAMetalDrawable, reports: FrameReports<State>?,
                           log: DrawablePresentLog? = nil) -> UInt64? {
        #if targetEnvironment(simulator)
        return nil
        #else
        if presentationClock == nil {
            presentationClock = FramePresentationHost(self, reports: reports?.presentations)
        }
        guard let host = presentationClock else { return nil }
        if let log { host.drawableLog = log }
        guard log != nil || host.wantsFeedback || host.hasPending || host.drawableLog.onScreen == 0 else { return nil }
        return host.watch(drawable)
        #endif
    }

    func submittedDrawable(_ token: UInt64?, frameSeq: UInt64?, presentsAt: Double? = nil) {
        if let token, let presentationClock {
            presentationClock.submitted(.drawable(token), frameSeq: frameSeq, presentsAt: presentsAt)
        } else {
            submittedWithoutClock(presentsAt: presentsAt)
        }
    }
    #endif
}
