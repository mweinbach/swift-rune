/// A producer-only wake can compare an unchanged frame before acquiring
/// the drawable. On X11 a native Expose can be coalesced with that wake.
struct QuietAppWake: Equatable, Sendable {
    let armed: Bool

    init(producerOnly: Bool, rested: Bool, clean: Bool, x11: Bool = false) {
        armed = producerOnly && rested && clean && !x11
    }

    func admit(_ reason: DesktopFrameWake, pollOnly: Bool, pending: Bool,
               clean: Bool, urgent: Bool = false) -> DesktopFrameWake {
        guard reason == .app else { return reason }
        return armed && pollOnly && !pending && clean && !urgent ? .app : .redraw
    }

    /// Poll can start a compositor or switch it to drawing its own content.
    /// Check the live values after stepping, including at zero time scale.
    static func canCompare(compositorAnimating: Bool, drawsOwnContent: Bool) -> Bool {
        !compositorAnimating && !drawsOwnContent
    }
}

extension Runtime {
    /// Called after the host has drained requests but before it waits for a
    /// drawable. A false return lets it service the shell and park again.
    func pollProducer(at now: Double, wake: DesktopFrameWake, blocked: Bool) -> Bool {
        guard wake == .app, !blocked, quietAppEligible else { return true }
        cancelTimerFrame()
        if appWake(at: now) != false { return true }
        // A poll can bump a passive shape revision or enqueue a GPU read
        // without touching model state. Carry that poll into the real frame.
        if !quietAppEligible {
            restingWakeFrame(true)
            return true
        }
        return false
    }
}

extension AppDrainedRequests {
    /// The state closures have already run. If they caused a change,
    /// Runtime.isStale rejects reuse independently of the shell requests.
    var pollOnly: Bool {
        !urgent && !hotDidDrain && window == .none && activation == .none &&
            position == nil && logicalPosition == nil && place == nil && openToken == nil &&
            dockIcon == nil && dockIconVisible == nil && colorScheme == nil && !quit && !relaunch
    }
}

/// Each successful acquisition gives a quiet step one chance to take a
/// publication that arrived during the wait, including a retry after loss.
struct PostAcquireLive {
    private(set) var checked = false

    mutating func acquired() { checked = false }

    mutating func latch(quietStepped: Bool, refresh: () -> RenderFrame?) -> RenderFrame? {
        guard quietStepped, !checked else { return nil }
        checked = true
        return refresh()
    }
}
