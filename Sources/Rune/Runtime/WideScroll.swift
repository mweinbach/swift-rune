import RuneMotion

/// Giant offscreen rows live in Double document coordinates. Layout and paint
/// only see the mounted window, which fits in ordinary Float screen space.
internal struct WideScrollLayout: Sendable {
    let origin: Double
    let tail: Double
    let extent: Double
    var maximum: Double

    init(origin: Double, tail: Double, extent: Double, viewport: Float) {
        self.origin = origin
        self.tail = tail
        self.extent = extent
        maximum = max(0, extent - Double(viewport))
    }

    mutating func measure(localMaximum: Float, viewport: Float) {
        let mounted = max(0, extent - origin - tail - Double(viewport))
        // A closing or opening growth row can extend or shorten the actual
        // mounted window relative to the extent used during selection.
        maximum = max(0, extent - Double(viewport) + (Double(localMaximum) - mounted))
    }
}

extension RuntimeVirtualListState {
    /// Only rebase the sole in-flow vertical list of a scroll viewport. A
    /// trailing sibling or enclosing wrapper must keep the document spacers
    /// so its layout remains downstream of the list.
    mutating func rebase(
        soleScrollChild: Bool, mounted: Range<Int>, prefix: VirtualOffsets
    ) -> WideScrollLayout? {
        layoutOrigin = 0
        tailOmitted = 0
        guard soleScrollChild, axis.usesGrowthRows, !nested else { return nil }
        let index = prefix.extents
        let before = index.offset(of: mounted.lowerBound)
        let end = mounted.isEmpty ? before : index.rowEnd(mounted.upperBound)
        let after = max(0, index.totalExtent - end)
        guard before > 131_072 || after > 131_072 else { return nil }
        layoutOrigin = before
        tailOmitted = after
        return WideScrollLayout(
            origin: before, tail: after,
            extent: Double(top) + Double(padTop) + index.totalExtent + Double(padBottom),
            viewport: viewport
        )
    }

    mutating func setCamera(_ position: SIMD2<Double>) {
        camera = max(0, (axis.horizontal ? position.x : position.y) - Double(top))
    }

    mutating func rememberAnchor(
        _ visible: Range<Int>, at offset: Float, prefix: VirtualOffsets, pinned: Bool
    ) {
        guard !pinned, !passed, let first = eligibleAnchorRow(in: visible) else {
            if noAnchor || pinned || passed || !visible.isEmpty {
                lastAnchorKey = nil
                lastAnchorPrefixY = 0
                lastAnchorLocalY = 0
            }
            return
        }
        let row = visible.first { measuredByKey.heights[$0] != nil && eligibleAnchorKey(row: $0) != nil }
            ?? visible.first { measuredByKey.hasKnownHeight(at: $0) && eligibleAnchorKey(row: $0) != nil }
            ?? first
        let start = Double(padTop) + prefix.wide(row)
        lastAnchorKey = lastKeys[row]
        lastAnchorPrefixY = start
        lastAnchorLocalY = Float(preciseOffset(offset) - start)
    }
}

extension Runtime {
    /// The offset of this key's nearest scroll viewport in document points.
    public func scrollOffsetF64(forKey key: String) -> SIMD2<Double>? {
        guard let index = scrollViewportForOffset(key: key, x: 0, y: 0) else { return nil }
        return preciseScrollOffset(path: flatNodes[index].path)
    }

    /// The scroll range before converting any positions to a Float layout.
    public func scrollMaxF64(forKey key: String) -> SIMD2<Double>? {
        guard let index = scrollViewportForOffset(key: key, x: 0, y: 0) else { return nil }
        return preciseScrollMax(path: flatNodes[index].path)
    }

    public func scrollMax64(forKey key: String) -> SIMD2<Double> {
        scrollMaxF64(forKey: key) ?? .zero
    }

    internal func preciseScrollOffset(path: String) -> SIMD2<Double> {
        scrollCommands.offset(scrollOffsets[path] ?? .zero, path: path)
    }

    internal func preciseScrollMax(path: String) -> SIMD2<Double> {
        let value = scrollMaxExtents[path] ?? .zero
        if let layout = wideScrollLayouts[path], Float(layout.maximum) == value.y {
            return SIMD2(Double(value.x), layout.maximum)
        }
        return SIMD2(Double(value.x), Double(value.y))
    }

    internal func projectedScrollY(path: String, offset: Vec2) -> Float {
        guard let layout = wideScrollLayouts[path] else { return offset.y }
        return Float(scrollCommands.offset(offset, path: path).y - layout.origin)
    }

    @discardableResult
    internal func setPreciseScrollY(_ value: Double, path: String) -> Float {
        var position = preciseScrollOffset(path: path)
        position.y = value
        scrollCommands.store(position, path: path)
        return Float(value)
    }

    internal func noteWideMaximum(_ path: String, local: Float, viewport: Float) -> Float {
        guard var layout = wideScrollLayouts[path] else { return local }
        layout.measure(localMaximum: local, viewport: viewport)
        wideScrollLayouts[path] = layout
        scrollContentSizes[path]?.y = Float(layout.maximum + Double(viewport))
        return Float(layout.maximum)
    }
}
