import Testing
@testable import Rune

@Suite
struct TxRequestedTests {
    @Test func timingSnapshotsAndLastRequestPerTimer() {
        var tx = Tx.at(10)
        let before = tx.requested()
        let debounce = WakeKey(7), poll = WakeKey(12), ignored = WakeKey(1)
        tx.wakeAt(10.5)
        tx.wakeAfterKey(debounce, .milliseconds(40))
        tx.wakeAtKey(poll, 10.125)
        tx.wakeAfterKey(debounce, .milliseconds(200))
        tx.wakeAtKey(ignored, .nan)
        #expect(tx.clock == 10 && before.nextWake() == nil)
        let asked = tx.requested()
        #expect(asked.wakes() == [0.5])
        #expect(asked.keyedWakes() == [
            .init(key: debounce, kind: .after(0.2)),
            .init(key: poll, kind: .at(10.125)),
            .init(key: ignored, kind: .cancel),
        ])
        #expect(asked.nextWake() == 0.125)
        var other = Tx.at(10)
        other.cancelWake(poll)
        tx.merge(other)
        #expect(tx.requested().nextWake() == 0.2)
        tx.cancelWake(debounce)
        #expect(tx.requested().nextWake() == 0.5 && asked.nextWake() == 0.125)
        tx.wakeAt(9)
        tx.wakeAt(.infinity)
        #expect(tx.requested().wakes() == [0.5, 0])
        #expect(tx.hasImmediateWake(at: 10) && tx.hasArmingWakes)
        #expect(!other.hasArmingWakes && !other.hasImmediateWake(at: 10))
    }

    @Test func flagsFocusAndOrderedAnnouncements() {
        var tx = Tx()
        #expect(!tx.requested().instant() && !tx.requested().animated() && !tx.requested().settle())
        tx.requestPoll()
        tx.liveOnly()
        tx.localOnly()
        tx.animated()
        tx.returnFocus("back", ring: false)
        #expect(tx.requested().focus() == .init(key: "back", ring: false, kind: .return))
        tx.focus("edit")
        #expect(tx.requested().focus()?.kind == .focus)
        tx.focusWhenShown("next", ring: true)
        #expect(tx.requested().focus() == .init(key: "next", ring: true, kind: .whenShown))
        let flags = tx.requested()
        #expect(flags.animated() && flags.localOnly() && flags.liveOnly() && flags.poll())
        tx.settle()
        #expect(tx.requested().instant() && tx.requested().settle() && !tx.requested().animated())
        tx.setShell(.close)
        tx.setTitle("First")
        tx.announce("")
        tx.announce(" \n\t", .assertive)
        #expect(tx.requested().announcements().isEmpty)
        tx.announce("Ready")
        var other = Tx()
        other.setShell(.quit)
        other.setTitle("Final")
        other.announce("Attention", .assertive)
        other.announce("Ready", .polite)
        tx.merge(other)
        #expect(tx.requested().shell() == .quit && tx.requested().title() == "Final")
        #expect(tx.requested().announcements().map(\.text) == ["Ready", "Attention", "Ready"])
        #expect(tx.requested().announcement()?.politeness == .polite)
        tx.scrollIntoViewIn("feed", "note")
        tx.scrollCenterInInstant("list", "entry")
        tx.scrollToBottom("feed")
        #expect(tx.requested().reveals() == [.intoView(scope: "feed", key: "note"),
                                             .center(scope: "list", key: "entry", animated: false)])
        #expect(tx.requested().scrollsToBottom().map(\.key) == ["feed"])
    }
}
