/// Non-editable `Block.rule` horizontal rule insertion and caret stepping, plus `Block.heading`
/// helpers, on `TextEdit` (upstream `crates/rune-edit/src/rules.rs`, `3a146c000`).
extension TextEdit {
    /// Inserts a horizontal rule (`Block.rule`) at the caret or selection and places the caret on
    /// the editable paragraph after it, as one undo step (`TextEdit::insert_rule`).
    ///
    /// Does nothing on secure or single-line fields, or when `Block.rule` is disallowed by
    /// `allowBlocks(_:)`.
    public mutating func insertRule() {
        guard !isSecure && multiline && allowsBlock(.rule) else { return }
        syncRichInvariants()
        _ = clearExtraCarets()
        breakHistoryGroup()
        let before = captureUndoBaseline()
        let sel = selectedUTF8Range
        if !sel.isEmpty {
            ruleReplace(sel, "", newLineBlock: nil)
        }
        let pos = sel.lowerBound
        let lineIdx = lineIndexOfUTF8(pos)
        let lineRange = lineRangeUTF8(of: lineIdx)
        let curBlk = lineIdx < blockStorage.count ? blockStorage[lineIdx] : .paragraph
        let isLast = lineIdx + 1 >= blockStorage.count

        typingStyle = .inherited
        if lineRange.isEmpty && curBlk != .rule {
            if lineIdx < blockStorage.count { blockStorage[lineIdx] = .rule }
            if isLast {
                ruleReplace(pos..<pos, "\n", newLineBlock: .paragraph)
            } else {
                let next = outOfRule(pos, forward: true)
                setSelectionRaw(anchor: next, cursor: next)
            }
        } else if lineRange.isEmpty && curBlk == .rule {
            ruleReplace(pos..<pos, "\n", newLineBlock: .paragraph)
        } else if pos == lineRange.lowerBound {
            ruleReplace(pos..<pos, "\n", newLineBlock: curBlk)
            if lineIdx < blockStorage.count { blockStorage[lineIdx] = .rule }
        } else {
            ruleReplace(pos..<pos, "\n\n", newLineBlock: .paragraph)
            if lineIdx + 1 < blockStorage.count { blockStorage[lineIdx + 1] = .rule }
        }
        syncRichInvariants()
        recordUndoChange(before: before, kind: .other)
        markEdited()
    }

    private mutating func ruleReplace(_ range: Range<Int>, _ s: String, newLineBlock: Block?) {
        applyRichReplace(range: range, replacement: s, insertedMarks: [], newLineBlock: newLineBlock, markNewLinesSoft: false)
        adjustMarks(replacedRange: range, newLength: s.utf8.count)
    }

    /// Whether byte `i` falls on a `Block.rule` line (`TextEdit::on_rule`).
    internal func onRule(_ i: Int) -> Bool {
        let line = lineIndexOfUTF8(i)
        return line < blockStorage.count && blockStorage[line] == .rule
    }

    /// Moves `i` off any `Block.rule` line in direction `forward`, falling back to the opposite
    /// side if no non-rule line exists ahead (or returning `i` if every line is a rule)
    /// (`TextEdit::out_of_rule`).
    internal func outOfRule(_ i: Int, forward: Bool) -> Int {
        guard blockStorage.hasOverride(where: { $0 == .rule }) else { return i }
        let line = lineIndexOfUTF8(i)
        guard line < blockStorage.count, blockStorage[line] == .rule else { return i }
        let after = blockStorage.nextLine(from: line + 1, skipping: .rule).map { lineRangeUTF8(of: $0).lowerBound }
        let before = blockStorage.previousLine(before: line, skipping: .rule).map { lineRangeUTF8(of: $0).upperBound }
        return forward ? (after ?? before ?? i) : (before ?? after ?? i)
    }

    /// Steps an extending selection endpoint `i` over interior `Block.rule` lines in direction
    /// `forward`, while still letting the selection reach leading or trailing rules
    /// (`TextEdit::extend_out_of_rule`).
    internal func extendOutOfRule(_ i: Int, forward: Bool) -> Int {
        guard blockStorage.hasOverride(where: { $0 == .rule }) else { return i }
        let line = lineIndexOfUTF8(i)
        guard line < blockStorage.count, blockStorage[line] == .rule else { return i }
        if forward {
            return blockStorage.nextLine(from: line + 1, skipping: .rule)
                .map { lineRangeUTF8(of: $0).lowerBound } ?? text.utf8.count
        }
        return blockStorage.previousLine(before: line, skipping: .rule)
            .map { lineRangeUTF8(of: $0).upperBound } ?? 0
    }

    /// Snaps a collapsed caret off any `Block.rule` line (selections may span rules)
    /// (`TextEdit::snap_off_rules`).
    internal mutating func snapOffRules(forward: Bool) {
        if anchor == cursor && onRule(cursor) {
            let to = outOfRule(cursor, forward: forward)
            setSelectionRaw(anchor: to, cursor: to)
        }
    }

    /// After a caret move from `prevFocus`, steps the focus over a rule the way it was going
    /// (the rule half of `TextEdit::set`).
    internal mutating func stepOffRules(from prevFocus: Int, extend: Bool) {
        guard blockStorage.hasOverride(where: { $0 == .rule }) else { return }
        let forward = cursor > prevFocus
        let to = extend ? extendOutOfRule(cursor, forward: forward) : outOfRule(cursor, forward: forward)
        guard to != cursor else { return }
        setSelectionRaw(anchor: extend ? anchor : to, cursor: to)
    }

    /// The collapsed caret sits at the end of the last editable line before trailing rules (or at
    /// the end of the text), which it can't move past by itself (`at_end_of_trailing_block`).
    internal func atTrailingRuleStop() -> Bool {
        guard blockStorage.last == .rule, anchor == cursor else { return false }
        let n = text.utf8.count
        let stop = blockStorage.previousLine(before: blockStorage.count, skipping: .rule).map { lineRangeUTF8(of: $0).upperBound } ?? n
        return cursor == stop || cursor == n
    }

    /// Backspace at the start of a `Block.rule` line (only reachable when the caret can't leave it).
    internal mutating func backspaceOnRule() {
        if blockStorage.count <= 1 {
            setBlock(.paragraph)
            return
        }
        let a = cursor
        let range: Range<Int>
        if a > 0 {
            range = (a - 1)..<a
        } else if a < text.utf8.count {
            range = 0..<1
        } else {
            return
        }
        let before = captureUndoBaseline()
        ruleReplace(range, "", newLineBlock: nil)
        recordUndoChange(before: before, kind: .delete)
        markEdited()
    }

    /// Whether every selected paragraph is a `Block.heading` (`TextEdit::selection_all_headings`).
    internal func selectionAllHeadings() -> Bool {
        blockStorage.all(in: selectedLineRange()) { $0.isHeading }
    }

    /// Limits which `Block` kinds may be applied, from a list of kinds (`TextEdit::allow_blocks`):
    /// `.paragraph` is always allowed, list levels don't matter, heading levels are gated
    /// individually and `.rule` gates horizontal rules.
    public func allowBlocks(blocks kinds: [Block]) -> TextEdit {
        allowBlocks(Block.AllowMask(blocks: kinds))
    }
}
