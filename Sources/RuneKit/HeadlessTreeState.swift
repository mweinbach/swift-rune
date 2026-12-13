import Foundation
import Rune

/// The unstyled model stores insertion indices as its row values. The styled
/// model uses the same implementation with the caller's payload type.
public typealias TreeState = TreeModel<Int>

public extension TreeModel where T == Int {
    @discardableResult
    mutating func insert(parent: String? = nil, id: String, branch: Bool = false) -> Bool {
        let index = count
        return branch ? insertBranch(parent: parent, id: id, data: index) : insert(parent: parent, id: id, data: index)
    }

    func subtreeIndices(of id: String) -> [Int] { subtree(of: id) }
}

public struct VisibleTreeRow: Hashable, Sendable {
    public var node: Int
    public var depth: UInt32
    public var posInSet: Int
    public var setSize: Int

    public init(node: Int, depth: UInt32, posInSet: Int, setSize: Int) {
        self.node = node
        self.depth = depth
        self.posInSet = posInSet
        self.setSize = setSize
    }
}

/// Iterative preorder, counting only siblings allowed through the filter.
public func flattenVisible(
    _ roots: [Int],
    childrenOf: (Int) -> [Int],
    isExpanded: (Int) -> Bool,
    isShown: (Int) -> Bool
) -> [VisibleTreeRow] {
    var result = [VisibleTreeRow]()
    var pending = [VisibleTreeRow]()
    func push(_ nodes: [Int], depth: UInt32) {
        let visible = nodes.filter(isShown)
        for (i, node) in visible.enumerated().reversed() {
            pending.append(.init(node: node, depth: depth, posInSet: i + 1, setSize: visible.count))
        }
    }
    push(roots, depth: 0)
    while let node = pending.popLast() {
        result.append(node)
        if isExpanded(node.node) { push(childrenOf(node.node), depth: node.depth + 1) }
    }
    return result
}

public struct TreeNodeState: Equatable, Sendable {
    public var isBranch: Bool
    public var expanded: Bool
    public var hasVisibleChildren: Bool
    public var parentRow: Int?

    public init(isBranch: Bool, expanded: Bool, hasVisibleChildren: Bool, parentRow: Int? = nil) {
        self.isBranch = isBranch
        self.expanded = expanded
        self.hasVisibleChildren = hasVisibleChildren
        self.parentRow = parentRow
    }
}

public enum TreeNavAction: Equatable, Sendable {
    case ignored
    case consume
    case selectAll
    case activate(row: Int)
    case move(row: Int, extend: Bool)
    case expand(row: Int)
    case collapse(row: Int)
    case typeAhead(String)
}

/// Decodes both plain trees and disclosure columns in a tree grid. Only
/// horizontal navigation needs to read the current node.
public func decodeTreeKey(
    _ event: KeyEvent, len: Int, cursor: Int?, page: Int, multi: Bool, rtl: Bool,
    nodeAt: (Int) -> TreeNodeState
) -> TreeNavAction {
    let mods = event.mods
    guard len > 0 else { return .ignored }
    // Preserve Swift's primary shortcut for custom modifier mappings.
    if multi && mods.primaryAlone && (event.key == .command("a") || event.isCommand("a")) { return .selectAll }
    guard KitListNav.allowsListMods(mods) else { return .ignored }
    let current = cursor.flatMap { (0..<len).contains($0) ? $0 : nil }
    if let action = NavPolicy.list(multiSelect: multi).spaceActivates().decode(event, page: page) {
        switch action {
        case .selectAll: return .selectAll
        case .activate: return current.map { .activate(row: $0) } ?? .ignored
        case .escape: return .ignored
        case .move(let step, let extend):
            return step.target(at: current, len: len, wrap: false).map { .move(row: $0, extend: extend) } ?? .ignored
        }
    }
    if mods.cmd { return .ignored }
    switch event.key {
    case .arrowLeft, .arrowRight:
        guard !mods.shift else { return .ignored }
        guard let current else { return .move(row: 0, extend: false) }
        let state = nodeAt(current)
        if (event.key == .arrowRight) != rtl {
            guard state.isBranch else { return .consume }
            guard state.expanded else { return .expand(row: current) }
            guard state.hasVisibleChildren else { return .consume }
            return .move(row: min(len - 1, current + 1), extend: false)
        }
        if state.isBranch && state.expanded { return .collapse(row: current) }
        return state.parentRow.map { .move(row: $0, extend: false) } ?? .consume
    case .text(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
        return .typeAhead(text)
    default:
        return .ignored
    }
}

public struct TreeItemAria: Sendable {
    public var label: String?
    public var level: UInt32
    public var expanded: Bool?
    public var selected: Bool
    public var posInSet: (position: Int, count: Int)?

    public init(row: TreeRow) {
        level = row.depth == .max ? .max : row.depth + 1
        expanded = row.expanded
        selected = row.selected
    }
    public static func fromRow(_ row: TreeRow) -> Self { Self(row: row) }
    public func label(_ value: String) -> Self { var copy = self; copy.label = value; return copy }
    public func position(_ position: Int, size: Int) -> Self {
        var copy = self
        copy.posInSet = (position, size)
        return copy
    }
    public func apply<State>(_ el: El<State>) -> El<State> { ariaTreeItem(el, self) }
}

public func ariaTree<State>(
    _ el: El<State>, label: String? = nil, multiselectable: Bool = false, activeDescendant: String? = nil
) -> El<State> {
    var tree = el.role(.tree).focusable(true)
    if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { tree = tree.label(label) }
    if multiselectable { tree = tree.multiselectable() }
    if let activeDescendant, !activeDescendant.isEmpty { tree = tree.activeDescendant(activeDescendant) }
    return tree
}

public func ariaTreeItem<State>(_ el: El<State>, _ item: TreeItemAria) -> El<State> {
    var row = el.role(.treeItem).level(Int(clamping: item.level))
        .itemSelected(item.selected).focusSelected(item.selected)
    if let label = item.label { row = row.label(label) }
    if let expanded = item.expanded { row = row.expanded(expanded) }
    if let pair = item.posInSet { row = row.positionInSet(pair.position, size: pair.count) }
    return row
}

public let DEFAULT_TREE_DROP_EDGE_FRACTION: Float = 0.25

public enum TreeDropPosition: String, Hashable, Sendable, Codable {
    case before = "Before"
    case into = "Into"
    case after = "After"
}

public struct TreeDropTarget: Hashable, Sendable, Codable {
    public var targetID: String
    public var position: TreeDropPosition
    public var targetDepth: UInt32

    public init(targetID: String, position: TreeDropPosition, targetDepth: UInt32) {
        self.targetID = targetID
        self.position = position
        self.targetDepth = targetDepth
    }

    enum CodingKeys: String, CodingKey {
        case targetID = "target_id"
        case position
        case targetDepth = "target_depth"
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.targetID.utf8.elementsEqual(b.targetID.utf8) && a.position == b.position && a.targetDepth == b.targetDepth
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(KitSourceKey(targetID))
        hasher.combine(position)
        hasher.combine(targetDepth)
    }
}

public func resolveTreeDrop(
    targetID: String, targetDepth: UInt32, isBranch: Bool, pointerY: Float, rowTop: Float, rowHeight: Float,
    edgeFraction: Float = DEFAULT_TREE_DROP_EDGE_FRACTION
) -> TreeDropTarget {
    var target = TreeDropTarget(targetID: targetID, position: .before, targetDepth: targetDepth)
    guard rowHeight.isFinite, rowHeight > 0, pointerY.isFinite, rowTop.isFinite else { return target }
    let ratio = min(1, max(0, (pointerY - rowTop) / rowHeight))
    if isBranch {
        let edge = edgeFraction.isFinite ? min(0.5, max(0, edgeFraction)) : DEFAULT_TREE_DROP_EDGE_FRACTION
        target.position = ratio < edge ? .before : ratio > 1 - edge ? .after : .into
    } else {
        target.position = ratio < 0.5 ? .before : .after
    }
    return target
}

public func canDropTreeNode<T>(_ state: TreeModel<T>, draggedID: String, targetID: String) -> Bool {
    !draggedID.utf8.elementsEqual(targetID.utf8) && state.contains(draggedID) && state.contains(targetID)
        && !state.isDescendant(draggedID, targetID)
}

public func resolveTreeReparent<T>(
    _ state: TreeModel<T>, target: TreeDropTarget
) -> (parent: String?, index: Int)? {
    let id = target.targetID
    guard state.contains(id) else { return nil }
    if target.position == .into {
        guard state.isBranch(id) else { return nil }
        return (id, state.children(of: id).count)
    }
    let parent = state.parent(of: id)
    guard let i = state.children(of: parent).firstIndex(where: { $0.utf8.elementsEqual(id.utf8) }) else { return nil }
    return (parent, target.position == .after ? i + 1 : i)
}
