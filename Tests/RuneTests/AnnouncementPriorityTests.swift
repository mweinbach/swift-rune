import Foundation
import Testing
@testable import Rune

@MainActor
@Suite
struct AnnouncementPriorityTests {
    private func clean(_ words: String) -> String { words.replacingOccurrences(of: "\u{200B}", with: "") }

    @Test func alertPreemptsUndeliveredStatusWithoutLosingIt() {
        var ann = AccessibilityAnnouncement()
        var cursor: UInt32 = 0
        ann.say("p1", politeness: .polite, consumerActive: true, at: 0)
        ann.say("a1", politeness: .assertive, consumerActive: true, at: 0)
        ann.say("p2", politeness: .polite, consumerActive: true, at: 0)
        ann.say("a2", politeness: .assertive, consumerActive: true, at: 0)
        ann.say("   \n", politeness: .assertive, consumerActive: true, at: 1)
        #expect(ann.count == 1 && ann.hasQueued && ann.at == 0)
        let entries = ann.drainPending(for: &cursor)
        #expect(entries.map { clean($0.text) } == ["a1", "a2", "p1", "p2"])
        #expect(entries.map(\.politeness) == [.assertive, .assertive, .polite, .polite])
        #expect(cursor == 4 && ann.count == cursor)
        let repeated = ann.drainPending(for: &cursor)
        #expect(repeated.isEmpty && !ann.needsDelivery)
    }

    @Test func boundedLanesRetainNewestQueuedWordsAndProtectActiveAlerts() {
        var ann = AccessibilityAnnouncement()
        var cursor: UInt32 = 0
        ann.say("initial", politeness: .polite, consumerActive: true)
        for n in 0..<12 { ann.say("p\(n)", politeness: .polite, consumerActive: true) }
        ann.say("alert", politeness: .assertive, consumerActive: true)
        for n in 0..<15 { ann.say("a\(n)", politeness: .assertive, consumerActive: true) }
        let entries = ann.drainPending(for: &cursor).map { clean($0.text) }
        #expect(entries == ["alert"] + (7..<15).map { "a\($0)" } + (4..<12).map { "p\($0)" })
        #expect(entries.count == 1 + 2 * AccessibilityAnnouncement.maxQueuedPerLane)
    }

    @Test func unobservedWindowKeepsOnlyTheLatestFrameBetweenReaderAttachments() {
        var ann = AccessibilityAnnouncement()
        ann.say("old", politeness: .assertive, consumerActive: false)
        ann.say("queued", politeness: .polite, consumerActive: false)
        ann.sealFrame()
        ann.say("current", politeness: .polite, consumerActive: false)
        #expect(ann.count == 2 && ann.text == "current" && !ann.hasQueued)
        ann.markDelivered()
        ann.sealFrame()
        ann.say("new", politeness: .polite, consumerActive: true)
        ann.say("queued", politeness: .polite, consumerActive: true)
        ann.sealFrame()
        ann.say("urgent", politeness: .assertive, consumerActive: true)
        #expect(ann.text == "urgent" && ann.hasQueued)
    }

    private func runtime() -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(290, 160)) { _, _ in
            col().sizeFull().child(text("Visible").key("label"))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func nativeUpdatesDrainOneMessageAndBypassScrollPacing() {
        let rt = runtime()
        let adapter = IOSAccessibilityAdapter()
        _ = adapter.syncImmediate(rt)
        rt.update { _, tx in
            tx.liveOnly()
            tx.announce("Saved")
            tx.announce("Retry", .assertive)
        }
        rt.update { _, tx in
            tx.liveOnly()
            tx.announce("Saved")
        }
        let before = rt.viewCommitCount
        _ = rt.frame(at: 0.01)
        #expect(rt.viewCommitCount == before)
        let first = adapter.syncOnFrame(rt, now: 0.01, scrolling: true)
        #expect(first.notifications.contains(.announcement("Retry")))
        #expect(rt.nextWake() == 0 && rt.a11yAnnouncement.hasQueued)
        let second = adapter.syncOnFrame(rt, now: 0.011, scrolling: true)
        #expect(second.notifications.contains(.announcement("Saved")))
        let third = adapter.syncOnFrame(rt, now: 0.012, scrolling: true)
        #expect(third.notifications.contains(.announcement("Saved")))
        #expect(!rt.a11yAnnouncement.needsDelivery && rt.a11yAnnouncement.count == 3)
        let noRepeat = adapter.syncOnFrame(rt, now: 0.013, scrolling: false)
        #expect(!noRepeat.notifications.contains(.announcement("Saved")))
    }

    @Test func webProjectionFlushesBothPrioritiesInOneDelta() throws {
        let rt = runtime()
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        _ = mirror.update(rt)
        rt.update { _, tx in
            tx.liveOnly()
            tx.announce("One")
            tx.announce("Two")
            tx.announce("Urgent", .assertive)
        }
        _ = rt.frame(at: 0.02)
        #expect(mirror.deferredPull(rt) == 0)
        let encoded = try #require(mirror.update(rt))
        let packet = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let all = try #require(packet["announcements"] as? [[String: String]])
        #expect(all.compactMap { $0["text"].map(clean) } == ["Urgent", "One", "Two"])
        #expect(all.compactMap { $0["live"] } == ["assertive", "polite", "polite"])
        #expect((packet["announcement"] as? [String: String]) == all[0])
        #expect(mirror.update(rt) == nil && !rt.a11yAnnouncement.needsDelivery)
    }
}
