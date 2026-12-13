import Foundation
import Rune

public let COLUMN_DRAG_SLOP: Float = 4

public extension SortDir {
    var isAscending: Bool { self == .ascending }
}

public func nextSort(current: (String, SortDir)?, column: String) -> SortDir {
    guard let (id, dir) = current, id.utf8.elementsEqual(column.utf8) else { return .ascending }
    return dir.flip()
}

public func cycleSortOptional(current: (String, SortDir)?, column: String) -> SortDir? {
    guard let (id, dir) = current, id.utf8.elementsEqual(column.utf8) else { return .ascending }
    return dir == .ascending ? .descending : nil
}

public struct CellCoord: Hashable, Sendable {
    public var row: Int
    public var col: Int
    public init(row: Int = 0, col: Int = 0) {
        self.row = row
        self.col = col
    }
}

/// An inclusive rectangle. Holding Shift preserves the first cell even when
/// keyboard navigation reverses direction along either axis.
public struct CellSelection: Hashable, Sendable {
    public var active: CellCoord?
    public var anchor: CellCoord?

    public init(active: CellCoord? = nil, anchor: CellCoord? = nil) {
        self.active = active
        self.anchor = anchor
    }
    public mutating func select(_ coord: CellCoord) { active = coord; anchor = coord }
    public mutating func clear() { active = nil; anchor = nil }

    /// Move the active end, keeping an existing anchor.
    public mutating func extend(to coord: CellCoord) {
        active = coord
        if anchor == nil { anchor = coord }
    }

    @discardableResult
    public mutating func press(_ coord: CellCoord, mods: Mods) -> CellCoord {
        if mods.shift { extend(to: coord) } else { select(coord) }
        return coord
    }

    public func isActive(_ coord: CellCoord) -> Bool { active == coord }
    public func contains(_ coord: CellCoord) -> Bool {
        guard let (lo, hi) = selectedCols(forRow: coord.row) else { return false }
        return lo <= coord.col && coord.col <= hi
    }

    public func activeCol(forRow row: Int) -> Int? {
        active.flatMap { $0.row == row ? $0.col : nil }
    }

    public func selectedCols(forRow row: Int) -> (Int, Int)? {
        guard let (lo, hi) = range, lo.row <= row, row <= hi.row else { return nil }
        return (lo.col, hi.col)
    }

    public var range: (CellCoord, CellCoord)? {
        guard let a = anchor, let b = active else { return nil }
        return (
            CellCoord(row: min(a.row, b.row), col: min(a.col, b.col)),
            CellCoord(row: max(a.row, b.row), col: max(a.col, b.col))
        )
    }

    @discardableResult
    public mutating func handleKey(
        _ event: KeyEvent, direction: Direction = .auto, rows: Int, cols: Int, pageRows: Int
    ) -> CellCoord? {
        let mods = event.mods
        guard rows > 0, cols > 0, !mods.alt else { return nil }
        let jump = mods.cmd || mods.ctrl || mods.logo
        var next = active ?? CellCoord()
        next.row = min(max(0, next.row), rows - 1)
        next.col = min(max(0, next.col), cols - 1)
        let page = max(1, pageRows)
        switch event.key {
        case .arrowUp where !jump:
            next.row = max(0, next.row - 1)
        case .arrowDown where !jump:
            next.row = min(rows - 1, next.row + 1)
        case .arrowLeft where !jump, .arrowRight where !jump:
            let step = (event.key == .arrowRight) != (direction == .rtl) ? 1 : -1
            next.col = min(cols - 1, max(0, next.col + step))
        case .home:
            if jump { next.row = 0 }
            next.col = 0
        case .end:
            if jump { next.row = rows - 1 }
            next.col = cols - 1
        case .pageUp where !jump:
            next.row = max(0, next.row - page)
        case .pageDown where !jump:
            next.row += min(rows - 1 - next.row, page)
        default:
            return nil
        }
        if mods.shift { extend(to: next) } else { select(next) }
        return next
    }
}

// String equality in Swift folds canonically equivalent spellings. Declared
// column identifiers and the selected rows must keep their exact UTF-8 bytes.
@discardableResult
internal func applyExactRowClick(
    selected: inout Set<KitSourceKey>, cursor: inout String?, anchor: inout String?,
    anchorIndex: Int?, index: Int, multi: Bool, mods: Mods, idAt: (Int) -> String
) -> (cursor: Int, anchor: Int) {
    let id = idAt(index)
    if multi && mods.shift {
        let start = anchorIndex ?? index
        if anchorIndex == nil { anchor = id }
        selected.removeAll(keepingCapacity: true)
        for i in min(index, start)...max(index, start) { selected.insert(KitSourceKey(idAt(i))) }
        cursor = id
        return (index, start)
    }
    let key = KitSourceKey(id)
    if multi && mods.cmd {
        if selected.remove(key) == nil { selected.insert(key) }
    } else {
        selected = [key]
    }
    cursor = id
    anchor = id
    return (index, index)
}

@discardableResult
public func applyRowClick(
    selected: inout Set<String>, cursor: inout String?, anchor: inout String?,
    anchorIndex: Int?, index: Int, multi: Bool, mods: Mods, idAt: (Int) -> String
) -> (cursor: Int, anchor: Int) {
    var exact = Set(selected.map(KitSourceKey.init))
    let result = applyExactRowClick(selected: &exact, cursor: &cursor, anchor: &anchor,
                                    anchorIndex: anchorIndex, index: index, multi: multi, mods: mods, idAt: idAt)
    selected = Set(exact.map(\.source))
    return result
}

public func clampColumnWidth(_ width: Float, min lower: Float, max upper: Float) -> Float {
    fminf(fmaxf(width, lower), fmaxf(lower, upper))
}

public func targetColumnSlot(widths: [Float], from: Int, dx: Float) -> Int {
    guard widths.indices.contains(from) else { return from }
    let drop = widths.prefix(from).reduce(0, +) + widths[from] / 2 + dx
    var x: Float = 0
    var count = 0
    for (i, width) in widths.enumerated() {
        if i != from && x + width / 2 < drop { count += 1 }
        x += width
    }
    return count
}

/// Duplicate and unknown preferences cannot hide a declared column. Any
/// omitted columns follow listed columns in declaration order.
public func orderedColumnIndices(declaredIDs: [String], order: [String]) -> [Int] {
    guard !order.isEmpty else { return Array(declaredIDs.indices) }
    var firstIndex = [KitSourceKey: Int]()
    firstIndex.reserveCapacity(declaredIDs.count)
    for i in declaredIDs.indices.reversed() { firstIndex[KitSourceKey(declaredIDs[i])] = i }
    var used = [Bool](repeating: false, count: declaredIDs.count)
    var result = [Int]()
    result.reserveCapacity(declaredIDs.count)
    for id in order {
        guard let i = firstIndex[KitSourceKey(id)], !used[i] else { continue }
        used[i] = true
        result.append(i)
    }
    for i in declaredIDs.indices where !used[i] { result.append(i) }
    return result
}

public func reorderVisibleColumns(
    allOrdered: [String], visible: [String], from: Int, to: Int
) -> [String]? {
    guard from != to, visible.indices.contains(from), visible.indices.contains(to) else { return nil }
    var rest = visible
    let moved = rest.remove(at: from)
    var all = allOrdered.filter { !$0.utf8.elementsEqual(moved.utf8) }
    let insertion: Int?
    if rest.indices.contains(to) {
        insertion = all.firstIndex { $0.utf8.elementsEqual(rest[to].utf8) }
    } else if let last = rest.last {
        insertion = all.firstIndex { $0.utf8.elementsEqual(last.utf8) }.map { $0 + 1 }
    } else {
        insertion = nil
    }
    all.insert(moved, at: insertion ?? all.endIndex)
    return all
}

public typealias ColumnResizeDrag = ColumnDrag

public enum ColumnResizeUpdate: Equatable, Sendable {
    case set(Float)
    case reset
}

public func stepColumnResize(
    _ grip: inout Grip<ColumnResizeDrag>, id: String, currentOverride: Float?,
    laidOut: Float?, min: Float, max: Float, drag: Drag
) -> ColumnResizeUpdate? {
    switch drag.phase {
    case .down:
        grip.press(ColumnResizeDrag(id: id, restore: currentOverride, from: currentOverride ?? laidOut ?? min),
                   at: drag.window)
        return nil
    case .move:
        return grip.moved(to: drag.window).map { .set(clampColumnWidth($0.from + drag.delta.x, min: min, max: max)) }
    case .up:
        guard let held = grip.release() else { return nil }
        if drag.cancelled() { return held.restore.map(ColumnResizeUpdate.set) ?? .reset }
        return .set(clampColumnWidth(held.from + drag.delta.x, min: min, max: max))
    }
}

public struct TableRowNesting: Hashable, Sendable {
    public let depth: UInt32
    public let expanded: Bool?
    public private(set) var isSpanned: Bool = false
    public private(set) var parentRow: Int?
    public var isBranch: Bool { expanded != nil }
    public init(depth: UInt32, expanded: Bool?) { self.depth = depth; self.expanded = expanded }
    public static func leaf(_ depth: UInt32) -> Self { .init(depth: depth, expanded: nil) }
    public static func branch(_ depth: UInt32, expanded: Bool) -> Self { .init(depth: depth, expanded: expanded) }
    public func spanColumns(_ enabled: Bool = true) -> Self { var copy = self; copy.isSpanned = enabled; return copy }
    public func parent(_ row: Int) -> Self { var copy = self; copy.parentRow = row; return copy }
}

public func firstChildRow(
    parent: Int, parentDepth: UInt32, len: Int, nestingAt: (Int) -> TableRowNesting
) -> Int? {
    guard len > 0, parent >= 0, parent < len - 1 else { return nil }
    let child = nestingAt(parent + 1)
    let matches = child.parentRow.map { $0 == parent } ?? (child.depth > parentDepth)
    return matches ? parent + 1 : nil
}

public func parentRowOf(
    index: Int, current: TableRowNesting, len: Int, nestingAt: (Int) -> TableRowNesting
) -> Int? {
    if let p = current.parentRow { return p >= 0 && p < len && p != index ? p : nil }
    guard index > 0, index < len, current.depth > 0 else { return nil }
    return (0..<index).reversed().first { nestingAt($0).depth < current.depth }
}

public enum TreeGridKeyAction: Hashable, Sendable {
    case ignored
    case consume
    case toggle(row: Int, open: Bool)
    case move(target: Int)
}

public func decideTreeGridKey(
    _ event: KeyEvent, direction: Direction, keyRepeat: Bool, cursorRow: Int,
    len: Int, nestingAt: (Int) -> TableRowNesting
) -> TreeGridKeyAction {
    let mods = event.mods
    guard event.key == .arrowLeft || event.key == .arrowRight,
          !mods.shift, !mods.cmd, !mods.alt, !mods.ctrl, cursorRow >= 0, cursorRow < len else { return .ignored }
    let current = nestingAt(cursorRow)
    if (event.key == .arrowRight) != (direction == .rtl) {
        guard let open = current.expanded else { return .ignored }
        if !open { return keyRepeat ? .consume : .toggle(row: cursorRow, open: true) }
        guard let child = firstChildRow(parent: cursorRow, parentDepth: current.depth, len: len,
                                        nestingAt: nestingAt) else { return .ignored }
        return .move(target: child)
    }
    if current.expanded == true { return keyRepeat ? .consume : .toggle(row: cursorRow, open: false) }
    guard let parent = parentRowOf(index: cursorRow, current: current, len: len, nestingAt: nestingAt)
    else { return .ignored }
    return .move(target: parent)
}

public enum TableRole: String, Hashable, Sendable {
    case table
    case grid
    case treeGrid = "treegrid"
}

public func ariaTable<State>(
    _ base: El<State>, role: TableRole = .grid, label: String? = nil,
    rowCount: Int? = nil, colCount: Int? = nil
) -> El<State> {
    var element = base.role(role.rawValue)
    if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { element = element.label(label) }
    if let rowCount { element = element.rowCount(rowCount) }
    if let colCount { element = element.columnCount(colCount) }
    return element
}

public func ariaRow<State>(
    _ base: El<State>, selected: Bool? = nil, rowIndex: Int? = nil, nesting: TableRowNesting? = nil
) -> El<State> {
    var element = base.role(.row)
    if let selected { element = element.itemSelected(selected).focusSelected(selected) }
    if let nesting {
        element = element.level(nesting.depth == .max ? Int(clamping: UInt32.max) : Int(clamping: nesting.depth + 1))
        if let expanded = nesting.expanded { element = element.expanded(expanded) }
    }
    if let rowIndex { element = element.rowIndex(rowIndex) }
    return element
}

public func ariaColumnHeader<State>(
    _ base: El<State>, label: String, sort: SortDir? = nil, colIndex: Int? = nil
) -> El<State> {
    var element = base.role(.columnHeader).label(label).sorted(sort?.isAscending)
    if let colIndex { element = element.columnIndex(colIndex) }
    return element
}

public func ariaCell<State>(
    _ base: El<State>, interactiveGrid: Bool, colIndex: Int? = nil, colSpan: Int? = nil
) -> El<State> {
    var element = base.role(interactiveGrid ? .gridCell : .cell)
    if let colSpan { element = element.columnSpan(colSpan) }
    if let colIndex { element = element.columnIndex(colIndex) }
    return element
}

/// Grid cells report both the selected and unselected states. Ordinary
/// table cells do not expose interactive selection.
public func ariaCellSelected<State>(
    _ base: El<State>, interactiveGrid: Bool, colIndex: Int? = nil,
    colSpan: Int? = nil, selected: Bool? = nil
) -> El<State> {
    var cell = ariaCell(base, interactiveGrid: interactiveGrid, colIndex: colIndex, colSpan: colSpan)
    if interactiveGrid, let selected { cell = cell.a11ySelected(selected).focusSelected(selected) }
    return cell
}

public func ariaResizeHandle<State>(_ base: El<State>, columnLabel: String) -> El<State> {
    base.role(.separator).label("Resize \(columnLabel)")
}
