extension Runtime {
    /// Native adapters expose a single announcer node. Promote at most one message per update.
    internal func nextNativeAnnouncement(held: Bool = false) -> AccessibilityAnnouncement {
        announcementConsumerActive = true
        if !held { a11yAnnouncement.advanceIfDelivered() }
        return a11yAnnouncement
    }

    /// Follow-up words need an immediate update even if the authored view has come to rest.
    internal func finishNativeAnnouncement(held: Bool = false) {
        guard !held else { return }
        a11yAnnouncement.markDelivered()
        if a11yAnnouncement.hasQueued {
            wakeAt(currentTime)
            waker.wake()
        }
    }
}
