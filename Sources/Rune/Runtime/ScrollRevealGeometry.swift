import RuneMotion

extension Runtime {
    /// The host's visual viewport in window points, accounting for pan and on-screen keyboards.
    public func setVisualViewportY(_ range: ClosedRange<Float>?) {
        let band = range.flatMap {
            $0.lowerBound.isFinite && $0.upperBound.isFinite && $0.upperBound > $0.lowerBound ? $0 : nil
        }
        if visualViewportY != band {
            visualViewportY = band
            cxSettings.keyboardRead.geometryPending = true
            if band != nil { selectionState.pendingFollowCaret = true }
            markNeedsCommit()
        }
    }

    /// Retain the layout span when the host has no usable overlap (for example, during rotation).
    internal func visibleViewportBand(start: Double, height: Double) -> (inset: Double, height: Double) {
        guard start.isFinite, height.isFinite, height > 0 else { return (0, height) }
        let scale = max(0.001, Double(zoom()))
        let top: Double, bottom: Double
        if let band = visualViewportY {
            top = Double(band.lowerBound) / scale
            bottom = Double(band.upperBound) / scale
        } else if keyboardInset() > 0 {
            top = 0
            bottom = max(0, Double(viewport.y) - Double(keyboardInset()) / scale)
        } else {
            return (0, height)
        }
        let low = max(start, top)
        let high = min(start + height, bottom)
        return high > low ? (low - start, high - low) : (0, height)
    }

    /// Scope by the resolved row index, including wrapped text below keyed intermediate nodes.
    internal func scrollTarget(in row: Int, highlight: String?) -> (nodeIndex: Int, rect: MotionRect) {
        if let highlight, let hit = highlightTargetWithNode(selector: highlight, including: { candidate in
            guard !self.subtreeExiting(candidate) else { return false }
            var current: Int? = candidate
            while let index = current {
                if index == row { return true }
                current = self.flatNodes[index].parentIndex
            }
            return false
        }) { return hit }
        return (row, flatNodes[row].targetRect)
    }
}
