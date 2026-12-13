import Foundation
import Testing
@testable import Rune

@Suite("Secret clipboard ownership across windows, timers and replay")
struct ClipboardSecretLifecycleTests {
    private func runtime(_ board: Clipboard) -> Runtime<SecretClipboardHold?> {
        let rt = Runtime<SecretClipboardHold?>(state: nil, viewport: Vec2(100, 80), pixelScale: 1) { _, _ in col() }
        rt.useClipboard(board)
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func twoRuntimesReportReplacementAndClearBeforeTheirNextFrame() {
        let board = Clipboard.memory()
        let first = runtime(board), second = runtime(board)
        first.update { hold, tx in hold = tx.copySecret("first", clearAfter: .seconds(30)) }
        #expect(first.state?.holds == true)
        second.update { hold, tx in hold = tx.copySecret("second", clearAfter: .seconds(30)) }
        #expect(first.state?.state == .replaced)
        #expect(second.state?.holds == true)
        first.update { _, tx in tx.clearSecretClipboard() }
        #expect(second.state?.state == .cleared)
        #expect(board.readRich().isEmpty)
        first.update { hold, tx in hold = tx.copySecret("again", clearAfter: .seconds(30)) }
        second.poll = { _, _, tx in tx.clearSecretClipboard(); return false }
        _ = second.pollHidden(at: 0.3)
        #expect(first.state?.state == .cleared)
        #expect(board.readRich().isEmpty)
    }

    @Test func aClearAfterTheRuntimeHasGoneStillReachesTheOwningBoard() {
        let board = Clipboard.memory()
        var rt: Runtime<SecretClipboardHold?>? = runtime(board)
        rt?.update { hold, tx in hold = tx.copySecret("survivor", clearAfter: .seconds(30)) }
        let handle = rt?.state
        rt = nil
        #expect(handle?.clearNow() == true)
        #expect(handle?.state == .cleared)
        #expect(board.readRich().isEmpty)
    }

    @Test func supersededUnwrittenAndDroppedCancelledHoldsSettleAtLastCopy() {
        func staged(_ clear: Bool) -> SecretClipboardHold {
            var tx = Tx()
            let pending = tx.copySecret("sensitive", clearAfter: .seconds(5))
            var clone = tx
            if clear { _ = pending.clearNow() }
            tx = Tx()
            #expect(pending.state == .pending)
            withExtendedLifetime(clone) {}
            clone = Tx()
            return pending
        }
        #expect(staged(false).state == .replaced)
        #expect(staged(true).state == .cleared)
    }

    @Test func failedReplayPreservesDeadlineWhenReadingOrWipingFails() {
        for mode in [0, 1, 2] {
            let host = MemorySecretClipboardHost()
            let held = host.writeSecret("secret", clearAfterSeconds: 10, now: 2)
            host.setFailNextWrite("denied")
            _ = host.submitSecret("secret", slot: held.slot, clearAfterSeconds: 90, now: 3)
            if mode == 0 { host.setUnreadable(true) }
            else { host.setWipeBehavior(mode == 1 ? .refuse : .noop) }
            #expect(held.clearNow())
            #expect(held.state == .failed("denied") && host.isWatching)
            #expect(host.rawPlainText == "secret")
            host.setUnreadable(false)
            host.setWipeBehavior(.normal)
            host.tick(now: 11)
            #expect(host.rawPlainText == "secret")
            host.tick(now: 12)
            #expect(host.rawPlainText == nil && held.state == .cleared)
            #expect(host.wipeAttempts == 1 && !host.isWatching)
        }
    }

    @Test func theFirstBoardReceivesClearAndAnUnreadableBoardGivesUpOnce() {
        let first = MemorySecretClipboardHost(), second = MemorySecretClipboardHost()
        let hold = first.writeSecret("one", clearAfterSeconds: 2)
        _ = second.submitSecret("two", slot: hold.slot, clearAfterSeconds: 10)
        #expect(hold.clearNow())
        #expect(first.rawPlainText == nil && second.rawPlainText == "two")
        let unlocked = first.writeSecret("old", clearAfterSeconds: nil)
        first.setUnreadable(true)
        #expect(unlocked.clearNow())
        #expect(unlocked.state == .replaced && !first.isWatching)
        first.setUnreadable(false)
        first.writeExternal("other")
        first.tick(now: 100)
        #expect(first.rawPlainText == "other")
    }

    @Test func refusedWipeIsFinalAndIdenticalExternalContentNeverGetsWiped() {
        let host = MemorySecretClipboardHost()
        let first = host.writeSecret("one", clearAfterSeconds: 1)
        host.setWipeBehavior(.refuse)
        #expect(first.clearNow())
        #expect(!first.clearNow())
        #expect(first.state == .failed(SecretSlot.refusedWipeMessage))
        host.tick(now: 20)
        #expect(host.rawPlainText == "one" && host.wipeAttempts == 0)
        let next = host.writeSecret("two", clearAfterSeconds: 1, now: 20)
        host.writeExternal("two")
        host.tick(now: 25)
        #expect(next.state == .replaced)
        #expect(host.rawPlainText == "two" && host.wipeAttempts == 0)
    }

    @Test func weakSlotCanDisappearWithoutCancellingItsWipe() {
        let host = MemorySecretClipboardHost()
        weak var slot: SecretSlot?
        do {
            let hold = host.writeSecret("short", clearAfterSeconds: 1, now: 0)
            slot = hold.slot
        }
        #expect(slot == nil && host.isWatching)
        host.tick(now: 1)
        #expect(host.rawPlainText == nil && !host.isWatching)
        #expect(host.wipeAttempts == 1)
    }
}
