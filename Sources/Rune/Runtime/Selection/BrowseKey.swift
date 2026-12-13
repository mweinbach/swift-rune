import RuneMotion

extension Runtime {
    /// Move in the focused document. Shift also extends an existing pointer
    /// selection in ordinary selectable text without opting it into Tab.
    @discardableResult
    func handleCaretBrowseKey(_ event: KeyEvent, at now: Double, isRepeat: Bool = false) -> Bool {
        guard focusedInputNodeIndex() == nil else { return false }
        let focused = caretBrowsingFocusedHostPath().flatMap(currentNodeIndex)
        if focused != nil && !isRepeat && handleSelectableKeyDown(event, at: now) { return true }
        guard let (move, extend) = classifyCaretKeyOn(event, platform: keyPlatform) else { return false }

        let active = selectionState.coordinator.phase.selection
        let anchor = active.flatMap { _ in selectionHolderEnd() }
        let focus = anchor.flatMap(focusHolderEnd)
        let host: Int
        if let focused {
            host = focused
        } else {
            guard extend, let active, let anchor, focus != nil,
                  active.far != nil || active.anchor != active.focus || selectionState.keyboardExtended,
                  let parent = anchor.groupPath.flatMap(liveNode) ?? anchor.mountedIdx else { return false }
            host = parent
        }

        selectionState.pendingBrowse.step(.cancel)
        let texts = caretBrowsingTexts(host)
        if let active, let anchor, let focus, focus.mountedIdx == nil,
           caretBrowsingContains(host, anchor), caretBrowsingContains(host, focus) {
            return seekFromPinnedBrowse(host, texts: texts, selection: active, anchor: anchor, focus: focus,
                                        move: move, extend: extend, at: now)
        }
        guard let first = texts.first else {
            return seekBrowseEdge(host, texts: texts, end: move == .docEnd, extend: extend, at: now)
        }
        let source: Int
        let byte: Int
        let hasSelection: Bool
        let affinity: TextAffinity
        if let active, let anchor, let focus, let mounted = focus.mountedIdx,
           caretBrowsingContains(host, anchor), caretBrowsingContains(host, focus) {
            source = mounted
            byte = SelectionMath.floorCharBoundary(in: focus.text, offset: min(active.focus, focus.text.utf8.count))
            hasSelection = anchor.mountedIdx != mounted || active.anchor != byte
            affinity = selectionState.caretAffinity
        } else if focused != nil {
            source = first
            byte = 0
            hasSelection = false
            affinity = .downstream
            landCaret(.init(first, 0), extend: false, at: now)
        } else {
            return false
        }
        guard let position = texts.firstIndex(of: source) else { return false }
        let flow = browseFlow(source)
        let destination: BrowseLanding
        switch move {
        case .left, .right, .wordLeft, .wordRight:
            let right = move == .right || move == .wordRight
            let word = move == .wordLeft || move == .wordRight
            var forward = right
            if !word && !extend && hasSelection, let active, let anchor {
                if source == anchor.mountedIdx {
                    let a = flow.drawn(min(active.anchor, byte))
                    let b = flow.drawn(max(active.anchor, byte))
                    let hit = collapseEdge(layout: flow.shaped, textSystem: textSystem, a: a, b: b,
                        focus: flow.drawn(byte), right: right, pixelScale: pixelScale)
                    destination = BrowseLanding(source, flow.content(hit))
                } else {
                    let anchorFirst = selectionTreeOrder(of: anchor) < selectionTreeOrder(mountedIdx: source)
                    forward = right == (flatNodes[host].flow == .ltr)
                    if forward != anchorFirst,
                       seekBrowseCollapse(host, end: anchor, offset: active.anchor, at: now) { return true }
                    destination = BrowseLanding(source, byte)
                }
            } else if let hit = flow.horizontal(at: byte, side: affinity, forward: &forward, word: word, platform: keyPlatform) {
                destination = hit
            } else {
                let next = position + (forward ? 1 : -1)
                if seekBrowseBoundary(host, source: source, adjacent: texts.indices.contains(next) ? texts[next] : nil,
                                      forward: forward, word: word, extend: extend, x: nil, at: now) { return true }
                destination = texts.indices.contains(next)
                    ? browseFlow(texts[next]).edge(end: !forward, word: word, platform: keyPlatform)
                    : flow.edge(end: forward)
            }
        case .lineStart, .lineEnd:
            destination = flow.lineEdge(at: byte, side: affinity, end: move == .lineEnd, using: textSystem)
        case .docStart, .docEnd:
            if seekBrowseEdge(host, texts: texts, end: move == .docEnd, extend: extend, at: now) { return true }
            destination = browseFlow(move == .docEnd ? texts.last! : first).edge(end: move == .docEnd)
        case .up, .down, .pageUp, .pageDown:
            let down = move == .down || move == .pageDown
            let caret = flow.caret(byte, affinity: affinity, using: textSystem, pixelScale: pixelScale)
            let x = selectionState.caretGoalX ?? caret.x
            var hit: BrowseLanding
            if move == .pageUp || move == .pageDown {
                let y = caret.y + caret.w * 0.5
                if seekBrowsePage(host, texts: texts, source: source, down: down, extend: extend, x: x, y: y, at: now) {
                    return true
                }
                hit = browsePage(texts, at: source, x: x, y: y, down: down)
            } else if let local = flow.vertical(at: byte, side: affinity, down: down, x: x,
                                               using: textSystem, pixelScale: pixelScale) {
                hit = local
            } else {
                let next = browseAdjacent(texts, position: position, down: down, x: x)
                if seekBrowseBoundary(host, source: source, adjacent: next, forward: down, word: false,
                                      extend: extend, x: x, at: now) { return true }
                if let next {
                    hit = browseFlow(next).hit(x: x, y: nil, first: down, using: textSystem, pixelScale: pixelScale)
                } else {
                    hit = flow.edge(end: down)
                }
            }
            hit.x = x
            destination = hit
        }
        landCaret(destination, extend: extend, at: now)
        return true
    }
}
