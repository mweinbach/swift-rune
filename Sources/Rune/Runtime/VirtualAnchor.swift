extension El {
    /// Excludes this element from automatic scroll anchor selection. A
    /// viewport or list opts out as a whole. Individual rows and tiles can
    /// leave the next visible item eligible for capture.
    public mutating func setNoScrollAnchor(_ disabled: Bool = true) {
        guard disabled || _cold != nil else { return }
        let cold = ensureCold()
        cold.noScrollAnchor = disabled
        if disabled { cold.scrollAnchorEnabled = false }
    }

    public var excludesScrollAnchor: Bool { _cold?.noScrollAnchor == true }
}

extension RuntimeVirtualListState {
    /// Mark the authored key as rows enter the mounted window. Keep the mark
    /// across temporary unmounts and discard it when the key space changes.
    mutating func recordAnchorExclusions<State>(row: Int, element: borrowing El<State>) {
        func set(_ excluded: Bool, key: String) {
            if excluded { excludedAnchorKeys.insert(key) }
            else if !excludedAnchorKeys.isEmpty { excludedAnchorKeys.remove(key) }
        }
        if axis.isGrid {
            let indices = axis.itemRange(ofRows: row..<(row + 1))
            for (index, child) in zip(indices, element.children) {
                set(child.excludesScrollAnchor, key: axis.gridTiles.keys[index])
            }
        } else if lastKeys.indices.contains(row) {
            set(element.excludesScrollAnchor, key: lastKeys[row])
        }
    }

    func eligibleAnchorKey(row: Int) -> String? {
        guard !noAnchor, lastKeys.indices.contains(row) else { return nil }
        if axis.isGrid {
            for tile in axis.itemRange(ofRows: row..<(row + 1)) {
                let key = axis.gridTiles.keys[tile]
                if !excludedAnchorKeys.contains(key) { return key }
            }
            return nil
        }
        let key = lastKeys[row]
        return excludedAnchorKeys.contains(key) ? nil : key
    }

    func eligibleAnchorRow(in visible: Range<Int>) -> Int? {
        guard !noAnchor, !visible.isEmpty else { return nil }
        if excludedAnchorKeys.isEmpty { return visible.lowerBound }
        return visible.first { eligibleAnchorKey(row: $0) != nil }
    }

    func scrollAnchor(offset: Double, prefix: VirtualOffsets) -> ScrollAnchor? {
        guard !noAnchor, offset.isFinite, viewport.isFinite, viewport > 0 else { return nil }
        let origin = max(0, offset - Double(top))
        let limit = offset + Double(viewport) - Double(top)
        guard limit.isFinite, limit > origin else { return nil }
        let pad = Double(padTop)
        let first = prefix.extents.firstEnding(after: origin, padding: pad)
        guard first < lastKeys.count else { return nil }
        for row in first..<lastKeys.count {
            let start = pad + prefix.wide(row)
            guard start.isFinite, start < limit else { break }
            if let stored = eligibleAnchorKey(row: row) {
                let key = VirtualRowKeyEncoding.authoredKey(stored) ?? stored
                return .fromViewportOffset(key, Double(top) + start - offset)
            }
        }
        return nil
    }
}

extension Runtime {
    /// Captures the first eligible visible item from the last committed list.
    /// The relative start is measured along the list's own scrolling axis.
    public func virtualAnchorWide(_ key: String) -> ScrollAnchor? {
        guard !key.isEmpty, !activeVirtualPaths.isEmpty,
              let index = flatNodes.indices.first(where: { i in
                  let node = flatNodes[i]
                  return selectsElementSelector(key, path: node.path, key: node.key) && !subtreeExiting(i)
              }) else { return nil }
        let node = flatNodes[index]
        guard activeVirtualPaths.contains(node.path), let list = virtualLists[node.path] else { return nil }
        let position = preciseScrollOffset(path: list.scrollPath)
        let prefix = list.computeOffsets(estimated: node.el.effectiveVirtualEstimate).prefix
        return list.scrollAnchor(offset: list.axis.horizontal ? position.x : position.y, prefix: prefix)
    }

    public func virtualAnchor(_ key: String) -> (key: String, offset: Float)? {
        virtualAnchorWide(key).map { ($0.key, Float($0.viewportRelativeStart)) }
    }
}
