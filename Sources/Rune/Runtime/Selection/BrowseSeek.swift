import RuneMotion

extension Runtime {
    /// The next list in document order for movement from a header, footer
    /// or other non-virtual text inside the same selection group.
    private func listBesideBrowseText(_ host: Int, index: Int, forward: Bool) -> (index: Int, path: String)? {
        let lists = browseVirtualLists(host)
        if forward { return lists.first { $0.index > index } }
        return lists.last { $0.index < index && !flatNodes[index].path.hasPrefix($0.path + "/") }
    }

    func seekBrowseBoundary(_ host: Int, source: Int, adjacent: Int?,
                            forward: Bool, word: Bool, extend: Bool, x: Float?, at now: Double) -> Bool {
        guard !virtualSelectionSources.isEmpty else { return false }
        let scan = forward ? 1 : -1
        let list: String, row: Int
        if let current = virtualEnd(forPath: flatNodes[source].path, offset: 0) {
            if let adjacent, let next = virtualEnd(forPath: flatNodes[adjacent].path, offset: 0),
               current.listPath == next.listPath && current.rowKey == next.rowKey { return false }
            list = current.listPath
            row = current.rowIndex + scan
        } else {
            guard let match = listBesideBrowseText(host, index: source, forward: forward),
                  let src = virtualSelectionSources[match.path] else { return false }
            if let adjacent, !flatNodes[adjacent].path.hasPrefix(match.path + "/"),
               forward ? adjacent < match.index : adjacent > match.index { return false }
            list = match.path
            row = forward ? 0 : src.keys.count - 1
        }
        guard let src = virtualSelectionSources[list], src.keys.indices.contains(row),
              !src.mounted.contains(row) else { return false }
        let landing: PendingBrowse.Landing
        if let x { landing = forward ? .top(x) : .bottom(x) }
        else if word { landing = forward ? .wordForward : .wordBackward }
        else { landing = forward ? .start : .end }
        return seekBrowse(host, list: list, row: row, landing: landing, extend: extend, x: x, scan: scan, at: now)
    }

    func seekBrowseEdge(_ host: Int, texts: [Int], end: Bool, extend: Bool, at now: Double) -> Bool {
        let lists = browseVirtualLists(host)
        guard let match = end ? lists.last : lists.first, let src = virtualSelectionSources[match.path] else { return false }
        if let edge = end ? texts.last : texts.first, !flatNodes[edge].path.hasPrefix(match.path + "/"),
           end ? edge > match.index : edge < match.index { return false }
        let row = end ? src.keys.count - 1 : 0
        guard !src.mounted.contains(row) else { return false }
        return seekBrowse(host, list: match.path, row: row, landing: end ? .end : .start,
                          extend: extend, scan: end ? -1 : 1, at: now)
    }

    func seekBrowsePage(_ host: Int, texts: [Int], source: Int,
                        down: Bool, extend: Bool, x: Float, y: Float, at now: Double) -> Bool {
        guard !virtualSelectionSources.isEmpty else { return false }
        let current = virtualEnd(forPath: flatNodes[source].path, offset: 0)
        guard let list = current?.listPath ?? listBesideBrowseText(host, index: source, forward: down)?.path,
              let index = liveNode(list), let src = virtualSelectionSources[list], let v = virtualLists[list],
              let viewport = liveNode(v.scrollPath) else { return false }
        let page = max(1, flatNodes[viewport].unscrolledRect.height)
        let targetY = y + (down ? page : -page)
        let listY = Double(targetY - flatNodes[index].unscrolledRect.top) + v.layoutOrigin
        let prefix = v.computeOffsets(estimated: flatNodes[index].el.effectiveVirtualEstimate).prefix
        let padding = Double(v.padTop)
        if !down, listY < padding, let first = texts.first, first < index { return false }
        if down, listY > padding + prefix.wide(prefix.endIndex - 1),
           let last = texts.last, last > index, !flatNodes[last].path.hasPrefix(list + "/") { return false }
        var row = prefix.extents.index(at: listY, padding: padding).row
        if row == current?.rowIndex {
            if down, row + 1 < src.keys.count, flatNodes[source].unscrolledRect.bottom < targetY { row += 1 }
            if !down, row > 0, flatNodes[source].unscrolledRect.top > targetY { row -= 1 }
        }
        guard !src.mounted.contains(row) else { return false }
        return seekBrowse(host, list: list, row: row, landing: .page(x: x, y: listY, down: down),
                          extend: extend, x: x, scan: down ? 1 : -1, at: now)
    }

    func seekBrowseCollapse(_ host: Int, end: SelectionEndRef, offset: Int, at now: Double) -> Bool {
        if let mounted = end.mountedIdx {
            landCaret(.init(mounted, offset), extend: false, at: now)
            return true
        }
        guard let address = virtualEnd(forPath: end.path, offset: offset) else { return false }
        return seekBrowse(host, list: address.listPath, row: address.rowIndex, landing: .exact(offset),
                          extend: false, scan: 0, relative: address.relPath, at: now)
    }

    func seekFromPinnedBrowse(_ host: Int, texts: [Int], selection: ActiveSelection,
                              anchor: SelectionEndRef, focus: SelectionEndRef, move: CaretMove,
                              extend: Bool, at now: Double) -> Bool {
        if !extend, move == .left || move == .right,
           anchor.path != focus.path || selection.anchor != selection.focus {
            let before = anchor.path == focus.path ? selection.anchor < selection.focus :
                selectionTreeOrder(of: anchor) < selectionTreeOrder(of: focus)
            let forward = (move == .right) == (flatNodes[host].flow == .ltr)
            return seekBrowseCollapse(host, end: forward == before ? focus : anchor,
                                      offset: forward == before ? selection.focus : selection.anchor, at: now)
        }
        guard let index = focus.listIdx else { return false }
        let list = flatNodes[index].path
        guard let src = virtualSelectionSources[list], let v = virtualLists[list] else { return false }
        let down = move == .down || move == .right || move == .wordRight || move == .pageDown
        var scan = down ? 1 : -1
        var row = max(0, min(focus.rowIndex + scan, src.keys.count - 1))
        let landing: PendingBrowse.Landing
        switch move {
        case .docStart, .docEnd:
            let end = move == .docEnd
            if seekBrowseEdge(host, texts: texts, end: end, extend: extend, at: now) { return true }
            guard let i = end ? texts.last : texts.first else { return false }
            landCaret(browseFlow(i).edge(end: end), extend: extend, at: now)
            return true
        case .lineStart, .lineEnd:
            row = focus.rowIndex
            scan = 0
            landing = move == .lineEnd ? .end : .start
        case .pageUp, .pageDown:
            let estimate = flatNodes[index].el.effectiveVirtualEstimate
            let prefix = v.computeOffsets(estimated: estimate).prefix
            guard prefix.indices.contains(focus.rowIndex), src.keys.indices.contains(focus.rowIndex) else { return false }
            let height = Double(v.rowHeight(forKey: src.keys[focus.rowIndex], estimated: estimate))
            let viewport = Double(max(1, v.viewport))
            let listY = Double(v.padTop) + prefix.wide(focus.rowIndex) + height * 0.5 + (down ? viewport : -viewport)
            row = prefix.extents.index(at: listY, padding: Double(v.padTop)).row
            landing = .page(x: 0, y: listY, down: down)
        case .wordLeft: landing = .wordBackward
        case .wordRight: landing = .wordForward
        case .left, .up: landing = .end
        case .right, .down: landing = .start
        }
        return seekBrowse(host, list: list, row: row, landing: landing, extend: extend, scan: scan, at: now)
    }
}
