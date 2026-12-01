import Foundation
import RuneMotion

extension El {
    /// An unordered-list marker sized and positioned in device pixels from the primary font.
    public func outsideListDisc(_ font: TextStyle) -> Self {
        var copy = rounded(999).a11yHidden()
        copy.outsideListDiscFont = font
        return copy
    }

    /// Allow shrinking below intrinsic content size along the parent's main axis
    /// (CSS `flex-shrink: 1; min-width: 0` unless an explicit `minWidth` was already set).
    public func shrink() -> Self {
        var copy = self
        copy.setShrink()
        return copy
    }

    @discardableResult
    public mutating func setShrink() -> Self {
        layout.flexShrink = 1.0
        if layout.minWidth == .auto {
            layout.minWidth = .points(0)
        }
        return self
    }

    /// Size width to fit-content (`width: fit-content`, `El::w_fit`).
    public func wFit() -> Self { var copy = self; copy.setWFit(); return copy }
    @discardableResult public mutating func setWFit() -> Self { layout.width = .fitContent; return self }

    /// Size height to fit-content (`height: fit-content`, `El::h_fit`).
    public func hFit() -> Self { var copy = self; copy.setHFit(); return copy }
    @discardableResult public mutating func setHFit() -> Self { layout.height = .fitContent; return self }

    /// Mutating twin of `hFrac` (`El::set_h_frac`).
    @discardableResult public mutating func setHFrac(_ f: Float) -> Self { layout.height = .fraction(f); return self }

    /// Clear `align-self` back to `auto` (`El::self_auto`).
    public func selfAuto() -> Self { var copy = self; copy.setSelfAuto(); return copy }
    @discardableResult public mutating func setSelfAuto() -> Self { layout.alignSelf = nil; return self }

    /// CSS Grid `repeat(auto-fit, minmax(minWidth, 1fr))` (`El::auto_fit_columns`).
    public func autoFitColumns(_ minWidth: Float) -> Self { var copy = self; copy.setAutoFitColumns(minWidth); return copy }
    @discardableResult
    public mutating func setAutoFitColumns(_ minWidth: Float) -> Self {
        layout.displayMode = .grid
        var g = layout.grid ?? GridContainerStyle()
        g.autoColumnsMode = .autoFit(minWidth)
        layout.grid = g
        return self
    }

    /// CSS Grid `repeat(auto-fill, minmax(minWidth, 1fr))` (`El::auto_fill_columns`).
    public func autoFillColumns(_ minWidth: Float) -> Self { var copy = self; copy.setAutoFillColumns(minWidth); return copy }
    @discardableResult
    public mutating func setAutoFillColumns(_ minWidth: Float) -> Self {
        layout.displayMode = .grid
        var g = layout.grid ?? GridContainerStyle()
        g.autoColumnsMode = .autoFill(minWidth)
        layout.grid = g
        return self
    }

    /// Lay children out in a grid of these columns (`El::grid_columns`, `#2987`):
    /// each column takes its share of the width while staying at least its minimum (or fixed
    /// when `share <= 0`). Rows size automatically and spanning cells share extra height among
    /// their rows.
    public func gridColumns(_ tracks: [GridTrack]) -> Self {
        var copy = self
        copy.setGridColumns(tracks)
        return copy
    }

    @discardableResult
    public mutating func setGridColumns(_ tracks: [GridTrack]) -> Self {
        layout.displayMode = .grid
        var g = layout.grid ?? GridContainerStyle()
        g.autoColumnsMode = nil
        g.templateColumns = tracks
        layout.grid = g
        return self
    }

    /// Lay children out in a grid of `(min, share)` column tracks (`El::grid_columns`, `#2987`).
    public func gridColumns(_ tracks: [(min: Float, share: Float)]) -> Self {
        gridColumns(tracks.map { GridTrack.new($0.min, $0.share) })
    }

    /// Place this child of an `El.gridColumns` grid over columns `col..<(col + cols)` and rows
    /// `row..<(row + rows)` (0-based; spans under 1 are treated as 1) (`El::grid_place`, `#2987`).
    public func gridPlace(col: Int, cols: Int = 1, row: Int, rows: Int = 1) -> Self {
        var copy = self
        copy.setGridPlace(col: col, cols: cols, row: row, rows: rows)
        return copy
    }

    @discardableResult
    public mutating func setGridPlace(col: Int, cols: Int = 1, row: Int, rows: Int = 1) -> Self {
        let clampedCol = min(max(col, 0), Int(Int16.max) - 1) + 1
        let clampedCols = min(max(cols, 1), Int(UInt16.max))
        let clampedRow = min(max(row, 0), Int(Int16.max) - 1) + 1
        let clampedRows = min(max(rows, 1), Int(UInt16.max))
        var gi = layout.gridItem ?? GridItemStyle()
        gi.column = .lineSpan(clampedCol, clampedCols)
        gi.columnEnd = nil
        gi.row = .lineSpan(clampedRow, clampedRows)
        gi.rowEnd = nil
        layout.gridItem = gi
        return self
    }

    // Mutating `set*` twins matching `crates/rune/src/el/layout/*.rs`
    @discardableResult public mutating func setHFull() -> Self { layout.height = .fraction(1.0); return self }
    @discardableResult public mutating func setWFull() -> Self { layout.width = .fraction(1.0); return self }
    @discardableResult public mutating func setGrow(_ g: Float) -> Self { layout.flexGrow = max(0, g); return self }
    @discardableResult public mutating func setPadding(_ p: Float) -> Self { layout.padding = .all(max(0, p)); return self }
    @discardableResult public mutating func setPx(_ p: Float) -> Self { let v = max(0, p); layout.padding.left = v; layout.padding.right = v; return self }
    @discardableResult public mutating func setPy(_ p: Float) -> Self { let v = max(0, p); layout.padding.top = v; layout.padding.bottom = v; return self }
    @discardableResult public mutating func setPt(_ p: Float) -> Self { layout.padding.top = max(0, p); return self }
    @discardableResult public mutating func setPb(_ p: Float) -> Self { layout.padding.bottom = max(0, p); return self }
    @discardableResult public mutating func setPl(_ p: Float) -> Self { layout.padding.left = max(0, p); return self }
    @discardableResult public mutating func setPr(_ p: Float) -> Self { layout.padding.right = max(0, p); return self }
    @discardableResult public mutating func setMx(_ m: Float) -> Self { layout.margin.left = m; layout.margin.right = m; return self }
    @discardableResult public mutating func setMy(_ m: Float) -> Self { layout.margin.top = m; layout.margin.bottom = m; return self }
    @discardableResult public mutating func setMt(_ m: Float) -> Self { layout.margin.top = m; return self }
    @discardableResult public mutating func setMb(_ m: Float) -> Self { layout.margin.bottom = m; return self }
    @discardableResult public mutating func setMl(_ m: Float) -> Self { layout.margin.left = m; return self }
    @discardableResult public mutating func setMr(_ m: Float) -> Self { layout.margin.right = m; return self }
    @discardableResult public mutating func setGap(_ g: Float) -> Self { let v = max(0, g); layout.rowGap = v; layout.columnGap = v; return self }
    @discardableResult public mutating func setGaps(_ row: Float, _ column: Float) -> Self { layout.rowGap = max(0, row); layout.columnGap = max(0, column); return self }
    @discardableResult public mutating func setMinW(_ w: Float) -> Self { layout.minWidth = .points(max(0, w)); return self }
    @discardableResult public mutating func setMaxW(_ w: Float) -> Self { layout.maxWidth = .points(max(0, w)); return self }
    @discardableResult public mutating func setMinH(_ h: Float) -> Self { layout.minHeight = .points(max(0, h)); return self }
    @discardableResult public mutating func setMaxH(_ h: Float) -> Self { layout.maxHeight = .points(max(0, h)); return self }
    @discardableResult public mutating func setCenter() -> Self { layout.alignItems = .center; layout.justifyContent = .center; return self }
    @discardableResult public mutating func setCenterY() -> Self { layout.alignItems = .center; return self }
    @discardableResult public mutating func setJustifyStart() -> Self { layout.justifyContent = .start; return self }
    @discardableResult public mutating func setJustifyCenter() -> Self { layout.justifyContent = .center; return self }
    @discardableResult public mutating func setJustifyEnd() -> Self { layout.justifyContent = .end; return self }
    @discardableResult public mutating func setJustifyBetween() -> Self { layout.justifyContent = .spaceBetween; return self }
    @discardableResult public mutating func setJustifyAround() -> Self { layout.justifyContent = .spaceAround; return self }
    @discardableResult public mutating func setJustifyEvenly() -> Self { layout.justifyContent = .spaceEvenly; return self }
    @discardableResult public mutating func setFlexWrap() -> Self { layout.wrap = true; return self }
    @discardableResult public mutating func setItemsStart() -> Self { layout.alignItems = .start; return self }
    @discardableResult public mutating func setItemsCenter() -> Self { layout.alignItems = .center; return self }
    @discardableResult public mutating func setItemsEnd() -> Self { layout.alignItems = .end; return self }
    @discardableResult public mutating func setItemsStretch() -> Self { layout.alignItems = .stretch; return self }
    @discardableResult public mutating func setSelfStart() -> Self { layout.alignSelf = .start; return self }
    @discardableResult public mutating func setSelfCenter() -> Self { layout.alignSelf = .center; return self }
    @discardableResult public mutating func setSelfEnd() -> Self { layout.alignSelf = .end; return self }
    @discardableResult public mutating func setSelfStretch() -> Self { layout.alignSelf = .stretch; return self }
    @discardableResult public mutating func setAbsolute(_ left: Float, _ top: Float) -> Self {
        layout.isAbsolute = true; layout.pinLeft = left; layout.pinTop = top; return self
    }
    @discardableResult public mutating func setPin(left: Float? = nil, top: Float? = nil, right: Float? = nil, bottom: Float? = nil) -> Self {
        layout.isAbsolute = true; layout.pinLeft = left; layout.pinTop = top; layout.pinRight = right; layout.pinBottom = bottom; return self
    }

    /// Reverse horizontal flex item order (`flex-direction: row-reverse`).
    public func rowReverse() -> Self {
        var copy = self
        copy.layout.direction = .rowReverse
        return copy
    }

    /// Reverse vertical flex item order (`flex-direction: column-reverse`).
    public func colReverse() -> Self {
        var copy = self
        copy.layout.direction = .columnReverse
        return copy
    }

    /// Wrap flex lines in reverse cross-axis order (`flex-wrap: wrap-reverse`).
    public func flexWrapReverse() -> Self {
        var copy = self
        copy.layout.wrap = true
        copy.layout.wrapReverse = true
        return copy
    }

    /// Distribute multi-line flex track lines along the cross axis (`align-content`).
    public func flexAlignContent(_ align: JustifyContent) -> Self {
        var copy = self
        copy.layout.alignContent = align
        return copy
    }

    /// Remove this node from layout (`display: none`).
    public func displayNone(_ hidden: Bool = true) -> Self {
        var copy = self
        copy.layout.displayNone = hidden
        return copy
    }

    /// Use CSS `box-sizing: content-box` instead of the default `border-box`.
    public func contentBox() -> Self {
        var copy = self
        copy.layout.boxSizingBorderBox = false
        return copy
    }

    /// Include this element's border thickness in its layout box room (snapped to device pixels).
    public func borderLayout(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.layout.borderLayout = enabled
        return copy
    }

    /// Reserve `width` logical points for a scroll container's scrollbar gutter.
    public func scrollbarWidth(_ width: Float) -> Self {
        var copy = self
        copy.layout.scrollbarWidth = max(0, width)
        return copy
    }

    /// Override parent cross-axis alignment for this child (`align-self: flex-start`).
    public func selfStart() -> Self { alignSelf(.start) }

    /// Override parent cross-axis alignment for this child (`align-self: center`).
    public func selfCenter() -> Self { alignSelf(.center) }

    /// Override parent cross-axis alignment for this child (`align-self: flex-end`).
    public func selfEnd() -> Self { alignSelf(.end) }

    /// Override parent cross-axis alignment for this child (`align-self: stretch`).
    public func selfStretch() -> Self { alignSelf(.stretch) }

    var isPixelSnapEnabled: Bool {
        pixelSnapEnabled
    }

    var scaleOrigin: Vec2 {
        (runtimeExtras["scaleOrigin"] as? Vec2) ?? Vec2(0.5, 0.5)
    }
}
