import Foundation
import Testing
@testable import RunePerf

@Suite("Allocation traffic without an installed counter")
struct AllocationTrafficTests {
    @Test func countersStayUnknownAndReducersStillWork() {
        let counter = ProcessCountingAllocator()
        var hist = LatencyHistogram(budget: .milliseconds(5))
        var trend = RssTrend()
        for i in 0..<250 {
            hist.push(.microseconds(1_000 + i * 10))
            trend.push(.seconds(i), residentBytes: UInt64(100_000_000 + i * 1_024))
        }
        #expect(hist.quantile(.p995) != nil && trend.bytesPerSecond != nil)
        for _ in 0..<3 {
            let scratch = [UInt8](repeating: 0, count: 64)
            withExtendedLifetime(scratch) {
                #expect(counter.threadAllocations() == 0)
                #expect(counter.threadAllocatedBytes() == nil)
                #expect(counter.threadTraffic() == nil)
                #expect(counter.liveBytes() == nil && counter.heap() == nil)
                #expect(counter.takeAllocatedBytes() == nil)
            }
        }
    }

    @Test func pointerHooksPreserveTrafficAndWatermark() {
        let counter = ProcessCountingAllocator()
        let old = UnsafeMutableRawPointer.allocate(byteCount: 80, alignment: 8)
        let next = UnsafeMutableRawPointer.allocate(byteCount: 192, alignment: 8)
        defer { old.deallocate(); next.deallocate() }
        counter.recordAlloc(pointer: old, size: 80)
        #expect(counter.takeAllocatedBytes() == nil)
        counter.recordRealloc(old: UInt(bitPattern: old), oldSize: 80, new: next, newSize: 192)
        let expected = ThreadTraffic(requests: 2, bytes: 272)
        #expect(counter.threadTraffic() == expected && counter.liveBytes() == 192)
        counter.recordDealloc(pointer: next, size: 192)
        #expect(counter.threadTraffic() == expected && counter.liveBytes() == 0)
        #expect(counter.takeAllocatedBytes() == 192)
    }

    @Test func processJSONPreservesLargeRequestsAndCleansControlScalars() throws {
        let snapshot = ProcessSnapshot(
            pid: 42, timestampMs: 1, usage: .init(footprintBytes: 1000),
            threads: [.init(id: 2, name: "A\u{0080}B\u{009f}C😀", cpuSeconds: 0.5)],
            heap: .init(liveBytes: 300, largestBytes: Int.max, tags: ["a\u{7f}b": 12]),
            gauges: ["外\u{9f}部": 200]
        )
        let decoded = try #require(try JSONSerialization.jsonObject(with: Data(snapshot.toJSON().utf8))
                                   as? [String: Any])
        #expect((decoded["threads"] as? [[String: Any]])?.first?["name"] as? String == "ABC😀")
        let heap = try #require(decoded["heap"] as? [String: Any])
        #expect(heap["largest"] as? Int == Int.max)
        #expect((heap["tags"] as? [String: Int])?["ab"] == 12)
        #expect((decoded["gauges"] as? [String: Int])?["外部"] == 200)
    }
}
