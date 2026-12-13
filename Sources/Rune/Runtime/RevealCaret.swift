import RuneMotion

extension Runtime {
    /// The caret following the last visible unit of text, in window points.
    /// A container prefers its word-revealing text over unrelated labels.
    /// Hidden secure subtrees and outgoing nodes never contribute geometry.
    public func revealCaret(_ key: String) -> [Float]? {
        guard let root = liveTextQueryRoot(key) else { return nil }
        return revealCaret(in: root)
    }

    internal func revealCaret(in root: Int) -> [Float]? {
        guard !subtreeExiting(root), !isInSecureTextQuerySubtree(root) else { return nil }
        typealias Candidate = (index: Int, byte: Int)
        var first: Candidate?
        var lastVisible: Candidate?
        var firstRevealing: Candidate?
        var lastVisibleRevealing: Candidate?
        var index = root
        while index < flatNodes.count,
              index == root || (flatNodes[index].parentIndex ?? -1) >= root {
            let node = flatNodes[index]
            if index > root && (subtreeExiting(index) || isSecureTextQueryNode(index)) {
                let skip = index
                repeat { index += 1 }
                while index < flatNodes.count && (flatNodes[index].parentIndex ?? -1) >= skip
                continue
            }
            if let content = node.el._cold?.positionedTextPayload?.text ?? nodeTextLayouts[node.nodeId]?.box.authText {
                let offset: Int
                let visible: Bool
                if node.el.advanceInRun == nil,
                   let fade = wordRevealStore.phases[node.nodeId]?.fade,
                   let cutoff = fade.visibleCutoff(now: scene.store.nodeTime(node.nodeId)) {
                    var cut = min(cutoff, content.utf8.count)
                    let bytes = content.utf8
                    while cut > 0, cut < bytes.count,
                          bytes[bytes.index(bytes.startIndex, offsetBy: cut)] & 0xc0 == 0x80 {
                        cut -= 1
                    }
                    var prefix = String(decoding: bytes.prefix(cut), as: UTF8.self)[...]
                    while prefix.last?.isWhitespace == true { prefix.removeLast() }
                    offset = prefix.utf8.count
                    visible = offset > 0
                } else {
                    offset = content.utf8.count
                    visible = content.contains { !$0.isWhitespace }
                }
                let hit: Candidate = (index, offset)
                if first == nil { first = hit }
                if visible { lastVisible = hit }
                if (node.el.elRevealWordFade ?? -1) >= 0 {
                    if firstRevealing == nil { firstRevealing = hit }
                    if visible { lastVisibleRevealing = hit }
                }
            }
            index += 1
        }
        guard let hit = lastVisibleRevealing ?? firstRevealing ?? lastVisible ?? first else { return nil }
        return textQueryCaret(at: hit.index, byte: hit.byte)
    }

    private func isSecureTextQueryNode(_ index: Int) -> Bool {
        let el = flatNodes[index].el
        return el.isSecure || el.inheritsSecureText || el.handlers.activeEditLens(in: state)?.get(state).isSecure == true
    }

    internal func liveTextQueryRoot(_ key: String) -> Int? {
        guard !key.isEmpty,
              let root = flatNodes.indices.first(where: { index in
                  let node = flatNodes[index]
                  return selectsElementSelector(key, path: node.path, key: node.key) && !subtreeExiting(index)
              }) else { return nil }
        return isInSecureTextQuerySubtree(root) ? nil : root
    }

    internal func isInSecureTextQuerySubtree(_ root: Int) -> Bool {
        var cursor: Int? = root
        while let index = cursor {
            if isSecureTextQueryNode(index) { return true }
            cursor = flatNodes[index].parentIndex
        }
        return false
    }

    private func textQueryCaret(at index: Int, byte: Int) -> [Float]? {
        let node = flatNodes[index]
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let sx = max(1e-4, presentedScales[node.path]?.x ?? node.inheritedScale)
        let sy = max(1e-4, presentedScales[node.path]?.y ?? node.inheritedScale)
        let width = node.el.caretStyleValue.width
        let inset = textInsets(node)
        if let positioned = node.el._cold?.positionedTextPayload {
            let tf = PositionedTransform.pageBox(positioned, inset: inset, rect: rect, scale: Vec2(sx, sy))
            guard let caret = positioned.caret(at: min(byte, positioned.len)) else { return nil }
            return [tf.ox + tf.sx * caret[0], tf.oy + tf.sy * caret[1], width, max(1, caret[3] * tf.sy)]
        }
        guard let record = nodeTextLayouts[node.nodeId] else { return nil }
        let shaped = record.box.shaped
        let drawnByte = shaped.elided?.drawnOffset(forContent: byte, end: false) ?? byte
        let caret = textSystem.caretRect(in: shaped, utf8Offset: drawnByte, upstream: byte > 0, pixelScale: pixelScale)
        let shift = record.isInput ? inputScroll[node.path] ?? 0 : 0
        let height = caret.w > 0 ? caret.w : record.box.style.resolvedLineHeight
        return [rect.left + (inset.left + caret.x - shift) * sx,
                rect.top + (inset.top + caret.y) * sy, width, height * sy]
    }
}
