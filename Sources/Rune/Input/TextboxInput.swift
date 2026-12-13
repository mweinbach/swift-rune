extension Runtime {
    /// Padding on a textbox presents a larger target only when one editor
    /// can take focus. The candidates are collected with the layout indices,
    /// but eligibility and actual ancestry are checked at the point of use.
    func textboxInput(_ i: Int, indexed: Bool = true) -> Int? {
        guard flatNodes.indices.contains(i) else { return nil }
        let node = flatNodes[i]
        if node.el.hasEditLens { return canFocusIndex(i) ? i : nil }
        guard node.el.role == .textInput else { return nil }

        func isEditor(_ index: Int) -> Bool {
            guard index > i, flatNodes.indices.contains(index), flatNodes[index].el.hasEditLens else { return false }
            var next = flatNodes[index].ancestorIndex
            while let parent = next, parent >= i {
                if parent == i { return canFocusIndex(index) }
                next = flatNodes[parent].ancestorIndex
            }
            return false
        }

        var found: Int?
        if indexed && layoutObservers.authored.count == flatNodes.count {
            let inputs = layoutObservers.editors
            var start = 0
            var end = inputs.count
            while start < end {
                let mid = start + (end - start) / 2
                if inputs[mid] <= i { start = mid + 1 } else { end = mid }
            }
            for index in inputs[start...] where isEditor(index) {
                if found != nil { return nil }
                found = index
            }
        } else {
            // A synchronous commit can query the pending tree before its
            // observer indices have replaced the last publication.
            for index in (i + 1)..<flatNodes.count where isEditor(index) {
                if found != nil { return nil }
                found = index
            }
        }
        return found
    }
}
