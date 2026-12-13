/// The desktop adapters run once a redraw has finished, outside the redraw
/// stage. Preserve the sequence of the submitted attempt for the monitor.
extension Runtime {
    @discardableResult
    func desktopAccessibilityTurn(_ outcome: FrameOutcome?, reports: FrameReports<State>?,
                                  windowMoving: Bool = false, owed: Bool = false, sync: () -> Bool) -> Bool {
        let activity = accessibilityActivity
        activity.windowMotionMoving = windowMoving
        let requested = activity.nativeWake
        activity.nativeWake = false
        if outcome == .unchanged, !requested, !owed,
           !(activity.desktop.pacer.settlingMotion && !accessibilityMotionActive),
           (activity.desktopDeadline ?? .infinity) > currentTime, !accessibilityUrgent {
            return false
        }
        guard outcome == .drawn, let reports, let host = reports.host, host.wantsStages else {
            return sync()
        }
        return host.withScopedStages(seq: reports.lastSeq) {
            FrameStageEmitter.withStage(.a11y, sync)
        }
    }
}
