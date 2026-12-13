import Testing
@testable import RuneTaffy

@Suite("Packed retained layout storage and trimming")
struct RetainedLayoutStorageTests {
    private func query(_ width: Float) -> LayoutInput {
        var input = LayoutInput(runMode: .computeSize)
        input.knownDimensions.width = width
        return input
    }

    private func output(_ width: Float) -> LayoutOutput {
        .fromOuterSize(Size(width: width, height: width * 2))
    }

    @Test("Retained cache fits one cache line and allocates a single shared overflow entry")
    func pool() {
        #expect(MemoryLayout<RetainedCache>.stride == 64)
        #expect(MemoryLayout<BoxLayout>.stride == 32)
        let empty = LayoutStore(capacity: 0).storageStats()
        #expect(empty.totalRetainedBytes == 0)
        #expect(empty.bytesPerSlot <= 156)
        if MemoryLayout<Int>.size == 8 { #expect(empty.bytesPerSlot == 156) }
        var pool = CacheOverflowPool()
        var a = RetainedCache(), b = RetainedCache()
        var first = NO_OVERFLOW, second = NO_OVERFLOW
        a.store(query(0), output: output(0), overflow: &first, pool: &pool)
        #expect(first == NO_OVERFLOW)
        #expect(pool.liveCount == 0)
        #expect(pool.heapBytes() == 0)
        for n in 1...8 {
            let value = Float(n)
            a.store(query(value), output: output(value), overflow: &first, pool: &pool)
        }
        #expect(first != NO_OVERFLOW)
        #expect(pool.liveCount == 1)
        let capacity = pool.capacity
        for n in 0...8 {
            let value = Float(n)
            let result = a.get(query(value), overflow: first, pool: pool)
            #expect(result == output(value))
        }
        let old = first
        let cleared = a.clear(overflow: &first, pool: &pool)
        #expect(cleared == .cleared)
        #expect(first == NO_OVERFLOW)
        #expect(pool.liveCount == 0)
        b.store(query(2), output: output(2), overflow: &second, pool: &pool)
        b.store(query(3), output: output(3), overflow: &second, pool: &pool)
        #expect(second == old)
        #expect(pool.liveCount == 1)
        #expect(pool.capacity == capacity)
    }

    @Test("Compact and standalone caches agree across replacement, definiteness and mode changes")
    func replacement() {
        var pool = CacheOverflowPool()
        var handle = NO_OVERFLOW
        var cache = RetainedCache(), reference = Cache()
        for i in 0..<80 {
            var input = query(Float(i % 11))
            input.knownDimensionsAreDefinite.width = i % 3 == 0
            input.sizingMode = i < 40 ? .inherentSize : .contentSize
            let result = output(Float(i))
            reference.store(input, output: result)
            cache.store(input, output: result, overflow: &handle, pool: &pool)
            for probe in 0..<11 {
                var another = input
                another.knownDimensions.width = Float(probe)
                let expected = reference.get(another)
                let actual = cache.get(another, overflow: handle, pool: pool)
                #expect(expected == actual)
            }
        }
    }

    @Test("Rest keeps uncommon final fields and the first measure while dropping extra probes")
    func coldFinal() {
        let final = LayoutInput()
        var result = output(101)
        result.firstBaselines = Point(x: 2, y: 9)
        result.lastBaselines = Point(x: 8, y: 22)
        result.topMargin = .fromMargin(13)
        result.scrollOverflowOrigin = Point(x: -7, y: -1)
        var pool = CacheOverflowPool()
        var handle = NO_OVERFLOW
        var cache = RetainedCache()
        cache.store(final, output: result, overflow: &handle, pool: &pool)
        cache.store(query(10), output: output(10), overflow: &handle, pool: &pool)
        cache.store(query(12), output: output(12), overflow: &handle, pool: &pool)
        cache.stripOverflowMeasures(overflow: &handle, pool: &pool)
        let cold = cache.get(final, overflow: handle, pool: pool)
        let inline = cache.get(query(10), overflow: handle, pool: pool)
        let discarded = cache.get(query(12), overflow: handle, pool: pool)
        #expect(cold == result)
        #expect(inline == output(10))
        #expect(discarded == nil)
        #expect(pool.liveCount == 1)
        cache.store(final, output: output(101), overflow: &handle, pool: &pool)
        #expect(handle == NO_OVERFLOW)
        #expect(pool.liveCount == 0)
    }

    @Test func temporaryStyleDoesNotServeCachedMeasuresAndKeepsItsBaseline() {
        let final = LayoutInput()
        var result = output(101)
        result.firstBaselines = Point(x: 1, y: 12)
        result.lastBaselines = Point(x: 3, y: 19)
        var pool = CacheOverflowPool()
        var handle = NO_OVERFLOW
        var cache = RetainedCache()
        cache.store(final, output: result, overflow: &handle, pool: &pool)
        for width: Float in [10, 12, 25] {
            cache.store(query(width), output: output(width), overflow: &handle, pool: &pool)
        }
        cache.invalidateForStyleRestore(overflow: &handle, pool: &pool)
        #expect(cache.hasCachedLayout)
        #expect(cache.firstBaseline(overflow: handle, pool: pool) == 12)
        #expect(cache.get(final, overflow: handle, pool: pool) == nil)
        for width: Float in [10, 12, 25] {
            #expect(cache.get(query(width), overflow: handle, pool: pool) == nil)
        }
        #expect(cache.clear(overflow: &handle, pool: &pool) == .cleared)
        #expect(pool.liveCount == 0)
    }

    @Test func authoredStyleRestorationRetainsTheSolvedGeometry() {
        var store = LayoutStore(capacity: 8)
        let ids = mount(&store, count: 4)
        let child = ids[1]
        let authored = store.style(child)
        var pinned = authored
        pinned.setWidth(.length(80))
        pinned.setPadTop(12)
        store.setStyleAndMarkAncestors(child, style: pinned, ancestors: [ids[0]])
        store.computeSubtreeLayout(subroot: child, availableSpace: available) { _, _, _ in
            var result = LayoutOutput.fromOuterSize(Size(width: 70, height: 40))
            result.firstBaselines = Point(x: nil, y: 9)
            return result
        }
        let bounds = store.boxLayout(child)
        let previous = store.firstBaseline(child)
        store.restoreStyleAfterSubtree(child, style: authored)
        #expect(store.style(child) == authored)
        #expect(store.boxLayout(child) == bounds)
        #expect(store.firstBaseline(child) == previous)
        #expect(store.hasCachedLayout(child))
        store.computeSubtreeLayout(subroot: child, availableSpace: available) { _, _, _ in
            .fromOuterSize(Size(width: 40, height: 25))
        }
        #expect(store.lastComputedNodes > 0)
        #expect(store.boxLayout(child) != bounds)
    }

    @Test func interiorHolesAreCompactedAtTwentyFivePercentAnd256Slots() {
        func sync(_ store: inout LayoutStore, holes: Int, live: Int) -> [SlotId] {
            store.beginCommit()
            var slots = [SlotId()]
            let mark = store.beginChildren()
            let keys = Array(0..<holes) + Array(10_000..<(10_000 + live))
            for key in keys {
                var cell = TaffyStyle.runeBase()
                cell.setWidth(.length(20))
                cell.setHeight(.length(2))
                let slot = store.syncNode(key: UInt64(100 + key), nodeIndex: UInt32(slots.count), style: cell,
                                           measure: nil, forceMeasureDirty: false,
                                           childMark: store.beginChildren(), childrenDirty: false).0
                slots.append(slot)
                store.pushChild(slot)
            }
            var column = TaffyStyle.runeBase(.column)
            column.setWidth(.length(300))
            column.setHeight(.length(400))
            slots[0] = store.syncNode(key: 1, nodeIndex: 0, style: column, measure: nil,
                                      forceMeasureDirty: false, childMark: mark, childrenDirty: false).0
            store.finishFlatten()
            return slots
        }
        for (holes, live, compact) in [(255, 510, false), (256, 767, false), (256, 766, true), (450, 1100, true)] {
            var store = LayoutStore(capacity: holes + live + 1)
            _ = sync(&store, holes: holes, live: live)
            var slots = sync(&store, holes: 0, live: live)
            var root = slots[0]
            solve(&store, root: root)
            let expected = slots.map { store.boxLayout($0) }
            #expect(store.needsCompact() == compact)
            var remapped = 0
            store.trim(idleRest: false, root: &root) { index, slot in
                slots[Int(index)] = slot
                remapped += 1
            }
            #expect(remapped == (compact ? slots.count : 0))
            #expect(!store.needsCompact())
            #expect(slots[0] == root)
            #expect(slots.map { store.boxLayout($0) } == expected)
        }
    }

    private func mount(_ store: inout LayoutStore, count: Int) -> [SlotId] {
        store.beginCommit()
        var slots = [SlotId()]
        let mark = store.beginChildren()
        var child = TaffyStyle.runeBase(.row)
        child.setPaddingAll(3)
        child.setMarginLeft(4)
        for index in 1...count {
            let (slot, _) = store.syncNode(key: UInt64(index + 100), nodeIndex: UInt32(index), style: child,
                                           measure: UInt64(1000 + index), forceMeasureDirty: false,
                                           childMark: store.beginChildren(), childrenDirty: false)
            slots.append(slot)
            store.pushChild(slot)
        }
        var rootStyle = TaffyStyle.runeBase(.row)
        rootStyle.setGridColumns([(80, 0), (120, 0)])
        rootStyle.setGridRows([(40, 0), (65, 0)])
        slots[0] = store.syncNode(key: 1, nodeIndex: 0, style: rootStyle, measure: nil,
                                  forceMeasureDirty: false, childMark: mark, childrenDirty: false).0
        store.finishFlatten()
        return slots
    }

    private let available = Size<AvailableSpace>(width: .maxContent, height: .maxContent)

    private func solve(_ store: inout LayoutStore, root: SlotId) {
        store.computeLayout(root: root, availableSpace: available, rounding: true) { _, _, _ in
            var out = LayoutOutput.fromOuterSize(Size(width: 40, height: 20))
            out.firstBaselines = Point(x: 3, y: 11)
            out.lastBaselines = Point(x: 7, y: 16)
            return out
        }
    }

    @Test("Active and idle compaction repair all live edges, layout probes and style handles", arguments: [false, true])
    func compact(idle: Bool) throws {
        var store = LayoutStore(capacity: 512)
        var slots = mount(&store, count: 12)
        var root = slots[0]
        solve(&store, root: root)
        let before = store.storageStats()
        let layout = slots.map { store.layout($0) }
        let boxes = slots.map { store.boxLayout($0) }
        let tracks = try #require(store.detailedGridInfo(root))
        #expect(before.liveNodes == slots.count)
        #expect(before.coldCacheBytes > 0)
        #expect(before.coldAuxBytes >= MemoryLayout<DetailedGridInfo>.stride)
        #expect(before.inlineBufferBytes >= before.slotCapacity * 144 + before.sparseCapacity * 16)
        #expect(before.totalRetainedBytes == before.inlineBufferBytes + before.coldCacheBytes + before.coldStyleBytes + before.coldAuxBytes)
        var remapped = 0
        store.trim(idleRest: idle, root: &root) { index, slot in
            slots[Int(index)] = slot
            remapped += 1
        }
        #expect(remapped == slots.count)
        #expect(slots[0] == root)
        #expect(store.storageStats().totalRetainedBytes < before.totalRetainedBytes)
        #expect(slots.map { store.layout($0) } == layout)
        #expect(slots.map { store.boxLayout($0) } == boxes)
        #expect(store.detailedGridInfo(root) == tracks)
        #expect(store.measureHash(key: 105) == .some(.some(1005)))
        #expect(store.mountedStyle(key: 1, slot: root) != nil)
        #expect(store.mountedStyle(key: 105, slot: slots[5]) != nil)
        #expect(store.mountedStyle(key: 105, slot: slots[4]) == nil)
        #expect(store.hasCachedLayout(root))
        #expect(store.hasCachedLayout(slots[5]))
        #expect(store.firstBaseline(slots[5]) == 11)
        solve(&store, root: root)
        #expect(store.lastComputedNodes == 0)
        store.markDirtyAndAncestors(slots[5], ancestors: [root])
        #expect(!store.hasCachedLayout(root))
        #expect(!store.hasCachedLayout(slots[5]))
        solve(&store, root: root)
        #expect(store.lastComputedNodes > 0)
        #expect(store.totalComputedNodes > store.lastComputedNodes)
        store.resetComputedNodes()
        #expect(store.totalComputedNodes == 0)
    }

    @Test("In-place trim preserves slot identity and mutation guards")
    func trimInPlace() {
        var store = LayoutStore(capacity: 512)
        let slots = mount(&store, count: 8)
        store.compactIfSparse { _, _ in }
        // Remount after automatic quarter-full compaction, establishing clean slots.
        let stable = mount(&store, count: 8)
        solve(&store, root: stable[0])
        var changed = store.style(stable[4])
        changed.setPaddingAll(8)
        let original = store.boxLayout(stable[4])
        store.setStyleAndMarkAncestors(stable[4], style: changed, ancestors: [stable[0]])
        store.trimInPlace(idleRest: false)
        store.trimInPlace(idleRest: true)
        #expect(store.mountedStyle(key: 104, slot: stable[4]) == changed)
        #expect(store.boxLayout(stable[4]) == original)
        #expect(store.measureHash(key: 104) == .some(.some(1004)))
        store.beginCommit()
        #expect(!store.canReuse(key: 104, slot: stable[4]))
        #expect(store.canReuse(key: 105, slot: stable[5]))
        store.finishFlatten()
        store.trimInPlace(idleRest: true)
        #expect(store.storageStats().totalRetainedBytes == 0)
        let after = mount(&store, count: 8)
        #expect(slots.count == after.count)
        #expect(store.mountedStyle(key: 104, slot: after[4]) != nil)
    }

    @Test("A subtree solve leaves the parent-relative origin intact")
    func subtree() {
        var store = LayoutStore()
        let slots = mount(&store, count: 6)
        solve(&store, root: slots[0])
        let old = store.layout(slots[2]).location
        #expect(old.x > 0)
        #expect(store.supportsSubtreeLayout)
        store.computeSubtreeLayout(subroot: slots[2], availableSpace: available, rounding: true) { _, _, _ in
            .fromOuterSize(Size(width: 30, height: 14))
        }
        #expect(store.layout(slots[2]).location == old)
        #expect(store.lastComputedNodes > 0)
    }

    @Test func denseOwnersDistinguishZeroRecyclingRekeyAndIdleClear() {
        var store = LayoutStore(capacity: 0)
        func mountCell(_ key: UInt64, index: UInt32) -> SlotId {
            let mark = store.beginChildren()
            return store.syncNode(key: key, nodeIndex: index, style: .default, measure: nil,
                                  forceMeasureDirty: false, childMark: mark, childrenDirty: false).0
        }
        store.beginCommit()
        let zero = mountCell(0, index: 0)
        let one = mountCell(1, index: 1)
        let two = mountCell(2, index: 2)
        let last = mountCell(.max, index: 3)
        store.finishFlatten()
        store.compactIfSparse { _, _ in }
        #expect(store.mountedStyle(key: 0, slot: zero) != nil)
        #expect(store.mountedStyle(key: .max, slot: last) != nil)
        store.beginCommit()
        #expect(store.canReuse(key: 0, slot: zero))
        #expect(!store.canReuse(key: 0, slot: one))
        for (i, slot) in [one, two, last].enumerated() { store.reuseSlot(slot, nodeIndex: UInt32(i)) }
        store.finishFlatten()
        #expect(!store.slotOwnsKey(0, zero))
        #expect(store.mountedStyle(key: 0, slot: zero) == nil)
        store.beginCommit()
        let recycled = mountCell(3, index: 0)
        #expect(recycled == zero)
        #expect(!store.slotOwnsKey(0, recycled))
        store.rekeyAndReuseBatch([(1, 0, one, 1), (2, UInt64.max, two, 2)])
        store.finishFlatten()
        #expect(store.mountedStyle(key: 0, slot: one) != nil)
        #expect(store.slotOwnsKey(.max, two))
        #expect(!store.slotOwnsKey(.max, last))
        #expect(!store.slotOwnsKey(0, last))
        store.beginCommit()
        store.rekeyAndReuseBatch([(0, 3, one, 1), (3, 0, recycled, 0)])
        store.finishFlatten()
        #expect(store.slotOwnsKey(0, recycled))
        #expect(store.slotOwnsKey(3, one))
        store.beginCommit()
        store.finishFlatten()
        store.trimInPlace(idleRest: true)
        #expect(!store.slotOwnsKey(0, recycled))
        #expect(store.storageStats().totalRetainedBytes == 0)
    }

    @Test func discardedPassesCannotEraseEarlierBoxWrites() {
        var store = LayoutStore()
        let slots = mount(&store, count: 96)
        #expect(!store.boxesCleanSinceApply)
        #expect(store.isBoxWritten(slots[67]))
        solve(&store, root: slots[0])
        store.clearBoxWritten()
        #expect(store.boxesCleanSinceApply)
        #expect(!store.isBoxWritten(slots[0]))
        var changed = store.style(slots[67])
        changed.setPaddingAll(8)
        store.setStyleAndMarkAncestors(slots[67], style: changed, ancestors: [slots[0]])
        #expect(store.isBoxWritten(slots[67]))
        #expect(!store.isBoxWritten(slots[3]))
        // Commit to the same slots twice without publishing either result.
        _ = mount(&store, count: 96)
        _ = mount(&store, count: 96)
        #expect(store.isBoxWritten(slots[67]))
        #expect(!store.isBoxWritten(slots[3]))
        solve(&store, root: slots[0])
        #expect(store.isBoxWritten(slots[0]))
        store.clearBoxWritten()
        #expect(!store.isBoxWritten(slots[67]))
        store.restoreStyleAfterSubtree(slots[3], style: changed)
        #expect(store.isBoxWritten(slots[3]))
        store.trimInPlace(idleRest: true)
        #expect(!store.boxesCleanSinceApply)
        #expect(store.isBoxWritten(slots[0]))
    }
}
