import Testing
@testable import RunePerf

@Suite("Live performance reducers")
struct LiveTests {
    @Test func replacingLatestPreservesWindowOrderBinsAndBreachBits() {
        var h = LatencyHistogram(budget: .milliseconds(5))
        let empty = h.replaceLatest(.milliseconds(10))
        #expect(!empty)
        h.push(.milliseconds(1))
        for _ in 1..<latencyWindow { h.push(.milliseconds(2)) }
        let replacedTail = h.replaceLatest(.milliseconds(7))
        #expect(replacedTail)
        #expect(h.count == latencyWindow && h.breaches == 1)
        #expect(h.mean == .nanoseconds(2_004_000))
        #expect(h.max == .milliseconds(7))
        h.push(.milliseconds(2))
        #expect(h.mean == .nanoseconds(2_005_000))
        let atLimit = h.replaceLatest(.milliseconds(5))
        #expect(atLimit)
        #expect(h.breaches == 2)
        let resetTail = h.replaceLatest(.zero)
        #expect(resetTail)
        #expect(h.breaches == 1)
        #expect(h.quantile(.p50)?.contains(.milliseconds(2)) == true)
        h.clear()
        let afterClear = h.replaceLatest(.seconds(1))
        #expect(!afterClear)
    }

    @Test func latencyHistogramMatchesExactSortedNearestRankThroughEvictions() throws {
        var histogram = LatencyHistogram(budget: .milliseconds(5))
        #expect(histogram.isEmpty && histogram.mean == nil && histogram.max == nil)
        #expect(histogram.quantile(.p50) == nil)
        #expect(histogram.verdict(200) == .warming(count: 0, target: 200))
        let edges: [UInt64] = [0, 49_999, 50_000, 9_999_999, 10_000_000, 64_999_999, 65_000_000,
                               600_000_000, 4_999_000, 5_000_000]
        var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
        var reference = [UInt64]()
        for step in 0..<1_350 {
            let ns: UInt64
            if step % 23 < edges.count {
                ns = edges[step % 23]
            } else {
                seed ^= seed << 13
                seed ^= seed >> 7
                seed ^= seed << 17
                ns = seed % 20_000 * 1_000
            }
            histogram.push(.nanoseconds(ns))
            if reference.count == latencyWindow { reference.removeFirst() }
            reference.append(ns)
            guard [1, 2, 199, 200, 201, 999, 1_000, 1_001, 1_350].contains(step + 1) || step % 37 == 0 else {
                continue
            }
            #expect(histogram.count == reference.count)
            let sorted = reference.sorted()
            for quantile in Quantile.allCases {
                let expected = Duration.nanoseconds(sorted[quantile.rank(sorted.count) - 1])
                let range = try #require(histogram.quantile(quantile))
                #expect(range.contains(expected))
            }
            #expect(histogram.max == .nanoseconds(sorted.last!))
            #expect(histogram.breaches == reference.count(where: { $0 >= 5_000_000 }))
            #expect(histogram.mean == .nanoseconds(reference.reduce(0, +) / UInt64(reference.count)))
        }
    }

    @Test func finiteAndOverflowBinBoundaries() {
        let cases: [(Int, Int, Int?)] = [
            (0, 0, 50), (49_999, 0, 50), (50_000, 50, 100),
            (9_999_999, 9_950, 10_000), (10_000_000, 10_000, 11_000),
            (64_999_999, 64_000, 65_000), (65_000_000, 65_000, nil), (600_000_000, 65_000, nil),
        ]
        var histogram = LatencyHistogram(budget: .milliseconds(5))
        for (ns, lower, upper) in cases {
            histogram.clear()
            histogram.push(.nanoseconds(ns))
            let bin = BinRange(lower: .microseconds(lower), upperExclusive: upper.map { .microseconds($0) })
            #expect(histogram.quantile(.p995) == bin)
        }
    }

    @Test func verdictDistinguishesFiveAndSixBreachesWithinSameBin() {
        var histogram = LatencyHistogram(budget: .microseconds(5_020))
        for _ in 0..<995 { histogram.push(.microseconds(5_010)) }
        for _ in 0..<5 { histogram.push(.microseconds(5_020)) }
        #expect(histogram.breaches == 5)
        #expect(histogram.verdict(200) == .calm)
        histogram.push(.microseconds(5_030))
        #expect(histogram.breaches == 6)
        #expect(histogram.verdict(200) == .breach)
        #expect(histogram.verdict(at: .p99, target: 200) == .calm)
        #expect(histogram.verdict(at: .p50, target: 1_001) == .warming(count: 1_000, target: 1_001))
        histogram.clear()
        histogram.push(.milliseconds(12))
        #expect(histogram.breaches == 1 && histogram.verdict(200) == .warming(count: 1, target: 200))
        for _ in 0..<latencyWindow { histogram.push(.microseconds(1)) }
        #expect(histogram.max == .microseconds(1) && histogram.breaches == 0)
    }

    @Test func packedNanosecondsSaturateAndEvictWithoutLosingRawBreaches() {
        #expect(MemoryLayout<LatencyHistogram>.size <= 4_736)
        var histogram = LatencyHistogram(budget: .seconds(1))
        let huge = Duration.seconds(UInt64.max) + .nanoseconds(999_999_999)
        let saturated = Duration.nanoseconds(UInt32.max)
        for _ in 0..<2 * latencyWindow { histogram.push(huge) }
        #expect(histogram.mean == saturated && histogram.max == saturated)
        #expect(histogram.breaches == latencyWindow)
        for _ in 0..<latencyWindow { histogram.push(.milliseconds(9)) }
        #expect(histogram.mean == .milliseconds(9))
        #expect(histogram.max == .milliseconds(9) && histogram.breaches == 0)

        var slow = LatencyHistogram(budget: .seconds(5))
        slow.push(.seconds(6))
        #expect(slow.verdict(1) == .breach && slow.breaches == 1)
        slow.push(.milliseconds(4_500))
        #expect(slow.mean == saturated && slow.breaches == 1)
        for _ in 0..<latencyWindow { slow.push(.seconds(1)) }
        #expect(slow.breaches == 0 && slow.verdict(1) == .calm)
        #expect(slow.mean == .seconds(1) && slow.max == .seconds(1))
    }

    @Test func trendHandlesIrregularSamplesDuplicatesGapsAndFullPrecision() throws {
        var trend = RssTrend()
        for t in [0, 500, 1_500] {
            trend.push(.milliseconds(t), residentBytes: UInt64(100_000_000 + t * 1_000))
        }
        #expect(trend.bytesPerSecond == nil)
        trend.push(.milliseconds(3_250), residentBytes: 103_250_000)
        trend.push(.seconds(2), residentBytes: 999_999_999)
        trend.push(.milliseconds(3_250), residentBytes: 103_250_000)
        let slope = try #require(trend.bytesPerSecond)
        #expect(abs(slope - 1_000_000) < 1e-6 && trend.count == 4)
        trend.push(.seconds(100), residentBytes: 2)
        #expect(trend.count == 1 && trend.bytesPerSecond == nil)
        trend.clear()
        for t in [0, 1, 3, 5] { trend.push(.seconds(t), residentBytes: 512 << 20) }
        #expect(trend.bytesPerSecond == 0)
        trend.clear()
        for t in [0, 2, 7] { trend.push(.seconds(t), residentBytes: UInt64((500 - t * 2) << 20)) }
        let negative = try #require(trend.bytesPerSecond)
        #expect(abs(negative + Double(2 << 20)) < 1e-3)
        trend.clear()
        for t in 0...50 { trend.push(.seconds(t), residentBytes: UInt64.max - UInt64(t)) }
        #expect(trend.count == 24 && trend.bytesPerSecond == -1)
    }

    @Test func cacheHitRateDoesNotUseSaturatedSum() {
        #expect(CacheCounts().hitRate == nil)
        let huge = CacheCounts(hits: .max, misses: .max)
        #expect(huge.total == UInt64.max && huge.hitRate == 0.5)
        #expect(huge.saturatingAdd(huge) == huge)
        #expect(CacheCounts(hits: 4, misses: 2).saturatingSub(.init(hits: 3, misses: 3)) == .init(hits: 1))
    }

    @Test func inlineStorageDoesNotConsumeAllocationWatermark() {
        let tracker = ProcessCountingAllocator()
        tracker.recordAlloc(size: 0)
        #expect(tracker.takeAllocatedBytes() == nil)
        tracker.recordAlloc(size: 256)
        let before = tracker.threadAllocations()
        var latency = LatencyHistogram(budget: .milliseconds(5))
        var trend = RssTrend()
        for i in 0..<1_200 {
            latency.push(.microseconds(500 + (i % 50) * 150))
            _ = latency.quantile(.p995)
            _ = latency.verdict(200)
            if i % 50 == 0 {
                trend.push(.seconds(i / 50), residentBytes: UInt64(100_000_000 + i * 4_096))
                _ = trend.bytesPerSecond
            }
        }
        latency.clear()
        trend.clear()
        let packedBytes = latencyWindow * MemoryLayout<UInt32>.stride
        let bitsetBytes = (latencyWindow + 63) / 64 * MemoryLayout<UInt64>.stride
        #expect(MemoryLayout<LatencyHistogram>.size >= packedBytes + bitsetBytes)
        #expect(tracker.threadAllocations() == before)
        #expect(tracker.takeAllocatedBytes() == 256)
    }
}
