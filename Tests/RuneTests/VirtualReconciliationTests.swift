import Testing
@testable import Rune

@Suite("Viewport-first virtual height reconciliation")
struct VirtualReconciliationTests {
    private func makeList(_ count: Int, viewport: Float = 180) -> RuntimeVirtualListState {
        var result = RuntimeVirtualListState()
        result.lastKeys = (0..<count).map(String.init)
        result.overscanOverride = (0.25, 0)
        result.viewport = viewport
        result.scrollPath = "/@view"
        return result
    }

    private func makeRuntime() -> Runtime<Int> {
        Runtime<Int>(state: 0, viewport: Vec2(400, 180)) { _, _ in el() }
    }

    private func sync(
        _ runtime: Runtime<Int>, _ rows: El<Int>, _ list: inout RuntimeVirtualListState,
        cross: Float = 400, exact: VirtualExactNeed = .none, allowOffscreen: Bool = true,
        previousKeys: [String]? = nil, forceAll: Bool = false
    ) {
        let keys = previousKeys ?? list.lastKeys
        runtime.readVirtualHeightSources(
            rows, list: &list, previousKeys: keys, remount: false, envHash: 0,
            cross: cross, pass: 0, path: "/@view/@rows", estimated: 20,
            forceAll: forceAll, allowOffscreen: allowOffscreen, exact: exact
        )
    }

    @Test func repeatedWidthChangesPrioritizeMountedRowsAndKeepTheOldPrefixContinuous() {
        let runtime = makeRuntime()
        var list = makeList(50_000)
        let key = 24_000
        var visits = 0
        var width: Int = 400
        func height(_ row: Int) -> Float { Float(20 + (row + width) % 9) }
        let rows: El<Int> = col().virtualRowHeights { _, row in
            visits += 1
            return height(row)
        }.virtualRowHeightsVersion(1)
        sync(runtime, rows, &list)
        #expect(visits == 50_000)
        let originalPrefix = list.computeOffsets(estimated: 20).prefix
        list.lastMountedRange = (key - 2)..<(key + 12)
        list.lastAnchorKey = String(key)
        list.camera = originalPrefix.wide(key) + 0.75
        for iteration in 1...20 {
            width = 400 + iteration
            visits = 0
            sync(runtime, rows, &list, cross: Float(width), allowOffscreen: false)
            let offsets = list.computeOffsets(estimated: 20).prefix
            let camera = offsets.wide(key) + 0.75
            #expect(visits <= 25)
            #expect(visits >= 14)
            #expect(list.reconciliation.offscreenVisited == 0)
            #expect(list.measuredByKey.hasStaleExtents)
            #expect(offsets.wide(1_000) == originalPrefix.wide(1_000))
            #expect(offsets.extents.extent(of: key) == Double(height(key)))
            #expect(camera - offsets.wide(key) == 0.75)
            list.camera = camera
        }
        visits = 0
        sync(runtime, rows, &list, cross: Float(width))
        #expect(list.reconciliation.offscreenVisited == 64)
        #expect(visits == 64)
        visits = 0
        sync(runtime, rows, &list, cross: Float(width))
        #expect(list.reconciliation.offscreenVisited == 64)
        #expect(visits == 64)
    }

    @Test func exactPrefixAndAbsoluteRequestsUseCurrentGenerationsAndRetainMeasuredOverrides() {
        let runtime = makeRuntime()
        var list = makeList(1_024)
        var version = 0
        var visits = 0
        func build() -> El<Int> {
            col().virtualRowEstimates { _, row in
                visits += 1
                return Float(10 + version + row % 4)
            }.virtualRowEstimatesVersion(version)
        }
        sync(runtime, build(), &list)
        list.measuredByKey.setHeight(70, at: 80)
        version = 1
        visits = 0
        sync(runtime, build(), &list, exact: .through(340))
        let prefix = list.computeOffsets(estimated: 20).prefix
        #expect(prefix.extents.firstStale(in: 0..<341) == nil)
        #expect(prefix.extents.isStale(341))
        #expect(prefix.extents.extent(of: 80) == 70)
        #expect(list.reconciliation.priorityVisited + list.reconciliation.exactVisited == 341)
        #expect(visits == 340)
        let oracle = (0...340).reduce(0) { $0 + ($1 == 80 ? 70 : 11 + $1 % 4) }
        #expect(prefix.wide(341) == Double(oracle))
        sync(runtime, build(), &list, exact: .all)
        #expect(!list.measuredByKey.hasStaleExtents)
        #expect(list.reconciliation.exactVisited == 683)
        visits = 0
        sync(runtime, build(), &list)
        #expect(visits == 0)
    }

    @Test func foregroundRemeasurementSurvivesSecondInvalidationAndAnEagerFallback() {
        let runtime = makeRuntime()
        var list = makeList(600)
        let initial: El<Int> = col().virtualRowEstimates { _, _ in 25 }.virtualRowEstimatesVersion(1)
        sync(runtime, initial, &list)
        list.measuredByKey.setHeight(45, at: 1)
        list.measuredByKey.setHeight(65, at: 500)
        runtime.pixelScale = 1
        sync(runtime, initial, &list)
        #expect(list.measuredByKey.hasStaleExtents)
        #expect(list.measuredByKey.heights[1] == nil)
        #expect(list.measuredByKey.heights[500] == 65)
        list.measuredByKey.setHeight(55, at: 1)
        let newer: El<Int> = col().virtualRowEstimates { _, _ in 32 }.virtualRowEstimatesVersion(2)
        sync(runtime, newer, &list)
        #expect(list.measuredByKey.heights[1] == 55)
        sync(runtime, newer, &list, forceAll: true)
        #expect(!list.measuredByKey.hasStaleExtents)
        #expect(list.measuredByKey.heights[1] == 55)
        #expect(list.measuredByKey.heights[500] == nil)
        #expect(list.measuredByKey.resolved(at: 500) == 32)
    }

    @Test func sourceRemovalAndRekeyDiscardStaleSlotsWhileKeepingKeyedMeasurements() {
        let runtime = makeRuntime()
        var list = makeList(600)
        let first: El<Int> = col().virtualRowHeights { _, _ in 33 }.virtualRowHeightsVersion(1)
        let next: El<Int> = col().virtualRowHeights { _, row in row == 20 ? 33 : 17 }.virtualRowHeightsVersion(2)
        sync(runtime, first, &list)
        list.measuredByKey.setHeight(45, at: 20)
        sync(runtime, next, &list)
        #expect(list.measuredByKey.hasStaleExtents)
        let oldKeys = list.lastKeys
        list.lastKeys.insert("prepended", at: 0)
        sync(runtime, first, &list, previousKeys: oldKeys)
        #expect(!list.measuredByKey.hasStaleExtents)
        #expect(list.measuredByKey.heights[21] == 45)
        sync(runtime, next, &list)
        sync(runtime, col(), &list)
        #expect(!list.measuredByKey.hasStaleExtents)
        #expect(list.measuredByKey.resolved(at: 425) == nil)
        #expect(list.measuredByKey.heights[21] == 45)
    }

    @Test func priorAndCurrentRequestsResolveTheFurthestVisibleAncestorKey() {
        let runtime = makeRuntime()
        let list = makeList(1_000)
        let path = "/@view/@rows"
        runtime.pendingScrollOffsets = [.init(key: "400", y: 10, anchor: true)]
        runtime.pendingScrollReveals = [.intoView(scope: "rows", key: "750/inside")]
        #expect(runtime.exactVirtualNeed(list, path: path) == .through(750))
        runtime.pendingScrollReveals.append(.intoView(scope: "other", key: "950"))
        runtime.pendingScrollPages = [("other", 1)]
        #expect(runtime.exactVirtualNeed(list, path: path) == .through(750))
        var nested = list
        nested.scrollPath = "/@outer/@view"
        runtime.pendingScrollPages = [("outer", 1)]
        #expect(runtime.exactVirtualNeed(nested, path: "/@outer/@view/@rows") == .through(750))
        runtime.pendingScrollPages = [("view", 1)]
        #expect(runtime.exactVirtualNeed(list, path: path) == .all)
    }
}
