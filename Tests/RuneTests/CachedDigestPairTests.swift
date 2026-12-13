import Testing
@testable import Rune

@Suite("Two-lane cached subtrees")
struct CachedDigestPairTests {
    @Test func bothLanesAndSingleLaneEntriesRemainIndependent() {
        let cache = MemoCache()
        let a = memoDigest128("one", 17, 1)
        let b = memoDigest128("one", 17, 1)
        let c = memoDigest128("one", 17, 2)
        #expect(a.0 == b.0 && a.1 == b.1)
        #expect(a.0 != c.0 || a.1 != c.1)
        var builds = 0
        func draw(_ hi: UInt64) -> [String?] {
            MemoScope.enter(cache: cache, envHash: 9) {
                let frames: [El<Void>] = [
                    cached((1, 2)) { builds += 1; return text("pair 1") },
                    cached((1, hi)) { builds += 1; return text("pair \(hi)") },
                    cached((2, 2)) { builds += 1; return text("pair 2") },
                    cached(UInt64(1)) { builds += 1; return text("legacy") },
                ]
                return frames.map(\.plainText)
            }
        }
        let expected = ["pair 1", "pair 8", "pair 2", "legacy"]
        #expect(draw(8) == expected)
        #expect(draw(8) == expected)
        #expect(builds == 4)
        #expect(cache.cacheCounts.hits == 4)
        #expect(draw(9) == ["pair 1", "pair 9", "pair 2", "legacy"])
        #expect(builds == 5)
    }

    @Test func duplicatePairsUseOccurrenceSlotsAndKeepAuthoredKeys() {
        let cache = MemoCache()
        var builds = 0
        func draw() -> [El<Void>] {
            MemoScope.enter(cache: cache, envHash: 1) {
                (0..<3).map { i in
                    cached((99, 100)) {
                        builds += 1
                        let label: El<Void> = text("\(i)")
                        return i == 0 ? label : label.key("row-\(i)")
                    }
                }
            }
        }
        let first = draw()
        #expect(first.map(\.keyId) == [nil, "row-1", "row-2"])
        let next = draw()
        #expect(next.map(\.keyId) == first.map(\.keyId))
        #expect(next.map(\.plainText) == ["0", "1", "2"])
        #expect(builds == 3)
        #expect(cache.cacheCounts.hits == 3 && cache.cacheCounts.misses == 3)
    }
}
