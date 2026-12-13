import Foundation

extension VirtualSelectionEndpoint {
    init(_ pin: VirtualEnd, offset: Int) {
        let key = VirtualRowKeyEncoding.authoredKey(pin.rowKey) ?? pin.rowKey
        self.init(pin.listPath, key, Self.relativePath(pin.relPath), offset)
    }

    /// A mounted Swift path adds an @ before authored child names.
    /// Document endpoints use the names as the application provided them.
    static func relativePath(_ path: String) -> String {
        VirtualRowKeyEncoding.components(path).map { part in
            part.utf8.first == 64 ? String(decoding: part.utf8.dropFirst(), as: UTF8.self) : String(part)
        }.joined(separator: "/")
    }

    var storedChildPath: String {
        VirtualRowKeyEncoding.components(childPath).map { part in
            part.utf8.first == 64 || Int(part) != nil ? String(part) : "@" + part
        }.joined(separator: "/")
    }
}

/// Resolving an address never asks the app to build an offscreen row.
/// The byte offset can only be clamped once the text is mounted.
struct ResolvedHostEndpoint {
    var list: Int
    var pin: VirtualEnd
    var mounted: Int?
    var content: String
    var state: VirtualEndpointState { mounted == nil ? .unmounted : .mounted }
}

extension Runtime {
    func resolveSelectionGroup(_ name: String) -> Int? {
        guard !name.isEmpty, let i = liveNode(name) ?? liveNamedIndex(name),
              flatNodes[i].el.isSelectionGroup, selectionAllowed(i), !selectionSubtreeExiting(i) else { return nil }
        return i
    }

    func resolveHostEndpoint(_ endpoint: VirtualSelectionEndpoint) -> ResolvedHostEndpoint? {
        let path = endpoint.listPath
        guard let source = virtualSelectionSources[path], let list = virtualListAllowed(path),
              isSelectionEnabledInSubtree(at: list) else { return nil }
        let key = VirtualRowKeyEncoding.storageKey(endpoint.rowKey, byteExact: source.places.byteExactKeys)
        guard let row = source.places.index(of: key) else { return nil }
        var pin = VirtualEnd(listPath: path, rowKey: source.keys[row], rowIndex: row,
                             relPath: endpoint.storedChildPath, offset: endpoint.byteOffset)
        guard source.mounted.contains(row) || virtualLists[path]?.pinnedHeader == row else {
            return ResolvedHostEndpoint(list: list, pin: pin, mounted: nil, content: "")
        }
        guard let i = liveNode(pin.fullPath()), selectableLive(i),
              let content = selectableNodeText(flatNodes[i]) else { return nil }
        pin.offset = SelectionMath.floorCharBoundary(in: content, offset: min(pin.offset, content.utf8.count))
        return ResolvedHostEndpoint(list: list, pin: pin, mounted: i, content: content)
    }

    public func compareVirtualEndpoints(_ a: VirtualSelectionEndpoint,
                                        _ b: VirtualSelectionEndpoint) -> VirtualSelectionQuery<ComparisonResult> {
        guard let left = resolveHostEndpoint(a), let right = resolveHostEndpoint(b) else { return .missing }
        func compare(_ x: Int, _ y: Int) -> VirtualSelectionQuery<ComparisonResult> {
            .ready(x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame)
        }
        if left.list != right.list {
            guard let group = selectionGroupPath(atOrAbove: left.list),
                  group == selectionGroupPath(atOrAbove: right.list) else { return .missing }
            return compare(left.list, right.list)
        }
        if left.pin.rowIndex != right.pin.rowIndex { return compare(left.pin.rowIndex, right.pin.rowIndex) }
        if left.pin.relPath == right.pin.relPath { return compare(left.pin.offset, right.pin.offset) }
        guard let x = left.mounted, let y = right.mounted else { return .unmounted }
        return compare(x, y)
    }

    func activeHostEndpoints() -> (VirtualSelectionEndpoint, VirtualSelectionEndpoint)? {
        guard let s = selectionState.coordinator.phase.selection, s.hostOwned, let a = s.anchorEnd else { return nil }
        return (VirtualSelectionEndpoint(a, offset: s.anchor),
                VirtualSelectionEndpoint(s.far?.end ?? a, offset: s.focus))
    }

    func resolveHostPair(_ anchor: VirtualSelectionEndpoint, _ focus: VirtualSelectionEndpoint)
        -> (ResolvedHostEndpoint, ResolvedHostEndpoint)? {
        guard anchor.listPath == focus.listPath, let a = resolveHostEndpoint(anchor),
              let b = resolveHostEndpoint(focus) else { return nil }
        if a.pin.rowIndex != b.pin.rowIndex || a.pin.relPath != b.pin.relPath {
            guard let group = selectionGroupPath(atOrAbove: a.list) else { return nil }
            if let i = a.mounted, selectionGroupPath(ofMounted: i) != group { return nil }
            if let i = b.mounted, selectionGroupPath(ofMounted: i) != group { return nil }
        }
        return (a, b)
    }

    private func resolvedHostSelection(_ anchor: VirtualSelectionEndpoint, _ focus: VirtualSelectionEndpoint) -> ActiveSelection? {
        guard let (a, b) = resolveHostPair(anchor, focus) else { return nil }
        let path = a.pin.fullPath()
        let other = b.pin.fullPath()
        let byte = a.pin.offset
        let far = path == other ? nil : SelectionFar(path: other, content: b.content, end: b.pin)
        var selection = ActiveSelection(path: path, content: a.content, anchor: byte, focus: b.pin.offset,
                                        origin: (byte, byte), far: far, anchorEnd: a.pin)
        selection.hostOwned = true
        return selection
    }

    /// Places a range without moving focus, loading rows or starting a drag.
    /// An invalid request leaves the current selection untouched.
    @discardableResult
    public func setVirtualSelection(_ anchor: VirtualSelectionEndpoint, _ focus: VirtualSelectionEndpoint) -> Bool {
        guard let selection = resolvedHostSelection(anchor, focus) else { return false }
        let coordinator = selectionState.coordinator
        if let active = coordinator.phase.selection, active.hostOwned, active.path == selection.path,
           active.far?.path == selection.far?.path, active.anchor == selection.anchor,
           active.focus == selection.focus { return true }
        if !coordinator.handleDrag.isHost {
            coordinator.handleDrag = .idle
            selectionState.edgeScroll = .idle
        }
        selectionState.resetCaretMovement()
        selectionState.isDraggingSelection = false
        selectionState.armedForDrift = nil
        selectionState.mountedBetween.removeAll(keepingCapacity: true)
        coordinator.phase = .placed(selection)
        markNeedsCommit(external: false)
        return true
    }

    @discardableResult
    public func setVirtualSelection(anchor: VirtualSelectionEndpoint, focus: VirtualSelectionEndpoint) -> Bool {
        setVirtualSelection(anchor, focus)
    }

    /// Keep the address stable across reorders. Re-check the selected children
    /// when they mount, including any change in their permitted selection group.
    func refreshHostSelection() {
        guard let (anchor, focus) = activeHostEndpoints(),
              let next = resolvedHostSelection(anchor, focus) else {
            clearTextSelectionPhase()
            return
        }
        selectionState.coordinator.phase = .placed(next)
    }

    public func virtualSelection() -> VirtualSelectionRange? {
        let revision = virtualSelectionRevision()
        if let (anchor, focus) = activeHostEndpoints() {
            let comparison = compareVirtualEndpoints(anchor, focus)
            guard !comparison.isMissing else { return nil }
            return VirtualSelectionRange(anchor: anchor, focus: focus,
                backward: comparison.ready().map { $0 == .orderedDescending }, hostOwned: true, revision: revision)
        }
        guard let s = selectionState.coordinator.phase.selection, let anchor = selectionHolderEnd(),
              let focus = focusHolderEnd(anchor), let a = virtualEnd(forPath: anchor.path, offset: s.anchor),
              let b = virtualEnd(forPath: focus.path, offset: s.focus), a.listPath == b.listPath else { return nil }
        let backward = anchor.path == focus.path ? s.focus < s.anchor : selectionTreeOrder(of: focus) < selectionTreeOrder(of: anchor)
        return VirtualSelectionRange(anchor: .init(a, offset: s.anchor), focus: .init(b, offset: s.focus),
                                     backward: backward, hostOwned: false, revision: revision)
    }

    public func virtualSelectionRevision() -> UInt64 { selectionState.coordinator.revision }

    @discardableResult
    public func clearVirtualSelection() -> Bool {
        virtualSelectionEdgeScrollStop()
        guard selectionState.coordinator.phase.selection != nil else { return false }
        clearTextSelectionPhase()
        markNeedsCommit(external: false)
        return true
    }

    func hostMountedRanges(_ start: VirtualSelectionEndpoint, _ end: VirtualSelectionEndpoint) -> [(Int, Range<Int>)] {
        guard let (a, b) = resolveHostPair(start, end), a.pin.rowIndex <= b.pin.rowIndex,
              let source = virtualSelectionSources[start.listPath] else { return [] }
        if a.pin.rowIndex == b.pin.rowIndex, a.pin.relPath == b.pin.relPath {
            guard let i = a.mounted, a.pin.offset < b.pin.offset else { return [] }
            return [(i, a.pin.offset..<b.pin.offset)]
        }
        guard let group = selectionGroupPath(atOrAbove: a.list) else { return [] }
        var out: [(Int, Range<Int>)] = []
        let selected = a.pin.rowIndex..<(b.pin.rowIndex + 1)
        let rows = source.mounted.clamped(to: selected)
        func visit(row: Int) {
            let path = start.listPath + "/@" + source.keys[row]
            guard let first = nodeByPath[path], flatNodes.indices.contains(first),
                  flatNodes[first].parentIndex == a.list else { return }
            let prefix = path + "/"
            var j = first
            while j < flatNodes.count, j == first || flatNodes[j].path.hasPrefix(prefix) {
                if row == b.pin.rowIndex, let i = b.mounted, j > i { break }
                if (row != a.pin.rowIndex || j >= (a.mounted ?? first)), selectionMember(j, group: group),
                   let content = selectableNodeText(flatNodes[j]) {
                    let lo = a.mounted == j ? a.pin.offset : 0
                    let hi = b.mounted == j ? b.pin.offset : content.utf8.count
                    if lo < hi { out.append((j, lo..<hi)) }
                }
                j += 1
            }
        }
        let header = virtualLists[start.listPath]?.pinnedHeader
        if let header, selected.contains(header), header < rows.lowerBound { visit(row: header) }
        for row in rows { visit(row: row) }
        if let header, selected.contains(header), header >= rows.upperBound { visit(row: header) }
        return out
    }

    @discardableResult
    public func setVirtualSelectionUIHidden(_ group: String, hidden: Bool) -> Bool {
        let coordinator = selectionState.coordinator
        guard let g = resolveSelectionGroup(group) else {
            if !hidden { coordinator.hiddenUIGroups.remove(group) }
            return false
        }
        let path = flatNodes[g].path
        var changed = false
        if hidden {
            changed = coordinator.hiddenUIGroups.insert(path).inserted
        } else {
            changed = coordinator.hiddenUIGroups.remove(path) != nil
            if coordinator.hiddenUIGroups.remove(group) != nil { changed = true }
        }
        if changed { markNeedsCommit(external: false) }
        return true
    }

    public func virtualSelectionUIHidden(_ group: String) -> Bool {
        let hidden = selectionState.coordinator.hiddenUIGroups
        guard !hidden.isEmpty else { return false }
        return hidden.contains(resolveSelectionGroup(group).map { flatNodes[$0].path } ?? group)
    }

    func isSelectionUIHidden() -> Bool {
        let hidden = selectionState.coordinator.hiddenUIGroups
        guard !hidden.isEmpty else { return false }
        if let (anchor, _) = activeHostEndpoints() {
            guard let list = virtualListAllowed(anchor.listPath),
                  let group = selectionGroupPath(atOrAbove: list) else { return false }
            return hidden.contains(group)
        }
        guard let group = selectionHolderEnd()?.groupPath else { return false }
        return hidden.contains(group)
    }

    func paintedSelectionRanges() -> [String: Range<Int>] {
        isSelectionUIHidden() ? [:] : computeActiveSelectionRangesByPath()
    }
}
