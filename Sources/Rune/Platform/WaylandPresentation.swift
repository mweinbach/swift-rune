#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux

/// Private Wayland feedback queue. The connection belongs to SDL or GDK.
/// X11 and compositors without a presentation clock never synthesize a
/// scanout timestamp for the continuous presented-frame callback.
final class WaylandFrameClock {
    private var source: OpaquePointer?
    private var probed = false

    var pending: Bool {
        guard let source else { return false }
        return rune_linux_presentation_pending(source)
    }

    deinit { close() }
    func close() {
        if let source { rune_linux_presentation_close(source) }
        self.source = nil
        probed = false
    }

    func prepare<State>(_ runtime: Runtime<State>, reports: FrameReports<State>?,
                        open: () -> OpaquePointer?) -> AfterPresentedTracker.Wait? {
        guard runtime.presentationHost(reports) != nil else { return nil }
        if !probed {
            probed = true
            source = open()
        }
        guard let source else { return nil }
        var frame = false
        let token = rune_linux_presentation_request(source, runtime.hasPendingAfterPresented, &frame)
        guard token != 0 else { return nil }
        return frame ? .waylandFrame(token) : .waylandPresentation(token)
    }

    func submitted<State>(_ wait: AfterPresentedTracker.Wait?, runtime: Runtime<State>,
                          frameSeq: UInt64? = nil) {
        if let wait, let clock = runtime.presentationClock {
            clock.submitted(wait, frameSeq: frameSeq)
        } else {
            runtime.submittedWithoutClock()
        }
    }

    /// Return whether another frame is needed for a one-shot callback.
    func poll<State>(_ runtime: Runtime<State>) -> Bool {
        guard let source, let clock = runtime.presentationClock, pending else { return false }
        var event = RuneLinuxPresented()
        while true {
            let got = rune_linux_presentation_poll(source, &event)
            if got < 0 {
                close()
                runtime.discardPresentations()
                return false
            }
            guard got > 0 else { break }
            if event.frameCallback {
                clock.completeWaylandFrame(event.sequence)
            } else {
                let outcome: PresentedOutcome = event.presented
                    ? .presented(event.hasClock ? event.at : nil) : .discarded
                clock.completeWaylandPresentation(event.sequence, outcome: outcome)
            }
        }
        return clock.claimWaylandDiscardRetry() || runtime.hasAfterPresentedAnswers
    }
}
#endif
