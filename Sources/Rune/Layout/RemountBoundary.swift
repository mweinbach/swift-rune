import RuneMotion
import struct RuneTaffy.SlotId

/// A scrollport with independent geometry can solve all of its changed
/// virtual windows together without revisiting its siblings. Reasons below are disjoint for one commit, even
/// when row measurement makes the runtime retry before publishing.
enum RemountBoundaryBlocker: Error {
    case multiOrItems, sizingOrEpoch, scrollport, boundaryStyle
    case interiorHazard, postCheck
    case layoutRead, scrollportState, exteriorHazard, interiorCrossing
    case ancestorHazard, overlayPortal, shadowCheck

    func record(_ counts: inout RemountBlockerCounts) {
        switch self {
        case .multiOrItems: counts.multiOrItems &+= 1; return
        case .sizingOrEpoch: counts.sizingOrEpoch &+= 1; return
        case .scrollport: counts.scrollport &+= 1; return
        case .boundaryStyle: counts.boundaryStyle &+= 1; return
        case .interiorHazard: counts.interiorHazard &+= 1; return
        case .postCheck: counts.postCheck &+= 1; return
        case .layoutRead: counts.crossBoundaryReasons.layoutRead &+= 1
        case .scrollportState: counts.crossBoundaryReasons.scrollportState &+= 1
        case .exteriorHazard: counts.crossBoundaryReasons.exteriorHazard &+= 1
        case .interiorCrossing: counts.crossBoundaryReasons.interiorHazard &+= 1
        case .ancestorHazard: counts.crossBoundaryReasons.ancestorHazard &+= 1
        case .overlayPortal: counts.crossBoundaryReasons.overlayPortal &+= 1
        case .shadowCheck: counts.crossBoundaryReasons.shadowCheck &+= 1
        }
        counts.crossBoundary &+= 1
    }
}

struct RemountBoundaryGeometry {
    let root: LayoutEngine.ResultNode
    let viewport: Vec2
    let scale: Float
    let textEpoch: UInt64
}

/// The subtree has its own retained Taffy store. A failed trial never mutates
/// exterior geometry or installs the candidate's text records.
final class RemountBoundaryCache {
    var previous: RemountBoundaryGeometry?
    var nested: RetainedLayoutCoordinator?
    var admitted = false
    var empty = false
    var blocker: RemountBoundaryBlocker?
    #if DEBUG
    var forceFullSolve = false
    var beforeValidation: (() -> Void)?
    #endif

    var rootSlot: SlotId?

    func beginCommit() {
        admitted = false
        empty = false
        blocker = nil
    }

    func record(_ stats: inout VirtualRemountDiagnostics) -> String {
        if let blocker { blocker.record(&stats.blockers) }
        if admitted && blocker == nil {
            if empty { return "remount_empty" }
            stats.bounded &+= 1
            return "remount_bounded"
        }
        return "remount_full"
    }
}

private struct BoundaryReads {
    struct Exterior {
        let selector: String
        let checkHighlights: Bool
    }

    struct Node {
        let key: String?
        let parent: Int?
    }

    struct Projection {
        var path: String
        var entries: [LayoutReadEntry] = []
    }

    var projected: [NodeId: Projection] = [:]
    var exterior: [Exterior] = []
    var anchorKeys: Set<String> = []
}

/// Only windows whose contents changed participate in the scope decision.
/// A list under another scrollport can remain untouched in the exterior.
private struct BoundaryPlans {
    var scroll: Int?
    var projectedLists: Set<Int> = []
    var windows: [NodeId: String] = [:]
}

private extension LayoutStyle {
    func fixedEdges() -> Bool {
        for sides in [padding, border, margin] {
            if !sides.left.isFinite || !sides.top.isFinite || !sides.right.isFinite || !sides.bottom.isFinite { return false }
        }
        return true
    }

    /// Flex percentages resolve in the parent's content box. Absolute
    /// offsets instead use its padding box. Preserve unrounded layout sizes.
    func fixedLimits(size: Vec2, basis: Vec2? = nil) -> Bool {
        for (limit, actual, span, minimum) in [(minWidth, size.x, basis?.x, true),
                                              (maxWidth, size.x, basis?.x, false),
                                              (minHeight, size.y, basis?.y, true),
                                              (maxHeight, size.y, basis?.y, false)] {
            if limit == .auto { continue }
            guard let value = Self.resolvedBound(limit, span: span),
                  minimum ? value <= actual + 0.001 : value >= actual - 0.001 else { return false }
        }
        return true
    }

    private static func resolvedBound(_ dimension: Dimension, span: Float?) -> Float? {
        switch dimension {
        case .points(let n): return n.isFinite ? n : nil
        case .fraction(let f):
            guard f >= 0, let span else { return nil }
            let value = f * span
            return value.isFinite ? value : nil
        default: return nil
        }
    }

    var independentFlexBox: Bool {
        displayMode == .flex && !displayNone && alignSelf != .baseline && alignItems != .baseline &&
        grid?.justifyItems != .baseline && gridItem?.justifySelf != .baseline &&
        boxSizingBorderBox && scrollbarWidth == 0 && aspectRatio == nil && aspectFit == nil && fixedEdges()
    }

    /// A zero point flex basis is definite even when the eventual size
    /// is supplied entirely by free space.
    func definite(in parent: LayoutStyle, size actual: Vec2, basis: Vec2) -> Bool {
        guard flexGrow.isFinite, flexShrink.isFinite, actual.x.isFinite, actual.x > 0,
              actual.y.isFinite, actual.y > 0, basis.x.isFinite, basis.y.isFinite,
              fixedLimits(size: actual, basis: basis) else { return false }
        func definite(_ dimension: Dimension) -> Bool {
            switch dimension {
            case .points(let n), .fraction(let n): n.isFinite
            default: false
            }
        }
        if isAbsolute {
            func pinned(_ lo: Float?, _ hi: Float?, _ length: Dimension) -> Bool {
                let a = lo?.isFinite == true, b = hi?.isFinite == true
                return (a && b) || ((a || b) && definite(length))
            }
            return pinned(pinLeft, pinRight, width) && pinned(pinTop, pinBottom, height)
        }
        let row = parent.direction == .row || parent.direction == .rowReverse
        let main = row ? width : height, cross = row ? height : width
        let mainMin = row ? minWidth : minHeight, mainMax = row ? maxWidth : maxHeight
        let measured = row ? actual.x : actual.y
        let actualBasis = flexBasis == .auto ? main : flexBasis
        guard definite(actualBasis) else { return false }
        if mainMin == .auto, !clipOverflow,
           !scrollAxes.contains(row ? .horizontal : .vertical) {
            // A size cap only proves a content-derived min cannot bind if
            // the item cannot shrink and its basis is already at that cap.
            let span = row ? basis.x : basis.y
            guard flexShrink == 0, let resolved = Self.resolvedBound(actualBasis, span: span)
            else { return false }
            func bounded(_ dimension: Dimension) -> Bool {
                guard let cap = Self.resolvedBound(dimension, span: span) else { return false }
                return cap <= measured + 0.001 && resolved >= cap - 0.001
            }
            guard bounded(main) || bounded(mainMax) else { return false }
        }
        let stretches = alignSelf == .stretch ||
            (alignSelf == nil && (parent.alignItems == .normal || parent.alignItems == .stretch))
        return definite(cross) || (cross == .auto && !parent.wrap && !parent.wrapReverse && stretches)
    }

    /// An isolated solve has no parent to contribute flex free space,
    /// percent dimensions or insets. Its border box must match the last
    /// committed one. Keep these overrides local to the temporary branch.
    mutating func makeSubtreeRoot(size: Vec2) {
        width = .points(size.x)
        height = .points(size.y)
        minWidth = .auto
        minHeight = .auto
        maxWidth = .auto
        maxHeight = .auto
        margin = .all(0)
        if isAbsolute {
            isAbsolute = false
            pinLeft = nil
            pinRight = nil
            pinTop = nil
            pinBottom = nil
        }
    }

    var fullyPinned: Bool {
        isAbsolute && (pinLeft?.isFinite == true || pinRight?.isFinite == true) &&
        (pinTop?.isFinite == true || pinBottom?.isFinite == true)
    }

    func permitsOverlayHost(_ size: Vec2) -> Bool {
        guard fullyPinned, independentFlexBox, fixedLimits(size: size) else { return false }
        func fixed(_ dimension: Dimension, _ a: Float?, _ b: Float?) -> Bool {
            switch dimension {
            case .points(let n): n.isFinite
            case .auto: a?.isFinite == true && b?.isFinite == true
            default: false
            }
        }
        return fixed(width, pinLeft, pinRight) && fixed(height, pinTop, pinBottom)
    }
}

private extension El {
    var interferesWithRemount: Bool { anchor != nil || hasRemountHazard }

    var isBoundaryList: Bool { virtualEstimate != nil || virtualRowsSource != nil }

    var hasRemountHazard: Bool { hasLiveSize || hasNonSizeRemountHazard }

    var hasNonSizeRemountHazard: Bool {
        layout.sticky != nil || stickyConfig != nil || flightId != nil ||
        layout.aspectFit != nil || holdLandingWidthEnabled || _cold?.spanYOfKey != nil ||
        liveText != nil || foldGlideSpec != nil ||
        _cold?.retainedRegion != nil
    }

    var independentlySized: Bool {
        layout.independentFlexBox && !isCollapsingExit && !interferesWithRemount &&
        growthSpec == nil && !hasEditLens && !isSecure && !isImeCursor &&
        !ownsPortal && portalMeta == nil && _cold?.portalData?.overlayTarget == nil
    }
}

extension Runtime {
    private typealias Rejection = RemountBoundaryBlocker

    /// The exterior tree is reused along with its fit constraints. Check the
    /// same zoom, trigger, sticky displacement and safe bounds as a full pass
    /// before reusing a previously fitted box.
    private func boundaryAnchorUnchanged(
        _ index: Int, _ anchor: Anchor, trigger: Int, boundary: Int?
    ) -> Bool {
        let node = flatNodes[index], target = flatNodes[trigger]
        let scale = target.parentIndex.map { flatNodes[$0].inheritedScale } ?? 1
        var sticky: [Int: Vec2] = [:]
        let shift = stickyShiftForAnchor(trigger, in: flatNodes, cache: &sticky)
        let rect = shift == .zero ? target.zoomedTargetRect
            : target.zoomedTargetRect.offsetBy(Vec2(shift.x * scale, shift.y * scale))
        let limit = boundary.map { flatNodes[$0].zoomedTargetRect }
        let size = node.localSize
        let window = anchorWindowBounds()
        let placement = AnchorLayoutHelper.zoomedPlacement(
            anchor: anchor, triggerZoomed: rect, anchorScale: scale, localSize: size,
            overlayOwnScale: node.el.authoredScale,
            hasScaleTrack: anchoredOverlayHasScaleTrack(node.el, nodeId: node.nodeId),
            viewport: viewport, windowBounds: window, boundaryRect: limit)
        let p = placement.unscaledOrigin
        let parent = node.parentIndex.map { flatNodes[$0].unscrolledRect } ?? .zero
        let expected = MotionRect.fromXYWH(p.x, p.y, size.x, size.y)
        guard node.targetRect.left.bitPattern == expected.left.bitPattern,
              node.targetRect.top.bitPattern == expected.top.bitPattern,
              node.targetRect.right.bitPattern == expected.right.bitPattern,
              node.targetRect.bottom.bitPattern == expected.bottom.bitPattern,
              node.localRect.x.bitPattern == (p.x - parent.x).bitPattern,
              node.localRect.y.bitPattern == (p.y - parent.y).bitPattern else { return false }
        if let key = node.key, let previous = cxSettings.lastCommittedAnchorPlacements[key],
           previous.side != placement.side || previous.align != placement.align { return false }
        guard anchor.fit else { return true }
        var scaled = anchor
        scaled.gap *= placement.zoom
        let vertical = anchor.side == .top || anchor.side == .bottom
        let main = vertical ? size.y : size.x
        let cross = vertical ? size.x : size.y
        let bounds = AnchorLayoutHelper.overlayBounds(
            anchor, viewport: viewport, windowBounds: window, boundary: limit)
        return AnchorLayoutHelper.fitBoundInBounds(
            scaled, trigger: [rect.left, rect.top, rect.right, rect.bottom],
            length: main * placement.zoom, bounds: bounds
        ) == nil && AnchorLayoutHelper.crossFitBoundInBounds(
            scaled, length: cross * placement.zoom, bounds: bounds
        ) == nil
    }

    /// Pinned, empty overlay hosts outside the scrollport have a known,
    /// independent geometry. An active portal has a logical owner elsewhere,
    /// and even an empty target with duplicate identity cannot be retained.
    private func checkBoundaryExterior(
        scroll: Range<Int>, spine: [Int], inputs: inout [Int], reads: inout BoundaryReads
    ) throws(Rejection) {
        guard !portals.virtualRows, portalRoots.isEmpty else { throw .overlayPortal }
        // A suppressed owner no longer carries its anchor. A newly mounted
        // trigger could revive it, so resolve the entire tree in that case.
        guard anchorPaintOrder.suppressed.isEmpty else { throw .exteriorHazard }
        var targets: Set<String> = []
        for i in flatNodes.indices where !scroll.contains(i) {
            let n = flatNodes[i]
            let el = n.el
            if let anchor = el.anchor {
                guard i > 0, !spine.contains(i) else { throw .ancestorHazard }
                // Overlay placement is recomputed by placeDeferredAnchors when
                // the new tree is flattened. Only reuse the solved fit box
                // when its trigger, boundary and their coordinates are stable.
                let failure: Rejection = anchor.fit ? .scrollportState : .exteriorHazard
                let target = anchorPaintOrder.targets[n.nodeId]
                let boundary = anchorPaintOrder.boundaries[n.nodeId]
                for index in [target, boundary].compactMap({ $0 }) {
                    guard !scroll.contains(index), flatNodes.indices.contains(index),
                          !flatNodes[index].isHidden else { throw failure }
                    var parent = flatNodes[index].parentIndex
                    while let p = parent {
                        let ancestor = flatNodes[p]
                        if !ancestor.el.layout.scrollAxes.isEmpty && ancestor.scrollShift != (scrollOffsets[ancestor.path] ?? .zero) {
                            throw failure
                        }
                        parent = ancestor.parentIndex
                    }
                }
                guard let target, boundaryAnchorUnchanged(i, anchor, trigger: target, boundary: boundary)
                else { throw failure }
                if target >= scroll.upperBound { reads.anchorKeys.insert(anchor.key) }
                if let key = anchor.boundaryKey, (boundary ?? scroll.upperBound) >= scroll.upperBound {
                    reads.anchorKeys.insert(key)
                }
            }
            guard !el.isSecure, !el.isImeCursor, !el.hasNonSizeRemountHazard,
                  !el.hasLiveSize || exteriorSizesAtRest(n),
                  el.growthSpec == nil || el.isBoundaryList,
                  el.trailingLastLineSpec == nil, el._cold?.inlineBoxes == nil, !el.hasLineWidgets
            else { throw .exteriorHazard }
            let style = el.layout
            if el.pixelsPayload != nil, style.aspectRatio == nil, (style.width == .auto) != (style.height == .auto) {
                throw .sizingOrEpoch
            }
            if el.hasEditLens {
                guard !n.isHidden, nodeTextLayouts[n.nodeId]?.isInput == true else { throw .exteriorHazard }
                inputs.append(i)
            }
            guard let portal = el._cold?.portalData else { continue }
            guard portal.meta == nil, !portal.ownsPortal, portal.entries.isEmpty else { throw .overlayPortal }
            guard let target = portal.overlayTarget else { continue }
            guard !target.name.isEmpty, targets.insert(target.name).inserted,
                  !spine.contains(i), !scroll.contains(i), n.ancestorIndex != nil,
                  !n.isHidden, !n.el.isCollapsingExit, !n.el.interferesWithRemount,
                  n.el.layout.scrollAxes.isEmpty, n.el.growthSpec == nil, !n.el.isImeCursor,
                  n.el.plainText == nil, n.el.richSpans == nil, !n.el.hasEditLens,
                  !n.el.isSecure, n.el.pixelsPayload == nil,
                  i + 1 == flatNodes.count || flatNodes[i + 1].parentIndex != i,
                  n.el.layout.permitsOverlayHost(n.localSize), n.localRect.x.isFinite,
                  n.localRect.y.isFinite, n.localSize.x.isFinite, n.localSize.y.isFinite
            else { throw .overlayPortal }
        }
    }

    /// A field outside the moving branch retains its geometry but still
    /// needs the current composition and colors. Use the full solve if its
    /// measurements no longer fit the retained geometry.
    private func refreshBoundaryInput(
        _ index: Int
    ) throws(Rejection) -> RetainedLayoutCoordinator.TextLayoutRecord {
        let node = flatNodes[index]
        let el = node.el
        guard let previous = nodeTextLayouts[node.nodeId]?.box,
              let lens = el.handlers.activeEditLens(in: state) else { throw .postCheck }
        var ancestor: Int? = index
        var directed = false
        while let i = ancestor {
            let parent = flatNodes[i]
            if parent.el.explicitDir != nil || parent.el.isUnmirrored { directed = true; break }
            ancestor = parent.ancestorIndex
        }
        let edit = lens.get(state)
        let direction = directed && !el.textDirByParagraph ? node.flow.textFlow : nil
        let current = ElDisplayResolver.resolveInput(el: el, edit: edit, fallbackDirection: direction)
        guard !current.isSecure else { throw .exteriorHazard }
        let box = textSystem.layoutInput(
            text: current.renderedString.isEmpty ? " " : current.renderedString,
            spans: current.spans, pills: current.pills, style: current.style,
            maxWidth: previous.maxWidth, pixelScale: pixelScale, emitGlyphs: false, keep: .cached,
            countAsRebreak: true,
            request: Self.paragraphRequest(field: node.nodeId, el: el, edit: edit, resolved: current),
            forMeasurement: true
        )
        guard previous.shaped.size == box.shaped.size else { throw .postCheck }
        return .init(box: box, isInput: true)
    }

    private func checkBoundaryInterior(_ root: El<State>) throws(Rejection) {
        var stack: [(El<State>, Bool)] = root.children.map { ($0, false) }
        while let (element, contained) = stack.popLast() {
            let style = element.layout
            if element.hasLiveSize { throw .interiorCrossing }
            if element.interferesWithRemount || element.isCollapsingExit ||
                element.trailingLastLineSpec != nil || element.hasAutoLineWidgets || (style.isAbsolute && !contained) {
                throw .interiorHazard
            }
            if !style.scrollAxes.isEmpty || element.hasEditLens || element.isImeCursor || element.isSecure ||
               (element.growthSpec != nil && !element.isBoundaryList) {
                throw .interiorCrossing
            }
            if element.pixelsPayload != nil, style.aspectRatio == nil, (style.width == .auto) != (style.height == .auto) {
                throw .sizingOrEpoch
            }
            if let portal = element._cold?.portalData,
               portal.ownsPortal || portal.overlayTarget != nil || portal.meta != nil || !portal.entries.isEmpty {
                throw .interiorHazard
            }
            // Absolute placement cannot escape a row into the list's siblings.
            let window = element.isBoundaryList || element._cold?.virtualItemsSource != nil
            let clips = !window && (contained || (style.clipOverflow && element.childClipAxes == .both))
            for child in element.children { stack.append((child, clips)) }
        }
    }

    private func boundaryBasis(parent: Int, absolute: Bool) -> Vec2 {
        let node = flatNodes[parent]
        let el = node.el
        let st = el.layout
        let border = st.borderLayout
            ? TaffyBridge.snappedBorderSides(el.borderSides ?? .all(el.borderWidth), pixelScale: pixelScale)
            : st.border
        let inset = absolute ? Sides.all(0) : st.padding
        return Vec2(max(0, node.localSize.x - (border.left + inset.left) - (border.right + inset.right)),
                    max(0, node.localSize.y - (border.top + inset.top) - (border.bottom + inset.bottom)))
    }

    /// Only a first in-flow child can pass a changed baseline up the spine.
    /// Row alignment, however, may consult any direct baseline-aligned sibling.
    private func boundarySiblings(parent: Int, child: Int, rejectBaseline: Bool) throws(Rejection) -> Bool {
        var previous = false
        var c = parent + 1
        while c < flatNodes.count, let ancestor = flatNodes[c].ancestorIndex, ancestor >= parent {
            if !rejectBaseline && c >= child { break }
            if ancestor == parent {
                let sibling = flatNodes[c]
                let st = sibling.el.layout
                if rejectBaseline, st.alignSelf == .baseline || st.gridItem?.justifySelf == .baseline {
                    throw .boundaryStyle
                }
                if c < child && !sibling.isHidden && !st.displayNone && !st.isAbsolute {
                    previous = true
                    if !rejectBaseline { return true }
                }
            }
            c += 1
        }
        return previous
    }

    private func boundarySpine(_ scroll: Int) throws(Rejection) -> (chain: [Int], propagation: Int) {
        let node = flatNodes[scroll]
        let el = node.el
        let style = el.layout
        guard let parent = node.ancestorIndex, !node.isHidden, !node.effectiveInert,
              !el.isCollapsingExit, style.scrollAxes == .vertical, style.clipOverflow,
              el.childClipAxes == .both, style.scrollbarWidth == 0, el.growthSpec == nil,
              el.plainText == nil, el.richSpans == nil, !el.hasEditLens, !el.isSecure
        else { throw .scrollport }
        guard !el.interferesWithRemount else { throw .scrollportState }
        let outer = node.localSize
        let container = flatNodes[parent].el.layout
        guard el.independentlySized, style.direction == .column,
              node.localRect.x.isFinite, node.localRect.y.isFinite,
              style.definite(in: container, size: outer,
                             basis: boundaryBasis(parent: parent, absolute: style.isAbsolute)),
              outer.x >= style.padding.left + style.padding.right + style.border.left + style.border.right,
              outer.y >= style.padding.top + style.padding.bottom + style.border.top + style.border.bottom
        else { throw .boundaryStyle }
        if !style.isAbsolute {
            guard !container.wrap, !container.wrapReverse,
                  container.direction == .row || container.direction == .column
            else { throw .boundaryStyle }
        }

        var chain = [scroll]
        var propagating = !style.isAbsolute
        var propagation = 0
        var child = scroll
        var ancestor: Int? = parent
        while let index = ancestor {
            let n = flatNodes[index]
            let st = n.el.layout
            guard st.scrollAxes.isEmpty, n.el.growthSpec == nil, !n.el.interferesWithRemount,
                  !n.el.ownsPortal, n.el.portalMeta == nil else { throw .ancestorHazard }
            guard !n.isHidden && !n.effectiveInert && n.el.independentlySized
            else { throw .boundaryStyle }
            let row = st.direction == .row || st.direction == .rowReverse
            let rejectBaseline = !style.isAbsolute && (row || index == parent)
            if propagating || rejectBaseline {
                let previous = try boundarySiblings(parent: index, child: child,
                                                    rejectBaseline: rejectBaseline)
                if previous || flatNodes[child].el.layout.isAbsolute {
                    propagating = false
                } else if propagating {
                    guard !st.wrap, !st.wrapReverse, row || st.direction == .column
                    else { throw .boundaryStyle }
                    propagation += 1
                }
            }
            child = index
            if index != 0 {
                guard let p = n.ancestorIndex, p >= 0, p < index,
                      st.definite(in: flatNodes[p].el.layout, size: n.localSize,
                                  basis: boundaryBasis(parent: p, absolute: st.isAbsolute))
                else { throw .boundaryStyle }
            } else {
                guard st.fixedLimits(size: n.localSize) else { throw .boundaryStyle }
                func fills(_ dimension: Dimension, actual: Float, viewport: Float) -> Bool {
                    guard actual.isFinite, actual > 0 else { return false }
                    switch dimension {
                    case .auto: return actual == viewport
                    case .fraction(let f): return f.isFinite && abs(viewport * f - actual) < 0.001
                    case .points(let n): return n.isFinite && abs(n - actual) < 0.001
                    default: return false
                    }
                }
                guard fills(st.width, actual: n.localSize.x, viewport: viewport.x),
                      fills(st.height, actual: n.localSize.y, viewport: viewport.y)
                else { throw .boundaryStyle }
            }
            // FRAME, offset, opacity and color springs only change presentation.
            // Layout-bound live sizes and growth tracks are checked separately.
            chain.append(index)
            ancestor = n.ancestorIndex
        }
        guard chain.last == 0 else { throw .boundaryStyle }
        return (chain.reversed(), propagation)
    }

    /// Descendant reads usually depend on the new row window. A projection
    /// of the list's own box may proceed if its value survives the solve.
    /// Later exterior matches must remain the first match after rows enter.
    private func boundaryLayoutReads(
        _ entries: [LayoutReadEntry], interior: Range<Int>, lists: Set<Int>
    ) throws(Rejection) -> BoundaryReads {
        var result = BoundaryReads()
        for entry in entries {
            let (selector, scrolled) = LayoutReadConstants.stripWindowPrefix(entry.key)
            guard selector.utf8.first != 1, let recorded = layoutSeen.rects[entry.key] else {
                throw .layoutRead
            }
            if let i = LayoutKeyIndex.firstMatch(
                selector: selector, index: nil, nodes: flatNodes,
                keyOf: { $0.key }, parentOf: { $0.ancestorIndex }
            ) {
                if lists.contains(i), !scrolled, entry.same != nil, recorded != nil {
                    let node = flatNodes[i]
                    result.projected[node.nodeId, default: .init(path: node.path)].entries.append(entry)
                } else if interior.contains(i) {
                    throw .layoutRead
                } else if i >= interior.upperBound {
                    result.exterior.append(.init(selector: selector, checkHighlights: false))
                }
            } else {
                for i in interior {
                    guard let marks = flatNodes[i].el.textHighlights else { continue }
                    for mark in marks {
                        guard let key = mark.key else { continue }
                        if LayoutKeyIndex.selectsUnder(
                            selector: selector, nodeIndex: i, nodes: flatNodes,
                            keyOf: { $0.key }, parentOf: { $0.ancestorIndex }, highlightKey: key
                        ) { throw .layoutRead }
                    }
                }
                result.exterior.append(.init(selector: selector, checkHighlights: true))
            }
        }
        return result
    }

    private func checkBoundaryReads(
        _ reads: BoundaryReads, branch: El<State>, solved: LayoutEngine.ResultNode,
        spine: [Int], windows: [NodeId: String]
    ) throws(Rejection) {
        guard let scroll = spine.last else { throw .postCheck }
        var seen: [BoundaryReads.Node] = []
        for index in spine {
            let parent = seen.isEmpty ? nil : seen.count - 1
            seen.append(.init(key: flatNodes[index].key, parent: parent))
        }
        let port = flatNodes[scroll]
        let origin = Vec2(port.unscrolledRect.left, port.unscrolledRect.top)
        let root = FlatChildPaths.Address(path: port.path, key: port.key, id: port.nodeId)
        var stack = [(branch, solved, root, -1, origin, false)]
        var outstanding = windows
        while let (el, geometry, address, parent, at, placed) = stack.popLast() {
            let i: Int
            if parent == -1 {
                i = seen.count - 1
            } else {
                i = seen.count
                seen.append(.init(key: address.key, parent: parent))
                if let key = address.key, reads.anchorKeys.contains(key),
                   reads.anchorKeys.contains(where: { matchesAuthoredKey(address.key, $0) }) {
                    throw .shadowCheck
                }
                for read in reads.exterior where read.checkHighlights {
                    guard let marks = el.textHighlights else { continue }
                    for mark in marks {
                        guard let markKey = mark.key else { continue }
                        if LayoutKeyIndex.selectsUnder(
                            selector: read.selector, nodeIndex: i, nodes: seen,
                            keyOf: { $0.key }, parentOf: { $0.parent }, highlightKey: markKey
                        ) { throw .shadowCheck }
                    }
                }
            }
            if outstanding[address.id] == address.path {
                outstanding.removeValue(forKey: address.id)
            }
            if let projected = reads.projected[address.id], address.path == projected.path {
                guard !placed else { throw .layoutRead }
                let size = geometry.layout.localSize
                let rect = [at.x, at.y, size.x, size.y]
                for entry in projected.entries {
                    guard LayoutKeyIndex.firstMatch(
                        selector: entry.key, index: nil, nodes: seen,
                        keyOf: { $0.key }, parentOf: { $0.parent }
                    ) == i else { throw .shadowCheck }
                    guard !entry.moved(layoutSeen.rects[entry.key] ?? nil, rect)
                    else { throw .layoutRead }
                }
            }
            if outstanding.isEmpty && reads.exterior.isEmpty && reads.anchorKeys.isEmpty { return }
            let children = el.children
            if children.isEmpty { continue }
            guard children.count == geometry.children.count else { throw .postCheck }
            let keys = FlatChildPaths(children, count: children.count, parent: address.path, parentId: address.id)
            let inline = placed || el._cold?.inlineBoxes != nil || el.hasLineWidgets
            // Visit in the same preorder as the committed selector index.
            for j in children.indices.reversed() {
                let sub = geometry.children[j]
                let local = sub.layout.localRect
                stack.append((children[j], sub, keys.addresses[j], i, Vec2(at.x + local.x, at.y + local.y), inline))
            }
        }
        guard outstanding.isEmpty else { throw .postCheck }
        for read in reads.exterior {
            if LayoutKeyIndex.firstMatch(
                selector: read.selector, index: nil, nodes: seen,
                keyOf: { $0.key }, parentOf: { $0.parent }
            ) != nil { throw .shadowCheck }
        }
    }

    /// A first in-flow child can supply the container's baseline even if
    /// no one currently aligns to it. Keep the public geometry and the full
    /// solver's retained output consistent for a later alignment change.
    private func installBoundaryGeometry(
        _ new: LayoutEngine.ResultNode, at path: ArraySlice<Int>, spine: [Int],
        propagation: Int, in node: inout LayoutEngine.ResultNode, baselines: inout [Float?]
    ) {
        guard let index = path.first else {
            node = new
            baselines.append(new.layout.firstBaseline)
            return
        }
        installBoundaryGeometry(new, at: path.dropFirst(), spine: spine, propagation: propagation,
                                in: &node.children[index], baselines: &baselines)
        guard path.count <= propagation else { return }
        let child = node.children[index].layout
        let st = flatNodes[spine[path.startIndex + 1]].el.layout
        var inner = child.firstBaseline ?? child.localSize.y
        if st.clipOverflow || st.scrollAxes.contains(.vertical) {
            inner = min(child.localSize.y, max(0, inner))
        }
        var y = child.localRect.y
        if let top = st.pinTop, top.isFinite { y -= top }
        else if let bottom = st.pinBottom, bottom.isFinite { y += bottom }
        node.layout.firstBaseline = y + inner
        baselines.append(y + inner)
    }

    /// A changed window must reach one and the same vertical scrollport.
    /// A stationary outer list may contain a moving inner list or item window.
    private func boundaryPlans(
        _ expansion: VirtualExpansionContext, previous: VirtualExpansionContext
    ) throws(Rejection) -> BoundaryPlans {
        guard !expansion.hasLegacyItemWindows else { throw .multiOrItems }
        var plans = BoundaryPlans()
        func addWindow(_ path: String, owner: String?, projected: Bool) throws(Rejection) {
            guard let index = nodeByPath[path], index > 0 else { throw .scrollport }
            let node = flatNodes[index]
            guard !node.isHidden, !node.effectiveInert, !node.el.isCollapsingExit,
                  node.el.layout.scrollAxes.isEmpty else { throw .scrollport }
            var cursor = node.ancestorIndex
            while let parent = cursor {
                let ancestor = flatNodes[parent]
                if !ancestor.el.layout.scrollAxes.isEmpty {
                    guard parent > 0, owner == nil || owner == ancestor.path else { throw .scrollport }
                    if let current = plans.scroll, current != parent { throw .multiOrItems }
                    plans.scroll = parent
                    plans.windows[node.nodeId] = path
                    if projected { plans.projectedLists.insert(index) }
                    return
                }
                guard !ancestor.isHidden, !ancestor.effectiveInert, !ancestor.el.isCollapsingExit,
                      ancestor.el._cold?.virtualItemsSource == nil,
                      ancestor.el.growthSpec == nil || ancestor.el.isBoundaryList else { throw .scrollport }
                cursor = ancestor.ancestorIndex
            }
            throw .scrollport
        }

        let oldLists = previous.listMeta
        for (position, meta) in expansion.listMeta.enumerated() {
            let path = meta.listPath
            let old = oldLists.indices.contains(position) && oldLists[position].listPath == path
                ? oldLists[position] : oldLists.first(where: { $0.listPath == path })
            if !expansion.rebuiltWindows.contains(path), old?.mounted == meta.mounted,
               old?.scrollPath == meta.scrollPath { continue }
            guard let list = virtualLists[path], !list.axis.isGrid else { throw .multiOrItems }
            guard !list.axis.horizontal else { throw .scrollport }
            guard list.stickyHeaders == nil, list.pinnedHeader == nil,
                  meta.mounted.pinnedHeader == nil else { throw .interiorHazard }
            guard virtualSelectionSources[path]?.pinnedRows.rows.isEmpty != false else { throw .scrollportState }
            try addWindow(path, owner: meta.scrollPath, projected: !list.nested)
        }
        for (path, plan) in expansion.itemPlans {
            if let old = previous.itemPlans[path], !expansion.rebuiltWindows.contains(path),
               old.desired == plan.desired, old.pinned == plan.pinned,
               old.mounted.count == plan.mounted.count {
                continue
            }
            try addWindow(path, owner: nil, projected: false)
        }
        if plans.scroll == nil && (oldLists.count != expansion.listMeta.count ||
            previous.itemPlans.count != expansion.itemPlans.count) { throw .postCheck }
        return plans
    }

    /// Whole-window selection bookkeeping includes paths outside the
    /// scrolling subtree. Only a range across or inside it is a dependency.
    private func boundaryHasLocalState(
        _ interior: Range<Int>, path: String, caretRead: Bool
    ) -> Bool {
        func within(_ candidate: String) -> Bool {
            if candidate == path || candidate.hasPrefix(path + "/") { return true }
            return nodeByPath[candidate].map(interior.contains) == true
        }
        if let focusedPath, focusedPath != path, within(focusedPath) { return true }
        if caretRead, let caret = cxSettings.lastCommittedCaret, within(caret.keyPath) { return true }
        if frozenSelectionTexts.keys.contains(where: within) { return true }
        var before = false
        var after = false
        func touches(_ candidate: String?) -> Bool {
            guard let candidate, !candidate.isEmpty else { return false }
            if within(candidate) { return true }
            if let i = nodeByPath[candidate] {
                if i < interior.lowerBound { before = true }
                else { after = true }
            }
            return before && after
        }
        let pending = selectionState.armedForDrift
        for selection in [selectionState.coordinator.phase.selection, pending?.start, pending?.prior] {
            guard let selection else { continue }
            if touches(selection.path) || touches(selection.far?.path)
                || touches(selection.anchorEnd?.listPath) || touches(selection.far?.end?.listPath) {
                return true
            }
        }
        return false
    }


    /// With no changed window there is no spine plan. Build the equivalent
    /// protection only if an exterior live size actually needs proof.
    /// Bit zero propagates down through scroll/virtual/portal contents,
    /// bit one marks ancestors of scrollports and virtual containers.
    private func unchangedWindowRoles() -> [UInt8] {
        var result = [UInt8](repeating: 0, count: flatNodes.count)
        for i in flatNodes.indices {
            let node = flatNodes[i]
            let el = node.el
            let scope = !el.layout.scrollAxes.isEmpty || el.isBoundaryList || el._cold?.virtualItemsSource != nil
            if scope || el._cold?.portalData != nil || (node.parentIndex.map { result[$0] & 1 != 0 } ?? false) {
                result[i] |= 1
            }
            if scope {
                var parent = node.parentIndex
                while let p = parent, result[p] & 2 == 0 {
                    result[p] |= 2
                    parent = flatNodes[p].parentIndex
                }
            }
        }
        return result
    }

    /// An item version can change without changing any mounted key.
    /// Retain the solved geometry in that case, refreshing only editor text.
    private func reuseUnchangedWindows(
        _ previous: RemountBoundaryGeometry,
        collector: RetainedLayoutCoordinator.TextLayoutCollector
    ) -> LayoutEngine.ResultNode? {
        guard !flatNodes.isEmpty, frozenSelectionTexts.isEmpty, anchorPaintOrder.suppressed.isEmpty
        else { return nil }
        var text = nodeTextLayouts
        var protected: [UInt8]?
        for i in flatNodes.indices {
            let n = flatNodes[i]
            let el = n.el
            guard !el.isSecure, !el.inheritsSecureText, el.anchor == nil,
                  el.layout.aspectFit == nil, el._cold?.spanYOfKey == nil,
                  el.trailingLastLineSpec == nil, el._cold?.inlineBoxes == nil, !el.hasLineWidgets,
                  el.advanceInRun == nil, el.liveText == nil else { return nil }
            if el.hasLiveSize {
                if protected == nil { protected = unchangedWindowRoles() }
                guard protected?[i] == 0, exteriorSizesAtRest(n) else { return nil }
            }
            if el.pixelsPayload != nil, el.layout.aspectRatio == nil,
               (el.layout.width == .auto) != (el.layout.height == .auto) { return nil }
            if el.hasEditLens {
                guard !n.isHidden, let record = try? refreshBoundaryInput(i) else { return nil }
                text[n.nodeId] = record
                retainedLayout.work.textVisitedNodes += 1
            }
        }
        guard textSystem.textEpoch == previous.textEpoch else { return nil }
        collector.map = text
        return previous.root
    }

    private func remountBoundaryTrial(
        root: El<State>, expansion: VirtualExpansionContext,
        collector: RetainedLayoutCoordinator.TextLayoutCollector
    ) throws(Rejection) -> LayoutEngine.ResultNode? {
        let cache = retainedLayout.boundary
        guard let view = cachedResizeBuild else { throw .sizingOrEpoch }
        let plans = try boundaryPlans(expansion, previous: view.virtualExpansion)
        guard retainedLayout.supportsSubtreeLayout, !fitHeight, !fitWidth, !activeResizeSnap,
              viewport.x > 0, viewport.y > 0, viewport.x.isFinite, viewport.y.isFinite,
              pixelScale > 0, pixelScale.isFinite, let previous = cache.previous,
              viewport == previous.viewport, pixelScale == previous.scale,
              textSystem.textEpoch == previous.textEpoch else {
            if plans.scroll == nil { return nil }
            throw .sizingOrEpoch
        }
        guard let scroll = plans.scroll else {
            guard !expansion.hasPortals, let result = reuseUnchangedWindows(previous, collector: collector)
            else { return nil }
            cache.empty = !cache.admitted || cache.empty
            return result
        }
        cache.empty = false
        guard !expansion.hasPortals, portals.current.isEmpty else { throw .overlayPortal }
        var end = scroll + 1
        while end < flatNodes.count, (flatNodes[end].ancestorIndex ?? -1) >= scroll { end += 1 }
        let interior = scroll..<end
        let path = flatNodes[scroll].path
        guard pendingTxFocusKey == nil, pendingFocusWhenShown == nil, focusOwed == nil,
              !pendingCaretFollow, inputMachines.appImeOwner == nil, resizeProportions.isEmpty,
              activeFlightIds.isEmpty, activeTextFlights.isEmpty, !hasPendingLaunches,
              !boundaryHasLocalState(interior, path: path, caretRead: view.caretRead)
        else { throw .scrollportState }
        // Layout-coupled growth above the viewport can change its basis.
        // Ordinary visual FRAME motion does not change committed layout.
        if !growthRows.isEmpty {
            for (key, row) in growthRows where row.track.moving {
                let ancestor = Self.growthRowPath(forKey: key)
                if path == ancestor || path.hasPrefix(ancestor + "/") { throw .scrollportState }
            }
        }
        var reads = try boundaryLayoutReads(view.reads, interior: interior, lists: plans.projectedLists)
        let (spine, propagation) = try boundarySpine(scroll)
        var exteriorInputs: [Int] = []
        try checkBoundaryExterior(scroll: interior, spine: spine, inputs: &exteriorInputs, reads: &reads)

        var branch = root
        var geometry = previous.root
        var cursor: [Int] = []
        var directed = false
        var parent = flatNodes[0]
        for i in spine.dropFirst() {
            let child = flatNodes[i]
            let addresses = FlatChildPaths(branch.children, count: branch.children.count,
                                           parent: parent.path, parentId: parent.nodeId)
            guard let index = addresses.addresses.firstIndex(where: { $0.id == child.nodeId && $0.path == child.path }),
                  geometry.children.indices.contains(index) else { throw .postCheck }
            directed = directed || branch.explicitDir != nil || branch.isUnmirrored
            cursor.append(index)
            geometry = geometry.children[index]
            branch = branch.children[index]
            parent = child
        }
        guard branch.layout == parent.el.layout, geometry.layout.localSize == parent.localSize
        else { throw .postCheck }
        try checkBoundaryInterior(branch)

        let context = RetainedLayoutCoordinator.SubtreeRoot(
            path: parent.path, parentFlow: parent.ancestorIndex.map { flatNodes[$0].flow } ?? .ltr,
            parentDirected: directed
        )
        let solver = cache.nested ?? RetainedLayoutCoordinator()
        cache.nested = solver
        solver.work = .init()
        let local = RetainedLayoutCoordinator.TextLayoutCollector()
        branch.layout.makeSubtreeRoot(size: geometry.layout.localSize)
        var solved = solver.compute(root: branch, state: state, viewport: geometry.layout.localSize,
            pixelScale: pixelScale, textSystem: textSystem, sampleLiveScalar: peekLiveScalar, anchorBounds: anchorWindowBounds(),
            textLayouts: local, virtualRows: expansion.builtVirtualRows, subtree: context)
        retainedLayout.work.append(solver.work)
        for index in exteriorInputs {
            local.map[flatNodes[index].nodeId] = try refreshBoundaryInput(index)
            retainedLayout.work.textVisitedNodes += 1
        }
        #if DEBUG
        cache.beforeValidation?()
        #endif
        guard solved.layout.localSize == geometry.layout.localSize,
              textSystem.textEpoch == previous.textEpoch, pixelScale == previous.scale,
              viewport == previous.viewport else { throw .postCheck }
        try checkBoundaryReads(reads, branch: branch, solved: solved, spine: spine, windows: plans.windows)
        // The full solver owns the position and baseline contributed to
        // outer siblings. All scroll content geometry comes from this solve.
        solved.layout.localRect = geometry.layout.localRect
        var result = previous.root
        if propagation > 0 {
            var baselines = [Float?]()
            baselines.reserveCapacity(propagation + 1)
            installBoundaryGeometry(solved, at: cursor[...], spine: spine, propagation: propagation,
                                    in: &result, baselines: &baselines)
            retainedLayout.applyBoundaryBaselines(baselines, at: cursor)
        } else {
            Self.installGeometry(solved, at: cursor[...], in: &result)
        }
        var text = nodeTextLayouts
        for i in scroll..<end { text.removeValue(forKey: flatNodes[i].nodeId) }
        text.merge(local.map) { _, incoming in incoming }
        collector.map = text
        collector.liveIds = local.liveIds
        return result
    }

    internal func boundedRemountLayout(
        root: El<State>, expansion: VirtualExpansionContext,
        collector: RetainedLayoutCoordinator.TextLayoutCollector
    ) -> LayoutEngine.ResultNode? {
        let cache = retainedLayout.boundary
        guard cache.blocker == nil else { return nil }
        #if DEBUG
        if cache.forceFullSolve { return nil }
        #endif
        do {
            let result = try remountBoundaryTrial(root: root, expansion: expansion, collector: collector)
            cache.admitted = result != nil
            return result
        } catch {
            cache.blocker = error
            cache.nested = nil
            return nil
        }
    }
}
