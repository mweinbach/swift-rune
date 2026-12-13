import Rune

/// Stable IDs in their source order, with a destination measured after removal.
public struct SortableMultiMove: Sendable, Hashable, Codable {
    public var itemIds: [String]
    public var toGroup: String?
    public var toIndex: Int

    public init(itemIds: [String], toGroup: String? = nil, toIndex: Int) {
        self.itemIds = itemIds
        self.toGroup = toGroup
        self.toIndex = toIndex
    }
}

/// Dropping on a row itself lets an application nest or combine the items.
public struct SortableDropOnto: Sendable, Hashable, Codable {
    public var itemIds: [String]
    public var targetId: String
    public var targetGroup: String?

    public init(itemIds: [String], targetId: String, targetGroup: String? = nil) {
        self.itemIds = itemIds
        self.targetId = targetId
        self.targetGroup = targetGroup
    }
}

public enum SortableAxis: Sendable, Hashable, Codable {
    case vertical
    case horizontal

    public static let `default` = Self.vertical

    func along(_ point: Vec2) -> Float { self == .vertical ? point.y : point.x }
    func cross(_ point: Vec2) -> Float { self == .vertical ? point.x : point.y }
    func start(_ rect: SIMD4<Float>) -> Float { self == .vertical ? rect.y : rect.x }
    func extent(_ rect: SIMD4<Float>) -> Float { max(0, self == .vertical ? rect.w : rect.z) }
    var perpendicular: Self { self == .vertical ? .horizontal : .vertical }
}

public struct SortableItemBounds: Sendable, Equatable {
    public var id: String
    public var group: String?
    public var index: Int
    public var rect: SIMD4<Float>
    public var acceptsDropOnto: Bool

    public init(
        _ id: String, index: Int, rect: SIMD4<Float>,
        group: String? = nil, acceptsDropOnto: Bool = false
    ) {
        self.id = id
        self.index = index
        self.rect = rect
        self.group = group
        self.acceptsDropOnto = acceptsDropOnto
    }

    public func group(_ group: String) -> Self {
        var copy = self
        copy.group = group
        return copy
    }

    public func acceptsDropOnto(_ allow: Bool = true) -> Self {
        var copy = self
        copy.acceptsDropOnto = allow
        return copy
    }
}

public extension Headless {
    typealias SortableKeyboardMode = RuneKit.SortableKeyboardMode
    typealias SortableMove = RuneKit.SortableMove
    typealias SortableMultiMove = RuneKit.SortableMultiMove
    typealias SortableDropOnto = RuneKit.SortableDropOnto
    typealias SortableAxis = RuneKit.SortableAxis
    typealias SortableItemBounds = RuneKit.SortableItemBounds
    typealias AutoScrollConfig = RuneKit.AutoScrollConfig
    typealias AutoScrollStep = RuneKit.AutoScrollStep

    struct SortableTarget: Sendable, Hashable, Codable {
        public var group: String?
        public var index: Int
        public var dropOnto: String?

        public init(group: String? = nil, index: Int, dropOnto: String? = nil) {
            self.group = group
            self.index = index
            self.dropOnto = dropOnto
        }
    }
}

func sortableDropFraction(_ fraction: Float) -> Float {
    fraction.isFinite ? min(max(fraction, 0), 0.8) : 0
}

/// Find the closest group across the motion axis. Within it, prefer the
/// middle band of an eligible destination, then its nearest insertion gap.
/// The original order breaks ties between rows with the same index.
public func resolveSortableTarget(
    _ items: [SortableItemBounds], draggedIds: [String], pointer: Vec2,
    axis: SortableAxis = .vertical, dropOntoFraction: Float = 0
) -> Headless.SortableTarget? {
    let cross = axis.cross(pointer)
    let perpendicular = axis.perpendicular
    var best: Int?
    var distance = Float.infinity
    for (i, item) in items.enumerated() {
        let start = perpendicular.start(item.rect)
        let end = start + perpendicular.extent(item.rect)
        let candidate = cross < start ? start - cross : (cross > end ? cross - end : 0)
        if candidate < distance {
            best = i
            distance = candidate
            if distance == 0 { break }
        }
    }
    guard let best else { return nil }
    let group = items[best].group
    let ordered = items.indices.filter { items[$0].group == group }
        .sorted { items[$0].index < items[$1].index }
    let position = axis.along(pointer)
    let fraction = sortableDropFraction(dropOntoFraction)
    let moving = Set(draggedIds)
    var remaining = 0
    var sameIndexStart = 0
    var lastIndex: Int?
    for i in ordered {
        let item = items[i]
        if lastIndex != item.index {
            sameIndexStart = remaining
            lastIndex = item.index
        }
        let start = axis.start(item.rect)
        let extent = axis.extent(item.rect)
        let dragged = moving.contains(item.id)
        if !dragged, item.acceptsDropOnto, fraction > 0, extent > 0 {
            let edge = extent * ((1 - fraction) * 0.5)
            if position >= start + edge && position <= start + extent - edge {
                return .init(group: group, index: sameIndexStart, dropOnto: item.id)
            }
        }
        if position < start + extent * 0.5 {
            return .init(group: group, index: remaining)
        }
        if !dragged { remaining += 1 }
    }
    return .init(group: group, index: remaining)
}

@discardableResult
public func applySingleMove<Item>(_ items: inout [Item], from: Int, to: Int) -> Bool {
    guard items.indices.contains(from) else { return false }
    let destination = min(max(0, to), items.count - 1)
    guard destination != from else { return false }
    let item = items.remove(at: from)
    items.insert(item, at: destination)
    return true
}

/// Preserve the source order of the selected rows even when the user
/// selected them in a different order. Missing IDs have no effect.
@discardableResult
public func applyMultiMove<Item>(
    _ items: inout [Item], idOf: (Item) -> String, movedIds: [String], toIndex: Int
) -> Bool {
    guard !movedIds.isEmpty, items.count > 1 else { return false }
    let selected = Set(movedIds)
    var kept: [Item] = []
    var moved: [Item] = []
    kept.reserveCapacity(items.count)
    moved.reserveCapacity(min(selected.count, items.count))
    var first: Int?
    var contiguous = true
    for item in items {
        if selected.contains(idOf(item)) {
            if let first {
                if first != kept.count { contiguous = false }
            } else {
                first = kept.count
            }
            moved.append(item)
        } else {
            kept.append(item)
        }
    }
    let destination = min(max(0, toIndex), kept.count)
    guard let first, !contiguous || first != destination else { return false }
    kept.insert(contentsOf: moved, at: destination)
    items = kept
    return true
}

public func isMultiMoveNoop(_ allIds: [String], movedIds: [String], toIndex: Int) -> Bool {
    guard !movedIds.isEmpty else { return true }
    let selected = Set(movedIds)
    var first: Int?
    var count = 0
    for (index, id) in allIds.enumerated() where selected.contains(id) {
        if let first {
            if index != first + count { return false }
        } else {
            first = index
        }
        count += 1
    }
    guard let first else { return true }
    return first == min(max(0, toIndex), allIds.count - count)
}
