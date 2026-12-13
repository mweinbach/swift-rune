import Foundation
import Rune

/// Which way a table column sorts (`rune_kit::table::SortDir`).
public enum SortDir: String, Sendable, Hashable {
    case ascending
    case descending

    public func flip() -> SortDir {
        self == .ascending ? .descending : .ascending
    }

    /// Applies the sort direction to an ascending comparison result.
    public func apply(_ ordering: ComparisonResult) -> ComparisonResult {
        switch (self, ordering) {
        case (.ascending, _): return ordering
        case (.descending, .orderedAscending): return .orderedDescending
        case (.descending, .orderedDescending): return .orderedAscending
        case (.descending, .orderedSame): return .orderedSame
        }
    }

    /// Compares two `Comparable` values in this sort direction.
    public func compare<V: Comparable>(_ a: V, _ b: V) -> Bool {
        switch self {
        case .ascending: return a < b
        case .descending: return a > b
        }
    }
}

/// Column sizing rule (`rune_kit::table::Width`).
public enum TableColumnWidth: Sendable, Equatable {
    case fixed(Float)
    case flex(Float)
}

/// A column descriptor for `TableView` (`rune_kit::table::TableColumn`).
public struct TableCol: Sendable {
    public let id: String
    internal let sourceKey: KitSourceKey
    public let title: String
    /// Accessible-name override set by `label(_:)`; `nil` falls back to `title` (`TableColumn::label`).
    public private(set) var label: String?
    public var width: TableColumnWidth { didSet { layoutFlex = nil } }
    internal var layoutFlex: Float?
    public var min: Float
    public var max: Float
    public var align: Align
    public var sortable: Bool
    public var resizable: Bool

    public init(_ id: String, _ title: String) {
        self.id = id
        self.sourceKey = KitSourceKey(id)
        self.title = title
        self.label = nil
        self.width = .flex(1.0)
        self.min = 48.0
        self.max = .infinity
        self.align = .start
        self.sortable = false
        self.resizable = true
    }

    /// Accessible name for this column's header and resize handle, defaulting to `title`
    /// (`TableColumn::label`, upstream `21eaf61c6`).
    ///
    /// Use when the visible header is a symbol or blank (such as `"#"` for a row-number column)
    /// so assistive technology reads a descriptive name. Blank strings clear the override and
    /// fall back to `title`.
    public func label(_ label: String) -> TableCol {
        var copy = self
        copy.label = kitNonblank(label)
        return copy
    }

    /// The column's accessible name: the override from `label(_:)`, else `title`
    /// (`TableColumn::accessible_label`).
    public var accessibleLabel: String { label ?? title }

    public func width(_ w: Float) -> TableCol {
        var copy = self
        copy.width = .fixed(Swift.max(0.0, w))
        return copy
    }

    public func flex(_ weight: Float) -> TableCol {
        var copy = self
        copy.width = .flex(Swift.max(0.0, weight))
        return copy
    }

    public func min(_ w: Float) -> TableCol {
        var copy = self
        copy.min = Swift.max(0.0, w)
        return copy
    }

    public func max(_ w: Float) -> TableCol {
        var copy = self
        copy.max = Swift.max(0.0, w)
        return copy
    }

    public func align(_ a: Align) -> TableCol {
        var copy = self
        copy.align = a
        return copy
    }

    public func sortable(_ on: Bool = true) -> TableCol {
        var copy = self
        copy.sortable = on
        return copy
    }

    public func resizable(_ on: Bool) -> TableCol {
        var copy = self
        copy.resizable = on
        return copy
    }

    /// The declared fixed width in points, or `nil` for a flex column (`TableColumn::fixed_width`).
    public var fixedWidth: Float? {
        if case .fixed(let w) = width { return w }
        return nil
    }

    /// The declared flex weight, or `nil` for a fixed-width column (`TableColumn::flex_weight`).
    public var flexWeight: Float? {
        if case .flex(let g) = width { return g }
        return nil
    }

    /// The narrowest width in points (`TableColumn::min_width`).
    public var minWidth: Float { min }

    /// The widest width in points (`TableColumn::max_width`).
    public var maxWidth: Float { max }

    /// The cell and title alignment (`TableColumn::alignment`).
    public var alignment: Align { align }

    /// Whether clicking this column's header sorts by it (`TableColumn::is_sortable`).
    public var isSortable: Bool { sortable }

    /// Whether dragging this column's header edge resizes it (`TableColumn::is_resizable`).
    public var isResizable: Bool { resizable }

    public func clamp(_ w: Float) -> Float {
        clampColumnWidth(w, min: min, max: max)
    }

    /// Sizes `el` (a header or body cell) to this column's declared width or flex weight and
    /// min/max bounds, using `overrideWidth` clamped via `clamp(_:)` when present (`TableColumn::size_el`).
    public func sizeEl<State>(_ el: El<State>, overrideWidth: Float? = nil) -> El<State> {
        applyWidth(el, resolvedWidth(overrideWidth))
    }

    internal func resolvedWidth(_ overrideWidth: Float?) -> TableColumnWidth {
        if let overrideWidth { return .fixed(clamp(overrideWidth)) }
        if case .flex = width, let layoutFlex { return .flex(layoutFlex) }
        return width
    }

    internal func applyWidth<State>(_ el: El<State>, _ w: TableColumnWidth) -> El<State> {
        var out: El<State> = switch w {
        case .fixed(let v):
            el.w(v)
        case .flex(let g):
            el.w(0.0).grow(g).shrink(1.0)
        }
        out = out.minW(min)
        if max.isFinite {
            out = out.maxW(max)
        }
        return out
    }
}

/// A table cell's content (`rune_kit::table::Cell`).
public struct TableCell<State> {
    public enum Content {
        case text(String)
        case element(El<State>)
    }

    public var content: Content
    public var color: Color?
    public var isMono: Bool = false
    public var isMuted: Bool = false

    private init(_ content: Content) {
        self.content = content
    }

    public static func text(_ t: String) -> TableCell<State> {
        TableCell(.text(t))
    }

    public static func el(_ e: El<State>) -> TableCell<State> {
        TableCell(.element(e))
    }

    public func mono(_ on: Bool = true) -> TableCell<State> {
        var copy = self
        copy.isMono = on
        return copy
    }

    public func muted(_ on: Bool = true) -> TableCell<State> {
        var copy = self
        copy.isMuted = on
        return copy
    }

    public func color(_ c: Color) -> TableCell<State> {
        var copy = self
        copy.color = c
        return copy
    }
}

/// Active column-resize drag metadata.
public struct ColumnDrag: Sendable, Equatable {
    public var id: String
    public var restore: Float?
    public var from: Float

    public init(id: String = "", restore: Float?, from: Float) {
        self.id = id
        self.restore = restore
        self.from = from
    }
}

enum TableKeyOutcome {
    case ignored
    case handled
    case moved
    case open(Int)
}

final class TableScrollSync: @unchecked Sendable {
    var cxScrollY: Float = 0.0
    var pendingTarget: Bool = false
}

/// Column IDs keep their authored bytes. The dictionary projection supports existing Swift callers.
private struct TableColumnWidths: Sendable {
    private var projected: [String: Float] = [:]
    private var variants: [String: [KitSourceKey: Float]] = [:]

    var dictionary: [String: Float] {
        get { projected }
        set {
            projected = newValue
            variants.removeAll()
        }
        _modify {
            defer {
                // A public dictionary edit can delete a whole bucket or replace its representative.
                for id in variants.keys {
                    if let index = projected.index(forKey: id) {
                        variants[id]?[KitSourceKey(projected[index].key)] = nil
                        if variants[id]?.isEmpty == true { variants[id] = nil }
                    } else {
                        variants[id] = nil
                    }
                }
            }
            yield &projected
        }
    }

    subscript(_ id: KitSourceKey) -> Float? {
        guard let index = projected.index(forKey: id.source) else { return nil }
        let entry = projected[index]
        return KitSourceKey.equalBytes(entry.key, id.source) ? entry.value : variants[id.source]?[id]
    }

    @discardableResult
    mutating func updateValue(_ width: Float, forKey id: KitSourceKey) -> Float? {
        if let index = projected.index(forKey: id.source),
           !KitSourceKey.equalBytes(projected[index].key, id.source) {
            return variants[id.source, default: [:]].updateValue(width, forKey: id)
        }
        return projected.updateValue(width, forKey: id.source)
    }

    mutating func removeValue(forKey id: KitSourceKey) {
        guard let index = projected.index(forKey: id.source) else { return }
        if KitSourceKey.equalBytes(projected[index].key, id.source) {
            projected.remove(at: index)
            if let replacement = variants[id.source]?.popFirst() {
                projected[replacement.key.source] = replacement.value
            }
        } else {
            variants[id.source]?[id] = nil
        }
        if variants[id.source]?.isEmpty == true { variants[id.source] = nil }
    }
}

/// Persistent interaction state for `TableView` (`rune_kit::table::TableState`).
public struct TableState: Sendable {
    public var key: String = "table" {
        didSet {
            viewportKey = "\(key)-viewport"
            viewportSelector = "\(key)/\(viewportKey)"
            scrollBarViewportSelector = "\(key)/\(viewportKey)-scroll-area/\(viewportKey)"
        }
    }
    /// `key`'s viewport child, built once so a scrolling build needn't format it every frame (`7906ba6b5`).
    internal private(set) var viewportKey: String = "table-viewport"
    internal private(set) var viewportSelector: String = "table/table-viewport"
    internal private(set) var scrollBarViewportSelector: String = "table/table-viewport-scroll-area/table-viewport"
    public var multi: Bool = false
    public private(set) var sortColumn: String?
    public private(set) var sortDir: SortDir = .ascending
    private var explicitWidths = TableColumnWidths()
    private var measuredWidths = TableColumnWidths()
    private var hiddenKeys: Set<KitSourceKey> = []
    internal var order: [String] = []
    internal var reorder: Grip<ColumnLift> = .idle
    internal var suppressNextSortClick: Bool = false
    internal var columns = ColumnWindow()

    /// Swift dictionary projection. Use `columnWidth` and `setColumnWidth` for byte-exact column IDs.
    public var widths: [String: Float] {
        get { explicitWidths.dictionary }
        set { explicitWidths.dictionary = newValue }
        _modify { yield &explicitWidths.dictionary }
    }
    /// Most recently measured widths, with one entry per Swift dictionary key.
    public var laidOut: [String: Float] {
        get { measuredWidths.dictionary }
        set { measuredWidths.dictionary = newValue }
        _modify { yield &measuredWidths.dictionary }
    }
    public var resize: Grip<ColumnDrag> = .idle
    // Preserve the public left-hand grip. Its adjacent column shares the same drag.
    internal var resizeRight: ColumnDrag?
    internal var resizeMoved = false
    internal var headerWidth: Float = 0
    /// The Swift Set projection contains one representative of equivalent spellings.
    public private(set) var selected: Set<String> = []
    private var selectionVariants: [String: Set<KitSourceKey>] = [:]
    private var variantCount: Int = 0
    public private(set) var cursor: String?
    public private(set) var anchor: String?
    private var cursorHint: Int = 0
    private var anchorHint: Int = 0
    public var viewport: Float = 0.0
    public var rowHeight: Float = 28.0
    public var trackedScrollY: Float = 0.0
    fileprivate let scrollSync = TableScrollSync()

    public init(key: String = "table", multi: Bool = false) {
        self.key = key
        let vp = "\(key)-viewport"
        self.viewportKey = vp
        self.viewportSelector = "\(key)/\(vp)"
        self.scrollBarViewportSelector = "\(key)/\(vp)-scroll-area/\(vp)"
        self.multi = multi
    }

    public func key(_ k: String) -> TableState {
        var copy = self
        copy.key = k
        return copy
    }

    public func multiSelect(_ on: Bool) -> TableState {
        var copy = self
        copy.multi = on
        return copy
    }

    public var sort: (String, SortDir)? {
        sortColumn.map { ($0, sortDir) }
    }

    public mutating func setSort(_ column: String, _ dir: SortDir) {
        sortColumn = column
        sortDir = dir
    }

    public mutating func clearSort() {
        sortColumn = nil
    }

    public func nextSort(_ column: String) -> SortDir {
        RuneKit.nextSort(current: sort, column: column)
    }

    internal func isSortColumn(_ column: String) -> Bool {
        guard let sortColumn else { return false }
        return KitSourceKey.equalBytes(sortColumn, column)
    }

    internal mutating func sortClick(_ column: String) -> SortDir {
        let dir = nextSort(column)
        setSort(column, dir)
        return dir
    }

    public func columnWidth(_ column: String) -> Float? {
        columnWidth(KitSourceKey(column))
    }

    internal func columnWidth(_ column: KitSourceKey) -> Float? { explicitWidths[column] }

    public mutating func setColumnWidth(_ column: String, _ w: Float) {
        explicitWidths.updateValue(w, forKey: KitSourceKey(column))
    }

    public mutating func resetColumnWidth(_ column: String) {
        explicitWidths.removeValue(forKey: KitSourceKey(column))
    }

    /// Hides `column` from the table's header, rows, and wide scroll width while preserving any
    /// resized width in `columnWidth` (`TableState::hide_column`).
    public mutating func hideColumn(_ column: String) {
        hiddenKeys.insert(KitSourceKey(column))
    }

    /// Shows a previously hidden `column`, restoring any resized width it had before hiding (`TableState::show_column`).
    public mutating func showColumn(_ column: String) {
        hiddenKeys.remove(KitSourceKey(column))
    }

    /// Sets whether `column` is hidden (`true`) or visible (`false`), preserving any resized width (`TableState::set_column_hidden`).
    public mutating func setColumnHidden(_ column: String, _ hidden: Bool) {
        if hidden {
            hideColumn(column)
        } else {
            showColumn(column)
        }
    }

    /// Whether `column` is currently hidden (`TableState::is_column_hidden`).
    public func isColumnHidden(_ column: String) -> Bool {
        hiddenKeys.contains(KitSourceKey(column))
    }

    /// Set projection of the selection. `exactSelectedIDs` retains every authored spelling.
    public var selectedIDs: Set<String> { selected }
    /// Every selected ID in unspecified order, including distinct UTF-8 spellings.
    public var exactSelectedIDs: [String] {
        var ids = Array(selected)
        ids.reserveCapacity(selectedCount)
        for variants in selectionVariants.values {
            ids.append(contentsOf: variants.map(\.source))
        }
        return ids
    }
    public var selectedCount: Int { selected.count + variantCount }

    internal mutating func recordColumnWidth(_ width: Float, for id: KitSourceKey) -> Float? {
        measuredWidths.updateValue(width, forKey: id)
    }

    internal func measuredColumnWidth(_ id: KitSourceKey) -> Float? { measuredWidths[id] }

    internal mutating func reportColumnWidth(_ id: KitSourceKey, width: Float, liveOnly: Bool, tx: inout Tx) {
        if recordColumnWidth(width, for: id) == width {
            tx.liveOnly()
        } else if liveOnly {
            tx.liveOnly()
        }
    }

    /// Plain Left/Right sideways scroll for an overflowing `scrollWide` table
    /// (`TableState::handle_horizontal_key`, upstream `21eaf61c6`).
    internal func handleHorizontalKey(_ ev: KeyEvent, viewportPath: String, totalWidth: Float, tx: inout Tx) -> Bool {
        columns.stepHorizontalKey(ev, viewportPath: viewportPath, totalWidth: totalWidth, tx: &tx)
    }

    internal mutating func updateViewport(x: Float, width: Float, height: Float, rowHeight: Float, tx: inout Tx) {
        columns.setViewportBounds(x: x, width: width)
        if viewport == height && self.rowHeight == rowHeight {
            tx.liveOnly()
        }
        viewport = height
        self.rowHeight = rowHeight
    }

    internal mutating func updateScrollX(contentX: Float, band: ColumnBandParams, tx: inout Tx) {
        columns.observeContentX(contentX, band: band, tx: &tx)
    }

    internal mutating func updateScrollXOffset(_ rawScrollX: Float, band: ColumnBandParams, tx: inout Tx) {
        columns.observeScrollX(rawScrollX, band: band, tx: &tx)
    }

    internal mutating func setFocusedColumn(_ id: String, within: Bool, inBaseWindow: Bool, tx: inout Tx) {
        columns.setFocusedColumn(id, within: within, inBaseWindow: inBaseWindow, tx: &tx)
    }

    internal var resizingColumn: String? {
        guard let id = resize.data?.id, !id.isEmpty else { return nil }
        return id
    }

    public func isSelected(_ id: String) -> Bool {
        guard let i = selected.firstIndex(of: id) else { return false }
        if KitSourceKey.equalBytes(selected[i], id) { return true }
        return selectionVariants[id]?.contains(KitSourceKey(id)) == true
    }

    public mutating func select(_ id: String) {
        selected = [id]
        selectionVariants.removeAll()
        variantCount = 0
        cursor = id
        anchor = id
    }

    public mutating func clearSelection() {
        selected.removeAll(keepingCapacity: true)
        selectionVariants.removeAll(keepingCapacity: true)
        variantCount = 0
    }

    private mutating func addSelection(_ id: String) {
        let (inserted, representative) = selected.insert(id)
        guard !inserted, !KitSourceKey.equalBytes(representative, id) else { return }
        if selectionVariants[id, default: []].insert(KitSourceKey(id)).inserted { variantCount += 1 }
    }

    private mutating func selectRows(_ rows: ClosedRange<Int>, idAt: (Int) -> String) {
        clearSelection()
        selected.reserveCapacity(rows.count)
        for row in rows { addSelection(idAt(row)) }
    }

    private mutating func toggleSelection(_ id: String) {
        guard let i = selected.firstIndex(of: id) else {
            selected.insert(id)
            return
        }
        if KitSourceKey.equalBytes(selected[i], id) {
            selected.remove(at: i)
            if let replacement = selectionVariants[id]?.popFirst() {
                selected.insert(replacement.source)
                variantCount -= 1
            }
        } else {
            let key = KitSourceKey(id)
            if selectionVariants[id]?.remove(key) != nil {
                variantCount -= 1
            } else {
                selectionVariants[id, default: []].insert(key)
                variantCount += 1
            }
        }
        if selectionVariants[id]?.isEmpty == true { selectionVariants[id] = nil }
    }

    /// Selects the row and asks this table's virtual list to reveal its stable ID.
    public mutating func reveal(_ id: String, rowIndex: Int? = nil, tx: inout Tx) {
        select(id)
        if let rowIndex {
            cursorHint = rowIndex
            anchorHint = rowIndex
            trackReveal(rowIndex)
        }
        tx.scrollIntoViewIn(key, id)
    }

    public mutating func reveal(_ id: String, len: Int, idAt: (Int) -> String, tx: inout Tx) {
        reveal(id, rowIndex: findAt(id, hint: cursorHint, len: len, idAt: idAt), tx: &tx)
    }

    private func findAt(_ id: String, hint: Int, len: Int, idAt: (Int) -> String) -> Int? {
        if hint >= 0 && hint < len && KitSourceKey.equalBytes(idAt(hint), id) {
            return hint
        }
        return (0..<len).first { KitSourceKey.equalBytes(idAt($0), id) }
    }

    internal mutating func cursorRow(len: Int, idAt: (Int) -> String) -> Int? {
        guard let c = cursor else { return nil }
        guard let found = findAt(c, hint: cursorHint, len: len, idAt: idAt) else { return nil }
        cursorHint = found
        return found
    }

    private mutating func anchorRow(len: Int, idAt: (Int) -> String) -> Int? {
        guard let a = anchor else { return nil }
        guard let found = findAt(a, hint: anchorHint, len: len, idAt: idAt) else { return nil }
        anchorHint = found
        return found
    }

    mutating func click(row i: Int, len: Int, mods: Mods, idAt: (Int) -> String) {
        guard i >= 0 && i < len else { return }
        let id = idAt(i)
        if multi && mods.shift {
            extend(to: i, len: len, idAt: idAt)
            return
        }
        cursorHint = i
        anchorHint = i
        if multi && mods.primaryCommand {
            toggleSelection(id)
            cursor = id
            anchor = id
            return
        }
        select(id)
    }

    private mutating func extend(to i: Int, len: Int, idAt: (Int) -> String) {
        let aIdx: Int
        if let existing = anchorRow(len: len, idAt: idAt) {
            aIdx = existing
        } else {
            anchor = idAt(i)
            anchorHint = i
            aIdx = i
        }
        let lo = min(aIdx, i)
        let hi = max(aIdx, i)
        selectRows(lo...hi, idAt: idAt)
        cursor = idAt(i)
        cursorHint = i
    }

    private mutating func trackReveal(_ row: Int) {
        let rh = max(1.0, rowHeight)
        let vp = viewport > 0 ? viewport : 270.0
        if !scrollSync.pendingTarget {
            trackedScrollY = scrollSync.cxScrollY
        }
        let prevY = trackedScrollY
        let rowTop = Float(row) * rh
        let rowBot = rowTop + rh
        if rowTop < trackedScrollY {
            trackedScrollY = rowTop
        } else if rowBot > trackedScrollY + vp {
            trackedScrollY = max(0.0, rowBot - vp)
        }
        if abs(trackedScrollY - prevY) > 1e-4 {
            scrollSync.pendingTarget = true
        }
    }

    mutating func handleKey(_ ev: KeyEvent, len: Int, idAt: (Int) -> String, tx: inout Tx, keyRepeat: Bool = false) -> TableKeyOutcome {
        let m = ev.mods
        if len == 0 {
            return .ignored
        }
        if multi && m.primaryAlone && (m.primaryCommand || ev.key == .command("a")) && ev.isCommand("a") {
            selectRows(0...(len - 1), idAt: idAt)
            return .handled
        }
        if m.cmd || m.ctrl || m.alt || m.logo {
            return .ignored
        }

        let at = cursorRow(len: len, idAt: idAt)
        let page = max(1, Int((viewport / max(1.0, rowHeight)).rounded(.down)) - 1)

        let target: Int
        switch ev.key {
        case .arrowUp:
            target = at.map { max(0, $0 - 1) } ?? (len - 1)
        case .arrowDown:
            target = at.map { min(len - 1, $0 + 1) } ?? 0
        case .home:
            target = 0
        case .end:
            target = len - 1
        case .pageUp:
            target = at.map { max(0, $0 - page) } ?? 0
        case .pageDown:
            target = at.map { min(len - 1, $0 + page) } ?? (len - 1)
        case .enter:
            guard let r = at else { return .ignored }
            return keyRepeat ? .handled : .open(r)
        case .escape where multi && selectedCount > 1:
            if let r = at {
                cursorHint = r
                anchorHint = r
                select(idAt(r))
            } else {
                clearSelection()
            }
            return .handled
        default:
            return .ignored
        }

        let before = cursor
        let targetID = idAt(target)
        if m.shift && multi {
            extend(to: target, len: len, idAt: idAt)
        } else {
            cursorHint = target
            anchorHint = target
            select(targetID)
        }
        trackReveal(target)
        tx.scrollIntoViewIn(key, targetID)
        if let before, KitSourceKey.equalBytes(before, targetID) { return .handled }
        return .moved
    }

    /// Computes resolved column widths given the container width.
    public func resolvedColumnWidths(columns: [TableCol], totalWidth: Float) -> [Float] {
        var result = Array(repeating: Float(0), count: columns.count)
        var fixedSum: Float = 0
        var flexSum: Float = 0

        for (i, c) in columns.enumerated() {
            if let w = explicitWidths[c.sourceKey] {
                let cw = c.clamp(w)
                result[i] = cw
                fixedSum += cw
            } else {
                switch c.width {
                case .fixed(let w):
                    let cw = c.clamp(w)
                    result[i] = cw
                    fixedSum += cw
                case .flex(let weight):
                    flexSum += max(0, weight)
                }
            }
        }

        let remaining = max(0, totalWidth - fixedSum)
        if flexSum > 0 {
            for (i, c) in columns.enumerated() where explicitWidths[c.sourceKey] == nil {
                if case .flex(let weight) = c.width {
                    let share = remaining * (max(0, weight) / flexSum)
                    result[i] = c.clamp(share)
                }
            }
        }
        return result
    }
}

/// Visual metrics and colours for `TableView` (`rune_kit::table::TableStyle`).
public struct TableStyle: Sendable, Equatable {
    public var rowHeight: Float
    public var headerHeight: Float
    public var cellPad: Float
    public var font: TextStyle
    public var mono: TextStyle
    public var headerFont: TextStyle
    public var text: Color
    public var muted: Color
    public var headerText: Color
    public var rule: Color
    public var selected: Color
    public var stripe: Color

    public static func fromKit(_ k: Kit) -> TableStyle {
        let c = k.c
        return TableStyle(
            rowHeight: k.textSize(28),
            headerHeight: k.textSize(30),
            cellPad: 10.0,
            font: k.ty.textSmall,
            mono: k.ty.mono.features("'tnum' 1"),
            headerFont: k.ty.textSmallMedium,
            text: c.textBase,
            muted: c.textMuted,
            headerText: c.textMuted,
            rule: c.borderWeak,
            selected: k.alpha(c.textAccent, k.dark ? 0.24 : 0.2),
            stripe: k.alpha(c.textBase, k.dark ? 0.035 : 0.03)
        )
    }
}

private enum TableScrollBarMode {
    case none
    case kit
    case styled(KitScrollBarStyle)
}

private extension TableScrollBarMode {
    /// The resolved bar style (`TableScrollBar` -> `Option<ScrollBarStyle>` in `TableCore::build`).
    func barStyle(_ k: Kit) -> KitScrollBarStyle? {
        switch self {
        case .none: return nil
        case .kit: return .fromKit(k)
        case .styled(let s): return s
        }
    }
}

/// Virtualised data table with sticky header, sortable/resizable/reorderable columns,
/// frozen/virtual columns, row selection, and keyboard navigation (`rune_kit::table::Table`).
public struct TableView<State> {
    private let get: (State) -> TableState
    private let update: (inout State, (inout TableState) -> Void) -> Void
    private let len: (State) -> Int
    private let rowID: (State, Int) -> String
    private var columns: [TableCol] = []
    private var cellBuilder: ((State, Int, String) -> TableCell<State>)?
    private var customHeaders: [KitSourceKey: El<State>] = [:]
    private var headerCellBuilder: ((State, String, Kit) -> El<State>?)?
    private var heights: ((State, Int) -> Float?)?
    private var heightVersion: Int?
    private var autoHeight: Bool = false
    private var nesting: ((State, Int) -> TableRowNesting)?
    private var treeColumnID: String?
    private var treeIndentWidth: Float = 14
    private var onToggleHandler: ((inout State, String, Bool, inout Tx) -> Void)?
    private var rowBuilder: ((State, Int, El<State>) -> El<State>)?
    private var onSortHandler: ((inout State, String, SortDir, inout Tx) -> Void)?
    private var onSelectHandler: ((inout State, String, inout Tx) -> Void)?
    private var onOpenHandler: ((inout State, String, inout Tx) -> Void)?
    private var onHeaderSecondaryPressHandler: ((inout State, String, PointerPress, inout Tx) -> Void)?
    private var onColumnFitHandler: ((inout State, String, inout Tx) -> Void)?
    private var onReorderHandler: ((inout State, Int, Int, inout Tx) -> Void)?
    private var isZebra: Bool = false
    private var isStickBottom: Bool = false
    private var isCursorOutline: Bool = true
    private var isPairedResize = true
    private var isScrollWide: Bool = false
    private var isVirtualColumns: Bool = false
    private var frozenColumnCount: Int = 0
    private var virtualOverscanSpec: (overscan: Float, edge: Float)?
    private var scrollBarMode: TableScrollBarMode = .none
    private var isSelectableCells: Bool = false
    private var styleOverride: TableStyle?
    private var a11yName: String?

    public init(
        _ keyPath: WritableKeyPath<State, TableState>,
        len: @escaping (State) -> Int,
        rowID: @escaping (State, Int) -> String
    ) {
        self.get = { $0[keyPath: keyPath] }
        self.update = { s, body in body(&s[keyPath: keyPath]) }
        self.len = len
        self.rowID = rowID
    }

    public init(
        get: @escaping (State) -> TableState,
        update: @escaping (inout State, (inout TableState) -> Void) -> Void,
        len: @escaping (State) -> Int,
        rowID: @escaping (State, Int) -> String
    ) {
        self.get = get
        self.update = update
        self.len = len
        self.rowID = rowID
    }

    /// Trade width between adjacent resizable columns. Pass false to make
    /// every divider control just its left column, as in earlier Swift releases.
    public func pairedResize(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.isPairedResize = enabled
        return copy
    }

    public func column(_ c: TableCol) -> TableView<State> {
        var copy = self
        copy.columns.append(c)
        return copy
    }

    /// A nil result keeps the default title and sort glyph. The callback
    /// runs only for columns in the current viewport or its pinned band.
    public func headerCell(_ render: @escaping (State, String, Kit) -> El<State>?) -> Self {
        var copy = self
        copy.headerCellBuilder = render
        return copy
    }

    /// Explicit content for this column takes precedence over a header builder.
    public func headerEl(_ column: String, _ element: El<State>) -> Self {
        var copy = self
        copy.customHeaders[KitSourceKey(column)] = element
        return copy
    }

    /// A nil or nonfinite value leaves this row's height to layout.
    public func virtualRowHeights(_ provider: @escaping (State, Int) -> Float?) -> Self {
        var copy = self
        copy.heights = provider
        return copy
    }

    public func virtualRowHeightsVersion<H: Hashable>(_ version: H) -> Self {
        var copy = self
        copy.heightVersion = version.hashValue
        return copy
    }

    /// Measure content and use supplied heights as minimums.
    public func autoRowHeight(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.autoHeight = enabled
        return copy
    }

    /// The app supplies the flattened visible rows and their disclosure state.
    public func rowNesting(_ provider: @escaping (State, Int) -> TableRowNesting) -> Self {
        var copy = self
        copy.nesting = provider
        return copy
    }

    public func treeColumn(_ id: String) -> Self {
        var copy = self
        copy.treeColumnID = id
        return copy
    }

    public func treeIndent(_ points: Float) -> Self {
        var copy = self
        if points.isFinite { copy.treeIndentWidth = max(0, points) }
        return copy
    }

    public func onToggle(_ handler: @escaping (inout State, String, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onToggleHandler = handler
        return copy
    }

    public func cell(_ f: @escaping (State, Int, String) -> TableCell<State>) -> TableView<State> {
        var copy = self
        copy.cellBuilder = f
        return copy
    }

    /// Customise each mounted row element after the table has added its striping, selection,
    /// hover, cursor outline, and click/double-click handlers (`Table::row`).
    public func row(_ f: @escaping (State, Int, El<State>) -> El<State>) -> TableView<State> {
        var copy = self
        copy.rowBuilder = f
        return copy
    }

    public func onSort(_ f: @escaping (inout State, String, SortDir, inout Tx) -> Void) -> TableView<State> {
        var copy = self
        copy.onSortHandler = f
        return copy
    }

    public func onSelect(_ f: @escaping (inout State, String, inout Tx) -> Void) -> TableView<State> {
        var copy = self
        copy.onSelectHandler = f
        return copy
    }

    public func onOpen(_ f: @escaping (inout State, String, inout Tx) -> Void) -> TableView<State> {
        var copy = self
        copy.onOpenHandler = f
        return copy
    }

    /// A column header received a secondary press (`Table::on_header_secondary_press`).
    public func onHeaderSecondaryPress(
        _ f: @escaping (inout State, String, PointerPress, inout Tx) -> Void
    ) -> TableView<State> {
        var copy = self
        copy.onHeaderSecondaryPressHandler = f
        return copy
    }

    /// A resizable column header's right edge was double-clicked (`Table::on_column_fit`).
    public func onColumnFit(
        _ f: @escaping (inout State, String, inout Tx) -> Void
    ) -> TableView<State> {
        var copy = self
        copy.onColumnFitHandler = f
        return copy
    }

    /// Dragging a header sideways moved its column (`Table::on_reorder`).
    public func onReorder(
        _ f: @escaping (inout State, Int, Int, inout Tx) -> Void
    ) -> TableView<State> {
        var copy = self
        copy.onReorderHandler = f
        return copy
    }

    public func zebra(_ on: Bool) -> TableView<State> {
        var copy = self
        copy.isZebra = on
        return copy
    }

    /// Keep the bottom of the table in view as rows are appended while scrolled to the end (`Table::stick_bottom`).
    public func stickBottom(_ on: Bool) -> TableView<State> {
        var copy = self
        copy.isStickBottom = on
        return copy
    }

    /// Draw the 1 pt inset focus outline around the cursor row in multi-select mode (`Table::cursor_outline`).
    public func cursorOutline(_ on: Bool) -> TableView<State> {
        var copy = self
        copy.isCursorOutline = on
        return copy
    }

    /// Scroll the header and rows sideways together when visible columns exceed the viewport width (`Table::scroll_wide`).
    public func scrollWide(_ on: Bool) -> TableView<State> {
        var copy = self
        copy.isScrollWide = on
        return copy
    }

    /// Window non-frozen columns horizontally inside `scrollWide(true)` (`Table::virtual_columns`).
    public func virtualColumns(_ on: Bool) -> TableView<State> {
        var copy = self
        copy.isVirtualColumns = on
        return copy
    }

    /// Keep the first `count` visible columns pinned to the left edge inside `scrollWide(true)` (`Table::frozen_columns`).
    public func frozenColumns(_ count: Int) -> TableView<State> {
        var copy = self
        copy.frozenColumnCount = max(0, count)
        return copy
    }

    /// Forwards `El.virtualOverscan` to the table's internal `virtualRows` list (`Table::virtual_overscan`).
    public func virtualOverscan(_ overscan: Float, _ edge: Float = 0.0) -> TableView<State> {
        var copy = self
        if overscan.isFinite && edge.isFinite {
            copy.virtualOverscanSpec = (overscan, edge)
        }
        return copy
    }

    /// Draws kit scroll bars on the table's internal viewport using `KitScrollBarStyle.fromKit`
    /// when `enabled` is true, following the system scroll-bar preference. With `scrollWide(true)`,
    /// attaches both vertical (offset below the sticky header) and horizontal bars; otherwise
    /// attaches a vertical bar only. Off by default (`Table::scroll_bar`, upstream `21eaf61c6`).
    public func scrollBar(_ enabled: Bool = true) -> TableView<State> {
        var copy = self
        copy.scrollBarMode = enabled ? .kit : .none
        return copy
    }

    /// Draws scroll bars on the table's internal viewport in `style`. With `scrollWide(true)`, the
    /// vertical bar uses `style` (offset below the sticky header when `topOffset` is 0) and the
    /// horizontal bar uses `style.horizontal()` (`Table::scroll_bar_styled`).
    public func scrollBarStyled(_ style: KitScrollBarStyle) -> TableView<State> {
        var copy = self
        copy.scrollBarMode = .styled(style)
        return copy
    }

    /// Makes `TableCell.text` cells selectable inside one `selectionGroup` (off by default):
    /// dragging selects part of a cell or across cells and Cmd/Ctrl+C copies it, while plain
    /// clicks still select rows (`Table::selectable_cells`, upstream `21eaf61c6`).
    public func selectableCells(_ on: Bool) -> TableView<State> {
        var copy = self
        copy.isSelectableCells = on
        return copy
    }

    public func style(_ s: TableStyle) -> TableView<State> {
        var copy = self
        copy.styleOverride = s
        return copy
    }

    public func name(_ n: String) -> TableView<State> {
        var copy = self
        copy.a11yName = n
        return copy
    }

    /// The columns the table shows, in order, without hidden ones (`Table::visible_columns`).
    public func visibleColumns(_ s: State) -> [TableCol] {
        get(s).visibleColumns(columns)
    }

    /// Only the header row, with sorting, resizing, reordering and header hooks,
    /// to put over rows the app draws itself (`Table::header`).
    public func header(_ s: State, kit k: Kit, width availableWidth: Float? = nil) -> El<State> {
        let style = styleOverride ?? TableStyle.fromKit(k)
        let st = get(s)
        let layout = TableRenderLayout(declared: columns, state: st)
        let plan = ColumnPlan.all(layout.columns, gridCoords: isVirtualColumns || frozenColumnCount > 0)
        let resolvedWidths = availableWidth.map { st.resolvedColumnWidths(columns: layout.columns, totalWidth: $0) }
        return TableRender.buildHeaderRow(
            kit: k,
            state: st,
            layout: layout,
            plan: plan,
            resolvedWidths: resolvedWidths,
            style: style,
            bindings: headerBindings(),
            customHeader: { customHeaders[KitSourceKey($0)] ?? headerCellBuilder?(s, $0, k) }
        )
    }

    private func headerBindings() -> TableHeaderBindings<State> {
        TableHeaderBindings(
            pairedResize: isPairedResize,
            update: update,
            onSort: onSortHandler,
            onHeaderSecondaryPress: onHeaderSecondaryPressHandler,
            onColumnFit: onColumnFitHandler,
            onReorder: onReorderHandler
        )
    }

    public func build(_ s: State, cx: Cx<State>? = nil, kit k: Kit, width availableWidth: Float? = nil) -> El<State> {
        let style = styleOverride ?? TableStyle.fromKit(k)
        let st = get(s)
        let count = len(s)
        let tableKey = st.key
        let viewportKey = st.viewportKey

        let layout = TableRenderLayout(declared: columns, state: st)
        let resolvedWidths = availableWidth.map { st.resolvedColumnWidths(columns: layout.columns, totalWidth: $0) }

        let barStyle = scrollBarMode.barStyle(k)
        let viewportPath = barStyle != nil ? st.scrollBarViewportSelector : st.viewportSelector
        let viewW: Float
        if isScrollWide {
            let selector = viewportPath
            let measuredW: Float? = if let cx {
                cx.layoutWith(selector, token: "RuneKit.Table.viewportWidth") { $0[2] }
            } else {
                Rune.layoutWith(selector) { $0[2] }
            }
            viewW = measuredW ?? availableWidth ?? 0.0
        } else {
            viewW = 0.0
        }

        let pinned: [Int] = (isScrollWide && isVirtualColumns)
            ? ColumnWindowMath.pinnedIndices(state: st, columns: layout.columns)
            : []

        let plan = ColumnPlan.compute(
            columns: layout.columns,
            sizes: layout.sizes,
            scrollWide: isScrollWide,
            virtualColumns: isVirtualColumns,
            frozenColumns: frozenColumnCount,
            viewW: viewW,
            anchorX: st.columns.anchorX,
            pinned: pinned
        )

        let header = TableRender.buildHeaderRow(
            kit: k,
            state: st,
            layout: layout,
            plan: plan,
            resolvedWidths: resolvedWidths,
            style: style,
            bindings: headerBindings(),
            customHeader: { customHeaders[KitSourceKey($0)] ?? headerCellBuilder?(s, $0, k) }
        )

        let rowSpec = TableRowSpec(
            cols: layout.columns,
            sizes: layout.sizes,
            plan: plan,
            style: style,
            bg: k.c.bgBase,
            zebra: isZebra,
            cursorOutline: isCursorOutline,
            selectableCells: isSelectableCells,
            selection: k.selection(),
            focus: k.c.borderFocus,
            hoverMotion: k.motion.hover
        )

        let getFn = get
        let upd = update
        let countFn = len
        let idFn = rowID
        let cellFn = cellBuilder
        let rowHook = rowBuilder
        let selHandler = onSelectHandler
        let openHandler = onOpenHandler

        let tree = nesting.map { rowNesting in
            TableTreeBindings(
                get: getFn, update: upd, count: countFn, id: idFn, nesting: rowNesting,
                select: selHandler, toggle: onToggleHandler,
                visuals: TableTreeVisuals(kit: k, columns: layout.columns, column: treeColumnID, indent: treeIndentWidth)
            )
        }
        let heights = self.heights, autoHeight = self.autoHeight
        let buildRow: (State, Int) -> El<State> = { s, i in
            let id = idFn(s, i)
            let rowState = getFn(s)
            var r = TableRender.buildRowEl(
                state: rowState,
                id: id,
                index: i,
                count: count,
                spec: rowSpec,
                height: .resolve(heights.map { $0(s, i) }, auto: autoHeight, fallback: style.rowHeight),
                tree: tree?.row(s, i),
                cell: { colId in cellFn?(s, i, colId) ?? .text("") },
                bindFocus: { el, colId, inBase in
                    el.onFocusWithinChange { state, within, tx in
                        upd(&state) { st in
                            st.setFocusedColumn(colId, within: within, inBaseWindow: inBase, tx: &tx)
                        }
                    }
                }
            )

            r = r.onPress { state, tx in
                tx.focus(tableKey)
                let n = countFn(state)
                guard i < n else { return }
                let clickedId = idFn(state, i)
                let snapshot = state
                upd(&state) { st in
                    st.click(row: i, len: n, mods: tx.mods) { idFn(snapshot, $0) }
                }
                selHandler?(&state, clickedId, &tx)
            }
            .focusable(false)

            if let openHandler {
                r = r.onDoublePress { state, tx in
                    guard i < countFn(state) else { return }
                    let openedId = idFn(state, i)
                    openHandler(&state, openedId, &tx)
                }
            }

            if let rowHook {
                r = rowHook(s, i, r)
            }
            return r
        }

        var rowsCol: El<State> = col()
            .key("\(tableKey)-rows", byteExact: true)
            .wFull()
            .shrink(0)
            .growth(.default)
            .selectionGroup(isSelectableCells)
            .virtualRows(
                count: count,
                estimatedRowHeight: style.rowHeight,
                byteExactKeys: true,
                key: rowID,
                build: buildRow
            )
        if let heights {
            rowsCol = rowsCol.virtualRowHeights(heights)
            if let heightVersion { rowsCol = rowsCol.virtualRowHeightsVersion(heightVersion) }
        }
        if let (overscan, edge) = virtualOverscanSpec {
            rowsCol = rowsCol.virtualOverscan(overscan, edge)
        }

        var rootEl: El<State> = ariaTable(
            col().key(tableKey, byteExact: true), role: tree == nil ? .grid : .treeGrid, label: a11yName,
            rowCount: plan.gridCoords ? count : nil, colCount: plan.gridCoords ? layout.columns.count : nil
        )
        .focusable(true)
        .wFull()
        .clipSoft(0)

        if let cur = st.cursor {
            rootEl = rootEl.activeDescendant(cur)
        }

        let wideScroll: (viewportPath: String, totalWidth: Float)? = isScrollWide ? (viewportPath, plan.totalWidth) : nil
        rootEl = rootEl.onKey { state, ev, tx in
            if let tree, tree.handleKey(&state, ev, &tx) { return true }
            if let (vp, totalW) = wideScroll,
               getFn(state).handleHorizontalKey(ev, viewportPath: vp, totalWidth: totalW, tx: &tx) {
                return true
            }
            let n = countFn(state)
            var movedID: String?
            var openRow: Int?
            var handled = false
            let snapshot = state
            upd(&state) { st in
                let repeating = tx.keyRepeat()
                let outcome = st.handleKey(ev, len: n, idAt: { idFn(snapshot, $0) }, tx: &tx, keyRepeat: repeating)
                switch outcome {
                case .ignored:
                    handled = false
                case .handled:
                    handled = true
                case .moved:
                    movedID = st.cursor
                    handled = true
                case .open(let r):
                    openRow = r
                    handled = true
                }
            }
            if let movedID {
                selHandler?(&state, movedID, &tx)
            }
            if let openRow, openRow < countFn(state) {
                let id = idFn(state, openRow)
                openHandler?(&state, id, &tx)
            }
            return handled
        }

        let scrollSync = st.scrollSync
        if isScrollWide {
            let liveX = st.columns.liveX
            let stickyHeader = header.bg(k.c.bgBase).stickyTop(0.0)
            let contentW = max(plan.totalWidth, viewW)
            let content: El<State> = (contentW > 0.0 ? col().key("content").w(contentW) : col().key("content").wFull())
                .child(stickyHeader)
                .child(rowsCol)

            var viewport: El<State> = col()
                .key(viewportKey, byteExact: true)
                .wFull()
                .grow(1.0)
                .minH(0.0)
                .scroll(ScrollSpec(stickBottom: isStickBottom))
                .scrollXY()
                .onLayoutTx { state, rect, tx in
                    upd(&state) { st in
                        st.updateViewport(
                            x: rect[0],
                            width: rect[2],
                            height: max(0.0, rect[3] - style.headerHeight),
                            rowHeight: style.rowHeight,
                            tx: &tx
                        )
                    }
                }
                .chainScrollOffset { pos in
                    scrollSync.cxScrollY = pos.offset.y
                    scrollSync.pendingTarget = false
                    liveX.set(offset: pos.offset.x, max: pos.max.x)
                }
                .child(content)

            if let band = plan.band {
                viewport = viewport.onScroll { state, pos, tx in
                    upd(&state) { st in
                        st.updateScrollXOffset(pos.offset.x, band: band, tx: &tx)
                    }
                }
            }

            if let bar = barStyle {
                // The vertical track starts below the sticky header unless the app chose an offset.
                let v = bar.topOffset == 0.0 ? bar.trackOffset(top: style.headerHeight, end: bar.endOffset) : bar
                viewport = viewport.scrollBarsXYStyled(
                    vertical: v,
                    horizontal: bar.horizontal(),
                    viewportKey: viewportKey
                )
            }

            return rootEl.child(viewport)
        } else {
            var viewport: El<State> = col()
                .key(viewportKey, byteExact: true)
                .wFull()
                .grow(1.0)
                .minH(0.0)
                .scroll(ScrollSpec(stickBottom: isStickBottom))
                .onLayoutTx { state, rect, tx in
                    upd(&state) { st in
                        st.updateViewport(
                            x: rect[0],
                            width: rect[2],
                            height: rect[3],
                            rowHeight: style.rowHeight,
                            tx: &tx
                        )
                    }
                }
                .chainScrollOffset { pos in
                    scrollSync.cxScrollY = pos.offset.y
                    scrollSync.pendingTarget = false
                }
                .child(rowsCol)

            if let bar = barStyle {
                viewport = viewport.scrollBarStyled(bar, viewportKey: viewportKey)
            }

            return rootEl.child(header).child(viewport)
        }
    }
}
