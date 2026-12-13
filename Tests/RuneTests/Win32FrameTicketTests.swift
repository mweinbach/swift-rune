// crates/rune/src/window/win32/slot_tests.rs and slot_tp_tests.rs
import Testing
@testable import Rune

@Suite("Windows frame-slot reservations and timeout dispatch")
struct Win32FrameTicketTests {
    @Test func relativeFiletimeUsesHundredNanosecondUnits() {
        #expect(Win32FrameSlot.relativeFiletime(0) == 0)
        #expect(Win32FrameSlot.relativeFiletime(1) == -10_000)
        #expect(Win32FrameSlot.relativeFiletime(100) == -1_000_000)
        #expect(Win32FrameSlot.relativeFiletime(.max - 1) == -42_949_672_940_000)
        #expect(Win32FrameSlot.relativeFiletime(.max) == nil)
    }

    @Test func motionReservesOnePermitForTheNextDraw() throws {
        var slot = Win32FrameSlot()
        var calls: [UInt64] = []
        func arm(_ ticket: UInt64) -> Bool { calls.append(ticket); return true }
        slot.presented()
        #expect(slot.armAfterPresent(waitable: .signalled, register: arm) == .draw)
        #expect(slot.state == .ready)
        #expect(slot.armAfterPresent(waitable: .timeout, register: arm) == .draw)
        #expect(slot.state == .ready)
        #expect(slot.takePersistent(waitable: .timeout, register: arm) == .draw)
        #expect(slot.state == .claimed)
        #expect(calls.isEmpty)
        slot.presented()
        #expect(slot.armAfterPresent(waitable: .timeout, register: arm) == .later)
        let ticket = try #require(slot.activeTicket)
        #expect(slot.cameBack(ticket: ticket, outcome: .signalled) == .ready)
        #expect(slot.state == .ready)
        #expect(slot.takePersistent(waitable: .timeout, register: arm) == .draw)
        #expect(slot.state == .claimed && calls == [ticket])
    }

    @Test func registrationIsStableAcrossResizeAndStaleDeliveries() throws {
        var slot = Win32FrameSlot()
        var registrations: [UInt64] = []
        func arm(_ ticket: UInt64) -> Bool { registrations.append(ticket); return true }
        var previous: UInt64 = 0
        for _ in 0..<8 {
            slot.presented()
            #expect(slot.takePersistent(waitable: .timeout, register: arm) == .later)
            let ticket = try #require(slot.activeTicket)
            #expect(ticket > previous && ticket <= Win32FrameSlot.maxTicket)
            slot.reconfigured(ok: true)
            for stale in [0, previous, ticket + 1] {
                #expect(slot.cameBack(ticket: stale, outcome: .signalled) == .stale)
                #expect(slot.activeTicket == ticket)
            }
            #expect(slot.cameBack(ticket: ticket, outcome: .pending) == .stale)
            #expect(slot.takePersistent(waitable: .timeout, register: arm) == .later)
            #expect(slot.cameBack(ticket: ticket, outcome: .signalled) == .ready)
            #expect(slot.cameBack(ticket: ticket, outcome: .timedOut) == .stale)
            #expect(slot.takePersistent(waitable: .timeout, register: arm) == .draw)
            previous = ticket
        }
        #expect(registrations.count == 8)
    }

    @Test func failureReplacementAndLateWakesCannotConsumeANewPermit() throws {
        var slot = Win32FrameSlot()
        func wait() throws -> UInt64 {
            slot.presented()
            #expect(slot.takePersistent(waitable: .timeout) { _ in true } == .later)
            return try #require(slot.activeTicket)
        }
        let old = try wait()
        slot.reconfigured(ok: false)
        #expect(slot.state == .free && slot.activeTicket == nil)
        let next = try wait()
        #expect(slot.cameBack(ticket: old, outcome: .signalled) == .stale)
        #expect(slot.activeTicket == next && next != old)
        #expect(slot.cameBack(ticket: next, outcome: .failed) == .failed)
        #expect(slot.state == .free && slot.activeTicket == nil)
        let replaced = try wait()
        #expect(slot.takePersistent(waitable: nil) { _ in true } == .draw)
        #expect(slot.cameBack(ticket: replaced, outcome: .signalled) == .stale)
        #expect(slot.state == .free)
    }

    @Test func onlyTimeoutDrainsInputAndCompositorRepliesPreserveQuietTimers() {
        for reply in [Win32FrameSlot.CameBack.ready, .stale, .timedOut, .probe, .failed, .debtPaid, .recreateSurface] {
            var timer = WindowTimerFrame(owed: 1.25, isQuiet: true)
            reply.applyQuietTimer(&timer)
            #expect(timer.owed == 1.25)
            #expect(timer.isQuiet == (reply == .ready || reply == .debtPaid || reply == .stale))
            #expect(reply.shouldDrainInput == (reply == .timedOut))
            #expect(reply.shouldRedraw == (reply != .stale))
        }
    }

    @Test func timeoutClosesTheModalAndRefreshesAccessibilityWithoutGrantingADraw() throws {
        struct State { var open = true }
        let rt = Runtime(state: State(), viewport: Vec2(240, 120)) { state, _ in
            var root: El<State> = col().sizeFull()
                .child(el().key("button").size(100, 32).role(.button).label("Menu button").focusable())
            if state.open {
                root = root.child(col().key("dialog").size(140, 60).role(.dialog).label("Popup")
                    .modal(clickOutside: true) { $0.open = false }
                    .child(el().key("item").size(100, 32).role(.button).label("Open item").focusable()))
            }
            return root
        }
        func labels(_ node: AccessibilityNode) -> [String] {
            [node.label].compactMap { $0 } + node.children.flatMap(labels)
        }
        rt.setAccessibilityActive(true)
        _ = rt.frame(at: 0)
        #expect(labels(rt.accessibilitySnapshot()).contains("Popup"))
        var slot = Win32FrameSlot()
        slot.presented()
        #expect(slot.takePersistent(waitable: .timeout) { _ in true } == .later)
        rt.update(at: 0.01) { _, tx in
            tx.sendKey(KeyEvent(key: .escape))
            tx.holdFrame(maxSeconds: 1)
        }
        #expect(rt.hasPendingInput)
        #expect(!rt.drainWin32SlotInput(.ready, at: 0.02))
        #expect(rt.state.open && rt.hasPendingInput)
        let timeout = slot.cameBack(.timedOut)
        #expect(rt.drainWin32SlotInput(timeout, at: 0.1))
        #expect(!rt.state.open && !rt.hasPendingInput)
        #expect(rt.takeHoldFrame() == nil)
        let after = labels(rt.accessibilitySnapshot())
        #expect(after.contains("Menu button") && !after.contains("Popup"))
        #expect(!rt.drainWin32SlotInput(timeout, at: 0.2))
        #expect(slot.state == .owed(timeouts: 1, probes: 0))
        #expect(slot.takePersistent(waitable: .timeout) { _ in true } == .later)
    }
}
