/// Zero-based visual position of the focused field's caret for one key
/// dispatch. Keeping the result here avoids retaining the text layout or edit.
internal struct InputVisualSnapshot {
    let path: String
    let key: String?
    let line: Int
    let total: Int

    func matches(_ selector: String) -> Bool {
        !selector.isEmpty && (selector == path
            || selectsElementSelector(selector, path: path, key: key)
            || (selector.contains("/") && path.hasSuffix("/" + selector)))
    }
}

extension TextGeometryLine {
    /// Explicit line geometry can share a byte at a soft wrap. A hard newline
    /// always belongs to the line it ends.
    internal static func visualLine(
        lines: [TextGeometryLine], content: String, at byte: Int, affinity: TextAffinity
    ) -> (line: Int, total: Int)? {
        guard !lines.isEmpty else { return nil }
        func hardBreak(_ line: TextGeometryLine) -> Bool {
            let end = line.range.upperBound
            guard end > 0, end <= content.utf8.count, !line.range.isEmpty else { return false }
            return content.utf8[content.utf8.index(content.startIndex, offsetBy: end - 1)] == 10
        }
        for (i, line) in lines.enumerated() {
            if byte < line.range.upperBound {
                if byte == line.range.lowerBound, i > 0, affinity == .upstream, !hardBreak(lines[i - 1]) {
                    return (i - 1, lines.count)
                }
                return (i, lines.count)
            }
            if byte == line.range.upperBound,
               i + 1 == lines.count || (!hardBreak(line) && affinity == .upstream) {
                return (i, lines.count)
            }
        }
        return (lines.count - 1, lines.count)
    }
}

extension Tx {
    internal static let inputVisualKey = "rune.inputVisual"
    private static let focusedKeyReceiver = "rune.focusedKeyReceiver"

    /// True for a key handler on the focused element itself. Ancestors,
    /// inline links, editable inputs and window handlers do not own the key.
    public func keyOnFocused() -> Bool {
        runtimeActions[Self.focusedKeyReceiver] as? Bool == true
    }

    fileprivate mutating func markFocusedKeyReceiver() {
        runtimeActions[Self.focusedKeyReceiver] = true
    }

    /// The focused field's visual caret line and line count at key dispatch.
    /// Returns nil outside a key handler or for a different field.
    public func inputVisualLine(_ key: String) -> (line: Int, total: Int)? {
        guard let snapshot = runtimeActions[Self.inputVisualKey] as? InputVisualSnapshot,
              snapshot.matches(key) else { return nil }
        return (snapshot.line, snapshot.total)
    }

    public func inputAtVisualEdge(_ key: String, top: Bool) -> Bool? {
        guard let current = inputVisualLine(key) else { return nil }
        return top ? current.line == 0 : current.line + 1 >= current.total
    }
}

extension Runtime {
    private func inputVisual(at index: Int) -> InputVisualSnapshot? {
        guard !subtreeExiting(index), !isInSecureTextQuerySubtree(index) else { return nil }
        let node = flatNodes[index]
        guard let edit = node.el.handlers.activeEditLens(in: state)?.get(state) else { return nil }
        let shown = node.el.withEditDisplayOverrides(edit)
        let placeholder = shown.text.isEmpty && shown.preedit == nil
        let caret = displayCaretByteOffset(for: shown, showingPlaceholder: placeholder)
        let result: (line: Int, total: Int)
        if let geometry = node.el.textGeometryLines {
            let content = shown.display().text
            guard let line = TextGeometryLine.visualLine(
                lines: geometry, content: content, at: min(caret, content.utf8.count), affinity: shown.caretAffinity
            ) else { return nil }
            result = line
        } else if let record = nodeTextLayouts[node.nodeId], record.isInput {
            if placeholder { result = (0, 1) }
            else {
                let byte = SelectionMath.floorCharBoundary(in: record.box.authText, offset: caret)
                let position = record.box.visualLine(at: byte, side: shown.caretAffinity)
                result = (position.index, position.count)
            }
        } else { return nil }
        return InputVisualSnapshot(path: node.path, key: node.key, line: result.line, total: result.total)
    }

    /// The caret's zero-based visual line and total line count. Soft wrapping,
    /// caret affinity, custom geometry and composed text affect the result.
    public func inputVisualLine(_ key: String) -> (line: Int, total: Int)? {
        guard let index = liveNamedIndex(key), let snapshot = inputVisual(at: index) else { return nil }
        return (snapshot.line, snapshot.total)
    }

    public func inputAtVisualEdge(_ key: String, top: Bool) -> Bool? {
        guard let current = inputVisualLine(key) else { return nil }
        return top ? current.line == 0 : current.line + 1 >= current.total
    }

    internal func makeKeyTx(
        at now: Double, physicalKey: PhysicalKeyCode?, isRepeat: Bool = false, source: Int? = nil
    ) -> Tx {
        var tx = makeTx(at: now, physicalKey: physicalKey, isRepeat: isRepeat, source: source)
        if let path = focusedPath, let index = currentNodeIndex(path) {
            if source == index, focusedLinkIndex == nil, !tx.textFocused(),
               flatNodes[index].el.handlers.activeEditLens(in: state) == nil {
                tx.markFocusedKeyReceiver()
            }
            if let snapshot = inputVisual(at: index) {
                tx.runtimeActions[Tx.inputVisualKey] = snapshot
            }
        }
        return tx
    }
}
