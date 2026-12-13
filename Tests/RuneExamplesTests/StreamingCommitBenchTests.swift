import Testing
import Rune
import RunePerf
@testable import RuneStreamingCommitBench

@Suite("Streaming commit workload", .serialized)
struct StreamingCommitBenchTests {
    @Test(arguments: [false, true])
    func changesOnlyTheTailAndRetainsAWindowOfMessages(versioned: Bool) throws {
        let runtime = Runtime(state: StreamingCommitBench.State(versioned: versioned),
                              viewport: Vec2(1440, 900), pixelScale: 2, systemDark: true,
                              view: StreamingCommitBench.view)
        for i in 1...5 {
            runtime.state.revision = UInt64(i)
            runtime.invalidate()
            runtime.frame(at: Double(i) / 60)
        }
        let nodes = runtime.elements()
        let messages = nodes.compactMap(\.key).filter { $0.hasPrefix("message-") }
        #expect((20...30).contains(messages.count))
        #expect(messages.last == "message-2999")
        #expect(Set(messages).count == messages.count)
        let contents = nodes.compactMap(\.text).filter { $0.hasPrefix("Streaming response revision ") }
        #expect(contents.count == messages.count)
        #expect(contents.last == "Streaming response revision 5: deterministic text payload")
        #expect(contents.dropLast().allSatisfy { $0.hasPrefix("Streaming response revision 0:") })
    }

    @Test(arguments: [60, 120])
    func samplesIncludeCommitAndNestedPhases(hz: Int) throws {
        let prior = FrameProfiling.isEnabled
        let result = try StreamingCommitBench.run(versioned: hz == 120, hz: hz, frames: 4, warmup: 6)
        #expect(FrameProfiling.isEnabled == prior)
        #expect(result.samples == 4)
        #expect(result.p50 > 0 && result.p95 >= result.p50)
        #expect(result.means.count == 12 && result.means[0] > 0 && result.means[2] > 0)
        #expect(result.means[1] >= result.means[2])
        #expect(result.output.contains("hz=\(hz) mounted=\(result.mounted)"))
    }

    @Test func checkRequiresCountersAndEnforcesBothBudgets() throws {
        func check(_ traffic: [ThreadTraffic]?) throws {
            try StreamingCommitBench.Result(versioned: false, hz: 60, mounted: 25, samples: 2,
                                            p50: 0, p95: 0, means: Array(repeating: 0, count: 12),
                                            allocations: traffic).checkBudget()
        }
        #expect(throws: StreamingCommitBench.Failure.self) { try check(nil) }
        var traffic = Array(repeating: ThreadTraffic(), count: 6)
        traffic[1] = ThreadTraffic(requests: 240, bytes: 1200)
        try check(traffic)
        traffic[1].requests += 1
        #expect(throws: StreamingCommitBench.Failure.self) { try check(traffic) }
        traffic[1].requests = 0
        traffic[5].requests = 1
        #expect(throws: StreamingCommitBench.Failure.self) { try check(traffic) }
    }
}
