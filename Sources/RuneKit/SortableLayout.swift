#if !RuneKitCoreOnly || RuneKitSortable
import Foundation
import Rune

// Plain-data layout snapshot, mixed-height pointer hit-testing, and keyboard slot stepping for
// `SortableState` (`rune_kit::sortable::layout`, upstream 4f64f825d).

/// A keyboard reorder step direction (`rune_kit::sortable::KeyboardStep`).
public enum KeyboardStep: Sendable, Equatable, Hashable {
    /// Move one slot up (toward the start of the list, crossing into the previous group at index 0).
    case up
    /// Move one slot down (toward the end of the list, crossing into the next group past the end).
    case down
    /// Jump to the very first valid slot in the list.
    case start
    /// Jump to the very last valid slot in the list.
    case end
}

/// Measured geometry and metadata for one sortable item (`rune_kit::sortable::SortableItemLayout`).
public struct SortableItemLayout: Sendable, Equatable {
    public var id: String
    public var label: String
    /// `[x, y, w, h]` in window points, as last drawn.
    public var rect: SIMD4<Float>

    public init(id: String, label: String, rect: SIMD4<Float>) {
        self.id = id
        self.label = label
        self.rect = rect
    }
}

/// Measured geometry and items for one group (or the single ungrouped list when `id` is `nil`)
/// (`rune_kit::sortable::SortableGroupLayout`).
public struct SortableGroupLayout: Sendable, Equatable {
    public var id: String?
    public var label: String
    /// Group header rect `[x, y, w, h]` in window points, if a header is rendered.
    public var headerRect: SIMD4<Float>?
    /// Group body/items container rect `[x, y, w, h]` in window points (also covers empty drop zones).
    public var bodyRect: SIMD4<Float>?
    /// When `true`, items are hidden and dropping onto the group targets its header (appending).
    public var collapsed: Bool
    public var items: [SortableItemLayout]

    public init(
        id: String?,
        label: String,
        headerRect: SIMD4<Float>? = nil,
        bodyRect: SIMD4<Float>? = nil,
        collapsed: Bool = false,
        items: [SortableItemLayout] = []
    ) {
        self.id = id
        self.label = label
        self.headerRect = headerRect
        self.bodyRect = bodyRect
        self.collapsed = collapsed
        self.items = items
    }
}

/// Snapshot of a sortable list's groups, measured item rects, and enclosing scroll viewport
/// (`rune_kit::sortable::SortableLayout`).
public struct SortableLayout: Sendable, Equatable {
    public var groups: [SortableGroupLayout]
    /// Enclosing scroll viewport rect `[x, y, w, h]` in window points, if scrollable.
    public var viewportRect: SIMD4<Float>?
    /// Current vertical scroll offset in points.
    public var scrollOffset: Float
    /// Maximum vertical scroll offset in points.
    public var maxScroll: Float

    public init(
        groups: [SortableGroupLayout] = [],
        viewportRect: SIMD4<Float>? = nil,
        scrollOffset: Float = 0.0,
        maxScroll: Float = 0.0
    ) {
        self.groups = groups
        self.viewportRect = viewportRect
        self.scrollOffset = scrollOffset
        self.maxScroll = maxScroll
    }

    /// Finds a group by optional id.
    public func group(_ id: String?) -> SortableGroupLayout? {
        groups.first { $0.id == id }
    }

    /// Finds an item's current `(groupId, index)` by `itemId`.
    public func findItem(_ itemId: String) -> (group: String?, index: Int)? {
        for group in groups {
            if let idx = group.items.firstIndex(where: { $0.id == itemId }) {
                return (group.id, idx)
            }
        }
        return nil
    }
}

/// Converts a pre-removal visual insertion `gap` (`0...groupLen`) into the post-removal
/// destination index (`Array.remove(at: fromIndex)` followed by `Array.insert(_, at: toIndex)`).
func sortableGapToDestinationIndex(
    fromGroup: String?,
    fromIndex: Int,
    toGroup: String?,
    gap: Int,
    groupLen: Int
) -> Int {
    let clampedGap = min(gap, groupLen)
    if fromGroup == toGroup {
        if groupLen == 0 {
            return 0
        }
        if clampedGap > fromIndex {
            return min(clampedGap - 1, groupLen - 1)
        } else {
            return min(clampedGap, groupLen - 1)
        }
    } else {
        return clampedGap
    }
}

/// Converts a post-removal destination `index` into the pre-removal visual insertion `gap`
/// (`0...groupLen`) for rendering the drop indicator line.
func sortableDestinationIndexToGap(
    fromGroup: String?,
    fromIndex: Int,
    toGroup: String?,
    index: Int,
    groupLen: Int
) -> Int {
    if fromGroup == toGroup {
        if index > fromIndex {
            return min(index + 1, groupLen)
        } else {
            return min(index, groupLen)
        }
    } else {
        return min(index, groupLen)
    }
}

private func rectHasHeight(_ r: SIMD4<Float>) -> Bool {
    r[1].isFinite && r[3].isFinite && r[3] > 0.0
}

private func rectContainsY(_ r: SIMD4<Float>, _ y: Float) -> Bool {
    rectHasHeight(r) && y >= r[1] && y <= r[1] + r[3]
}

private func groupVerticalSpan(_ g: SortableGroupLayout) -> (top: Float, bottom: Float)? {
    var top = Float.infinity
    var bottom = -Float.infinity
    if let r = g.headerRect, rectHasHeight(r) {
        top = min(top, r[1])
        bottom = max(bottom, r[1] + r[3])
    }
    if let r = g.bodyRect, rectHasHeight(r) {
        top = min(top, r[1])
        bottom = max(bottom, r[1] + r[3])
    }
    if !g.collapsed {
        for it in g.items where rectHasHeight(it.rect) {
            top = min(top, it.rect[1])
            bottom = max(bottom, it.rect[1] + it.rect[3])
        }
    }
    if top.isFinite && bottom.isFinite && bottom >= top {
        return (top, bottom)
    }
    return nil
}

private func gapFromMidpoints(_ items: [SortableItemLayout], _ pointerY: Float) -> Int {
    var gap = 0
    for (idx, it) in items.enumerated() where rectHasHeight(it.rect) {
        let mid = it.rect[1] + it.rect[3] * 0.5
        if pointerY >= mid {
            gap = idx + 1
        }
    }
    return gap
}

private func targetInGroup(
    _ g: SortableGroupLayout,
    fromGroup: String?,
    fromIndex: Int,
    pointerY: Float
) -> SortableTarget {
    if g.collapsed {
        if g.id == fromGroup {
            return SortableTarget(
                group: g.id,
                index: min(fromIndex, max(g.items.count - 1, 0)),
                gap: min(fromIndex, g.items.count),
                onHeader: false
            )
        }
        return SortableTarget(group: g.id, index: g.items.count, gap: g.items.count, onHeader: true)
    }

    if g.items.isEmpty {
        return SortableTarget(group: g.id, index: 0, gap: 0, onHeader: false)
    }

    let gap = gapFromMidpoints(g.items, pointerY)
    let index = sortableGapToDestinationIndex(
        fromGroup: fromGroup, fromIndex: fromIndex, toGroup: g.id, gap: gap, groupLen: g.items.count
    )
    return SortableTarget(group: g.id, index: index, gap: gap, onHeader: false)
}

/// Resolves the active drop target from measured mixed-height item/header/body rects at `pointerY`
/// (`rune_kit::sortable::resolve_pointer_target`).
public func resolvePointerTarget(
    _ layout: SortableLayout,
    fromGroup: String?,
    fromIndex: Int,
    pointerY: Float
) -> SortableTarget? {
    if layout.groups.isEmpty || !pointerY.isFinite {
        return nil
    }

    // 1. Direct hit on a group header.
    for g in layout.groups {
        if let hr = g.headerRect, rectContainsY(hr, pointerY) {
            if g.id != fromGroup || g.collapsed {
                return SortableTarget(group: g.id, index: g.items.count, gap: g.items.count, onHeader: true)
            }
            return SortableTarget(group: g.id, index: 0, gap: 0, onHeader: false)
        }
    }

    // 2. Direct hit inside a non-collapsed group's body or item bounds.
    for g in layout.groups where !g.collapsed {
        let inBody = g.bodyRect.map { rectContainsY($0, pointerY) } ?? false
        let inItems = g.items.contains { rectContainsY($0.rect, pointerY) }
        if inBody || inItems {
            return targetInGroup(g, fromGroup: fromGroup, fromIndex: fromIndex, pointerY: pointerY)
        }
    }

    // 3. Pointer is in the margin between groups or past the top/bottom of the list: pick the
    //    nearest group by vertical distance to its span.
    var best: (dist: Float, idx: Int)?
    for (idx, g) in layout.groups.enumerated() {
        guard let span = groupVerticalSpan(g) else { continue }
        let dist: Float
        if pointerY < span.top {
            dist = span.top - pointerY
        } else if pointerY > span.bottom {
            dist = pointerY - span.bottom
        } else {
            dist = 0.0
        }
        if best.map({ dist < $0.dist }) ?? true {
            best = (dist, idx)
        }
    }

    let groupIdx = best?.idx ?? 0
    return targetInGroup(layout.groups[groupIdx], fromGroup: fromGroup, fromIndex: fromIndex, pointerY: pointerY)
}

/// Builds the ordered sequence of every valid keyboard destination slot across all groups
/// (including empty groups and collapsed group headers) for an item dragged from
/// `(fromGroup, fromIndex)`.
func sortableValidKeyboardTargets(
    _ layout: SortableLayout,
    fromGroup: String?,
    fromIndex: Int
) -> [SortableTarget] {
    var slots: [SortableTarget] = []
    for g in layout.groups {
        let isSource = g.id == fromGroup
        if g.collapsed && !isSource {
            slots.append(SortableTarget(group: g.id, index: g.items.count, gap: g.items.count, onHeader: true))
            continue
        }
        let maxIndex = isSource ? max(g.items.count - 1, 0) : g.items.count
        if isSource && g.items.isEmpty {
            continue
        }
        for index in 0...maxIndex {
            let gap = sortableDestinationIndexToGap(
                fromGroup: fromGroup, fromIndex: fromIndex, toGroup: g.id, index: index, groupLen: g.items.count
            )
            slots.append(SortableTarget(group: g.id, index: index, gap: gap, onHeader: false))
        }
    }
    return slots
}

/// Steps a keyboard target by `step` across the ordered list of valid slots (crossing group
/// boundaries, including into empty and collapsed groups) (`rune_kit::sortable::step_keyboard_target`).
public func stepKeyboardTarget(
    _ layout: SortableLayout,
    fromGroup: String?,
    fromIndex: Int,
    current: SortableTarget,
    step: KeyboardStep
) -> SortableTarget? {
    let slots = sortableValidKeyboardTargets(layout, fromGroup: fromGroup, fromIndex: fromIndex)
    if slots.isEmpty {
        return nil
    }
    let pos = slots.firstIndex { $0.group == current.group && $0.index == current.index && $0.onHeader == current.onHeader }
        ?? slots.firstIndex { $0.group == current.group && $0.index == current.index }
        ?? 0

    let next: Int
    switch step {
    case .up: next = max(pos - 1, 0)
    case .down: next = min(pos + 1, slots.count - 1)
    case .start: next = 0
    case .end: next = slots.count - 1
    }
    return slots[next]
}

/// Returns whether an item at `(fromGroup, fromIndex)` has a valid move in `step`'s direction.
func sortableCanStepFrom(
    _ layout: SortableLayout,
    fromGroup: String?,
    fromIndex: Int,
    step: KeyboardStep
) -> Bool {
    let current = SortableTarget(group: fromGroup, index: fromIndex, gap: fromIndex, onHeader: false)
    guard let next = stepKeyboardTarget(layout, fromGroup: fromGroup, fromIndex: fromIndex, current: current, step: step) else {
        return false
    }
    return next.group != fromGroup || next.index != fromIndex
}

/// The drag machine queries either an ordinary measured list or a virtual
/// window. A virtual source can resolve a move without building offscreen rows.
func sortableXBounds(_ rect: SIMD4<Float>) -> Vec2? {
    guard rect.x.isFinite, rect.z.isFinite, rect.z > 0 else { return nil }
    return Vec2(rect.x, rect.x + rect.z)
}

func sortableIntersectX(_ list: Vec2?, _ viewport: Vec2?) -> Vec2? {
    guard let list, let viewport else { return list ?? viewport }
    // Keep inverted endpoints: the intersection is empty, not unknown.
    return Vec2(max(list.x, viewport.x), min(list.y, viewport.y))
}

public extension SortableLayout {
    /// The visible horizontal interval, using mounted geometry for sparse groups.
    var horizontalBounds: Vec2? {
        var left = Float.infinity, right = -Float.infinity
        func include(_ rect: SIMD4<Float>?) {
            guard let bounds = rect.flatMap(sortableXBounds) else { return }
            left = min(left, bounds.x)
            right = max(right, bounds.y)
        }
        for group in groups {
            include(group.headerRect)
            include(group.bodyRect)
            if !group.collapsed {
                for item in group.items { include(item.rect) }
            }
        }
        let span = left.isFinite && right.isFinite && right > left ? Vec2(left, right) : nil
        return sortableIntersectX(span, viewportRect.flatMap(sortableXBounds))
    }
}

protocol SortableDragSource {
    var horizontalBounds: Vec2? { get }
    var viewportRect: SIMD4<Float>? { get }
    var scrollOffset: Float { get }
    var maxScroll: Float { get }
    func draggedRect(group: String?, index: Int, id: String) -> SIMD4<Float>?
    func resolveTarget(
        group: String?, index: Int, primary: String, ids: [String],
        pointerY: Float, allowOnto: Bool
    ) -> SortableDragTarget
    func multiDestination(_ target: SortableTarget, ids: [String]) -> (index: Int, noop: Bool)
}

enum SortableDragTarget {
    case gap(SortableTarget?, noop: Bool)
    case onto(id: String, group: String?)
}

struct SortableDragIds {
    let ids: [String]
    private let set: Set<String>?
    init(_ ids: [String]) {
        self.ids = ids
        self.set = ids.count > 16 ? Set(ids) : nil
    }

    func contains(_ id: String) -> Bool { set?.contains(id) ?? ids.contains(id) }
}

struct SortableLayoutSource: SortableDragSource {
    var layout: SortableLayout
    var dropOnto: [[Bool]] = []
    var viewportRect: SIMD4<Float>? { layout.viewportRect }
    var horizontalBounds: Vec2? { layout.horizontalBounds }
    var scrollOffset: Float { layout.scrollOffset }
    var maxScroll: Float { layout.maxScroll }

    func draggedRect(group: String?, index: Int, id: String) -> SIMD4<Float>? {
        if let row = layout.group(group), row.items.indices.contains(index),
           row.items[index].id == id, row.items[index].rect.w > 0 {
            return row.items[index].rect
        }
        for row in layout.groups {
            if let item = row.items.first(where: { $0.id == id && $0.rect.w > 0 }) {
                return item.rect
            }
        }
        return nil
    }

    func multiDestination(_ target: SortableTarget, ids: [String]) -> (index: Int, noop: Bool) {
        guard let group = layout.group(target.group) else { return (target.gap, ids.isEmpty) }
        let dragged = SortableDragIds(ids)
        let gap = min(max(target.gap, 0), group.items.count)
        let destination = group.items[..<gap].count { !dragged.contains($0.id) }
        guard !ids.isEmpty else { return (destination, true) }
        guard ids.count <= group.items.count - destination,
              zip(group.items[destination...], ids).allSatisfy({ $0.id == $1 })
        else { return (destination, false) }
        // Duplicate IDs in different groups cannot be treated as a no-op.
        let matches = layout.groups.reduce(0) { count, row in
            count + row.items.count { dragged.contains($0.id) }
        }
        return (destination, matches == ids.count)
    }

    private func dropTarget(
        _ y: Float, primary: String, ids: [String]
    ) -> SortableDragTarget? {
        guard !dropOnto.isEmpty, y.isFinite else { return nil }
        if let viewportRect, rectHasHeight(viewportRect), !rectContainsY(viewportRect, y) { return nil }
        if layout.groups.contains(where: { $0.headerRect.map { rectContainsY($0, y) } == true }) {
            return nil
        }
        for (group, flags) in zip(layout.groups, dropOnto) where !group.collapsed {
            for (item, accepts) in zip(group.items, flags) where accepts && rectHasHeight(item.rect) {
                let start = item.rect.y + item.rect.w * 0.25
                let end = item.rect.y + item.rect.w * 0.75
                if y >= start && y < end {
                    guard item.id != primary, !ids.contains(item.id) else { return nil }
                    return .onto(id: item.id, group: group.id)
                }
            }
        }
        return nil
    }

    func resolveTarget(
        group: String?, index: Int, primary: String, ids: [String],
        pointerY: Float, allowOnto: Bool
    ) -> SortableDragTarget {
        if allowOnto, let item = dropTarget(pointerY, primary: primary, ids: ids) { return item }
        guard var target = resolvePointerTarget(layout, fromGroup: group, fromIndex: index, pointerY: pointerY)
        else { return .gap(nil, noop: true) }
        if ids.count <= 1 {
            return .gap(target, noop: target.group == group && target.index == index)
        }
        let destination = multiDestination(target, ids: ids)
        target.index = destination.index
        return .gap(target, noop: destination.noop)
    }
}
#endif
