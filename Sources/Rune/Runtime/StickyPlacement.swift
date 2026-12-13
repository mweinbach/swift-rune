import Foundation
import RuneMotion

extension Runtime {
    // MARK: - Paint-Time Sticky Push-Out Helpers

    /// The title of a sticky section fades ahead of the next header. Both
    /// siblings inherit the same screen translation, so the comparison is in
    /// their shared scroll space. Other children retain their own opacity.
    internal func stickyChildOpacity(
        node: FlatNode, presented: FramePoseIndex, store: AnimationStore
    ) -> Float {
        stickyChildOpacity(node: node, store: store, pose: { presented[$0] })
    }

    internal func stickyChildOpacity(
        node: FlatNode, store: AnimationStore, pose: (NodeId) -> Presented?
    ) -> Float {
        guard let parent = node.parentIndex, flatNodes.indices.contains(parent) else { return 1 }
        let header = flatNodes[parent]
        var opacity: Float = 1
        if let span = node.el.stickyConfig?.reveal {
            let sticky = stuckShiftsByPath[header.path] ?? .zero
            opacity = StickyMath.stuckRevealFactor(parentShift: StickyMath.peak(sticky), span: span)
        }
        guard node.index == parent + 1, let fade = header.el.stickyConfig?.fade,
              case .top = header.el.stickyConfig?.vertical,
              let own = pose(header.nodeId) else { return opacity }
        for next in (node.index + 1)..<flatNodes.count where flatNodes[next].parentIndex == header.parentIndex {
            let sibling = flatNodes[next]
            guard case .top = sibling.el.stickyConfig?.vertical else { continue }
            guard let following = pose(sibling.nodeId) else { break }
            let offset: Vec2 = store.get(sibling.nodeId, Props.OFFSET) ?? .zero
            return opacity * StickyMath.stuckFadeFactor(
                nextSiblingTop: following.rect.y - offset.y,
                currentDrawnTop: own.rect.y + (stuckShiftsByPath[header.path]?.y ?? 0),
                lead: fade.lead, span: fade.span
            )
        }
        return opacity
    }

    internal func computePaintStickyShift(
        nodeIndex idx: Int,
        parentStickyShift: Vec2,
        presentedRectByNodeId: [NodeId: MotionRect],
        ownLiveOffset: Vec2 = .zero
    ) -> (shift: Vec2, parentShiftMag: Float) {
        computeStickyShift(
            nodeIndex: idx,
            parentStickyShift: parentStickyShift,
            nodes: flatNodes,
            rectOf: { node in presentedRectByNodeId[node.nodeId] ?? node.targetRect },
            ownLiveOffset: ownLiveOffset, recordPin: true
        )
    }

    /// Flattening stores the normal layout of a sticky element. Only an anchored
    /// overlay needs its trigger's sticky position during the commit, before paint.
    internal func stickyShiftForAnchor(_ index: Int, in nodes: [FlatNode], cache: inout [Int: Vec2]) -> Vec2 {
        if let known = cache[index] { return known }
        var chain: [Int] = []
        var shift = Vec2.zero
        var next: Int? = index
        while let i = next {
            if let known = cache[i] {
                shift = known
                break
            }
            chain.append(i)
            let node = nodes[i]
            if node.el.anchor != nil && !node.isSticky { break }
            next = node.parentIndex
        }
        for i in chain.reversed() {
            shift = computeStickyShift(nodeIndex: i, parentStickyShift: shift, nodes: nodes, rectOf: { $0.targetRect }).shift
            cache[i] = shift
        }
        return shift
    }

    internal func computeStickyShift(
        nodeIndex idx: Int,
        parentStickyShift: Vec2,
        nodes: [FlatNode],
        rectOf: (FlatNode) -> MotionRect,
        ownLiveOffset: Vec2 = .zero,
        recordPin: Bool = false
    ) -> (shift: Vec2, parentShiftMag: Float) {
        let isSticky = nodes.withUnsafeBufferPointer { $0[idx].isSticky }
        let held = scrollRequestsState.keeps.isEmpty
            ? nil
            : nodes.withUnsafeBufferPointer { buf in
                let path = buf[idx].path
                return scrollRequestsState.keeps.first(where: { $0.hold?.path == path })?.hold
            }
        guard held != nil || isSticky else {
            return (parentStickyShift, 0)
        }
        let node = nodes[idx]
        var shift = Vec2.zero
        if let edge = held.map({ StickyEdge.top($0.inset) }) ?? node.el.stickyConfig?.vertical,
           let viewport = node.enclosingVScrollIndex {
            shift.y = stickyOffset(edge, in: viewport, node: node, nodes: nodes,
                parentStickyShift: parentStickyShift, rectOf: rectOf,
                ownLiveOffset: ownLiveOffset, held: held, recordPin: recordPin)
        }
        if let edge = resolvedHorizontalSticky(of: node, in: nodes),
           let viewport = node.enclosingHScrollIndex {
            shift.x = stickyOffset(edge, in: viewport, node: node, nodes: nodes,
                parentStickyShift: parentStickyShift, rectOf: rectOf,
                ownLiveOffset: ownLiveOffset, held: nil)
        }
        return (Vec2(parentStickyShift.x + shift.x, parentStickyShift.y + shift.y), max(abs(shift.x), abs(shift.y)))
    }

    internal func resolvedHorizontalSticky(of node: FlatNode, in nodes: [FlatNode]) -> StickyEdge? {
        guard let horizontal = node.el.stickyConfig?.horizontal else { return nil }
        guard let parent = node.parentIndex, nodes.indices.contains(parent),
              nodes[parent].flow == .rtl, !node.el.isUnmirrored else { return horizontal }
        switch horizontal {
        case .left(let inset): return .right(inset)
        case .right(let inset): return .left(inset)
        default: return horizontal
        }
    }

    private func stickyOffset(
        _ effEdge: StickyEdge, in sIdx: Int, node: FlatNode, nodes: [FlatNode],
        parentStickyShift: Vec2, rectOf: (FlatNode) -> MotionRect,
        ownLiveOffset: Vec2, held: ScrollKeepHold?, recordPin: Bool = false
    ) -> Float {
        let effInset = effEdge.inset
        let effTail = held == nil && node.el.stickyConfig?.tail == true
        let rawRect = rectOf(node)
        let shiftedElem = MotionRect.fromXYWH(
            rawRect.x - ownLiveOffset.x + parentStickyShift.x,
            rawRect.y - ownLiveOffset.y + parentStickyShift.y,
            rawRect.width,
            rawRect.height
        )

        let bounds = stickyFrame(effEdge, in: sIdx, node: node, nodes: nodes,
            parentStickyShift: parentStickyShift, rectOf: rectOf, held: held)
        let delta = StickyMath.shift(
            edge: effEdge,
            inset: effInset,
            tail: effTail,
            elemRect: (
                top: shiftedElem.top,
                bottom: shiftedElem.bottom,
                left: shiftedElem.left,
                right: shiftedElem.right
            ),
            frame: bounds
        )
        if recordPin {
            stickySnap.note(node.nodeId, viewport: sIdx, edge: effEdge, tail: effTail,
                            rect: shiftedElem, frame: bounds, shift: delta)
        }
        return delta
    }

    internal func stickyFrame(
        _ effEdge: StickyEdge, in sIdx: Int, node: FlatNode, nodes: [FlatNode],
        parentStickyShift: Vec2, rectOf: (FlatNode) -> MotionRect, held: ScrollKeepHold?
    ) -> StickyMath.FrameBounds {
        let needsVertical: Bool
        switch effEdge {
        case .top, .bottom: needsVertical = true
        case .left, .right: needsVertical = false
        }
        let scrollNode = nodes[sIdx]
        let scrollRect = rectOf(scrollNode)
        let scrollClip = intersectRects(scrollRect, scrollNode.clipRect)

        // Intersect scroll band across any outer scroll viewports on the same axis.
        var bandTop = scrollClip.top
        var bandBottom = scrollClip.bottom
        var bandLeft = scrollClip.left
        var bandRight = scrollClip.right
        var ancestor = needsVertical ? scrollNode.enclosingVScrollIndex : scrollNode.enclosingHScrollIndex
        while let index = ancestor {
            let viewport = nodes[index]
            let bounds = rectOf(viewport)
            bandTop = max(bandTop, bounds.top)
            bandBottom = min(bandBottom, bounds.bottom)
            bandLeft = max(bandLeft, bounds.left)
            bandRight = min(bandRight, bounds.right)
            ancestor = needsVertical ? viewport.enclosingVScrollIndex : viewport.enclosingHScrollIndex
        }

        // Immediate parent's inner box bounds sticky push-out, constrained by any growth row
        // ancestor between parent and viewport (`sticky_frame_of` in `sticky.rs:516-543`).
        var boxTop: Float
        var boxBottom: Float
        let boxLeft: Float
        let boxRight: Float
        if let pIdx = node.parentIndex {
            let pNode = nodes[pIdx]
            let pRect = rectOf(pNode)
            let pad = pNode.el.layout.padding
            let bdr = pNode.el.borderSides ?? Sides(
                top: pNode.el.borderWidth,
                right: pNode.el.borderWidth,
                bottom: pNode.el.borderWidth,
                left: pNode.el.borderWidth
            )
            if pIdx == sIdx {
                let curScroll = scrollOffsets[pNode.path] ?? .zero
                let contentW = max(pRect.width, scrollContentSizes[pNode.path]?.x ?? pRect.width)
                let contentH = max(pRect.height, scrollContentSizes[pNode.path]?.y ?? pRect.height)
                if pNode.flow == .rtl {
                    boxLeft = pRect.right + curScroll.x - contentW + pad.left + bdr.left
                    boxRight = pRect.right + curScroll.x - pad.right - bdr.right
                } else {
                    boxLeft = pRect.left - curScroll.x + pad.left + bdr.left
                    boxRight = pRect.left - curScroll.x + contentW - pad.right - bdr.right
                }
                boxTop = pRect.top - curScroll.y + pad.top + bdr.top
                boxBottom = pRect.top - curScroll.y + contentH - pad.bottom - bdr.bottom
            } else {
                boxLeft = pRect.left + pad.left + bdr.left + parentStickyShift.x
                boxTop = pRect.top + pad.top + bdr.top + parentStickyShift.y
                boxRight = pRect.right - pad.right - bdr.right + parentStickyShift.x
                boxBottom = pRect.bottom - pad.bottom - bdr.bottom + parentStickyShift.y
            }
            // A virtual list's sticky section header sticks across its section (4cea3d170).
            if case .top = effEdge, held == nil,
               let section = virtualStickySectionBox(node: node, parent: pNode, origin: boxTop) {
                boxTop = section.top
                boxBottom = section.bottom
            }
            if needsVertical && pIdx != sIdx && (!growthRows.isEmpty || held != nil) {
                var aCur: Int? = pIdx
                var growthRowIdx: Int? = nil
                var mayBorrow = !slice2State.foldSections.isEmpty
                while let aIdx = aCur, aIdx != sIdx {
                    let aNode = nodes[aIdx]
                    let isGrowthRow = growthRows["growth:\(aNode.path)"] != nil || growthRows["fold:\(aNode.path)"] != nil
                    if isGrowthRow {
                        if mayBorrow {
                            let id = StickyFoldSection(row: aNode.nodeId, section: pNode.nodeId)
                            boxBottom += slice2State.foldSections[id] ?? 0
                        }
                        if growthRowIdx == nil { growthRowIdx = aIdx }
                        let aRect = rectOf(aNode)
                        let aPad = aNode.el.layout.padding
                        let aBdr = aNode.el.borderSides ?? Sides(
                            top: aNode.el.borderWidth,
                            right: aNode.el.borderWidth,
                            bottom: aNode.el.borderWidth,
                            left: aNode.el.borderWidth
                        )
                        boxTop = max(boxTop, aRect.top + aPad.top + aBdr.top + parentStickyShift.y)
                        boxBottom = min(boxBottom, aRect.bottom - aPad.bottom - aBdr.bottom + parentStickyShift.y)
                    }
                    if mayBorrow, isGrowthRow || aNode.el.growthSpec != nil || aNode.el.virtualEstimate != nil {
                        mayBorrow = false
                    }
                    aCur = aNode.parentIndex
                }
                if held != nil || (!foldHeaders.isEmpty && foldHeaders.values.contains(node.path)) {
                    let rIdx = growthRowIdx ?? pIdx
                    let rNode = nodes[rIdx]
                    let rRect = rectOf(rNode)
                    let rPad = rNode.el.layout.padding
                    let rBdr = rNode.el.borderSides ?? Sides(
                        top: rNode.el.borderWidth,
                        right: rNode.el.borderWidth,
                        bottom: rNode.el.borderWidth,
                        left: rNode.el.borderWidth
                    )
                    let rPresentedContentBottom = rRect.bottom - rPad.bottom - rBdr.bottom + parentStickyShift.y
                    let rUnclampedBottom = (slice2State.unclampedBottomByPath[rNode.path] ?? rRect.bottom) - rPad.bottom - rBdr.bottom
                    let pUnclampedBottom = (slice2State.unclampedBottomByPath[pNode.path] ?? pRect.bottom) - pad.bottom - bdr.bottom
                    boxTop = -.infinity
                    boxBottom = rPresentedContentBottom - (rUnclampedBottom - pUnclampedBottom)
                }
            }
        } else {
            boxLeft = -.infinity
            boxTop = -.infinity
            boxRight = .infinity
            boxBottom = .infinity
        }

        return StickyMath.FrameBounds(
            bandTop: bandTop,
            bandBottom: bandBottom,
            boxTop: boxTop,
            boxBottom: boxBottom,
            bandLeft: bandLeft,
            bandRight: bandRight,
            boxLeft: boxLeft,
            boxRight: boxRight
        )
    }
}
