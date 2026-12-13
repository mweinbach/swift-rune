import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

/// The innermost vertical and horizontal viewports may be different,
/// for example a scrollable code line in a document.
internal struct SelectionEdgeView: Equatable {
    var path: String
    var horizontal: Bool
    var axis: Int { horizontal ? 0 : 1 }
}

internal typealias SelectionEdgeScrollState = EdgeScrollPump<SelectionEdgeView>

extension EdgeScrollPump where Key == SelectionEdgeView {
    var isRunning: Bool { running }

    var view: SelectionEdgeView? {
        switch self {
        case .idle: nil
        case .running(_, let keys, _, _, _), .laying(_, let keys, _, _, _): keys[0]
        case .atEnd(let rest): rest[0]?.key
        }
    }

    var scrollPath: String? { view?.path }

    /// Preserve Swift's vertical state constructor.
    static func atEnd(scrollPath: String, max: Double) -> Self {
        .atEnd([Rest(key: SelectionEdgeView(path: scrollPath, horizontal: false), maximum: max)])
    }

    mutating func stop() { self = .idle }
}

internal struct RuntimeSelectionState {
    // A selected streaming label can catch up by many updates on release.
    // Land its new bounds once without changing later authored motion.
    var unfrozenIds: Set<NodeId> = []
    var coordinator = SelectionCoordinator()
    var isDraggingSelection: Bool = false
    var dragStartPos: Vec2 = .zero
    var armedForDrift: PendingTextSelection?
    var lastClickTouch = false
    var suppressedClickOnRelease: Bool = false
    var isDispatchingSelectionChanges: Bool = false
    var lastDispatchedDragging: Bool = false
    var pendingSelectTextRequest: (key: String, range: Range<Int>)? = nil
    var pendingSelectAllKey: String? = nil
    var lastClickPath: String? = nil
    var lastClickTime: Double = -10.0
    var lastClickPos: Vec2 = Vec2(-10000, -10000)
    var clickCount: Int = 0
    var edgeScrollSeq = EdgeScrollSeq()
    var edgeScroll: SelectionEdgeScrollState = .idle
    var lastCommittedMarkedTexts: [SelectionMark] = [] {
        didSet {
            if !lastCommittedMarkedTexts.isEmpty || !marksByPath.isEmpty {
                marksByPath = Dictionary(grouping: lastCommittedMarkedTexts) { TextUTF8Key($0.path) }
            }
        }
    }
    private var marksByPath: [TextUTF8Key: [SelectionMark]] = [:]

    func marks(at path: String) -> [SelectionMark]? {
        marksByPath.isEmpty ? nil : marksByPath[TextUTF8Key(path)]
    }
    var pendingFollowCaret: Bool = false
    var inputKeyCheck: TextEdit.CaretFollowCheck?
    var caretAffinity: TextAffinity = .downstream
    var caretGoalX: Float?
    var keyboardExtended = false
    var pendingBrowse = PendingBrowse()

    mutating func resetCaretMovement() {
        pendingBrowse.step(.cancel)
        caretGoalX = nil
        caretAffinity = .downstream
        keyboardExtended = false
    }
    /// Hashes of mounted rows strictly between the selection's anchor and focus in a virtual
    /// list (`phase.rs::TextSel::mounted_between`). A new selection clears it in place and keeps
    /// its buckets; with nothing selected it's empty.
    var mountedBetween: [String: UInt64] = [:]

    mutating func clearClicks() {
        lastClickPath = nil
        clickCount = 0
    }

    mutating func notePrimaryPress(path: String, at pos: Vec2, now: Double, interval: Double, touch: Bool = false) -> Int {
        if path == lastClickPath && lastClickTouch == touch &&
            PressRun.follows(then: lastClickTime, was: lastClickPos, now: now, point: pos, interval: interval, touch: touch) {
            clickCount = min(clickCount + 1, 3)
        } else {
            clickCount = 1
        }
        lastClickPath = path
        lastClickTouch = touch
        lastClickTime = now
        lastClickPos = pos
        return clickCount
    }
}

/// Optional ink override + local selection line rects returned to `buildRefScene` glyph emission.
internal struct SelectablePaintInk {
    var ink: Color
    var rects: [SIMD4<Float>]

    func color(for glyph: PositionedGlyph) -> Color? {
        let cx = glyph.rect.x + glyph.rect.z * 0.5
        let cy = glyph.rect.y + glyph.rect.w * 0.5
        for r in rects {
            if cx >= r.x - 0.5 && cx <= r.x + r.z + 0.5 && cy >= r.y - 0.5 && cy <= r.y + r.w + 0.5 {
                return ink
            }
        }
        return nil
    }
}

private struct SelectableBandBox {
    var idx: Int
    var rect: MotionRect
}

private struct SelectableBand {
    var top: Float
    var bottom: Float
    var range: Range<Int>
}

public extension Runtime {
    /// This is also called while dragging and by the presenter. Resolve
    /// the two endpoint rows only, even if the selection spans a large file.
    internal func hasNonemptySelection() -> Bool {
        if let active = selectionState.coordinator.phase.selection, active.hostOwned {
            return active.far != nil || active.focus != active.anchor
        }
        guard let s = selectionState.coordinator.phase.selection, let anchor = selectionHolderEnd(),
              let focus = focusHolderEnd(anchor) else { return false }
        if anchor != focus { return true }
        let lo = min(s.anchor, s.focus), hi = max(s.anchor, s.focus)
        return lo < hi && hi <= anchor.text.utf8.count
    }

    /// Current `TextSelection` snapshot across mounted `El.selectable` elements (`Runtime::selection`).
    /// A selection reaching virtual rows that aren't mounted is collected across them, building
    /// those rows on demand within `VirtualCopyLimits` (`collect_virtual_selection`).
    func currentTextSelection() -> TextSelection? {
        guard selectionState.coordinator.phase.selection != nil else { return nil }
        if selectionSpansUnmounted() || selectionState.coordinator.phase.selection?.hostOwned == true {
            if let supplied = documentSelection(pieces: true)?.explicitRead() { return supplied }
            return collectVirtualSelection(base: nil)
        }
        return selectionState.coordinator.currentSelection(in: selectableSnapshotsWithVirtuals())
    }

    /// Plain joined text of the active `El.selectable` selection without `El.selectionCopy`
    /// overrides (`Runtime::selected_text`).
    func selectedText() -> String? {
        let selection = selectionSpansUnmounted() || selectionState.coordinator.phase.selection?.hostOwned == true
            ? collectVirtualSelection(base: nil, mountedOnly: false, textOnly: true) : currentTextSelection()
        guard let text = selection?.text, !text.isEmpty else { return nil }
        return text
    }

    /// Text and optional HTML produced by copying the active `El.selectable` selection
    /// (`Runtime::copy_content`, `f90d09d0e` + `7b5713bd4`):
    /// when a `selectionCopy` provider answers, if it also has `selectionCopyHtml` that closure's
    /// return value (including `nil` for plain text only) is used; otherwise the drawn HTML is kept
    /// beside the provider's text by default (`7b5713bd4`).
    func copySelectionContent() -> (text: String, html: String?)? {
        if let document = documentSelection(pieces: false), let supplied = document.provider?.read(document.range) {
            return (supplied, nil)
        }
        if selectionSpansUnmounted() || selectionState.coordinator.phase.selection?.hostOwned == true { return copyVirtualContent() }
        let snaps = selectableSnapshotsWithVirtuals()
        guard let sel = selectionState.coordinator.currentSelection(in: snaps),
              let firstSel = sel.texts.first,
              let lastSel = sel.texts.last else {
            return nil
        }
        let anchorListIndex: (String) -> Int? = { path in
            if let idx = self.nodeByPath[path] { return idx }
            for listPath in self.virtualSelectionSources.keys where path.hasPrefix(listPath + "/") {
                if let idx = self.nodeByPath[listPath] { return idx }
            }
            return nil
        }
        guard let firstIdx = anchorListIndex(firstSel.path),
              let lastIdx = anchorListIndex(lastSel.path) else {
            return sel.text.isEmpty ? nil : (sel.text, copySelectionHTML())
        }
        let isDescendant: (Int, Int) -> Bool = { nodeIdx, ancestorIdx in
            var cur: Int? = nodeIdx
            while let i = cur {
                if i == ancestorIdx { return true }
                cur = self.flatNodes[i].parentIndex
            }
            return false
        }
        var providerIdx: Int? = nil
        var walk: Int? = firstIdx
        while let p = walk {
            if selectionAllowed(p) && flatNodes[p].el.hasSelectionCopyHandler && isDescendant(lastIdx, p) {
                providerIdx = p
                break
            }
            walk = flatNodes[p].parentIndex
        }
        if let p = providerIdx {
            let pNode = flatNodes[p]
            let group = SelectAllResolver.groupPath(
                forNodeAt: snaps.firstIndex(where: { $0.path == firstSel.path }) ?? 0,
                in: snaps
            )
            var rangeByPath: [String: Range<Int>] = [:]
            for item in sel.texts {
                rangeByPath[item.path] = item.range
            }
            var pieces: [SelectedText] = []
            for j in p..<flatNodes.count {
                if !isDescendant(j, p) { break }
                let jNode = flatNodes[j]
                guard selectionAllowed(j), let content = jNode.el.selectableContent, !content.displayed.isEmpty else { continue }
                let fullText = content.displayed
                if let g = group {
                    guard let sIdx = snaps.firstIndex(where: { $0.path == jNode.path }),
                          SelectAllResolver.groupPath(forNodeAt: sIdx, in: snaps) == g else {
                        continue
                    }
                } else if j != firstIdx {
                    continue
                }
                let relPath: String
                if j == p {
                    relPath = ""
                } else if jNode.path.hasPrefix(pNode.path + "/") {
                    relPath = String(jNode.path.dropFirst(pNode.path.count + 1))
                } else {
                    relPath = jNode.path
                }
                let byteRange = rangeByPath[jNode.path] ?? 0..<0
                let len = fullText.utf8.count
                let uncopied = content.uncopied
                let slice: String = byteRange.isEmpty
                    ? ""
                    : CopyJoin.copySlice(in: fullText, range: byteRange, uncopied: uncopied, source: content.source)
                let trimmed = SelectionMath.trimUncopied(uncopied, range: (0, len))
                let whole = !byteRange.isEmpty
                    && len > 0
                    && byteRange.lowerBound <= trimmed.0
                    && byteRange.upperBound >= trimmed.1
                pieces.append(SelectedText(
                    path: relPath,
                    key: jNode.key,
                    range: byteRange,
                    len: len,
                    whole: whole,
                    text: slice,
                    content: content.source == nil && uncopied.isEmpty ? slice : CopyJoin.copySlice(in: fullText, range: byteRange, uncopied: [])
                ))
            }
            let providerSel = TextSelection(texts: pieces, text: sel.text, backward: sel.backward)
            if let custom = pNode.el.invokeSelectionCopy(providerSel) {
                let html: String? = pNode.el.hasSelectionCopyHtmlHandler
                    ? pNode.el.invokeSelectionCopyHtml(providerSel)
                    : copySelectionHTML()
                return (custom, html)
            }
        }
        return sel.text.isEmpty ? nil : (sel.text, copySelectionHTML())
    }

    /// Clipboard string produced by copying the active `El.selectable` selection, honoring the
    /// nearest `El.selectionCopy` handler spanning the selection (`Runtime::copy_text`).
    func copySelectionText() -> String? {
        copySelectionContent()?.text
    }

    /// Semantic `text/html` representation of the active `El.selectable` selection
    /// (`Runtime::copy_html` / `copy_html.rs`). Returns `nil` when empty or spanning unmounted rows.
    func copySelectionHTML() -> String? {
        // A selection reaching rows that aren't built has no HTML (`copy_html.rs`).
        if selectionSpansUnmounted() { return nil }
        let snaps = selectableSnapshots()
        guard let sel = selectionState.coordinator.currentSelection(in: snaps),
              !sel.texts.isEmpty else {
            return nil
        }
        var selectedRanges: [CopyHTMLBuilder.SelectedRange] = []
        selectedRanges.reserveCapacity(sel.texts.count)
        for item in sel.texts {
            guard let nodeIdx = nodeByPath[item.path],
                  nodeIdx < flatNodes.count else {
                return nil
            }
            if !item.range.isEmpty {
                selectedRanges.append(CopyHTMLBuilder.SelectedRange(nodeIndex: nodeIdx, range: item.range))
            }
        }
        guard !selectedRanges.isEmpty else { return nil }

        let selected = Set(selectedRanges.map(\.nodeIndex))
        let htmlNodes: [CopyHTMLBuilder.NodeSnapshot] = flatNodes.enumerated().map { idx, node in
            // The marker immediately after a list item can be hidden and nonselectable.
            // Other unselected nodes contribute only their ancestry and semantic role.
            guard selected.contains(idx) else {
                let marker = idx > 0 && flatNodes[idx - 1].el.role.rawValue.lowercased() == "listitem"
                    && !node.el.isSecure && node.el.handlers.editLens == nil
                let text: String? = marker
                    ? (node.el.liveText?.get() ?? node.el.plainText ?? node.el.richSpans?.map(\.text).joined())
                    : nil
                return CopyHTMLBuilder.NodeSnapshot(parentIndex: node.parentIndex, roleRaw: node.el.role.rawValue,
                                                    a11yLevel: node.el.a11yLevel, text: text)
            }
            let content = node.el.selectableContent
            let source = content?.source
            func displayed(_ bytes: Range<Int>) -> Range<Int> { source?.displayedRange(forSourceUTF8Range: bytes) ?? bytes }
            var spans: [CopyHTMLBuilder.SpanRun] = []
            if let richSpans = node.el.richSpans, !richSpans.isEmpty {
                var byteCursor = 0
                for sp in richSpans {
                    let nextCursor = byteCursor + sp.text.utf8.count
                    spans.append(CopyHTMLBuilder.SpanRun(
                        byteRange: displayed(byteCursor..<nextCursor),
                        weight: sp.weight,
                        italic: sp.italic,
                        monospace: sp.monospace,
                        strikethrough: sp.strikethrough
                    ))
                    byteCursor = nextCursor
                }
            }
            let links = node.el.textLinks.map { CopyHTMLBuilder.LinkRun(byteRange: displayed($0.byteRange), id: $0.id) }
            // Rich copy retains the semantic strike for every visual line style.
            // Underlines and overlines alone carry no deletion semantics.
            var strikes = node.el.elStrikes.map { displayed($0.byteRange) }
            for line in node.el.textDecorations where line.line == .strikethrough {
                let range = displayed(line.range)
                if !range.isEmpty { strikes.append(range) }
            }
            return CopyHTMLBuilder.NodeSnapshot(
                parentIndex: node.parentIndex,
                roleRaw: node.el.role.rawValue,
                a11yLevel: node.el.a11yLevel,
                a11yHidden: node.el.isA11yHidden,
                rect: laidOutRect(forIndex: idx, in: flatNodes),
                text: content?.displayed,
                source: source,
                baseWeight: node.el.textStyle.weight,
                baseItalic: node.el.textStyle.italic,
                baseMonospace: node.el.textStyle.family.isMonospace,
                spans: spans,
                links: links,
                strikes: strikes,
                uncopied: content?.uncopied ?? []
            )
        }
        return CopyHTMLBuilder.build(nodes: htmlNodes, ranges: selectedRanges)
    }
}

private struct VirtualSelectionInjection {
    var listIdx: Int
    var subtreeEnd: Int
    var before: [SelectableNodeSnapshot]
    var after: [SelectableNodeSnapshot]
}

private enum VirtualEndpointPos {
    case beforeList
    case row(Int)
    case afterList
}

internal extension Runtime {
    func selectableNodeText(_ node: FlatNode) -> String? {
        selectionAllowed(node.index) && isSelectionEnabledInSubtree(at: node.index) ? node.el.selectableContent?.displayed : nil
    }

    func selectableSnapshots() -> [SelectableNodeSnapshot] {
        var out: [SelectableNodeSnapshot] = []
        out.reserveCapacity(flatNodes.count)
        for node in flatNodes {
            let allowed = selectionAllowed(node.index) && isSelectionEnabledInSubtree(at: node.index)
            let content = allowed ? node.el.selectableContent : nil
            let isSel = allowed && !node.el.isSecure && node.el.handlers.editLens == nil && node.el.isSelectable
            let copyBreaks = node.el.copyBreaksPair
            out.append(SelectableNodeSnapshot(
                path: node.path,
                key: node.key,
                parentPath: node.parentIndex.map { flatNodes[$0].path },
                isSelectable: isSel,
                isSelectionGroup: allowed && node.el.isSelectionGroup,
                isFocusedTextInput: node.path == focusedPath && node.el.handlers.editLens != nil,
                text: content?.displayed ?? "",
                rect: presentedRectByPath[node.path] ?? node.targetRect,
                source: content?.source,
                uncopied: content?.uncopied ?? [],
                copyBreakBefore: copyBreaks.before,
                copyBreakAfter: copyBreaks.after,
                copyPrefix: node.el.copyPrefixString
            ))
        }
        return out
    }

    func offscreenRowElement(
        source src: VirtualSelectionSource, at rowIndex: Int,
        buildIndexed: ((VirtualRowSource<State>) -> El<State>)? = nil
    ) -> El<State>? {
        guard rowIndex >= 0 && rowIndex < src.keys.count else { return nil }
        let rowKey = src.keys[rowIndex]
        if src.isIndexed {
            guard let rowSource = src.source else { return nil }
            // A pinned row is built once a commit and kept (`Pins`); other rows are built each
            // time selection needs them (`build_unmounted_row`).
            let pinned = virtualSelectionPinnedRows(src.listPath).contains(rowKey)
            let cacheKey = "\(rowIndex)/\(rowKey)"
            if pinned, let kept = src.pinnedRows.rows[cacheKey] { return kept }
            let built: El<State>
            if let buildIndexed {
                // During a commit, pinned and entering rows read the same memo geometry.
                built = buildIndexed(rowSource)
            } else {
                // Copy and span probes are transient. Only actual selection
                // pins should be able to invalidate an enclosing memo.
                let touched = pinned && rowSource.deferredReads != nil ? MemoScope.TouchedIdsBox() : nil
                let row = MemoScope.enterVirtualRow(
                    cache: MemoCache(), envHash: lastViewMemoEnvHash, pass: 1, touchedIdsOut: touched
                ) {
                    if let deferred = rowSource.deferredReads, pinned {
                        return deferred.record { rowSource.build(state, rowIndex) }.0
                    }
                    return rowSource.build(state, rowIndex)
                }
                if let touched {
                    rowSource.deferredReads?.insert(touched.reads.including(touched.trackedReads), at: rowIndex)
                }
                built = rowSource.keyed(row, storageKey: rowKey)
            }
            if pinned { src.pinnedRows.rows[cacheKey] = built }
            return built
        }
        guard rowIndex < src.storedChildren.count else { return nil }
        var row = src.storedChildren[rowIndex]
        row.assignStoredKey(rowKey, authored: VirtualRowKeyEncoding.authoredKey(rowKey))
        return row
    }

    func collectOffscreenRowSnapshots(
        source src: VirtualSelectionSource,
        rowIndex: Int,
        rowSegment: String,
        parentInert: Bool,
        baseY: Float,
        into out: inout [SelectableNodeSnapshot]
    ) {
        guard let rowEl = offscreenRowElement(source: src, at: rowIndex) else { return }
        var cursorY = baseY
        var cellX: Float = 0
        collectOffscreenSnapshotsWalk(
            el: rowEl,
            path: "\(src.listPath)/\(rowSegment)",
            parentPath: src.listPath,
            parentInert: parentInert,
            inRowContainer: src.scrollAxes.contains(.horizontal),
            cursorY: &cursorY,
            nextCellX: &cellX,
            into: &out
        )
    }

    private func collectOffscreenSnapshotsWalk(
        el: El<State>,
        path: String,
        parentPath: String?,
        parentInert: Bool,
        inRowContainer: Bool,
        cursorY: inout Float,
        nextCellX: inout Float,
        into out: inout [SelectableNodeSnapshot]
    ) {
        let inert = parentInert || el.isInert
        let isSel = !inert && !el.isSecure && el.handlers.editLens == nil && el.isSelectable
        let content = isSel ? el.selectableContent : nil
        let text = content?.displayed ?? ""
        let rect = MotionRect.fromXYWH(inRowContainer ? nextCellX : 0, cursorY, 80, 10)
        if isSel && !text.isEmpty {
            if inRowContainer {
                nextCellX += 100
            } else {
                cursorY += 12
            }
        }
        let copyBreaks = el.copyBreaksPair
        out.append(SelectableNodeSnapshot(
            path: path,
            key: el.keyId,
            parentPath: parentPath,
            isSelectable: isSel,
            isSelectionGroup: !inert && el.isSelectionGroup,
            isFocusedTextInput: false,
            text: text,
            rect: rect,
            source: content?.source,
            uncopied: content?.uncopied ?? [],
            copyBreakBefore: copyBreaks.before,
            copyBreakAfter: copyBreaks.after,
            copyPrefix: el.copyPrefixString
        ))
        let childInRow = el.layout.direction == .row || el.layout.direction == .rowReverse
        var childX: Float = 0
        var childSeen: [String: Int] = [:]
        for idx in el.children.indices {
            let (seg, _) = layoutPathSegment(
                keyId: el.children[idx].storageKeyId,
                siblingIndex: idx,
                siblingKeysSeen: &childSeen
            )
            if childInRow {
                collectOffscreenSnapshotsWalk(
                    el: el.children[idx],
                    path: "\(path)/\(seg)",
                    parentPath: path,
                    parentInert: inert,
                    inRowContainer: true,
                    cursorY: &cursorY,
                    nextCellX: &childX,
                    into: &out
                )
            } else {
                collectOffscreenSnapshotsWalk(
                    el: el.children[idx],
                    path: "\(path)/\(seg)",
                    parentPath: path,
                    parentInert: inert,
                    inRowContainer: false,
                    cursorY: &cursorY,
                    nextCellX: &nextCellX,
                    into: &out
                )
            }
        }
        if childInRow && childX > 0 {
            cursorY += 12
        }
    }

    struct VirtualTreeOrder: Comparable, Equatable {
        let slot: Int
        let row: Int
        let sub: Int

        static func < (lhs: VirtualTreeOrder, rhs: VirtualTreeOrder) -> Bool {
            if lhs.slot != rhs.slot { return lhs.slot < rhs.slot }
            if lhs.row != rhs.row { return lhs.row < rhs.row }
            return lhs.sub < rhs.sub
        }
    }

    func selectionTreeOrder(mountedIdx: Int) -> VirtualTreeOrder {
        var cur = mountedIdx
        while cur < flatNodes.count, let p = flatNodes[cur].parentIndex {
            let pPath = flatNodes[p].path
            if let src = virtualSelectionSources[pPath] {
                let rowIdx = src.places.row(containing: flatNodes[cur].path, below: pPath)?.rowIndex ?? 0
                return VirtualTreeOrder(slot: p * 2 + 1, row: rowIdx, sub: mountedIdx)
            }
            cur = p
        }
        return VirtualTreeOrder(slot: mountedIdx * 2, row: 0, sub: 0)
    }

    func hasUnmountedVirtualSelectionPin(
        listPath: String,
        places: VirtualRowPlaces<String>,
        mounted: Range<Int>
    ) -> Bool {
        guard let activeSel = selectionState.coordinator.phase.selection else { return false }
        // The rows the selection's ends are in, by their row identity when pinned
        // (`sync_selection_pins` -> `PinsEvent::Select { anchor, focus }`), else by path.
        func pinnedRow(path: String, end: VirtualEnd?) -> Int? {
            if let end, end.listPath == listPath { return places.index(of: end.rowKey) }
            return places.row(containing: path, below: listPath)?.rowIndex
        }
        if let r = pinnedRow(path: activeSel.path, end: activeSel.anchorEnd), !mounted.contains(r) {
            return true
        }
        if let far = activeSel.far, let r = pinnedRow(path: far.path, end: far.end), !mounted.contains(r) {
            return true
        }
        return false
    }

    /// `endsOnly` builds only the unmounted rows holding the selection's ends, not those between
    /// them: enough to place the selection's ranges in mounted texts (painting), without
    /// building every row a long selection spans each frame.
    func selectableSnapshotsWithVirtuals(endsOnly: Bool = false) -> [SelectableNodeSnapshot] {
        let base = selectableSnapshots()
        guard let activeSel = selectionState.coordinator.phase.selection,
              !virtualSelectionSources.isEmpty else {
            return base
        }

        let maxOffscreenRows = VirtualCopyLimits.maxRows
        let maxOffscreenBytes = VirtualCopyLimits.maxBytes
        var totalRows = 0
        var totalBytes = 0
        var injections: [VirtualSelectionInjection] = []

        for (listPath, src) in virtualSelectionSources {
            guard !src.keys.isEmpty,
                  let listIdx = nodeByPath[listPath],
                  listIdx < flatNodes.count,
                  selectionAllowed(listIdx) else {
                continue
            }
            var subtreeEnd = listIdx
            let prefix = listPath + "/"
            while subtreeEnd + 1 < flatNodes.count && flatNodes[subtreeEnd + 1].path.hasPrefix(prefix) {
                subtreeEnd += 1
            }

            func endpointPos(for path: String) -> VirtualEndpointPos? {
                if let r = src.places.row(containing: path, below: listPath) {
                    return .row(r.rowIndex)
                }
                if let idx = resolvedNodeIndex(forPath: path) {
                    if idx < listIdx { return .beforeList }
                    if idx > subtreeEnd { return .afterList }
                }
                return nil
            }

            guard let aPos = endpointPos(for: activeSel.path) else { continue }
            let fPos: VirtualEndpointPos
            if let far = activeSel.far {
                guard let resolved = endpointPos(for: far.path) else { continue }
                fPos = resolved
            } else {
                fPos = aPos
            }

            let mapPos: (VirtualEndpointPos) -> Int = { pos in
                switch pos {
                case .beforeList: return -1
                case .row(let r): return r
                case .afterList: return src.keys.count
                }
            }
            let p0 = mapPos(aPos)
            let p1 = mapPos(fPos)
            let rawLo = min(p0, p1)
            let rawHi = max(p0, p1)
            if rawHi < 0 || rawLo >= src.keys.count { continue }
            let lo = max(0, rawLo)
            let hi = min(src.keys.count - 1, rawHi)

            let mountedLo = src.mounted.lowerBound
            let mountedHi = src.mounted.upperBound
            let beforeRange = lo < mountedLo ? lo..<min(mountedLo, hi + 1) : 0..<0
            let afterRange = hi >= mountedHi ? max(mountedHi, lo)..<(hi + 1) : 0..<0
            if beforeRange.isEmpty && afterRange.isEmpty { continue }

            var mountedMinTop: Float = flatNodes[listIdx].targetRect.top
            var mountedMaxBottom: Float = flatNodes[listIdx].targetRect.bottom
            if listIdx + 1 <= subtreeEnd {
                mountedMinTop = flatNodes[(listIdx + 1)...subtreeEnd].map(\.targetRect.top).min() ?? mountedMinTop
                mountedMaxBottom = flatNodes[(listIdx + 1)...subtreeEnd].map(\.targetRect.bottom).max() ?? mountedMaxBottom
            }

            var beforeSnaps: [SelectableNodeSnapshot] = []
            for r in beforeRange where !endsOnly || r == p0 || r == p1 {
                guard totalRows < maxOffscreenRows && totalBytes < maxOffscreenBytes else { break }
                let rowSeg = "@\(src.keys[r])"
                let baseY = mountedMinTop - Float(mountedLo - r) * 100.0 - 10_000.0
                let countBefore = beforeSnaps.count
                collectOffscreenRowSnapshots(
                    source: src,
                    rowIndex: r,
                    rowSegment: rowSeg,
                    parentInert: !selectionAllowed(listIdx),
                    baseY: baseY,
                    into: &beforeSnaps
                )
                totalRows += 1
                for s in beforeSnaps[countBefore...] { totalBytes += s.text.utf8.count }
            }

            var afterSnaps: [SelectableNodeSnapshot] = []
            for r in afterRange where !endsOnly || r == p0 || r == p1 {
                guard totalRows < maxOffscreenRows && totalBytes < maxOffscreenBytes else { break }
                let rowSeg = "@\(src.keys[r])"
                let baseY = mountedMaxBottom + Float(r - mountedHi + 1) * 100.0 + 10_000.0
                let countBefore = afterSnaps.count
                collectOffscreenRowSnapshots(
                    source: src,
                    rowIndex: r,
                    rowSegment: rowSeg,
                    parentInert: !selectionAllowed(listIdx),
                    baseY: baseY,
                    into: &afterSnaps
                )
                totalRows += 1
                for s in afterSnaps[countBefore...] { totalBytes += s.text.utf8.count }
            }

            if !beforeSnaps.isEmpty || !afterSnaps.isEmpty {
                injections.append(VirtualSelectionInjection(listIdx: listIdx, subtreeEnd: subtreeEnd, before: beforeSnaps, after: afterSnaps))
            }
        }

        guard !injections.isEmpty else { return base }
        let beforeByIdx = Dictionary(grouping: injections, by: \.listIdx)
        let afterByIdx = Dictionary(grouping: injections, by: \.subtreeEnd)
        var out: [SelectableNodeSnapshot] = []
        out.reserveCapacity(base.count + 32)
        for (idx, snap) in base.enumerated() {
            out.append(snap)
            if let ins = beforeByIdx[idx] {
                for item in ins { out.append(contentsOf: item.before) }
            }
            if let ins = afterByIdx[idx] {
                for item in ins { out.append(contentsOf: item.after) }
            }
        }
        return out
    }

    func preservesTextSelectionInChain(_ node: FlatNode?) -> Bool {
        var cur = node
        while let n = cur {
            if n.el.preservesTextSelection { return true }
            cur = n.parentIndex.map { flatNodes[$0] }
        }
        return false
    }

    func selectableHitOffset(node: FlatNode, windowPos: Vec2, preferLayoutRects: Bool = false) -> Int {
        guard !node.effectiveInert, let rawText = node.el.selectableAuthoredText, !rawText.isEmpty else { return 0 }
        let rect = preferLayoutRects ? node.targetRect : (presentedRectByPath[node.path] ?? node.targetRect)
        let sc = preferLayoutRects ? Vec2(1, 1) : (presentedScales[node.path] ?? Vec2(1, 1))
        if let page = node.el._cold?.positionedTextPayload {
            let transform = PositionedTransform.pageBox(page, inset: textInsets(node), rect: rect, scale: sc)
            let local = hitGeometryByPath[node.path]?.turn?.unturn(windowPos) ?? windowPos
            guard let source = transform.toSource(local.x, local.y) else { return 0 }
            return page.hit(x: source[0], y: source[1]).caretByte
        }
        // A text wraps at its layout width, `w * scale + FIT_SLACK` device px, as it laid out and
        // paints (`relayout::lay_out_text`, #948).
        let inset = textInsets(node)
        let layoutInnerW = max(0, node.targetRect.width - inset.left - inset.right)
        let resolvedText = ElDisplayResolver.resolveText(el: node.el, rawText: rawText, isSecure: false,
            innerHeight: max(0, node.targetRect.height - inset.top - inset.bottom))
        let wrapWidth = resolvedText.style.layoutWrapWidth(layoutInnerW, scale: pixelScale)!
        let shaped = resolvedText.shape(
            using: textSystem,
            maxWidth: wrapWidth,
            pixelScale: pixelScale,
            emitGlyphs: false,
            bypassCache: node.el.isSecure
        )
        let unturned = hitGeometryByPath[node.path]?.turn?.unturn(windowPos) ?? windowPos
        let drawnInnerW = max(0, rect.width - (inset.left + inset.right) * sc.x)
        let offsetX = TextBoxGeometry.inlineOffset(align: node.el.textStyle.align,
            wrap: resolvedText.truncateFade ? .noWrap : resolvedText.style.wrap, shaped: shaped,
            innerWidth: drawnInnerW, textScale: sc.x, pixelScale: pixelScale)
        let localX = (unturned.x - (rect.x + inset.left * sc.x + offsetX)) / max(1e-4, sc.x)
        let localY = (unturned.y - (rect.y + inset.top * sc.y)) / max(1e-4, sc.y)
        for replacement in resolvedText.inlineReplacements(in: shaped, using: textSystem, pixelScale: pixelScale) {
            let box = replacement.rect
            if localX >= box.x && localX <= box.x + box.z && localY >= box.y && localY <= box.y + box.w {
                return localX < box.x + box.z * 0.5 ? replacement.content.lowerBound : replacement.content.upperBound
            }
        }
        let drawnRaw = textSystem.hitTestUTF8Offset(in: shaped, localX: localX, localY: localY, pixelScale: pixelScale)
        let raw = shaped.elided?.contentOffset(forDrawn: drawnRaw) ?? drawnRaw
        return SelectionMath.floorCharBoundary(in: resolvedText.displayedText, offset: raw)
    }

    private func isTopSelectableInputTarget(_ node: FlatNode) -> Bool {
        if node.el.isSelectable { return true }
        if let geom = hitGeometryByPath[node.path], geom.hasVisualBlocker || geom.isInteractiveBlocker {
            return true
        }
        let h = node.el.handlers
        return node.el.background.a > 0.001
            || node.el.gradient != nil
            || (node.el.borderWidth > 0 && node.el.borderColor.a > 0.001)
            || node.el.imagePayload != nil
            || node.el.backdropBlur >= 0.5
            || !node.el.shapes.isEmpty
            || h.onClick != nil || h.onClickPress != nil || h.onDoubleClick != nil
            || h.onPointerDown != nil || h.onDrag != nil || h.dragOut != nil
            || node.el.attachedDragOutItem != nil || h.editLens != nil
            || h.onSecondaryClick != nil || nodeTakesFocus(node.el)
            || node.el.explicitHit || node.el.isModal
    }

    private func selectableHitNode(at pos: Vec2) -> FlatNode? {
        guard let topHit = hitTest(at: pos, predicate: { self.isTopSelectableInputTarget($0) }),
              let content = selectableNodeText(topHit.node),
              !content.isEmpty else {
            return nil
        }
        return topHit.node
    }

    func handleSelectablePointerDown(
        at pos: Vec2,
        button: PointerButton,
        mods: Mods,
        hitInteractiveNode: FlatNode?,
        at now: Double
    ) {
        guard button == .primary else { return }
        selectionState.armedForDrift = nil
        if preservesTextSelectionInChain(hitInteractiveNode) {
            return
        }
        selectionState.resetCaretMovement()
        if hitInteractiveNode?.el.handlers.editLens != nil {
            selectionState.clearClicks()
            selectionState.edgeScroll.stop()
            if selectionState.coordinator.phase.selection != nil {
                selectionState.coordinator.phase.clear()
                syncSelectionPins()
                selectionState.isDraggingSelection = false
                if cxSettings.selectionRectsReadByView {
                    dirtyCommit(at: now, external: false, why: CommitWhy.input)
                }
                dispatchSelectionChanges(at: now)
            }
            return
        }
        let direct = selectableHitNode(at: pos)
        let marker = direct == nil ? selectionMarkerAnchor(at: pos) : nil
        let sHitNode = direct ?? marker
        let qualifies: Bool = {
            guard let sHitNode else { return false }
            guard marker == nil, let interactive = hitInteractiveNode else { return true }
            return sHitNode.path == interactive.path || sHitNode.path.hasPrefix(interactive.path + "/")
        }()
        guard qualifies, let sNode = sHitNode, let content = selectableNodeText(sNode), !content.isEmpty else {
            selectionState.clearClicks()
            selectionState.edgeScroll.stop()
            if currentPointerTelemetry.kind != .touch && armGroupSpace(at: pos, interactive: hitInteractiveNode) {
                if cxSettings.selectionRectsReadByView { dirtyCommit(at: now, external: false, why: CommitWhy.input) }
                dispatchSelectionChanges(at: now)
                return
            }
            if selectionState.coordinator.phase.selection != nil {
                selectionState.coordinator.phase.clear()
                syncSelectionPins()
                selectionState.isDraggingSelection = false
                selectionState.suppressedClickOnRelease = false
                if cxSettings.selectionRectsReadByView {
                    dirtyCommit(at: now, external: false, why: CommitWhy.input)
                }
                dispatchSelectionChanges(at: now)
            }
            return
        }

        let offset = marker == nil ? selectableHitOffset(node: sNode, windowPos: pos) : 0
        let touch = currentPointerTelemetry.kind == .touch
        let clicks = selectionState.notePrimaryPress(path: sNode.path, at: pos, now: now, interval: doubleClickInterval, touch: touch)
        let snaps = selectableSnapshots()
        let sSnapIdx = snaps.firstIndex(where: { $0.path == sNode.path })
        let sGroup = sSnapIdx.flatMap { SelectAllResolver.groupPath(forNodeAt: $0, in: snaps) }
        selectionState.coordinator.pick.noteClick(groupPath: sGroup ?? sNode.path)
        let interactiveTakesDrag: Bool = {
            guard let h = hitInteractiveNode?.el.handlers else { return false }
            return h.onDrag != nil || h.dragOut != nil || hitInteractiveNode?.el.attachedDragOutItem != nil
                || hitInteractiveNode?.el.appDragSource != nil
        }()

        // `selection_down`: Shift extends the selection whose holder is this text or shares its
        // group, the holder found by its row identity (so an anchor row scrolled out still counts).
        // Shift as the pointer reports it, or as the keyboard last left it
        // (`physical.rs`: `PhysicalInput::Modifiers` -> `selectable.shift`).
        if mods.shift || inputMachines.currentMods.shift, clicks == 1,
           let sIdx = nodeByPath[sNode.path], let iEnd = mountedSelectionEnd(sIdx),
           let h = selectionHolderEnd(),
           h.mountedIdx == sIdx || (h.groupPath != nil && h.groupPath == iEnd.groupPath),
           var updated = selectionState.coordinator.phase.selection {
            // `phase::step` `Event::Extend`: the anchor and what its text read stay; the origin
            // collapses onto the anchor and the focus moves here, in this text or (`far`) another.
            updated.originStart = updated.anchor
            updated.originEnd = updated.anchor
            updated.focus = offset
            updated.far = h.mountedIdx == sIdx ? nil : SelectionFar(path: sNode.path, content: content)
            if interactiveTakesDrag {
                selectionState.coordinator.phase.place(updated)
                selectionState.isDraggingSelection = false
            } else {
                selectionState.coordinator.phase.startDrag(selection: updated, unit: .character)
                selectionState.isDraggingSelection = true
                selectionState.dragStartPos = pos
            }
            sealBetween()
            selectionState.suppressedClickOnRelease = false
            if cxSettings.selectionRectsReadByView {
                dirtyCommit(at: now, external: false, why: CommitWhy.input)
            }
            dispatchSelectionChanges(at: now)
            return
        }

        let unit = SelectionUnit.forClickCount(clicks)
        var origin = SelectionMath.unitRange(in: content, at: offset, unit: unit, uncopied: sNode.el.selectableContent?.uncopied ?? [])
        if unit == .word {
            origin = SelectionMath.withTrailingSpace(in: content, range: origin,
                                                      enabled: trailingSpaceOnDoubleClickFor(sNode.index))
        }
        let initialSel = ActiveSelection(
            path: sNode.path,
            content: content,
            anchor: origin.0,
            focus: origin.1,
            origin: origin
        )
        if interactiveTakesDrag {
            // Inside an onDrag/dragOut container, clicks place word/paragraph selection while drags move the row.
            selectionState.coordinator.phase.place(initialSel)
            selectionState.isDraggingSelection = false
        } else if clicks == 1 && (marker != nil || (!touch && hitInteractiveNode?.el.handlers.clickSlop != nil)
            || (!sNode.el.textLinks.isEmpty && linkIndex(atPath: sNode.path, at: pos) != nil)) {
            armTextSelection(initialSel, kind: marker == nil ? .held : .marker, at: pos,
                             touch: touch, slop: hitInteractiveNode?.el.handlers.clickSlop)
        } else {
            selectionState.coordinator.phase.startDrag(selection: initialSel, unit: unit)
            selectionState.isDraggingSelection = true
            selectionState.dragStartPos = pos
        }
        if touch && clicks >= 2 { selectionState.coordinator.touchSelectionRevision &+= 1 }
        sealBetween()
        selectionState.suppressedClickOnRelease = false
        if cxSettings.selectionRectsReadByView {
            dirtyCommit(at: now, external: false, why: CommitWhy.input)
        }
        dispatchSelectionChanges(at: now)
    }

    func handleSelectableSecondaryClick(at pos: Vec2, fromTouch: Bool = false, target: Int? = nil, at now: Double) {
        let targetNode = target.flatMap { selectableLive($0) ? flatNodes[$0] : nil }
        guard let sNode = targetNode ?? selectableHitNode(at: pos),
              let content = selectableNodeText(sNode),
              !content.isEmpty else {
            return
        }
        #if os(macOS)
        let selectsWord = true
        #else
        let selectsWord = textMenus || fromTouch
        #endif
        if selectsWord {
            let offset = selectableHitOffset(node: sNode, windowPos: pos)
            let activeRange = computeActiveSelectionRangesByPath()[sNode.path]
            let outsideCurrent = activeRange.map { offset < $0.lowerBound || offset >= $0.upperBound } ?? true
            if outsideCurrent {
                let word = SelectionMath.unitRange(in: content, at: offset, unit: .word, uncopied: sNode.el.selectableContent?.uncopied ?? [])
                selectionState.clearClicks()
                selectionState.isDraggingSelection = false
                selectionState.edgeScroll.stop()
                selectionState.coordinator.phase.place(ActiveSelection(
                    path: sNode.path,
                    content: content,
                    anchor: word.0,
                    focus: word.1,
                    origin: word
                ))
                if fromTouch { selectionState.coordinator.touchSelectionRevision &+= 1 }
                sealBetween()
                let snaps = selectableSnapshots()
                if let sIdx = snaps.firstIndex(where: { $0.path == sNode.path }) {
                    let sUnit = SelectAllResolver.groupPath(forNodeAt: sIdx, in: snaps) ?? sNode.path
                    selectionState.coordinator.pick.noteClick(groupPath: sUnit)
                }
                dirtyCommit(at: now, external: false, why: CommitWhy.input)
                dispatchSelectionChanges(at: now)
            }
        }
        if fromTouch && hasNonemptySelection() { slice2State.touchFinger?.holdSelectedText = true }
        enqueueSelectionCopyMenu(copySelectionContent(), at: pos)
        dirtyCommit(at: now, why: CommitWhy.input)
    }

    func handleSelectablePointerMove(to pos: Vec2, mods: Mods, at now: Double, preferLayoutRects: Bool = false) -> Bool {
        _ = mods
        guard !hasActivePointerDrag else {
            selectionState.edgeScroll.stop()
            return false
        }
        let arm = selectionState.armedForDrift
        var sel: ActiveSelection
        let unit: SelectionUnit
        let holder: SelectionEndRef?
        if let arm {
            if arm.kind != .marker && PressRun.withinDragSlop(selectionState.dragStartPos, pos, touch: arm.touch, clickSlop: arm.slop) {
                selectionState.edgeScroll.stop()
                return false
            }
            sel = arm.start
            unit = .character
            holder = liveNode(arm.start.path).flatMap(mountedSelectionEnd)
        } else if selectionState.isDraggingSelection, case .dragging(let active, let u) = selectionState.coordinator.phase {
            sel = active
            unit = u
            holder = selectionHolderEnd()
        } else {
            selectionState.edgeScroll.stop()
            return false
        }
        guard let h = holder else {
            selectionState.armedForDrift = nil
            selectionState.isDraggingSelection = false
            selectionState.edgeScroll.stop()
            clearTextSelectionPhase()
            if cxSettings.selectionRectsReadByView {
                dirtyCommit(at: now, external: false, why: CommitWhy.input)
            }
            return false
        }
        let snaps = selectableSnapshots()
        let anchorMountedIdx = h.mountedIdx
        let anchorGroup = h.groupPath.flatMap { nodeByPath[$0] != nil ? $0 : nil }
        let anchorOrder = selectionTreeOrder(of: h)
        if arm == nil { updateSelectableEdgeScrollOnMove(pos: pos, holder: h, at: now) }

        let resolvedTarget: (idx: Int, offset: Int)?
        if let gPath = anchorGroup {
            resolvedTarget = groupPointTarget(
                groupPath: gPath,
                anchorOrder: anchorOrder,
                snaps: snaps,
                at: pos,
                preferLayoutRects: preferLayoutRects
            )
        } else if let idx = anchorMountedIdx {
            resolvedTarget = (idx, selectableHitOffset(node: flatNodes[idx], windowPos: pos, preferLayoutRects: preferLayoutRects))
        } else {
            return true
        }
        guard let (targetIdx, rawOffset) = resolvedTarget,
              let targetContent = selectableNodeText(flatNodes[targetIdx]) else {
            return true
        }

        let targetUnit = SelectionMath.unitRange(
            in: targetContent,
            at: rawOffset,
            unit: unit,
            uncopied: flatNodes[targetIdx].el.selectableContent?.uncopied ?? []
        )
        let reachesAnchor = anchorMountedIdx == targetIdx
        let ends: (anchor: Int, focus: Int)
        if reachesAnchor {
            ends = SelectionMath.extendSelection(origin: sel.origin, at: targetUnit)
        } else if selectionTreeOrder(mountedIdx: targetIdx) > anchorOrder {
            ends = (sel.originStart, targetUnit.1)
        } else {
            ends = (sel.originEnd, targetUnit.0)
        }
        // `phase::step` `Event::Drag`: nothing moved, nothing changes; the same far text keeps
        // what it read and re-pins; another seals the texts between.
        let targetPath = flatNodes[targetIdx].path
        let sameFar = reachesAnchor ? sel.far == nil : sel.far?.path == targetPath
        if arm != nil {
            guard !reachesAnchor || ends.anchor != ends.focus else { return false }
            selectionState.armedForDrift = nil
            selectionState.isDraggingSelection = true
        }
        if (sel.anchor, sel.focus) != (ends.anchor, ends.focus) || !sameFar {
            sel.anchor = ends.anchor
            sel.focus = ends.focus
            if reachesAnchor {
                sel.far = nil
            } else if !sameFar {
                sel.far = SelectionFar(path: targetPath, content: targetContent)
            }
            selectionState.coordinator.phase.startDrag(selection: sel, unit: unit)
            if sameFar && arm == nil {
                syncSelectionPins()
            } else {
                sealBetween()
            }
            if arm != nil { updateSelectableEdgeScrollOnMove(pos: pos, holder: h, at: now) }
        }
        if !inputMachines.insideHeldSlop(selectionState.dragStartPos, pos),
           hasNonemptySelection() {
            selectionState.suppressedClickOnRelease = true
        }
        if cxSettings.selectionRectsReadByView {
            dirtyCommit(at: now, external: false, why: CommitWhy.input)
        }
        dispatchSelectionChanges(at: now)
        return true
    }

    func handleSelectablePointerUp(at pos: Vec2, button: PointerButton, at now: Double) -> Bool {
        selectionState.edgeScroll.stop()
        if button == .primary, selectionState.armedForDrift != nil {
            _ = handleSelectablePointerMove(to: pos, mods: .none, at: now)
            if let arm = selectionState.armedForDrift {
                selectionState.armedForDrift = nil
                if let prior = arm.prior { selectionState.coordinator.phase.place(prior) }
                syncSelectionPins()
                dispatchSelectionChanges(at: now)
            }
        }
        guard button == .primary, selectionState.isDraggingSelection else {
            return false
        }
        // A release moves the pointer where it lets go first, extending the selection there
        // (`pointer.rs::release` -> `move_pointer` -> `selection_drag`).
        _ = handleSelectablePointerMove(to: pos, mods: .none, at: now)
        selectionState.edgeScroll.stop()
        guard selectionState.isDraggingSelection else { return false }
        selectionState.isDraggingSelection = false
        let suppressClick = selectionState.suppressedClickOnRelease && hasNonemptySelection()
        selectionState.suppressedClickOnRelease = false
        selectionState.coordinator.phase.endDrag()
        if cxSettings.selectionRectsReadByView {
            dirtyCommit(at: now, external: false, why: CommitWhy.input)
        }
        dispatchSelectionChanges(at: now)
        return suppressClick
    }

    func handleSelectableKeyDown(_ ev: KeyEvent, at now: Double) -> Bool {
        if let fPath = focusedPath, focusedInputElement(at: fPath)?.handlers.editLens != nil {
            return false
        }
        guard ChordBits.held(ev.mods, platform: keyPlatform) == ChordBits.primary,
              let command = ev.editCommandOn(keyPlatform) else { return false }
        let isC = command == "c"
        let isA = command == "a"
        guard isC || isA else { return false }
        // A selection whose text went away goes before either key (`selection_key`).
        if selectionState.coordinator.phase.selection?.hostOwned == false, selectionHolderEnd() == nil {
            clearTextSelectionPhase()
            if isC { return false }
        }
        if isC {
            guard selectionState.coordinator.phase.selection != nil, let copyContent = copySelectionContent() else { return false }
            recordCopy(ClipboardContent(copyContent.text, html: copyContent.html))
            return true
        }
        if isA {
            guard selectAllKey() else { return false }
            selectionState.resetCaretMovement()
            if cxSettings.selectionRectsReadByView || cxSettings.caretReadByView {
                dirtyCommit(at: now, external: false, why: CommitWhy.input)
            }
            dispatchSelectionChanges(at: now)
            return true
        }
        return false
    }

    func applySelectionTx(_ tx: Tx, at now: Double) {
        if tx.clearTextSelectionRequested {
            selectionState.pendingSelectTextRequest = nil
            selectionState.pendingSelectAllKey = nil
            selectionState.coordinator.phase.clear()
            syncSelectionPins()
            dirtyCommit(at: now)
            return
        }
        if let key = tx.pendingSelectAllTextKey {
            selectionState.pendingSelectTextRequest = nil
            if applySelectAllRequest(key, snaps: { selectableSnapshots() }, unmounted: false) {
                selectionState.pendingSelectAllKey = nil
            } else {
                selectionState.pendingSelectAllKey = key
            }
            dirtyCommit(at: now)
        } else if let req = tx.pendingSelectTextRequest {
            selectionState.pendingSelectAllKey = nil
            if applySelectTextRequest(req.key, range: req.range, snaps: { selectableSnapshots() }, unmounted: false) {
                selectionState.pendingSelectTextRequest = nil
            } else {
                selectionState.pendingSelectTextRequest = req
            }
            dirtyCommit(at: now)
        }
    }

    func finalizeSelectionAfterCommit(at now: Double) {
        lazy var snaps = selectableSnapshotsWithVirtuals()
        let keepPending = needsCommit || !scrollGlidingPaths.isEmpty || !scrollRequestsState.isEmpty
        // After the commit, a request naming no mounted element looks in the rows of virtual
        // lists that aren't mounted (`frame.rs` -> `apply_select_request` -> `select_request`).
        if let pendingAll = selectionState.pendingSelectAllKey {
            if applySelectAllRequest(pendingAll, snaps: { snaps }, unmounted: true) {
                selectionState.pendingSelectAllKey = nil
            } else if !keepPending {
                selectionState.pendingSelectAllKey = nil
            }
        } else if let pendingReq = selectionState.pendingSelectTextRequest {
            if applySelectTextRequest(pendingReq.key, range: pendingReq.range, snaps: { snaps }, unmounted: true) {
                selectionState.pendingSelectTextRequest = nil
            } else if !keepPending {
                selectionState.pendingSelectTextRequest = nil
            }
        }
        reconcileSelectionPhaseAgainstTree()
        dispatchSelectionChanges(at: now)
    }

    func computeActiveSelectionRangesByPath() -> [String: Range<Int>] {
        if selectionState.coordinator.phase.selection?.hostOwned == true {
            guard let (start, end) = virtualSelection()?.ordered() else { return [:] }
            var map: [String: Range<Int>] = [:]
            for (i, range) in hostMountedRanges(start, end) { map[flatNodes[i].path] = range }
            return map
        }
        guard selectionState.coordinator.phase.selection != nil,
              let current = selectionState.coordinator.currentRanges(in: selectableSnapshotsWithVirtuals(endsOnly: true)) else { return [:] }
        var map: [String: Range<Int>] = [:]
        map.reserveCapacity(current.ranges.count)
        for (node, range) in current.ranges {
            map[node.path] = range
        }
        return map
    }

    func emitSelectableHighlightIfNeeded(
        snap: FlatNode,
        el: El<State>,
        isExiting: Bool,
        activeSelectionRanges: [String: Range<Int>],
        textOriginX: Float,
        textOriginY: Float,
        scaleVec: Vec2,
        pxScale: Float,
        localAlpha: Float,
        shaped: ShapedText,
        marks: [SelectionMark]?,
        markClip: SIMD4<Float>,
        emitMark: (SIMD4<Float>, SIMD4<Float>) -> Void,
        emitHighlight: (SIMD4<Float>, SIMD4<Float>, Float, Float) -> Void
    ) -> SelectablePaintInk? {
        guard !isExiting,
              !el.isSecure,
              el.handlers.editLens == nil else {
            return nil
        }

        func drawnRange(_ displayed: Range<Int>) -> Range<Int> {
            shaped.elided?.selectionRange(displayed) ?? displayed
        }

        // Custom marked ranges declared via `Cx.markTexts` paint square per-line boxes (`text_marks.rs`).
        if !selectionState.lastCommittedMarkedTexts.isEmpty,
           let marks, let content = el.markableDisplayedText,
           !content.isEmpty {
            let markColor = (resolvedSelectionStyle(for: snap)?.pick(active: true).highlight
                ?? el.selectionColor ?? systemAccent().selection(dark: systemDark))
                .scaleAlpha(localAlpha)
                .simd4(srgb: srgbBlend)
            for mark in marks where mark.matches(content) {
                mark.forEachPaintRange { range in
                    let boxes = textSystem.selectionRects(
                        in: shaped, utf8Range: drawnRange(range), pixelScale: pxScale
                    )
                    for box in boxes {
                        let rect = TextBoxGeometry.pixelRect(
                            origin: SIMD2(textOriginX, textOriginY), box: box,
                            k: SIMD2(scaleVec.x, scaleVec.y), pxScale: pxScale
                        )
                        if rect.z > 0, rect.w > 0, rect.x + rect.z > markClip.x, rect.x < markClip.z,
                           rect.y + rect.w > markClip.y, rect.y < markClip.w {
                            emitMark(rect, markColor)
                        }
                    }
                }
            }
        }

        guard el.isSelectable,
              let range = activeSelectionRanges[snap.path],
              !range.isEmpty else {
            return nil
        }
        let lineRects = textSystem.selectionRects(in: shaped, utf8Range: drawnRange(range), pixelScale: pxScale)
        guard !lineRects.isEmpty else { return nil }
        let style = resolvedSelectionStyle(for: snap)
        let picked = style?.pick(active: caretWindowFocused)
        let fallbackHl = caretWindowFocused
            ? (el.selectionColor ?? systemAccent().selection(dark: systemDark))
            : (el.selectionColor ?? systemAccent().selection(dark: systemDark)).scaleAlpha(0.55)
        let hlColor = (picked?.highlight ?? fallbackHl).scaleAlpha(localAlpha).simd4(srgb: srgbBlend)
        let radiusPx = 2.0 * pxScale * scaleVec.x
        let reachPx = 40.0 * pxScale * scaleVec.x
        for r in lineRects {
            emitHighlight(TextBoxGeometry.pixelRect(
                origin: SIMD2(textOriginX, textOriginY), box: r,
                k: SIMD2(scaleVec.x, scaleVec.y), pxScale: pxScale
            ), hlColor, radiusPx, reachPx)
        }
        if let ink = picked?.ink {
            return SelectablePaintInk(ink: ink, rects: lineRects)
        }
        return nil
    }

    func laidOutRect(forIndex idx: Int, in nodes: [FlatNode]) -> MotionRect {
        guard idx >= 0 && idx < nodes.count else { return .zero }
        var totalScroll = Vec2.zero
        var cur = nodes[idx].parentIndex
        var portalBroken = nodes[idx].el.anchor != nil
        while let pIdx = cur, pIdx < nodes.count {
            if !portalBroken, !nodes[pIdx].el.layout.scrollAxes.isEmpty {
                let off = scrollOffsets[nodes[pIdx].path] ?? .zero
                totalScroll.x += off.x
                // A rebased list places mounted rows near its origin. Subtract
                // only the camera residual when projecting caret geometry.
                totalScroll.y += projectedScrollY(path: nodes[pIdx].path, offset: off)
            }
            if nodes[pIdx].el.anchor != nil {
                portalBroken = true
            }
            cur = nodes[pIdx].parentIndex
        }
        return nodes[idx].unscrolledRect.offsetBy(Vec2(-totalScroll.x, -totalScroll.y))
    }

    /// Selection highlight boxes `[x, y, w, h]` in post-scroll window points across mounted texts
    /// (`Runtime::selection_boxes` / `rects.rs:42-81`).
    func computeSelectionBoxes(in candidateNodes: [FlatNode]? = nil) -> [[Float]] {
        let ranges = computeActiveSelectionRangesByPath()
        guard !ranges.isEmpty else { return [] }
        let nodes = candidateNodes ?? flatNodes
        var boxes: [[Float]] = []
        for (j, node) in nodes.enumerated() {
            guard let range = ranges[node.path], !range.isEmpty else { continue }
            let el = node.el
            guard selectionAllowed(j), !el.isSecure, el.handlers.editLens == nil else { continue }
            guard let content = el.selectableContent, !content.displayed.isEmpty else { continue }
            let len = content.displayed.utf8.count
            let lo = max(0, min(len, range.lowerBound))
            let hi = max(lo, min(len, range.upperBound))
            guard lo < hi else { continue }

            let rect = laidOutRect(forIndex: j, in: nodes)
            let pad = textInsets(nodes[j])
            if let page = el._cold?.positionedTextPayload {
                let transform = PositionedTransform.pageBox(page, inset: pad, rect: rect, scale: Vec2(1, 1))
                page.forEachRangeBox(lo..<hi) { boxes.append(transform.rectXYWH($0)) }
                continue
            }
            let innerW = max(0, rect.width - pad.left - pad.right)
            let resolved = ElDisplayResolver.resolveText(el: el, rawText: content.source?.authored ?? content.displayed, isSecure: false,
                innerHeight: max(0, rect.height - pad.top - pad.bottom))
            let shaped = resolved.shape(using: textSystem, maxWidth: resolved.style.layoutWrapWidth(innerW, scale: pixelScale),
                                        pixelScale: pixelScale, emitGlyphs: false)
            let drawn = shaped.elided?.selectionRange(lo..<hi) ?? (lo..<hi)
            let originX = rect.left + pad.left + TextBoxGeometry.inlineOffset(align: el.textStyle.align,
                wrap: resolved.truncateFade ? .noWrap : resolved.style.wrap, shaped: shaped,
                innerWidth: innerW, pixelScale: pixelScale)
            let originY = rect.top + pad.top
            for r in textSystem.selectionRects(in: shaped, utf8Range: drawn, pixelScale: pixelScale) {
                boxes.append([originX + r.x, originY + r.y, r.z, r.w])
            }
        }
        return boxes
    }

    func resolvedNodeIndex(forPath path: String) -> Int? {
        if let idx = nodeByPath[path], idx < flatNodes.count, selectableNodeText(flatNodes[idx]) != nil {
            return idx
        }
        // Paths with the same keyed identity end in the same segment (the same unkeyed tail, or
        // the same last key), so only those need the full comparison.
        let last = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path
        func endsInLast(_ p: String) -> Bool {
            guard p.hasSuffix(last) else { return false }
            let head = p.utf8.dropLast(last.utf8.count)
            return head.isEmpty || head.last == UInt8(ascii: "/")
        }
        return flatNodes.firstIndex {
            endsInLast($0.path) && selectableNodeText($0) != nil && SelectionMath.sameKeyedPath($0.path, path)
        }
    }

    private func reconcileSelectionPhaseAgainstTree() {
        pruneTextSelection()
    }

    func handlerTextSelection() -> TextSelection? {
        guard let snapshot = handlerSelectionSnapshot() else { return nil }
        return snapshot.text ?? snapshot.document?.read()
    }

    func dispatchSelectionChanges(at now: Double) {
        syncFrozenSelection(at: now)
        guard !selectionState.isDispatchingSelectionChanges,
              selectionState.coordinator.needsWatcherCheck(commit: viewCommitCount, focusedPath: focusedPath) else { return }
        noteAccessibilityCaretChange()
        selectionState.isDispatchingSelectionChanges = true
        // `on_selection_change` is an observer: its change is DIRTY, never the user's INPUT
        // (`frame.rs` `selection_changes()`), even inside an input entry point.
        inputObserverDepth += 1
        defer {
            selectionState.isDispatchingSelectionChanges = false
            inputObserverDepth -= 1
        }

        let wasDragging = selectionState.lastDispatchedDragging
        let isDragging = selectionState.coordinator.phase.isDragging
        selectionState.lastDispatchedDragging = isDragging
        let hasMenuModal = activeModalPath.flatMap { nodeByPath[$0] }.map { isMenuModal($0) } == true
            || modalScopeState.layers.contains { currentNodeIndex($0.modalPath).map(isMenuModal) == true }
        let watchers: [(path: String, el: El<State>)]
        if hasMenuModal {
            watchers = flatNodes.indices.compactMap { i in
                let node = flatNodes[i]
                guard node.el.hasSelectionChangeHandler,
                      !selectionSubtreeExiting(i), selectionAllowed(i) else { return nil }
                return (path: node.path, el: node.el)
            }
        } else {
            // Nobody listens and nobody heard a selection: nothing to tell.
            if layoutObservers.selectionChanges.isEmpty && selectionState.coordinator.heardByPath.isEmpty { return }
            watchers = layoutObservers.selectionChanges.map { i in (path: flatNodes[i].path, el: flatNodes[i].el) }
        }
        if watchers.isEmpty && selectionState.coordinator.heardByPath.isEmpty { return }
        let changeStage = FrameStageEmitter.begin(.input)
        defer { changeStage.end() }
        var selectedPaths = Set(computeActiveSelectionRangesByPath().keys)
        if let (a, b) = activeHostEndpoints(), a != b { selectedPaths.insert(a.listPath) }
        if let active = selectionState.coordinator.phase.selection, active.far != nil || active.anchor != active.focus,
           let anchor = selectionHolderEnd(), let focus = focusHolderEnd(anchor) {
            for end in [anchor, focus] {
                if let list = end.listIdx { selectedPaths.insert(flatNodes[list].path) }
            }
        }
        let changes = selectionState.coordinator.collectSelectionChanges(
            elements: watchers, selectedPaths: selectedPaths, released: wasDragging && !isDragging,
            selection: handlerSelectionSnapshot
        )
        for (path, change) in changes {
            guard let idx = nodeByPath[path], idx < flatNodes.count else { continue }
            var tx = makeTx(at: now, source: idx)
            if flatNodes[idx].el.invokeSelectionChange(state: &turnState, change: change, tx: &tx) {
                applyTx(tx, at: now)
                dirtyCommit(at: now)
            }
        }
    }

    private func safeParentNode(of node: FlatNode) -> FlatNode? {
        if let p = node.parentIndex, flatNodes.indices.contains(p),
           node.path.hasPrefix(flatNodes[p].path + "/") {
            return flatNodes[p]
        }
        if let slash = node.path.lastIndex(of: "/"),
           let pIdx = nodeByPath[String(node.path[..<slash])],
           flatNodes.indices.contains(pIdx) {
            return flatNodes[pIdx]
        }
        return nil
    }

    func resolvedSelectionStyle(for node: FlatNode) -> SelectionStyle? {
        var cur: FlatNode? = node
        while let n = cur {
            if let style = n.el.resolvedSelectionStyle {
                return style
            }
            cur = safeParentNode(of: n)
        }
        return nil
    }

    func groupPointTarget(
        groupPath: String,
        anchorOrder: VirtualTreeOrder?,
        snaps: [SelectableNodeSnapshot],
        at pos: Vec2,
        preferLayoutRects: Bool = false
    ) -> (idx: Int, offset: Int)? {
        var boxes: [SelectableBandBox] = []
        for (idx, snap) in snaps.enumerated() where snap.isSelectable && !snap.text.isEmpty {
            guard SelectAllResolver.groupPath(forNodeAt: idx, in: snaps) == groupPath else { continue }
            let rawRect = preferLayoutRects
                ? flatNodes[idx].targetRect
                : (presentedRectByPath[snap.path] ?? flatNodes[idx].targetRect)
            // Match the coordinate space of the selected text. The initial
            // clip predates sticky displacement, animated ancestors and
            // retained scrolling, and may be empty for a fully pinned cell.
            let clip = preferLayoutRects
                ? flatNodes[idx].clipRect
                : (hitGeometryByPath[snap.path]?.clipRect ?? flatNodes[idx].clipRect)
            let shown = intersectRects(clip, rawRect)
            if shown.width > 0 && shown.height > 0 {
                boxes.append(SelectableBandBox(idx: idx, rect: shown))
            }
        }
        guard !boxes.isEmpty else { return nil }
        boxes.sort { ($0.rect.top, $0.idx) < ($1.rect.top, $1.idx) }

        var bands: [SelectableBand] = []
        for (k, entry) in boxes.enumerated() {
            if let last = bands.last, last.bottom - entry.rect.top > 1.0 / 64.0 + 0.0001 {
                bands[bands.count - 1].bottom = max(last.bottom, entry.rect.bottom)
                bands[bands.count - 1].range = last.range.lowerBound..<(k + 1)
            } else {
                bands.append(SelectableBand(top: entry.rect.top, bottom: entry.rect.bottom, range: k..<(k + 1)))
            }
        }

        func distX(_ rect: MotionRect, _ x: Float) -> Float {
            max(0, max(rect.left - x, x - rect.right))
        }

        let anchor = anchorOrder == nil ? nil : (selectionState.armedForDrift.flatMap { nodeByPath[$0.start.path] }
            ?? selectionHolderEnd()?.mountedIdx)
        func rank(_ item: SelectableBandBox) -> (Int, Float, Float, Int) {
            let rect = item.rect
            let inside = pos.x >= rect.left && pos.x < rect.right && pos.y >= rect.top && pos.y < rect.bottom
            let dy = max(0, max(rect.top - pos.y, pos.y - rect.bottom))
            return (inside ? 0 : 1, distX(rect, pos.x), dy, item.idx == anchor ? 0 : 1)
        }
        var best: SelectableBandBox?
        for band in bands where pos.y >= band.top && pos.y < band.bottom {
            for candidate in boxes[band.range] where best == nil || rank(candidate) < rank(best!) { best = candidate }
        }
        if let best {
            return (best.idx, selectableHitOffset(node: flatNodes[best.idx], windowPos: pos, preferLayoutRects: preferLayoutRects))
        }
        let above = bands.last(where: { $0.bottom <= pos.y })
        let below = bands.first(where: { $0.top > pos.y })
        if let below {
            let minBelowIdx = boxes[below.range].map(\.idx).min()!
            let preferBelow = anchorOrder.map { selectionTreeOrder(mountedIdx: minBelowIdx) <= $0 }
                ?? above.map { pos.y - $0.bottom > below.top - pos.y } ?? true
            if above == nil || preferBelow {
                return (minBelowIdx, 0)
            }
        }
        if let above {
            let maxAboveIdx = boxes[above.range].map(\.idx).max()!
            let len = (selectableNodeText(flatNodes[maxAboveIdx]) ?? "").utf8.count
            return (maxAboveIdx, len)
        }
        return nil
    }

    // MARK: - Drag Edge Auto-Scroll (`crates/rune/src/runtime/selection/edge_scroll.rs`)

    private typealias SelectionEdgeInfo = SelectionEdgeScrollState.Target

    var hasActiveSelectableEdgeScroll: Bool {
        selectionState.edgeScroll.isRunning
    }

    func nextSelectableEdgeScrollWakeDeadline(after now: Double) -> Double? {
        switch selectionState.edgeScroll {
        case .running(_, _, _, let due, _):
            return max(now, due)
        case .laying(let next, _, _, _, _):
            return next != nil ? now : nil
        case .idle, .atEnd:
            return nil
        }
    }

    private func selectableEdgeAt(_ pos: Vec2, holder: SelectionEndRef? = nil) -> SelectionEdgeInfo? {
        let drag = selectionState.coordinator.handleDrag
        let anchor: Int?
        switch drag {
        case .idle:
            guard selectionState.isDraggingSelection, selectionState.coordinator.phase.isDragging else { return nil }
            anchor = selectionHolderNode(holder)
        case .selectable: anchor = selectionHolderNode(holder)
        case let .field(path, _, _, _): anchor = liveNode(path)
        case let .host(group, _): anchor = liveNode(group)
        }
        guard let anchor else { return nil }

        func viewportIndex(_ horizontal: Bool) -> Int? {
            let axis: ScrollAxes = horizontal ? .horizontal : .vertical
            var current: Int? = anchor
            while let i = current, flatNodes.indices.contains(i) {
                if flatNodes[i].el.layout.scrollAxes.contains(axis) { return i }
                current = flatNodes[i].parentIndex
            }
            if case let .host(group, _) = drag {
                for (path, list) in virtualLists {
                    guard let node = liveNode(path), selectionGroupPath(atOrAbove: node) == group,
                          let i = liveNode(list.scrollPath), flatNodes[i].el.layout.scrollAxes.contains(axis) else { continue }
                    return i
                }
            }
            return nil
        }
        func edge(_ horizontal: Bool) -> SelectionEdgeInfo? {
            guard let i = viewportIndex(horizontal) else { return nil }
            let node = flatNodes[i], path = node.path
            let view = SelectionEdgeView(path: path, horizontal: horizontal)
            let maximum = preciseScrollMax(path: path)[view.axis]
            let offset = preciseScrollOffset(path: path)[view.axis]
            let raw = presentedRectByPath[path] ?? node.targetRect
            let clip = hitGeometryByPath[path]?.parentScreenClip ?? node.clipRect
            let handle = !horizontal && drag.position != nil
            let h = handle ? max(0, viewport.y - keyboardInset() / max(0.001, zoom())) : viewport.y
            let shown = intersectRects(intersectRects(clip, raw), .fromXYWH(0, 0, viewport.x, h))
            let lo = horizontal ? shown.left : shown.top
            let hi = horizontal ? shown.right : shown.bottom
            let at = horizontal ? pos.x : pos.y
            let margin = handle ? max(1, min(24, (hi - lo) * 0.2)) : 1
            guard hi - lo > 2 * margin else { return nil }
            let toward: Float
            if at >= hi - margin {
                toward = min(4000, 10 * max(8, at - (hi - margin)))
            } else if at <= lo + margin {
                toward = -min(4000, 10 * max(8, lo + margin - at))
            } else { return nil }
            let speed = horizontal && node.flow == .rtl ? -toward : toward
            return SelectionEdgeInfo(key: view, speed: speed, room: max(0, speed > 0 ? maximum - offset : offset),
                                     offset: offset, maximum: maximum)
        }
        let vertical = edge(false)
        if vertical?.moving == true { return vertical }
        let horizontal = edge(true)
        if horizontal?.moving == true { return horizontal }
        return vertical ?? horizontal
    }

    private func updateSelectableEdgeScrollOnMove(pos: Vec2, holder: SelectionEndRef, at now: Double) {
        guard selectionState.isDraggingSelection else { selectionState.edgeScroll.stop(); return }
        _ = driveSelectionEdge(.moved(now, [selectableEdgeAt(pos, holder: holder)]), at: now)
    }

    func moveSelectionHandleEdge(_ point: Vec2) {
        _ = driveSelectionEdge(.moved(currentTime, [selectableEdgeAt(point)]), at: currentTime)
    }

    @discardableResult
    func stepSelectableEdgeScroll(at now: Double) -> Bool {
        guard let attempt = selectionState.edgeScroll.attempt else { return false }
        let edge = selectableEdgeAt(selectionState.coordinator.handleDrag.position ?? pointerPosition)
        return driveSelectionEdge(.due(attempt, now, [edge]), at: now)
    }

    private func driveSelectionEdge(_ event: SelectionEdgeScrollState.Event, at now: Double) -> Bool {
        var sequence = selectionState.edgeScrollSeq
        let effects = selectionState.edgeScroll.step(event, policy: .selection, sequence: &sequence)
        selectionState.edgeScrollSeq = sequence
        var changed = false
        for effect in effects {
            switch effect {
            case .wakeAt:
                // nextSelectableEdgeScrollWakeDeadline exposes the active
                // attempt to the host and cancels it immediately on release.
                break
            case .follow:
                changed = extendSelectableAfterEdgeStep(at: now) || changed
            case let .scroll(_, view, by):
                let before = preciseScrollOffset(path: view.path)[view.axis]
                guard moveHeldScroll(path: view.path, axis: view.axis, by: by) else { continue }
                let coordinator = selectionState.coordinator
                if coordinator.handleDrag.isHost {
                    let after = preciseScrollOffset(path: view.path)[view.axis]
                    coordinator.edgeScrollRevision &+= 1
                    if view.horizontal { coordinator.edgeScrollDelta.x += Float(after - before) }
                    else { coordinator.edgeScrollDelta.y += Float(after - before) }
                }
                scrollRequestsState.stepCancel()
                requestInstantGeometryCommit()
                dirtyCommit(at: now, external: false)
                changed = true
            }
        }
        return changed
    }

    private func extendSelectableAfterEdgeStep(at now: Double) -> Bool {
        if selectionState.coordinator.handleDrag.isHost { return false }
        if selectionState.coordinator.handleDrag.position != nil { return dragTouchHandleView(at: now) }
        let before = selectionState.coordinator.phase.selection.map {
            ($0.anchor, $0.focus, $0.far?.path)
        }
        let prevNeedsCommit = needsCommit
        let prevWhy = commitWhyPending
        _ = handleSelectablePointerMove(to: pointerPosition, mods: .none, at: now, preferLayoutRects: true)
        let after = selectionState.coordinator.phase.selection.map {
            ($0.anchor, $0.focus, $0.far?.path)
        }
        let changed: Bool
        switch (before, after) {
        case (nil, nil): changed = false
        case let (.some(b), .some(a)): changed = b.0 != a.0 || b.1 != a.1 || b.2 != a.2
        default: changed = true
        }
        if !changed {
            needsCommit = prevNeedsCommit
            commitWhyPending = prevWhy
        }
        return changed
    }

    @discardableResult
    func laidSelectableEdgeScroll(at now: Double) -> Bool {
        let changed = driveSelectionEdge(.laid, at: now)
        if case .atEnd(let rest) = selectionState.edgeScroll, let end = rest[0],
           preciseScrollMax(path: end.key.path)[end.key.axis] != end.maximum {
            let edge = selectableEdgeAt(selectionState.coordinator.handleDrag.position ?? pointerPosition)
            return driveSelectionEdge(.extent(now, [edge]), at: now) || changed
        }
        return changed
    }

    /// Defer comparison until the new view has committed. A key can remove its
    /// own editor, so reading through the old binding after the callback is unsafe.
    func runFieldKey(_ handler: (inout State, KeyEvent, inout Tx) -> Bool,
                     event: KeyEvent, node: FlatNode, tx: inout Tx) -> Bool {
        let handlers = node.el.handlers
        let snapshot: TextEdit.CaretFollowCheck?
        if !selectionState.pendingFollowCaret, !pendingCaretFollow, selectionState.inputKeyCheck == nil,
           let edit = handlers.activeEditLens(in: state) {
            snapshot = TextEdit.CaretFollowCheck(path: node.path, edit: edit.get(state))
        } else {
            snapshot = nil
        }
        let handled = invokeInputHandler(&tx, onFailure: true) { state, tx in
            handlers.withEditOverrides(in: &state) { handler(&$0, event, &tx) }
        }
        guard Tx.took(handled, &tx) else { return false }
        if !tx.liveOnlyRequested, !tx.discardedForPanic, let snapshot {
            selectionState.inputKeyCheck = snapshot
        }
        caretBlinkMachine.activity()
        return true
    }

    func resolveFieldKeyFollow() {
        guard let check = selectionState.inputKeyCheck else { return }
        selectionState.inputKeyCheck = nil
        guard !pendingCaretFollow, let path = focusedPath, HistoryText.sameBytes(path, check.path),
              let field = focusedInputElement(at: path),
              let edit = field.handlers.activeEditLens(in: state) else { return }
        pendingCaretFollow = check.changed(edit.get(state))
    }

    /// Scrolls the focused `TextEdit` field's nearest ancestor scroll viewport on each axis just far
    /// enough to reveal the caret line, respecting the viewport's `El.scrollMargin` (`caret.rs:58-90`).
    /// Editing one pane must leave sibling sticky headers and reveals
    /// intact. An anchored subtree has its own scroll coordinate space.
    func dropCaretScrollHolds() {
        guard !scrollRequestsState.isEmpty else { return }
        var target = caretBrowsePosition.flatMap { currentNodeIndex($0.path) }
        if target == nil, let path = focusedPath { target = currentNodeIndex(path) }
        if target == nil, let anchor = selectionHolderEnd() { target = focusHolderEnd(anchor)?.mountedIdx }
        if var i = target {
            while flatNodes.indices.contains(i), flatNodes[i].el.anchor == nil,
                  let parent = flatNodes[i].ancestorIndex {
                if !flatNodes[parent].el.layout.scrollAxes.isEmpty {
                    scrollRequestsState.stepCancel(viewport: flatNodes[parent].path)
                }
                i = parent
            }
        } else if let path = focusedPath, virtualInputs[path] != nil {
            for (listPath, list) in virtualLists where path == listPath || path.hasPrefix(listPath + "/") {
                scrollRequestsState.stepCancel(viewport: list.scrollPath)
            }
        }
    }

    func followCaretIfNeeded() {
        if focusedInputNodeIndex() == nil,
           let anchor = selectionHolderEnd(), let focus = focusHolderEnd(anchor),
           let i = focus.mountedIdx, let active = selectionState.coordinator.phase.selection {
            let n = flatNodes[i]
            let laid = laidOutRect(forIndex: i, in: flatNodes)
            let c = browseFlow(i).caret(active.focus, affinity: selectionState.caretAffinity,
                                        using: textSystem, pixelScale: pixelScale)
            revealCaretLine(node: n, caretWin: [c.x + laid.left - n.unscrolledRect.left,
                c.y + laid.top - n.unscrolledRect.top, max(1.5, c.z), max(1, c.w)])
            return
        }
        guard let fp = focusedPath, let i = currentNodeIndex(fp),
              let editLens = flatNodes[i].el.handlers.activeEditLens(in: state) else { return }
        let node = flatNodes[i]
        let edit = node.el.withEditDisplayOverrides(editLens.get(state))
        let rect = laidOutRect(forIndex: i, in: flatNodes)
        let pad = textInsets(node)
        let innerW = max(0, rect.width - pad.left - pad.right)
        let (shaped, byteOff) = inputCaretLayout(node, edit: edit, innerWidth: innerW)
        let cRect = textSystem.caretRect(in: shaped, utf8Offset: byteOff, upstream: edit.caretAffinity == .upstream, pixelScale: pixelScale)
        let lineH = cRect.w > 0 ? cRect.w : shaped.lineHeight
        let singleX: Float = edit.multiline
            ? 0
            : computeSingleLineScroll(
                path: node.path,
                edit: edit,
                shaped: shaped,
                isFocused: true,
                showingPlaceholder: false,
                innerWidthPt: innerW,
                pixelScale: pixelScale
            )
        let caretWin: [Float] = [
            rect.left + pad.left - singleX + cRect.x,
            rect.top + pad.top + cRect.y,
            max(1.5, cRect.z),
            lineH
        ]
        revealCaretLine(node: node, caretWin: caretWin)
    }

    private func revealCaretLine(node: FlatNode, caretWin: [Float]) {
        var caret = caretWin
        for horizontal in [false, true] {
            var parent = node.el.anchor == nil ? node.parentIndex : nil
            while let i = parent, flatNodes.indices.contains(i) {
                let viewport = flatNodes[i]
                parent = viewport.el.anchor == nil ? viewport.parentIndex : nil
                guard viewport.el.layout.scrollAxes.contains(horizontal ? .horizontal : .vertical) else { continue }
                let rect = laidOutRect(forIndex: i, in: flatNodes)
                let band = horizontal
                    ? (inset: 0.0, height: Double(rect.width))
                    : visibleViewportBand(start: Double(rect.top), height: Double(rect.height))
                let start = Double(horizontal ? rect.left : rect.top) + band.inset
                let axis = horizontal ? 0 : 1
                let at = Double(caret[axis]) - start
                let length = Double(caret[axis + 2])
                let margin = Double(viewport.el.scrollMarginPts)
                let delta = ScrollEdgeMath.reveal(offset: 0, top: at, height: length,
                                                  viewport: band.height, margin: margin)
                guard abs(delta) > 1e-6 else { continue }
                let path = viewport.path
                let rtl = horizontal && viewport.flow == .rtl
                let before = preciseScrollOffset(path: path)[axis]
                let limit = preciseScrollMax(path: path)[axis]
                let raw = min(limit, max(0, before + (rtl ? -delta : delta)))
                guard abs(raw - before) > 1e-6 else { continue }

                // Keep the active end in the unobstructed band. Mirroring
                // the span around its right edge preserves RTL snap bounds.
                let target = snapReveal(path: path, horizontal: horizontal, raw: raw,
                                        start: before + (rtl ? band.height - at - length : at),
                                        size: length, viewport: band.height, margin: margin, estimated: false)
                let landed = horizontal ? Float(target) : setPreciseScrollY(target, path: path)
                applyScrollOffsetRequest(path: path, x: horizontal ? landed : nil, y: horizontal ? nil : landed,
                                         glide: nil, cut: true, animNow: currentTime, holdHover: false)
                let moved = preciseScrollOffset(path: path)[axis] - before
                guard abs(moved) > 1e-6 else { continue }
                noteScrollSource(.programmatic, path: path)
                // A child viewport may land at its edge before the caret is
                // visible. Each ancestor sees the new position, once only.
                caret[axis] += Float(rtl ? moved : -moved)
            }
        }
    }
}
