import Rune

/// Shared tab list semantics and index arithmetic for styled and unstyled strips.
public func tabsBuilder<State>(_ key: String, orientation: Orientation) -> Headless.Tabs<State> {
    Headless.Tabs<State>(key).orientation(orientation)
}

public func selectTabIndex(count: Int, requested: Int?, isDisabled: (Int) -> Bool) -> Int? {
    if let requested, requested >= 0, requested < count, !isDisabled(requested) { return requested }
    return (0..<max(0, count)).first { !isDisabled($0) }
}

/// Choose the immediate neighbor to the right, then the left, if the active tab closes.
public func nextActiveAfterClose(count: Int, closed: Int, active: Int?) -> Int? {
    guard let active, active >= 0, active < count else { return nil }
    guard closed >= 0, closed < count else { return active }
    guard count > 1 else { return nil }
    if active < closed { return active }
    if active > closed { return active - 1 }
    return min(closed, count - 2)
}

public func nextEnabledAfterClose(
    count: Int, closed: Int, active: Int?, isDisabled: (Int) -> Bool
) -> Int? {
    guard let active, active >= 0, active < count else { return nil }
    guard closed >= 0 && closed < count else { return isDisabled(active) ? nil : active }
    guard count > 1 else { return nil }
    if active != closed { return active > closed ? active - 1 : active }
    if let right = ((closed + 1)..<count).first(where: { !isDisabled($0) }) { return right - 1 }
    return (0..<closed).last { !isDisabled($0) }
}

public func nextActiveAfterCloseID(_ ids: [String], closedID: String, activeID: String?) -> String? {
    guard let closed = ids.firstIndex(of: closedID),
          let active = activeID.flatMap({ ids.firstIndex(of: $0) }),
          let next = nextActiveAfterClose(count: ids.count, closed: closed, active: active) else { return nil }
    return ids[next < closed ? next : next + 1]
}

public func partitionBounds(
    index: Int, count: Int, pinned: Int, isPinned: Bool, barriers: [Bool]
) -> Range<Int> {
    let total = max(0, count)
    let pinned = min(total, max(0, pinned))
    let start = isPinned ? 0 : pinned
    let end = isPinned ? pinned : total
    guard end > start else { return start..<start }
    let i = max(start, min(end - 1, index))
    let low = (start...i).last { $0 < barriers.count && barriers[$0] } ?? start
    let high = ((i + 1)..<end).first { $0 < barriers.count && barriers[$0] } ?? end
    return low..<high
}

/// Normalize arbitrary tab groups into sorted, non-overlapping unpinned intervals.
public func normalizeGroupRanges(_ ranges: inout [Range<Int>], pinned: Int, count: Int) {
    let total = max(count, 0)
    var cursor = min(total, max(pinned, 0))
    for i in ranges.indices {
        let range = ranges[i]
        let start = min(total, max(range.lowerBound, cursor))
        ranges[i] = start..<min(total, max(start, range.upperBound))
    }
    ranges.sort { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
    for i in ranges.indices {
        let start = max(cursor, ranges[i].lowerBound)
        cursor = max(start, ranges[i].upperBound)
        ranges[i] = start..<cursor
    }
}

public func laneDeltaBounds(
    _ pitches: [Float], index: Int, lo: Int, hi: Int
) -> (min: Float, max: Float) {
    let left = min(max(index, 0), pitches.count)
    let right = min(max(hi, 0), pitches.count)
    let start = min(max(lo, 0), left)
    let next = min(left + 1, right)
    return (-pitches[start..<left].reduce(0, +), pitches[next..<right].reduce(0, +))
}

public func isOverLane(along: Float, minDelta: Float, maxDelta: Float, margin: Float) -> Bool {
    let padding = max(1, margin)
    return along >= minDelta - padding && along <= maxDelta + padding
}

/// Compare each nonempty neighbor's midpoint to the clamped pointer displacement.
public func resolveReorderSlot(
    _ pitches: [Float], index: Int, lo: Int, hi: Int, along: Float
) -> (to: Int, delta: Float) {
    guard pitches.indices.contains(index) else { return (index, 0) }
    let bounds = laneDeltaBounds(pitches, index: index, lo: lo, hi: hi)
    let delta = min(max(0, bounds.max), max(min(0, bounds.min), along))
    var to = index
    var passed: Float = 0
    if delta > 0 {
        let end = max(index + 1, min(pitches.count, hi))
        for j in (index + 1)..<end where pitches[j] != 0 {
            guard delta >= passed + pitches[j] * 0.5 else { break }
            passed += pitches[j]
            to = j
        }
    } else if delta < 0 {
        let start = min(index, max(0, lo))
        for j in (start..<index).reversed() where pitches[j] != 0 {
            guard -delta >= passed + pitches[j] * 0.5 else { break }
            passed += pitches[j]
            to = j
        }
    }
    return (to, delta)
}

public func groupReorderDestination(
    unitIndex: Int, toUnit: Int, groupIndex: Int, range: Range<Int>,
    unitRanges: [Range<Int>], unitIsGroup: [Bool]
) -> (tab: Int, group: Int) {
    guard unitIndex != toUnit, unitRanges.indices.contains(unitIndex),
          unitRanges.indices.contains(toUnit), unitIsGroup.indices.contains(max(unitIndex, toUnit))
    else { return (range.lowerBound, groupIndex) }
    if toUnit > unitIndex {
        let crossed = unitIsGroup[(unitIndex + 1)...toUnit].count(where: { $0 })
        return (max(0, unitRanges[toUnit].upperBound - range.count), groupIndex + crossed)
    }
    let crossed = unitIsGroup[toUnit..<unitIndex].count(where: { $0 })
    return (unitRanges[toUnit].lowerBound, max(0, groupIndex - crossed))
}

@discardableResult
public func applyTabReorder<T>(_ items: inout [T], from: Int, to: Int) -> Bool {
    guard items.indices.contains(from), items.indices.contains(to), from != to else { return false }
    let item = items.remove(at: from)
    items.insert(item, at: to)
    return true
}

@discardableResult
public func applyGroupReorder<T>(_ items: inout [T], from: Range<Int>, to: Int) -> Bool {
    guard !from.isEmpty && from.lowerBound >= 0 && from.upperBound <= items.count else { return false }
    let dest = min(max(0, to), items.count - from.count)
    guard dest != from.lowerBound else { return false }
    let moved = Array(items[from])
    items.removeSubrange(from)
    items.insert(contentsOf: moved, at: dest)
    return true
}

public func landingSlotAlong(
    _ pitches: [Float], roomBefore: [Float], pinned: Int, along: Float
) -> Int {
    var start: Float = 0
    for (index, pitch) in pitches.enumerated() {
        if roomBefore.indices.contains(index) { start += roomBefore[index] }
        if pitch == 0 { continue }
        if index >= pinned && along < start + pitch * 0.5 { return index }
        start += pitch
    }
    return pitches.count
}

public func shrinkTabWidth(
    available: Float, unpinned: Int, pinned: Int, pinnedWidth: Float,
    minWidth: Float, maxWidth: Float, gap: Float
) -> Float {
    let upper = Float.maximum(minWidth, maxWidth)
    guard unpinned > 0 else { return upper }
    let gaps = max(0, Float(unpinned) + Float(pinned) - 1) * gap
    return Float.minimum(upper, Float.maximum(minWidth, (available - Float(pinned) * pinnedWidth - gaps) / Float(unpinned)))
}

public func clampTabWidth(_ raw: Float, minWidth: Float, maxWidth: Float) -> Float {
    Float.minimum(Float.maximum(minWidth, maxWidth), Float.maximum(minWidth, raw.isFinite ? max(raw, 0) : 0))
}

public func ariaTabList<State>(_ element: El<State>, label: String, orientation: Orientation? = nil) -> El<State> {
    var list = element.role(.tabList).label(label).focusGroup()
    if let orientation { list = list.orientation(orientation) }
    return list
}

public func ariaTab<State>(
    _ element: El<State>, index: Int, count: Int, selected: Bool, focusable: Bool
) -> El<State> {
    element.positionInSet(index + 1, size: count).focusable(focusable).focusSelected(selected).role(.tab)
}

public func ariaTabClose<State>(_ button: El<State>, tabLabel: String, tabStop: Bool) -> El<State> {
    button.role(.button).label("Close \(tabLabel)").focusable(tabStop)
}
