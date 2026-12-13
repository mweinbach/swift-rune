import Foundation
import Testing
@testable import Rune

@Suite("Browser task lanes", .serialized)
struct WebTaskLanesTests {
    private typealias Lanes = WebTaskLanes<Int, String>

    private func next(_ lanes: inout Lanes) throws -> Lanes.Claim {
        let claimed = lanes.claim()
        return try #require(claimed)
    }

    @Test func twelveSuspendedBackgroundJobsLeaveFourForegroundRunners() throws {
        var lanes = Lanes()
        #expect(lanes.idleShared == 12 && lanes.idleForeground == 4)
        for number in 0..<13 { lanes.push(number, lane: .background) }
        var busy: [Lanes.Claim] = []
        for number in 0..<12 {
            let claim = try next(&lanes)
            guard case .work(let value) = claim.item else { Issue.record("expected background work"); return }
            #expect(claim.slot < 12 && value == number)
            busy.append(claim)
        }
        #expect(lanes.claim() == nil)
        #expect(lanes.idleShared == 0 && lanes.idleForeground == 4)
        for number in 0..<4 {
            lanes.push(100 + number, lane: .foreground)
            let claim = try next(&lanes)
            guard case .work(let value) = claim.item else { Issue.record("expected foreground work"); return }
            #expect(claim.slot >= 12 && value == 100 + number)
            busy.append(claim)
        }
        #expect(lanes.idleShared == 0 && lanes.idleForeground == 0)
        lanes.finish(busy.removeLast())
        #expect(lanes.claim() == nil)
        lanes.finish(busy.removeFirst())
        let last = try next(&lanes)
        guard case .work(let value) = last.item else { Issue.record("missing queued work"); return }
        #expect(value == 12)
        lanes.finish(last)
        for claim in busy { lanes.finish(claim) }
        #expect(lanes.idleShared == 12 && lanes.idleForeground == 4)
    }

    @Test func workUsesSharedSlotsFirstAndGivesBackgroundABoundedTurn() throws {
        var lanes = Lanes()
        for number in 0..<24 { lanes.push(number, lane: .foreground) }
        for number in 0..<3 { lanes.push(100 + number, lane: .background) }
        for round in 0..<3 {
            for i in 0..<8 {
                let job = try next(&lanes)
                guard case .work(let value) = job.item else { Issue.record("missing job"); return }
                #expect(value == round * 8 + i)
                #expect(job.slot < 12)
                lanes.finish(job)
            }
            #expect(lanes.popShared() == 100 + round)
        }
        #expect(lanes.popShared() == nil)
        for i in 1...32 {
            lanes.push(i, lane: .foreground)
            #expect(lanes.popShared() == i)
        }
        lanes.push(33, lane: .foreground)
        lanes.push(34, lane: .background)
        #expect(lanes.popShared() == 33)
        #expect(lanes.popShared() == 34)
    }

    @Test func sleepingChannelsHaveSeparateClaimsAndDoNotLoseAnInFlightSend() throws {
        var lanes = Lanes()
        lanes.push(7, lane: .foreground)
        lanes.register("A")
        lanes.register("B")
        lanes.register("C")
        let a = try next(&lanes)
        let b = try next(&lanes)
        guard case .drain(_, "A") = a.item, case .drain(_, "B") = b.item else {
            Issue.record("pending channels must precede foreground work"); return
        }
        lanes.finish(b, done: true)
        #expect(lanes.pump() == 1)
        let c = try next(&lanes)
        guard case .drain(_, "C") = c.item else { Issue.record("sibling was starved"); return }
        lanes.finish(c)
        let work = try next(&lanes)
        guard case .work(7) = work.item else { Issue.record("reentered a busy handler"); return }
        #expect(lanes.claim() == nil)
        lanes.finish(a)
        let a2 = try next(&lanes)
        guard case .drain(_, "A") = a2.item else { Issue.record("lost a wake while parked"); return }
        lanes.finish(a2, done: true)
        lanes.finish(work)
        let c2 = try next(&lanes)
        guard case .drain(_, "C") = c2.item else { Issue.record("work did not pump its channel"); return }
        lanes.finish(c2, done: true)
        #expect(lanes.pump() == 0)
        #expect(lanes.claim() == nil)
    }

    @Test func serviceDrainsOnSendAndStopsWithoutHoldingTheInboxLock() async throws {
        let values = TaskQueueTests.Box<[Int]>([])
        let pool = WebTaskPool()
        let queue = Queue(inner: QueueInner<Int>(name: "events", each: { value in
            values.update { $0.append(value) }
            return value == 70 ? .break : .continue
        }, webPool: pool))
        let copy = queue
        for i in 0..<70 {
            try (i.isMultiple(of: 2) ? queue : copy).send(i).get()
        }
        #expect(await TaskQueueTests.waitUntil { !queue.inner.isDraining })
        #expect(values.value == Array(0..<70))
        try copy.send(70).get()
        #expect(await TaskQueueTests.waitUntil { !queue.inner.isDraining })
        #expect(values.value == Array(0...70))
        #expect(TaskQueueTests.rejected(queue.send(71)) == 71)
    }

    @Test func nativeSpawnBackgroundRunsOnThePooledPath() async throws {
        let called = TaskQueueTests.Box(0)
        try RuneTask.spawnBackground(name: "batch") { called.update { $0 += 1 } }
        #expect(await TaskQueueTests.waitUntil { called.value == 1 })
    }
}
