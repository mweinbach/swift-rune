import Testing
@testable import Rune

@Suite("Desktop producer wake admission")
struct DesktopProducerWorkTests {
    @Test func hiddenWindowsDrainOnceAndOnlyChangedLaunchersRequestHiddenPixels() {
        let runtime = Runtime(state: 0, viewport: Vec2(160, 80)) { _, _ in el().sizeFull() }
        _ = runtime.frame(at: 0)
        runtime.setLiveVisible(false, at: 0)
        runtime.poll = { value, _, tx in
            value += 1
            tx.wakeAfter(30)
            return value == 2
        }
        let commits = runtime.commitCount
        var queried = false
        var facts = WakeFacts(window: true)
        func work(_ at: Double) -> (work: WakeWork, polled: Bool) {
            WakeWork.forProducer(facts, source: runtime, at: at) {
                queried = true
                return false
            }
        }
        let first = work(1)
        #expect(first.polled && first.work == .nothing)
        #expect(runtime.state == 1)
        facts.quiet = true
        let quiet = work(1.5)
        #expect(!quiet.polled && quiet.work == .nothing)
        #expect(runtime.state == 1)
        facts.quiet = false
        facts.launcher = true
        let second = work(2)
        #expect(second.polled && second.work == .hiddenFrame)
        #expect(runtime.state == 2)
        #expect(runtime.commitCount == commits)
        #expect(!queried)
    }

    @Test func aShowUsesTheCacheAndCoverBypassesTheMinimizedQuery() {
        var facts = WakeFacts(window: true, launcher: true, visible: true)
        var queries = 0
        func work(minimized: Bool = false) -> WakeWork {
            WakeWork.forProducer(facts, source: nil, at: 0) {
                queries += 1
                return minimized
            }.work
        }
        #expect(work() == .nothing)
        facts.changed = true
        #expect(work() == .paint)
        facts.launcher = false
        facts.covered = true
        #expect(work() == .coveredFrame)
        #expect(queries == 1)
        facts.covered = false
        #expect(work(minimized: true) == .coveredFrame)
        #expect(queries == 2)
        facts.quiet = true
        #expect(work() == .nothing)
        facts.window = false
        #expect(work() == .nothing)
        #expect(queries == 2)
    }

    @Test func hidingThePreviousVisibleWindowDoesNotInjectAnotherPoll() {
        let runtime = Runtime(state: 0, viewport: Vec2(160, 80)) { _, _ in el().sizeFull() }
        runtime.poll = { value, _, _ in value += 1; return true }
        let work = WakeWork.forProducer(WakeFacts(window: true, visible: false, wasShown: true),
                                        source: runtime, at: 1) { true }
        #expect(!work.polled && work.work == .nothing)
        #expect(runtime.state == 0)
    }
}
