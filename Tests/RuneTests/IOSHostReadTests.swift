import Testing
@testable import Rune

@Suite("iOS synchronous host reads")
struct IOSHostReadTests {
    @Test func deferDestroyUntilReadAndPreserveOrder() {
        let pump = IOSEventPump<IOSHostEvent>()
        var seen: [IOSHostEvent] = []
        let result = pump.guardRead({
            let nested: Int? = pump.guardRead({ 42 }, drain: { _ in Issue.record("nested drain") })
            #expect(nested == nil)
            for event: IOSHostEvent in [.wake, .destroy, .wake] {
                pump.dispatch(event) { _ in Issue.record("reentrant delivery") }
            }
            #expect(!pump.isDestroyed && seen.isEmpty)
            return 7
        }, drain: { seen.append($0) })
        #expect(result == 7)
        #expect(seen == [.wake, .destroy] && pump.isDestroyed)
    }

    @Test func throwStillDrainsAndRejectedDestroyCanRetry() {
        enum Probe: Error { case interrupted }
        let pump = IOSEventPump<IOSHostEvent>()
        pump.dispatchHandled(.destroy) { _ in false }
        #expect(!pump.isDestroyed)
        var seen: [IOSHostEvent] = []
        do {
            let _: Bool? = try pump.guardRead({
                pump.dispatch(.destroy) { _ in Issue.record("nested destroy") }
                throw Probe.interrupted
            }, drain: { seen.append($0) })
        } catch {}
        #expect(pump.isDestroyed && seen == [.destroy])
        let stale = pump.guardRead({ 1 }, drain: { _ in Issue.record("after destroy") })
        #expect(stale == nil)
    }
}
