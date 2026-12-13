#if !RuneKitCoreOnly || RuneKitSortable
import Rune

private func usableSortableRect(_ rect: SIMD4<Float>) -> Bool {
    rect.y.isFinite && rect.w.isFinite && rect.w > 0
}

/// Runtime-local measurements for a sparse moving window. Retain the previous
/// window until its first replacement row arrives, including during a retained
/// scroll that never asks for another view build.
final class SortableVirtualMeasure<State>: KitGestureSlot {
    struct Row {
        let id: String
        let rect: Live<SIMD4<Float>>
        let allowDropOnto: Bool
        let selected: Bool
        let draggable: Bool
    }

    private(set) var count = 0
    private var estimate: Float = 32
    private var gap: Float = 4
    private var generation: UInt64 = 0
    private var needsSeed = false
    private var visible: Range<Int>?
    private var rows: [Int: Row] = [:]
    private var seeds: [String: SIMD4<Float>] = [:]
    private var orderedIndices: [Int]?
    let bodyRect = Live<SIMD4<Float>>(.zero)
    var dragIndices: [Int] = []
    var preview: (id: String, payload: SortableGhostPayload<State>)?
    private var liftedFocus: (id: String, key: String)?

    func setLiftedFocusKey(_ id: String, key: String?) {
        liftedFocus = key.map { (id, $0) }
    }

    func takeLiftedFocusKey(_ id: String) -> String? {
        defer { liftedFocus = nil }
        return liftedFocus?.id == id ? liftedFocus?.key : nil
    }

    func clearLiftedFocusKey() { liftedFocus = nil }
    private(set) var dragging = false

    func begin(count: Int, estimate: Float, gap: Float, held: Bool) -> UInt64 {
        self.count = count
        self.estimate = estimate.isFinite ? max(1, estimate) : 32
        self.gap = gap.isFinite ? max(0, gap) : 0
        generation &+= 1
        needsSeed = true
        rows = rows.filter { $0.key < count }
        orderedIndices = nil
        if let visible { self.visible = visible.clamped(to: 0..<count) }
        dragging = held
        if !held { clearDrag() }
        return generation
    }

    func register(
        _ generation: UInt64, index: Int, id: String, allowDropOnto: Bool,
        selected: Bool, draggable: Bool, resync: SortableMeasure? = nil
    ) -> Live<SIMD4<Float>> {
        if self.generation == generation && needsSeed {
            seeds.removeAll(keepingCapacity: true)
            for row in rows.values {
                let rect = row.rect.get()
                if usableSortableRect(rect) { seeds[row.id] = rect }
            }
            rows.removeAll(keepingCapacity: true)
            orderedIndices = nil
            needsSeed = false
        }
        var seed = seeds[id] ?? .zero
        if let previous = rows[index], previous.id == id {
            let rect = previous.rect.get()
            if usableSortableRect(rect) { seed = rect }
        } else if seeds[id] == nil {
            resync?.markScrollResync()
        }
        let handle = Live<SIMD4<Float>>(seed)
        if rows[index] == nil { orderedIndices = nil }
        rows[index] = Row(id: id, rect: handle, allowDropOnto: allowDropOnto,
                          selected: selected, draggable: draggable)
        return handle
    }

    func setVisible(_ range: Range<Int>) {
        visible = range
        guard rows.count > 256, range.count < (rows.count + 9) / 10 else { return }
        let low = max(range.lowerBound - 128, 0)
        let high = min(range.upperBound, Int.max - 128) + 128
        rows = rows.filter { low <= $0.key && $0.key < high }
        orderedIndices = nil
    }

    private var indices: [Int] {
        if let orderedIndices { return orderedIndices }
        let sorted = rows.keys.sorted()
        orderedIndices = sorted
        return sorted
    }

    func visibleRow(_ index: Int) -> Bool {
        if let visible, !visible.isEmpty { return visible.contains(index) }
        return rows[index] != nil
    }

    func pageStep(_ height: Float?) -> Int {
        if let visible, !visible.isEmpty { return visible.count }
        guard let height, height.isFinite && height > 0 else { return 10 }
        let rows = height / max(1, estimate + gap)
        return max(1, Int(min(rows, Float(Int.max).nextDown)))
    }

    func rect(index: Int, id: String) -> SIMD4<Float>? {
        if let row = rows[index], row.id == id, usableSortableRect(row.rect.get()) {
            return row.rect.get()
        }
        return rows.values.first { $0.id == id && usableSortableRect($0.rect.get()) }?.rect.get()
    }

    func draggable(_ index: Int, id: String) -> Bool {
        guard let row = rows[index], row.id == id else { return true }
        return row.draggable
    }

    func mountedSelection(allow: (Int) -> Bool) -> ([Int], [String]) {
        var selected: [Int] = []
        var ids: [String] = []
        var seen: Set<String> = []
        for index in indices {
            guard let row = rows[index], row.selected, row.draggable, allow(index),
                  seen.insert(row.id).inserted else { continue }
            selected.append(index)
            ids.append(row.id)
        }
        return (selected, ids)
    }

    func clearDrag() {
        dragIndices.removeAll(keepingCapacity: true)
        preview = nil
        dragging = false
    }

    func target(
        from: Int, primary: String, ids: [String], viewport: SIMD4<Float>?,
        y: Float, allowOnto: Bool
    ) -> SortableDragTarget {
        guard count > 0, y.isFinite else { return .gap(nil, noop: true) }
        let reported = visible?.clamped(to: 0..<count) ?? 0..<0
        let restrictToVisible = !reported.isEmpty && indices.contains { index in
            guard reported.contains(index), let row = rows[index] else { return false }
            return usableSortableRect(row.rect.get())
        }
        let visibleY = viewport.map { !usableSortableRect($0) || y >= $0.y && y <= $0.y + $0.w } ?? true
        var canNest = allowOnto && visibleY
        var gap: Int?
        for index in indices where !restrictToVisible || reported.contains(index) {
            guard index < count, let row = rows[index] else { continue }
            let rect = row.rect.get()
            guard usableSortableRect(rect) else { continue }
            if canNest, row.allowDropOnto, y >= rect.y + rect.w * 0.25, y < rect.y + rect.w * 0.75 {
                if primary != row.id, !ids.contains(row.id) { return .onto(id: row.id, group: nil) }
                canNest = false
            }
            if gap == nil { gap = index }
            if y >= rect.y + rect.w * 0.5 { gap = index + 1 }
        }
        let insertion = min(count, gap ?? 0)
        let destination: Int
        let noop: Bool
        if ids.count <= 1 {
            destination = sortableGapToDestinationIndex(fromGroup: nil, fromIndex: from, toGroup: nil,
                                                         gap: insertion, groupLen: count)
            noop = destination == from
        } else {
            (destination, noop) = multiMoveFromIndices(dragIndices, gap: insertion, count: count)
        }
        return .gap(.init(group: nil, index: destination, gap: insertion, onHeader: false), noop: noop)
    }
}

/// Indexes stay sorted through the drag. Previewing a multi-row move never
/// enumerates the entire data source on an edge-scroll tick.
func multiMoveFromIndices(_ indices: [Int], gap: Int, count: Int) -> (Int, Bool) {
    let insertion = min(max(gap, 0), count)
    var lo = 0
    var hi = indices.count
    while lo < hi {
        let mid = lo + (hi - lo) / 2
        if indices[mid] < insertion { lo = mid + 1 } else { hi = mid }
    }
    let destination = max(0, insertion - lo)
    guard let first = indices.first, let last = indices.last else { return (destination, true) }
    return (destination, first == destination && last - first == indices.count - 1)
}

/// On release, resolve IDs once against the current order. Models may change
/// while a drag is held, independently of the visible window.
func multiMoveFromIds(
    count: Int, gap: Int, ids: [String], id: (Int) -> String
) -> (Int, Bool) {
    let insertion = min(max(gap, 0), count)
    guard !ids.isEmpty else { return (insertion, true) }
    let set = SortableDragIds(ids)
    var removed = 0
    var matches = 0
    for index in 0..<count where set.contains(id(index)) {
        if index < insertion { removed += 1 }
        matches += 1
    }
    let destination = insertion - removed
    let noop = matches == ids.count && ids.count <= count - destination &&
        ids.enumerated().allSatisfy { id(destination + $0.offset) == $0.element }
    return (destination, noop)
}

struct SortableVirtualSource<State>: SortableDragSource {
    let vm: SortableVirtualMeasure<State>
    let viewportRect: SIMD4<Float>?
    let horizontalBounds: Vec2?
    let scrollOffset: Float
    let maxScroll: Float
    var resolvedMove: (Int, Bool)?

    init(_ vm: SortableVirtualMeasure<State>, _ measure: SortableMeasure) {
        self.vm = vm
        (viewportRect, scrollOffset, maxScroll) = measure.viewportSnapshot()
        let list = sortableXBounds(measure.listRect.get()) ?? sortableXBounds(vm.bodyRect.get())
        horizontalBounds = sortableIntersectX(list, viewportRect.flatMap(sortableXBounds))
    }

    func draggedRect(group: String?, index: Int, id: String) -> SIMD4<Float>? {
        vm.rect(index: index, id: id)
    }

    func resolveTarget(
        group: String?, index: Int, primary: String, ids: [String],
        pointerY: Float, allowOnto: Bool
    ) -> SortableDragTarget {
        vm.target(from: index, primary: primary, ids: ids, viewport: viewportRect,
                  y: pointerY, allowOnto: allowOnto)
    }

    func multiDestination(_ target: SortableTarget, ids: [String]) -> (index: Int, noop: Bool) {
        resolvedMove ?? (target.index, true)
    }
}
#endif
