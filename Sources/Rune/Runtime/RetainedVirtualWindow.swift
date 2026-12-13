import RuneMotion

extension Runtime {
    /// A default populated range follows actual measured content. An indexed
    /// list's estimates can change without a new authored layer spec.
    internal func effectiveRetainedScrollSpec(_ idx: Int, baseBounds: PresentRect,
                                              spec authored: RetainedLayerSpec) -> RetainedLayerSpec {
        let node = flatNodes[idx]
        let axes = node.el.layout.scrollAxes
        guard var scroll = authored.scroll, !axes.isEmpty, scrollOffsets[node.path] != nil else { return authored }
        let extent = preciseScrollMax(path: node.path)
        let maxX = axes.contains(.horizontal) ? Float(max(0, extent.x) + Double(baseBounds.w)) : 0
        let maxY = axes.contains(.vertical) ? Float(max(0, extent.y) + Double(baseBounds.h)) : 0
        let range = scroll.populated
        if range == .vertical(0, 0) {
            scroll.populated = PopulatedRange(minX: 0, maxX: maxX, minY: 0, maxY: maxY)
        } else if range.minY <= 0, range.maxX <= range.minX, (try? structuralVirtualListForViewport(idx)) != nil {
            scroll.populated = .vertical(0, maxY)
        }
        return authored.withScroll(scroll)
    }

    internal func structuralVirtualListForViewport(_ idx: Int) throws(PoseRejectReason)
        -> (Int, RuntimeVirtualListState)? {
        guard flatNodes.indices.contains(idx) else { throw .generationMismatch }
        let root = flatNodes[idx], path = root.path
        let members = virtualLists.filter { $0.value.scrollPath == path }
        guard let (listPath, list) = members.first else { return nil }
        let offset = preciseScrollOffset(path: path), maxScroll = preciseScrollMax(path: path)
        guard members.count == 1, root.el.layout.scrollAxes == .vertical,
              !root.el.layout.stickBottom || (offset.y < maxScroll.y - 1 && slice2State.scrollSlacks[path]?.moving != true),
              slice2State.scrollModes[path]?.hand.laid == nil,
              root.el.scrollSnapSpec == nil, !wasPinnedToBottom.contains(path),
              !scrollGlidingPaths.contains(path), slice2State.scrollSlacks[path]?.height ?? 0 == 0,
              offset.x == 0, maxScroll.x == 0, offset.y.isFinite, maxScroll.y.isFinite,
              offset.y >= -1e-3, offset.y <= maxScroll.y + 1e-3, offset.y < POSE_VIRTUAL_REBASE_LIMIT_PT,
              let i = nodeByPath[listPath], i > idx, i < retainedSubtreeEnd(idx),
              list.isIndexed, list.axis.usesGrowthRows, !list.nested, !list.passed, !list.isRebased,
              list.stickyHeaders == nil, list.pinnedHeader == nil, list.lastSelectedKey == nil,
              !list.rowPlaces.hasDuplicates else { throw .unsupportedSubtree }
        let node = flatNodes[i]
        guard node.flow != .rtl, node.el.layout.scrollAxes.isEmpty, node.el._cold?.virtualItemsSource == nil,
              !hasNonVisibleRowsObserver(node.el) else { throw .unsupportedSubtree }
        var ancestor = node.parentIndex
        while let parent = ancestor, parent != idx {
            let n = flatNodes[parent]
            guard n.el.layout.scrollAxes.isEmpty, n.el.virtualRowsSource == nil, n.el._cold?.virtualItemsSource == nil
            else { throw .unsupportedSubtree }
            ancestor = n.parentIndex
        }
        guard ancestor == idx else { throw .unsupportedSubtree }
        let prefix = listPath + "/"
        if let focus = focusedPath, focus == listPath || focus.hasPrefix(prefix) { throw .unsupportedSubtree }
        if virtualInputs.values.contains(where: { $0.path == listPath || $0.path.hasPrefix(prefix) }) {
            throw .unsupportedSubtree
        }
        return (i, list)
    }

    internal func eligibleVirtualListForViewport(_ idx: Int) throws(PoseRejectReason)
        -> (Int, RuntimeVirtualListState)? {
        guard let (i, list) = try structuralVirtualListForViewport(idx) else { return nil }
        let range = list.lastMountedRange
        guard !virtualFill.isActive, !list.wantsMoreFrames, list.missingOverscanRows == 0,
              !list.measuredByKey.hasStaleExtents, list.lastMountedSnapshot != nil,
              !range.isEmpty, range.upperBound <= list.lastKeys.count,
              list.viewport.isFinite, list.viewport > 0, list.top.isFinite, list.top >= 0,
              list.padTop.isFinite, list.padTop >= 0 else { throw .unsupportedSubtree }
        if flatNodes[i].el.handlers.onVisibleRows != nil, list.reportedVisibleRange == nil {
            throw .unsupportedSubtree
        }
        return (i, list)
    }

    internal func buildVirtualWindowCertificate(_ cap: OpenRetainedCapture,
                                                coverage: inout PaintedCoverage) -> VirtualWindowCertificate? {
        let pair: (Int, RuntimeVirtualListState)?
        do { pair = try eligibleVirtualListForViewport(cap.nodeIndex) }
        catch {
            coverage.hasPoseBlockingDescendants = true
            return nil
        }
        guard let (idx, list) = pair else { return nil }
        let root = flatNodes[cap.nodeIndex], node = flatNodes[idx]
        let position = preciseScrollOffset(path: root.path)
        let range = list.lastMountedRange
        let prefix = list.computeOffsets(estimated: node.el.effectiveVirtualEstimate).prefix
        let pad = Double(list.padTop), height = Double(list.viewport), count = list.lastKeys.count
        let maximum = list.maxOffset(viewport: list.viewport, prefix: prefix)
        guard !coverage.hasPoseBlockingDescendants else { return nil }
        let bounds = coverage.thresholdBounds
        let scrollMax = preciseScrollMax(path: root.path)
        var cert = VirtualWindowCertificate(
            ownerNode: cap.rootNode, listNode: node.nodeId, commitGen: UInt64(viewCommitCount), nodesGen: layoutCommitGen,
            keysGen: list.lastKeysVersion ?? layoutCommitGen, layoutGen: layoutCommitGen,
            extentsGen: prefix.extents.mutationGeneration, totalRows: count,
            mountedStart: range.lowerBound, mountedEnd: range.upperBound, contentOrigin: cap.baseBounds.origin,
            viewport: presentViewport, dpiScale: cap.dpiScale, listTopPt: Double(list.top), listPadTopPt: pad,
            listViewportPt: height, scrollMaxYPt: scrollMax.y, maxListOffsetPt: maximum,
            edgePt: height * Double(list.edgeScreens), mountedStartEndPt: pad + list.rowEndWide(range.lowerBound, prefix: prefix),
            mountedEndStartPt: pad + prefix.wide(range.upperBound), paintedInterval: coverage.paintedInterval,
            visibleOffsetMinPt: -.infinity, visibleOffsetMaxExclPt: .infinity,
            visibleBottomMinExclPt: -.infinity, visibleBottomMaxInclPt: .infinity,
            offsetMinPt: bounds.minPt, offsetMaxPt: bounds.maxPt,
            offsetMinInclusive: bounds.minInclusive, offsetMaxInclusive: bounds.maxInclusive
        )
        if node.el.handlers.onVisibleRows != nil, let observed = list.reportedVisibleRange {
            let at = min(maximum, cert.listOffsetAt(position.y))
            let drawn = min(maximum, cert.listOffsetAt(Double(cap.bakedScrollOffset.y)))
            let minAt = min(at, drawn), maxAt = max(at, drawn)
            let start = observed.lowerBound, end = observed.upperBound
            let epsilon = 1e-7
            cert.hasVisibleRowsObserver = true
            cert.observedVisibleStart = start
            cert.observedVisibleEnd = end
            if start > 0 {
                cert.visibleOffsetMinPt = min(minAt, pad + list.rowEndWide(start, prefix: prefix) + epsilon)
            }
            if start < count {
                cert.visibleOffsetMaxExclPt = pad + list.rowEndWide(start + 1, prefix: prefix) - epsilon
            }
            if end > start { cert.visibleBottomMinExclPt = pad + prefix.wide(end - 1) + epsilon }
            if end < count { cert.visibleBottomMaxInclPt = max(maxAt + height, pad + prefix.wide(end) - epsilon) }
            for offset in [at, drawn] {
                let live = list.visibleRange(offset: Float(offset), viewport: list.viewport, prefix: prefix, count: count)
                if live != observed { coverage.hasPoseBlockingDescendants = true; return nil }
            }
        }
        let size = cap.baseBounds.size
        guard cert.validateStatic(rootNode: cap.rootNode, viewport: presentViewport, dpiScale: cap.dpiScale),
              cert.admitsScrollOffset(scrollX: position.x, scrollY: position.y, viewportSize: size),
              cert.admitsVisualScrollOffset(scrollX: Double(cap.bakedScrollOffset.x), scrollY: Double(cap.bakedScrollOffset.y),
                                      viewportSize: size) else {
            coverage.hasPoseBlockingDescendants = true
            return nil
        }
        return cert
    }

    internal func verifyArmedVirtualWindowLive(_ armed: ArmedPoseLayer,
                                               candidateScroll: (Double, Double)?) throws(PoseRejectReason) {
        if let viewport = nodeIndexById[armed.rootNode], !flatNodes[viewport].el.layout.scrollAxes.isEmpty {
            let path = flatNodes[viewport].path
            guard scrollOffsets[path] != nil else { throw .generationMismatch }
            let slack = slice2State.scrollSlacks[path]
            guard slice2State.scrollModes[path]?.hand.laid == nil, (slack?.height ?? 0) == 0, slack?.moving != true
            else { throw .unsupportedSubtree }
            let bounds = armed.paintedCoverage.thresholdBounds
            let maxY = preciseScrollMax(path: path).y
            guard bounds.scrollMaxYPt.bitPattern == maxY.bitPattern else { throw .generationMismatch }
            let y = candidateScroll?.1 ?? preciseScrollOffset(path: path).y
            guard bounds.admits(y), !wasPinnedToBottom.contains(path) else { throw .outsidePaintedCoverage }
            guard viewportObserversReported(viewport, at: min(maxY, max(0, y))) else { throw .unsupportedSubtree }
        }
        guard let cert = armed.virtualWindow else {
            if !virtualLists.isEmpty, let path = mountedNode(armed.rootNode)?.path,
               virtualLists.values.contains(where: { $0.scrollPath == path }) { throw .unsupportedSubtree }
            return
        }
        guard cert.commitGen == UInt64(viewCommitCount), cert.nodesGen == layoutCommitGen,
              let root = nodeIndexById[armed.rootNode] else { throw .generationMismatch }
        guard let idx = nodeIndexById[cert.listNode], let list = virtualLists[flatNodes[idx].path]
        else { throw .generationMismatch }
        let node = flatNodes[idx], path = flatNodes[root].path
        let prefix = list.computeOffsets(estimated: node.el.effectiveVirtualEstimate).prefix
        guard node.nodeId == cert.listNode, (list.lastKeysVersion ?? layoutCommitGen) == cert.keysGen,
              cert.layoutGen == layoutCommitGen, prefix.extents.mutationGeneration == cert.extentsGen,
              list.lastKeys.count == cert.totalRows, list.lastMountedRange == cert.mountedStart..<cert.mountedEnd,
              Double(list.top) == cert.listTopPt, Double(list.viewport) == cert.listViewportPt,
              Double(list.padTop) == cert.listPadTopPt, list.maxOffset(viewport: list.viewport, prefix: prefix) == cert.maxListOffsetPt,
              Double(list.viewport) * Double(list.edgeScreens) == cert.edgePt,
              preciseScrollMax(path: path).y == cert.scrollMaxYPt else { throw .generationMismatch }
        if cert.hasVisibleRowsObserver, list.reportedVisibleRange != cert.observedVisibleStart..<cert.observedVisibleEnd {
            throw .generationMismatch
        }
        guard cert.validateStatic(rootNode: armed.rootNode, viewport: presentViewport, dpiScale: pixelScale)
        else { throw .viewportOrDpiChanged }
        let live = preciseScrollOffset(path: path)
        let (x, y) = candidateScroll ?? (live.x, live.y)
        let scale = armed.dpiScale, size = armed.baseBounds.size
        let snappedX = Double((Float(x) * scale).rounded() / scale)
        let snappedY = Double((Float(y) * scale).rounded() / scale)
        guard cert.admitsScrollOffset(scrollX: x, scrollY: y, viewportSize: size),
              cert.admitsVisualScrollOffset(scrollX: snappedX, scrollY: snappedY, viewportSize: size) else {
            throw .outsidePaintedCoverage
        }
        guard try eligibleVirtualListForViewport(root)?.0 == idx else { throw .unsupportedSubtree }
    }
}
