/// A mounted position in a read-only document. Paths disambiguate repeated
/// authored keys. Offsets use the displayed UTF-8 bytes, as for editable fields.
public struct AccessibilityTextPosition: Hashable, Sendable {
    public var path: String
    public var byteOffset: Int

    public init(path: String, byteOffset: Int) {
        self.path = path
        self.byteOffset = byteOffset
    }
}

public struct AccessibilityDocumentSelection: Hashable, Sendable {
    public var anchor: AccessibilityTextPosition
    public var focus: AccessibilityTextPosition
    /// Accessible text of the currently focused run.
    public var focusText: String
    /// The DOM mirror consumes UTF-16 indices into spoken text. They
    /// exclude uncopied spans and include labels of inline images.
    public var anchorUTF16: Int
    public var focusUTF16: Int
}

struct MountedCaretSelection {
    let host: Int
    let payload: AccessibilityDocumentSelection
    let positions: [Int]
    let rowPath: String?
}

extension Runtime {
    private func exposesCaretText(_ i: Int, securePaths: Set<String> = []) -> Bool {
        guard a11yAllowed(i), !isNodeDisabled(i) else { return false }
        var current: Int? = i
        while let j = current {
            let node = flatNodes[j]
            if node.el.isSecure || node.el.isA11yHidden || node.el.opacity <= 0.01 ||
               securePaths.contains(node.path) { return false }
            current = node.parentIndex
        }
        return true
    }

    /// Keep the model's anchor pinned when it scrolls offscreen. Accessibility
    /// references must remain live, so expose the nearest mounted edge.
    func mountedCaretSelection(securePaths: Set<String>) -> MountedCaretSelection? {
        guard let path = caretBrowsingFocusedHostPath(), let host = currentNodeIndex(path),
              let s = selectionState.coordinator.phase.selection, let anchor = selectionHolderEnd(),
              let end = focusHolderEnd(anchor), let f = end.mountedIdx,
              caretBrowsingContains(host, anchor), caretBrowsingContains(host, f),
              exposesCaretText(f, securePaths: securePaths) else { return nil }
        let texts = caretBrowsingTexts(host)
        guard let fi = texts.firstIndex(of: f) else { return nil }
        let ai: Int, a: Int, start: Int
        if let mounted = anchor.mountedIdx {
            guard let ordinal = texts.firstIndex(of: mounted),
                  exposesCaretText(mounted, securePaths: securePaths) else { return nil }
            ai = ordinal
            a = mounted
            start = SelectionMath.floorCharBoundary(in: anchor.text, offset: min(s.anchor, anchor.text.utf8.count))
        } else {
            let forward = selectionTreeOrder(of: anchor) < selectionTreeOrder(of: end)
            let positions = forward ? Array(texts.indices) : Array(texts.indices.reversed())
            guard let ordinal = positions.first(where: { exposesCaretText(texts[$0], securePaths: securePaths) }) else {
                return nil
            }
            ai = ordinal
            a = texts[ordinal]
            start = forward ? 0 : (selectableNodeText(flatNodes[a])?.utf8.count ?? 0)
        }
        let stop = SelectionMath.floorCharBoundary(in: end.text, offset: min(s.focus, end.text.utf8.count))
        let row = flatNodes[host].el.isCaretRowHost ? caretRowOwner(host: host, of: f) : nil
        let payload = AccessibilityDocumentSelection(
            anchor: .init(path: flatNodes[a].path, byteOffset: start),
            focus: .init(path: flatNodes[f].path, byteOffset: stop),
            focusText: A11ySpokenText.spokenText(for: flatNodes[f].el) ?? end.text,
            anchorUTF16: A11ySpokenText.spokenSlice(for: flatNodes[a].el, range: 0..<start).utf16.count,
            focusUTF16: A11ySpokenText.spokenSlice(for: flatNodes[f].el, range: 0..<stop).utf16.count)
        return .init(host: host, payload: payload, positions: [ai, start, fi, stop],
                     rowPath: row.map { flatNodes[$0].path })
    }

    /// Applies a selection from a reader. Both displayed text runs must still
    /// be mounted in this host. Invalid or stale actions do not change focus.
    @discardableResult
    public func accessibilitySelectText(_ id: String, anchor: AccessibilityTextPosition,
                                        focus: AccessibilityTextPosition, at now: Double = 0) -> Bool {
        guard let host = a11yTargetIndex(id), flatNodes[host].el.isCaretBrowsingHost,
              flatNodes[host].el._cold?.a11yProxy?.actions == nil,
              canFocusIndex(host), exposesCaretText(host),
              let ai = a11yTargetIndex(anchor.path), let fi = a11yTargetIndex(focus.path),
              exposesCaretText(ai), exposesCaretText(fi),
              caretBrowsingContains(host, ai), caretBrowsingContains(host, fi),
              let text = selectableNodeText(flatNodes[ai]) else { return false }
        let path = flatNodes[host].path
        if focusedPath != path { setFocus(path: path, keyboard: true, at: now) }
        guard focusedPath == path, currentNodeIndex(path) == host,
              a11yTargetIndex(anchor.path) == ai, a11yTargetIndex(focus.path) == fi else { return false }
        let byte = SelectionMath.floorCharBoundary(in: text, offset: max(0, min(anchor.byteOffset, text.utf8.count)))
        selectionState.resetCaretMovement()
        selectionState.coordinator.phase.place(ActiveSelection(path: flatNodes[ai].path,
            content: text, anchor: byte, focus: byte, origin: (byte, byte)))
        landCaret(.init(fi, focus.byteOffset), extend: true, at: now)
        return true
    }
}

extension AccessibilityNode {
    /// An unlabelled row may be promoted out of the semantic tree. Fall
    /// back to the text itself so aria-activedescendant cannot dangle.
    func documentDescendantID(_ path: String) -> String? {
        if runtimePath == path { return id }
        for child in children {
            if let found = child.documentDescendantID(path) { return found }
        }
        return nil
    }
}
