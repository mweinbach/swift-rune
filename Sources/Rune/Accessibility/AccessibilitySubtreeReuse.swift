import RuneMotion

/// Ranges of the raw (layout) preorder that carry the same accessible subtree
/// across two consecutive reads. Only a runtime with an active reader needs these.
enum AccessibilitySubtreeReuse {
    typealias Span = (current: Range<Int>, previous: Range<Int>)

    static func ranges<State>(from old: [Runtime<State>.FlatNode], to new: [Runtime<State>.FlatNode],
                              byID: [NodeId: Int], memo: [Span]) -> [Span] {
        guard !new.isEmpty, !old.isEmpty else { return [] }
        var matched = [Int](repeating: -1, count: new.count)
        var memoIndex = 0
        // Check parents before their descendants. A reused memo can still gain
        // a disabled, inert, read-only or delegating ancestor on this commit.
        for i in new.indices {
            while memoIndex < memo.count && memo[memoIndex].current.upperBound <= i { memoIndex += 1 }
            let reused = memoIndex < memo.count && memo[memoIndex].current.contains(i)
            let j: Int
            if reused {
                j = memo[memoIndex].previous.lowerBound + (i - memo[memoIndex].current.lowerBound)
            } else if old.indices.contains(i), new[i].nodeId == old[i].nodeId {
                j = i
            } else if let previous = byID[new[i].nodeId] {
                j = previous
            } else { continue }
            guard old.indices.contains(j) else { continue }
            if let p = new[i].ancestorIndex {
                guard matched[p] >= 0, old[j].ancestorIndex == matched[p] else { continue }
            } else if old[j].ancestorIndex != nil { continue }
            guard new[i].nodeId == old[j].nodeId, new[i].isHidden == old[j].isHidden,
                  new[i].effectiveInert == old[j].effectiveInert,
                  TextUTF8Key.equalBytes(new[i].path, old[j].path),
                  equal(new[i].key, old[j].key),
                  reused || sameAuthoring(new[i].el, old[j].el) else { continue }
            matched[i] = j
        }

        // A control can derive its name from a descendant that is absent from
        // the semantic tree. Certify the *entire* raw subtree (even its hidden
        // tail) before moving a parent's cached projection into the next read.
        var oldEnd = (1...old.count).map { $0 }
        var newEnd = (1...new.count).map { $0 }
        for i in old.indices.reversed() {
            if let p = old[i].ancestorIndex { oldEnd[p] = max(oldEnd[p], oldEnd[i]) }
        }
        var limit = new.count
        for i in new.indices.reversed() {
            if let p = new[i].ancestorIndex { newEnd[p] = max(newEnd[p], newEnd[i]) }
            let j = matched[i]
            if i + 1 < new.count && matched[i + 1] != j + 1 { limit = i + 1 }
            if j < 0 || newEnd[i] > limit || oldEnd[j] - j != newEnd[i] - i {
                matched[i] = -1
                limit = i
            }
        }

        var result: [Span] = []
        var i = 0
        while i < matched.count {
            let j = matched[i]
            guard j >= 0 else { i += 1; continue }
            let start = i
            i += 1
            while i < matched.count && matched[i] == j + i - start { i += 1 }
            result.append((start..<i, j..<(j + i - start)))
        }
        return result
    }

    private static func equal(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (.none, .none): true
        case let (.some(x), .some(y)): TextUTF8Key.equalBytes(x, y)
        default: false
        }
    }

    /// For ordinary rebuilt views compare just the authored reader inputs.
    /// Accepting an edit with a canonically equivalent spelling would corrupt
    /// the UTF-8 offsets used by text runs. Runtime geometry is read separately.
    private static func sameAuthoring<State>(_ a: borrowing El<State>, _ b: borrowing El<State>) -> Bool {
        guard a.role == b.role, equal(a.plainText, b.plainText),
              a.focusable == b.focusable, a.explicitlyFocusable == b.explicitlyFocusable,
              a.focusOptOut == b.focusOptOut, a.focusGroup == b.focusGroup,
              a.isInert == b.isInert, a.isSecure == b.isSecure, a.isModal == b.isModal,
              a.opacity == b.opacity, a.layout.clipOverflow == b.layout.clipOverflow,
              a.layout.scrollAxes == b.layout.scrollAxes else { return false }
        if a._cold === b._cold { return true }
        guard ordinary(a), ordinary(b), equal(a.a11yLabel, b.a11yLabel),
              equal(a.a11yHelp, b.a11yHelp), equal(a.a11yValue, b.a11yValue),
              equal(a.a11ySelected, b.a11ySelected), equal(a.a11yDescription, b.a11yDescription),
              equal(a.a11yRoleDescription, b.a11yRoleDescription), equal(a.a11yTestId, b.a11yTestId),
              equal(a.placeholder, b.placeholder), equal(a.a11yShortcutHint, b.a11yShortcutHint),
              equal(a.a11yHref, b.a11yHref), a.a11yDisabled == b.a11yDisabled,
              a.isA11yHidden == b.isA11yHidden, a.a11yExpanded == b.a11yExpanded,
              a.a11yLevel == b.a11yLevel, a.a11yInvalid == b.a11yInvalid, a.a11yBusy == b.a11yBusy,
              a.a11yChecked == b.a11yChecked, a.a11ySorted == b.a11ySorted,
              a.itemSelected == b.itemSelected, a.isFocusSelected == b.isFocusSelected
        else { return false }
        return ElementA11yInput(copy a, secure: false) == ElementA11yInput(copy b, secure: false)
    }

    /// A memo certifies richer authoring too. Without it, leave fields, live
    /// values, cross-node relationships, rich runs and projections to the walker.
    private static func ordinary<State>(_ el: borrowing El<State>) -> Bool {
        !el.hasEditLens && !el.isHelpWhenTruncated && !el.isCaretBrowsingHost && !el.isSelectable && !el.ownsPortal &&
        el.liveText == nil && el._cold?.liveRangeValueBinding == nil && el.a11yRange == nil &&
        el.a11yLabelledBy == nil && el.a11yDescribedBy == nil && el.a11yActiveDescendant == nil &&
        el._cold?.a11yControls == nil && el._cold?.a11yOwns == nil && el._cold?.a11yProxy == nil &&
        el.a11yActionDelegate == nil && el.resolvedCustomA11yActions.isEmpty &&
        el.terminalGridPayload == nil && el._cold?.positionedTextPayload == nil && el.richSpans == nil &&
        el.textLinks.isEmpty && el.pillChips.isEmpty && el.uncopiedRanges.isEmpty && el.a11yReplacements.isEmpty
    }
}
