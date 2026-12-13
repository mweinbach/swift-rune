// MARK: - CSS Sizing 4 / Flexbox / Grid Aspect-Ratio Transfer After Min/Max Clamping

// Ports upstream `crates/rune-taffy/src/aspect.rs` (#1868):
// Clamps the ratio-determining axis against `minSize`/`maxSize` (and border-box
// padding+border floor) before transferring through `aspectRatio`, and ignores
// `aspectRatio` when both axes are definite. Nodes without `aspectRatio` pay
// zero extra work.

/// Active container context captured while solving a container node.
internal struct ContainerCtx: Sendable {
    var nodeId: NodeId
    var knownDimensions: Size<Float?>
    var knownDimensionsAreDefinite: Size<Bool>
    var parentSize: Size<Float?>
    var sizingMode: SizingMode

    @inline(__always)
    init(nodeId: NodeId, input: LayoutInput) {
        self.nodeId = nodeId
        self.knownDimensions = input.knownDimensions
        self.knownDimensionsAreDefinite = input.knownDimensionsAreDefinite
        self.parentSize = input.parentSize
        self.sizingMode = input.sizingMode
    }
}

/// Overridden `size` and `aspectRatio` for a leaf or container under `SizingMode.inherentSize`.
internal struct AspectOverride: Sendable {
    var size: Size<Dimension>
    var aspectRatio: Float?
}

/// Overridden flex-item fields for a flex child with `aspectRatio`.
internal struct FlexAspectOverride: Sendable {
    var size: Size<Dimension>
    var minSize: Size<Dimension>
    var flexBasis: Dimension
    var aspectRatio: Float?
}

/// Overridden grid-item fields for a grid child with `aspectRatio`.
internal struct GridAspectOverride: Sendable {
    var size: Size<Dimension>
    var minSize: Size<Dimension>
    var maxSize: Size<Dimension>
    var aspectRatio: Float?
}

@inline(__always)
private func roundDim(_ d: Dimension) -> Dimension {
    if case .length(let h) = d {
        return .length((h + 0.5).rounded(.down))
    }
    return d
}

@inline(__always)
private func paddingBorderSum(_ style: TaffyStyle, parentWidth: Float?) -> Size<Float> {
    let padding = style.resolvedPadding(parentWidth: parentWidth)
    let border = style.resolvedBorder(parentWidth: parentWidth)
    return padding.sumAxes + border.sumAxes
}

/// Resolves `aspectRatio` for a standalone leaf or container under `SizingMode.inherentSize`.
/// Returns `nil` immediately when `style.aspectRatio` is `nil` or needs no adjustment.
@inline(__always)
internal func containerAspectOverride(
    style: TaffyStyle,
    parentSize: Size<Float?>,
    knownDimensions: Size<Float?>,
    sizingMode: SizingMode
) -> AspectOverride? {
    guard sizingMode == .inherentSize else { return nil }
    guard let ratio = style.aspectRatio, ratio > 0, ratio.isFinite else { return nil }
    let rawSize = style.size
    let resW = rawSize.width.maybeResolve(parentSize.width)
    let resH = rawSize.height.maybeResolve(parentSize.height)
    let effW = knownDimensions.width ?? resW
    let effH = knownDimensions.height ?? resH

    switch (effW, effH) {
    case (.some, .some):
        return AspectOverride(size: rawSize, aspectRatio: nil)
    case (.none, .none):
        return nil
    case (.some, .none):
        guard let w = resW else { return nil }
        let minW = style.minSize.width.maybeResolve(parentSize.width)
        let maxW = style.maxSize.width.maybeResolve(parentSize.width)
        let floorW: Float = style.boxSizing == .borderBox
            ? paddingBorderSum(style, parentWidth: parentSize.width).width
            : 0
        let cw = Swift.max(maybeClamp(w, min: minW, max: maxW), floorW)
        return AspectOverride(
            size: Size(width: rawSize.width, height: .length(cw / ratio)),
            aspectRatio: nil
        )
    case (.none, .some):
        guard let h = resH else { return nil }
        let minH = style.minSize.height.maybeResolve(parentSize.height)
        let maxH = style.maxSize.height.maybeResolve(parentSize.height)
        let floorH: Float = style.boxSizing == .borderBox
            ? paddingBorderSum(style, parentWidth: parentSize.width).height
            : 0
        let ch = Swift.max(maybeClamp(h, min: minH, max: maxH), floorH)
        return AspectOverride(
            size: Size(width: .length(ch * ratio), height: rawSize.height),
            aspectRatio: nil
        )
    }
}

/// Computes the CSS-compliant aspect-ratio override for a flex child.
/// Returns `nil` immediately when `childStyle.aspectRatio` is `nil`.
internal func flexChildAspectOverride(
    dir: FlexDirection,
    nodeInnerSize: Size<Float?>,
    percentResolutionSize: Size<Float?>,
    childStyle: TaffyStyle,
    flexBasis rawFlexBasis: Dimension,
    roundHeight: Bool
) -> FlexAspectOverride? {
    guard let ratio = childStyle.aspectRatio, ratio > 0, ratio.isFinite else { return nil }
    if childStyle.isOutOfFlow || childStyle.boxGenerationMode == .none {
        return nil
    }
    let isRow = dir.isRow

    var rawSize = childStyle.size
    var rawMin = childStyle.minSize
    var rawMax = childStyle.maxSize
    var rawFb = rawFlexBasis
    if roundHeight {
        rawSize.height = roundDim(rawSize.height)
        rawMin.height = roundDim(rawMin.height)
        rawMax.height = roundDim(rawMax.height)
        rawFb = roundDim(rawFb)
    }

    let resMain = rawSize.main(direction: dir).maybeResolve(percentResolutionSize.main(direction: dir))
    let resCross = rawSize.cross(direction: dir).maybeResolve(percentResolutionSize.cross(direction: dir))

    switch (resMain, resCross) {
    case (.some, .some):
        return FlexAspectOverride(
            size: rawSize,
            minSize: rawMin,
            flexBasis: rawFb,
            aspectRatio: nil
        )
    case (.none, .none):
        return nil
    case (.none, .some(let crossVal)):
        let minCross = rawMin.cross(direction: dir).maybeResolve(percentResolutionSize.cross(direction: dir))
        let maxCross = rawMax.cross(direction: dir).maybeResolve(percentResolutionSize.cross(direction: dir))
        let floorCross: Float = childStyle.boxSizing == .borderBox
            ? paddingBorderSum(childStyle, parentWidth: nodeInnerSize.width).cross(direction: dir)
            : 0
        let clampedCross = Swift.max(maybeClamp(crossVal, min: minCross, max: maxCross), floorCross)
        var transferredMain = isRow ? (clampedCross * ratio) : (clampedCross / ratio)

        let fbResolved = rawFb.maybeResolve(percentResolutionSize.main(direction: dir))
        let fbIsDefinite = fbResolved != nil
        let maxMain = rawMax.main(direction: dir).maybeResolve(percentResolutionSize.main(direction: dir))

        if fbIsDefinite {
            var minSize = rawMin
            let overflowMain = isRow ? childStyle.overflow.x : childStyle.overflow.y
            if rawMin.main(direction: dir).isAuto && (overflowMain == .visible || overflowMain == .clip) {
                let autoMin = maybeMin(transferredMain, maxMain) ?? transferredMain
                var d = Dimension.length(autoMin)
                if roundHeight && !isRow { d = roundDim(d) }
                minSize.setMain(d, direction: dir)
            }
            return FlexAspectOverride(
                size: rawSize,
                minSize: minSize,
                flexBasis: rawFb,
                aspectRatio: nil
            )
        }

        if childStyle.flexGrow == 0 && childStyle.flexShrink == 0 {
            let minMain = rawMin.main(direction: dir).maybeResolve(percentResolutionSize.main(direction: dir))
            transferredMain = maybeClamp(transferredMain, min: minMain, max: maxMain)
        }
        var size = rawSize
        var mainDim = Dimension.length(transferredMain)
        if roundHeight && !isRow { mainDim = roundDim(mainDim) }
        size.setMain(mainDim, direction: dir)

        // An unresolvable percentage flex-basis behaves as `content` per CSS Flexbox §9.2.3.B,
        // so the transferred main size is used as flex base size.
        let flexBasis: Dimension
        if case .percent = rawFb {
            flexBasis = .auto
        } else {
            flexBasis = rawFb
        }

        return FlexAspectOverride(
            size: size,
            minSize: rawMin,
            flexBasis: flexBasis,
            aspectRatio: nil
        )
    case (.some(let mainVal), .none):
        if childStyle.flexGrow != 0 || childStyle.flexShrink != 0 {
            return nil
        }
        let minMain = rawMin.main(direction: dir).maybeResolve(percentResolutionSize.main(direction: dir))
        let maxMain = rawMax.main(direction: dir).maybeResolve(percentResolutionSize.main(direction: dir))
        let floorMain: Float = childStyle.boxSizing == .borderBox
            ? paddingBorderSum(childStyle, parentWidth: nodeInnerSize.width).main(direction: dir)
            : 0
        let clampedMain = Swift.max(maybeClamp(mainVal, min: minMain, max: maxMain), floorMain)
        if abs(clampedMain - mainVal) == 0 {
            return nil
        }
        // Keep the cross dimension `.auto` so `align-self: stretch` items still stretch across
        // their flex line.
        var size = rawSize
        var mainDim = Dimension.length(clampedMain)
        if roundHeight && !isRow { mainDim = roundDim(mainDim) }
        size.setMain(mainDim, direction: dir)
        return FlexAspectOverride(
            size: size,
            minSize: rawMin,
            flexBasis: rawFb,
            aspectRatio: ratio
        )
    }
}

/// Computes the CSS-compliant aspect-ratio override for a grid item.
/// Returns `nil` immediately when `childStyle.aspectRatio` is `nil`.
internal func gridChildAspectOverride(_ childStyle: TaffyStyle) -> GridAspectOverride? {
    guard let ratio = childStyle.aspectRatio, ratio > 0, ratio.isFinite else { return nil }
    if childStyle.isOutOfFlow || childStyle.boxGenerationMode == .none {
        return nil
    }
    let rawSize = childStyle.size
    let rawMin = childStyle.minSize
    let rawMax = childStyle.maxSize
    let wDef: Bool = switch rawSize.width {
    case .length, .percent: true
    default: false
    }
    let hDef: Bool = switch rawSize.height {
    case .length, .percent: true
    default: false
    }

    switch (wDef, hDef) {
    case (true, true):
        return GridAspectOverride(
            size: rawSize,
            minSize: rawMin,
            maxSize: rawMax,
            aspectRatio: nil
        )
    case (false, false):
        return nil
    case (true, false):
        let pbW: Float = childStyle.boxSizing == .borderBox
            ? paddingBorderSum(childStyle, parentWidth: nil).width
            : 0
        let minW = rawMin.width.maybeResolve(nil)
        let maxW = rawMax.width.maybeResolve(nil)
        if case .length(let w) = rawSize.width,
           (rawMin.width.isAuto || minW != nil) && (rawMax.width.isAuto || maxW != nil)
        {
            let cw = Swift.max(maybeClamp(w, min: minW, max: maxW), pbW)
            return GridAspectOverride(
                size: Size(width: rawSize.width, height: .length(cw / ratio)),
                minSize: rawMin,
                maxSize: rawMax,
                aspectRatio: nil
            )
        }
        // Percentage width with length limits: transfer the clamped cross limit into the auto
        // axis so track sizing and final placement clamp height even when `maxSize.height` is auto.
        var minSize = rawMin
        var maxSize = rawMax
        var changed = false
        if let mw = maxW {
            let effectiveMaxW = Swift.max(maybeMax(mw, minW) ?? mw, pbW)
            let transferredMaxH = effectiveMaxW / ratio
            switch rawMax.height {
            case .auto:
                maxSize.height = .length(transferredMaxH)
                changed = true
            case .length(let existing) where transferredMaxH < existing:
                maxSize.height = .length(transferredMaxH)
                changed = true
            default:
                break
            }
        }
        if let mw = minW {
            let transferredMinH = Swift.max(mw, pbW) / ratio
            switch rawMin.height {
            case .auto:
                minSize.height = .length(transferredMinH)
                changed = true
            case .length(let existing) where transferredMinH > existing:
                minSize.height = .length(transferredMinH)
                changed = true
            default:
                break
            }
        }
        return changed
            ? GridAspectOverride(size: rawSize, minSize: minSize, maxSize: maxSize, aspectRatio: ratio)
            : nil
    case (false, true):
        let pbH: Float = childStyle.boxSizing == .borderBox
            ? paddingBorderSum(childStyle, parentWidth: nil).height
            : 0
        let minH = rawMin.height.maybeResolve(nil)
        let maxH = rawMax.height.maybeResolve(nil)
        if case .length(let h) = rawSize.height,
           (rawMin.height.isAuto || minH != nil) && (rawMax.height.isAuto || maxH != nil)
        {
            let ch = Swift.max(maybeClamp(h, min: minH, max: maxH), pbH)
            return GridAspectOverride(
                size: Size(width: .length(ch * ratio), height: rawSize.height),
                minSize: rawMin,
                maxSize: rawMax,
                aspectRatio: nil
            )
        }
        var minSize = rawMin
        var maxSize = rawMax
        var changed = false
        if let mh = maxH {
            let effectiveMaxH = Swift.max(maybeMax(mh, minH) ?? mh, pbH)
            let transferredMaxW = effectiveMaxH * ratio
            switch rawMax.width {
            case .auto:
                maxSize.width = .length(transferredMaxW)
                changed = true
            case .length(let existing) where transferredMaxW < existing:
                maxSize.width = .length(transferredMaxW)
                changed = true
            default:
                break
            }
        }
        if let mh = minH {
            let transferredMinW = Swift.max(mh, pbH) * ratio
            switch rawMin.width {
            case .auto:
                minSize.width = .length(transferredMinW)
                changed = true
            case .length(let existing) where transferredMinW > existing:
                minSize.width = .length(transferredMinW)
                changed = true
            default:
                break
            }
        }
        return changed
            ? GridAspectOverride(size: rawSize, minSize: minSize, maxSize: maxSize, aspectRatio: ratio)
            : nil
    }
}

/// Thin style wrapper overriding `size` and `aspectRatio` for leaves and containers.
internal struct AspectStyle:
    CoreLayoutStyle,
    FlexboxContainerLayoutStyle,
    BlockContainerLayoutStyle,
    GridContainerLayoutStyle
{
    let style: TaffyStyle
    let aspect: AspectOverride?

    var boxGenerationMode: BoxGenerationMode { style.boxGenerationMode }
    var isBlock: Bool { style.isBlock }
    var isCompressibleReplaced: Bool { style.isCompressibleReplaced }
    var isReplaced: Bool { style.isReplaced }
    var boxSizing: BoxSizing { style.boxSizing }
    var direction: Direction { style.direction }
    var overflow: Point<Overflow> { style.overflow }
    var scrollbarWidth: Float { style.scrollbarWidth }
    var position: Position { style.position }
    var inset: Rect<LengthPercentageAuto> { style.inset }
    var size: Size<Dimension> { aspect?.size ?? style.size }
    var minSize: Size<Dimension> { style.minSize }
    var maxSize: Size<Dimension> { style.maxSize }
    var aspectRatio: Float? { aspect != nil ? aspect!.aspectRatio : style.aspectRatio }
    var margin: Rect<LengthPercentageAuto> { style.margin }
    var padding: Rect<LengthPercentage> { style.padding }
    var border: Rect<LengthPercentage> { style.border }
    var contain: Contain { style.contain }

    var flexDirection: FlexDirection { style.flexDirection }
    var flexWrap: FlexWrap { style.flexWrap }
    var gap: Size<LengthPercentage> { style.gap }
    var alignContent: AlignContent? { style.alignContent }
    var alignItems: AlignItems? { style.alignItems }
    var justifyContent: JustifyContent? { style.justifyContent }

    var textAlign: TextAlign { style.textAlign }
    var justifyItems: JustifyItems? { style.justifyItems }

    var gridTemplateRows: [GridTemplateComponent] { style.gridTemplateRows }
    var gridTemplateColumns: [GridTemplateComponent] { style.gridTemplateColumns }
    var gridAutoRows: [TrackSizingFunction] { style.gridAutoRows }
    var gridAutoColumns: [TrackSizingFunction] { style.gridAutoColumns }
    var gridAutoFlow: GridAutoFlow { style.gridAutoFlow }
    var gridTemplateAreas: [GridTemplateArea] { style.gridTemplateAreas }
    var gridTemplateRowNames: [[String]] { style.gridTemplateRowNames }
    var gridTemplateColumnNames: [[String]] { style.gridTemplateColumnNames }
}

/// Thin style wrapper overriding grid-item sizing fields for grid children with `aspectRatio`.
internal struct GridChildStyle: CoreLayoutStyle, GridItemLayoutStyle {
    let style: TaffyStyle
    let aspect: GridAspectOverride?

    var boxGenerationMode: BoxGenerationMode { style.boxGenerationMode }
    var isBlock: Bool { style.isBlock }
    var isCompressibleReplaced: Bool { style.isCompressibleReplaced }
    var isReplaced: Bool { style.isReplaced }
    var boxSizing: BoxSizing { style.boxSizing }
    var direction: Direction { style.direction }
    var overflow: Point<Overflow> { style.overflow }
    var scrollbarWidth: Float { style.scrollbarWidth }
    var position: Position { style.position }
    var inset: Rect<LengthPercentageAuto> { style.inset }
    var size: Size<Dimension> { aspect?.size ?? style.size }
    var minSize: Size<Dimension> { aspect?.minSize ?? style.minSize }
    var maxSize: Size<Dimension> { aspect?.maxSize ?? style.maxSize }
    var aspectRatio: Float? { aspect != nil ? aspect!.aspectRatio : style.aspectRatio }
    var margin: Rect<LengthPercentageAuto> { style.margin }
    var padding: Rect<LengthPercentage> { style.padding }
    var border: Rect<LengthPercentage> { style.border }
    var contain: Contain { style.contain }

    var gridRow: Line<GridPlacement> { style.gridRow }
    var gridColumn: Line<GridPlacement> { style.gridColumn }
    var alignSelf: AlignSelf? { style.alignSelf }
    var justifySelf: JustifySelf? { style.justifySelf }
}

/// Core leaf layout computation shared by `computeLeafLayout(_:style:measureFunction:)` and
/// `LayoutTree`'s internal leaf layout pass.
internal func computeLeafLayoutCore(
    input: LayoutInput,
    style: TaffyStyle,
    measure: (LayoutInput) -> LayoutOutput
) -> LayoutOutput {
    let parentSize = input.parentSize
    let padding = style.resolvedPadding(parentWidth: parentSize.width)
    let border = style.resolvedBorder(parentWidth: parentSize.width)
    let pbSum = padding.sumAxes + border.sumAxes
    let adj = style.contentBoxAdjustment(paddingBorderSum: pbSum)

    // Scrollbar reservation if scroll overflow
    let scrollbarSize = Size<Float>(
        width: style.overflow.y == .scroll ? style.scrollbarWidth : 0,
        height: style.overflow.x == .scroll ? style.scrollbarWidth : 0
    )

    // Pre-clamp a single definite axis against min/max before transferring through aspectRatio
    // (and drop aspectRatio when both axes are definite) under SizingMode.inherentSize.
    let aspectOv: AspectOverride? = style.aspectRatio != nil
        ? containerAspectOverride(
            style: style,
            parentSize: parentSize,
            knownDimensions: input.knownDimensions,
            sizingMode: input.sizingMode
        )
        : nil

    // A content-size query measures the leaf's contribution before the parent
    // applies its size constraints. Parent-supplied dimensions still apply.
    let inherent = input.sizingMode == .inherentSize
    let effectiveSize = aspectOv?.size ?? style.size
    let resolvedMin = inherent ? style.resolveMinSize(parent: parentSize, adjustment: adj) : .none
    let resolvedMax = inherent ? style.resolveMaxSize(parent: parentSize, adjustment: adj) : .none
    let aspectRatio: Float? = inherent
        ? (aspectOv != nil ? aspectOv!.aspectRatio : style.aspectRatio)
        : nil

    var known = input.knownDimensions
    if inherent {
        if known.width == nil {
            known.width = effectiveSize.width.maybeResolve(parentSize.width).map { $0 + adj.width }
        }
        if known.height == nil {
            known.height = effectiveSize.height.maybeResolve(parentSize.height).map { $0 + adj.height }
        }
    }

    // Clamp known dimensions
    if let w = known.width {
        known.width = maybeClamp(w, min: resolvedMin.width, max: resolvedMax.width)
    }
    if let h = known.height {
        known.height = maybeClamp(h, min: resolvedMin.height, max: resolvedMax.height)
    }

    // Apply aspect ratio (when one axis came from parent knownDimensions without style override)
    if let ratio = aspectRatio, ratio > 0, ratio.isFinite {
        if style.boxSizing == .contentBox {
            let boxKnown = Size<Float?>(
                width: known.width.map { Swift.max(0, $0 - adj.width) },
                height: known.height.map { Swift.max(0, $0 - adj.height) }
            )
            let ratioed = applyAspectRatio(boxKnown, ratio)
            known = Size(
                width: known.width ?? ratioed.width.map { $0 + adj.width },
                height: known.height ?? ratioed.height.map { $0 + adj.height }
            )
        } else {
            known = applyAspectRatio(known, ratio)
        }
    }

    let margin = style.resolvedMarginOrZero(parentWidth: parentSize.width)
    let topMargin = input.verticalMarginsAreCollapsible.start ? CollapsibleMarginSet.fromMargin(margin.top) : .zero
    let bottomMargin = input.verticalMarginsAreCollapsible.end ? CollapsibleMarginSet.fromMargin(margin.bottom) : .zero

    // The real layout pass still needs intrinsic content and the measured text baseline.
    if input.runMode == .computeSize, let w = known.width, let h = known.height {
        let clampedSize = Size(
            width: maybeClamp(Swift.max(w, pbSum.width + scrollbarSize.width), min: resolvedMin.width, max: resolvedMax.width),
            height: maybeClamp(Swift.max(h, pbSum.height + scrollbarSize.height), min: resolvedMin.height, max: resolvedMax.height)
        )
        return LayoutOutput(
            size: clampedSize,
            contentSize: clampedSize,
            firstBaselines: Point(x: nil, y: nil),
            topMargin: topMargin,
            bottomMargin: bottomMargin,
            marginsCanCollapseThrough: clampedSize.height == 0 && padding.top == 0 && padding.bottom == 0 && border.top == 0 && border.bottom == 0
        )
    }

    // Definite available space describes the border box. Measure the
    // constrained content area so a leaf wrapping at a max-width reports
    // the same height as it will at its final layout width.
    let avail = Size(
        width: input.availableSpace.width.maybeSet(known.width).mapDefiniteValue {
            let outer = maybeClamp($0, min: resolvedMin.width, max: resolvedMax.width)
            return Swift.max(0, outer - (pbSum.width + scrollbarSize.width))
        },
        height: input.availableSpace.height.maybeSet(known.height).mapDefiniteValue {
            let outer = maybeClamp($0, min: resolvedMin.height, max: resolvedMax.height)
            return Swift.max(0, outer - (pbSum.height + scrollbarSize.height))
        }
    )
    let contentKnown = Size(
        width: known.width.map { Swift.max(0, $0 - pbSum.width - scrollbarSize.width) },
        height: known.height.map { Swift.max(0, $0 - pbSum.height - scrollbarSize.height) }
    )

    let measureInput = LayoutInput(
        runMode: input.runMode,
        sizingMode: input.sizingMode,
        axis: input.axis,
        knownDimensions: contentKnown,
        knownDimensionsAreDefinite: input.knownDimensionsAreDefinite,
        parentSize: parentSize,
        availableSpace: avail,
        verticalMarginsAreCollapsible: input.verticalMarginsAreCollapsible
    )

    let measured = measure(measureInput)
    let measuredTotal = Size(
        width: measured.size.width + pbSum.width + scrollbarSize.width,
        height: measured.size.height + pbSum.height + scrollbarSize.height
    )

    let size = Size(
        width: maybeClamp(Swift.max(known.width ?? measuredTotal.width, pbSum.width), min: resolvedMin.width, max: resolvedMax.width),
        height: maybeClamp(Swift.max(known.height ?? measuredTotal.height, pbSum.height), min: resolvedMin.height, max: resolvedMax.height)
    )
    let canCollapseThrough = size.height == 0 && padding.top == 0 && padding.bottom == 0 && border.top == 0 && border.bottom == 0 && measured.size.height == 0

    return LayoutOutput(
        size: size,
        contentSize: measuredTotal,
        firstBaselines: measured.firstBaselines,
        lastBaselines: measured.lastBaselines,
        scrollOverflowOrigin: measured.scrollOverflowOrigin,
        topMargin: topMargin,
        bottomMargin: bottomMargin,
        marginsCanCollapseThrough: canCollapseThrough
    )
}

/// Runs leaf layout computation, clamping a single definite axis against `minSize`/`maxSize`
/// before transferring through `aspectRatio` (and ignoring `aspectRatio` when both axes are
/// definite) under `SizingMode.inherentSize`. Leaves without `aspectRatio` run straight through
/// with no extra work (matching upstream `rune_taffy::compute_leaf_layout`).
@inline(__always)
public func computeLeafLayout(
    _ inputs: LayoutInput,
    style: TaffyStyle,
    measureFunction: (Size<Float?>, Size<AvailableSpace>) -> Size<Float>
) -> LayoutOutput {
    computeLeafLayoutCore(input: inputs, style: style) { measureInput in
        let measuredSize = measureFunction(measureInput.knownDimensions, measureInput.availableSpace)
        return LayoutOutput.fromOuterSize(measuredSize)
    }
}
