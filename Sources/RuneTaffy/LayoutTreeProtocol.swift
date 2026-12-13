// MARK: - NodeId & MeasureFunc

/// Opaque node identifier in `TaffyTree` or `LayoutStore`.
public struct NodeId: Sendable, Equatable, Hashable, Comparable {
    public let rawValue: UInt64

    @inlinable
    public init(_ rawValue: UInt64) {
        self.rawValue = rawValue
    }

    @inlinable
    public var index: Int {
        Int(truncatingIfNeeded: rawValue & 0xFFFF_FFFF)
    }

    @inlinable
    public var generation: UInt32 {
        UInt32(truncatingIfNeeded: rawValue >> 32)
    }

    @inlinable
    public static func make(index: Int, generation: UInt32) -> NodeId {
        NodeId((UInt64(generation) << 32) | UInt64(UInt32(truncatingIfNeeded: index)))
    }

    @inlinable
    public static func < (lhs: NodeId, rhs: NodeId) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Custom measurement callback for leaf nodes.
public typealias MeasureFunc = @Sendable (
    _ knownDimensions: Size<Float?>,
    _ availableSpace: Size<AvailableSpace>,
    _ style: TaffyStyle
) -> Size<Float>

/// Simplified measurement callback taking only `AvailableSpace`.
public typealias SimpleMeasureFunc = @Sendable (_ availableSpace: Size<AvailableSpace>) -> Size<Float>

// MARK: - Internal LayoutTree Abstraction

internal protocol LayoutTree: AnyObject {
    var containerDepth: Int { get set }
    func childCount(_ node: NodeId) -> Int
    func childId(_ node: NodeId, at index: Int) -> NodeId
    func style(_ node: NodeId) -> TaffyStyle
    func unroundedLayout(_ node: NodeId) -> Layout
    func setUnroundedLayout(_ node: NodeId, _ layout: Layout)
    func setFinalLayout(_ node: NodeId, _ layout: Layout)
    func setDetailedGridInfo(_ node: NodeId, _ info: DetailedGridInfo)
    func cacheClear(_ node: NodeId)
    func cacheGet(_ node: NodeId, _ input: LayoutInput) -> LayoutOutput?
    func cacheStore(_ node: NodeId, _ input: LayoutInput, _ output: LayoutOutput)
    func measureLeafNode(_ node: NodeId, _ style: TaffyStyle, _ input: LayoutInput) -> LayoutOutput
}

// MARK: - Block Context for Margin Collapsing

internal struct BlockContext {
    var margin: CollapsibleMarginSet = .zero
}

extension LayoutTree {
    /// Visit parents before their children, carrying the parent's result down each branch.
    func visitSubtree<Context>(_ root: NodeId, inheriting initial: Context, _ visit: (NodeId, Context) -> Context) {
        var pending = [(root, initial)]
        while let (node, inherited) = pending.popLast() {
            let context = visit(node, inherited)
            for index in (0..<childCount(node)).reversed() {
                pending.append((childId(node, at: index), context))
            }
        }
    }
}

// MARK: - Core Layout Dispatch

extension Rect where T == LengthPercentageAuto {
    func relativeOffset(in parent: Size<Float?>, rtl: Bool) -> Point<Float> {
        let fromLeft = left.maybeResolve(parent.width)
        let fromRight = right.maybeResolve(parent.width).map { -$0 }
        return Point(x: (rtl ? fromRight ?? fromLeft : fromLeft ?? fromRight) ?? 0,
                     y: top.maybeResolve(parent.height) ?? -bottom.resolveOrZero(parent.height))
    }
}

internal func computeRootLayout<Tree: LayoutTree>(
    tree: Tree,
    root: NodeId,
    availableSpace: Size<AvailableSpace>
) {
    let rootStyle = tree.style(root)
    let parentSize = availableSpace.intoOptions()

    let padding = rootStyle.resolvedPadding(parentWidth: parentSize.width)
    let border = rootStyle.resolvedBorder(parentWidth: parentSize.width)
    let margin = rootStyle.resolvedMarginOrZero(parentWidth: parentSize.width)
    let pbSum = padding.sumAxes + border.sumAxes
    let adj = rootStyle.contentBoxAdjustment(paddingBorderSum: pbSum)

    let aspectOv: AspectOverride? = rootStyle.aspectRatio != nil
        ? containerAspectOverride(
            style: rootStyle,
            parentSize: parentSize,
            knownDimensions: .none,
            sizingMode: .inherentSize
        )
        : nil
    let styleSize = aspectOv?.size ?? rootStyle.size
    let effectiveRatio: Float? = aspectOv != nil ? aspectOv!.aspectRatio : rootStyle.aspectRatio
    let minSize = rootStyle.minSize
    let maxSize = rootStyle.maxSize

    let resolvedMinW = minSize.width.maybeResolve(parentSize.width).map { $0 + adj.width }
    let resolvedMaxW = maxSize.width.maybeResolve(parentSize.width).map { $0 + adj.width }
    let resolvedMinH = minSize.height.maybeResolve(parentSize.height).map { $0 + adj.height }
    let resolvedMaxH = maxSize.height.maybeResolve(parentSize.height).map { $0 + adj.height }

    var knownW = styleSize.width.maybeResolve(parentSize.width).map {
        maybeClamp($0 + adj.width, min: resolvedMinW, max: resolvedMaxW)
    }
    var knownH = styleSize.height.maybeResolve(parentSize.height).map {
        maybeClamp($0 + adj.height, min: resolvedMinH, max: resolvedMaxH)
    }

    // Apply aspect ratio on root if one dimension is known
    if let ratio = effectiveRatio, ratio > 0, ratio.isFinite {
        if rootStyle.boxSizing == .contentBox {
            let boxKnown = Size<Float?>(
                width: knownW.map { Swift.max(0, $0 - adj.width) },
                height: knownH.map { Swift.max(0, $0 - adj.height) }
            )
            let withRatio = applyAspectRatio(boxKnown, ratio)
            knownW = knownW ?? withRatio.width.map { $0 + adj.width }
            knownH = knownH ?? withRatio.height.map { $0 + adj.height }
        } else {
            let withRatio = applyAspectRatio(Size(width: knownW, height: knownH), ratio)
            knownW = withRatio.width
            knownH = withRatio.height
        }
    }

    let input = LayoutInput(
        runMode: .performLayout,
        sizingMode: .inherentSize,
        axis: .both,
        knownDimensions: Size(width: knownW, height: knownH),
        knownDimensionsAreDefinite: .true,
        parentSize: parentSize,
        availableSpace: Size(width: availableSpace.width.maybeSub(margin.horizontalSum).maybeMax(0),
                             height: availableSpace.height.maybeSub(margin.verticalSum).maybeMax(0)),
        verticalMarginsAreCollapsible: .false
    )

    let output = computeNodeLayout(tree: tree, node: root, input: input)

    // The initial containing block positions the root's margin box from its inline-start edge.
    let rtl = rootStyle.direction == .rtl
    var location = Point(x: margin.left, y: margin.top)
    if rtl, let width = parentSize.width { location.x = width - output.size.width - margin.right }
    if rootStyle.position == .relative {
        let offset = rootStyle.inset.relativeOffset(in: parentSize, rtl: rtl)
        location.x += offset.x
        location.y += offset.y
    }
    let rootLayout = Layout(
        order: 0,
        location: location,
        size: output.size,
        contentSize: output.contentSize,
        scrollbarSize: .zero,
        border: border,
        padding: padding,
        margin: margin
    )
    tree.setUnroundedLayout(root, rootLayout)
}

internal func computeHiddenLayout<Tree: LayoutTree>(tree: Tree, node: NodeId) -> LayoutOutput {
    tree.visitSubtree(node, inheriting: ()) { child, _ in
        tree.cacheClear(child)
        tree.setUnroundedLayout(child, .zero)
    }
    return .hidden
}

/// Available border-box width to clamp an auto-width flex row against under CSS fit-content sizing.
///
/// Matches upstream `crates/rune-taffy/src/view.rs` (`fit_content_row_limit`, #1654):
/// non-stretched auto-width flex rows under definite available width clamp to
/// `min(max-content, max(min-content, avail))` so flexible children shrink and wrap.
@inline(__always)
internal func fitContentRowLimit(style: TaffyStyle, input: LayoutInput) -> Float? {
    guard style.flexDirection.isRow, input.knownDimensions.width == nil else {
        return nil
    }
    guard case .definite(let availW) = input.availableSpace.width else {
        return nil
    }
    if input.sizingMode == .inherentSize {
        switch style.size.width {
        case .auto, .fitContent:
            break
        case .percent where input.parentSize.width == nil:
            break
        default:
            return nil
        }
        let heightDefinite: Bool
        if input.knownDimensions.height != nil {
            heightDefinite = true
        } else {
            switch style.size.height {
            case .length: heightDefinite = true
            case .percent: heightDefinite = input.parentSize.height != nil
            default: heightDefinite = false
            }
        }
        if style.aspectRatio != nil && heightDefinite {
            return nil
        }
    }
    return availW
}

internal func computeNodeLayout<Tree: LayoutTree>(
    tree: Tree,
    node: NodeId,
    input: LayoutInput,
    blockContext: UnsafeMutablePointer<BlockContext>? = nil
) -> LayoutOutput {
    if input.runMode == .performHiddenLayout {
        return computeHiddenLayout(tree: tree, node: node)
    }

    if let cached = tree.cacheGet(node, input) {
        return cached
    }

    let style = tree.style(node)
    let hasChildren = tree.childCount(node) > 0
    let fitRowAvail: Float? = (style.display == .flex && hasChildren)
        ? fitContentRowLimit(style: style, input: input)
        : nil

    var output: LayoutOutput
    switch (style.display, hasChildren) {
    case (.none, _):
        let hidden = computeHiddenLayout(tree: tree, node: node)
        tree.cacheStore(node, input, hidden)
        return hidden
    case (.block, true), (.flowRoot, true), (.flex, true), (.grid, true):
        let previousDepth = tree.containerDepth
        let nextDepth = previousDepth + 1
        output = maybeGrowContainerStack(depth: nextDepth) { grew in
            tree.containerDepth = grew ? 1 : nextDepth
            defer { tree.containerDepth = previousDepth }
            var out: LayoutOutput
            var hasOutOfFlow = false
            switch style.display {
            case .block:
                (out, hasOutOfFlow) = computeBlockLayout(tree: tree, node: node, style: style, input: input, blockContext: blockContext)
            case .flowRoot:
                (out, hasOutOfFlow) = computeBlockLayout(tree: tree, node: node, style: style, input: input, blockContext: nil)
            case .flex:
                var r: LayoutOutput
                (r, hasOutOfFlow) = computeFlexboxLayout(tree: tree, node: node, style: style, input: input)
                if let availW = fitRowAvail, r.size.width > availW {
                    let minInputs = LayoutInput(
                        runMode: .computeSize,
                        sizingMode: input.sizingMode,
                        axis: .horizontal,
                        knownDimensions: input.knownDimensions,
                        knownDimensionsAreDefinite: input.knownDimensionsAreDefinite,
                        parentSize: input.parentSize,
                        availableSpace: Size(width: .minContent, height: input.availableSpace.height),
                        verticalMarginsAreCollapsible: input.verticalMarginsAreCollapsible
                    )
                    let minW = computeFlexboxLayout(tree: tree, node: node, style: style, input: minInputs).0.size.width
                    let clampedW = Swift.min(r.size.width, Swift.max(availW, minW))
                    if clampedW < r.size.width {
                        if input.runMode == .computeSize && input.axis == .horizontal {
                            r = LayoutOutput.fromOuterSize(Size(width: clampedW, height: 0))
                        } else {
                            let clampedInputs = LayoutInput(
                                runMode: input.runMode,
                                sizingMode: input.sizingMode,
                                axis: input.axis,
                                knownDimensions: Size(width: clampedW, height: input.knownDimensions.height),
                                knownDimensionsAreDefinite: Size(width: true, height: input.knownDimensionsAreDefinite.height),
                                parentSize: input.parentSize,
                                availableSpace: input.availableSpace,
                                verticalMarginsAreCollapsible: input.verticalMarginsAreCollapsible
                            )
                            (r, hasOutOfFlow) = computeFlexboxLayout(tree: tree, node: node, style: style, input: clampedInputs)
                        }
                    }
                }
                out = r
            case .grid:
                (out, hasOutOfFlow) = computeGridLayout(tree: tree, node: node, style: style, input: input)
            case .none:
                out = .hidden
            }
            if input.runMode == .performLayout && hasOutOfFlow {
                computeOutOfFlowLayout(tree: tree, node: node, parentStyle: style, containerOutput: &out)
            }
            return out
        }
    case (_, false):
        output = computeLeafLayout(tree: tree, node: node, style: style, input: input)
    }

    if style.contain.contains(.layout) {
        output.firstBaselines = Point(x: nil, y: nil)
        output.lastBaselines = Point(x: nil, y: nil)
    }
    tree.cacheStore(node, input, output)
    return output
}

// MARK: - Leaf Layout

internal func computeLeafLayout<Tree: LayoutTree>(
    tree: Tree,
    node: NodeId,
    style: TaffyStyle,
    input: LayoutInput
) -> LayoutOutput {
    computeLeafLayoutCore(input: input, style: style) { measureInput in
        tree.measureLeafNode(node, style, measureInput)
    }
}

// MARK: - Size<Float> + Operator

@inlinable
internal func + (lhs: Size<Float>, rhs: Size<Float>) -> Size<Float> {
    Size(width: lhs.width + rhs.width, height: lhs.height + rhs.height)
}

@inlinable
internal func - (lhs: Size<Float>, rhs: Size<Float>) -> Size<Float> {
    Size(width: lhs.width - rhs.width, height: lhs.height - rhs.height)
}
