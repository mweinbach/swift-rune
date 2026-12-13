import RuneMotion

extension El {
    /// Give each row of a selectable document a keyboard stop, before its
    /// links and other controls. A row with no selectable text exposes its
    /// controls only. Requires both selectionGroup and caretBrowsing.
    public func caretRowStops(_ enabled: Bool = true) -> Self {
        guard enabled || _cold?.caretRowStops == true else { return self }
        var copy = self
        copy.ensureCold().caretRowStops = enabled
        return copy
    }

    var isCaretRowHost: Bool {
        _cold?.caretRowStops == true && isSelectionGroup && isCaretBrowsingHost
    }
}

/// A fixed row contributes one slot, an entire virtual list a single
/// segment whose row count can be arbitrarily large.
private struct BrowseRowSegment {
    var root: String
    var count: Int
    var virtual: Bool
}

private struct BrowseRowAddress {
    var root: String
    var row: Int = 0
}

extension Runtime {
    func caretRowHost(of index: Int) -> Int? {
        var cursor: Int? = index
        while let i = cursor, flatNodes.indices.contains(i) {
            if flatNodes[i].el.isCaretRowHost, canFocusIndex(i) { return i }
            cursor = flatNodes[i].parentIndex
        }
        return nil
    }

    private func topBrowseLists(_ host: Int) -> [String] {
        var result: [String] = []
        for item in browseVirtualLists(host) {
            if result.last.map({ item.path.hasPrefix($0 + "/") }) != true { result.append(item.path) }
        }
        return result
    }

    /// A wrapper around a virtual list is transparent. Its siblings before
    /// and after the list can still be individual fixed keyboard stops.
    func caretRowOwner(host: Int, of index: Int) -> Int? {
        rowOwner(host, index: index, lists: topBrowseLists(host))
    }

    private func rowOwner(_ host: Int, index: Int, lists: [String]) -> Int? {
        guard index > host, flatNodes[index].path.hasPrefix(flatNodes[host].path + "/") else { return nil }
        var child = index
        while let parent = flatNodes[child].parentIndex {
            let name = flatNodes[parent].path
            if parent == host || lists.contains(where: { $0 == name || $0.hasPrefix(name + "/") }) {
                return child
            }
            child = parent
        }
        return nil
    }

    private func rowSegments(_ host: Int, order: [Int]) -> [BrowseRowSegment] {
        let lists = topBrowseLists(host)
        let controls = Set(order)
        let prefix = flatNodes[host].path + "/"
        var segments: [BrowseRowSegment] = []
        var skip: String?
        for n in flatNodes[host...] {
            if n.index != host && !n.path.hasPrefix(prefix) { break }
            if let skip, n.path.hasPrefix(skip) { continue }
            if lists.contains(n.path), let list = virtualSelectionSources[n.path] {
                segments.append(.init(root: n.path, count: list.keys.count, virtual: true))
                skip = n.path + "/"
            } else if controls.contains(n.index) || caretBrowsingContains(host, n.index),
                      let owner = rowOwner(host, index: n.index, lists: lists) {
                let root = flatNodes[owner].path
                segments.append(.init(root: root, count: 1, virtual: false))
                skip = root + "/"
            }
        }
        return segments
    }

    private func rowAddress(_ host: Int, of path: String) -> BrowseRowAddress? {
        let lists = topBrowseLists(host)
        for name in lists where path.hasPrefix(name + "/") {
            if let item = virtualSelectionSources[name]?.places.row(containing: path, below: name) {
                return .init(root: name, row: item.rowIndex)
            }
        }
        guard let i = currentNodeIndex(path), let owner = rowOwner(host, index: i, lists: lists) else { return nil }
        return .init(root: flatNodes[owner].path)
    }

    private func rowFirstText(_ host: Int, root: Int) -> Int? {
        let prefix = flatNodes[root].path + "/"
        for n in flatNodes[root...] {
            if n.index != root && !n.path.hasPrefix(prefix) { break }
            if caretBrowsingContains(host, n.index) { return n.index }
        }
        return nil
    }

    private func rowControls(_ root: Int, order: [Int]) -> [Int] {
        let prefix = flatNodes[root].path + "/"
        return order.filter { $0 == root || flatNodes[$0].path.hasPrefix(prefix) }
    }

    private func collapseForRowTab(_ host: Int, backward: Bool) -> BrowseRowAddress? {
        guard let selection = selectionState.coordinator.phase.selection, let anchor = selectionHolderEnd(),
              let focus = focusHolderEnd(anchor), caretBrowsingContains(host, anchor),
              caretBrowsingContains(host, focus) else { return nil }
        let range = anchor.path != focus.path || selection.anchor != selection.focus
        let anchorFirst = anchor.path == focus.path ? selection.anchor <= selection.focus :
            selectionTreeOrder(of: anchor) < selectionTreeOrder(of: focus)
        let pickAnchor = range && backward == anchorFirst
        let end = pickAnchor ? anchor : focus
        let pos = rowAddress(host, of: end.path)
        if range {
            if let index = end.mountedIdx {
                let byte = pickAnchor ? selection.anchor : selection.focus
                selectionState.resetCaretMovement()
                selectionState.coordinator.phase.place(ActiveSelection(path: flatNodes[index].path,
                    content: end.text, anchor: byte, focus: byte, origin: (byte, byte)))
                syncSelectionPins()
            } else {
                clearTextSelectionPhase()
            }
        }
        return pos
    }

    private func focusRowText(_ host: Int, text: Int) {
        if focusedPath != flatNodes[host].path { focusTabStop(host, backward: false) }
        else { inputMachines.focusMachine.step(.set(path: flatNodes[host].path, keyboard: true)) }
        landCaret(.init(text, 0), extend: false, at: currentTime)
    }

    private func focusRowControl(_ index: Int, host: Int, backward: Bool, optionTab: Bool) {
        if let inner = caretRowHost(of: index), inner != host {
            enterCaretRows(host: inner, backward: backward, optionTab: optionTab)
        } else {
            focusTabStop(index, backward: backward)
        }
    }

    private func enterRow(_ host: Int, root: Int, order: [Int], backward: Bool, optionTab: Bool) -> Bool {
        let controls = rowControls(root, order: order)
        if backward, let control = controls.last {
            focusRowControl(control, host: host, backward: true, optionTab: optionTab)
        } else if let text = rowFirstText(host, root: root) {
            focusRowText(host, text: text)
        } else if let control = controls.first {
            focusRowControl(control, host: host, backward: false, optionTab: optionTab)
        } else {
            return false
        }
        return true
    }

    /// Bound retries if a builder reorders, shrinks or removes the target
    /// row while the virtual scroll is being applied.
    private func mountRowForTab(_ host: String, list: String, row: Int, backward: Bool) -> (host: Int, root: Int, row: Int)? {
        guard let source = virtualSelectionSources[list], source.keys.indices.contains(row) else { return nil }
        let key = source.keys[row]
        let target = PendingBrowse.Target(focused: true, host: host, list: list, row: row, key: key,
                                           landing: .start, extend: false, direction: backward ? -1 : 1)
        var effect = selectionState.pendingBrowse.step(.request(target))
        while let active = effect {
            switch active {
            case .mount(let t):
                mountBrowseRow(list, row: t.row, down: !backward, pageY: nil, at: currentTime)
                guard selectionState.pendingBrowse.target == t else { return nil }
                let valid = liveNode(host).map { flatNodes[$0].el.isCaretRowHost && canFocusIndex($0) } ?? false
                let index = virtualSelectionSources[list]?.places.index(of: key)
                let mounted = index.flatMap { browseRowRoot(list, row: $0) } != nil
                effect = selectionState.pendingBrowse.step(.check(host: valid, index: index, mounted: mounted,
                                                                  selectable: mounted, next: nil))
            case .land(let t):
                guard let h = liveNode(host), let root = browseRowRoot(list, row: t.row) else { return nil }
                return (h, root, t.row)
            }
        }
        return nil
    }

    private func scanRows(hostPath: String, after start: BrowseRowAddress?, backward: Bool, optionTab: Bool) -> Bool {
        guard var host = liveNode(hostPath) else { return false }
        var order = filteredTabOrder(optionTab: optionTab)
        var segments = rowSegments(host, order: order)
        guard !segments.isEmpty else { return false }
        let stride = backward ? -1 : 1
        var index: Int
        var row: Int
        if let start {
            guard let pos = segments.firstIndex(where: { $0.root == start.root }) else { return false }
            index = pos
            row = start.row + stride
        } else {
            index = backward ? segments.count - 1 : 0
            row = backward ? segments[index].count - 1 : 0
        }
        var remounts = 0
        while segments.indices.contains(index) {
            let segment = segments[index]
            if row < 0 || row >= segment.count {
                index += stride
                guard segments.indices.contains(index) else { break }
                row = backward ? segments[index].count - 1 : 0
                continue
            }
            let root: Int
            if segment.virtual {
                if let mounted = browseRowRoot(segment.root, row: row) { root = mounted }
                else {
                    guard remounts < PendingBrowse.maximumHops, let mounted = mountRowForTab(
                        hostPath, list: segment.root, row: row, backward: backward) else { return false }
                    remounts += 1
                    host = mounted.host
                    root = mounted.root
                    row = mounted.row
                    order = filteredTabOrder(optionTab: optionTab)
                    segments = rowSegments(host, order: order)
                    guard let current = segments.firstIndex(where: { $0.root == segment.root }) else { return false }
                    index = current
                }
            } else if let mounted = liveNode(segment.root) {
                root = mounted
            } else {
                row += stride
                continue
            }
            if enterRow(host, root: root, order: order, backward: backward, optionTab: optionTab) { return true }
            row += stride
        }
        return false
    }

    func enterCaretRows(host: Int, backward: Bool, optionTab: Bool) {
        let path = flatNodes[host].path
        if !scanRows(hostPath: path, after: nil, backward: backward, optionTab: optionTab),
           let mounted = liveNode(path) {
            focusTabStop(mounted, backward: backward)
        }
    }

    func stepCaretRows(host: Int, current: Int, backward: Bool, optionTab: Bool) {
        let hostPath = flatNodes[host].path
        let active = collapseForRowTab(host, backward: backward)
        let order = filteredTabOrder(optionTab: optionTab)
        let currentRow: BrowseRowAddress?
        if host != current {
            currentRow = rowAddress(host, of: flatNodes[current].path)
            if let root = caretRowOwner(host: host, of: current) {
                let controls = rowControls(root, order: order)
                let next: Int?
                if let i = controls.firstIndex(of: current) {
                    let target = i + (backward ? -1 : 1)
                    next = controls.indices.contains(target) ? controls[target] : nil
                } else {
                    next = backward ? controls.last { $0 < current } : controls.first { $0 > current }
                }
                if let next {
                    focusRowControl(next, host: host, backward: backward, optionTab: optionTab)
                    return
                }
                if backward, let first = rowFirstText(host, root: root) {
                    focusRowText(host, text: first)
                    return
                }
            }
        } else {
            currentRow = active
            if !backward, let active {
                let root = virtualSelectionSources[active.root] != nil
                    ? browseRowRoot(active.root, row: active.row) : liveNode(active.root)
                if let root, let ctrl = rowControls(root, order: order).first {
                    focusRowControl(ctrl, host: host, backward: false, optionTab: optionTab)
                    return
                }
            }
        }
        if scanRows(hostPath: hostPath, after: currentRow, backward: backward, optionTab: optionTab) { return }
        guard let mounted = liveNode(hostPath) else { return }
        if let outer = flatNodes[mounted].parentIndex.flatMap(caretRowHost) {
            stepCaretRows(host: outer, current: mounted, backward: backward, optionTab: optionTab)
            return
        }
        let refreshed = filteredTabOrder(optionTab: optionTab)
        if !refreshed.isEmpty {
            let start = refreshed.firstIndex(of: mounted) ?? refreshed.firstIndex(where: { $0 > mounted }) ?? refreshed.count
            for step in 0..<refreshed.count {
                let offset = start + (backward ? -step - 1 : step)
                if canExitHostTab && !refreshed.indices.contains(offset) { break }
                let pos = (offset + refreshed.count) % refreshed.count
                let target = refreshed[pos]
                guard target != mounted, !flatNodes[target].path.hasPrefix(hostPath + "/") else { continue }
                focusRowControl(target, host: mounted, backward: backward, optionTab: optionTab)
                return
            }
        }
        if canExitHostTab {
            releaseHostFocus(backward ? .backward : .forward, at: currentTime)
            return
        }
        enterCaretRows(host: mounted, backward: backward, optionTab: optionTab)
    }
}
