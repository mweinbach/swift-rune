import Foundation
import Testing
@testable import Rune

private final class SlotEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [UInt64] = []

    func append(_ ticket: UInt64) { lock.withLock { queue.append(ticket) } }
    var events: [UInt64] { lock.withLock { queue } }
}

@Suite("Generation-safe Metal drawable wakeups")
struct MetalSlotWakeTests {
    @Test func oneDeliveryPerTicketEvenWithConcurrentCompletions() {
        let events = SlotEvents()
        let wake = MetalSlotWake(send: events.append)
        let binding = wake.bind(), armed = binding.arm()
        wake.noteSlotBusy(target: 47, urgent: false)
        DispatchQueue.concurrentPerform(iterations: 128) { _ in armed.fire() }
        #expect(events.events == [armed.ticket])
        let expected = PendingSlotRetry(target: 47, urgent: false, generation: wake.generation, ticket: armed.ticket)
        #expect(wake.takeWake(armed.ticket) == expected)
        #expect(wake.takeWake(armed.ticket) == nil)
        #expect(!wake.isWaiting)
        wake.stageActiveRetry(expected)
        #expect(wake.takeActiveRetry() == expected)
        #expect(wake.takeActiveRetry() == nil)
        let early = binding.arm()
        early.fire()
        wake.noteSlotBusy(target: nil, urgent: true)
        #expect(wake.takeWake(early.ticket)?.urgent == true)
        #expect(events.events == [armed.ticket, early.ticket])
    }

    @Test func lateCompletionCannotConsumeNewRetryAfterFallbackAcquire() {
        let events = SlotEvents()
        let wake = MetalSlotWake(send: events.append)
        let binding = wake.bind(), old = binding.arm()
        let generation = wake.generation
        wake.noteSlotBusy(target: 0.017, urgent: false)
        wake.noteAcquired()
        let current = binding.arm()
        #expect(current.ticket > old.ticket)
        wake.noteSlotBusy(target: 0.033, urgent: true)
        old.fire()
        #expect(events.events.isEmpty)
        #expect(wake.takeWake(old.ticket) == nil)
        #expect(wake.ticket == current.ticket && wake.isWaiting)
        current.fire()
        #expect(events.events == [current.ticket])
        #expect(wake.takeWake(current.ticket) ==
            PendingSlotRetry(target: 0.033, urgent: true, generation: generation, ticket: current.ticket))
    }

    @Test func queuedTicketFromOldBindingLeavesNewWaiterIntact() {
        let events = SlotEvents()
        let wake = MetalSlotWake(send: events.append)
        let oldBinding = wake.bind(), old = oldBinding.arm()
        wake.noteSlotBusy(target: 1, urgent: false)
        old.fire()
        let current = wake.bind().arm()
        #expect(oldBinding.activeTicket == 0)
        wake.noteSlotBusy(target: 2, urgent: false)
        #expect(wake.takeWake(old.ticket) == nil)
        #expect(wake.isWaiting && wake.ticket == current.ticket)
        old.fire()
        current.fire()
        #expect(events.events == [old.ticket, current.ticket])
        #expect(wake.takeWake(current.ticket)?.target == 2)
    }

    @Test func detachAndDropInvalidateOutstandingCallbacks() {
        let events = SlotEvents()
        let stale: ArmedSlotWake
        do {
            let wake = MetalSlotWake(send: events.append)
            let old = wake.bind().arm()
            let generation = wake.generation
            wake.noteSlotBusy(target: 1, urgent: true)
            wake.detach()
            #expect(wake.generation == 0 && wake.ticket == 0 && !wake.isWaiting)
            old.fire()
            stale = wake.bind().arm()
            #expect(stale.ticket > old.ticket && wake.generation > generation)
            wake.noteSlotBusy(target: 2, urgent: false)
            old.fire()
            #expect(wake.isWaiting)
        }
        stale.fire()
        #expect(events.events.isEmpty)
    }

    @Test func slotAvailableWakesOnceAtCapacityWithNoDoubleRelease() throws {
        let events = SlotEvents()
        let wake = MetalSlotWake(send: events.append)
        let pool = MetalDrawableSlots(), binding = wake.bind()
        let first = try #require(pool.reserve(limit: 2, binding: binding))
        let second = try #require(pool.reserve(limit: 2, binding: binding))
        #expect(pool.reserve(limit: 2, binding: binding) == nil)
        wake.noteSlotBusy(target: 20, urgent: false)
        let ticket = wake.ticket
        DispatchQueue.concurrentPerform(iterations: 64) { _ in first.release() }
        #expect(events.events == [ticket])
        #expect(wake.takeWake(ticket)?.target == 20)
        let third = try #require(pool.reserve(limit: 2, binding: binding))
        #expect(pool.reserve(limit: 1, binding: binding) == nil)
        wake.noteSlotBusy(target: 21, urgent: true)
        second.release()
        #expect(events.events == [ticket])
        third.release()
        #expect(events.events == [ticket, wake.ticket])
        #expect(wake.takeWake(wake.ticket)?.target == 21)
    }
}
