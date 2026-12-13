import RuneMotion

extension El {
    /// Keeps the same fraction of the vertical scroll range when this viewport
    /// changes size. This takes effect for an indexed list with known row heights.
    /// Explicit scroll requests, sticky bottom, touch scrolling and anchors win.
    public func scrollResizeProportion(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.setScrollResizeProportion(enabled)
        return copy
    }

    public mutating func setScrollResizeProportion(_ enabled: Bool) {
        if enabled { runtimeExtras["scroll.resizeProportion"] = true }
        else if scrollResizeProportionEnabled { runtimeExtras.removeValue(forKey: "scroll.resizeProportion") }
    }

    public var scrollResizeProportionEnabled: Bool {
        runtimeExtra("scroll.resizeProportion") as? Bool == true
    }

    fileprivate var resizesProportionally: Bool {
        scrollResizeProportionEnabled && layout.scrollAxes.contains(.vertical)
            && !layout.stickBottom && !scrollAnchorEnabled
    }
}

/// One snapshot lives for a single outer commit, including any extra layout
/// passes. Keep the original ratio to avoid accumulating rounding error when
/// the viewport (or a responsive sibling inside it) needs another measure.
internal struct ResizeProportion {
    enum Phase { case captured, predicted, resized, disproved, yielded }

    let size: Vec2
    let root: Vec2
    let position: Double
    let limit: Double
    let siblings: Double
    var phase: Phase = .captured
    var predictedSize: Vec2?
    var measuredSize: Vec2?
    var measuredLimit: Double?
    var enabled = false

    var applied: Bool { phase == .resized || phase == .predicted }

    func scaled(to maximum: Double) -> Double {
        guard maximum.isFinite, maximum > 0, limit > 0 else { return 0 }
        return min(1, max(0, position / limit)) * maximum
    }

    static func differs(_ lhs: Float, _ rhs: Float) -> Bool { abs(lhs - rhs) > 0.001 }
    static func differs(_ lhs: Vec2, _ rhs: Vec2) -> Bool { differs(lhs.x, rhs.x) || differs(lhs.y, rhs.y) }

    mutating func update(layout: LayoutStyle, viewport: Vec2) {
        let width = virtualWidthBound(layout, available: viewport.x)
        let height = virtualHeightBound(layout, available: viewport.y)
        var prediction = size
        if case .points = layout.width { prediction.x = width }
        else if !Self.differs(size.x, root.x), width.isFinite { prediction.x = width }
        if case .points = layout.height { prediction.y = height }
        else if !Self.differs(size.y, root.y), height.isFinite { prediction.y = height }
        predictedSize = prediction
    }
}

extension Runtime {
    internal func captureResizeProportions() {
        resizeProportions.removeAll(keepingCapacity: resizeProportions.count < 32)
        guard let root = flatNodes.first?.targetRect else { return }
        for listPath in activeVirtualPaths {
            guard let list = virtualLists[listPath], !list.axis.horizontal, !list.nested else { continue }
            let path = list.scrollPath
            guard let index = nodeByPath[path] else { continue }
            let node = flatNodes[index]
            guard node.el.resizesProportionally, !wasPinnedToBottom.contains(path),
                  !scrollGlidingPaths.contains(path), !scrollRequestsState.owns(path),
                  !isTouchOwning(path: path, horizontal: false) else { continue }
            func matches(_ key: String) -> Bool {
                selectsElementSelector(key, path: path, key: node.key)
            }
            if pendingScrollPages.contains(where: { matches($0.key) })
                || pendingScrollBottoms.contains(where: { matches($0.key) })
                || pendingScrollOffsets.contains(where: {
                    $0.y64 != nil && !$0.anchor && !$0.centerAnchor && matches($0.key)
                }) { continue }
            let limit = preciseScrollMax(path: path).y
            let offset = preciseScrollOffset(path: path).y
            guard limit.isFinite, limit >= 0, offset.isFinite else { continue }
            let size = Vec2(node.targetRect.width, node.targetRect.height)
            let height = nodeByPath[listPath].map { flatNodes[$0].targetRect.height } ?? 0
            let rest = limit > 0 ? max(0, limit + Double(size.y) - Double(height) - list.layoutOrigin - list.tailOmitted) : 0
            resizeProportions[path] = ResizeProportion(
                size: size, root: Vec2(root.width, root.height),
                position: offset, limit: limit, siblings: rest
            )
        }
    }

    internal func noteResizeViewport(_ el: borrowing El<State>, path: String) {
        guard var entry = resizeProportions[path] else { return }
        entry.enabled = el.resizesProportionally
        entry.update(layout: el.layout, viewport: viewport)
        resizeProportions[path] = entry
    }

    private func targetsResizeViewport(_ list: RuntimeVirtualListState, path: String) -> Bool {
        let parent = list.scrollPath
        if scrollRequestsState.owns(parent) || scrollGlidingPaths.contains(parent)
            || isTouchOwning(path: parent, horizontal: false) { return true }
        func matches(_ key: String, scope: String? = nil) -> Bool {
            guard !key.isEmpty, Self.inScrollRevealScope(scope, path: path) else { return false }
            if Self.virtualRevealRow(key, in: list.rowPlaces, path: path) != nil
                || list.axis.gridRow(revealing: key, path: path) != nil { return true }
            func inside(_ index: Int) -> Bool {
                let target = flatNodes[index].path
                return (target == parent || target.hasPrefix(parent + "/"))
                    && Self.inScrollRevealScope(scope, path: target)
            }
            for i in flatNodes.indices where inside(i) {
                if selectsElementSelector(key, path: flatNodes[i].path, key: flatNodes[i].key) { return true }
            }
            return highlightTargetWithNode(selector: key, including: inside) != nil
        }
        return pendingKeepOnScreenKeys.contains { matches($0) }
            || pendingScrollReveals.contains { matches($0.key, scope: $0.scope) }
            || pendingScrollOffsets.contains { $0.y64 != nil && ($0.anchor || $0.centerAnchor) && matches($0.key) }
    }

    private func setResizeOffset(_ position: Double, path: String) {
        var value = scrollOffsets[path] ?? .zero
        value.y = setPreciseScrollY(position, path: path)
        scrollOffsets[path] = value
        scrollStore.snap(NodeId.hash("scroll:" + path), Props.SCROLL, to: value)
    }

    /// Speculate before choosing rows. If flex later solves a different size,
    /// the next pass uses its measured viewport and total content height.
    internal func predictResizeOffset(
        _ list: inout RuntimeVirtualListState, path: String, indexed: Bool, total: Double
    ) -> Bool {
        let parent = list.scrollPath
        guard var entry = resizeProportions[parent], entry.enabled, indexed,
              !list.axis.horizontal, !list.nested, list.measuredByKey.hasSource(.known),
              entry.phase != .yielded, entry.phase != .disproved else { return false }
        if targetsResizeViewport(list, path: path) {
            entry.phase = .yielded
            resizeProportions[parent] = entry
            return false
        }
        let size = entry.measuredSize ?? entry.predictedSize ?? entry.size
        guard entry.phase == .resized || ResizeProportion.differs(entry.size, size) else { return false }
        if entry.phase == .captured { entry.phase = .predicted }
        list.viewport = max(1, size.y)
        let estimate = total + Double(list.padTop) + Double(list.padBottom) + entry.siblings - Double(list.viewport)
        setResizeOffset(entry.scaled(to: entry.measuredLimit ?? estimate), path: parent)
        list.setCamera(preciseScrollOffset(path: parent))
        resizeProportions[parent] = entry
        return true
    }

    /// Confirm with the solved content, including any changing headers and
    /// spacers omitted to keep long lists inside the Float coordinate range.
    internal func confirmResizeOffset(
        _ list: inout RuntimeVirtualListState, path: String, size: Vec2, localMaximum: Float
    ) -> (applied: Bool, retry: Bool) {
        let parent = list.scrollPath
        guard var entry = resizeProportions[parent],
              entry.phase != .yielded, entry.phase != .disproved else { return (false, false) }
        let eligible = entry.enabled && list.isIndexed && !list.axis.horizontal && !list.nested
            && list.measuredByKey.hasSource(.known)
        guard eligible, ResizeProportion.differs(size, entry.size) else {
            guard entry.applied else { return (false, false) }
            setResizeOffset(entry.position, path: parent)
            entry.phase = .disproved
            resizeProportions[parent] = entry
            return (false, true)
        }
        if targetsResizeViewport(list, path: path) {
            if entry.applied { setResizeOffset(entry.position, path: parent) }
            entry.phase = .yielded
            resizeProportions[parent] = entry
            return (false, false)
        }
        var limit = Double(localMaximum)
        if var wide = wideScrollLayouts[parent] {
            wide.measure(localMaximum: localMaximum, viewport: size.y)
            limit = wide.maximum
        }
        entry.phase = .resized
        entry.measuredSize = size
        entry.measuredLimit = limit
        resizeProportions[parent] = entry
        setResizeOffset(entry.scaled(to: limit), path: parent)
        list.viewport = max(1, size.y)
        list.setCamera(preciseScrollOffset(path: parent))
        return (true, false)
    }

    internal func finishResizeProportions() {
        for (path, entry) in resizeProportions where nodeByPath[path] != nil {
            switch entry.phase {
            case .resized, .disproved:
                let shift = preciseScrollOffset(path: path).y - entry.position
                if abs(shift) > 0.000001 {
                    noteSnapPhaseAnchorShift(viewport: path, delta: shift)
                    noteScrollSource(.programmatic, path: path)
                }
            case .predicted:
                setResizeOffset(entry.position, path: path)
            case .captured, .yielded:
                break
            }
        }
        resizeProportions.removeAll(keepingCapacity: resizeProportions.count < 32)
    }
}
