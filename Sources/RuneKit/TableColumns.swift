import Foundation
import Rune
import RuneMotion

// MARK: - Column Order & Header Drag Reordering (`containers/table/order.rs`)

/// A header held by a press: still a press inside the slop (a click that sorts), then a drag
/// that carries the column from its place `from` among the visible columns, `dx` points sideways
/// from where it was pressed (`table::order::ColumnLift`).
internal enum ColumnLift: Sendable, Equatable {
    case pressed(index: Int)
    case dragging(from: Int, dx: Float)
}

/// What a header's drag reports to `TableState.reorderStep` (`table::order::ColumnDragEvent`).
internal struct ColumnDragEvent: Sendable, Equatable {
    var phase: DragPhase
    var at: Vec2
    var dx: Float
    var cancelled: Bool
}

extension TableState {
    /// The column order the user chose by dragging headers (or `setColumnOrder` set),
    /// as column ids. Empty while the columns stand in the order the table declares them.
    /// Declared columns missing from it follow the listed ones, in declared order (`TableState::column_order`).
    public var columnOrder: [String] { order }

    /// Sets the column order by id, for example one the app saved. Ids the table doesn't declare
    /// are skipped; declared columns not listed follow, in declared order (`TableState::set_column_order`).
    public mutating func setColumnOrder<S: Sequence>(_ order: S) where S.Element == String {
        self.order = Array(order)
    }

    /// Puts the columns back in their declared order (`TableState::reset_column_order`).
    public mutating func resetColumnOrder() {
        order.removeAll(keepingCapacity: true)
    }

    /// The columns the table shows, in the order it shows them: `columns` (as declared) in
    /// `columnOrder`, without the hidden ones (`TableState::visible_columns`).
    public func visibleColumns(_ columns: [TableCol]) -> [TableCol] {
        var visible = ordered(columns).filter { !isColumnHidden($0.id) }
        normalizeVisibleFlexWeights(&visible)
        return visible
    }

    /// Moves the visible column at `from` to `to` (both places among `visibleColumns`),
    /// as dragging its header does. Hidden columns keep their places relative to their neighbours.
    /// Out of range places change nothing (`TableState::move_column`).
    public mutating func moveColumn(_ columns: [TableCol], from: Int, to: Int) {
        let visible = visibleColumns(columns).map(\.id)
        guard let moved = reorderVisibleColumns(allOrdered: ordered(columns).map(\.id),
                                                visible: visible, from: from, to: to) else { return }
        order = moved
    }

    /// The width `column`'s header was last laid out at, in points: what a flex column
    /// resolved to. `nil` before the header first lays out (`TableState::laid_out_width`).
    public func laidOutWidth(_ column: String) -> Float? {
        measuredColumnWidth(KitSourceKey(column))
    }

    /// Every declared column, hidden ones included, in the current order (`TableState::ordered`).
    internal func ordered(_ columns: [TableCol]) -> [TableCol] {
        let indices = orderedColumnIndices(declaredIDs: columns.map(\.id), order: order)
        var out: [TableCol] = []
        out.reserveCapacity(columns.count)
        // Retain Swift's first declaration for a repeated identifier. Both
        // cells would otherwise occupy the same runtime key path.
        var seen = Set<KitSourceKey>()
        seen.reserveCapacity(columns.count)
        for i in indices where seen.insert(columns[i].sourceKey).inserted { out.append(columns[i]) }
        return out
    }

    /// The header being dragged sideways to move its column (once it left the press slop): its
    /// place among the visible columns, and how far the pointer has gone in points (`TableState::dragged_column`).
    public var draggedColumn: (Int, Float)? {
        guard case .dragging(let from, let dx) = reorder.data else { return nil }
        return (from, dx)
    }

    /// Whether a press on a header holds a column (pressed or dragging).
    internal var holdingColumn: Bool {
        reorder.isHeld
    }

    /// Visible index of the column whose header is currently pressed or being dragged.
    internal var heldColumnIndex: Int? {
        switch reorder.data {
        case .pressed(let index): return index
        case .dragging(let from, _): return from
        case nil: return nil
        }
    }

    /// The pointer moved to `at` while a header is held: `true` when this shows the drag's release
    /// was lost (its header unmounted), and the column drag ended.
    @discardableResult
    internal mutating func columnPointer(_ at: Vec2) -> Bool {
        let dropped = reorder.pointerMoved(to: at) != nil
        if dropped {
            suppressNextSortClick = false
        }
        return dropped
    }

    /// A drag on the header of the visible column at `index`. Returns `(from, to)` once a drop
    /// moved it; the move is already in `columnOrder`.
    internal mutating func reorderDrag(_ columns: [TableCol], index: Int, drag d: Drag) -> (Int, Int)? {
        reorderStep(
            columns,
            index: index,
            event: ColumnDragEvent(phase: d.phase, at: d.window, dx: d.delta.x, cancelled: d.cancelled())
        )
    }

    @discardableResult
    internal mutating func reorderStep(_ columns: [TableCol], index: Int, event d: ColumnDragEvent) -> (Int, Int)? {
        switch d.phase {
        case .down:
            suppressNextSortClick = false
            reorder.press(.pressed(index: index), at: d.at)
            return nil
        case .move:
            guard let current = reorder.moved(to: d.at) else { return nil }
            let next: ColumnLift
            switch current {
            case .pressed(let pressedIndex) where abs(d.dx) > COLUMN_DRAG_SLOP:
                next = .dragging(from: pressedIndex, dx: d.dx)
                suppressNextSortClick = true
            case .dragging(let from, _):
                next = .dragging(from: from, dx: d.dx)
                suppressNextSortClick = true
            case .pressed:
                return nil
            }
            reorder.hold(next)
            return nil
        case .up:
            guard case .dragging(let from, _) = reorder.release() else {
                return nil
            }
            suppressNextSortClick = true
            if d.cancelled {
                return nil
            }
            let visible = visibleColumns(columns)
            let widths: [Float] = visible.map { c in
                laidOutWidth(c.id) ?? ColumnWindowMath.resolvedMinWidth(c, c.resolvedWidth(columnWidth(c.sourceKey)))
            }
            guard from >= 0, from < widths.count else { return nil }
            let to = Self.targetSlot(widths: widths, from: from, dx: d.dx)
            if to == from {
                return nil
            }
            moveColumn(columns, from: from, to: to)
            return (from, to)
        }
    }

    /// Where the column at `from` lands when its header is dropped `dx` points from where it was
    /// pressed: past each neighbour whose middle its own middle crossed (`table::order::target_slot`).
    internal static func targetSlot(widths: [Float], from: Int, dx: Float) -> Int {
        guard from >= 0, from < widths.count else { return 0 }
        return targetColumnSlot(widths: widths, from: from, dx: dx)
    }
}

// MARK: - Horizontal Column Windowing & Frozen Columns (`containers/table/window.rs`)

/// Horizontal step in points for Left/Right keys on a `scrollWide` table, matching Rune's
/// `scroller_key` `LINE` constant and Blink's `kPixelsPerLineStep` (`window.rs::HORIZONTAL_KEY_STEP`).
internal let tableHorizontalKeyStep: Float = 40.0

/// Live `(offsetX, maxX)` of a wide table's viewport from `chainScrollOffset`, shared across
/// `TableState` copies like upstream's `Rc<Cell<(f32, f32)>>` and never read by `build`.
internal final class ColumnLiveX: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: Float = 0.0
    private var maxX: Float = 0.0

    func get() -> (offset: Float, max: Float) {
        lock.lock(); defer { lock.unlock() }
        return (offset, maxX)
    }

    func set(offset: Float, max: Float) {
        lock.lock(); defer { lock.unlock() }
        self.offset = offset
        self.maxX = max
    }
}

/// Horizontal column windowing state owned by `TableState` (`table::window::ColumnWindow`).
internal struct ColumnWindow: Sendable, Equatable {
    /// Assumed viewport width before `viewport` has laid out on frame 0.
    static let initialViewWidth: Float = 1280.0
    /// Overscan added to each side of the horizontal viewport, as a fraction of viewport width.
    static let overscanRatio: Float = 0.5
    /// Minimum horizontal overscan on each side in points.
    static let minOverscan: Float = 200.0
    /// Fraction of overscan used as the edge hysteresis trigger (`margin = overscan * (1 - edgeRatio)`).
    static let edgeRatio: Float = 0.5

    var viewportX: Float = 0.0
    /// Viewport width in window points (updated from `viewport`'s `onLayoutTx`). Never read by `build`.
    var viewportW: Float = 0.0
    /// Live `(offsetX, maxX)` from `viewport`'s scroll offset, updated without view rebuilds.
    let liveX = ColumnLiveX()
    var anchorX: Float = 0.0
    var focusedColumn: String? = nil

    static func == (a: ColumnWindow, b: ColumnWindow) -> Bool {
        a.viewportX == b.viewportX && a.viewportW == b.viewportW && a.anchorX == b.anchorX
            && a.focusedColumn == b.focusedColumn
    }

    mutating func setViewportBounds(x: Float, width: Float) {
        viewportX = x
        viewportW = width
    }

    /// Scrolls a `scrollWide` viewport horizontally on plain Left/Right when its columns exceed
    /// the viewport, respecting RTL direction. Returns `false` when the key is not a plain
    /// horizontal arrow or when the table does not overflow horizontally
    /// (`ColumnWindow::step_horizontal_key`, upstream `21eaf61c6`).
    func stepHorizontalKey(_ ev: KeyEvent, viewportPath: String, totalWidth: Float, tx: inout Tx) -> Bool {
        guard ev.key == .arrowLeft || ev.key == .arrowRight,
              !ev.mods.shift, !ev.mods.cmd, !ev.mods.alt, !ev.mods.ctrl else {
            return false
        }
        let (curX, liveMax) = liveX.get()
        let maxX = liveMax > 0.0 ? liveMax : max(totalWidth - viewportW, 0.0)
        if maxX <= 0.5 {
            return false
        }
        let forward: Bool = switch tx.keyDirection() {
        case .rtl: ev.key == .arrowLeft
        case .ltr, .auto: ev.key == .arrowRight
        }
        let next = forward
            ? min(curX + tableHorizontalKeyStep, maxX)
            : max(curX - tableHorizontalKeyStep, 0.0)
        liveX.set(offset: next, max: maxX)
        tx.scrollToX(viewportPath, next)
        tx.liveOnly()
        return true
    }

    mutating func setFocusedColumn(
        _ id: String,
        within: Bool,
        inBaseWindow: Bool,
        tx: inout Tx
    ) {
        if within {
            let alreadySame = focusedColumn.map { KitSourceKey.equalBytes($0, id) } ?? false
            focusedColumn = id
            if alreadySame || inBaseWindow {
                tx.liveOnly()
            }
        } else if let cur = focusedColumn, KitSourceKey.equalBytes(cur, id) {
            focusedColumn = nil
            if inBaseWindow {
                tx.liveOnly()
            }
        } else {
            tx.liveOnly()
        }
    }

    mutating func observeContentX(_ contentX: Float, band: ColumnBandParams, tx: inout Tx) {
        observeScrollX(viewportX - contentX, band: band, tx: &tx)
    }

    mutating func observeScrollX(_ rawScrollX: Float, band: ColumnBandParams, tx: inout Tx) {
        let maxScroll = max(band.total - band.effectiveW, 0.0)
        let scrollX = min(max(rawScrollX, 0.0), maxScroll)
        if band.contains(scrollX) {
            tx.liveOnly()
        } else {
            anchorX = scrollX
            tx.instant()
        }
    }
}

/// Safe horizontal scroll band for the currently mounted column window (`table::window::BandParams`).
internal struct ColumnBandParams: Sendable, Equatable {
    var total: Float
    var frozenW: Float
    var effectiveW: Float
    var anchorX: Float
    var winStartX: Float
    var winEndX: Float
    var atStart: Bool
    var atEnd: Bool
    var margin: Float

    func contains(_ scrollX: Float) -> Bool {
        if abs(scrollX - anchorX) < 1.0 {
            return true
        }
        let leftOk = atStart || winStartX <= scrollX + frozenW - margin + 0.5
        let rightOk = atEnd || winEndX >= scrollX + effectiveW + margin - 0.5
        return leftOk && rightOk
    }
}

/// One emitted child of a table header row or body row (`table::window::ColumnItem`).
internal enum ColumnItem: Sendable, Equatable {
    /// Fixed-width empty spacer preserving exact total scroll width and column x-positions.
    case spacer(key: String, width: Float)
    /// Visible column `index` (`0..<cols.count`).
    case col(index: Int, stickyLeft: Float?, frozenLast: Bool, inBaseWindow: Bool)
}

/// Resolved column mounting plan for a single build of `TableView` (`table::window::ColumnPlan`).
internal struct ColumnPlan: Sendable, Equatable {
    var items: [ColumnItem]
    var totalWidth: Float
    var frozenActive: Bool
    var windowingActive: Bool
    var gridCoords: Bool
    var band: ColumnBandParams?

    static func all(_ columns: [TableCol], gridCoords: Bool) -> ColumnPlan {
        let items = (0..<columns.count).map { index in
            ColumnItem.col(index: index, stickyLeft: nil, frozenLast: false, inBaseWindow: true)
        }
        return ColumnPlan(
            items: items,
            totalWidth: 0.0,
            frozenActive: false,
            windowingActive: false,
            gridCoords: gridCoords,
            band: nil
        )
    }

    static func compute(
        columns: [TableCol],
        sizes: [TableColumnWidth],
        scrollWide: Bool,
        virtualColumns: Bool,
        frozenColumns: Int,
        viewW: Float,
        anchorX: Float,
        pinned: [Int]
    ) -> ColumnPlan {
        let n = columns.count
        let gridCoords = virtualColumns || frozenColumns > 0
        if !scrollWide || n == 0 {
            return ColumnPlan.all(columns, gridCoords: gridCoords)
        }

        var xs: [Float] = []
        xs.reserveCapacity(n + 1)
        xs.append(0.0)
        for i in 0..<n {
            let cw = ColumnWindowMath.resolvedMinWidth(columns[i], sizes[i])
            xs.append((xs.last ?? 0.0) + cw)
        }
        let total = xs[n]
        let effectiveW = viewW > 0.0 ? viewW : ColumnWindow.initialViewWidth
        let overflowing = total > effectiveW + 0.5
        let frozen = max(0, min(frozenColumns, n))
        let frozenActive = overflowing && frozen > 0
        let windowingActive = overflowing && virtualColumns && n > frozen

        if !windowingActive {
            let items = (0..<n).map { index in
                let isFrozen = frozenActive && index < frozen
                return ColumnItem.col(
                    index: index,
                    stickyLeft: isFrozen ? xs[index] : nil,
                    frozenLast: isFrozen && index + 1 == frozen,
                    inBaseWindow: true
                )
            }
            return ColumnPlan(
                items: items,
                totalWidth: total,
                frozenActive: frozenActive,
                windowingActive: false,
                gridCoords: gridCoords,
                band: nil
            )
        }

        let overscan = max(effectiveW * ColumnWindow.overscanRatio, ColumnWindow.minOverscan)
        let edge = overscan * ColumnWindow.edgeRatio
        let margin = max(overscan - edge, 0.0)
        let maxScroll = max(total - effectiveW, 0.0)
        let clampedAnchor = min(max(anchorX, 0.0), maxScroll)
        let frozenW = xs[frozen]
        let winLeft = max(clampedAnchor + frozenW - overscan, frozenW)
        let winRight = max(min(clampedAnchor + effectiveW + overscan, total), winLeft)

        // First non-frozen column whose right edge exceeds winLeft.
        let winStart = min(frozen + partitionPoint(xs[(frozen + 1)...n]) { $0 <= winLeft }, n)
        // First non-frozen column whose left edge is at or past winRight.
        let winEnd = min(max(frozen + partitionPoint(xs[frozen..<n]) { $0 < winRight }, winStart), n)

        var extra = pinned.filter { idx in
            idx >= frozen && idx < n && !(winStart..<winEnd).contains(idx)
        }
        extra.sort()
        var dedupedExtra: [Int] = []
        dedupedExtra.reserveCapacity(extra.count)
        for idx in extra where dedupedExtra.last != idx {
            dedupedExtra.append(idx)
        }

        var items: [ColumnItem] = []
        items.reserveCapacity(frozen + (winEnd - winStart) + dedupedExtra.count + 4)
        for index in 0..<frozen {
            items.append(.col(
                index: index,
                stickyLeft: xs[index],
                frozenLast: index + 1 == frozen,
                inBaseWindow: true
            ))
        }

        var mounted: [(Int, Bool)] = []
        mounted.reserveCapacity((winEnd - winStart) + dedupedExtra.count)
        var ei = 0
        while ei < dedupedExtra.count && dedupedExtra[ei] < winStart {
            mounted.append((dedupedExtra[ei], false))
            ei += 1
        }
        for idx in winStart..<winEnd {
            mounted.append((idx, true))
        }
        while ei < dedupedExtra.count {
            mounted.append((dedupedExtra[ei], false))
            ei += 1
        }

        var curX = frozenW
        var spacerN = 0
        for (index, inBaseWindow) in mounted {
            let gap = xs[index] - curX
            if gap > 0.01 {
                items.append(.spacer(key: "__rune_sp_\(spacerN)", width: gap))
                spacerN += 1
            }
            items.append(.col(
                index: index,
                stickyLeft: nil,
                frozenLast: false,
                inBaseWindow: inBaseWindow
            ))
            curX = xs[index + 1]
        }
        let tail = total - curX
        if tail > 0.01 {
            items.append(.spacer(key: "__rune_sp_\(spacerN)", width: tail))
        }

        let band = ColumnBandParams(
            total: total,
            frozenW: frozenW,
            effectiveW: effectiveW,
            anchorX: clampedAnchor,
            winStartX: xs[winStart],
            winEndX: xs[winEnd],
            atStart: winStart == frozen,
            atEnd: winEnd == n,
            margin: margin
        )

        return ColumnPlan(
            items: items,
            totalWidth: total,
            frozenActive: frozenActive,
            windowingActive: true,
            gridCoords: gridCoords,
            band: band
        )
    }

    private static func partitionPoint(_ slice: ArraySlice<Float>, predicate: (Float) -> Bool) -> Int {
        var lo = slice.startIndex
        var hi = slice.endIndex
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if predicate(slice[mid]) {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo - slice.startIndex
    }
}

internal enum ColumnWindowMath {
    /// Resolved non-flex width of a column when a wide table overflows its viewport.
    static func resolvedMinWidth(_ c: TableCol, _ w: TableColumnWidth) -> Float {
        switch w {
        case .fixed(let fw): return c.clamp(fw)
        case .flex: return c.min
        }
    }

    /// Alpha-composites `top` over opaque `base` so frozen cells never bleed scrolled cells through.
    static func opaqueOver(_ base: Color, _ top: Color) -> Color {
        let a = min(max(top.a, 0.0), 1.0)
        return Color(
            r: base.r + (top.r - base.r) * a,
            g: base.g + (top.g - base.g) * a,
            b: base.b + (top.b - base.b) * a,
            a: 1.0
        )
    }

    /// Fixed-width invisible spacer standing in for unmounted columns.
    static func spacerEl<State>(key: String, width: Float) -> El<State> {
        el().key(key).w(width).minW(width).h(0.0).a11yHidden()
    }

    /// 1 pt right-edge divider faded in while the rightmost frozen column is stuck.
    static func frozenDivider(_ rule: Color) -> Shadow {
        Shadow(x: 1.0, y: 0.0, blur: 0.0, spread: 0.0, color: rule, inset: false)
    }

    /// Visible indices of non-frozen columns that must remain mounted (resizing, reordering, or focused).
    static func pinnedIndices(state: TableState, columns: [TableCol]) -> [Int] {
        var out: [Int] = []
        out.reserveCapacity(4)
        if let id = state.resizingColumn {
            if let index = columns.firstIndex(where: { KitSourceKey.equalBytes($0.id, id) }) {
                out.append(index)
            }
            if let other = state.resizeRight?.id,
               let index = columns.firstIndex(where: { KitSourceKey.equalBytes($0.id, other) }) {
                out.append(index)
            }
        }
        if let idx = state.heldColumnIndex {
            out.append(idx)
        }
        if let id = state.columns.focusedColumn,
           let idx = columns.firstIndex(where: { KitSourceKey.equalBytes($0.id, id) }) {
            out.append(idx)
        }
        return out
    }
}

// MARK: - Header and Body Row Rendering (`containers/table/render.rs`)

internal struct TableRenderLayout {
    let declared: [TableCol]
    let columns: [TableCol]
    let sizes: [TableColumnWidth]

    init(declared: [TableCol], state: TableState) {
        self.declared = declared
        let visible = state.visibleColumns(declared)
        self.columns = visible
        self.sizes = visible.map { col in
            col.resolvedWidth(state.columnWidth(col.sourceKey))
        }
    }
}

internal struct TableRowSpec {
    let cols: [TableCol]
    let sizes: [TableColumnWidth]
    let plan: ColumnPlan
    let style: TableStyle
    let bg: Color
    let zebra: Bool
    let cursorOutline: Bool
    let selectableCells: Bool
    let selection: Color
    let focus: Color
    let hoverMotion: (Anim<Float>, Anim<Float>)?
}

internal struct TableHeaderBindings<State> {
    let pairedResize: Bool
    let update: (inout State, (inout TableState) -> Void) -> Void
    let onSort: ((inout State, String, SortDir, inout Tx) -> Void)?
    let onHeaderSecondaryPress: ((inout State, String, PointerPress, inout Tx) -> Void)?
    let onColumnFit: ((inout State, String, inout Tx) -> Void)?
    let onReorder: ((inout State, Int, Int, inout Tx) -> Void)?
}

internal enum TableRender {
    static func justify<State>(_ e: El<State>, _ align: Align) -> El<State> {
        switch align {
        case .start: return e
        case .center: return e.justifyCenter()
        case .end: return e.justifyEnd()
        }
    }

    static func buildCellEl<State>(
        _ c: TableCol,
        widthSpec: TableColumnWidth,
        cell: TableCell<State>,
        style: TableStyle,
        selectable: Bool = false,
        selection: Color = .transparent,
        stretch: Bool = false,
        tree: TableTreeRow<State>? = nil,
        span: Int? = nil
    ) -> El<State> {
        let inner: El<State>
        switch cell.content {
        case .text(let t):
            let color = cell.color ?? (cell.isMuted ? style.muted : style.text)
            let font = cell.isMono ? style.mono : style.font
            let textAlign: TextAlign = switch c.align {
            case .start: .leading
            case .center: .center
            case .end: .trailing
            }
            let e: El<State> = text(t)
                .font(font.aligned(textAlign))
                .color(color)
                .truncate()
                .shrink(1.0)
                .minW(0.0)
                .helpWhenTruncated(t)
            inner = selectable ? e.selectable(true).selectionColor(selection) : e
        case .element(let e):
            inner = e
        }

        var base: El<State> = ariaCell(row(), interactiveGrid: true, colSpan: span)
            .px(style.cellPad)
            .itemsCenter()
            .clipSoft(0.0)
        if !stretch { base = base.hFull() }
        base = justify(span == nil ? c.applyWidth(base, widthSpec) : base.wFull(), c.align)
        if let tree { base = tree.prepend(to: base) }
        return base.child(inner)
    }

    static func buildRowEl<State>(
        state st: TableState,
        id: String,
        index i: Int,
        count: Int,
        spec: TableRowSpec,
        height: TableRowHeight? = nil,
        tree: TableTreeRow<State>? = nil,
        cell: (String) -> TableCell<State>,
        bindFocus: (El<State>, String, Bool) -> El<State>
    ) -> El<State> {
        let style = spec.style
        let selected = st.isSelected(id)
        var r: El<State> = ariaRow(
            row().key(id, byteExact: true), selected: selected,
            rowIndex: spec.plan.gridCoords ? i + 1 : nil, nesting: tree?.nesting
        )
        .positionInSet(i + 1, size: count).wFull().shrink(0)

        let stretch: Bool
        switch height ?? .fixed(style.rowHeight) {
        case .fixed(let h):
            r = r.h(h).itemsCenter()
            stretch = false
        case .auto(let minimum):
            r = r.minH(minimum).itemsStretch()
            stretch = true
        }

        let frozenFill: Color
        if selected {
            r = r.focusSelected().bg(style.selected)
            frozenFill = ColumnWindowMath.opaqueOver(spec.bg, style.selected)
        } else if spec.zebra && i % 2 == 1 {
            r = r.bg(style.stripe).hover(style.stripe.mix(with: style.selected, t: 0.5))
            if let (enter, exit) = spec.hoverMotion {
                r = r.tokenHoverMotion(enter, exit)
            }
            frozenFill = ColumnWindowMath.opaqueOver(spec.bg, style.stripe)
        } else {
            r = r.hover(style.stripe.mix(with: style.selected, t: 0.5))
            if let (enter, exit) = spec.hoverMotion {
                r = r.tokenHoverMotion(enter, exit)
            }
            frozenFill = Color(r: spec.bg.r, g: spec.bg.g, b: spec.bg.b, a: 1.0)
        }

        if spec.cursorOutline && st.multi,
           let cursor = st.cursor,
           KitSourceKey.equalBytes(cursor, id) {
            r = r.outline(width: 1.0, offset: -1.0, color: spec.focus)
        }

        if let tree, tree.nesting.isSpanned {
            let j = tree.visuals.column
            guard spec.cols.indices.contains(j) else { return r }
            let c = spec.cols[j]
            var spanning = buildCellEl(
                c, widthSpec: spec.sizes[j], cell: cell(c.id), style: style,
                selectable: spec.selectableCells, selection: spec.selection,
                stretch: stretch, tree: tree, span: spec.cols.count
            ).key(c.id, byteExact: true)
            if spec.plan.gridCoords { spanning = spanning.columnIndex(1) }
            if spec.plan.windowingActive { spanning = bindFocus(spanning, c.id, true) }
            return r.child(spanning)
        }
        for item in spec.plan.items {
            switch item {
            case .spacer(let key, let width):
                r = r.child(ColumnWindowMath.spacerEl(key: key, width: width))
            case .col(let j, let stickyLeft, let frozenLast, let inBaseWindow):
                let c = spec.cols[j]
                var el = buildCellEl(
                    c,
                    widthSpec: spec.sizes[j],
                    cell: cell(c.id),
                    style: style,
                    selectable: spec.selectableCells,
                    selection: spec.selection,
                    stretch: stretch,
                    tree: tree?.visuals.column == j ? tree : nil
                )
                    .key(c.id, byteExact: true)
                if spec.plan.gridCoords {
                    el = el.columnIndex(j + 1)
                }
                if let inset = stickyLeft {
                    el = el.stickyLeft(inset).bg(frozenFill)
                    if frozenLast {
                        el = el.stuckShadow(ColumnWindowMath.frozenDivider(style.rule))
                    }
                }
                if spec.plan.windowingActive {
                    el = bindFocus(el, c.id, inBaseWindow)
                }
                r = r.child(el)
            }
        }
        return r
    }

    static func buildHeaderRow<State>(
        kit k: Kit,
        state: TableState,
        layout: TableRenderLayout,
        plan: ColumnPlan,
        resolvedWidths: [Float]?,
        style: TableStyle,
        bindings: TableHeaderBindings<State>,
        customHeader: (String) -> El<State>? = { _ in nil }
    ) -> El<State> {
        let columns = layout.columns
        let sizes = layout.sizes
        let dragged = state.draggedColumn
        let held = state.holdingColumn

        var rule: El<State> = el()
            .key("rule")
            .pin(right: 0.0, bottom: 0.0, left: 0.0)
            .h(1.0)
            .bg(style.rule)
            .a11yHidden()
        if plan.frozenActive {
            rule = rule.paintOrder(1)
        }

        let upd = bindings.update
        var h: El<State> = row()
            .key("header")
            .role(.row)
            .wFull()
            .h(style.headerHeight)
            .shrink(0.0)
            .child(rule)
            .onLayoutTx { state, rect, tx in
                upd(&state) { $0.reportHeaderWidth(rect[2], tx: &tx) }
            }

        let last = max(0, columns.count - 1)
        let headerBg = Color(r: k.c.bgBase.r, g: k.c.bgBase.g, b: k.c.bgBase.b, a: 1.0)

        for item in plan.items {
            switch item {
            case .spacer(let key, let width):
                h = h.child(ColumnWindowMath.spacerEl(key: key, width: width))
            case .col(let j, let stickyLeft, let frozenLast, _):
                let colDef = columns[j]
                let sortedDir = state.isSortColumn(colDef.id) ? state.sortDir : nil
                let custom = customHeader(colDef.id)
                var inner: El<State> = row().key("inner").gap(2).itemsCenter().minW(0).shrink(1)
                if let custom {
                    inner = justify(inner.grow(1), colDef.align).child(custom)
                } else {
                    let titleText: El<State> = text(colDef.title)
                        .key("title")
                        .font(style.headerFont)
                        .color(sortedDir != nil ? style.text : style.headerText)
                        .truncate()
                        .shrink(1)
                        .minW(0)
                        .helpWhenTruncated(colDef.title)
                        .a11yHidden()
                    inner = inner.child(titleText).a11yHidden()
                }
                if let d = sortedDir, custom == nil || colDef.sortable {
                    let glyph = d == .ascending ? k.glyph.chevronUp : k.glyph.chevronDown
                    inner = inner.child(icon(glyph, size: k.textSize(14)).key("sort").color(style.text).a11yHidden())
                }
                var cell = justify(
                    colDef.applyWidth(
                        ariaColumnHeader(row(), label: colDef.accessibleLabel, sort: sortedDir)
                            .hFull()
                            .px(style.cellPad)
                            .itemsCenter(),
                        sizes[j]
                    ),
                    colDef.align
                )
                .key(colDef.id, byteExact: true)
                .child(inner)

                if plan.gridCoords {
                    cell = cell.columnIndex(j + 1)
                }

                let liveOnlyLayout = plan.windowingActive
                cell = cell.onLayoutTx { s, rect, tx in
                    upd(&s) { st in
                        st.reportColumnWidth(colDef.sourceKey, width: rect[2], liveOnly: liveOnlyLayout, tx: &tx)
                    }
                }

                if let inset = stickyLeft {
                    cell = cell.stickyLeft(inset).bg(headerBg)
                    if frozenLast {
                        cell = cell.stuckShadow(ColumnWindowMath.frozenDivider(style.rule))
                    }
                }

                if colDef.sortable {
                    let id = colDef.id
                    let sortCb = bindings.onSort
                    let hover = stickyLeft != nil
                        ? ColumnWindowMath.opaqueOver(headerBg, k.c.hover)
                        : k.c.hover
                    cell = k.applyHoverMotion(cell.cursor(.pointer).hover(hover))
                        .onPress { s, tx in
                            var chosenDir: SortDir?
                            upd(&s) { st in
                                if st.suppressNextSortClick {
                                    st.suppressNextSortClick = false
                                    return
                                }
                                chosenDir = st.sortClick(id)
                            }
                            if let chosenDir {
                                sortCb?(&s, id, chosenDir, &tx)
                            }
                        }
                        .focusable(false)
                }

                if let headerMenu = bindings.onHeaderSecondaryPress {
                    let id = colDef.id
                    cell = cell.onSecondaryPress { s, press, tx in
                        headerMenu(&s, id, press, &tx)
                    }
                }

                if let reorderCb = bindings.onReorder {
                    let declared = layout.declared
                    if held {
                        cell = cell.onPointerMoveLocal { s, press, tx in
                            var dropped = false
                            upd(&s) { st in
                                dropped = st.columnPointer(press.window)
                            }
                            if !dropped {
                                tx.liveOnly()
                            }
                        }
                    }
                    cell = cell.onDrag { s, drag, tx in
                        var moved: (Int, Int)?
                        upd(&s) { st in
                            moved = st.reorderDrag(declared, index: j, drag: drag)
                        }
                        if let (from, to) = moved {
                            reorderCb(&s, from, to, &tx)
                        }
                    }
                }

                if let dragged, dragged.0 == j {
                    cell = cell.offset(dragged.1, 0.0).raise().bg(k.c.bgBase).layerOpacity(0.9)
                }

                if colDef.resizable {
                    let fallbackW = resolvedWidths.flatMap { j < $0.count ? $0[j] : nil }
                    cell = cell.child(
                        buildResizeHandle(
                            column: colDef,
                            adjacent: bindings.pairedResize && j < last && columns[j + 1].resizable ? columns[j + 1] : nil,
                            defaultWidth: fallbackW,
                            rule: style.rule,
                            isLast: j == last,
                            bindings: bindings
                        )
                    )
                } else if j != last {
                    cell = cell.child(
                        el()
                            .key("rule")
                            .pin(top: 8.0, right: 0.0, bottom: 8.0)
                            .w(1.0)
                            .bg(style.rule)
                            .a11yHidden()
                    )
                }

                h = h.child(cell)
            }
        }
        return h
    }

    static func buildResizeHandle<State>(
        column c: TableCol,
        adjacent: TableCol?,
        defaultWidth: Float?,
        rule: Color,
        isLast: Bool,
        bindings: TableHeaderBindings<State>
    ) -> El<State> {
        let upd = bindings.update
        let onFit = bindings.onColumnFit
        let colId = c.id
        let line: El<State> = el()
            .key("line")
            .w(1.0)
            .hFull()
            .bg(isLast ? .transparent : rule)
            .a11yHidden()

        return row()
            .key("\(colId)-resize", byteExact: true)
            .role(.splitter)
            .cursor(.resizeColumn)
            .label("Resize \(c.accessibleLabel)")
            .pin(top: 6.0, right: -4.0, bottom: 6.0)
            .w(9.0)
            .justifyCenter()
            .onDrag { s, drag, _ in
                upd(&s) { st in
                    st.resizeDrag(c, right: adjacent, drag: drag, defaultWidth: defaultWidth)
                }
            }
            .onDoubleClick { s, tx in
                if let onFit {
                    onFit(&s, colId, &tx)
                } else {
                    upd(&s) { st in
                        st.resetDividerWidths(colId, adjacent?.id)
                    }
                }
            }
            .focusable(false)
            .child(line)
    }
}
