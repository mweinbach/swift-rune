import Foundation
#if canImport(CoreText)
import CoreText
#endif

// MARK: - Direction Keys (crates/rune/src/edit/direction_keys.rs)

/// Text reading direction (`rune::el::Flow`).
public enum TextFlow: String, Sendable, Hashable, Codable {
    case ltr
    case rtl
}

/// The direction a field's lines read in (`rune::edit::FieldDir`).
public enum FieldDir: Sendable, Hashable {
    /// As its text and the element give it.
    case natural
    /// Set by Ctrl+Shift: every line, whatever its words.
    case forced(TextFlow)
}

/// How far the Ctrl+Shift direction chord has gone (`rune::edit::DirChord`).
public enum DirChord: Sendable, Equatable {
    case idle
    /// Ctrl is down, nothing else.
    case ctrl
    /// Ctrl and one Shift are down, nothing else: its release sets the direction.
    case armed(KeySide)
}

/// Steps the Ctrl+Left/Right Shift field-direction chord (`direction_keys.rs:36`).
/// Active on Windows only, matching Chrome (`InputMethodWinBase`).
public func stepDirChord(
    _ state: DirChord,
    modifier: ModifierKey,
    pressed: Bool,
    ctrl: Bool,
    shift: Bool,
    platform: KeyPlatform = .current
) -> (DirChord, TextFlow?) {
    guard platform == .windows else { return (.idle, nil) }
    switch (state, modifier, pressed) {
    case (.idle, .controlLeft, true), (.idle, .controlRight, true):
        // Shift first, then Ctrl, does not arm it (matching Chrome's InputMethodWinBase).
        return !shift ? (.ctrl, nil) : (.idle, nil)
    case (.ctrl, .shiftLeft, true) where ctrl:
        return (.armed(.left), nil)
    case (.ctrl, .shiftRight, true) where ctrl:
        return (.armed(.right), nil)
    case (.armed(let side), .shiftLeft, false),
         (.armed(let side), .shiftRight, false),
         (.armed(let side), .controlLeft, false),
         (.armed(let side), .controlRight, false):
        return (.idle, side == .left ? .ltr : .rtl)
    case (.armed, _, true):
        return (.idle, nil)
    case (.ctrl, .controlLeft, false), (.ctrl, .controlRight, false):
        return (ctrl ? .ctrl : .idle, nil)
    case (.ctrl, .controlLeft, true), (.ctrl, .controlRight, true):
        return (.ctrl, nil)
    case (.ctrl, _, true):
        // Any other modifier pressed while Ctrl is held (Alt, Super, Fn) disarms the chord.
        return (.idle, nil)
    case (.ctrl, _, false):
        return (.ctrl, nil)
    default:
        return (.idle, nil)
    }
}

extension TextEdit {
    /// The direction Ctrl+Shift set, if it set one (`direction_keys.rs:58`).
    public var forcedDir: TextFlow? {
        switch dir {
        case .natural: return nil
        case .forced(let flow): return flow
        }
    }

    /// Sets every line's direction, as Ctrl+Shift does (`direction_keys.rs:66`).
    public mutating func forceDir(_ flow: TextFlow) {
        dir = .forced(flow)
    }

    /// Clears a direction forced by Ctrl+Shift, returning the field to its natural direction
    /// while keeping its text and undo history (`direction_keys.rs:87`).
    public mutating func clearDir() {
        dir = .natural
    }
}

// MARK: - Caret Motion & Word Stepping (crates/rune/src/edit/caret_motion.rs)

/// How Left/Right arrows move through a field's text (`caret_motion.rs:138`).
public enum CaretMotion: Sendable, Equatable {
    /// By character or word in the text's order (only LTR runs, or a hidden secret).
    case logical
    /// Across the line as drawn: the text holds right-to-left runs.
    case visual

    /// Determines logical vs visual caret stepping for `shaped` text (`caret_motion.rs:146`).
    public static func of(_ shaped: ShapedText, hidden: Bool) -> CaretMotion {
        if hidden { return .logical }
        if shaped.forcedDirection == .rtl { return .visual }
        // A paragraph laid out right to left (`layout.is_rtl()`).
        if shaped.lineIsRTL.contains(true) || !shaped.portableBidiCells.isEmpty { return .visual }
        #if canImport(CoreText) && canImport(CoreGraphics)
        for rec in shaped.lineStrings {
            if TextSystem.isRTLParagraph(rec.text) {
                return .visual
            }
            if let ctLine = rec.ctLine, let runs = CTLineGetGlyphRuns(ctLine) as? [CTRun] {
                for run in runs where CTRunGetStatus(run).contains(.rightToLeft) {
                    return .visual
                }
            }
        }
        return .logical
        #else
        for line in shaped.portableLines where TextSystem.isRTLParagraph(line.text) {
            return .visual
        }
        return .logical
        #endif
    }
}

/// Which way, and how far, one arrow press moves (`caret_motion.rs:154`).
public enum CaretArrow: Sendable, Equatable {
    case left
    case right
    case wordLeft
    case wordRight
}

/// Where an arrow press lands across the drawn line (`caret_motion.rs:191`).
public enum CaretLanding: Sendable, Equatable {
    case at(Int, TextAffinity)
    case edge
}

#if canImport(CoreText) && canImport(CoreGraphics)
extension CTLine {
    internal var hasMixedRunDirections: Bool {
        guard let runs = CTLineGetGlyphRuns(self) as? [CTRun], let first = runs.first else { return false }
        let rtl = CTRunGetStatus(first).contains(.rightToLeft)
        return runs.dropFirst().contains { CTRunGetStatus($0).contains(.rightToLeft) != rtl }
    }

    /// A trailing edge's index is the last UTF-16 unit of the cluster. Consumers use insertion indices.
    internal func enumerateInsertionOffsets(_ visit: @escaping (Int, Bool, CGFloat) -> Bool) {
        CTLineEnumerateCaretOffsets(self) { x, index, leading, stop in
            if visit(leading ? index : index + 1, leading, CGFloat(x)) { stop.pointee = true }
        }
    }

    internal func insertionOffset(at utf16: Int, upstream: Bool) -> CGFloat {
        var secondary: CGFloat = 0
        var offset = CTLineGetOffsetForStringIndex(self, utf16, &secondary)
        if offset != secondary {
            enumerateInsertionOffsets { index, leading, x in
                guard index == utf16 else { return false }
                offset = x
                return leading != upstream
            }
        }
        return offset
    }
}

extension ShapedText {
    /// Visual grapheme cells in native device pixels, keyed by their authored UTF-8 ranges.
    internal func coreTextVisualCells(on row: Int, in ctLine: CTLine) -> [PortableCaretCell] {
        let rec = lineStrings[row]
        var offsets: [Int: SIMD2<Float>] = [:]
        ctLine.enumerateInsertionOffsets { index, leading, x in
            offsets[index, default: SIMD2(repeating: .nan)][leading ? 0 : 1] = Float(x)
            return false
        }
        func x(at index: Int, leading: Bool) -> Float {
            if let pair = offsets[index] {
                let preferred = leading ? pair.x : pair.y
                if preferred.isFinite { return preferred }
                let alternate = leading ? pair.y : pair.x
                if alternate.isFinite { return alternate }
            }
            return Float(CTLineGetOffsetForStringIndex(ctLine, index, nil))
        }
        let nativeStart = CTLineGetStringRange(ctLine).location
        let map = markerMap
        let meta = map.lines.indices.contains(row) ? map.lines[row] : nil
        func nativeIndex(for localU16: Int) -> Int {
            if let meta, !map.entries.isEmpty {
                let absolute = map.shapedU16(forAuthU16: meta.authU16Start + localU16)
                let clamped = min(max(absolute, meta.shapedU16Start), meta.shapedU16End)
                return nativeStart + clamped - meta.shapedU16Start
            }
            return nativeStart + localU16
        }
        var cells: [PortableCaretCell] = []
        var utf8 = rec.utf8Start
        var u16 = 0
        for ch in rec.text {
            let leading = x(at: nativeIndex(for: u16), leading: true)
            u16 += ch.utf16.count
            let trailing = x(at: nativeIndex(for: u16), leading: false)
            let end = utf8 + ch.utf8.count
            cells.append(PortableCaretCell(range: utf8..<end, left: min(leading, trailing),
                                          width: abs(trailing - leading), rtl: leading > trailing,
                                          space: ch == " " || ch == "\u{A0}"))
            utf8 = end
        }
        cells.sort { ($0.left, $0.range.lowerBound) < ($1.left, $1.range.lowerBound) }
        return cells
    }
}
#endif

public enum CaretVisualStepper: Sendable {
    internal struct VisualLine {
        var text: String
        var utf8Start: Int
        var flow: TextFlow
        var cells: [PortableCaretCell]
        var caretX: Float

        var wordBreaks: Set<Int> {
            TextSegmenter.visualBreaks(text)
        }

        func neighbor(right: Bool) -> Int? {
            right ? cells.firstIndex { $0.left + $0.width > caretX + 0.001 }
                  : cells.lastIndex { $0.left < caretX - 0.001 }
        }
    }

    /// Computes visual bidi Left/Right/WordLeft/WordRight movement inside `shaped` (`caret_motion.rs:204`).
    public static func visualIn(
        _ shaped: ShapedText,
        at utf8Offset: Int,
        side: TextAffinity,
        arrow: CaretArrow,
        hidden: Bool
    ) -> (CaretLanding, TextFlow)? {
        guard CaretMotion.of(shaped, hidden: hidden) == .visual else { return nil }
        guard let line = visualLine(in: shaped, at: utf8Offset, side: side) else {
            return (.edge, shaped.forcedDirection ?? .ltr)
        }
        if line.flow == .rtl && line.cells.contains(where: { !$0.rtl }) {
            return primaryIn(shaped, at: utf8Offset, side: side, arrow: arrow, hidden: hidden)
        }
        let right = arrow == .right || arrow == .wordRight
        guard var index = line.neighbor(right: right) else { return (.edge, line.flow) }
        if arrow == .wordLeft || arrow == .wordRight {
            let boundaries = line.wordBreaks
            let step = right ? 1 : -1
            while line.cells.indices.contains(index + step) {
                let cell = line.cells[index]
                let edge = right == cell.rtl ? cell.range.lowerBound : cell.range.upperBound
                if boundaries.contains(edge - line.utf8Start) && !cell.space { break }
                index += step
            }
        }
        let cell = line.cells[index]
        if right == cell.rtl { return (.at(cell.range.lowerBound, .downstream), line.flow) }
        return (.at(cell.range.upperBound, .upstream), line.flow)
    }

    /// True if the cluster just right (or left) of `utf8Offset` is whitespace running that direction (`caret_motion.rs:223`).
    public static func spaceAhead(
        _ shaped: ShapedText,
        at utf8Offset: Int,
        side: TextAffinity,
        right: Bool
    ) -> Bool {
        guard let line = visualLine(in: shaped, at: utf8Offset, side: side) else { return false }
        if line.flow == .rtl && line.cells.contains(where: { !$0.rtl }) {
            return primarySpaceAhead(shaped, at: utf8Offset, side: side, right: right)
        }
        guard let index = line.neighbor(right: right) else { return false }
        return line.cells[index].space && line.cells[index].rtl != right
    }

    internal static func visualLine(in shaped: ShapedText, at byte: Int, side: TextAffinity) -> VisualLine? {
        let row = shaped.lineIndex(forUTF8Offset: byte, affinity: side)
        func flow(_ text: String) -> TextFlow {
            let rtl = shaped.lineIsRTL.indices.contains(row) ? shaped.lineIsRTL[row] : TextSystem.isRTLParagraph(text)
            return shaped.forcedDirection ?? (rtl ? .rtl : .ltr)
        }
        if shaped.portableLines.indices.contains(row) {
            let rec = shaped.portableLines[row]
            let x = shaped.portableCaret(on: row, at: byte, upstream: side == .upstream).x - rec.originX
            return VisualLine(text: rec.text, utf8Start: rec.utf8Start, flow: flow(rec.text),
                              cells: shaped.visualCells(on: row), caretX: x)
        }
        #if canImport(CoreText) && canImport(CoreGraphics)
        guard shaped.lineStrings.indices.contains(row) else { return nil }
        let rec = shaped.lineStrings[row]
        guard let ctLine = rec.ctLine else {
            return VisualLine(text: rec.text, utf8Start: rec.utf8Start, flow: flow(rec.text), cells: [], caretX: 0)
        }

        let cells = shaped.coreTextVisualCells(on: row, in: ctLine)
        let localByte = rec.text.graphemeByte(atOrBefore: max(byte, rec.utf8Start) - rec.utf8Start)
        let insertion = rec.utf8Start + localByte
        let leading = cells.first { $0.range.lowerBound == insertion }?.leadingX
        let trailing = cells.first { $0.range.upperBound == insertion }?.trailingX
        let x = side == .upstream ? trailing ?? leading : leading ?? trailing
        return VisualLine(text: rec.text, utf8Start: rec.utf8Start, flow: flow(rec.text), cells: cells, caretX: x ?? 0)
        #else
        return nil
        #endif
    }
}

// MARK: - Chromium-Parity Word Segmentation & Caret Navigation (segmenter.rs + caret_motion.rs)

/// Unicode word segmentation with Chromium's tailoring (`crates/rune-text/src/segmenter.rs`).
public enum TextSegmenter: Sendable {
    /// The same non-dictionary rules drive reconversion, waiting reader
    /// runs and dictionary gaps, regardless of the Swift regex backend.
    static func standardBreaks(_ text: String) -> Set<Int> {
        var result: Set<Int> = [0]
        ImeWordBreak.visitSegments(text) { result.insert($0.upperBound); return true }
        return result
    }

    static func visualBreaks(_ text: String) -> Set<Int> {
        #if os(macOS)
        return refineDictionaryWords(standardBreaks(text), in: text, segment: MacWordSegmenter.wordBounds)
        #elseif os(Windows)
        return WindowsWordSegmenter.visualWordBreaks(standardBreaks(text), in: text)
        #elseif canImport(Darwin) || os(Linux) || os(Android)
        return NativeWordSegmentation.visualWordBreaks(in: text)
        #elseif os(WASI) && RUNE_BROWSER_TEXT
        return BrowserSegmentation.dictionaryBreaks(standardBreaks(text), in: text, words: true)
        #else
        return standardBreaks(text)
        #endif
    }

    /// Raw UAX #29 + platform dictionary word ends (UTF-8 byte offsets > 0).
    public static func words(_ text: String) -> [Int] {
        guard !text.isEmpty else { return [] }
        #if os(macOS)
        return wordsWithComplexSegmenter(text, segment: MacWordSegmenter.wordBounds)
        #elseif os(Windows)
        return wordsWithComplexSegmenter(text, segment: WindowsWordSegmenter.wordBounds)
        #else
        var sorted = visualBreaks(text).filter { $0 > 0 }.sorted()
        let total = text.utf8.count
        if sorted.last != total { sorted.append(total) }
        return sorted
        #endif
    }

    /// Narrow a single native or browser token without segmenting the whole
    /// document a second time. This is the same Chromium tailoring applied by
    /// wordEnds, including the exception for digits across full stops.
    static func tailoredWordRange(in text: String, at byte: Int, token: (Int, Int)) -> (Int, Int) {
        let utf8 = text.utf8
        guard token.0 >= 0, token.0 < token.1, token.1 <= utf8.count else { return token }
        let lower = utf8.index(utf8.startIndex, offsetBy: token.0)
        let upper = utf8.index(lower, offsetBy: token.1 - token.0)
        var start = token.0, cursor = start
        var index = lower
        while index < upper {
            let scalar = text.unicodeScalars[index]
            let next = text.unicodeScalars.index(after: index)
            let end = cursor + scalar.utf8.count
            if cursor > token.0, isChromiumSplitScalar(scalar), !numericPeriod(scalar, in: text, at: index, next: next) {
                if byte < cursor { return (start, cursor) }
                if byte < end { return (cursor, end) }
                start = end
            }
            index = next
            cursor = end
        }
        return (start, token.1)
    }

    private static func numericPeriod(_ scalar: Unicode.Scalar, in text: String, at index: String.Index, next: String.Index) -> Bool {
        let scalars = text.unicodeScalars
        guard isFullStopScalar(scalar), index > scalars.startIndex, next < scalars.endIndex else { return false }
        return scalars[scalars.index(before: index)].properties.numericType != nil && scalars[next].properties.numericType != nil
    }

    /// Where each of `text`'s words ends, as Chromium's selection and word motion take them:
    /// full stop or colon between letters ends a word (`foo.bar` -> `foo`, `.`, `bar`;
    /// `a:b` -> `a`, `:`, `b`), while a full stop between digits doesn't (`1.5`, `1,000.50`)
    /// and an apostrophe still joins (`can't`) (`rune_text::segmenter::word_ends`).
    public static func wordEnds(_ text: String) -> [Int] {
        guard !text.isEmpty else { return [] }
        var out: [Int] = []
        var start = 0
        for end in words(text) {
            let segStartIdx = text.utf8.index(text.startIndex, offsetBy: start)
            let segEndIdx = text.utf8.index(text.startIndex, offsetBy: end)
            var idx = segStartIdx
            var relByte = 0
            while idx < segEndIdx {
                let sc = text.unicodeScalars[idx]
                let nextIdx = text.unicodeScalars.index(after: idx)
                let scLen = sc.utf8.count
                if relByte > 0 && isChromiumSplitScalar(sc) {
                    let at = start + relByte
                    let next = at + scLen
                    if !numericPeriod(sc, in: text, at: idx, next: nextIdx) {
                        if out.last != at { out.append(at) }
                        if out.last != next { out.append(next) }
                    }
                }
                relByte += scLen
                idx = nextIdx
            }
            if out.last != end { out.append(end) }
            start = end
        }
        return out
    }

    /// Word start character indices (indices into `lengths`, `< 256`) for `text`, where `lengths`
    /// partitions `text` into UTF-8 chunks summing to `text.utf8.count`
    /// (`rune_text::segmenter::word_starts_for_lengths`).
    public static func wordStartsForLengths(_ text: String, lengths: [UInt8]) -> [UInt8] {
        let total = text.utf8.count
        guard total > 0, !lengths.isEmpty else { return [] }
        var out: [UInt8] = []
        var bytePos = 0
        var charIdx = 0
        ImeWordBreak.visitSegments(text) { segment in
            let w = segment.upperBound
            if w >= total { return false }
            while charIdx < lengths.count && bytePos < w {
                bytePos += Int(lengths[charIdx])
                charIdx += 1
            }
            if charIdx >= lengths.count || charIdx >= 256 { return false }
            if bytePos == w { out.append(UInt8(charIdx)) }
            return true
        }
        return out
    }

    private static func isFullStopScalar(_ sc: Unicode.Scalar) -> Bool {
        switch sc.value {
        case 0x002E, 0x2024, 0xFE52, 0xFF0E: return true
        default: return false
        }
    }

    private static func isChromiumSplitScalar(_ sc: Unicode.Scalar) -> Bool {
        if isFullStopScalar(sc) { return true }
        switch sc.value {
        case 0x003A, 0xFE13, 0xFE55, 0xFF1A: return true
        default: return false
        }
    }
}

/// One caret navigation command classified from a `KeyEvent`, shared between read-only `TextEdit`
/// and selectable-text caret browsing (`rune_edit::CaretMove`).
public enum CaretMove: Sendable, Equatable, Hashable {
    case left
    case right
    case wordLeft
    case wordRight
    case up
    case down
    case lineStart
    case lineEnd
    case docStart
    case docEnd
    case pageUp
    case pageDown
}

/// Whether `Home`/`End` with modifiers `mods` on `macos` targets the document ends rather than
/// visual line edges (`rune_edit::home_end_is_doc`).
public func homeEndIsDoc(_ mods: Mods, macos: Bool, lineHomeEnd: Bool) -> Bool {
    mods.ctrl || (macos && (mods.cmd || !lineHomeEnd))
}

/// Classifies a logical key event into a caret-navigation movement and whether `Shift` extends
/// the selection (`rune_edit::classify_caret_key`).
public func classifyCaretKey(_ ev: KeyEvent, macos: Bool, lineHomeEnd: Bool) -> (CaretMove, Bool)? {
    classifyCaretKeyOn(ev, platform: macos ? .mac : .linux, lineHomeEnd: lineHomeEnd)
}

public func classifyCaretKeyOn(_ ev: KeyEvent, platform: KeyPlatform, lineHomeEnd: Bool = false) -> (CaretMove, Bool)? {
    if case .modifier = ev.key { return nil }
    let m = ev.mods
    let macos = platform.isMac
    if let c = ev.controlBindingOn(platform) {
        let mov: CaretMove
        switch c {
        case "a": mov = .lineStart
        case "e": mov = .lineEnd
        case "b": mov = .left
        case "f": mov = .right
        case "p": mov = .up
        case "n": mov = .down
        default: return nil
        }
        return (mov, m.shift)
    }
    if ev.isCommandChordOn(platform) || ev.isWindowMenuChordOn(platform) {
        return nil
    }
    let word = m.alt || (m.ctrl && !macos)
    let line = m.isTextLineCommand(on: platform)
    let mov: CaretMove
    switch ev.key {
    case .arrowLeft where line: mov = .lineStart
    case .arrowLeft where word: mov = .wordLeft
    case .arrowLeft: mov = .left
    case .arrowRight where line: mov = .lineEnd
    case .arrowRight where word: mov = .wordRight
    case .arrowRight: mov = .right
    case .arrowUp where line: mov = .docStart
    case .arrowUp: mov = .up
    case .arrowDown where line: mov = .docEnd
    case .arrowDown: mov = .down
    case .home:
        mov = homeEndIsDoc(m, macos: macos, lineHomeEnd: lineHomeEnd) ? .docStart : .lineStart
    case .end:
        mov = homeEndIsDoc(m, macos: macos, lineHomeEnd: lineHomeEnd) ? .docEnd : .lineEnd
    case .pageUp where !m.cmd && !m.ctrl && !m.alt && !m.logo:
        mov = .pageUp
    case .pageDown where !m.cmd && !m.ctrl && !m.alt && !m.logo:
        mov = .pageDown
    default:
        return nil
    }
    return (mov, m.shift)
}

/// The end of a selection `a..<b` (with `focus`) that plain Left (`!right`) or Right collapses to
/// (`rune_edit::collapse_edge`).
public func collapseEdge(
    layout: ShapedText?,
    textSystem: TextSystem? = nil,
    a: Int,
    b: Int,
    focus: Int,
    right: Bool,
    pixelScale: Float = 1.0
) -> Int {
    guard let layout else { return right ? b : a }
    let ts = textSystem ?? TextSystem()
    let ca = ts.caretRect(in: layout, utf8Offset: a, affinity: .downstream, pixelScale: pixelScale)
    let cb = ts.caretRect(in: layout, utf8Offset: b, affinity: .upstream, pixelScale: pixelScale)
    if abs(ca.y - cb.y) < 1.0 {
        return (ca.x <= cb.x) != right ? a : b
    }
    let row = layout.lineIndex(forUTF8Offset: focus, affinity: .downstream)
    let isRTL = layout.forcedDirection == .rtl
        || (layout.lineIsRTL.indices.contains(row) && layout.lineIsRTL[row])
    let forward = right == !isRTL
    return forward ? b : a
}

/// Previous extended grapheme cluster boundary in `s` before UTF-8 offset `i` (`rune_edit::prev_char`).
public func prevChar(in s: String, before i: Int) -> Int {
    let clamped = min(max(0, i), s.utf8.count)
    guard clamped > 0 else { return 0 }
    let idx = s.utf8.index(s.startIndex, offsetBy: clamped)
    let aligned = idx.samePosition(in: s) ?? {
        let lower = s.graphemeByte(atOrBefore: clamped)
        return s.utf8.index(s.startIndex, offsetBy: lower)
    }()
    guard aligned > s.startIndex else { return 0 }
    let prev = s.index(before: aligned)
    return s.utf8.distance(from: s.startIndex, to: prev)
}

/// Next extended grapheme cluster boundary in `s` after UTF-8 offset `i` (`rune_edit::next_char`).
public func nextChar(in s: String, after i: Int) -> Int {
    let clamped = min(max(0, i), s.utf8.count)
    guard clamped < s.utf8.count else { return s.utf8.count }
    let lower = s.graphemeByte(atOrBefore: clamped)
    let idx = s.utf8.index(s.startIndex, offsetBy: lower)
    guard idx < s.endIndex else { return s.utf8.count }
    let next = s.index(after: idx)
    return s.utf8.distance(from: s.startIndex, to: next)
}

private enum WordMotionRun: Equatable {
    case word
    case punct
    case space
    case lineBreak
}

private func wordMotionLineStart(in s: String, before j: Int) -> Int {
    let utf8 = s.utf8
    let clamped = min(max(0, j), utf8.count)
    if let pos = utf8.withContiguousStorageIfAvailable({ buf -> Int in
        var k = clamped
        while k > 0 {
            k -= 1
            if buf[k] == 0x0A { return k + 1 }
        }
        return 0
    }) {
        return pos
    }
    var idx = utf8.index(utf8.startIndex, offsetBy: clamped)
    var k = clamped
    while k > 0 {
        utf8.formIndex(before: &idx)
        k -= 1
        if utf8[idx] == 0x0A { return k + 1 }
    }
    return 0
}

private func wordMotionLineEnd(in s: String, from j: Int) -> Int {
    let utf8 = s.utf8
    let total = utf8.count
    let clamped = min(max(0, j), total)
    if let pos = utf8.withContiguousStorageIfAvailable({ buf -> Int in
        var k = clamped
        while k < total {
            if buf[k] == 0x0A { return k }
            k += 1
        }
        return total
    }) {
        return pos
    }
    var idx = utf8.index(utf8.startIndex, offsetBy: clamped)
    var k = clamped
    while k < total {
        if utf8[idx] == 0x0A { return k }
        utf8.formIndex(after: &idx)
        k += 1
    }
    return total
}

@inline(__always)
private func wordMotionByte(in s: String, at offset: Int) -> UInt8 {
    let utf8 = s.utf8
    if let b = utf8.withContiguousStorageIfAvailable({ $0[offset] }) {
        return b
    }
    return utf8[utf8.index(utf8.startIndex, offsetBy: offset)]
}

/// Cached word-run segmentation for the active `\n`-bounded line so multi-step word motion
/// segments each visited line at most once (`7ab84d67d`).
private struct CachedWordLine {
    var start: Int
    var end: Int
    var runs: [(Int, Int, WordMotionRun)]
}

private func pushWordMotionRun(
    _ out: inout [(Int, Int, WordMotionRun)],
    start: Int,
    end: Int,
    run: WordMotionRun
) {
    guard start < end else { return }
    if let last = out.last, last.2 == run && run != .word {
        out[out.count - 1].1 = end
    } else {
        out.append((start, end, run))
    }
}

private func pushSegmentedWordChunk(
    _ chunk: Substring,
    base: Int,
    into out: inout [(Int, Int, WordMotionRun)]
) {
    guard !chunk.isEmpty else { return }
    let chunkStr = String(chunk)
    var start = 0
    for end in TextSegmenter.wordEnds(chunkStr) {
        let sIdx = chunkStr.utf8.index(chunkStr.startIndex, offsetBy: start)
        let eIdx = chunkStr.utf8.index(chunkStr.startIndex, offsetBy: end)
        let seg = chunkStr[sIdx..<eIdx]
        let run: WordMotionRun
        if seg.unicodeScalars.allSatisfy({ Character($0).isWhitespace }) {
            run = .space
        } else if seg.unicodeScalars.contains(where: { $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "_" }) {
            run = .word
        } else {
            run = .punct
        }
        pushWordMotionRun(&out, start: base + start, end: base + end, run: run)
        start = end
    }
}

private func wordMotionRuns(in line: String) -> [(Int, Int, WordMotionRun)] {
    var out: [(Int, Int, WordMotionRun)] = []
    let bytes = Array(line.utf8)
    if bytes.count < 64 {
        pushSegmentedWordChunk(line[...], base: 0, into: &out)
        return out
    }
    // Coalesce long runs of plain ASCII spaces (`0x20`) directly so 100k-space lines never walk
    // the dictionary segmenter byte-by-byte, keeping one leading space attached to preceding
    // non-ASCII bytes and skipping when followed by non-ASCII (UAX #29 WB4 combining marks).
    var chunkStart = 0
    var i = 0
    let utf8 = line.utf8
    while i < bytes.count {
        if bytes[i] == 0x20 {
            let spStart = i
            while i < bytes.count && bytes[i] == 0x20 {
                i += 1
            }
            let spEnd = i
            let rightSafe = spEnd == bytes.count || bytes[spEnd] < 0x80
            let cutStart = (spStart > chunkStart && bytes[spStart - 1] >= 0x80) ? (spStart + 1) : spStart
            if rightSafe && spEnd - cutStart >= 64 {
                if cutStart > chunkStart {
                    let sIdx = utf8.index(utf8.startIndex, offsetBy: chunkStart)
                    let eIdx = utf8.index(sIdx, offsetBy: cutStart - chunkStart)
                    pushSegmentedWordChunk(line[sIdx..<eIdx], base: chunkStart, into: &out)
                }
                pushWordMotionRun(&out, start: cutStart, end: spEnd, run: .space)
                chunkStart = spEnd
            }
        } else {
            i += 1
        }
    }
    if chunkStart < bytes.count {
        let sIdx = utf8.index(utf8.startIndex, offsetBy: chunkStart)
        pushSegmentedWordChunk(line[sIdx...], base: chunkStart, into: &out)
    }
    return out
}

private func ensureCachedWordLine(
    in s: String,
    at j: Int,
    cache: inout CachedWordLine?
) -> CachedWordLine {
    if let c = cache, c.start <= j && j <= c.end {
        return c
    }
    let start = wordMotionLineStart(in: s, before: j)
    let end = wordMotionLineEnd(in: s, from: j)
    let lStart = s.utf8.index(s.startIndex, offsetBy: start)
    let lEnd = s.utf8.index(lStart, offsetBy: end - start)
    let built = CachedWordLine(start: start, end: end, runs: wordMotionRuns(in: String(s[lStart..<lEnd])))
    cache = built
    return built
}

private func wordMotionRunBefore(in s: String, at j: Int, cache: inout CachedWordLine?) -> (Int, WordMotionRun)? {
    guard j > 0 else { return nil }
    if wordMotionByte(in: s, at: j - 1) == 0x0A {
        return (prevChar(in: s, before: j), .lineBreak)
    }
    let c = ensureCachedWordLine(in: s, at: j, cache: &cache)
    let rel = j - c.start
    var lo = 0
    var hi = c.runs.count
    while lo < hi {
        let mid = lo + (hi - lo) / 2
        if c.runs[mid].1 < rel {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    if lo < c.runs.count {
        let r = c.runs[lo]
        if r.0 < rel && rel <= r.1 {
            return (c.start + r.0, r.2)
        }
    }
    return nil
}

private func wordMotionRunAfter(in s: String, at j: Int, cache: inout CachedWordLine?) -> (Int, WordMotionRun)? {
    let total = s.utf8.count
    guard j < total else { return nil }
    if wordMotionByte(in: s, at: j) == 0x0A {
        return (nextChar(in: s, after: j), .lineBreak)
    }
    let c = ensureCachedWordLine(in: s, at: j, cache: &cache)
    let rel = j - c.start
    var lo = 0
    var hi = c.runs.count
    while lo < hi {
        let mid = lo + (hi - lo) / 2
        if c.runs[mid].1 <= rel {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    if lo < c.runs.count {
        let r = c.runs[lo]
        if r.0 <= rel && rel < r.1 {
            return (c.start + r.1, r.2)
        }
    }
    return nil
}

/// One word back from UTF-8 offset `i` in `s`, matching Chromium's stops and treating `pills` as
/// atomic words (`rune_edit::prev_word_in`).
public func prevWordIn(_ s: String, from i: Int, pills: [(Int, Int)] = []) -> Int {
    func pillBefore(_ at: Int) -> Int? {
        pills.first { $0.0 < at && at <= $0.1 }?.0
    }
    var cache: CachedWordLine? = nil
    var j = min(max(0, i), s.utf8.count)
    while true {
        if let start = pillBefore(j) {
            return start
        }
        guard let (start, run) = wordMotionRunBefore(in: s, at: j, cache: &cache) else { return 0 }
        switch run {
        case .space where wordMotionLineStart(in: s, before: start) == start && start > 0:
            return start
        case .space, .lineBreak:
            if pillBefore(start) != nil {
                return start
            }
            j = start
        case .word, .punct:
            let pillEnd = pills.filter { start < $0.1 && $0.1 < j }.map(\.1).max()
            return pillEnd ?? start
        }
    }
}

/// One word forward from UTF-8 offset `i` in `s`, matching Chromium's per-platform stops and
/// treating `pills` as atomic words (`rune_edit::next_word_in`).
public func nextWordIn(_ s: String, from i: Int, pills: [(Int, Int)] = [], platform: KeyPlatform = .current) -> Int {
    func pillAfter(_ at: Int) -> Int? {
        pills.first { $0.0 <= at && at < $0.1 }?.1
    }
    func clipToPillStart(_ from: Int, _ end: Int) -> Int {
        pills.filter { from < $0.0 && $0.0 < end }.map(\.0).min() ?? end
    }
    var cache: CachedWordLine? = nil
    let len = s.utf8.count
    var j = min(max(0, i), len)
    if !platform.isMac {
        if let end = pillAfter(j) {
            j = end
        } else {
            guard let (end, run) = wordMotionRunAfter(in: s, at: j, cache: &cache) else { return len }
            switch run {
            case .word, .punct:
                j = clipToPillStart(j, end)
            case .space, .lineBreak:
                return end
            }
        }
        if case let (end, .space)? = wordMotionRunAfter(in: s, at: j, cache: &cache) {
            let afterSpace = wordMotionRunAfter(in: s, at: end, cache: &cache)
            let followedByWordOrPunct: Bool = {
                guard let (_, r) = afterSpace else { return false }
                return r == .word || r == .punct
            }()
            if pillAfter(end) != nil || followedByWordOrPunct {
                j = end
            }
        }
        return j
    }
    while true {
        if let end = pillAfter(j) {
            return end
        }
        guard let (end, run) = wordMotionRunAfter(in: s, at: j, cache: &cache) else { return len }
        switch run {
        case .space, .lineBreak:
            j = end
        case .word, .punct:
            return clipToPillStart(j, end)
        }
    }
}

extension TextEdit {
    private var pillRangePairs: [(Int, Int)] {
        richMarks.compactMap { $0.mark.isPill ? ($0.start, $0.end) : nil }
    }

    /// Pills and replacement spans as display byte ranges: atomic word units over
    /// `displayPlain()` (`caret_motion::display_atomic_ranges`, upstream 17b7cc5ac).
    private func displayAtomicRanges() -> [(Int, Int)] {
        var ranges: [(Int, Int)] = richMarks.compactMap { m in
            guard m.mark.isPill else { return nil }
            let a = transformModelToDisplay(m.start)
            let b = transformModelToDisplayEnd(m.end)
            return a < b ? (a, b) : nil
        }
        ranges.append(contentsOf: displayReplacementRanges())
        return ranges
    }

    /// Steps back one Chromium-parity word/punctuation run (respecting ZWNJ joins and pills).
    public func prevWord(_ i: Int, platform: KeyPlatform = .current) -> Int {
        _ = platform
        if isSecure && !isRevealed { return 0 }
        if hasDisplayTransforms {
            let d = prevWordIn(displayPlain(), from: transformModelToDisplay(i), pills: displayAtomicRanges())
            return transformDisplayToModel(d)
        }
        return prevWordIn(text, from: i, pills: pillRangePairs)
    }

    /// Steps forward one Chromium-parity word/punctuation run (respecting platform conventions and pills).
    public func nextWord(_ i: Int, platform: KeyPlatform = .current) -> Int {
        if isSecure && !isRevealed { return text.utf8.count }
        if hasDisplayTransforms {
            let d = nextWordIn(displayPlain(), from: transformModelToDisplay(i), pills: displayAtomicRanges(), platform: platform)
            return transformDisplayToModel(d)
        }
        return nextWordIn(text, from: i, pills: pillRangePairs, platform: platform)
    }
}
