// Bidirectional byte-offset mapping between a `TextEdit` model string and its laid-out display
// string, supporting concealed byte ranges (zero display width), arbitrary replacement text spans,
// and IME preedits (`crates/rune-edit/src/display_map/mod.rs`, upstream 226090a5e + 17b7cc5ac).

/// One model byte range whose drawn text differs from the underlying model bytes
/// (`rune_edit::DisplaySpan`).
///
/// For concealed text, `display` is empty (`display.lowerBound == display.upperBound`) while
/// `model` is not. For an IME preedit insertion, `model` may be empty while `display` spans the
/// composed bytes. For replacement text spans, both are non-empty.
public struct DisplaySpan: Sendable, Hashable, CustomStringConvertible {
    /// Byte range in the model text (on UTF-8 scalar boundaries).
    public var model: Range<Int>
    /// Byte range in the display text (empty when concealed).
    public var display: Range<Int>

    public init(model: Range<Int>, display: Range<Int>) {
        self.model = model
        self.display = display
    }

    /// Whether this span hides model bytes with zero display width (`DisplaySpan::is_concealed`).
    public var isConcealed: Bool {
        model.lowerBound < model.upperBound && display.lowerBound == display.upperBound
    }

    /// Whether this span draws non-empty replacement text for a non-empty model byte range
    /// (`DisplaySpan::is_replacement`).
    public var isReplacement: Bool {
        model.lowerBound < model.upperBound && display.lowerBound < display.upperBound
    }

    public var description: String { "DisplaySpan(model: \(model), display: \(display))" }
}

/// Bidirectional UTF-8 byte-offset map between a field's model text (`TextEdit.text`) and its
/// laid-out display text (`TextEdit.display().text`) (`rune_edit::DisplayMap`).
///
/// When no concealed ranges, replacement spans, or IME preedit are active, the map is an identity
/// map with no spans.
public struct DisplayMap: Sendable, Hashable {
    public private(set) var modelLen: Int
    public private(set) var displayLen: Int
    /// Ordered, disjoint transformed spans (`DisplayMap::spans`).
    public private(set) var spans: [DisplaySpan]
    private var preeditSpan: Int?

    /// Identity map for text of length `len` (`DisplayMap::identity`).
    public static func identity(_ len: Int) -> DisplayMap {
        DisplayMap(modelLen: len, displayLen: len, spans: [], preeditSpan: nil)
    }

    private init(modelLen: Int, displayLen: Int, spans: [DisplaySpan], preeditSpan: Int?) {
        self.modelLen = modelLen
        self.displayLen = displayLen
        self.spans = spans
        self.preeditSpan = preeditSpan
    }

    /// Build a map for `text` with `concealed` byte ranges hidden (zero display width). Ranges are
    /// clamped to UTF-8 scalar boundaries, sorted, and overlapping/touching ranges are merged
    /// (`DisplayMap::from_concealed`).
    public static func fromConcealed(_ text: String, _ concealed: [Range<Int>]) -> DisplayMap {
        let canon = DisplayTransforms.canonicalizeConcealed(text, concealed)
        if canon.isEmpty { return .identity(text.utf8.count) }
        return fromReplacements(modelLen: text.utf8.count, canon.map { ($0, 0) })
    }

    /// General constructor taking `(modelRange, displayByteLen)` replacements
    /// (`DisplayMap::from_replacements`). Sorts by `(start, end)` and merges adjacent zero-width
    /// (concealed) spans while keeping touching non-empty replacements distinct.
    public static func fromReplacements(modelLen: Int, _ replacements: [(Range<Int>, Int)]) -> DisplayMap {
        build(modelLen: modelLen, replacements, preedit: nil)
    }

    internal static func fromReplacements(
        modelLen: Int,
        _ replacements: [(Range<Int>, Int)],
        preedit: (Range<Int>, Int)?
    ) -> DisplayMap {
        build(modelLen: modelLen, replacements, preedit: preedit)
    }

    private static func build(
        modelLen: Int,
        _ replacements: [(Range<Int>, Int)],
        preedit: (Range<Int>, Int)?
    ) -> DisplayMap {
        if replacements.isEmpty && preedit == nil { return .identity(modelLen) }
        var sorted: [(s: Int, e: Int, dlen: Int, isPre: Bool)] = []
        sorted.reserveCapacity(replacements.count + (preedit == nil ? 0 : 1))
        for (r, dlen) in replacements {
            let s = min(r.lowerBound, modelLen)
            let e = min(r.upperBound, modelLen)
            if s > e || (s == e && dlen == 0) { continue }
            sorted.append((s, e, dlen, false))
        }
        if let (r, dlen) = preedit {
            let s = min(r.lowerBound, modelLen)
            let e = min(r.upperBound, modelLen)
            if s < e || dlen > 0 { sorted.append((s, e, dlen, true)) }
        }
        if sorted.isEmpty { return .identity(modelLen) }
        sorted.sort { l, r in
            if l.s != r.s { return l.s < r.s }
            if l.e != r.e { return l.e < r.e }
            if l.isPre != r.isPre { return !l.isPre }
            return !(l.dlen > 0) && (r.dlen > 0)
        }
        var spans: [DisplaySpan] = []
        spans.reserveCapacity(sorted.count)
        var preeditSpan: Int? = nil
        var modelPos = 0
        var dispPos = 0
        for item in sorted {
            let prevIsPre = !spans.isEmpty && preeditSpan == spans.count - 1
            if !item.isPre, item.dlen == 0, !prevIsPre, let last = spans.last, last.isConcealed,
               item.s <= last.model.upperBound {
                if item.e > last.model.upperBound {
                    spans[spans.count - 1].model = last.model.lowerBound..<item.e
                    modelPos = item.e
                }
                continue
            }
            if item.s < modelPos {
                if item.e <= modelPos && item.dlen == 0 { continue }
                let trimmedStart = modelPos
                let trimmedEnd = max(item.e, trimmedStart)
                if trimmedStart == trimmedEnd && item.dlen == 0 { continue }
                let dStart = dispPos
                let dEnd = dStart + item.dlen
                if item.isPre { preeditSpan = spans.count }
                spans.append(DisplaySpan(model: trimmedStart..<trimmedEnd, display: dStart..<dEnd))
                modelPos = trimmedEnd
                dispPos = dEnd
                continue
            }
            dispPos += item.s - modelPos
            let dStart = dispPos
            let dEnd = dStart + item.dlen
            if item.isPre { preeditSpan = spans.count }
            spans.append(DisplaySpan(model: item.s..<item.e, display: dStart..<dEnd))
            modelPos = item.e
            dispPos = dEnd
        }
        let displayLen = dispPos + (modelLen - modelPos)
        return DisplayMap(modelLen: modelLen, displayLen: displayLen, spans: spans, preeditSpan: preeditSpan)
    }

    /// True when display offsets match model offsets 1-to-1 (`DisplayMap::is_identity`).
    public var isIdentity: Bool { spans.isEmpty }

    /// First index in `spans` whose element does not satisfy `pred` (Rust `partition_point`).
    private func partitionPoint(_ pred: (DisplaySpan) -> Bool) -> Int {
        var lo = 0
        var hi = spans.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if pred(spans[mid]) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Map a model byte offset to its display byte offset (`DisplayMap::model_to_display`). Bytes
    /// inside a concealed or replacement span map to its leading display edge; at a zero-width
    /// insertion (such as an IME preedit) returns the offset before the inserted bytes.
    public func modelToDisplay(_ modelByte: Int) -> Int {
        modelToDisplayInner(modelByte, end: false)
    }

    /// Map a model byte offset to its display byte offset, biasing past any zero-width model
    /// insertion (or to the end of a non-empty replacement span when strictly inside it)
    /// (`DisplayMap::model_to_display_end`).
    public func modelToDisplayEnd(_ modelByte: Int) -> Int {
        modelToDisplayInner(modelByte, end: true)
    }

    private func modelToDisplayInner(_ modelByte: Int, end: Bool) -> Int {
        let m = min(max(0, modelByte), modelLen)
        if spans.isEmpty { return m }
        let idx = end
            ? partitionPoint { $0.model.upperBound <= m }
            : partitionPoint { $0.model.upperBound < m || ($0.model.upperBound == m && $0.model.lowerBound < m) }
        if idx < spans.count {
            let span = spans[idx]
            if m > span.model.lowerBound && m < span.model.upperBound {
                return end ? span.display.upperBound : span.display.lowerBound
            }
            if m == span.model.lowerBound && span.model.lowerBound == span.model.upperBound {
                return end ? span.display.upperBound : span.display.lowerBound
            }
        }
        if idx > 0 {
            let prev = spans[idx - 1]
            return prev.display.upperBound + (m - prev.model.upperBound)
        }
        return m
    }

    /// Map a display byte offset to its canonical outer-trailing model byte offset
    /// (`DisplayMap::display_to_model`): at a collapsed concealed boundary this lands after the
    /// hidden bytes; inside a non-empty replacement span it lands on `span.model.upperBound`.
    public func displayToModel(_ displayByte: Int) -> Int {
        displayToModelInner(displayByte, start: false)
    }

    /// Map a display byte offset to its outer-leading model byte offset (before any zero-width
    /// concealed span at `displayByte`, or `span.model.lowerBound` inside a replacement span)
    /// (`DisplayMap::display_to_model_start`).
    public func displayToModelStart(_ displayByte: Int) -> Int {
        displayToModelInner(displayByte, start: true)
    }

    /// Map a display byte offset to the nearer model edge when strictly inside a non-empty
    /// replacement span, and to `displayToModel` otherwise (`DisplayMap::display_to_model_nearest`).
    public func displayToModelNearest(_ displayByte: Int) -> Int {
        let d = min(max(0, displayByte), displayLen)
        if spans.isEmpty { return d }
        let idx = partitionPoint { $0.display.upperBound <= d }
        if idx < spans.count {
            let span = spans[idx]
            if d > span.display.lowerBound && d < span.display.upperBound {
                return d - span.display.lowerBound < span.display.upperBound - d
                    ? span.model.lowerBound
                    : span.model.upperBound
            }
        }
        return displayToModelInner(d, start: false)
    }

    /// Map a display byte offset while stepping `forward` (true) or backward: strictly inside a
    /// non-empty replacement span, snaps to `model.upperBound` forward and `model.lowerBound`
    /// backward so caret stepping crosses replacements atomically
    /// (`DisplayMap::display_to_model_stepping`).
    public func displayToModelStepping(_ displayByte: Int, forward: Bool) -> Int {
        let d = min(max(0, displayByte), displayLen)
        if spans.isEmpty { return d }
        let idx = partitionPoint { $0.display.upperBound <= d }
        if idx < spans.count {
            let span = spans[idx]
            if d > span.display.lowerBound && d < span.display.upperBound {
                return forward ? span.model.upperBound : span.model.lowerBound
            }
        }
        return displayToModelInner(d, start: false)
    }

    /// Model byte range of the non-empty replacement span whose display bytes contain
    /// `displayByte` (`display.lowerBound <= d < display.upperBound`), excluding any active IME
    /// preedit (`DisplayMap::replacement_at_display`).
    public func replacementAtDisplay(_ displayByte: Int) -> Range<Int>? {
        if spans.isEmpty || displayByte < 0 || displayByte >= displayLen { return nil }
        let idx = partitionPoint { $0.display.upperBound <= displayByte }
        guard idx < spans.count else { return nil }
        let span = spans[idx]
        if preeditSpan != idx && span.isReplacement
            && span.display.lowerBound <= displayByte && displayByte < span.display.upperBound {
            return span.model
        }
        return nil
    }

    private func displayToModelInner(_ displayByte: Int, start: Bool) -> Int {
        let d = min(max(0, displayByte), displayLen)
        if spans.isEmpty { return d }
        let idx = start
            ? partitionPoint { $0.display.upperBound < d || ($0.display.upperBound == d && $0.display.lowerBound < d) }
            : partitionPoint { $0.display.upperBound <= d }
        if idx < spans.count {
            let span = spans[idx]
            if d > span.display.lowerBound && d < span.display.upperBound {
                return start ? span.model.lowerBound : span.model.upperBound
            }
            if d == span.display.lowerBound && span.display.lowerBound == span.display.upperBound {
                return start ? span.model.lowerBound : span.model.upperBound
            }
        }
        if idx > 0 {
            let prev = spans[idx - 1]
            return prev.model.upperBound + (d - prev.display.upperBound)
        }
        return d
    }

    /// Map a model byte range `start..<end` onto visible display byte ranges, including any
    /// overlapped replacement span's display bytes, excluding concealed and preedit-replaced bytes,
    /// and merging contiguous display segments (`DisplayMap::map_range`).
    public func mapRange(_ start: Int, _ end: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        forEachMappedRange(start, end) { out.append($0..<$1) }
        return out
    }

    /// Stream the merged fragments of one model interval without a result array.
    internal func forEachMappedRange(_ start: Int, _ end: Int, _ emit: (Int, Int) -> Void) {
        let s = min(max(0, start), modelLen)
        let e = min(max(0, end), modelLen)
        if s >= e { return }
        if spans.isEmpty { emit(s, e); return }
        var pending: Range<Int>?
        func pushMerged(_ ds: Int, _ de: Int) {
            guard ds < de else { return }
            if let last = pending, last.upperBound == ds {
                pending = last.lowerBound..<de
            } else {
                if let last = pending { emit(last.lowerBound, last.upperBound) }
                pending = ds..<de
            }
        }
        var cur = s
        let first = partitionPoint { sp in
            sp.model.upperBound <= s && !(sp.model.lowerBound == sp.model.upperBound && sp.model.lowerBound == s)
        }
        var idx = first
        while idx < spans.count {
            let sp = spans[idx]
            if sp.model.lowerBound >= e { break }
            if sp.model.lowerBound > cur {
                let segEnd = min(sp.model.lowerBound, e)
                let ds = modelToDisplayEnd(cur)
                pushMerged(ds, ds + (segEnd - cur))
            }
            if sp.isReplacement && preeditSpan != idx && sp.model.lowerBound < e && sp.model.upperBound > s {
                pushMerged(sp.display.lowerBound, sp.display.upperBound)
            }
            if sp.model.upperBound > cur {
                cur = min(sp.model.upperBound, e)
            }
            if cur >= e { break }
            idx += 1
        }
        if cur < e {
            let ds = modelToDisplayEnd(cur)
            pushMerged(ds, ds + (e - cur))
        }
        if let pending { emit(pending.lowerBound, pending.upperBound) }
    }
}

/// One raw model byte-range replacement `at..<at + del -> ins` bytes, recorded in forward order
/// when an undo step's edits differ from its single whole-text diff span (multi-caret edits, undo
/// groups, or a prefix-drifted diff) so undo/redo rebases concealed ranges and replacements without
/// shifting into untouched spans (`display_map::edit::TransformShift`, upstream 888cd328d).
internal struct TransformShift: Sendable, Hashable {
    var at: Int
    var del: Int
    var ins: Int
}

/// Canonicalization and shifting helpers for concealed ranges and replacement text
/// (`display_map::{canonicalize_concealed, canonicalize_replacements}` and
/// `display_map::edit::{push_transform_shift, normalize_transform_shifts, join_transform_shifts}`).
internal enum DisplayTransforms {
    /// Largest UTF-8 scalar boundary of `s` at or before `i` (`str::floor_char_boundary`).
    static func floorCharBoundary(_ s: String, _ i: Int) -> Int {
        let n = s.utf8.count
        var j = min(max(0, i), n)
        if j == 0 || j == n { return j }
        HistoryText.withBytes(s) { p in
            while j > 0 && j < n && (p[j] & 0xC0) == 0x80 { j -= 1 }
        }
        return j
    }

    /// Clamp `ranges` to UTF-8 boundaries of `text`, drop empty ranges, sort, and merge
    /// overlapping or touching ranges so no adjacent invisible gaps remain.
    static func canonicalizeConcealed(_ text: String, _ ranges: [Range<Int>]) -> [Range<Int>] {
        let n = text.utf8.count
        var out: [Range<Int>] = []
        out.reserveCapacity(ranges.count)
        for r in ranges {
            let s = floorCharBoundary(text, min(r.lowerBound, n))
            let e = floorCharBoundary(text, min(r.upperBound, n))
            if s < e { out.append(s..<e) }
        }
        if out.count <= 1 { return out }
        out.sort { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
        var merged: [Range<Int>] = []
        merged.reserveCapacity(out.count)
        for r in out {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    /// Clamp replacement ranges to UTF-8 boundaries of `text`, drop empty ranges, sort stably by
    /// `(start, end)`, and drop overlapping later entries while keeping touching entries distinct.
    static func canonicalizeReplacements(_ text: String, _ replacements: [TextReplacement]) -> [TextReplacement] {
        let n = text.utf8.count
        var out: [TextReplacement] = []
        out.reserveCapacity(replacements.count)
        for rep in replacements {
            let s = floorCharBoundary(text, min(rep.range.lowerBound, n))
            let e = floorCharBoundary(text, min(rep.range.upperBound, n))
            if s < e { out.append(TextReplacement(s..<e, rep.text)) }
        }
        if out.count <= 1 { return out }
        // Stable sort by (start, end).
        let indexed = out.enumerated().sorted { l, r in
            let a = (l.element.range.lowerBound, l.element.range.upperBound)
            let b = (r.element.range.lowerBound, r.element.range.upperBound)
            return a != b ? a < b : l.offset < r.offset
        }
        var kept: [TextReplacement] = []
        kept.reserveCapacity(out.count)
        for (_, rep) in indexed {
            if let prev = kept.last, rep.range.lowerBound < prev.range.upperBound { continue }
            kept.append(rep)
        }
        return kept
    }

    /// Shift or clip raw `concealed` and `replacements` after replacing model bytes `a..<b` with
    /// `insLen` bytes (`shift_raw_transforms`). Replacements overlapped by the edit drop because
    /// their underlying model bytes changed.
    static func shiftRaw(_ concealed: inout [Range<Int>], _ replacements: inout [TextReplacement], _ a: Int, _ b: Int, _ insLen: Int) {
        let delLen = b - a
        if !concealed.isEmpty {
            var next: [Range<Int>] = []
            next.reserveCapacity(concealed.count)
            for r in concealed {
                if r.upperBound <= a {
                    next.append(r)
                } else if r.lowerBound >= b {
                    next.append((r.lowerBound - delLen + insLen)..<(r.upperBound - delLen + insLen))
                } else {
                    if r.lowerBound < a { next.append(r.lowerBound..<a) }
                    if r.upperBound > b { next.append((a + insLen)..<(r.upperBound - delLen + insLen)) }
                }
            }
            concealed = next
        }
        if !replacements.isEmpty {
            var next: [TextReplacement] = []
            next.reserveCapacity(replacements.count)
            for rep in replacements {
                if rep.range.upperBound <= a {
                    next.append(rep)
                } else if rep.range.lowerBound >= b {
                    next.append(TextReplacement((rep.range.lowerBound - delLen + insLen)..<(rep.range.upperBound - delLen + insLen), rep.text))
                }
            }
            replacements = next
        }
    }

    /// `push_transform_shift`: append `op`, folding a pure insertion that continues the last one.
    static func push(_ ops: inout [TransformShift], _ op: TransformShift) {
        if op.del == 0 && op.ins == 0 { return }
        if let last = ops.last, op.del == 0, op.at == last.at + last.ins {
            ops[ops.count - 1].ins += op.ins
            return
        }
        ops.append(op)
    }

    /// `normalize_transform_shifts`: drop `raw` when it is empty or equals the single diff span.
    static func normalize(_ raw: [TransformShift], at: Int, del: Int, ins: Int) -> [TransformShift] {
        if del == 0 && ins == 0 { return [] }
        if raw.isEmpty { return [] }
        if raw.count == 1, raw[0].at == at, raw[0].del == del, raw[0].ins == ins { return [] }
        return raw
    }

    /// `join_transform_shifts`: fold `next`'s raw shifts (or its diff span `second`) after `dst`
    /// (or this step's diff span `first`).
    static func join(_ dst: inout [TransformShift], first: TransformShift, next: [TransformShift], second: TransformShift) {
        if dst.isEmpty && next.isEmpty { return }
        if dst.isEmpty { push(&dst, first) }
        if next.isEmpty {
            push(&dst, second)
        } else {
            for op in next { push(&dst, op) }
        }
    }
}

/// One drawn replacement: model bytes `range` display as `text` without mutating the model
/// (an entry of `TextEdit::replacements`, upstream 17b7cc5ac).
public struct TextReplacement: Sendable, Hashable, CustomStringConvertible {
    public var range: Range<Int>
    public var text: String

    public init(_ range: Range<Int>, _ text: String) {
        self.range = range
        self.text = text
    }

    public init(range: Range<Int>, text: String) {
        self.range = range
        self.text = text
    }

    public var description: String { "(\(range), \(String(reflecting: text)))" }
}
