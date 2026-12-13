import RuneMotion

extension Runtime {
    /// Logical lists belonging to one group, excluding nested groups.
    func browseVirtualLists(_ host: Int) -> [(index: Int, path: String)] {
        guard !virtualSelectionSources.isEmpty else { return [] }
        let name = flatNodes[host].path
        var lists: [(index: Int, path: String)] = []
        for (path, source) in virtualSelectionSources where !source.keys.isEmpty {
            guard let index = virtualListAllowed(path), index == host ||
                    (path.hasPrefix(name + "/") && selectionGroupPath(ofMounted: index) == name) else { continue }
            lists.append((index, path))
        }
        return lists.sorted { $0.index < $1.index }
    }

    func browseRowRoot(_ list: String, row: Int) -> Int? {
        guard let source = virtualSelectionSources[list], source.mounted.contains(row), source.keys.indices.contains(row),
              let parent = liveNode(list) else { return nil }
        let direct = "\(list)/@\(source.keys[row])"
        if let index = liveNode(direct), flatNodes[index].parentIndex == parent { return index }
        for n in flatNodes[(parent + 1)...] {
            if !n.path.hasPrefix(list + "/") { break }
            if n.parentIndex == parent, source.places.row(containing: n.path, below: list)?.rowIndex == row,
               !selectionSubtreeExiting(n.index) { return n.index }
        }
        return nil
    }

    func browseRowTexts(_ host: Int, list: String, row: Int) -> [Int] {
        guard let root = browseRowRoot(list, row: row) else { return [] }
        var result: [Int] = []
        let prefix = flatNodes[root].path + "/"
        for node in flatNodes[root...] {
            if node.index != root && !node.path.hasPrefix(prefix) { break }
            if caretBrowsingContains(host, node.index) { result.append(node.index) }
        }
        return result
    }

    /// Mount an unpainted row before choosing the text in it. The offset
    /// stays Double even when the list uses a rebased layout window.
    func mountBrowseRow(_ list: String, row: Int, down: Bool, pageY: Double?, at now: Double) {
        guard let v = virtualLists[list], let source = virtualSelectionSources[list],
              source.keys.indices.contains(row), let index = currentNodeIndex(list),
              let scroll = currentNodeIndex(v.scrollPath) else { return }
        let path = v.scrollPath
        let estimate = flatNodes[index].el.effectiveVirtualEstimate
        let prefix = v.computeOffsets(estimated: estimate).prefix
        guard prefix.indices.contains(row) else { return }
        let top = Double(v.top) + Double(v.padTop) + prefix.wide(row)
        let height = max(1, Double(v.rowHeight(forKey: source.keys[row], estimated: estimate)))
        let viewport = Double(max(1, v.viewport, flatNodes[scroll].localRect.height))
        let old = preciseScrollOffset(path: path).y
        let maximum = max(0, preciseScrollMax(path: path).y)
        let margin = Double(flatNodes[scroll].el.scrollMarginPts)
        let mounted = source.mounted.contains(row)
        let y: Double
        if let pageY {
            let shifted = (old + (down ? viewport : -viewport)).clamped(to: 0...maximum)
            let candidate = ScrollEdgeMath.reveal(offset: shifted, top: top, height: height,
                                                   viewport: viewport, margin: margin).clamped(to: 0...maximum)
            y = abs(candidate - shifted) > viewport ? Double(v.top) + pageY - viewport * 0.5 : candidate
        } else {
            let reveal = ScrollEdgeMath.reveal(offset: old, top: top, height: height, viewport: viewport, margin: margin)
            if abs(reveal - old) < 0.000001 && !mounted {
                y = down ? top + height - viewport + 1 : top - 1
            } else {
                y = reveal
            }
        }
        let target = y.clamped(to: 0...maximum)
        guard abs(target - old) > 0.000001 || !mounted else { return }
        var offset = scrollOffsets[path] ?? .zero
        offset.y = setPreciseScrollY(target, path: path)
        setScrollOffset(path: path, next: offset, glide: nil, cut: true, animNow: cxSettings.scaledTime(at: now))
        noteScrollSource(.programmatic, path: path)
        frameMovedScrollPaths.insert(path)
        scrollMovedSinceLastFrame = true
        requestInstantGeometryCommit()
        commitTree(at: now, cut: true)
        updateScrollPositions(at: now)
    }

    private func pendingBrowseHost(_ target: PendingBrowse.Target) -> Int? {
        if target.focused {
            guard caretBrowsingFocusedHostPath() == target.host else { return nil }
        } else if selectionHolderEnd() == nil {
            return nil
        }
        guard let host = liveNode(target.host),
              flatNodes[host].el.isSelectionGroup || selectableLive(host) else { return nil }
        return host
    }

    private func checkPendingBrowse(_ target: PendingBrowse.Target) -> PendingBrowse.Event {
        guard let host = pendingBrowseHost(target), virtualListAllowed(target.list) != nil,
              let source = virtualSelectionSources[target.list], let index = source.places.index(of: target.key) else {
            return .check(host: false, index: nil, mounted: false, selectable: false, next: nil)
        }
        let mounted = source.mounted.contains(index)
        let selectable = mounted && !browseRowTexts(host, list: target.list, row: index).isEmpty
        let next = index + target.direction
        let scan = target.direction != 0 && source.keys.indices.contains(next) ? (next, source.keys[next]) : nil
        return .check(host: true, index: index, mounted: mounted, selectable: selectable, next: scan)
    }

    @discardableResult
    func seekBrowse(_ host: Int, list: String, row: Int, landing: PendingBrowse.Landing,
                    extend: Bool, x: Float? = nil, scan: Int, relative: String? = nil, at now: Double) -> Bool {
        guard let source = virtualSelectionSources[list], source.keys.indices.contains(row) else { return false }
        let name = flatNodes[host].path
        let target = PendingBrowse.Target(focused: caretBrowsingFocusedHostPath() == name,
            host: name, list: list, row: row, key: source.keys[row], relative: relative,
            landing: landing, extend: extend, x: x, direction: scan)
        var effect = selectionState.pendingBrowse.step(.request(target))
        while let step = effect {
            switch step {
            case .mount(let next):
                var page: Double?
                var down = next.direction >= 0
                switch next.landing {
                case .page(_, let y, let direction): page = y; down = direction
                case .top, .wordForward: down = true
                case .end, .bottom, .wordBackward: down = false
                default: break
                }
                mountBrowseRow(next.list, row: next.row, down: down, pageY: page, at: now)
                guard selectionState.pendingBrowse.target == next else { return true }
                let event = checkPendingBrowse(next)
                effect = selectionState.pendingBrowse.step(event)
            case .land(let next):
                landPendingBrowse(next, at: now)
                return true
            }
        }
        return true
    }

    private func landPendingBrowse(_ target: PendingBrowse.Target, at now: Double) {
        guard let host = pendingBrowseHost(target) else { return }
        let texts = browseRowTexts(host, list: target.list, row: target.row)
        guard let first = texts.first, let last = texts.last else { return }
        func closest(x: Float, y: Float?, top: Bool) -> Int {
            func distance(_ i: Int) -> (Float, Float) {
                let r = flatNodes[i].unscrolledRect
                let dy = y.map { max(0, r.top - $0, $0 - r.bottom) } ?? (top ? r.top : -r.bottom)
                return (dy, max(0, r.left - x, x - r.right))
            }
            let nearest = texts.map { distance($0).0 }.min()!
            let band = y == nil ? texts.filter { distance($0).0 < nearest + 2 } : texts
            return band.min { lhs, rhs in
                let a = distance(lhs), b = distance(rhs)
                if y != nil && a.0 != b.0 { return a.0 < b.0 }
                return a.1 < b.1
            } ?? first
        }
        var hit: BrowseLanding
        switch target.landing {
        case .start, .wordForward:
            hit = browseFlow(first).edge(end: false, word: target.landing == .wordForward, platform: keyPlatform)
        case .end, .wordBackward:
            hit = browseFlow(last).edge(end: true, word: target.landing == .wordBackward, platform: keyPlatform)
        case .top(let x), .bottom(let x):
            let top = target.landing == .top(x)
            let flow = browseFlow(closest(x: x, y: nil, top: top))
            hit = flow.hit(x: x, y: nil, first: top, using: textSystem, pixelScale: pixelScale)
        case .page(let x, let y, let down):
            guard let list = liveNode(target.list), let v = virtualLists[target.list] else { return }
            let absolute = flatNodes[list].unscrolledRect.top + Float(y - v.layoutOrigin)
            let i = closest(x: x, y: absolute, top: down)
            let r = flatNodes[i].unscrolledRect
            let local = r.top <= absolute && absolute <= r.bottom
            hit = browseFlow(i).hit(x: x, y: local ? absolute : nil, first: local ? down : absolute < r.top,
                                    using: textSystem, pixelScale: pixelScale)
        case .exact(let byte):
            let i = target.relative.flatMap { rel in
                texts.first { virtualEnd(forPath: flatNodes[$0].path, offset: 0)?.relPath == rel }
            } ?? first
            hit = BrowseLanding(i, byte)
        }
        hit.x = target.x
        landCaret(hit, extend: target.extend, at: now)
    }
}
