import Foundation
import Rune

public struct TableColumnSpec: Sendable, Codable, Equatable {
    public var id: String
    public var label: String
    public var sortable: Bool = false
    public var resizable: Bool = false
    public var minWidth: Float = 40
    public var maxWidth: Float = 1_000
    public var defaultWidth: Float?

    enum CodingKeys: String, CodingKey {
        case id, label, sortable, resizable
        case minWidth = "min_width"
        case maxWidth = "max_width"
        case defaultWidth = "default_width"
    }

    public init(_ id: String, label: String) { self.id = id; self.label = label }
    public init(id: String, label: String) { self.init(id, label: label) }

    public func sortable(_ enabled: Bool = true) -> Self { var copy = self; copy.sortable = enabled; return copy }
    public func resizable(_ enabled: Bool = true) -> Self { var copy = self; copy.resizable = enabled; return copy }
    public func widthBounds(_ minWidth: Float, _ maxWidth: Float) -> Self {
        var copy = self
        copy.minWidth = minWidth.isFinite ? max(1, minWidth) : 40
        copy.maxWidth = max(copy.minWidth, maxWidth.isFinite ? maxWidth : 1_000)
        return copy
    }
    public func defaultWidth(_ width: Float) -> Self {
        var copy = self
        copy.defaultWidth = width.isFinite ? max(1, width) : nil
        return copy
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.id.utf8.elementsEqual(b.id.utf8) && a.label.utf8.elementsEqual(b.label.utf8)
            && a.sortable == b.sortable && a.resizable == b.resizable && a.minWidth == b.minWidth
            && a.maxWidth == b.maxWidth && a.defaultWidth == b.defaultWidth
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encode(sortable, forKey: .sortable)
        try c.encode(resizable, forKey: .resizable)
        try c.encode(minWidth, forKey: .minWidth)
        try c.encode(maxWidth, forKey: .maxWidth)
        try c.encode(defaultWidth, forKey: .defaultWidth)
    }
}

public extension Headless {
    typealias SortDir = RuneKit.SortDir
    typealias CellCoord = RuneKit.CellCoord
    typealias CellSelection = RuneKit.CellSelection
    typealias ColumnResizeDrag = RuneKit.ColumnResizeDrag
    typealias ColumnResizeUpdate = RuneKit.ColumnResizeUpdate
    typealias TableColumnSpec = RuneKit.TableColumnSpec
    typealias TableRowNesting = RuneKit.TableRowNesting
    typealias TreeGridKeyAction = RuneKit.TreeGridKeyAction
    typealias TableRole = RuneKit.TableRole

    /// Model for an unstyled grid. The state owns selection and column
    /// preferences. Data, row ordering and the cell renderer stay in the app.
    struct TableState: Sendable, Equatable {
        private var sortColumn: KitSourceKey?
        private var sortDirection: SortDir?
        private var order: [KitSourceKey] = []
        private var hidden = Set<KitSourceKey>()
        private var widths: [KitSourceKey: Float] = [:]
        private var resize: Grip<ColumnResizeDrag> = .idle
        private var selection = Set<KitSourceKey>()
        private var cursor: KitSourceKey?
        private var anchor: KitSourceKey?
        public private(set) var focusedRow: Int?
        public var cells = CellSelection()
        public private(set) var isCellDragging = false
        public var activeCell: CellCoord? { cells.active }
        public func isCellActive(_ coord: CellCoord) -> Bool { cells.isActive(coord) }
        public func isCellSelected(_ coord: CellCoord) -> Bool { cells.contains(coord) }

        @discardableResult
        public mutating func pressCell(_ coord: CellCoord, mods: Mods = Mods()) -> CellCoord {
            let next = cells.press(coord, mods: mods)
            focusedRow = next.row
            isCellDragging = true
            return next
        }

        @discardableResult
        public mutating func dragOverCell(_ coord: CellCoord) -> Bool {
            guard isCellDragging, !cells.isActive(coord) else { return false }
            cells.extend(to: coord)
            focusedRow = coord.row
            return true
        }

        public mutating func endCellDrag() { isCellDragging = false }

        public init() {}

        public var sort: (String, SortDir)? {
            guard let sortColumn, let sortDirection else { return nil }
            return (sortColumn.source, sortDirection)
        }
        public func sortFor(_ columnID: String) -> SortDir? {
            sortColumn == KitSourceKey(columnID) ? sortDirection : nil
        }
        public mutating func setSort(_ value: (String, SortDir)?) {
            sortColumn = value.map { KitSourceKey($0.0) }
            sortDirection = value?.1
        }
        @discardableResult
        public mutating func toggleSort(_ columnID: String) -> SortDir {
            let dir = nextSort(current: sort, column: columnID)
            setSort((columnID, dir))
            return dir
        }
        @discardableResult
        public mutating func cycleSort(_ columnID: String) -> SortDir? {
            let dir = cycleSortOptional(current: sort, column: columnID)
            setSort(dir.map { (columnID, $0) })
            return dir
        }

        public func isColumnHidden(_ columnID: String) -> Bool { hidden.contains(KitSourceKey(columnID)) }
        public mutating func hideColumn(_ columnID: String) { hidden.insert(KitSourceKey(columnID)) }
        public mutating func showColumn(_ columnID: String) { hidden.remove(KitSourceKey(columnID)) }
        @discardableResult
        public mutating func toggleColumnVisibility(_ columnID: String) -> Bool {
            let id = KitSourceKey(columnID)
            if hidden.remove(id) != nil { return true }
            hidden.insert(id)
            return false
        }
        public var hiddenColumns: [String] {
            hidden.map(\.source).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        }
        public var columnOrder: [String] { order.map(\.source) }
        public mutating func setColumnOrder<S: Sequence>(_ ids: S) where S.Element == String {
            order = ids.map(KitSourceKey.init)
        }
        public mutating func resetColumnOrder() { order.removeAll() }
        public func visibleColumnIndices(_ declaredIDs: [String]) -> [Int] {
            orderedColumnIndices(declaredIDs: declaredIDs, order: columnOrder)
                .filter { !isColumnHidden(declaredIDs[$0]) }
        }
        @discardableResult
        public mutating func reorderVisible(declaredIDs: [String], from: Int, to: Int) -> Bool {
            let all = orderedColumnIndices(declaredIDs: declaredIDs, order: columnOrder).map { declaredIDs[$0] }
            let visible = all.filter { !isColumnHidden($0) }
            guard let reordered = reorderVisibleColumns(allOrdered: all, visible: visible, from: from, to: to)
            else { return false }
            setColumnOrder(reordered)
            return true
        }

        public func columnWidth(_ id: String) -> Float? { widths[KitSourceKey(id)] }
        public func effectiveColumnWidth(_ spec: TableColumnSpec) -> Float? { columnWidth(spec.id) ?? spec.defaultWidth }
        @discardableResult
        public mutating func setColumnWidth(_ id: String, width: Float, min: Float, max: Float) -> Float {
            let clamped = clampColumnWidth(width, min: min, max: max)
            widths[KitSourceKey(id)] = clamped
            return clamped
        }
        public mutating func resetColumnWidth(_ id: String) { widths.removeValue(forKey: KitSourceKey(id)) }
        public mutating func resetColumnWidths() { widths.removeAll() }
        public var activeResizeColumn: String? { resize.get()?.id }
        @discardableResult
        public mutating func stepResize(
            _ spec: TableColumnSpec, laidOut: Float? = nil, drag: Drag
        ) -> ColumnResizeUpdate? {
            let id = KitSourceKey(spec.id)
            let update = stepColumnResize(&resize, id: spec.id, currentOverride: widths[id],
                                          laidOut: laidOut ?? spec.defaultWidth,
                                          min: spec.minWidth, max: spec.maxWidth, drag: drag)
            switch update {
            case .set(let width): widths[id] = width
            case .reset: widths.removeValue(forKey: id)
            case nil: break
            }
            return update
        }

        public func isRowSelected(_ id: String) -> Bool { selection.contains(KitSourceKey(id)) }
        public var selectedRowCount: Int { selection.count }
        public var selectedRows: Set<String> { Set(exactSelectedRows) }
        /// Use this view when different UTF-8 spellings identify different rows.
        public var exactSelectedRows: [String] { selection.map(\.source) }
        public var rowCursor: String? { cursor?.source }
        public mutating func selectRow(_ id: String) {
            let key = KitSourceKey(id)
            selection = [key]
            cursor = key
            anchor = key
        }
        public mutating func clearRowSelection() {
            selection.removeAll()
            cursor = nil
            anchor = nil
        }
        public mutating func setFocusedRow(_ index: Int?) { focusedRow = index }
        @discardableResult
        public mutating func clickRow(
            rowCount: Int, index: Int, multi: Bool, mods: Mods, idAt: (Int) -> String
        ) -> (cursor: Int, anchor: Int)? {
            guard index >= 0, index < rowCount else { return nil }
            var start: Int?
            if multi, mods.shift, let anchor {
                start = (0..<rowCount).first { idAt($0).utf8.elementsEqual(anchor.source.utf8) }
            }
            var nextCursor = cursor?.source
            var nextAnchor = anchor?.source
            let result = applyExactRowClick(selected: &selection, cursor: &nextCursor, anchor: &nextAnchor,
                                            anchorIndex: start, index: index, multi: multi, mods: mods, idAt: idAt)
            cursor = nextCursor.map(KitSourceKey.init)
            anchor = nextAnchor.map(KitSourceKey.init)
            focusedRow = index
            return result
        }

        @discardableResult
        public mutating func handleCellKey(
            _ event: KeyEvent, direction: Direction = .auto, rows: Int, cols: Int, pageRows: Int
        ) -> CellCoord? {
            guard let next = cells.handleKey(event, direction: direction, rows: rows, cols: cols, pageRows: pageRows)
            else { return nil }
            focusedRow = next.row
            isCellDragging = false
            return next
        }

        @discardableResult
        public mutating func handleCellKeyAndReveal(
            _ event: KeyEvent, direction: Direction = .auto, rows: Int, cols: Int, pageRows: Int,
            scope: String? = nil, rowKey: (Int) -> String, tx: inout Tx
        ) -> CellCoord? {
            guard let next = handleCellKey(event, direction: direction, rows: rows, cols: cols, pageRows: pageRows)
            else { return nil }
            let key = rowKey(next.row)
            if let scope, !scope.isEmpty {
                tx.scrollIntoViewIn(scope, key)
            } else {
                tx.scrollIntoView(key)
            }
            return next
        }
    }
}
