import RuneMotion

/// Editor links use model byte offsets. Their presentation follows the
/// same replacement projection, line gaps, scroll and turns as the caret.
struct FieldLink {
    let index: Int
    let link: TextLink
}

extension Runtime {
    private func fieldLinkEdit(_ node: FlatNode) -> TextEdit? {
        guard !node.effectiveInert, !node.isHidden, !node.el.isSecure,
              !isNodeDisabled(node.index), !subtreeExiting(node.index),
              let source = node.el.handlers.activeEditLens(in: state) else { return nil }
        let edit = source.get(state)
        guard !edit.isSecure, edit.preedit == nil,
              !node.el.textLinks.isEmpty || !edit.richMarks.isEmpty else { return nil }
        return edit
    }

    /// An explicit link wins at a shared byte. Rich marks only consume
    /// indices when they represent links, independent of other formatting.
    private func fieldLink(_ node: FlatNode, in edit: TextEdit, accepting: (Int, Range<Int>) -> Bool) -> FieldLink? {
        let bound = 0..<edit.text.utf8.count
        for (k, link) in node.el.textLinks.enumerated() {
            let bytes = link.byteRange.clamped(to: bound)
            if !bytes.isEmpty && accepting(k, bytes) { return FieldLink(index: k, link: link) }
        }
        var k = node.el.textLinks.count
        for mark in edit.richMarks {
            guard case .link(let url) = mark.mark, mark.start < mark.end else { continue }
            let bytes = (mark.start..<mark.end).clamped(to: bound)
            if !bytes.isEmpty && accepting(k, bytes) {
                return FieldLink(index: k, link: TextLink(bytes, id: url))
            }
            k += 1
        }
        return nil
    }

    func fieldLink(_ node: FlatNode, at point: Vec2) -> FieldLink? {
        guard let edit = fieldLinkEdit(node), point.x.isFinite, point.y.isFinite else { return nil }
        if let hit = hitGeometryByPath[node.path], !hit.contains(point) { return nil }
        let result = inputHit(node: node, windowPos: point, edit: edit, glyph: true)
        guard let byte = result.glyph else { return nil }
        return fieldLink(node, in: edit) { _, range in range.contains(byte) }
    }

    func fieldLinkBoxes(_ node: FlatNode, linkIndex: Int) -> [MotionRect] {
        guard var edit = fieldLinkEdit(node),
              let target = fieldLink(node, in: edit, accepting: { k, _ in k == linkIndex }) else { return [] }
        node.el.applyEditDisplayOverrides(to: &edit)
        let bytes = target.link.byteRange.clamped(to: 0..<edit.text.utf8.count)
        let (start, end) = edit.displaySelectionRange(bytes.lowerBound, bytes.upperBound)
        guard start < end else { return [] }
        let (layout, _) = fieldSelectionLayout(node.index, edit: edit)
        return layout.rangeBoxes(start..<end, using: textSystem)
    }

    /// Field caret capture remains active. A drag, replacement handler or
    /// changed target invalidates the link click independently of selection.
    func captureFieldLink(_ node: FlatNode, at point: Vec2, button: PointerButton,
                          mods: Mods, clicks: Int) -> Bool {
        guard !mods.shift, clicks == 1, node.el.hasEditLens,
              button == .secondary ? resolveOnLinkSecondary(from: node.index) != nil : node.el.handlers.onLink != nil,
              let target = fieldLink(node, at: point) else { return false }
        pressedLink = TextLinkTarget(path: node.path, key: node.key, linkIndex: target.index,
                                     button: button, fieldID: target.link.id)
        return true
    }

    /// Returns the hit line for hover, or the first line for activation.
    /// Measured boxes remain in local window coordinates until this step.
    func drawnLinkRect(atPath path: String, linkIndex: Int, point: Vec2?) -> [Float]? {
        guard let i = currentNodeIndex(path) else { return nil }
        let turn = hitGeometryByPath[path]?.turn
        let local = point.map { turn?.unturn($0) ?? $0 }
        let box: MotionRect?
        if flatNodes[i].el.hasEditLens {
            let rects = fieldLinkBoxes(flatNodes[i], linkIndex: linkIndex)
            box = local.flatMap { p in rects.first { halfOpenContains($0, p) } } ?? rects.first
        } else {
            guard let label = linkBoxesByPath[path]?.first(where: { $0.linkIndex == linkIndex }) else { return nil }
            let rect = local.flatMap { p in
                label.windowRects.first { r in
                    r.x <= p.x && p.x < r.x + r.z && r.y <= p.y && p.y < r.y + r.w
                }
            } ?? label.windowRects.first
            box = rect.map { MotionRect.fromXYWH($0.x, $0.y, $0.z, $0.w) }
        }
        guard let box else { return nil }
        let rect = turn?.bbox(box) ?? box
        guard rect.left.isFinite, rect.top.isFinite, rect.width > 0, rect.height > 0 else { return nil }
        return [rect.left, rect.top, rect.width, rect.height]
    }
}
