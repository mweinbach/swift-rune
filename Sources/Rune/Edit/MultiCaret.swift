import Foundation

// MARK: - Caret & MediaKey Extensions + KeyEvent Platform Helpers (crates/rune-edit/src/{multi_caret,keys}.rs)

extension Caret {
    /// A collapsed caret at byte offset `at` (`Caret::caret`).
    public static func caret(_ at: Int) -> Caret {
        Caret(anchor: at, focus: at)
    }

    /// A selection from `anchor` to `focus` (`Caret::selection`).
    public static func selection(_ anchor: Int, _ focus: Int) -> Caret {
        Caret(anchor: anchor, focus: focus)
    }

    /// True when `anchor == focus` (`Caret::is_empty`).
    public var isEmpty: Bool {
        anchor == focus
    }

    /// Ordered byte range `(start, end)` with `start <= end`.
    public var orderedRange: (Int, Int) {
        anchor <= focus ? (anchor, focus) : (focus, anchor)
    }
}

extension MediaKey {
    /// W3C UI Events `KeyboardEvent.key` string name (`rune_edit::MediaKey`).
    public var w3cKeyName: String {
        switch self {
        case .playPause: return "MediaPlayPause"
        case .play: return "MediaPlay"
        case .pause: return "MediaPause"
        case .next: return "MediaTrackNext"
        case .previous: return "MediaTrackPrevious"
        case .stop: return "MediaStop"
        case .fastForward: return "MediaFastForward"
        case .rewind: return "MediaRewind"
        }
    }

    /// Parses a W3C UI Events `KeyboardEvent.key` media string or canonical chord token.
    public static func fromKeyName(_ name: String) -> MediaKey? {
        switch name.lowercased() {
        case "mediaplaypause", "playpause", "play-pause", "play_pause": return .playPause
        case "mediaplay", "play": return .play
        case "mediapause", "pause": return .pause
        case "mediatracknext", "medianext", "nexttrack", "next": return .next
        case "mediatrackprevious", "mediaprevious", "previoustrack", "previous", "prev": return .previous
        case "mediastop", "stop": return .stop
        case "mediafastforward", "fastforward", "fast-forward", "fast_forward": return .fastForward
        case "mediarewind", "rewind": return .rewind
        default: return nil
        }
    }
}

extension Mods {
    /// Whether the platform's primary modifier (and no other except Shift), or bare `Key.command`,
    /// is held on `platform` (`keys::primary_alone_on`).
    public func primaryAlone(on platform: KeyPlatform) -> Bool {
        let bits = ChordBits.held(self, platform: platform) & ~ChordBits.shift
        return bits == 0 || bits == ChordBits.primary
    }
}

extension KeyEvent {
    /// Text typed with Cmd (macOS), Ctrl, or (off macOS) Alt alone held, such as an unclaimed
    /// Shift-Cmd-Space or Alt+D (`KeyEvent::is_command_chord_on`).
    /// Ctrl+Alt is AltGr on Windows and Linux, so text typed with both still inserts there;
    /// Option alone types on macOS.
    public func isCommandChordOn(_ platform: KeyPlatform) -> Bool {
        guard case .text = key else { return false }
        if platform.isMac {
            return mods.cmd || mods.ctrl
        } else {
            return (mods.cmd || mods.ctrl) != mods.alt
        }
    }

    /// The standard edit command (`c`, `x`, `v`, `a`, `z`, `y`, `b`, `i`, `u`) on `platform`:
    /// `Key.command(c)` with primary modifier alone (or Shift+Z), plus `Shift+Insert` for paste
    /// (`'v'`) off macOS (`KeyEvent::edit_command_on`).
    public func editCommandOn(_ platform: KeyPlatform) -> Character? {
        switch key {
        case .command(let c):
            let lower = ChordTable.lowerChar(c)
            let ok = mods.primaryAlone(on: platform) && (lower == "z" || !mods.shift)
            return ok ? lower : nil
        case .insert:
            return (!platform.isMac && ChordBits.held(mods, platform: platform) == ChordBits.shift) ? "v" : nil
        default:
            return nil
        }
    }

    /// `editCommandOn(.current)` (`KeyEvent::edit_command`).
    public var editCommand: Character? {
        editCommandOn(.current)
    }

    /// Alt+Space off macOS: the window menu's key (`KeyEvent::is_window_menu_chord`).
    public func isWindowMenuChordOn(_ platform: KeyPlatform) -> Bool {
        guard !platform.isMac else { return false }
        let isSpace: Bool
        switch key {
        case .space: isSpace = true
        case .text(" "): isSpace = true
        default: isSpace = false
        }
        return isSpace && mods.alt && !mods.ctrl && !mods.cmd && !mods.logo && !mods.shift
    }
}

// MARK: - Multi-Caret Editing on TextEdit (crates/rune-edit/src/multi_caret.rs)

internal struct SecondaryCaret: Sendable, Equatable {
    var anchor: Int
    var focus: Int
    var column: CaretColumn
    var affinity: TextAffinity

    init(anchor: Int, focus: Int, column: CaretColumn = .free, affinity: TextAffinity = .downstream) {
        self.anchor = anchor
        self.focus = focus
        self.column = column
        self.affinity = affinity
    }

    var orderedRange: (Int, Int) {
        anchor <= focus ? (anchor, focus) : (focus, anchor)
    }

    var asCaret: Caret {
        Caret(anchor: anchor, focus: focus)
    }
}

private struct MultiCaretEntry {
    var primary: Bool
    var anchor: Int
    var focus: Int
    var column: CaretColumn
    var affinity: TextAffinity

    var orderedRange: (Int, Int) {
        anchor <= focus ? (anchor, focus) : (focus, anchor)
    }
}

/// Whether two ascending-sorted ranges `(a1, b1)` and `(a2, b2)` (`a1 <= a2`) overlap or collide;
/// abutting non-empty selections stay distinct (`multi_caret::ranges_overlap`).
private func multiCaretRangesOverlap(_ r1: (Int, Int), _ r2: (Int, Int)) -> Bool {
    let (a1, b1) = r1
    let (a2, b2) = r2
    if a1 == b1 && a2 == b2 {
        return a1 == a2
    } else if a1 < b1 && a2 < b2 {
        return a2 < b1
    } else {
        return a2 <= b1
    }
}

extension TextEdit {
    /// All active carets/selections: the primary caret (`anchor` / `cursor`) first, followed by
    /// any secondary carets in document order (`TextEdit::carets`).
    public func carets() -> [Caret] {
        var out: [Caret] = []
        out.reserveCapacity(1 + secondaryCaretsStorage.count)
        let r = selectedUTF8Range
        let primary = anchor <= cursor
            ? Caret.selection(r.lowerBound, r.upperBound)
            : Caret.selection(r.upperBound, r.lowerBound)
        out.append(primary)
        for c in secondaryCaretsStorage {
            let ca = clampScalarBoundary(c.anchor)
            let cf = clampScalarBoundary(c.focus)
            out.append(Caret.selection(ca, cf))
        }
        return out
    }

    /// Secondary carets (excluding primary) as `(anchor, focus, affinity)` (`TextEdit::secondary_carets`).
    public func secondaryCarets() -> [(anchor: Int, focus: Int, affinity: TextAffinity)] {
        secondaryCaretsStorage.map { c in
            (clampScalarBoundary(c.anchor), clampScalarBoundary(c.focus), c.affinity)
        }
    }

    internal func secondaryCaretPairs() -> [Caret] {
        secondaryCaretsStorage.map(\.asCaret)
    }

    /// Whether this field currently has more than one caret (`TextEdit::has_extra_carets`).
    public var hasExtraCarets: Bool {
        !secondaryCaretsStorage.isEmpty
    }

    /// Whether any active caret (primary or secondary) has a non-empty selection (`TextEdit::has_any_selection`).
    public var hasAnySelection: Bool {
        if hasSelection { return true }
        return secondaryCaretsStorage.contains { $0.anchor != $0.focus }
    }

    /// Selected text across all active carets: equals `selectedText` for a single caret, or joins
    /// every non-empty selection in document order with `"\n"` (`TextEdit::selected_all`).
    public func selectedAll() -> String {
        guard !isSecure else { return "" }
        if secondaryCaretsStorage.isEmpty {
            return selectedText
        }
        var ranges: [(Int, Int)] = []
        ranges.reserveCapacity(1 + secondaryCaretsStorage.count)
        let pr = selectedUTF8Range
        if !pr.isEmpty {
            ranges.append((pr.lowerBound, pr.upperBound))
        }
        for c in secondaryCaretsStorage {
            let a = clampScalarBoundary(min(c.anchor, c.focus))
            let b = clampScalarBoundary(max(c.anchor, c.focus))
            if a < b {
                ranges.append((a, b))
            }
        }
        ranges.sort { ($0.0, $0.1) < ($1.0, $1.1) }
        var out = ""
        for (idx, (a, b)) in ranges.enumerated() {
            if idx > 0 { out.append("\n") }
            let sIdx = stringIndex(forUTF8Offset: a)
            let eIdx = stringIndex(forUTF8Offset: b)
            out.append(contentsOf: text[sIdx..<eIdx])
        }
        return out
    }

    /// Add a collapsed secondary caret at `byte` (`TextEdit::add_caret`).
    @discardableResult
    public mutating func addCaret(_ byte: Int) -> Bool {
        addSelection(anchor: byte, focus: byte)
    }

    /// Add a secondary selection `(anchor, focus)` (`TextEdit::add_selection`).
    @discardableResult
    public mutating func addSelection(anchor newAnchor: Int, focus newFocus: Int) -> Bool {
        guard !isSecure else { return false }
        syncRichInvariants()
        let before = carets()
        let a = clampScalarBoundary(newAnchor)
        let f = clampScalarBoundary(newFocus)
        secondaryCaretsStorage.append(SecondaryCaret(anchor: a, focus: f))
        normalizeCarets()
        typingStyle = .inherited
        return carets() != before
    }

    /// Replace primary and secondary carets at once (`TextEdit::set_carets`).
    public mutating func setCarets(primary: Caret, secondary: [Caret]) {
        let pa = clampScalarBoundary(primary.anchor)
        let pf = clampScalarBoundary(primary.focus)
        setSelectionRaw(anchor: pa, cursor: pf)
        secondaryCaretsStorage.removeAll()
        if !isSecure {
            for c in secondary {
                let a = clampScalarBoundary(c.anchor)
                let f = clampScalarBoundary(c.focus)
                secondaryCaretsStorage.append(SecondaryCaret(anchor: a, focus: f))
            }
        }
        typingStyle = .inherited
        caretColumn = .free
        caretAffinity = .downstream
        normalizeCarets()
    }

    /// Drop all secondary carets, keeping only the primary caret (`TextEdit::clear_extra_carets`).
    @discardableResult
    public mutating func clearExtraCarets() -> Bool {
        guard !secondaryCaretsStorage.isEmpty else { return false }
        secondaryCaretsStorage.removeAll()
        return true
    }

    /// Add a caret one line above the topmost active caret (`TextEdit::add_caret_above`).
    @discardableResult
    public mutating func addCaretAbove(
        layout: ShapedText? = nil,
        textSystem: TextSystem? = nil,
        pixelScale: Float = 1.0
    ) -> Bool {
        addCaretVertical(layout: layout, textSystem: textSystem, pixelScale: pixelScale, down: false)
    }

    /// Add a caret one line below the bottommost active caret (`TextEdit::add_caret_below`).
    @discardableResult
    public mutating func addCaretBelow(
        layout: ShapedText? = nil,
        textSystem: TextSystem? = nil,
        pixelScale: Float = 1.0
    ) -> Bool {
        addCaretVertical(layout: layout, textSystem: textSystem, pixelScale: pixelScale, down: true)
    }

    private mutating func addCaretVertical(
        layout: ShapedText?,
        textSystem: TextSystem?,
        pixelScale: Float,
        down: Bool
    ) -> Bool {
        guard !isSecure && multiline else { return false }
        syncRichInvariants()
        var edgeFocus = cursor
        var edgeCol = caretColumn
        var edgeAff = caretAffinity
        for c in secondaryCaretsStorage {
            if (down && c.focus > edgeFocus) || (!down && c.focus < edgeFocus) {
                edgeFocus = c.focus
                edgeCol = c.column
                edgeAff = c.affinity
            }
        }
        let target: (Int, CaretColumn)?
        if let layout, !(isSecure && !isRevealed), layout.cursorLineCount > 0 {
            let ts = textSystem ?? TextSystem()
            let goalX = edgeCol.goal ?? ts.caretRect(
                in: layout,
                utf8Offset: edgeFocus,
                affinity: edgeAff,
                pixelScale: pixelScale
            ).x
            if let landing = ts.moveLine(
                in: layout,
                utf8Offset: edgeFocus,
                delta: down ? 1 : -1,
                goalX: goalX,
                affinity: edgeAff,
                pixelScale: pixelScale
            ) {
                let m = snapToGraphemeBoundary(landing.utf8Offset)
                target = m != edgeFocus ? (m, .kept(goalX)) : nil
            } else {
                target = nil
            }
        } else {
            target = logicalVerticalStep(from: edgeFocus, down: down).map { ($0, .free) }
        }
        guard let (at, col) = target else { return false }
        let before = carets()
        var sc = SecondaryCaret(anchor: at, focus: at)
        sc.column = col
        secondaryCaretsStorage.append(sc)
        normalizeCarets()
        typingStyle = .inherited
        return carets() != before
    }

    private func logicalVerticalStep(from byte: Int, down: Bool) -> Int? {
        let lineIdx = lineIndexOfUTF8(byte)
        let lineCount = 1 + text.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        let targetLine: Int
        if down {
            guard lineIdx + 1 < lineCount else { return nil }
            targetLine = lineIdx + 1
        } else {
            guard lineIdx > 0 else { return nil }
            targetLine = lineIdx - 1
        }
        let curRange = lineRangeUTF8(of: lineIdx)
        let clamped = min(max(byte, curRange.lowerBound), curRange.upperBound)
        let curStart = stringIndex(forUTF8Offset: curRange.lowerBound)
        let curPos = stringIndex(forUTF8Offset: clamped)
        let scalarCol = text.unicodeScalars.distance(from: curStart, to: curPos)

        let targetRange = lineRangeUTF8(of: targetLine)
        let tStart = stringIndex(forUTF8Offset: targetRange.lowerBound)
        let tEnd = stringIndex(forUTF8Offset: targetRange.upperBound)
        var scan = tStart
        var remaining = scalarCol
        while remaining > 0 && scan < tEnd {
            scan = text.unicodeScalars.index(after: scan)
            remaining -= 1
        }
        return text.utf8.distance(from: text.startIndex, to: scan)
    }

    /// Select the word under the primary caret if nothing is selected, or add a secondary selection
    /// on the next uncovered occurrence of the primary selection (wrapping around) (`TextEdit::add_next_occurrence`).
    @discardableResult
    public mutating func addNextOccurrence() -> Bool {
        guard !isSecure else { return false }
        syncRichInvariants()
        let pr = selectedUTF8Range
        if pr.isEmpty {
            let pa = pr.lowerBound
            let ends = TextSegmenter.wordEnds(text)
            var start = 0
            var foundWord: (Int, Int)? = nil
            for end in ends {
                if start <= pa && pa <= end {
                    let sIdx = text.utf8.index(text.startIndex, offsetBy: start)
                    let eIdx = text.utf8.index(text.startIndex, offsetBy: end)
                    let slice = text[sIdx..<eIdx]
                    if !slice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        foundWord = (start, end)
                        break
                    }
                }
                start = end
            }
            guard let (ws, we) = foundWord else { return false }
            setSelectionRaw(anchor: ws, cursor: we)
            normalizeCarets()
            typingStyle = .inherited
            return true
        }
        let sIdx = stringIndex(forUTF8Offset: pr.lowerBound)
        let eIdx = stringIndex(forUTF8Offset: pr.upperBound)
        let needle = Array(text[sIdx..<eIdx].utf8)
        guard !needle.isEmpty else { return false }
        let forward = cursor >= anchor
        let existing = carets().map(\.orderedRange)
        func overlapsExisting(_ s: Int, _ e: Int) -> Bool {
            existing.contains { a, b in
                a == b ? (s <= a && a <= e) : (s < b && a < e)
            }
        }
        let haystack = Array(text.utf8)
        let startFrom = existing.map(\.1).max() ?? pr.upperBound

        func findMatch(in range: Range<Int>) -> (Int, Int)? {
            guard range.count >= needle.count else { return nil }
            var i = range.lowerBound
            let limit = range.upperBound - needle.count
            while i <= limit {
                var ok = true
                for k in 0..<needle.count where haystack[i + k] != needle[k] {
                    ok = false
                    break
                }
                if ok {
                    let s = i
                    let e = i + needle.count
                    if !overlapsExisting(s, e) {
                        return (s, e)
                    }
                    i += needle.count
                } else {
                    i += 1
                }
            }
            return nil
        }

        let found = findMatch(in: startFrom..<haystack.count) ?? findMatch(in: 0..<startFrom)
        guard let (s, e) = found else { return false }
        let (a, f) = forward ? (s, e) : (e, s)
        return addSelection(anchor: a, focus: f)
    }

    private func snapPairToPills(_ aIn: Int, _ fIn: Int) -> (Int, Int) {
        guard richMarks.contains(where: { $0.mark.isPill }) else {
            return (aIn, fIn)
        }
        if aIn == fIn {
            if let (s, e) = pillAround(fIn) {
                let to = (fIn - s < e - fIn) ? s : e
                return (to, to)
            }
            return (aIn, fIn)
        } else {
            let forward = fIn > aIn
            return (outOfPill(aIn, forward: !forward), outOfPill(fIn, forward: forward))
        }
    }

    /// Clamps primary and secondary carets to scalar boundaries, snaps them out of pills, and
    /// merges overlapping or duplicate carets while keeping primary primary and secondary sorted.
    internal mutating func normalizeCarets() {
        let clampedA = clampScalarBoundary(anchor)
        let clampedC = clampScalarBoundary(cursor)
        let (pa0, pf0) = snapPairToPills(clampedA, clampedC)
        let (pa, pf) = snapPairToDisplayTransforms(pa0, pf0)
        setSelectionRaw(anchor: pa, cursor: pf)
        if isSecure {
            secondaryCaretsStorage.removeAll()
            return
        }
        guard !secondaryCaretsStorage.isEmpty else { return }

        var entries: [MultiCaretEntry] = []
        entries.reserveCapacity(1 + secondaryCaretsStorage.count)
        entries.append(MultiCaretEntry(
            primary: true,
            anchor: anchor,
            focus: cursor,
            column: caretColumn,
            affinity: caretAffinity
        ))
        let prevSecondary = secondaryCaretsStorage
        secondaryCaretsStorage.removeAll(keepingCapacity: true)
        for c in prevSecondary {
            let ca = clampScalarBoundary(c.anchor)
            let cf = clampScalarBoundary(c.focus)
            let (sa0, sf0) = snapPairToPills(ca, cf)
            let (sa, sf) = snapPairToDisplayTransforms(sa0, sf0)
            entries.append(MultiCaretEntry(
                primary: false,
                anchor: sa,
                focus: sf,
                column: c.column,
                affinity: c.affinity
            ))
        }
        entries.sort { lhs, rhs in
            let l = lhs.orderedRange
            let r = rhs.orderedRange
            if l.0 != r.0 { return l.0 < r.0 }
            if l.1 != r.1 { return l.1 < r.1 }
            return lhs.primary && !rhs.primary
        }
        var merged: [MultiCaretEntry] = []
        merged.reserveCapacity(entries.count)
        for cur in entries {
            if !merged.isEmpty {
                let lastIdx = merged.count - 1
                let r1 = merged[lastIdx].orderedRange
                let r2 = cur.orderedRange
                if multiCaretRangesOverlap(r1, r2) {
                    let start = min(r1.0, r2.0)
                    let end = max(r1.1, r2.1)
                    let forward = cur.primary
                        ? (cur.focus >= cur.anchor)
                        : (merged[lastIdx].focus >= merged[lastIdx].anchor)
                    if cur.primary {
                        merged[lastIdx].primary = true
                        merged[lastIdx].column = cur.column
                        merged[lastIdx].affinity = cur.affinity
                    }
                    if forward {
                        merged[lastIdx].anchor = start
                        merged[lastIdx].focus = end
                    } else {
                        merged[lastIdx].anchor = end
                        merged[lastIdx].focus = start
                    }
                    continue
                }
            }
            merged.append(cur)
        }
        for e in merged {
            if e.primary {
                setSelectionRaw(anchor: e.anchor, cursor: e.focus)
                caretColumn = e.column
                caretAffinity = e.affinity
            } else {
                secondaryCaretsStorage.append(SecondaryCaret(
                    anchor: e.anchor,
                    focus: e.focus,
                    column: e.column,
                    affinity: e.affinity
                ))
            }
        }
    }

    /// All carets in ascending document order as `(primary, range)`, clamped to UTF-8 scalar
    /// boundaries first: `text` is public, so an app may have replaced it under them (`46dfcd834`).
    private mutating func sortedCaretRanges() -> [(primary: Bool, range: (Int, Int))] {
        let pa = clampScalarBoundary(anchor)
        let pc = clampScalarBoundary(cursor)
        if pa != anchor || pc != cursor {
            setSelectionRaw(anchor: pa, cursor: pc)
        }
        for i in secondaryCaretsStorage.indices {
            secondaryCaretsStorage[i].anchor = clampScalarBoundary(secondaryCaretsStorage[i].anchor)
            secondaryCaretsStorage[i].focus = clampScalarBoundary(secondaryCaretsStorage[i].focus)
        }
        var out: [(Bool, (Int, Int))] = []
        out.reserveCapacity(1 + secondaryCaretsStorage.count)
        out.append((true, (min(pa, pc), max(pa, pc))))
        for c in secondaryCaretsStorage {
            out.append((false, c.orderedRange))
        }
        out.sort { lhs, rhs in
            if lhs.1.0 != rhs.1.0 { return lhs.1.0 < rhs.1.0 }
            return lhs.1.1 < rhs.1.1
        }
        return out
    }

    internal mutating func applyMultiReplace(
        _ rawEdits: [(primary: Bool, range: (Int, Int), text: String)],
        kind: EditKind,
        newLineBlock: Block? = nil,
        soft: Bool = false
    ) {
        syncRichInvariants()
        if kind == .other {
            breakHistoryGroup()
        }
        // The carets these ranges came from may predate the app replacing `text`, so clamp them
        // to its scalar boundaries again after syncing (`46dfcd834`).
        var edits = rawEdits.map { item -> (primary: Bool, range: (Int, Int), text: String) in
            let lo = clampScalarBoundary(min(item.range.0, item.range.1))
            let hi = clampScalarBoundary(max(item.range.0, item.range.1))
            return (item.primary, coverPills(lo, hi), item.text)
        }
        edits.sort { lhs, rhs in
            if lhs.range.0 != rhs.range.0 { return lhs.range.0 < rhs.range.0 }
            if lhs.range.1 != rhs.range.1 { return lhs.range.1 < rhs.range.1 }
            return lhs.primary && !rhs.primary
        }
        var merged: [(primary: Bool, range: (Int, Int), text: String)] = []
        merged.reserveCapacity(edits.count)
        for (p, r, s) in edits {
            if !merged.isEmpty {
                let lastIdx = merged.count - 1
                let pr = merged[lastIdx].range
                if multiCaretRangesOverlap(pr, r) {
                    merged[lastIdx].primary = merged[lastIdx].primary || p
                    merged[lastIdx].range = (min(pr.0, r.0), max(pr.1, r.1))
                    if merged[lastIdx].text.isEmpty && !s.isEmpty {
                        merged[lastIdx].text = s
                    }
                    continue
                }
            }
            merged.append((p, r, s))
        }

        if let maxCount = maxLen {
            let limit = max(0, maxCount)
            let utf8 = text.utf8
            var keptScalars = 0
            var cursorByte = 0
            for (_, (a, b), _) in merged {
                if a > cursorByte {
                    let sIdx = utf8.index(utf8.startIndex, offsetBy: cursorByte)
                    let eIdx = utf8.index(utf8.startIndex, offsetBy: a)
                    keptScalars += text[sIdx..<eIdx].unicodeScalars.count
                }
                cursorByte = b
            }
            if cursorByte < utf8.count {
                let sIdx = utf8.index(utf8.startIndex, offsetBy: cursorByte)
                keptScalars += text[sIdx...].unicodeScalars.count
            }
            var room = max(0, limit - keptScalars)
            var anyApplied = false
            for idx in merged.indices {
                let (_, (a, b), s) = merged[idx]
                if s.isEmpty {
                    if a < b { anyApplied = true }
                    continue
                }
                var used = 0
                var endIdx = s.startIndex
                for cIdx in s.indices {
                    let next = s.index(after: cIdx)
                    let cnt = s[cIdx..<next].unicodeScalars.count
                    if used + cnt > room { break }
                    used += cnt
                    endIdx = next
                }
                let cut = String(s[..<endIdx])
                if cut.isEmpty {
                    // Selection stays intact when nothing fits at this caret.
                    let sIdx = utf8.index(utf8.startIndex, offsetBy: a)
                    let eIdx = utf8.index(utf8.startIndex, offsetBy: b)
                    merged[idx].text = String(text[sIdx..<eIdx])
                } else {
                    room -= used
                    merged[idx].text = cut
                    anyApplied = true
                }
            }
            if !anyApplied {
                return
            }
        }

        let before = captureUndoBaseline()
        typingStyle = .inherited

        var newPositions: [(primary: Bool, pos: Int)] = []
        newPositions.reserveCapacity(merged.count)
        var delta = 0
        for (isPrimary, (a, b), s) in merged {
            let sLen = s.utf8.count
            let pos = max(0, a + delta + sLen)
            newPositions.append((isPrimary, pos))
            delta += sLen - (b - a)
        }

        for (_, (a, b), s) in merged.reversed() {
            let insertedMarks = s.isEmpty ? [] : replacementMarks(for: a..<b)
            applyRichReplace(
                range: a..<b,
                replacement: s,
                insertedMarks: insertedMarks,
                newLineBlock: newLineBlock,
                markNewLinesSoft: soft
            )
            adjustMarks(replacedRange: a..<b, newLength: s.utf8.count)
        }

        secondaryCaretsStorage.removeAll(keepingCapacity: true)
        var primarySet = false
        for (isPrimary, pos) in newPositions {
            if isPrimary && !primarySet {
                setSelectionRaw(anchor: pos, cursor: pos)
                primarySet = true
            } else {
                secondaryCaretsStorage.append(SecondaryCaret(anchor: pos, focus: pos))
            }
        }
        caretColumn = .free
        caretAffinity = .downstream
        preedit = nil
        syncRichInvariants()
        markEdited()
        recordUndoChange(before: before, kind: kind)
    }

    internal mutating func multiInsert(_ s: String, kind: EditKind) {
        let carets = sortedCaretRanges()
        let edits = carets.map { ($0.primary, $0.range, s) }
        applyMultiReplace(edits, kind: kind)
    }

    internal mutating func multiPaste(_ s: String) {
        let carets = sortedCaretRanges()
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let edits: [(Bool, (Int, Int), String)]
        if lines.count == carets.count {
            edits = zip(carets, lines).map { ($0.primary, $0.range, $1) }
        } else {
            edits = carets.map { ($0.primary, $0.range, s) }
        }
        applyMultiReplace(edits, kind: .other)
    }

    internal mutating func multiBackspace(word: Bool, line: Bool) {
        let kind: EditKind = (line || word) ? .deleteRun : .delete
        multiErase(kind: kind) { edit, a in
            guard a > 0 else { return (0, 0) }
            let from: Int
            if line {
                from = edit.lineStartUTF8(for: a)
            } else if word {
                from = edit.prevWord(a)
            } else if edit.hasDisplayTransforms {
                from = edit.displayBackspaceFrom(a)
            } else {
                from = edit.prevBackspaceUTF8(from: a)
            }
            return (from, a)
        }
    }

    internal mutating func multiDelete(word: Bool) {
        let kind: EditKind = word ? .deleteRun : .delete
        multiErase(kind: kind) { edit, a in
            guard a < edit.text.utf8.count else { return (a, a) }
            let to = word ? edit.nextWord(a) : (edit.hasDisplayTransforms ? edit.displayDeleteTo(a) : edit.nextGraphemeUTF8(from: a))
            return (a, to)
        }
    }

    private mutating func multiErase(kind: EditKind, collapsed: (TextEdit, Int) -> (Int, Int)) {
        syncRichInvariants()
        let carets = sortedCaretRanges()
        var edits: [(Bool, (Int, Int), String)] = []
        edits.reserveCapacity(carets.count)
        var anyDelete = false
        for (p, (a, b)) in carets {
            let r = a != b ? (a, b) : collapsed(self, a)
            if r.0 < r.1 { anyDelete = true }
            edits.append((p, r, ""))
        }
        guard anyDelete else { return }
        applyMultiReplace(edits, kind: kind)
    }

    internal mutating func multiNavigate(
        _ ev: KeyEvent,
        layout: ShapedText?,
        textSystem: TextSystem?,
        pixelScale: Float,
        primaryCol: CaretColumn
    ) {
        var secondary = secondaryCaretsStorage
        secondaryCaretsStorage.removeAll(keepingCapacity: true)

        caretColumn = primaryCol
        _ = handleKeyInner(ev, layout: layout, textSystem: textSystem, pixelScale: pixelScale, readOnly: true)
        let pAnchor = anchor
        let pFocus = cursor
        let pCol = caretColumn
        let pAff = caretAffinity

        for i in secondary.indices {
            setSelectionRaw(anchor: secondary[i].anchor, cursor: secondary[i].focus)
            caretColumn = secondary[i].column
            caretAffinity = secondary[i].affinity
            _ = handleKeyInner(ev, layout: layout, textSystem: textSystem, pixelScale: pixelScale, readOnly: true)
            secondary[i].anchor = anchor
            secondary[i].focus = cursor
            secondary[i].column = caretColumn
            secondary[i].affinity = caretAffinity
        }

        setSelectionRaw(anchor: pAnchor, cursor: pFocus)
        caretColumn = pCol
        caretAffinity = pAff
        secondaryCaretsStorage = secondary
        normalizeCarets()
    }
}
