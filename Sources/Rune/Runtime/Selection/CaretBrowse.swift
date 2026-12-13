import RuneMotion

extension El {
    var isCaretBrowsingHost: Bool {
        _cold?.caretBrowsing == true && !focusOptOut && !hasEditLens
            && _cold?.selectionEnabled != false && (isSelectionGroup || (isSelectable && !isSecure))
    }
}

extension Runtime {
    /// Selection, copy, keyboard movement and pointer hit testing all share
    /// one pair of displayed UTF-8 endpoints, including virtual row pins.
    public var caretBrowsePosition: CaretBrowsePosition? {
        guard let active = selectionState.coordinator.phase.selection,
              let path = caretBrowsingFocusedHostPath(), let host = currentNodeIndex(path),
              let target = currentNodeIndex(active.far?.path ?? active.path),
              caretBrowsingContains(host, target) else { return nil }
        var position = CaretBrowsePosition(path: flatNodes[target].path, byteOffset: active.focus,
            anchorPath: active.path, anchorByteOffset: active.anchor, preferredX: selectionState.caretGoalX)
        position.affinity = selectionState.caretAffinity
        return position
    }

    /// Cheap path test for paint walks. Resolve the live group and layout
    /// only for the single label that may contain the focus.
    var browseFocusPath: String? {
        guard focusedPath != nil, let active = selectionState.coordinator.phase.selection else { return nil }
        return active.far?.path ?? active.path
    }

    func isCaretBrowsingEnabled(at index: Int) -> Bool {
        caretBrowsingHost(of: index) != nil
    }

    func caretBrowsingHost(of index: Int) -> Int? {
        guard flatNodes.indices.contains(index), isSelectionEnabledInSubtree(at: index) else { return nil }
        if flatNodes[index].el.isSelectable, let group = selectionGroupPath(ofMounted: index),
           let host = currentNodeIndex(group), flatNodes[host].el.isCaretBrowsingHost {
            return host
        }
        return flatNodes[index].el.isCaretBrowsingHost ? index : nil
    }

    func caretBrowsingTexts(_ host: Int) -> [Int] {
        if flatNodes[host].el.isSelectionGroup { return selectionGroupTexts(host) }
        return selectableLive(host) ? [host] : []
    }

    func caretBrowsingContains(_ host: Int, _ index: Int) -> Bool {
        let n = flatNodes[host]
        return n.el.isSelectionGroup ? selectionMember(index, group: n.path) : index == host && selectableLive(index)
    }

    func caretBrowsingContains(_ host: Int, _ end: SelectionEndRef) -> Bool {
        if let i = end.mountedIdx { return caretBrowsingContains(host, i) }
        return flatNodes[host].el.isSelectionGroup && end.groupPath == flatNodes[host].path
    }

    func caretBrowseOwnsSelection(at path: String) -> Bool {
        guard let host = currentNodeIndex(path), flatNodes[host].el.isCaretBrowsingHost,
              let anchor = selectionHolderEnd(), let focus = focusHolderEnd(anchor) else { return false }
        return caretBrowsingContains(host, anchor) && caretBrowsingContains(host, focus)
    }

    func enterCaretBrowsingFocus() {
        guard let path = caretBrowsingFocusedHostPath(), let host = currentNodeIndex(path),
              !caretBrowseOwnsSelection(at: path), let first = caretBrowsingTexts(host).first,
              let text = selectableNodeText(flatNodes[first]) else { return }
        selectionState.resetCaretMovement()
        selectionState.coordinator.phase.place(ActiveSelection(path: flatNodes[first].path,
            content: text, anchor: 0, focus: 0, origin: (0, 0)))
        syncSelectionPins()
    }

    /// Places the selection in a selectable document, extending from the
    /// existing anchor only when both endpoints belong to the same host.
    public func setCaretBrowse(path: String, byteOffset: Int, extendSelection: Bool = false) {
        guard let idx = liveNode(path), let host = caretBrowsingHost(of: idx),
              canFocusIndex(host), caretBrowsingContains(host, idx) else { return }
        let own = extendSelection && caretBrowseOwnsSelection(at: flatNodes[host].path)
        setFocus(path: flatNodes[host].path, keyboard: true, at: currentTime)
        landCaret(.init(idx, byteOffset), extend: own, at: currentTime)
    }

    func landCaret(_ target: BrowseLanding, extend: Bool, at now: Double) {
        guard flatNodes.indices.contains(target.index), let text = selectableNodeText(flatNodes[target.index]) else { return }
        let path = flatNodes[target.index].path
        let byte = SelectionMath.floorCharBoundary(in: text, offset: max(0, min(text.utf8.count, target.byte)))
        let active: ActiveSelection
        if extend, var sel = selectionState.coordinator.phase.selection, let anchor = selectionHolderEnd() {
            sel.originStart = sel.anchor
            sel.originEnd = sel.anchor
            sel.focus = byte
            sel.far = anchor.mountedIdx == target.index ? nil : SelectionFar(path: path, content: text)
            active = sel
        } else {
            active = ActiveSelection(path: path, content: text, anchor: byte, focus: byte, origin: (byte, byte))
        }
        selectionState.isDraggingSelection = false
        selectionState.armedForDrift = nil
        selectionState.edgeScroll.stop()
        selectionState.coordinator.phase.place(active)
        selectionState.keyboardExtended = extend
        selectionState.caretAffinity = target.affinity
        selectionState.caretGoalX = target.x
        sealBetween()
        caretBlinkMachine.activity()
        dispatchSelectionChanges(at: now)
        if cxSettings.selectionRectsReadByView || cxSettings.caretReadByView || needsCommit {
            selectionState.pendingFollowCaret = true
            dirtyCommit(at: now, external: false, why: CommitWhy.input)
        } else {
            // A plain caret move changes paint only. Keep a read-only
            // document's view and layout cached on repeated key presses.
            let old = scrollOffsets
            followCaretIfNeeded()
            if scrollOffsets != old {
                for (path, offset) in scrollOffsets where old[path] != offset { frameMovedScrollPaths.insert(path) }
                scrollMovedSinceLastFrame = true
                if scrollRequiresCommit || !virtualLists.isEmpty {
                    dirtyCommit(at: now, external: false, why: CommitWhy.input)
                } else {
                    updateScrollPositions(at: now)
                }
            }
        }
    }
}

struct BrowseLanding {
    var index: Int
    var byte: Int
    var affinity: TextAffinity
    var x: Float?

    init(_ index: Int, _ byte: Int, _ affinity: TextAffinity = .downstream, x: Float? = nil) {
        self.index = index
        self.byte = byte
        self.affinity = affinity
        self.x = x
    }
}
