extension El {
    /// Keep this control or roving group in the Tab sequence when the
    /// platform restricts Tab to fields and lists. This never adds a key
    /// handler or changes visibility, focusability, or a negative tab index.
    public func tabAlways(_ enabled: Bool = true) -> Self {
        guard enabled || _cold?.tabAlways == true else { return self }
        var copy = self
        copy.ensureCold().tabAlways = enabled
        return copy
    }

    public var tabAlwaysEnabled: Bool { _cold?.tabAlways == true }
}

extension Runtime {
    internal func tabGroup(of index: Int) -> Int? {
        // A nested control inside a roving item belongs to its own Tab
        // stop. A roving group can itself belong to a different group.
        var current = flatNodes[index].parentIndex
        while let i = current, flatNodes.indices.contains(i) {
            let el = flatNodes[i].el
            if el.focusGroup { return i }
            if nodeTakesFocus(el) || el.hasEditLens { return nil }
            current = flatNodes[i].parentIndex
        }
        return nil
    }

    internal func restrictedTabAdmits(_ index: Int) -> Bool {
        let el = flatNodes[index].el
        if el.hasEditLens || el.role == .textInput || el._cold?.nativeView?.takesTabFocus == true ||
           el.handlers.onKey != nil || el.tabAlwaysEnabled || el.isCaretBrowsingHost {
            return true
        }
        guard let group = tabGroup(of: index) else { return false }
        let root = flatNodes[group].el
        switch root.role {
        case .listbox, .list, .tree, .grid: return true
        default: return root.tabAlwaysEnabled
        }
    }

    /// Select one stop per roving group in one pass, then order positive
    /// tab indices before the natural document order. Repeated views of one
    /// native control hand focus to the last, matching the hosted instance.
    internal func tabOrderIndices() -> [Int] {
        var controls: [Int] = []
        var seenNative: Set<NativeViewId> = []
        for index in flatNodes.indices.reversed() {
            let el = flatNodes[index].el
            guard (el.tabIndex ?? 0) >= 0, canFocusIndex(index) else { continue }
            if let id = el._cold?.nativeView?.id, !seenNative.insert(id).inserted { continue }
            controls.append(index)
        }
        var groups: [Int: (index: Int, priority: Int)] = [:]
        var stops: [(index: Int, order: Int)] = []
        for index in controls.reversed() {
            let node = flatNodes[index]
            guard let group = tabGroup(of: index) else {
                stops.append((index, node.el.tabIndex ?? 0))
                continue
            }
            let selected = node.el.itemSelected || node.el.isFocusSelected
            let priority = node.path == focusedPath ? 2 : (selected ? 1 : 0)
            if priority > (groups[group]?.priority ?? -1) {
                groups[group] = (index, priority)
            }
        }
        // If a currently focused group member was given a negative tab
        // index, keep its place while leaving. It remains absent on reentry.
        let negative = focusedPath.flatMap(currentNodeIndex).flatMap { index -> (index: Int, group: Int)? in
            guard (flatNodes[index].el.tabIndex ?? 0) < 0, canFocusIndex(index),
                  let group = tabGroup(of: index) else { return nil }
            return (index, group)
        }
        for (group, chosen) in groups {
            let index = negative?.group == group ? (negative?.index ?? chosen.index) : chosen.index
            stops.append((index, flatNodes[chosen.index].el.tabIndex ?? 0))
        }
        stops.sort { a, b in
            let left = a.order > 0 ? a.order : Int.max
            let right = b.order > 0 ? b.order : Int.max
            return left == right ? a.index < b.index : left < right
        }
        return stops.map { $0.index }
    }

    /// Disabled ancestors must also gate requests and retained focus for
    /// virtual children temporarily outside the mounted window.
    internal func focusPathEnabled(_ index: Int) -> Bool {
        focusPathEnabled(index, minimumOpacity: 0.001)
    }

    internal func focusPathEnabled(_ index: Int, minimumOpacity: Float) -> Bool {
        var parent: Int? = index
        while let i = parent {
            guard flatNodes.indices.contains(i) else { return false }
            let node = flatNodes[i]
            // Modal isolation marks ancestors outside the active modal inert
            // so they cannot take focus themselves. Only authored inertness
            // and disabled state propagate through the modal's own subtree.
            if node.isHidden || node.ancestorIndex != node.parentIndex ||
                (i == index && node.effectiveInert) || node.el.opacity <= minimumOpacity
                || node.el.isInert || node.el.a11yDisabled {
                return false
            }
            parent = node.parentIndex
        }
        return true
    }
}
