import Foundation
import RuneMotion

// MARK: - Virtual list axis & 2D grid windowing (upstream 1f9bfe157, #1384)
//
// Upstream: `crates/rune/src/el/virtual_list.rs` + `virtual_list/axis.rs` (`VirtualList::{horizontal,
// grid_cols, pad_start, pad_end, row_count, set_grid_cols}`), `runtime/commit/measure/virtuals.rs`
// (`window` axis resolution, grid column count, `measure_virtuals` grid retry),
// `runtime/commit/remount.rs` and `relayout.rs` (x offsets, `shift_anchor_x`).
//
// Swift windows lists before layout and stands unmounted rows in for spacer children. A horizontal
// list windows its items along X exactly as a vertical list windows rows along Y: its viewport
// extent, scroll offset, measured item extent, gap, padding and spacers all come from the X axis
// (`RuntimeVirtualListState.padTop/padBottom` hold the main-axis start/end padding, `pad_start` /
// `pad_end`). A 2D grid windows whole rows of tiles: expansion groups its tiles into keyed row
// containers of `cols` tiles (the column count derives from the list's width, or
// `virtualGridCols`), so the vertical row machinery windows, measures, remounts and anchors them.

/// Per-list axis and grid bookkeeping kept on `RuntimeVirtualListState.axis`.
internal struct VirtualListAxisState: Sendable {
    /// The list windows horizontally along X (`VirtualList::horizontal`).
    var horizontal: Bool = false
    /// Columns per grid row; `0` when the list is not a 2D grid (`VirtualList::grid_cols`).
    var gridCols: Int = 0
    /// Grid column width (`grid_cell_w`), horizontal column gap (`grid_col_gap`) and fixed
    /// column count (`grid_fixed_cols`).
    var gridCellW: Float = 0
    var gridColGap: Float = 0
    var gridFixedCols: Int? = nil
    var gridPadLeft: Float = 0
    var gridPadRight: Float = 0
    /// Laid-out list width recorded when the measured columns disagree, for the retry pass
    /// (`grid_measured_width`). Consumed by the next expansion.
    var gridMeasuredWidth: Float? = nil
    /// The grid's tile keys and their places, for reveals and focus of tiles in unmounted rows.
    var gridTiles = VirtualRowPlaces<String>([])
    var gridTilesVersion: UInt64? = nil
    var gridTilesCount: Int = -1

    var isGrid: Bool { gridCols > 0 }

    /// Whether this list uses vertical growth-row presentation (`uses_growth_rows`).
    var usesGrowthRows: Bool { !horizontal && !isGrid }

    /// The column count the grid takes at laid-out width `width` (`cols_for_width`).
    func gridColumns(forWidth width: Float) -> Int {
        VirtualGridSpec(cellW: gridCellW, cellH: 1, cols: gridFixedCols)
            .colsForWidth(width, padLeft: gridPadLeft, padRight: gridPadRight, colGap: gridColGap)
    }

    /// The grid row holding tile `key` (an authored tile key, scoped key or descendant selector).
    func gridRow(revealing key: String, path: String) -> Int? {
        guard isGrid, !gridTiles.keys.isEmpty else { return nil }
        if let tile = gridTiles.index(ofAuthoredKey: key) { return tile / gridCols }
        for slash in key.utf8.indices where key.utf8[slash] == 0x2f {
            if let tile = gridTiles.index(ofAuthoredKey: String(key[..<slash])) { return tile / gridCols }
        }
        return nil
    }

    /// The tile range of grid rows `rows`; `rows` itself for other lists (`item_range_of_rows`).
    func itemRange(ofRows rows: Range<Int>) -> Range<Int> {
        guard isGrid else { return rows }
        let count = gridTiles.keys.count
        let lo = min(count, rows.lowerBound * gridCols)
        return lo..<max(lo, min(count, rows.upperBound * gridCols))
    }

    /// Prefix of a grid row container's key; the rest is `cols:firstTileKey`.
    static let gridRowKeyPrefix = "__vgrid"

    static func gridRowKey(tiles: [String], row: Int, cols: Int) -> String {
        "\(gridRowKeyPrefix)\(cols):\(tiles[min(tiles.count - 1, row * cols)])"
    }

    /// The first tile of grid row container `key`, as encoded by `gridRowKey`.
    static func firstTile(ofGridRowKey key: String) -> String? {
        guard key.hasPrefix(gridRowKeyPrefix), let colon = key.firstIndex(of: ":") else { return nil }
        return String(key[key.index(after: colon)...])
    }

    mutating func clearGrid() {
        gridCols = 0
        gridCellW = 0
        gridColGap = 0
        gridFixedCols = nil
        gridMeasuredWidth = nil
        if !gridTiles.keys.isEmpty { gridTiles = VirtualRowPlaces([]) }
        gridTilesVersion = nil
        gridTilesCount = -1
    }
}

extension RuntimeVirtualListState {
    /// The list's main-axis component of `v` (`x` for a horizontal list).
    @inline(__always) func axisMain(_ v: Vec2) -> Float { axis.horizontal ? v.x : v.y }
    @inline(__always) func axisMain(_ v: Vec2?) -> Float? { v.map { axis.horizontal ? $0.x : $0.y } }
    /// The list's main-axis extent of `rect`.
    @inline(__always) func axisExtent(_ rect: MotionRect) -> Float { axis.horizontal ? rect.width : rect.height }
    @inline(__always) func axisExtent(width: Float, height: Float) -> Float { axis.horizontal ? width : height }
    /// `v` with its main-axis component replaced by `main`.
    @inline(__always) func axisReplacing(_ v: Vec2, _ main: Float) -> Vec2 {
        axis.horizontal ? Vec2(main, v.y) : Vec2(v.x, main)
    }
}

/// The scroll viewport around a list as expansion walks to it: its axes and the most it can be
/// wide before layout (`ScrollCtx::{axes, bound_w}`).
internal struct VirtualScrollFrame: Sendable, Equatable {
    var axes: ScrollAxes
    var widthBound: Float
}

extension Runtime {
    /// Notes the scroll viewport `el` at `path` for the lists inside it (`ScrollCtx`).
    internal func noteVirtualScrollFrame(_ el: borrowing El<State>, path: String, ctx: inout VirtualExpansionContext) {
        let bound = virtualWidthBound(el.layout, available: viewport.x)
        ctx.virtualScrollFrames[path] = VirtualScrollFrame(axes: el.layout.scrollAxes, widthBound: bound.isFinite ? bound : viewport.x)
    }

    /// `el`'s growth spec as a growth stack: a horizontal list's items and a grid's rows never
    /// stack vertically as growth rows (`apply/growth.rs`: `!uses_growth_rows` drops the stack).
    @inline(__always)
    internal func virtualGrowthSpec(_ el: borrowing El<State>, path: String) -> GrowthSpec? {
        guard let spec = el.growthSpec else { return nil }
        if el.virtualEstimate != nil, virtualLists[path]?.axis.usesGrowthRows == false { return nil }
        return spec
    }

    /// Stands in for unmounted rows (top/bottom) or items (start/end) of a list.
    @inline(never)
    internal static func virtualAxisSpacer(key: String, extent: Float, horizontal: Bool) -> El<State> {
        horizontal ? El<State>().key(key).hFull().w(extent) : El<State>().key(key).wFull().h(extent)
    }

    /// The scroll viewport list `listIdx` windows against, as laid out: a horizontal list's
    /// recorded viewport (`VirtualList::scroll_path`), else the list itself when it scrolls or the
    /// nearest vertical viewport around it.
    internal static func virtualListScrollIndex(
        listIdx: Int, list: RuntimeVirtualListState?, byPath: [String: Int], nodes: [FlatNode]
    ) -> Int? {
        if let list, list.axis.horizontal, let index = byPath[list.scrollPath] { return index }
        return !nodes[listIdx].el.layout.scrollAxes.isEmpty ? listIdx : nodes[listIdx].enclosingVScrollIndex
    }

    /// Resolves list `el`'s axis before it windows (`window`: `resolve_horizontal`, the grid's
    /// column count). A 2D grid's tiles group here into keyed row containers of `cols` tiles each,
    /// windowed as the rows of a vertical list; `el` becomes a column of those rows.
    internal func prepareVirtualAxis(
        _ el: inout El<State>,
        path: String,
        scrollPath: String?,
        rowReuseMode: VirtualRowReuseMode,
        vState: inout RuntimeVirtualListState,
        ctx: inout VirtualExpansionContext
    ) {
        let frame = scrollPath.flatMap { ctx.virtualScrollFrames[$0] }
        guard let spec = el.virtualGridSpec, spec.isActive, let source = el.virtualRowsSource else {
            let axes = frame?.axes ?? (el.layout.scrollAxes.isEmpty ? nil : el.layout.scrollAxes)
            let horizontal = virtualResolveHorizontal(el, scrollAxes: axes)
            if horizontal, let frame, !frame.axes.contains(.horizontal) {
                let message = "horizontal virtual list at \"\(path)\" is inside a vertical-only scroll viewport; wrap it in .scrollX() or .scrollXY()"
                if !ctx.warnings.contains(message) { ctx.warnings.append(message) }
                VirtualStackDiagnostics.warnOnce(site: "wrong-scroll-axis:\(path)", message: message)
            }
            if horizontal != vState.axis.horizontal || vState.axis.isGrid {
                // Extents measured along the other axis (or of grid rows) no longer apply.
                vState.lastKeys = []
            }
            vState.axis.horizontal = horizontal
            vState.axis.clearGrid()
            return
        }

        let gaps = virtualGridGaps(el.layout)
        let pad = el.layout.padding
        let availW = virtualGridAvailableWidth(el, path: path, vState: vState, frame: frame)
        let cols = spec.colsForWidth(availW, padLeft: pad.left, padRight: pad.right, colGap: gaps.col)
        var axis = vState.axis
        axis.gridMeasuredWidth = nil
        axis.horizontal = false

        // Tile keys: the last commit's when its source and count are unchanged (a remount or the
        // same `virtualRowsVersion`), else asked for again.
        let count = source.count
        let version = el.virtualRowsVersionHash
        let retained = axis.gridTilesCount == count && axis.gridTiles.byteExactKeys == source.byteExactKeys
            && (rowReuseMode == .remount || (version != nil && version == axis.gridTilesVersion))
        if !retained {
            var keys: [String] = []
            keys.reserveCapacity(count)
            for index in 0..<count {
                keys.append(VirtualRowKeyEncoding.storageKey(source.key(state, index), byteExact: source.byteExactKeys))
            }
            if keys != axis.gridTiles.keys {
                var places = VirtualRowPlaces(keys, byteExactKeys: source.byteExactKeys)
                if places.hasDuplicates {
                    var repaired = keys
                    _ = KeyDiagnostics.renameDuplicates(&repaired)
                    places = VirtualRowPlaces(repaired, byteExactKeys: source.byteExactKeys)
                }
                axis.gridTiles = places
            }
        }
        axis.gridTilesVersion = version
        axis.gridTilesCount = count

        let previousCols = axis.gridCols
        axis.gridCols = cols
        axis.gridCellW = spec.cellW
        axis.gridColGap = gaps.col
        axis.gridFixedCols = spec.cols
        axis.gridPadLeft = pad.left
        axis.gridPadRight = pad.right
        let tiles = axis.gridTiles.keys
        if previousCols != cols {
            // Reflow regroups the tiles (`set_grid_cols`): rows re-key and re-measure. Keep the
            // reader on the row now holding the first tile of the row they were reading.
            let anchorTile = vState.lastAnchorKey.flatMap(VirtualListAxisState.firstTile(ofGridRowKey:))
            vState.lastKeys = []
            if let anchorTile, let tile = axis.gridTiles.index(of: anchorTile), !tiles.isEmpty {
                vState.lastAnchorKey = VirtualListAxisState.gridRowKey(tiles: tiles, row: tile / cols, cols: cols)
            } else {
                vState.lastAnchorKey = nil
            }
        }
        vState.axis = axis

        let rows = tiles.isEmpty ? 0 : (tiles.count + cols - 1) / cols
        let cellW = spec.cellW
        let colGap = gaps.col
        el.virtualRowsSource = VirtualRowSource<State>(
            count: rows,
            byteExactKeys: false,
            key: { _, rowIndex in VirtualListAxisState.gridRowKey(tiles: tiles, row: rowIndex, cols: cols) },
            buildContent: { state, rowIndex in
                let lo = rowIndex * cols
                let hi = min(tiles.count, lo + cols)
                var built: [El<State>] = []
                built.reserveCapacity(max(0, hi - lo))
                for index in lo..<max(lo, hi) {
                    var tile = source.keyed(source.buildContent(state, index).element, storageKey: tiles[index])
                    // Each tile sits in a column track `cellW` wide (`set_grid_columns`).
                    if tile.layout.width == .auto || tile.layout.width == .fraction(1.0) {
                        tile.layout.width = .points(cellW)
                    }
                    tile.layout.flexShrink = 0
                    built.append(tile)
                }
                return VirtualRowContent(El<State>(direction: .row).gap(colGap).children(built))
            }
        )
        // A cached key list stays valid only for the same tiles in the same columns.
        el.virtualRowsVersionHash = version.map { $0 &* 1_000_003 &+ UInt64(cols) }
        el.layout.displayMode = .flex
        el.layout.direction = .column
        el.layout.wrap = false
    }

    /// The width a grid's columns derive from before layout (`window`'s `avail_w`): what the retry
    /// measured, else the list's last laid-out width (unless the window resized since), else its
    /// width bound in its viewport's.
    private func virtualGridAvailableWidth(
        _ el: borrowing El<State>, path: String, vState: RuntimeVirtualListState, frame: VirtualScrollFrame?
    ) -> Float {
        if let measured = vState.axis.gridMeasuredWidth { return measured }
        let resized = flatNodes.first.map { abs($0.targetRect.width - viewport.x) > 0.5 } ?? false
        if !resized, let index = nodeByPath[path], index < flatNodes.count, flatNodes[index].path == path {
            let width = flatNodes[index].targetRect.width
            if width > 0 { return width }
        }
        let scrollW = frame?.widthBound ?? viewport.x
        let bound = virtualWidthBound(el.layout, available: scrollW.isFinite ? scrollW : viewport.x)
        return bound.isFinite ? bound : viewport.x
    }

    /// After layout: a grid whose laid-out width gives another column count than it windowed
    /// with records that width and asks for a retry (`measure_virtuals`, `grid_measured_width`).
    internal func virtualGridNeedsRetry(listPath: String, laidOutWidth: Float?) -> Bool {
        guard let width = laidOutWidth, var list = virtualLists[listPath], list.axis.isGrid else { return false }
        let cols = list.axis.gridColumns(forWidth: width)
        list.axis.gridMeasuredWidth = cols != list.axis.gridCols ? width : nil
        virtualLists[listPath] = list
        return cols != list.axis.gridCols
    }

    /// `reveal_row_x`'s fallback for an item of a horizontal list not mounted yet: it stands where
    /// its list's estimates put it, `top + pad_left + item_offset(index)` in its viewport's
    /// content. The scroll there mounts it (`runtime/scroll/x.rs`).
    internal func virtualRevealRowX(scope: String?, key: String) -> (path: String, nextX: Float)? {
        for node in flatNodes {
            guard let list = virtualLists[node.path], list.axis.horizontal,
                  Self.inScrollRevealScope(scope, path: node.path),
                  let index = Self.virtualRevealRow(key, in: list.rowPlaces, path: node.path),
                  index < list.lastKeys.count,
                  let vIdx = nodeByPath[list.scrollPath] else { continue }
            let est = node.el.effectiveVirtualEstimate
            let view = flatNodes[vIdx]
            let left = Double(list.top + list.padTop + list.prefix(index, estimated: est))
            let width = Double(list.rowHeight(forKey: list.lastKeys[index], estimated: est))
            let maxX = max(0, Double(scrollMaxExtents[view.path]?.x ?? 0))
            let cur = scrollOffsets[view.path] ?? .zero
            let dest = min(maxX, max(0, ScrollEdgeMath.reveal(
                offset: Double(cur.x), top: left, height: width,
                viewport: Double(view.targetRect.width), margin: Double(view.el.scrollMarginPts)
            )))
            return abs(dest - Double(cur.x)) > 1e-4 ? (view.path, Float(dest)) : nil
        }
        return nil
    }

    /// A resize relayout keeps the last commit's rows; a grid whose column count changes must
    /// regroup its tiles, so the relayout falls back to a full commit (`windows_move`).
    internal static func virtualGridReflows(_ list: RuntimeVirtualListState, listIdx: Int?, nodes: [FlatNode]) -> Bool {
        guard list.axis.isGrid, let listIdx, listIdx < nodes.count else { return false }
        return list.axis.gridColumns(forWidth: nodes[listIdx].targetRect.width) != list.axis.gridCols
    }
}
