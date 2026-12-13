/// The last active state is tracked through the same memo dependencies as
/// the view's other environment reads. Unobserved changes cost no view build.
final class AccessibilityActivity {
    let reads = ViewReadDependency()
    var active = false
    var continuous = false
    var activationPending = false
    var viewChanged = false
    var lastRevision: SemanticRevision = .none
    var session: SemanticSession?
    var desktop = DesktopAccessibilitySync()
    var windowMotionMoving = false
    var nativeWake = false
    /// Native hosts may run their elapsed-time clock at an explicit rate.
    var hostTimeScale: Double = 1
    /// Native idle leases run on the host clock even when animations are slowed.
    var readerIdleDeadline: Double?
    var desktopDeadline: Double? {
        guard let paced = desktop.pacer.deadline else { return readerIdleDeadline }
        return min(paced * hostTimeScale, readerIdleDeadline ?? .infinity)
    }

    func scheduleReaderIdle(_ deadline: Double?, hostTime: Double, runtimeTime: Double) {
        readerIdleDeadline = deadline.map { runtimeTime + max(0, $0 - hostTime) * hostTimeScale }
    }

    var hasPendingActions: Bool { session?.pending.isEmpty == false }

    func needsCoveredFrame(focus: Bool) -> Bool {
        viewChanged || (active && (continuous || activationPending || focus))
    }

    func committed() {
        activationPending = false
        viewChanged = false
    }
}

extension Cx {
    /// True while an assistive client is listening to this window. A view
    /// reading this value is rebuilt when the client attaches or detaches.
    public func a11yActive() -> Bool {
        guard let activity = envState.accessibility else { return false }
        activity.reads.record()
        return activity.active
    }
}

extension Runtime {
    /// Report a change in accessibility demand from the native host.
    public func setAccessibilityActive(_ active: Bool) {
        updateAccessibilityActivity(active, continuous: false)
    }

    internal func updateAccessibilityActivity(_ active: Bool, continuous: Bool) {
        let activity = accessibilityActivity
        activity.continuous = continuous
        guard active != activity.active else { return }
        activity.active = active
        RuneDiagnosticLog.a11y("\(String(reflecting: windowTitle ?? windowKey ?? "")): \(active ? "activated" : "deactivated")")
        if !active {
            activity.session = nil
            accessibilityProjectionCache = nil
            activity.desktop = DesktopAccessibilitySync()
            activity.readerIdleDeadline = nil
            activity.nativeWake = false
        }
        activity.activationPending = active && (hasPendingHiddenWork || commitCount == 0)
        if activity.reads.changed(in: memo) {
            activity.viewChanged = true
            markNeedsCommit()
            waker.wake()
        }
    }
}
