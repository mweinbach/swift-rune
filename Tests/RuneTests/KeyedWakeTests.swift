import Testing
@testable import Rune

@MainActor
@Suite
struct KeyedWakeTests {
    private func timer() -> Runtime<[Double]> {
        let rt = Runtime(state: [Double](), viewport: Vec2(100, 100)) { _, _ in el() }
        rt.poll = { state, clock, _ in state.append(clock); return false }
        _ = rt.frameStep(dt: 0)
        rt.state.removeAll()
        return rt
    }

    @Test func cancellationsAndSharedDeadlines() {
        let rt = timer()
        let early = WakeKey(1), late = WakeKey(2)
        rt.update { _, tx in
            tx.wakeAtKey(early, 3)
            tx.wakeAtKey(late, 7)
        }
        rt.schedulePendingWakes()
        #expect(rt.wakeDeadline() == 3)
        rt.update { _, tx in tx.cancelWake(late) }
        rt.schedulePendingWakes()
        _ = rt.frameStep(dt: 8)
        #expect(rt.state == [3, 8])
        #expect(rt.wakeDeadline() == nil)

        rt.state.removeAll()
        rt.update { _, tx in tx.wakeAtKey(early, 10) }
        rt.schedulePendingWakes()
        rt.update { _, tx in tx.cancelWake(early) }
        // The commit hasn't promoted the cancel yet. It supersedes the armed deadline.
        _ = rt.frameStep(dt: 4)
        #expect(rt.state == [12])
        #expect(rt.wakeDeadline() == nil)

        rt.update { _, tx in
            tx.wakeAt(15)
            tx.wakeAtKey(early, 15)
            tx.wakeAtKey(late, 15)
        }
        rt.schedulePendingWakes()
        rt.update { _, tx in tx.cancelWake(early) }
        rt.schedulePendingWakes()
        #expect(rt.keyedWakeSchedule.armed.map(\.key) == [late])
        rt.update { _, tx in tx.cancelWake(late) }
        rt.schedulePendingWakes()
        #expect(rt.wakeDeadline() == 15 && rt.keyedWakeSchedule.armed.isEmpty)
        rt.state.removeAll()
        _ = rt.frameStep(dt: 5)
        #expect(rt.state == [15, 17])
    }

    @Test func sortedIdempotentArmsDebounceAndNormalize() {
        let rt = timer()
        let k = WakeKey(10)
        #expect(k.raw() == 10)
        rt.update { _, tx in
            tx.wakeAtKey(k, 4)
            tx.wakeAtKey(WakeKey(2), 5)
            tx.wakeAtKey(WakeKey(3), 4)
        }
        rt.schedulePendingWakes()
        let capacity = rt.keyedWakeSchedule.armed.capacity
        #expect(rt.keyedWakeSchedule.armed.map(\.key.rawValue) == [3, 10, 2])
        for _ in 0..<128 {
            rt.update { _, tx in tx.wakeAtKey(k, 4) }
            rt.schedulePendingWakes()
        }
        #expect(rt.keyedWakeSchedule.armed.capacity == capacity)
        rt.update { _, tx in
            tx.wakeAtKey(k, 1234)
            tx.wakeAtKey(WakeKey(3), .infinity)
            tx.wakeAtKey(WakeKey(2), .nan)
        }
        rt.schedulePendingWakes()
        #expect(rt.pollWakeDeadline() == 1234 && rt.keyedWakeSchedule.armed.count == 1)
        rt.update { _, tx in tx.wakeAtKey(k, Double.greatestFiniteMagnitude) }
        rt.schedulePendingWakes()
        #expect(rt.pollWakeDeadline() == 31_536_000)
        rt.update { _, tx in tx.wakeAtKey(k, 0.1234567890123456) }
        rt.schedulePendingWakes()
        #expect(rt.pollWakeDeadline()?.bitPattern == 0.1234567890123456.bitPattern)
        for _ in 0..<8 {
            rt.update { _, tx in tx.wakeAfterKey(k, .milliseconds(250)) }
            rt.schedulePendingWakes()
            _ = rt.frameStep(dt: 0.125)
            #expect(rt.keyedWakeSchedule.armed.count == 1)
        }
        #expect(rt.clock() == 1)
        #expect(rt.pollWakeDeadline() == 1.125)
        rt.state.removeAll()
        _ = rt.frameStep(dt: 0.5)
        #expect(rt.state == [1.125, 1.5])
        rt.update { _, tx in tx.wakeAtKey(k, -12) }
        rt.schedulePendingWakes()
        #expect(rt.nextWake() == 0 && rt.pollWakeDeadline() == 0)
        _ = rt.frameStep(dt: 0)
        #expect(rt.nextWake() == nil)
        rt.update { _, tx in tx.wakeAtKey(k, 1.5 + 1e-12) }
        rt.schedulePendingWakes()
        #expect(rt.nextWake() == 1e-9)
        _ = rt.frameStep(dt: rt.nextWake() ?? 0)
        #expect(rt.clock() >= 1.5 + 1e-12 && rt.nextWake() == nil)
    }

    @Test func hiddenPollingAndNextWakeCadence() {
        let rt = Runtime(state: [Double](), viewport: Vec2(110, 90)) { _, _ in el() }
        let k = WakeKey(8)
        rt.poll = { state, clock, tx in
            state.append(clock)
            if state.count < 3 { tx.wakeAfterKey(k, .milliseconds(125)) }
            return false
        }
        #expect(rt.clock() == 0 && rt.nextWake() == nil)
        _ = rt.frameStep(dt: 0)
        #expect(rt.nextWake() == 0.125)
        for _ in 0..<4 {
            guard let wait = rt.nextWake() else { break }
            #expect(wait > 0)
            _ = rt.frameStep(dt: wait)
        }
        #expect(rt.state == [0, 0.125, 0.25])
        #expect(rt.clock() == 0.25 && rt.nextWake() == nil)

        rt.poll = { state, clock, tx in
            state.append(clock)
            if clock < 2 { tx.wakeAtKey(k, 2) } else { tx.cancelWake(k) }
            return false
        }
        rt.update { _, tx in tx.wakeAtKey(k, 1) }
        rt.schedulePendingWakes()
        _ = rt.pollHidden(at: 1)
        #expect(rt.pollWakeDeadline() == 2)
        _ = rt.pollHidden(at: 2)
        #expect(rt.pollWakeDeadline() == nil)
    }
}
