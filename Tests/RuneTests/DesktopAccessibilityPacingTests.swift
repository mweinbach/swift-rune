import Testing
@testable import Rune

@Suite("Desktop accessibility tree pacing")
@MainActor
struct DesktopAccessibilityPacingTests {
    @Test func restAndMotionUseOneDeadlineUntilSettled() {
        var state = DesktopAccessibilityPacer.rest
        for tick in 0..<12 {
            #expect(state.turn(at: Double(tick) / 120, motion: false, streaming: false, urgent: false) == true)
            #expect(state == .rest)
        }
        #expect(state.turn(at: 0.1, motion: true, streaming: false, urgent: false) == true)
        #expect(state.deadline == nil)
        for tick in 101..<180 {
            #expect(state.turn(at: Double(tick) / 1000, motion: true, streaming: false, urgent: false) == false)
            #expect(state.deadline == 0.18)
        }
        #expect(state.turn(at: 0.18, motion: true, streaming: false, urgent: false) == true)
        #expect(state.deadline == nil)
        #expect(state.turn(at: 0.19, motion: false, streaming: true, urgent: false) == false)
        #expect(state.turn(at: 0.20, motion: false, streaming: false, urgent: false) == true)
        #expect(state == .rest)
    }

    @Test func urgentPublicationStartsAFreshInterval() {
        var state = DesktopAccessibilityPacer.rest
        #expect(state.turn(at: 0, motion: false, streaming: true, urgent: false) == true)
        #expect(state.turn(at: 0.030, motion: false, streaming: true, urgent: false) == false)
        #expect(state.deadline == 0.080)
        #expect(state.turn(at: 0.045, motion: false, streaming: true, urgent: true) == true)
        #expect(state.turn(at: 0.080, motion: true, streaming: true, urgent: false) == false)
        #expect(state.deadline == 0.125)
        #expect(state.turn(at: 0.125, motion: true, streaming: false, urgent: false) == true)
    }

    @Test func oneSecondFlingAt120Hz() {
        var state = DesktopAccessibilityPacer.rest
        let syncs = (0..<120).filter {
            state.turn(at: Double($0) / 120, motion: true, streaming: false, urgent: false)
        }
        #expect(syncs == Array(stride(from: 0, to: 120, by: 10)))
        #expect(state.turn(at: 1, motion: false, streaming: false, urgent: false) == true)
        #expect(state.deadline == nil)
    }

    @Test func streamingCommitsHaveAnExplicitAllowList() {
        let permitted = CommitWhy.poll | CommitWhy.dirty | CommitWhy.retained | CommitWhy.virtual
        #expect(CommitWhy.names(CommitWhy.retained) == ["retained"])
        #expect(DesktopAccessibilitySync.isStreamingCommit(permitted, streaming: true))
        #expect(!DesktopAccessibilitySync.isStreamingCommit(permitted, streaming: false))
        #expect(!DesktopAccessibilitySync.isStreamingCommit(0, streaming: true))
        for bit in [CommitWhy.input, CommitWhy.layout, CommitWhy.read, CommitWhy.relayout,
                    CommitWhy.settle, CommitWhy.route, CommitWhy.instant, UInt16(0x8000)] {
            #expect(!DesktopAccessibilitySync.isStreamingCommit(permitted | bit, streaming: true))
        }
    }

    private func makeWindow() -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(300, 180)) { value, _ in
            text("Reading \(value)").key("story")
        }
        rt.frame(at: 0)
        rt.setAccessibilityActive(true)
        return rt
    }

    @Test func hostSchedulesOnlyTheHeldWakeAndClearsItOnDeactivation() {
        let rt = makeWindow()
        rt.accessibilityActivity.hostTimeScale = 2
        rt.primaryPointerHeld = true
        #expect(rt.shouldSyncDesktopAccessibility())
        #expect(rt.accessibilityActivity.desktopDeadline == nil)
        rt.currentTime = 0.08
        #expect(!rt.shouldSyncDesktopAccessibility())
        #expect(rt.nextWakeDeadline(after: 0.08) == 0.16)
        #expect(rt.nextWakeDeadline(after: 0.12) == 0.16)
        #expect(rt.nextWakeDeadline(after: 0.17) == 0.17)
        rt.currentTime = 0.16
        #expect(rt.shouldSyncDesktopAccessibility())
        #expect(rt.accessibilityActivity.desktopDeadline == nil)
        rt.currentTime = 0.18
        #expect(!rt.shouldSyncDesktopAccessibility())
        rt.setAccessibilityActive(false)
        #expect(rt.accessibilityActivity.desktopDeadline == nil)
        rt.setAccessibilityActive(true)
        #expect(rt.shouldSyncDesktopAccessibility())
        rt.primaryPointerHeld = false
        #expect(rt.shouldSyncDesktopAccessibility())
        #expect(rt.accessibilityActivity.desktop.pacer == .rest)
    }

    @Test func liveWordsCaretFocusModalAndAnnouncementsBypassMotion() {
        let rt = makeWindow()
        rt.animSources = AnimSource.scroll
        #expect(rt.shouldSyncDesktopAccessibility())
        func change(_ mutate: () -> Void) {
            rt.currentTime += 0.003
            #expect(!rt.shouldSyncDesktopAccessibility())
            mutate()
            #expect(rt.shouldSyncDesktopAccessibility())
            #expect(rt.accessibilityActivity.desktopDeadline == nil)
        }
        change { rt.accessibilityActivity.desktop.textOrCaret &+= 1 }
        change { rt.focusedPath = "story" }
        change { rt.focusedLinkIndex = 1 }
        change { rt.activeModalPath = "dialog" }
        change { rt.activeModalPath = nil }
        change { rt.a11yAnnouncement.say("Now available") }
        #expect(rt.shouldSyncDesktopAccessibility(heldWords: true))
        rt.a11yAnnouncement.say("Second", politeness: .polite, consumerActive: true)
        #expect(rt.shouldSyncDesktopAccessibility())
        #expect(rt.a11yAnnouncement.hasQueued)
        #expect(rt.nextNativeAnnouncement().text == "Now available")
        rt.finishNativeAnnouncement()
        #expect(rt.shouldSyncDesktopAccessibility())
        #expect(rt.nextNativeAnnouncement().text == "Second")
    }

    @Test func backgroundCommitsHoldOneDeadlineAndDoNotTurnOrdinaryIdleIntoPolling() {
        var state = DesktopAccessibilityPacer.rest
        #expect(state.turn(at: 0, motion: false, streaming: false, urgent: false, pollCommit: true) == true)
        #expect(state == .commitCooldown(lastSync: 0))
        #expect(state.turn(at: 0.01, motion: false, streaming: false, urgent: false) == false)
        #expect(state.deadline == nil)
        #expect(state.turn(at: 0.015, motion: false, streaming: false, urgent: false, pollCommit: true) == false)
        #expect(state.turn(at: 0.030, motion: false, streaming: false, urgent: false) == false)
        #expect(state == .holdingCommit(due: 0.080))
        #expect(state.turn(at: 0.080, motion: false, streaming: false, urgent: false) == true)
        #expect(state == .rest)
        #expect(state.turn(at: 0.081, motion: false, streaming: false, urgent: false, pollCommit: true) == true)
        #expect(state.turn(at: 0.090, motion: true, streaming: false, urgent: false) == false)
        #expect(state.settlingMotion)
        #expect(state.turn(at: 0.091, motion: false, streaming: false, urgent: false) == true)
        #expect(state == .rest)
    }

    @Test func ordinaryPollWordsCoalesceButImportantPropertiesFlushAtOnce() {
        let rt = Runtime(state: 0, viewport: Vec2(300, 180)) { value, _ in
            var proxy: El<Int> = text("proxy").key("proxy")
            if value >= 4 { proxy = proxy.a11yFocused() }
            if value >= 5 { proxy = proxy.a11yModal() }
            let live: El<Int> = col().liveRegion(LiveRegion.polite)
                .child(text(value >= 6 ? "Done" : "Reading"))
            return col().children([text("Value \(value)").key("story"), proxy, live])
        }
        _ = rt.frame(at: 0)
        rt.setAccessibilityActive(true)
        #expect(rt.shouldSyncDesktopAccessibility())
        func poll(_ value: Int, _ now: Double) -> Bool {
            rt.state = value
            rt.commitFor(why: CommitWhy.poll, at: now, cut: true)
            return rt.shouldSyncDesktopAccessibility(at: now)
        }
        #expect(poll(1, 0.01))
        #expect(!poll(2, 0.02))
        #expect(!poll(3, 0.03))
        #expect(rt.accessibilityActivity.desktopDeadline == 0.01 + DesktopAccessibilityPacer.interval)
        #expect(poll(4, 0.04))
        #expect(poll(5, 0.05))
        #expect(poll(6, 0.06))
        #expect(!poll(7, 0.07))
        rt.commitFor(why: CommitWhy.input, at: 0.08, cut: true)
        #expect(rt.shouldSyncDesktopAccessibility(at: 0.08))
        #expect(rt.accessibilityActivity.desktopDeadline == nil)
        #expect(DesktopAccessibilitySync.isBackgroundPoll(CommitWhy.retained | CommitWhy.dirty))
        #expect(!DesktopAccessibilitySync.isBackgroundPoll(CommitWhy.retained | CommitWhy.input))
        #expect(!DesktopAccessibilitySync.isBackgroundPoll(CommitWhy.virtual))
    }

    @Test func inputDuringGrowthFlushesEvenAfterAQueuedTokenCommit() {
        let rt = makeWindow()
        rt.animSources = AnimSource.growth
        #expect(rt.shouldSyncDesktopAccessibility())
        rt.commitFor(why: CommitWhy.poll, at: 0.01, cut: false)
        rt.currentTime = 0.01
        rt.animSources = AnimSource.reveal
        #expect(!rt.shouldSyncDesktopAccessibility())
        #expect(rt.accessibilityActivity.desktop.why == CommitWhy.poll)
        rt.commitFor(why: CommitWhy.input, at: 0.02, cut: false)
        rt.currentTime = 0.02
        rt.animSources = AnimSource.reveal
        #expect(rt.shouldSyncDesktopAccessibility())
        #expect(rt.accessibilityActivity.desktop.why == 0)
        #expect(rt.accessibilityActivity.desktopDeadline == nil)
        #expect(!rt.shouldSyncDesktopAccessibility())
        rt.animSources = 0
        #expect(rt.shouldSyncDesktopAccessibility())
    }
}
