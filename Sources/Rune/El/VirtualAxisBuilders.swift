import Foundation

// MARK: - Virtual list axis & 2D wrapped grid (`crates/rune/src/el/virtual_list/axis.rs`, `el/virtual_rows.rs`)
//
// Upstream 1f9bfe157 "horizontal virtual_cols, 2D virtual_grid, wide scroll_xy rows" (#1384).
// `ElCold::{virtual_axis, virtual_grid}` live in the El cold `runtimeExtras` table here.

/// Main layout and scroll axis of a virtualized container (`VirtualAxis`).
public enum VirtualAxis: Sendable, Hashable {
    /// Vertical rows inside a `scroll(..)` or `scrollXY()` viewport (`El.virtualRows`).
    case vertical
    /// Horizontal columns/items inside a `scrollX()` or `scrollXY()` viewport (`El.virtualCols`).
    case horizontal
}

/// Configuration for a 2D wrapped virtual grid (`El.virtualGrid` / `El.virtualGridCols`) (`VirtualGridSpec`).
public struct VirtualGridSpec: Sendable, Hashable {
    /// Width of each grid column track in points (`0` when only `virtualGridCols` was set).
    public var cellW: Float
    /// Estimated (or fixed) height of each grid row in points.
    public var cellH: Float
    /// Optional fixed column count (`El.virtualGridCols`); `nil` derives columns from width.
    public var cols: Int?

    public init(cellW: Float, cellH: Float, cols: Int?) {
        self.cellW = cellW
        self.cellH = cellH
        self.cols = cols
    }

    /// A grid is active once `virtualGrid` gave it a column width (`is_active`).
    public var isActive: Bool { cellW > 0 }

    /// Column count for an available outer container width `availW` (`cols_for_width`).
    public func colsForWidth(_ availW: Float, padLeft: Float, padRight: Float, colGap: Float) -> Int {
        if let fixed = cols { return max(1, fixed) }
        let cell = max(1, cellW)
        let gap = max(0, colGap)
        let inner = max(0, availW - padLeft - padRight)
        if !inner.isFinite || inner <= cell { return 1 }
        return max(1, Int(((inner + gap) / (cell + gap)).rounded(.down)))
    }
}

internal enum VirtualAxisExtraKey {
    static let axis = "virtualAxis"
    static let grid = "virtualGrid"
}

extension El {
    /// Axis of a virtual list (`ElCold::virtual_axis`): `nil` for `.virtualize(..)`, which
    /// auto-detects it from layout and the scroll viewport around it.
    public internal(set) var virtualAxis: VirtualAxis? {
        get { runtimeExtra(VirtualAxisExtraKey.axis) as? VirtualAxis }
        set { runtimeExtras[VirtualAxisExtraKey.axis] = newValue }
    }

    /// 2D wrapped virtual grid configuration (`ElCold::virtual_grid`).
    public internal(set) var virtualGridSpec: VirtualGridSpec? {
        get { runtimeExtra(VirtualAxisExtraKey.grid) as? VirtualGridSpec }
        set { runtimeExtras[VirtualAxisExtraKey.grid] = newValue }
    }

    /// Horizontal counterpart to `virtualRows`: windows `count` items along the X axis inside a
    /// `scrollX()` or `scrollXY()` viewport (`El::virtual_cols`).
    ///
    /// Only items intersecting the horizontal viewport plus overscan are built and mounted, and
    /// horizontal scrolling remounts without re-running `view`. Unlike vertical `virtualRows`,
    /// `.growth(..)` is optional. A column element becomes a row. Works with
    /// `virtualRowsVersion`, `virtualOverscan` and `onVisibleRows`.
    public func virtualCols(
        count: Int,
        estimatedColWidth: Float,
        key: @escaping (State, Int) -> String,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        var copy = self
        if copy.layout.direction == .column || copy.layout.direction == .columnReverse {
            copy.layout.direction = .row
        }
        copy.virtualAxis = .horizontal
        copy.virtualRowsSource = VirtualRowSource(count: count, byteExactKeys: false, key: key, build: build)
        return copy.virtualize(estimatedColWidth)
    }

    /// Positional `virtualCols(count:estimatedColWidth:key:build:)`.
    public func virtualCols(
        _ count: Int,
        _ estimatedColWidth: Float,
        key: @escaping (State, Int) -> String,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        virtualCols(count: count, estimatedColWidth: estimatedColWidth, key: key, build: build)
    }

    /// Virtualized 2D wrapped grid of `count` tiles inside a vertical `scroll(..)` or `scrollXY()`
    /// viewport (`El::virtual_grid`).
    ///
    /// Each tile has width `cellSize.width` and estimated height `cellSize.height`; row and column
    /// gaps come from this element's `gap` / `gaps`. The column count derives from the
    /// container's available width and reflows on resize without re-keying tiles; pass
    /// `virtualGridCols` to lock it. Only tiles of grid rows in the viewport plus overscan are
    /// built and mounted, and scrolling remounts without re-running `view`.
    public func virtualGrid(
        count: Int,
        cellSize: (width: Float, height: Float),
        key: @escaping (State, Int) -> String,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        let cellW: Float = cellSize.width.isFinite ? max(1, cellSize.width) : 1
        let cellH: Float = cellSize.height.isFinite ? max(1, cellSize.height) : 1
        var copy = self
        let prevCols = copy.virtualGridSpec?.cols
        copy.virtualAxis = .vertical
        copy.virtualGridSpec = VirtualGridSpec(cellW: cellW, cellH: cellH, cols: prevCols)
        copy.virtualRowsSource = VirtualRowSource(count: count, byteExactKeys: false, key: key, build: build)
        return copy.virtualize(cellH)
    }

    /// Positional `virtualGrid(count:cellSize:key:build:)`.
    public func virtualGrid(
        _ count: Int,
        _ cellSize: (width: Float, height: Float),
        key: @escaping (State, Int) -> String,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        virtualGrid(count: count, cellSize: cellSize, key: key, build: build)
    }

    /// Locks a `virtualGrid` container to a fixed column count (`max(1, cols)`) instead of deriving
    /// columns from its available width. May be called before or after `virtualGrid`
    /// (`El::virtual_grid_cols`).
    public func virtualGridCols(_ cols: Int) -> Self {
        var copy = self
        let fixed = max(1, cols)
        if var spec = copy.virtualGridSpec {
            spec.cols = fixed
            copy.virtualGridSpec = spec
        } else {
            copy.virtualGridSpec = VirtualGridSpec(cellW: 0, cellH: 0, cols: fixed)
        }
        return copy
    }
}

// MARK: - Pure axis helpers (`axis.rs`)

/// Whether a virtual container windows horizontally along X rather than vertically along Y
/// (`resolve_horizontal`): grids are vertical; an explicit axis wins; `.virtualize` on a
/// horizontal row inside a viewport that scrolls along X is horizontal.
public func virtualResolveHorizontal<State>(_ el: El<State>, scrollAxes: ScrollAxes?) -> Bool {
    if el.virtualGridSpec?.isActive == true { return false }
    switch el.virtualAxis {
    case .horizontal: return true
    case .vertical: return false
    case nil:
        let isRow = el.layout.direction == .row || el.layout.direction == .rowReverse
        return isRow && (scrollAxes?.contains(.horizontal) ?? false)
    }
}

/// The most an element can be wide before layout (`width_bound`, mirror of `virtualHeightBound`).
public func virtualWidthBound(_ style: LayoutStyle, available: Float) -> Float {
    var w: Float
    if case .points(let pt) = style.width { w = pt } else { w = available }
    if case .points(let maxW) = style.maxWidth { w = min(w, maxW) }
    if case .points(let minW) = style.minWidth { w = max(w, minW) }
    return w
}

/// A row flex container's horizontal gap in points; zero for non-row or wrapping containers (`gap_x`).
public func virtualGapX(_ style: LayoutStyle) -> Float {
    let isRow = style.displayMode == .flex
        && !style.wrap
        && (style.direction == .row || style.direction == .rowReverse)
    guard isRow else { return 0 }
    return max(0, style.columnGap)
}

/// Column and row gaps in points for a 2D wrapped virtual grid (`grid_gaps`).
public func virtualGridGaps(_ style: LayoutStyle) -> (col: Float, row: Float) {
    (max(0, style.columnGap), max(0, style.rowGap))
}

/// The most each child of an element whose width bound is `bound` can be wide (`ChildBoundsX`,
/// mirror of `VirtualChildBounds`).
public struct VirtualChildBoundsX: Sendable, Equatable {
    public let outer: Float
    public let inner: Float
    public let fixed: Float
    public let row: Bool

    public static func compute<State>(style: LayoutStyle, scrollsX: Bool, bound: Float, children: [El<State>]) -> VirtualChildBoundsX {
        if scrollsX { return VirtualChildBoundsX(outer: .infinity, inner: .infinity, fixed: 0, row: false) }
        let inner = bound - style.padding.left - style.padding.right
        let row = style.displayMode == .flex && !style.wrap
            && (style.direction == .row || style.direction == .rowReverse)
        if !row || children.count < 2 {
            return VirtualChildBoundsX(outer: bound, inner: inner, fixed: 0, row: false)
        }
        var inFlowCount = 0
        var fixedSum: Float = 0
        for child in children {
            if inFlow(child.layout) { inFlowCount += 1 }
            fixedSum += fixedWidth(child.layout)
        }
        let gaps = max(0, style.columnGap) * Float(max(0, inFlowCount - 1))
        return VirtualChildBoundsX(outer: bound, inner: inner - gaps, fixed: fixedSum, row: row)
    }

    public func of<State>(_ child: El<State>) -> Float {
        let style = child.layout
        let bound: Float
        if style.isAbsolute {
            // This is an upper bound, which may be infinite. Resolve
            // percentages only against the actual containing box in layout.
            if let left = style.pinLeft, let right = style.pinRight {
                bound = outer - left - right
            } else {
                bound = .infinity
            }
        } else if row && Self.inFlow(style) {
            bound = inner - (fixed - Self.fixedWidth(style))
        } else {
            bound = inner
        }
        return max(0, bound)
    }

    private static func inFlow(_ style: LayoutStyle) -> Bool {
        !style.displayNone && !style.isAbsolute
    }

    /// The width a row's child takes whatever the others need (`fixed_width`).
    private static func fixedWidth(_ style: LayoutStyle) -> Float {
        guard inFlow(style) else { return 0 }
        var minW: Float = 0
        if case .points(let m) = style.minWidth { minW = m }
        if style.flexShrink > 0 { return minW }
        var w: Float = 0
        if case .points(let pt) = style.width { w = pt }
        if case .points(let maxW) = style.maxWidth { w = min(w, maxW) }
        return max(w, minW)
    }
}
