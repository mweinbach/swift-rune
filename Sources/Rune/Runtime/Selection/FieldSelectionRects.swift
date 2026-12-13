import RuneMotion

/// A focused field is the only possible owner. Keep its identity with
/// its boxes so parent selectors and keyed suffixes share one layout.
struct FieldSelectionGeometry {
    var path = ""
    var boxes: [[Float]] = []

    static func matches(_ path: String, key: String) -> Bool {
        guard !key.isEmpty else { return false }
        if matchesAuthoredKey(path, key) || selectsElementSelector(key, path: path, key: nil) { return true }
        return VirtualRowKeyEncoding.components(path, omittingEmpty: true).contains { part in
            // Swift positional children and portable index or portal
            // segments are not user keys. An authored "@1" still names 1.
            if part.utf8.first != 0x40 {
                guard !part.utf8.allSatisfy({ (48...57).contains($0) }),
                      let name = InteractionNames.decodeKeySegment(part) else { return false }
                return matchesAuthoredKey(name, key)
            }
            let name = part.dropFirst()
            return name.utf8.elementsEqual(key.utf8)
                || (name.contains("~") && matchesAuthoredKey(VirtualRowKeyEncoding.authoredComponent(name), key))
        }
    }

    func read(_ key: String) -> [[Float]] {
        !boxes.isEmpty && Self.matches(path, key: key) ? boxes : []
    }
}

extension Runtime {
    /// The same laid-out text and scrolling policy as the insertion bar.
    /// A memo may request this before paint or while evaluating a resize.
    func fieldSelectionGeometry(in candidates: [FlatNode]? = nil, primaryOnly: Bool = false) -> FieldSelectionGeometry {
        let nodes = candidates ?? flatNodes
        let index: Int?
        if let focus = focusedPath {
            if candidates == nil {
                index = currentNodeIndex(focus)
            } else {
                index = nodes.firstIndex { $0.path == focus }
            }
        } else {
            index = nodes.firstIndex { node in
                node.el.hasEditLens && node.el.handlers.activeEditLens(in: state)?.get(state).focused == true
            }
        }
        guard let i = index, candidates != nil || !subtreeExiting(i) else { return FieldSelectionGeometry() }
        let node = nodes[i]
        guard !node.isHidden, !node.effectiveInert, !node.el.isSecure, !node.el.inheritsSecureText,
              var edit = node.el.handlers.activeEditLens(in: state)?.get(state),
              !edit.isSecure, edit.preedit == nil else { return FieldSelectionGeometry() }

        var ranges: [Range<Int>] = []
        if edit.hasSelection { ranges.append(edit.selectedUTF8Range) }
        for caret in edit.secondaryCaretsStorage where !primaryOnly && caret.focus != caret.anchor {
            let (lo, hi) = caret.orderedRange
            ranges.append(lo..<hi)
        }
        guard !ranges.isEmpty else { return FieldSelectionGeometry() }
        ranges.sort { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }

        node.el.applyEditDisplayOverrides(to: &edit)
        let rect = (primaryOnly ? presentedRectByPath[node.path] : nil) ?? laidOutRect(forIndex: i, in: nodes)
        let (shaped, _, x, y) = fieldReadLayout(node, edit: edit, rect: rect)
        var boxes: [[Float]] = []
        boxes.reserveCapacity(ranges.count)
        // Parley snaps the line's top and height in local device pixels.
        // Glyph advances and the field's window position remain fractional.
        // Custom geometry supplies its own selection boxes.
        let snapLines = node.el.textGeometryLines == nil && shaped.custom == nil && pixelScale > 0
        for range in ranges {
            let (a, b) = edit.displaySelectionRange(range.lowerBound, range.upperBound)
            guard a < b else { continue }
            for r in textSystem.selectionRects(in: shaped, utf8Range: a..<b, pixelScale: pixelScale) {
                let top = snapLines ? (r.y * pixelScale).rounded() / pixelScale : r.y
                let height = snapLines ? (r.w * pixelScale).rounded() / pixelScale : r.w
                boxes.append([x + r.x, y + top, r.z, height])
            }
        }
        return FieldSelectionGeometry(path: node.path, boxes: boxes)
    }

    /// The trace describes the insertion line. Its width comes from the
    /// editor, while the painted bar may be rounded, inset or mid-blink.
    func traceFieldCaret(_ i: Int) -> [Float]? {
        let node = flatNodes[i]
        let el = node.el
        guard !el.isSecure, !el.inheritsSecureText, !subtreeExiting(i),
              var edit = el.handlers.activeEditLens(in: state)?.get(state),
              !edit.isSecure, edit.focused || focusedPath == node.path else { return nil }
        el.applyEditDisplayOverrides(to: &edit)
        let width = el._cold?.caretStyle?.width ?? CaretStyle.defaultWidth
        let half = abs(width - CaretStyle.defaultWidth) > 1e-6 ? width / 2 : 0
        func left(_ x: Float) -> Float { half > 0 ? max(0, x - half) : x }
        if let lines = el.textGeometryLines {
            let byte = displayCaretByteOffset(for: edit, showingPlaceholder: false)
            guard let c = TextGeometryLine.caret(lines: lines, content: edit.display().text, at: byte) else { return nil }
            let r = presentedRectByPath[node.path] ?? laidOutRect(forIndex: i, in: flatNodes)
            let z = presentedScales[node.path] ?? Vec2(1, 1)
            return [r.left + left(c.x) * z.x, r.top + c.y * z.y, width, c.z * z.y]
        }
        let rect = laidOutRect(forIndex: i, in: flatNodes)
        let (shaped, byte, x, y) = fieldReadLayout(node, edit: edit, rect: rect)
        let c = textSystem.caretRect(in: shaped, utf8Offset: byte, affinity: edit.caretAffinity, pixelScale: pixelScale)
        return [x + left(c.x), y + c.y, width, c.w > 0 ? c.w : el.textStyle.resolvedLineHeight]
    }

    private func fieldReadLayout(_ node: FlatNode, edit: TextEdit, rect: MotionRect) -> (ShapedText, Int, Float, Float) {
        let inset = node.el.textContentInsets(scale: pixelScale)
        let width = max(0, rect.width - inset.left - inset.right)
        let geometry = node.el.textGeometryLines.flatMap {
            TextGeometryLine.editingLayout($0, content: edit.display().text,
                                           style: node.el.textStyle, scale: pixelScale)
        }
        let shaped: ShapedText
        let byte: Int
        if let geometry {
            shaped = geometry
            byte = displayCaretByteOffset(for: edit, showingPlaceholder: false)
        } else {
            (shaped, byte) = inputCaretLayout(node, edit: edit, innerWidth: width)
        }
        let scroll = predictedSingleLineScroll(path: node.path, edit: edit, shaped: shaped,
                                                showingPlaceholder: edit.text.isEmpty && edit.preedit == nil, innerWidthPt: width, pixelScale: pixelScale)
        let align = node.el._cold?.textAlignY ?? .start
        let yShift = align.textOffset(in: rect.height - inset.top - inset.bottom, text: shaped.size.y)
        let x = rect.left + (geometry == nil ? inset.left - scroll : 0)
        let y = rect.top + (geometry == nil ? inset.top + yShift : 0)
        return (shaped, byte, x, y)
    }

    func fieldSelectionReadsMoved(in nodes: [FlatNode]? = nil) -> Bool {
        let reads = cxSettings.fieldSelectionReads
        guard !reads.isEmpty else { return false }
        let current = fieldSelectionGeometry(in: nodes)
        return reads.contains { key, prior in SelectionRectsMath.boxesMoved(prior, current.read(key)) }
    }
}
