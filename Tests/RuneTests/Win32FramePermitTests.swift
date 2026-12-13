// crates/rune/src/window/win32/{slot_tests,slot_tp_tests}.rs
import Testing
@testable import Rune

@Suite("DXGI frame permits")
struct Win32FramePermitTests {
    typealias Slot = Win32FrameSlot
    private final class Permits {
        var count: Int
        let object: UInt64

        init(_ count: Int = 0, object: UInt64 = 1) {
            self.count = count
            self.object = object
        }

        func poll() -> Slot.Poll {
            guard count > 0 else { return .timeout }
            count -= 1
            return .signalled
        }

        func take(_ slot: inout Slot, reserve: Bool = false, at now: Double = 0) -> Slot.Take {
            slot.take(object: object, preserveReady: reserve, at: now, poll: poll, register: { _ in true })
        }
    }

    @Test(arguments: [1, 2]) func takesEveryPermitOnceAndKeepsAClaimOnAQuietSkip(_ latency: Int) {
        var slot = Slot()
        let permits = Permits(latency)
        for i in 0..<latency {
            #expect(permits.take(&slot) == .draw)
            #expect(permits.take(&slot) == .draw)
            #expect(slot.state == .claimed)
            #expect(permits.count == latency - i - 1)
            slot.presented(object: permits.object, poll: permits.poll)
        }
        #expect(permits.take(&slot, reserve: true) == .later)
        #expect(slot.cameBack(.signalled) == .ready)
        permits.count = 1
        #expect(permits.take(&slot, reserve: true) == .draw)
        #expect(slot.state == .ready)
        #expect(permits.take(&slot) == .draw && permits.count == 1)
        #expect(slot.state == .claimed)
    }

    @Test func directPresentAccountsForACompletedCallbackOrOneUnpaidFrame() throws {
        var slot = Slot()
        let permits = Permits(2)
        slot.presented(object: 1, poll: permits.poll)
        #expect(permits.count == 1 && slot.surplus == 0)
        #expect(permits.take(&slot) == .draw)
        slot.presented(object: 1, poll: permits.poll)
        #expect(permits.take(&slot) == .later)
        let ticket = try #require(slot.activeTicket)
        slot.presented(object: 1, alreadySignalled: true, poll: permits.poll)
        #expect(slot.surplus == 0)
        #expect(slot.cameBack(ticket: ticket, outcome: .signalled) == .stale)
        #expect(permits.take(&slot) == .later)
        slot.presented(object: 1, poll: permits.poll)
        #expect(slot.surplus == 1)
        #expect(permits.take(&slot) == .later)
        #expect(slot.cameBack(.signalled) == .debtPaid)
        #expect(slot.surplus == 0 && slot.afterDebtPaid)
        for i in 1...5 {
            #expect(permits.take(&slot) == .later)
            let reply = slot.cameBack(.timedOut)
            #expect(reply == (i == 5 ? .recreateSurface : .timedOut))
        }
        #expect(!slot.afterDebtPaid && slot.state == .owed(timeouts: 0, probes: 0))
    }

    @Test func debtAndClaimsBelongToOneKernelObject() {
        let first = Permits(1)
        let second = Permits(1, object: 2)
        var slot = Slot()
        #expect(first.take(&slot) == .draw)
        #expect(second.take(&slot) == .draw)
        #expect(first.count == 0 && second.count == 0 && slot.boundObject == 2)
        slot.presented(object: 2)
        slot.presented(object: 2)
        #expect(slot.surplus == 1)
        #expect(first.take(&slot) == .later)
        #expect(slot.boundObject == 1 && slot.surplus == 0)
        #expect(slot.cameBack(.signalled) == .ready)
        #expect(second.take(&slot) == .draw)
        #expect(slot.state == .free && slot.boundObject == nil)
    }

    @Test func repaymentIsBoundedAndLeavesTheNextReleaseAlone() throws {
        var slot = Slot()
        let permits = Permits()
        for _ in 0..<70 { slot.presented(object: 1, poll: permits.poll) }
        #expect(slot.surplus == 70)
        permits.count = 72
        #expect(permits.take(&slot) == .later)
        #expect(slot.surplus == 6 && permits.count == 8)
        let current = try #require(slot.activeTicket)
        #expect(permits.poll() == .signalled)
        let reply = slot.cameBack(ticket: current, outcome: .signalled, at: 1, poll: permits.poll)
        #expect(reply == .ready)
        #expect(permits.count == 1 && slot.surplus == 0)
        #expect(permits.take(&slot) == .draw)
        #expect(permits.count == 1)
    }

    @Test func waitAgeSurvivesTimeoutRearmsAndClearsOnUnblockedDrawing() throws {
        var slot = Slot()
        let permits = Permits()
        slot.presented()
        #expect(permits.take(&slot, at: 1) == .later)
        #expect(slot.cameBack(.timedOut) == .timedOut)
        #expect(permits.take(&slot, at: 1.125) == .later)
        let ticket = try #require(slot.activeTicket)
        #expect(slot.cameBack(ticket: ticket, outcome: .signalled, at: 1.25) == .ready)
        #expect(permits.take(&slot) == .draw && slot.lastWaitUs == 250_000)
        #expect(slot.takeLastWaitUs() == 250_000)
        #expect(slot.takeLastWaitUs() == nil)
        slot.presented()
        permits.count = 1
        #expect(permits.take(&slot) == .draw && slot.lastWaitUs == nil)
    }

    @Test func failedRepaymentClearsTheOldHandleAndLateWake() throws {
        var slot = Slot()
        slot.presented(object: 1)
        slot.presented(object: 1)
        #expect(Permits().take(&slot) == .later)
        let ticket = try #require(slot.activeTicket)
        #expect(slot.cameBack(ticket: ticket, outcome: .signalled, at: 1, poll: { .failed }) == .failed)
        #expect(slot.boundObject == nil && slot.surplus == 0 && slot.lastWaitUs == nil)
        #expect(slot.cameBack(ticket: ticket, outcome: .signalled) == .stale)
    }
}
