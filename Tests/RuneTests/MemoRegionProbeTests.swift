import Testing
@testable import Rune

@Suite("Region verification and nested memo boundaries")
struct MemoRegionProbeTests {
    @Test func regionProbeChecksChangedVersionsWithoutWritingToTheMemoCache() {
        let cache = MemoCache()
        var built: [Int] = []
        func view(_ regionRevision: Int, _ memoRevision: Int) -> El<Void> {
            MemoScope.enter(cache: cache, envHash: 1) {
                regionWith("outer", inputs: regionRevision) {
                    memo("inner", deps: memoRevision) {
                        built.append(memoRevision)
                        return text("unchanged")
                    }
                }
            }
        }
        _ = view(0, 1)
        let initial = cache.cacheCounts
        #expect(built == [1])
        _ = view(0, 1)
        #expect(built == [1])
        _ = view(0, 2)
        #if DEBUG
        #expect(built == [1, 2])
        #else
        #expect(built == [1])
        #endif
        let after = cache.cacheCounts
        #expect(after.misses == initial.misses)
        #expect(after.hits == initial.hits + 2)
        // The probe never replaces the committed inner version. A real
        // rebuild with version 1 must still find its cached subtree.
        let before = built.count
        _ = view(1, 1)
        #expect(built.count == before)
        _ = view(2, 2)
        #expect(built.count == before + 1)
        #expect(built.last == 2)
    }
}
