import Foundation

/// F6 returns to the last control visited in each of the sixteen most recent
/// panes, even if another pane temporarily took focus.
internal struct FocusLandmarks: Sendable {
    private(set) var recent: [(pane: String, path: String)] = []

    mutating func remember(_ pane: String, path: String) {
        if recent.first?.pane == pane && recent.first?.path == path { return }
        if let old = recent.firstIndex(where: { $0.pane == pane }) {
            recent.remove(at: old)
        } else if recent.count == 16 {
            recent.removeLast()
        }
        recent.insert((pane, path), at: 0)
    }

    func recalled(_ pane: String) -> String? { recent.first { $0.pane == pane }?.path }
}

extension El {
    /// Prefer this control (or this roving group's current tab stop) on the
    /// first F6 entry into its nearest landmark. Remembered focus wins.
    public func landmarkEntry(_ enabled: Bool = true) -> Self {
        var result = self
        if enabled {
            result.ensureCold().runtimeExtras["landmarkEntry"] = true
        } else if isLandmarkEntry {
            result.ensureCold().runtimeExtras.removeValue(forKey: "landmarkEntry")
        }
        return result
    }

    internal var isLandmarkEntry: Bool {
        _cold?.runtimeExtras["landmarkEntry"] as? Bool == true
    }
}

extension Runtime {
    private func isLandmark(_ i: Int) -> Bool {
        let el = flatNodes[i].el
        switch el.role {
        case .banner, .complementary, .form, .main, .navigation, .search:
            return true
        case .region:
            return el.a11yLabel?.contains(where: { !$0.isWhitespace }) == true
        default:
            return false
        }
    }

    private func owningLandmark(of index: Int) -> Int? {
        var current: Int? = index
        var remaining = flatNodes.count
        while let i = current, flatNodes.indices.contains(i), remaining > 0 {
            if isLandmark(i) { return i }
            current = flatNodes[i].ancestorIndex
            remaining -= 1
        }
        return nil
    }

    internal func rememberFocusedLandmark() {
        guard let path = focusedPath, let index = currentNodeIndex(path),
              let owner = owningLandmark(of: index) else { return }
        inputMachines.focusMachine.landmarks.remember(flatNodes[owner].path, path: path)
    }

    internal func cycleLandmark(_ event: KeyEvent, at now: Double) -> Bool {
        guard event.key == .f(6), !event.mods.alt, !event.mods.ctrl, !event.mods.cmd,
              !event.mods.logo, keyLayerRoute.scope == nil, activeModalPath == nil,
              scopedModalLayer(containing: focusedPath) == nil else { return false }
        // Only the closest landmark owns a control. A wrapping landmark
        // with no controls of its own must not duplicate the first child.
        var first: [Int: Int] = [:]
        var preferred: [Int: Int] = [:]
        for item in tabOrderIndices() {
            guard let owner = owningLandmark(of: item) else { continue }
            if first[owner] == nil { first[owner] = item }
            if preferred[owner] == nil,
               flatNodes[item].el.isLandmarkEntry ||
               findFocusGroupAncestor(of: item).map({ flatNodes[$0].el.isLandmarkEntry && owningLandmark(of: $0) == owner }) == true {
                preferred[owner] = item
            }
        }
        // Programmatically focusable entries need not be ordinary Tab stops.
        for i in flatNodes.indices where flatNodes[i].el.isLandmarkEntry {
            if let owner = owningLandmark(of: i), preferred[owner] == nil, canFocusIndex(i), !subtreeExiting(i) {
                preferred[owner] = i
            }
        }
        var marks: [(index: Int, first: Int)] = []
        var here: Int?
        let focused = focusedPath.flatMap(currentNodeIndex)
        for i in flatNodes.indices where isLandmark(i) {
            let node = flatNodes[i]
            guard !node.isHidden, !node.effectiveInert, node.targetRect.width > 0, node.targetRect.height > 0,
                  !subtreeExiting(i), let entry = preferred[i] ?? first[i] else { continue }
            if let focused, nodeInsideLayer(focused, i) { here = marks.count }
            marks.append((i, entry))
        }
        guard !marks.isEmpty else { return false }
        let back = event.mods.shift
        let next = here.map { ($0 + (back ? marks.count - 1 : 1)) % marks.count } ?? (back ? marks.count - 1 : 0)
        let mark = marks[next]
        let saved = inputMachines.focusMachine.landmarks.recalled(flatNodes[mark.index].path)
        let target = saved.flatMap { path -> Int? in
            guard let i = currentNodeIndex(path), canFocusIndex(i), !subtreeExiting(i),
                  owningLandmark(of: i) == mark.index else { return nil }
            return i
        } ?? mark.first
        focusTabStop(target, backward: back)
        hoveredHighlightActive = false
        focusVisible = true
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    /// A callback explicitly positioning a viewport takes precedence over
    /// keyboard focus reveal, without suppressing reveals in unrelated panes.
    internal func overridesFocusReveal(_ tx: Tx, target: Int) -> Bool {
        if tx.blurFocusRequested { return true }
        if let key = tx.requestedFocusKey,
           (key != flatNodes[target].path && key != flatNodes[target].key ||
            !Self.matchesFocusScope(tx.requestedFocusScope, path: flatNodes[target].path)) { return true }
        guard !tx.scrollRevealRequests.isEmpty || !tx.scrollOffsetRequests.isEmpty ||
                !tx.scrollBottomRequests.isEmpty || !tx.scrollPageRequests.isEmpty ||
                !tx.stopScrollKeys.isEmpty else { return false }
        func contains(_ index: Int, selector: String) -> Bool {
            let node = flatNodes[index]
            return node.path == selector || selectsElementSelector(selector, path: node.path, key: node.key)
        }
        func affects(_ key: String) -> Bool {
            var current: Int? = target
            while let i = current {
                if !flatNodes[i].el.layout.scrollAxes.isEmpty && contains(i, selector: key) { return true }
                current = flatNodes[i].ancestorIndex
            }
            return false
        }
        if tx.scrollOffsetRequests.contains(where: { affects($0.key) }) ||
            tx.scrollBottomRequests.contains(where: { affects($0.key) }) ||
            tx.scrollPageRequests.contains(where: { affects($0.key) }) ||
            tx.stopScrollKeys.contains(where: affects) { return true }
        for request in tx.scrollRevealRequests {
            if let scope = request.scope {
                var current: Int? = target
                while let i = current, !contains(i, selector: scope) { current = flatNodes[i].ancestorIndex }
                if current == nil { continue }
            }
            let requested = flatNodes.indices.first { contains($0, selector: request.key) && !subtreeExiting($0) }
            var current = requested ?? flatNodes[target].ancestorIndex
            while let i = current {
                if !flatNodes[i].el.layout.scrollAxes.isEmpty {
                    if requested == nil || nodeInsideLayer(target, i) { return true }
                    break
                }
                current = flatNodes[i].ancestorIndex
            }
        }
        return false
    }
}
