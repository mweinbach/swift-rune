import RuneMotion

/// A focused link outlives a layout pass. Keep only the owner identity and
/// last observer so unmounting a virtual row can still deliver one leave.
final class ReportedLinkFocus<State> {
    typealias Callback = (inout State, String?, [Float]?, inout Tx) -> Void
    let path: String
    let nodeID: NodeId
    let index: Int
    let id: String
    var callback: Callback
    var local: Bool

    init(_ node: Runtime<State>.FlatNode, index: Int, id: String, local: Bool, callback: @escaping Callback) {
        path = node.path
        nodeID = node.nodeId
        self.index = index
        self.id = id
        self.local = local
        self.callback = callback
    }
}

extension Runtime {
    /// Newly mounted labels have no drawn line boxes when focus is
    /// reconciled. In that case, use the committed layout in window space.
    private func firstLayoutLinkRect(_ i: Int, _ k: Int) -> [Float]? {
        let node = flatNodes[i]
        let rect = laidOutRect(forIndex: i, in: flatNodes)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let inset = textInsets(node)
        let link = node.el.textLinks[k]
        if let page = node.el._cold?.positionedTextPayload {
            let transform = PositionedTransform.pageBox(page, inset: inset, rect: rect, scale: Vec2(1, 1))
            var boxes: [String: [TextLinkBox]] = [:]
            recordPositionedLinks(page, node: node, inset: inset, transform: transform,
                                  clip: SIMD4(rect.left, rect.top, rect.right, rect.bottom), px: pixelScale,
                                  links: &boxes, recordHit: { _, _, _ in })
            guard let first = boxes[node.path]?.first(where: { $0.linkIndex == k })?.windowRects.first else { return nil }
            return [first.x, first.y, first.z, first.w]
        }
        guard let text = node.el.liveText?.get() ?? node.el.plainText ?? node.el.richSpans?.map(\.text).joined()
        else { return nil }
        let innerWidth = max(0, rect.width - inset.left - inset.right)
        let content = ElDisplayResolver.resolveText(el: node.el, rawText: text, isSecure: false,
            innerHeight: max(0, rect.height - inset.top - inset.bottom))
        let shaped = nodeTextLayouts[node.nodeId]?.box.shaped ?? content.shape(
            using: textSystem, maxWidth: content.style.layoutWrapWidth(innerWidth, scale: pixelScale),
            pixelScale: pixelScale, emitGlyphs: false, bypassCache: false)
        var range = node.el.staticTextProjection(text)?.displayedRange(forSourceUTF8Range: link.byteRange)
            ?? link.byteRange
        let length = content.displayedText.utf8.count
        guard range.lowerBound >= 0, range.lowerBound < length else { return nil }
        range = range.lowerBound..<min(range.upperBound, length)
        if let cut = shaped.elided {
            range = cut.mark(range.lowerBound, range.upperBound, isLink: true)
        }
        guard !range.isEmpty, let line = textSystem.selectionRects(in: shaped, utf8Range: range, pixelScale: pixelScale)
            .first(where: { $0.z > 0 && $0.w > 0 }) else { return nil }
        let x = TextBoxGeometry.inlineOffset(align: node.el.textStyle.align,
            wrap: content.truncateFade ? .noWrap : content.style.wrap, shaped: shaped,
            innerWidth: innerWidth, textScale: 1, pixelScale: pixelScale)
        return [rect.x + inset.left + x + line.x, rect.y + inset.top + line.y, line.z, line.w]
    }

    /// Entering a different label leaves the old one first. Moving within
    /// one label is a single transition, even if both IDs are identical.
    func notifyLinkFocus(at now: Double, previousNodes: [FlatNode]? = nil, why: UInt16 = CommitWhy.input) {
        let old = sync2921.reportedLinkFocus
        var next: ReportedLinkFocus<State>?
        var rect: [Float]?
        if let k = focusedLinkIndex, let path = focusedPath, let i = currentNodeIndex(path),
           let handler = flatNodes[i].el.handlers.onLinkFocus, flatNodes[i].el.textLinks.indices.contains(k),
           hasActiveTextLinks(flatNodes[i].el), !flatNodes[i].effectiveInert, !flatNodes[i].isHidden,
           !subtreeExiting(i), !isNodeDisabled(i), !elementIsSecure(path), keyLayerAllows(i) {
            let node = flatNodes[i]
            let id = node.el.textLinks[k].id
            let local = isNodeLocalOnly(i)
            if let old, old.path == path, old.nodeID == node.nodeId, old.index == k,
               old.id.utf8.elementsEqual(id.utf8) {
                old.callback = handler
                old.local = local
                return
            }
            next = ReportedLinkFocus(node, index: k, id: id, local: local, callback: handler)
            if previousNodes == nil || previousNodes?.contains(where: { previous in
                previous.nodeId == node.nodeId && previous.targetRect == node.targetRect
                    && previous.el.textLinks.indices.contains(k) && previous.el.textLinks[k] == node.el.textLinks[k]
            }) == true {
                rect = firstLinkLineRect(atPath: path, linkIndex: k)
            }
            if rect == nil { rect = firstLayoutLinkRect(i, k) }
        }
        guard old != nil || next != nil else { return }
        sync2921.reportedLinkFocus = next
        var merged: Tx?
        var dirty = false
        func invoke(_ target: ReportedLinkFocus<State>, entering: Bool) -> Bool {
            var tx = makeTx(at: now, sourcePath: target.path)
            captureFocus(in: &tx, path: focusedPath, linkIndex: focusedLinkIndex)
            tx.linkRectValue = nil
            let timer = beginInteraction("on_link_focus", 1, target.path)
            invokeInputHandler(&tx, element: target.path) { state, tx in
                target.callback(&state, entering ? target.id : nil, entering ? rect : nil, &tx)
            }
            endInteraction(timer)
            guard !interceptPanicTx(tx, at: now) else { return false }
            if target.local { tx.localOnlyRequested = true }
            if !tx.liveOnlyRequested { dirty = true }
            if sharedStateLink != nil {
                sharedMutation(tx)?.finish(changed: !tx.liveOnlyRequested || tx.isForceCommitRequested,
                                           staysLocal: tx.staysLocal)
            }
            if merged == nil { merged = tx } else { merged?.merge(tx) }
            return true
        }
        if let old, old.path != next?.path {
            if let i = currentNodeIndex(old.path), !subtreeExiting(i),
               let handler = flatNodes[i].el.handlers.onLinkFocus {
                old.callback = handler
                old.local = isNodeLocalOnly(i)
            }
            guard invoke(old, entering: false) else { return }
        }
        if let next, !invoke(next, entering: true) { return }
        if var merged {
            merged.liveOnlyRequested = !dirty
            applyTx(merged, at: now, markDirtyIfNotLiveOnly: dirty, liveOnlyLabel: "onLinkFocus", why: why)
        }
    }
}
