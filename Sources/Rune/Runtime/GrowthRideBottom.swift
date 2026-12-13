extension Runtime {
    /// The rider's natural layout can include rows that have not yet opened.
    /// Count their remaining travel once, even when a containing row also
    /// animates its own height. Scrollports have an independent layout.
    internal func nestedGrowthHeightDelta(in root: borrowing El<State>, path: String) -> Float {
        let style = root.layout
        guard !style.isAbsolute, !style.displayNone, style.scrollAxes.isEmpty,
              root.virtualEstimate == nil, root.virtualRowsSource == nil, !root.children.isEmpty else { return 0 }
        let stack = root.growthSpec != nil
        let vertical = style.displayMode == .block || (style.displayMode == .flex
            && (style.direction == .column || style.direction == .columnReverse))
        var total: Float = 0
        var opening: Float = 0
        var closing: Float = 0
        var seen: [String: Int] = [:]
        for (index, child) in root.children.enumerated() {
            let (segment, _) = layoutPathSegment(keyId: child.storageKeyId, siblingIndex: index, siblingKeysSeen: &seen)
            guard !child.layout.isAbsolute, !child.layout.displayNone, child.layout.scrollAxes.isEmpty,
                  child.virtualEstimate == nil, child.virtualRowsSource == nil else { continue }
            let childPath = child.portalMeta?.path(child.storageKeyId) ?? path + "/" + segment
            let nested = nestedGrowthHeightDelta(in: child, path: childPath)
            if stack {
                let key = (child.foldGlideSpec == nil ? "growth:" : "fold:") + childPath
                let own = growthRows[key].map { $0.naturalHeight - $0.track.h } ?? 0
                total += max(0, own, nested) + min(0, own, nested)
            } else if vertical {
                total += nested
            } else {
                opening = max(opening, nested)
                closing = min(closing, nested)
            }
        }
        if stack, let rows = growthStacks[path] {
            for key in rows.closing.keys { total -= growthRows[key]?.track.h ?? 0 }
        }
        return total + opening + closing
    }
}
