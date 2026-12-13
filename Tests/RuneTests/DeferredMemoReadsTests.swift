import RuneMotion
import Testing
@testable import Rune

@Suite("Memoized row dependencies")
struct DeferredMemoReadsTests {
    private typealias Pair = (Tracked<Int>, Tracked<Int>)

    /// Exercise the same dependency frame as a mounted row without keeping
    /// runtime layout state around. A failing build must not publish a row.
    @discardableResult
    private func record<State>(
        _ list: El<State>, in cache: MemoCache, state: State, index: Int = 0
    ) throws -> El<State> {
        let source = try #require(list.virtualRowsSource)
        let rows = try #require(source.deferredReads)
        return MemoScope.withVirtualListScope(cache: cache, envHash: 0, pass: cache.currentPass) { scope in
            scope.virtualRow = ("list", String(index))
            let (row, tracked) = rows.record { source.build(state, index) }
            rows.insert(scope.topLevelReads.including(tracked), at: index)
            return row
        }
    }

    @Test func changingALateReadInvalidatesTheReusedChildAndItsNewParent() throws {
        let cache = MemoCache()
        let value = Tracked(10)
        func view(_ revision: Int) -> El<Tracked<Int>> {
            MemoScope.enter(cache: cache, envHash: 1) {
                regionWith("parent", inputs: revision) {
                    col().child(region("child") {
                        col().virtualRows(1, 20, key: { _, _ in "sample" }) { state, _ in
                            text("row \(state.value)")
                        }
                    })
                }
            }
        }
        let first = view(0).children[0]
        try record(first, in: cache, state: value)
        let second = view(1).children[0]
        #expect(first.virtualRowsSource === second.virtualRowsSource)
        #expect(cache.builds == 3)
        _ = view(1)
        #expect(cache.builds == 3)
        value.value = 30
        #expect(cache.hasInvalidatedReads(against: [:]))
        let replacement = view(1).children[0]
        #expect(cache.builds == 5)
        #expect(replacement.virtualRowsSource !== first.virtualRowsSource)
    }

    @Test func nestedRowsRetainExactlyTheLatestBranch() throws {
        let cache = MemoCache()
        let outer: El<Tracked<Int>> = MemoScope.enter(cache: cache, envHash: 0) {
            region("outer") {
                col().virtualRows(1, 20, key: { _, _ in "outer" }) { _, _ in
                    region("row") {
                        col().virtualRows(1, 20, key: { _, _ in "inner" }) { s, _ in text("row \(s.value)") }
                    }
                }
            }
        }
        let old = Tracked(1), current = Tracked(2)
        let inner = try record(outer, in: cache, state: current)
        try record(inner, in: cache, state: old)
        try record(inner, in: cache, state: current)
        old.touch()
        #expect(!cache.hasInvalidatedReads(against: [:]))
        #expect(!cache.observesTrackedCell(old.id))
        #expect(cache.observesTrackedCell(current.id))
        current.touch()
        #expect(cache.hasInvalidatedReads(against: [:]))
    }

    @Test(arguments: [false, true])
    func aVersionedMemoPausesDirectSignalsButKeepsNestedRegionsAndLayout(digest: Bool) throws {
        let cache = MemoCache()
        let raw = Tracked(12), nested = Tracked(30)
        let list: El<Pair> = MemoScope.enter(cache: cache, envHash: 0) {
            func build() -> El<Pair> {
                col().virtualRows(1, 20, key: { _, _ in "r" }) { s, _ in
                    _ = s.0.value
                    _ = MemoScope.readLayout("anchor")
                    return region("nested") { text("nested \(s.1.value)") }
                }
            }
            return digest ? cached((2, 3), build: build) : memo("manual", deps: 0, build: build)
        }
        try record(list, in: cache, state: (raw, nested))
        raw.touch()
        #expect(!cache.hasInvalidatedReads(against: [:]))
        #expect(!cache.observesTrackedCell(raw.id))
        let box = MotionRect.fromXYWH(0, 0, 100, 20)
        #expect(cache.hasInvalidatedReads(against: ["anchor": MemoElementGeometry(rect: box)]))
        nested.touch()
        #expect(cache.hasInvalidatedReads(against: [:]))
    }

    @Test func pruningDropsLayoutAndTrackedReadsTogether() throws {
        let cache = MemoCache()
        let list: El<Tracked<Int>> = MemoScope.enter(cache: cache, envHash: 0) {
            region("list") {
                col().virtualRows(2_000, 20, key: { _, i in "key-\(i)" }) { input, i in
                    _ = MemoScope.readLayout("key-\(i)")
                    return text("value \(input.value)")
                }
            }
        }
        let group = try #require(list.virtualRowsSource?.deferredReads)
        let cells = (0..<2_000).map(Tracked.init)
        for i in cells.indices {
            try record(list, in: cache, state: cells[i], index: i)
            group.retain { $0 >= i - 3 }
        }
        #expect(group.count == 4)
        let box = MemoElementGeometry(rect: .fromXYWH(1, 2, 3, 4))
        cells[1].touch()
        #expect(!cache.hasInvalidatedReads(against: ["key-1": box]))
        #expect(cache.hasInvalidatedReads(against: ["key-1999": box]))
        cells[1_999].touch()
        #expect(cache.hasInvalidatedReads(against: [:]))
        group.retain { _ in false }
        #expect(!cache.hasInvalidatedReads(against: [:]))
    }

    @Test func failedRowBuildRestoresRecordingAndLeavesNoEntry() {
        enum Failure: Error { case expected }
        let cache = MemoCache()
        let signal = Tracked(0)
        let (_, top) = trackedReads {
            let deferred = DeferredMemoReads()
            do {
                _ = try deferred.record { () throws -> Int in
                    _ = signal.value
                    throw Failure.expected
                }
                Issue.record("The row build should throw")
            } catch Failure.expected {
                #expect(deferred.count == 0)
            } catch { Issue.record("Unexpected error \(error)") }
        }
        #expect(top.isEmpty)
        #expect(!cache.hasInvalidatedReads(against: [:]))
    }

    @Test func selectorsWithUnchangedResultsKeepTheRegionAndDoNotRunUnderTheCacheLock() throws {
        let cache = MemoCache()
        let raw = Tracked(12)
        let selector = RuneSelector.computed {
            _ = cache.cacheCounts
            return raw.value / 10
        }
        func build() -> El<Void> {
            MemoScope.enter(cache: cache, envHash: 0) {
                region("rows") {
                    col().virtualRows(1, 20, key: { _, _ in "r" }) { _, _ in
                        text("group \(selector.read())")
                    }
                }
            }
        }
        let list = build()
        try record(list, in: cache, state: ())
        let before = cache.depPullValidations
        _ = build()
        #expect(cache.depPullValidations == before)
        raw.value = 13
        _ = build()
        #expect(cache.builds == 1)
        #expect(cache.depPullValidations > before)
        raw.value = 24
        _ = build()
        #expect(cache.builds == 2)
    }
}
