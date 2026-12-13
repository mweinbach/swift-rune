// `TextEdit` integration for concealed byte ranges, replacement text ranges, byte-order (forced
// LTR) visual mode, and display-transform rebasing on undo/redo
// (`crates/rune-edit/src/display_map/edit.rs`, upstream 226090a5e, 17b7cc5ac, 888cd328d).

extension TextEdit {
    // MARK: Public API

    /// Canonical sorted, disjoint byte ranges of `text` currently concealed from visual layout,
    /// caret stops, and accessibility. Empty by default and on secure fields (`TextEdit::concealed`).
    public var concealed: [Range<Int>] {
        isSecure ? [] : concealedStorage
    }

    /// Whether any non-empty concealed ranges are active on this non-secure field
    /// (`TextEdit::has_concealed`).
    public var hasConcealed: Bool {
        !isSecure && !concealedStorage.isEmpty
    }

    /// Replace the concealed byte ranges on `text` (clamped to scalar boundaries, sorted, and
    /// merged). Ignored on secure fields. Does not mutate `text` or record an undo step
    /// (`TextEdit::set_concealed`).
    public mutating func setConcealed(_ ranges: [Range<Int>]) {
        if isSecure {
            concealedStorage.removeAll()
            return
        }
        concealedStorage = DisplayTransforms.canonicalizeConcealed(text, ranges)
    }

    /// Builder form of `setConcealed(_:)` (`TextEdit::with_concealed`).
    public func withConcealed(_ ranges: [Range<Int>]) -> TextEdit {
        var copy = self
        copy.setConcealed(ranges)
        return copy
    }

    /// Remove all concealed ranges (`TextEdit::clear_concealed`).
    public mutating func clearConcealed() {
        concealedStorage.removeAll()
    }

    /// Canonical sorted, disjoint replacement text drawn in place of `text` ranges without
    /// mutating `text`. Empty by default and on secure fields (`TextEdit::replacements`).
    public var replacements: [TextReplacement] {
        isSecure ? [] : replacementStorage
    }

    /// Whether any range replacements are active on this non-secure field
    /// (`TextEdit::has_replacements`).
    public var hasReplacements: Bool {
        !isSecure && !replacementStorage.isEmpty
    }

    /// Whether any concealed or replacement display transforms are active on this non-secure field
    /// (`TextEdit::has_display_transforms`).
    public var hasDisplayTransforms: Bool {
        !isSecure && (!concealedStorage.isEmpty || !replacementStorage.isEmpty)
    }

    /// Whether the display can use the model text verbatim. A revealed secure
    /// field still uses the guarded display path, as does any open composition.
    public var isDirectDisplay: Bool {
        !isSecure && !hasDisplayTransforms && !isComposing
    }

    /// Replace the drawn replacement text ranges on `text` (clamped to scalar boundaries, sorted,
    /// overlapping later entries skipped, touching entries kept distinct). Ignored on secure
    /// fields. Does not mutate `text` or record an undo step (`TextEdit::set_replacements`).
    public mutating func setReplacements(_ replacements: [TextReplacement]) {
        if isSecure {
            replacementStorage.removeAll()
            return
        }
        replacementStorage = DisplayTransforms.canonicalizeReplacements(text, replacements)
    }

    /// `setReplacements(_:)` taking `(modelRange, replacementText)` pairs.
    public mutating func setReplacements(_ pairs: [(Range<Int>, String)]) {
        setReplacements(pairs.map { TextReplacement($0.0, $0.1) })
    }

    /// Builder form of `setReplacements(_:)` (`TextEdit::with_replacements`).
    public func withReplacements(_ replacements: [TextReplacement]) -> TextEdit {
        var copy = self
        copy.setReplacements(replacements)
        return copy
    }

    /// Builder form of `setReplacements(_:)` taking `(modelRange, replacementText)` pairs.
    public func withReplacements(_ pairs: [(Range<Int>, String)]) -> TextEdit {
        var copy = self
        copy.setReplacements(pairs)
        return copy
    }

    /// Remove all replacement text ranges (`TextEdit::clear_replacements`).
    public mutating func clearReplacements() {
        replacementStorage.removeAll()
    }

    /// Whether this field draws strictly left-to-right in logical byte order, bypassing UAX #9
    /// bidi reordering (`TextEdit::is_byte_order`). Off by default.
    public var isByteOrder: Bool { byteOrderStorage }

    /// Enable or disable strict left-to-right byte-order drawing, ignoring RTL script reordering
    /// and explicit bidi controls such as U+202E (`TextEdit::set_byte_order`).
    public mutating func setByteOrder(_ on: Bool) {
        byteOrderStorage = on
    }

    /// Builder form of `setByteOrder(_:)` (`TextEdit::byte_order`).
    public func byteOrder(_ on: Bool) -> TextEdit {
        var copy = self
        copy.byteOrderStorage = on
        return copy
    }

    // MARK: Display text & map

    /// Sorted, disjoint `(modelRange, displayString)` entries merging concealed ranges and
    /// replacements. Concealed ranges take precedence over overlapping replacements, adjacent
    /// zero-width entries merge, and touching non-empty replacements remain distinct atomic units
    /// (`TextEdit::active_transforms`).
    internal func activeTransforms() -> [(range: Range<Int>, text: String)] {
        guard !isSecure, let cache = plainMapCache else { return [] }
        let concealed = cache.concealed, replacements = cache.replacements
        var merged: [(range: Range<Int>, text: String)] = []
        merged.reserveCapacity(concealed.count + replacements.count)
        func append(_ range: Range<Int>, _ text: String) {
            if text.isEmpty, let last = merged.last, last.text.isEmpty,
               range.lowerBound <= last.range.upperBound {
                merged[merged.count - 1].range = last.range.lowerBound..<max(last.range.upperBound, range.upperBound)
            } else {
                merged.append((range, text))
            }
        }
        // Both inputs are canonical. A single forward pass is sufficient even
        // when one concealed block contains hundreds of replacement tokens.
        var next = 0
        for hidden in concealed {
            while next < replacements.count, replacements[next].range.lowerBound < hidden.upperBound {
                let rep = replacements[next]
                if rep.range.upperBound <= hidden.lowerBound { append(rep.range, rep.text) }
                next += 1
            }
            append(hidden, "")
        }
        for rep in replacements[next...] { append(rep.range, rep.text) }
        return merged
    }

    /// Bidirectional model <-> display byte-offset map for the field's current text, concealed
    /// ranges, replacement ranges, and any active IME preedit (`TextEdit::display_map`). Identity
    /// when no transforms or preedit are active, and for secure fields (whose masking uses
    /// `displayIndex(forUTF8Offset:)` / `modelIndex(_:)`).
    public func displayMap() -> DisplayMap {
        displayMapCow()
    }

    /// Share the span buffer with frame copies. Updating the preedit, transforms
    /// or selected range can never change the offsets in an earlier result.
    public func displayMapCow() -> DisplayMap {
        if isSecure { return .identity(textByteCount) }
        guard let cache = preeditMapCache, let count = preeditByteCount else { return displayMapPlain() }
        let selection = selectedUTF8Range
        return cache.map(length: textByteCount, selection: selection) {
            buildPreeditMap(selection, count)
        }
    }

    private func buildPreeditMap(_ sel: Range<Int>, _ preLen: Int) -> DisplayMap {
        let n = textByteCount
        let transforms = activeTransforms()
        var pairs: [(Range<Int>, Int)] = []
        pairs.reserveCapacity(transforms.count + 1)
        for t in transforms {
            let r = t.range
            if r.upperBound <= sel.lowerBound || r.lowerBound >= sel.upperBound {
                pairs.append((r, t.text.utf8.count))
            } else if t.text.isEmpty {
                if r.lowerBound < sel.lowerBound { pairs.append((r.lowerBound..<sel.lowerBound, 0)) }
                if r.upperBound > sel.upperBound { pairs.append((sel.upperBound..<r.upperBound, 0)) }
            }
        }
        return .fromReplacements(modelLen: n, pairs, preedit: (sel, preLen))
    }

    /// Plain (no IME preedit) display map used by offset/hit-test helpers when replacements are
    /// active (`TextEdit::display_map_plain`).
    internal func displayMapPlain() -> DisplayMap {
        let n = textByteCount
        guard !isSecure, let cache = plainMapCache else { return .identity(n) }
        return cache.map(length: n) {
            .fromReplacements(modelLen: n, activeTransforms().map { ($0.range, $0.text.utf8.count) })
        }
    }

    /// Display text with concealed ranges omitted and replacement ranges substituted, without any
    /// IME preedit spliced in (`TextEdit::display_plain`).
    public func displayPlain() -> String {
        if isSecure { return displayString }
        if !hasDisplayTransforms { return text }
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var cur = 0
        for t in activeTransforms() {
            if t.range.lowerBound > cur { out += HistoryText.slice(text, cur, t.range.lowerBound) }
            out += t.text
            cur = t.range.upperBound
        }
        if cur < text.utf8.count { out += HistoryText.slice(text, cur, text.utf8.count) }
        return out
    }

    private func appendVisibleSlice(_ out: inout String, _ start: Int, _ end: Int, _ transforms: [(range: Range<Int>, text: String)]) {
        guard start < end else { return }
        var cur = start
        for t in transforms {
            let r = t.range
            if r.upperBound <= start { continue }
            if r.lowerBound >= end { break }
            if r.lowerBound >= start && r.upperBound <= end {
                if r.lowerBound > cur { out += HistoryText.slice(text, cur, r.lowerBound) }
                out += t.text
                cur = r.upperBound
            } else if t.text.isEmpty {
                if r.lowerBound > cur { out += HistoryText.slice(text, cur, min(r.lowerBound, end)) }
                cur = min(r.upperBound, end)
            }
            if cur >= end { break }
        }
        if cur < end { out += HistoryText.slice(text, cur, end) }
    }

    /// The text to lay out: committed text with concealed ranges omitted, replacement ranges
    /// substituted, and any preedit spliced in at the caret, plus the byte range of the preedit
    /// within it (`TextEdit::display`).
    public func display() -> (text: String, preedit: Range<Int>?) {
        if isSecure && !isRevealed { return (displayString, nil) }
        let sel = selectedUTF8Range
        if !hasDisplayTransforms {
            guard let pre = preedit else { return (text, nil) }
            var s = HistoryText.slice(text, 0, sel.lowerBound)
            s += pre.text
            s += HistoryText.slice(text, sel.upperBound, text.utf8.count)
            return (s, sel.lowerBound..<(sel.lowerBound + pre.text.utf8.count))
        }
        guard let pre = preedit else { return (displayPlain(), nil) }
        let transforms = activeTransforms()
        var s = ""
        appendVisibleSlice(&s, 0, sel.lowerBound, transforms)
        let preStart = s.utf8.count
        s += pre.text
        let preEnd = s.utf8.count
        appendVisibleSlice(&s, sel.upperBound, text.utf8.count, transforms)
        return (s, preStart..<preEnd)
    }

    /// Display byte offset where an active IME preedit begins, accounting for display transforms
    /// before the selection start (`TextEdit::display_preedit_start`).
    public func displayPreeditStart() -> Int {
        let a = selectedUTF8Range.lowerBound
        guard hasDisplayTransforms else { return a }
        var disp = 0
        var cur = 0
        for t in activeTransforms() {
            let r = t.range
            if r.upperBound <= a {
                disp += (r.lowerBound - cur) + t.text.utf8.count
                cur = r.upperBound
            } else if r.lowerBound < a {
                disp += r.lowerBound - cur
                cur = a
                break
            } else {
                break
            }
        }
        return disp + (a - cur)
    }

    /// Soft-break line indices mapped into `display().text` when whole lines are concealed
    /// (`TextEdit::display_soft_breaks`).
    public func displaySoftBreaks() -> [Int] {
        if softBreaks.isEmpty || !hasDisplayTransforms { return softBreaks }
        let disp = display().text
        let map = displayMap()
        var out: [Int] = []
        var lineIdx = 0
        for (i, b) in disp.utf8.enumerated() where b == 0x0A {
            lineIdx += 1
            let ml = lineIndexOfUTF8(map.displayToModel(i + 1))
            if softBreaks.contains(ml) { out.append(lineIdx) }
        }
        return out
    }

    // MARK: Offset mapping

    /// Zero-allocation model -> display mapping over concealed ranges alone.
    internal func concealedModelToDisplay(_ byte: Int) -> Int {
        let m = min(max(0, byte), text.utf8.count)
        var hidden = 0
        for r in concealedStorage {
            if r.upperBound <= m {
                hidden += r.count
            } else if r.lowerBound < m {
                hidden += m - r.lowerBound
                break
            } else {
                break
            }
        }
        return m - hidden
    }

    /// Zero-allocation display -> model mapping over concealed ranges alone (trailing edge).
    internal func concealedDisplayToModel(_ byte: Int) -> Int {
        var m = max(0, byte)
        for r in concealedStorage {
            if r.lowerBound <= m { m += r.count } else { break }
        }
        return min(m, text.utf8.count)
    }

    internal func transformModelToDisplay(_ byte: Int) -> Int {
        if !hasDisplayTransforms { return min(max(0, byte), text.utf8.count) }
        if replacementStorage.isEmpty { return concealedModelToDisplay(byte) }
        return displayMapPlain().modelToDisplay(byte)
    }

    internal func transformModelToDisplayEnd(_ byte: Int) -> Int {
        if !hasDisplayTransforms { return min(max(0, byte), text.utf8.count) }
        if replacementStorage.isEmpty { return concealedModelToDisplay(byte) }
        return displayMapPlain().modelToDisplayEnd(byte)
    }

    internal func transformDisplayToModel(_ byte: Int) -> Int {
        if !hasDisplayTransforms { return min(max(0, byte), text.utf8.count) }
        if replacementStorage.isEmpty { return concealedDisplayToModel(byte) }
        return displayMapPlain().displayToModel(byte)
    }

    /// Model byte offset for display byte `byte` of the drawn text (`TextEdit::model_index`):
    /// bullets back to scalars on a hidden secure field, and through concealed/replacement
    /// transforms (trailing edge) otherwise.
    public func modelIndex(_ byte: Int) -> Int {
        if isSecure && !isRevealed {
            if multiline { return text.utf8.count }
            let bullets = max(0, byte) / "•".utf8.count
            var idx = 0
            for (n, scalar) in text.unicodeScalars.enumerated() {
                if n == bullets { return idx }
                idx += scalar.utf8.count
            }
            return text.utf8.count
        }
        if hasDisplayTransforms { return transformDisplayToModel(byte) }
        return min(max(0, byte), text.utf8.count)
    }

    /// Display -> model mapping biased to the leading edge: before any zero-width concealed span
    /// at `byte`, or `span.model.lowerBound` when strictly inside a replacement
    /// (`TextEdit::model_index_start`).
    public func modelIndexStart(_ byte: Int) -> Int {
        if !hasDisplayTransforms { return modelIndex(byte) }
        if replacementStorage.isEmpty {
            var m = max(0, byte)
            for r in concealedStorage {
                if r.lowerBound < m { m += r.count } else { break }
            }
            return min(m, text.utf8.count)
        }
        return displayMapPlain().displayToModelStart(byte)
    }

    /// Display -> model mapping snapping strictly inside a replacement span to its nearer model
    /// edge, for pointer hit-testing and Up/Down line moves (`TextEdit::model_index_nearest`).
    public func modelIndexNearest(_ byte: Int) -> Int {
        if !hasReplacements { return modelIndex(byte) }
        return displayMapPlain().displayToModelNearest(byte)
    }

    /// Display -> model mapping while stepping `forward` or backward across visual clusters so
    /// stepping into a replacement crosses it atomically (`TextEdit::model_index_stepping`).
    internal func modelIndexStepping(_ byte: Int, forward: Bool) -> Int {
        if !hasReplacements { return modelIndex(byte) }
        return displayMapPlain().displayToModelStepping(byte, forward: forward)
    }

    /// Model byte range of the non-empty replacement whose display bytes contain display byte
    /// `byte`, used by double-click word selection (`TextEdit::replacement_at_display`).
    public func replacementAtDisplay(_ byte: Int) -> Range<Int>? {
        if !hasReplacements { return nil }
        return displayMapPlain().replacementAtDisplay(byte)
    }

    /// Display byte range of model selection `a..b` (`TextEdit::display_selection_range`): a
    /// selection covering part of a replacement draws over all of it.
    public func displaySelectionRange(_ a: Int, _ b: Int) -> (Int, Int) {
        if isHiddenMultiline {
            return (a == b || text.isEmpty) ? (0, 0) : (0, Self.multilineSecureMask.utf8.count)
        }
        if a == b || !hasReplacements {
            return (displayIndex(forUTF8Offset: a), displayIndex(forUTF8Offset: b))
        }
        if a < b {
            return (transformModelToDisplay(a), transformModelToDisplayEnd(b))
        }
        return (transformModelToDisplayEnd(a), transformModelToDisplay(b))
    }

    /// Non-empty replacement display byte ranges (atomic word units alongside pills).
    internal func displayReplacementRanges() -> [(Int, Int)] {
        if !hasReplacements { return [] }
        return displayMapPlain().spans.filter(\.isReplacement).map { ($0.display.lowerBound, $0.display.upperBound) }
    }

    /// The model range of the replacement covering model byte `byte` (`start <= byte < end`).
    internal func replacementRangeAround(_ byte: Int) -> Range<Int>? {
        guard hasReplacements else { return nil }
        let concealedHit = concealedStorage.contains { $0.lowerBound <= byte && byte < $0.upperBound }
        if concealedHit { return nil }
        return replacementStorage.first { $0.range.lowerBound <= byte && byte < $0.range.upperBound }?.range
    }

    // MARK: Caret stops

    private static func partitionPoint(_ ts: [(range: Range<Int>, text: String)], _ pred: ((range: Range<Int>, text: String)) -> Bool) -> Int {
        var lo = 0
        var hi = ts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if pred(ts[mid]) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Transform range strictly containing `byte` (`start < byte < end`).
    internal func transformAround(_ byte: Int) -> (Int, Int)? {
        if !hasDisplayTransforms { return nil }
        let ts = activeTransforms()
        let idx = Self.partitionPoint(ts) { $0.range.upperBound <= byte }
        guard idx < ts.count else { return nil }
        let r = ts[idx].range
        return (r.lowerBound < byte && byte < r.upperBound) ? (r.lowerBound, r.upperBound) : nil
    }

    private func transformEnding(at byte: Int) -> (Int, Int)? {
        if !hasDisplayTransforms || byte == 0 { return nil }
        let ts = activeTransforms()
        let idx = Self.partitionPoint(ts) { $0.range.upperBound < byte }
        guard idx < ts.count, ts[idx].range.upperBound == byte else { return nil }
        return (ts[idx].range.lowerBound, ts[idx].range.upperBound)
    }

    private func transformStarting(at byte: Int) -> (Int, Int)? {
        if !hasDisplayTransforms { return nil }
        let ts = activeTransforms()
        let idx = Self.partitionPoint(ts) { $0.range.lowerBound < byte }
        guard idx < ts.count, ts[idx].range.lowerBound == byte else { return nil }
        return (ts[idx].range.lowerBound, ts[idx].range.upperBound)
    }

    /// Snap `byte` out of any concealed or replacement range that strictly contains it.
    internal func outOfDisplayTransform(_ byte: Int, forward: Bool) -> Int {
        guard let (s, e) = transformAround(byte) else { return byte }
        return forward ? e : s
    }

    private func skipZeroWidthForward(_ ts: [(range: Range<Int>, text: String)], _ start: Int) -> Int {
        var byte = start
        while true {
            let idx = Self.partitionPoint(ts) { $0.range.upperBound <= byte }
            if idx < ts.count, ts[idx].text.isEmpty, ts[idx].range.lowerBound <= byte, byte < ts[idx].range.upperBound {
                byte = ts[idx].range.upperBound
            } else {
                return byte
            }
        }
    }

    private func skipZeroWidthBackward(_ ts: [(range: Range<Int>, text: String)], _ start: Int) -> Int {
        var byte = start
        while byte > 0 {
            let idx = Self.partitionPoint(ts) { $0.range.upperBound < byte }
            if idx < ts.count, ts[idx].text.isEmpty, ts[idx].range.lowerBound < byte, byte <= ts[idx].range.upperBound {
                byte = ts[idx].range.lowerBound
            } else {
                return byte
            }
        }
        return 0
    }

    /// Step one visible grapheme or atomic replacement forward from `pos`, skipping zero-width
    /// concealed ranges transparently (`TextEdit::next_visible_char`).
    internal func nextVisibleChar(_ pos: Int) -> Int {
        let n = text.utf8.count
        if !hasDisplayTransforms { return nextGraphemeUTF8(from: pos) }
        let ts = activeTransforms()
        let p = skipZeroWidthForward(ts, min(max(0, pos), n))
        if p >= n { return n }
        let idx = Self.partitionPoint(ts) { $0.range.upperBound <= p }
        if idx < ts.count, !ts[idx].text.isEmpty, ts[idx].range.lowerBound <= p, p < ts[idx].range.upperBound {
            return skipZeroWidthForward(ts, ts[idx].range.upperBound)
        }
        let visEnd = idx < ts.count ? ts[idx].range.lowerBound : n
        let step = min(nextGraphemeUTF8(from: p), visEnd)
        return skipZeroWidthForward(ts, step > p ? step : visEnd)
    }

    /// Step one visible grapheme or atomic replacement backward from `pos`, skipping zero-width
    /// concealed ranges transparently (`TextEdit::prev_visible_char`).
    internal func prevVisibleChar(_ pos: Int) -> Int {
        if !hasDisplayTransforms { return prevGraphemeUTF8(from: pos) }
        let ts = activeTransforms()
        let start = min(max(0, pos), text.utf8.count)
        let p = skipZeroWidthBackward(ts, start)
        if p == 0 { return start }
        let idx = Self.partitionPoint(ts) { $0.range.upperBound < p }
        if idx < ts.count, !ts[idx].text.isEmpty, ts[idx].range.lowerBound < p, p <= ts[idx].range.upperBound {
            return ts[idx].range.lowerBound
        }
        let prevIdx = Self.partitionPoint(ts) { $0.range.upperBound <= p }
        let visStart = prevIdx > 0 ? ts[prevIdx - 1].range.upperBound : 0
        return max(prevGraphemeUTF8(from: p), visStart)
    }

    /// Snap primary caret/selection endpoints out of any concealed or replacement interior
    /// (`TextEdit::snap_to_display_transforms`).
    internal mutating func snapToDisplayTransforms() {
        guard hasDisplayTransforms else { return }
        let (a, f) = snapPairToDisplayTransforms(anchor, cursor)
        if a != anchor || f != cursor { setSelectionRaw(anchor: a, cursor: f) }
    }

    internal func snapPairToDisplayTransforms(_ anchorIn: Int, _ focusIn: Int) -> (Int, Int) {
        guard hasDisplayTransforms else { return (anchorIn, focusIn) }
        if anchorIn == focusIn {
            if let (s, e) = transformAround(focusIn) {
                let to = focusIn - s < e - focusIn ? s : e
                return (to, to)
            }
            return (anchorIn, focusIn)
        }
        let forward = focusIn > anchorIn
        return (outOfDisplayTransform(anchorIn, forward: !forward), outOfDisplayTransform(focusIn, forward: forward))
    }

    /// Backspace start offset for a collapsed caret at `a`, deleting an immediately preceding
    /// concealed or replacement range as one atomic unit, like a pill
    /// (`TextEdit::display_backspace_from`).
    internal func displayBackspaceFrom(_ a: Int) -> Int {
        if let (rs, _) = transformEnding(at: a) { return rs }
        return outOfDisplayTransform(prevBackspaceUTF8(from: a), forward: false)
    }

    /// Forward-delete end offset for a collapsed caret at `a`, deleting an immediately following
    /// concealed or replacement range as one atomic unit (`TextEdit::display_delete_to`).
    internal func displayDeleteTo(_ a: Int) -> Int {
        if let (_, re) = transformStarting(at: a) { return re }
        return outOfDisplayTransform(nextGraphemeUTF8(from: a), forward: true)
    }

    /// Visual line edge of the caret over the display text when no layout is at hand
    /// (`TextEdit::line_edge` display-transform branch).
    internal func displayLineEdge(end: Bool) -> Int {
        let disp = Array(displayPlain().utf8)
        let d = min(transformModelToDisplay(cursor), disp.count)
        var edge: Int
        if end {
            edge = d
            while edge < disp.count && disp[edge] != 0x0A { edge += 1 }
        } else {
            edge = d
            while edge > 0 && disp[edge - 1] != 0x0A { edge -= 1 }
        }
        return transformDisplayToModel(edge)
    }

    // MARK: Keeping transforms in step with the text

    /// Clear transforms on secure fields and re-canonicalize them against `text` otherwise
    /// (`sync_invariants` display-transform part).
    internal mutating func syncDisplayTransforms() {
        if isSecure {
            if !concealedStorage.isEmpty { concealedStorage.removeAll() }
            if !replacementStorage.isEmpty { replacementStorage.removeAll() }
            return
        }
        canonicalizeDisplayTransforms()
    }

    private mutating func canonicalizeDisplayTransforms() {
        guard let cache = plainMapCache else { return }
        installCanonicalDisplayTransforms(cache.concealed, cache.replacements)
    }

    private mutating func installCanonicalDisplayTransforms(
        _ hidden: [Range<Int>], _ replacements: [TextReplacement]
    ) {
        installDisplayTransforms(
            DisplayTransforms.canonicalizeConcealed(text, hidden),
            DisplayTransforms.canonicalizeReplacements(text, replacements)
        )
    }

    /// Model bytes `a..<b` were just replaced with `insLen` bytes: shift or clip concealed ranges
    /// and replacements (`shift_display_transforms_for_replace`) and log the raw shift for the
    /// open undo step (`record_group_shift` / `record_change_with_shifts`).
    internal mutating func noteTextReplace(_ a: Int, _ b: Int, _ insLen: Int) {
        if !concealedStorage.isEmpty || !replacementStorage.isEmpty {
            var hidden = concealedStorage, replacements = replacementStorage
            DisplayTransforms.shiftRaw(&hidden, &replacements, a, b, insLen)
            installCanonicalDisplayTransforms(hidden, replacements)
        }
        guard !isSecure, b - a > 0 || insLen > 0 else { return }
        if transformShiftLog.count >= 4096 {
            resetTransformShiftLog()
        }
        transformShiftLog.append(TransformShift(at: a, del: b - a, ins: insLen))
    }

    /// The raw shifts recorded since `snapshot` was taken, folded (`push_transform_shift`).
    internal func transformShifts(since snapshot: Snapshot) -> [TransformShift] {
        guard snapshot.shiftGeneration == transformShiftGeneration,
              snapshot.shiftStart <= transformShiftLog.count else { return [] }
        var out: [TransformShift] = []
        for op in transformShiftLog[snapshot.shiftStart...] {
            DisplayTransforms.push(&out, op)
        }
        return out
    }

    internal mutating func resetTransformShiftLog() {
        if !transformShiftLog.isEmpty { transformShiftLog.removeAll(keepingCapacity: true) }
        transformShiftGeneration &+= 1
    }

    /// Rebase concealed ranges and replacements on history undo (`reverse`) or redo, using `ops`
    /// when present or the single replaced span `(at..<at + del) -> ins` otherwise
    /// (`shift_display_transforms_for_restore`, upstream 888cd328d).
    internal mutating func shiftDisplayTransformsForRestore(_ span: (at: Int, del: Int, ins: Int), _ ops: [TransformShift], reverse: Bool) {
        guard let cache = plainMapCache else { return }
        var hidden = cache.concealed, replacements = cache.replacements
        if ops.isEmpty {
            if span.del > 0 || span.ins > 0 {
                DisplayTransforms.shiftRaw(&hidden, &replacements, span.at, span.at + span.del, span.ins)
                installCanonicalDisplayTransforms(hidden, replacements)
            }
            return
        }
        if reverse {
            for op in ops.reversed() {
                DisplayTransforms.shiftRaw(&hidden, &replacements, op.at, op.at + op.ins, op.del)
            }
        } else {
            for op in ops {
                DisplayTransforms.shiftRaw(&hidden, &replacements, op.at, op.at + op.del, op.ins)
            }
        }
        installCanonicalDisplayTransforms(hidden, replacements)
    }
}
