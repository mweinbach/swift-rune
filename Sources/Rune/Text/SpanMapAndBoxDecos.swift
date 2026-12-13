import Foundation
#if canImport(simd)
import simd
#endif

// MARK: - SpanMap O(log N) / O(1) Amortized Interval Lookup (crates/rune-text/src/layout/span_map.rs)

/// Sorted, non-overlapping `(start, end, value)` byte intervals where later input entries win on
/// overlap. Monotonic queries advance a cursor in O(1) amortized time and fall back to O(log N)
/// binary search when offsets move backwards (such as bidi runs) (`rune_text::layout::span_map`).
public final class SpanMap<T: Sendable>: @unchecked Sendable {
    public struct Entry: Sendable {
        public var start: Int
        public var end: Int
        public var value: T

        public var range: Range<Int> { start..<end }

        public init(start: Int, end: Int, value: T) {
            self.start = start
            self.end = end
            self.value = value
        }
    }

    public let entries: [Entry]
    private let lock = NSLock()
    private var cursor: Int = 0

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    public static func empty() -> SpanMap<T> {
        SpanMap([])
    }

    public convenience init() {
        self.init([])
    }

    private init(_ entries: [Entry]) {
        self.entries = entries
    }

    /// Builds a `SpanMap` from `(range, value)` pairs in precedence order (later wins).
    /// Already-sorted, non-overlapping input takes a single O(N) linear pass with no sorting.
    public convenience init<S: Sequence>(_ items: S) where S.Element == (Range<Int>, T) {
        var raw: [Entry] = []
        var disjoint = true
        var lastEnd = 0
        for (r, v) in items {
            if r.lowerBound >= r.upperBound { continue }
            if r.lowerBound < lastEnd { disjoint = false }
            lastEnd = max(lastEnd, r.upperBound)
            raw.append(Entry(start: r.lowerBound, end: r.upperBound, value: v))
        }
        if disjoint || raw.count <= 1 {
            self.init(raw)
        } else {
            self.init(Self.flatten(raw))
        }
    }

    /// Flattens unsorted or overlapping `(start, end, value)` entries into sorted, non-overlapping
    /// intervals where higher input index wins, in O(N log N) time (`span_map::flatten_into`).
    public static func flatten(_ input: [Entry]) -> [Entry] {
        guard !input.isEmpty else { return [] }
        var bounds: [Int] = []
        bounds.reserveCapacity(input.count * 2)
        var order = Array(0..<input.count)
        for e in input {
            bounds.append(e.start)
            bounds.append(e.end)
        }
        bounds.sort()
        var uniqueBounds: [Int] = []
        uniqueBounds.reserveCapacity(bounds.count)
        for b in bounds {
            if uniqueBounds.last != b { uniqueBounds.append(b) }
        }
        order.sort { input[$0].start < input[$1].start }

        // Binary max-heap of `(inputIndex, end)` keyed by highest inputIndex.
        var heap: [(idx: Int, end: Int)] = []
        func heapPush(_ item: (idx: Int, end: Int)) {
            heap.append(item)
            var i = heap.count - 1
            while i > 0 {
                let p = (i - 1) / 2
                if heap[p].idx < heap[i].idx {
                    heap.swapAt(p, i)
                    i = p
                } else {
                    break
                }
            }
        }
        func heapPop() {
            guard !heap.isEmpty else { return }
            let last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last
                var i = 0
                while true {
                    let l = 2 * i + 1
                    let r = l + 1
                    var largest = i
                    if l < heap.count && heap[l].idx > heap[largest].idx { largest = l }
                    if r < heap.count && heap[r].idx > heap[largest].idx { largest = r }
                    if largest == i { break }
                    heap.swapAt(i, largest)
                    i = largest
                }
            }
        }

        var out: [Entry] = []
        out.reserveCapacity(uniqueBounds.count)
        var next = 0
        var lastIdx: Int? = nil
        for wi in 0..<max(0, uniqueBounds.count - 1) {
            let a = uniqueBounds[wi]
            let b = uniqueBounds[wi + 1]
            while next < order.count && input[order[next]].start <= a {
                let idx = order[next]
                heapPush((idx, input[idx].end))
                next += 1
            }
            while let top = heap.first, top.end <= a {
                heapPop()
            }
            if let top = heap.first {
                if lastIdx == top.idx, !out.isEmpty, out[out.count - 1].end == a {
                    out[out.count - 1].end = b
                } else {
                    out.append(Entry(start: a, end: b, value: input[top.idx].value))
                    lastIdx = top.idx
                }
            } else {
                lastIdx = nil
            }
        }
        return out
    }

    private func seek(_ at: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        var i = cursor
        if i == 0 || (i <= entries.count && entries[i - 1].end <= at) {
            while i < entries.count && entries[i].end <= at {
                i += 1
            }
        } else {
            var lo = 0
            var hi = entries.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if entries[mid].end <= at { lo = mid + 1 } else { hi = mid }
            }
            i = lo
        }
        cursor = i
        return i
    }

    /// The value covering byte offset `at`, if any (`SpanMap::get`).
    public func get(at: Int) -> T? {
        guard !entries.isEmpty else { return nil }
        let i = seek(at)
        guard i < entries.count, entries[i].start <= at else { return nil }
        return entries[i].value
    }

    /// Thread-safe stateless lookup at byte offset `at` (O(log N)).
    public func value(at byte: Int) -> T? {
        guard !entries.isEmpty else { return nil }
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].end <= byte { lo = mid + 1 } else { hi = mid }
        }
        guard lo < entries.count, entries[lo].start <= byte else { return nil }
        return entries[lo].value
    }

    /// Thread-safe cursor-accelerated lookup (O(1) amortized monotonic, O(log N) random).
    public func value(at byte: Int, cursor c: inout Int) -> T? {
        guard !entries.isEmpty else { return nil }
        if c > 0 && (c > entries.count || byte < entries[c - 1].end) {
            var lo = 0, hi = entries.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if entries[mid].end <= byte { lo = mid + 1 } else { hi = mid }
            }
            c = lo
        } else if c < entries.count && byte >= entries[c].end {
            c += 1
            if c < entries.count && byte >= entries[c].end {
                var lo = c, hi = entries.count
                while lo < hi {
                    let mid = lo + (hi - lo) / 2
                    if entries[mid].end <= byte { lo = mid + 1 } else { hi = mid }
                }
                c = lo
            }
        }
        guard c < entries.count, entries[c].start <= byte else { return nil }
        return entries[c].value
    }

    /// Whether any entry overlaps the non-empty byte range `range` (`SpanMap::overlaps`).
    public func overlaps(_ range: Range<Int>) -> Bool {
        guard !range.isEmpty, !entries.isEmpty else { return false }
        let i = seek(range.lowerBound)
        return i < entries.count && entries[i].start < range.upperBound
    }

    /// Visits maximal contiguous sub-ranges of `range` with constant coverage (`SpanMap::for_each_in`).
    public func forEach(in range: Range<Int>, _ visit: (Range<Int>, T?) -> Void) {
        guard !range.isEmpty else { return }
        if entries.isEmpty {
            visit(range, nil)
            return
        }
        var i = seek(range.lowerBound)
        var pos = range.lowerBound
        while i < entries.count {
            let e = entries[i]
            if e.start >= range.upperBound { break }
            if e.start > pos {
                visit(pos..<e.start, nil)
            }
            let end = min(e.end, range.upperBound)
            visit(max(pos, e.start)..<end, e.value)
            pos = end
            if e.end >= range.upperBound { break }
            i += 1
        }
        lock.withLock { cursor = i }
        if pos < range.upperBound {
            visit(pos..<range.upperBound, nil)
        }
    }
}

extension SpanMap.Entry: Equatable where T: Equatable {}

extension SpanMap: Equatable where T: Equatable {
    public static func == (lhs: SpanMap<T>, rhs: SpanMap<T>) -> Bool {
        lhs.entries == rhs.entries
    }
}

// MARK: - PaintedDeco with Per-Corner Radii, SpanBox Decorations & Overline / Strikethrough (box_decos.rs, decorations.rs)

/// Painted text decoration with optional ring border, per-corner radii `[tl, tr, br, bl]`, and
/// source byte index (`rune_text::PaintedDeco`).
public struct PaintedDeco: Sendable, Equatable {
    public var deco: Deco
    public var ringColor: Color?
    public var ringWidth: Float
    /// Physical border widths for a fragment with one or more open edges.
    /// Order is top, right, bottom, left.
    public var ringSides: SIMD4<Float>?
    /// Optional per-corner radii `[tl, tr, br, bl]` in device px (takes precedence over `deco.radius`).
    public var corners: [Float]?
    public var byte: UInt32
    public var line: UInt32
    public var pattern: DecoPattern?

    public init(
        deco: Deco,
        ring: (Color, Float)? = nil,
        corners: [Float]? = nil,
        byte: UInt32 = 0,
        line: UInt32 = 0,
        pattern: DecoPattern? = nil
    ) {
        self.deco = deco
        self.ringColor = ring?.0
        self.ringWidth = ring?.1 ?? 0
        self.corners = corners
        self.byte = byte
        self.line = line
        self.pattern = pattern
    }

    /// Constructs a `PaintedDeco` with explicit per-corner radii (`PaintedDeco::with_corners`).
    public static func withCorners(
        deco: Deco,
        ring: (Color, Float)?,
        corners: [Float],
        byte: UInt32
    ) -> PaintedDeco {
        PaintedDeco(deco: deco, ring: ring, corners: corners, byte: byte)
    }

    public func withRingSides(_ sides: SIMD4<Float>) -> Self {
        var copy = self
        copy.ringSides = sides
        return copy
    }

    public func withLine(_ line: UInt32) -> Self {
        var copy = self
        copy.line = line
        return copy
    }

    public var ring: (Color, Float)? {
        guard let c = ringColor, ringWidth > 0 else { return nil }
        return (c, ringWidth)
    }
}

/// Byte-ranged `SpanBox` attached to a text layout (`rune_text::SpanBoxRun`).
public struct SpanBoxRun: Sendable, Equatable, Hashable {
    public var start: UInt32
    public var end: UInt32
    public var style: SpanBox

    public init(start: UInt32, end: UInt32, style: SpanBox) {
        self.start = start
        self.end = end
        self.style = style
    }

    public init(_ range: Range<Int>, style: SpanBox) {
        self.start = UInt32(clamping: range.lowerBound)
        self.end = UInt32(clamping: range.upperBound)
        self.style = style
    }
}

extension SpanBox {
    /// Whether this `SpanBox` paints a visible background or border (`SpanBox::is_painted`).
    public var isPainted: Bool {
        (bg.map { $0.a > 0 } ?? false) || (borderColor.map { $0.a > 0 } ?? false && borderWidth > 0)
    }

    /// Border `(color, width)` when visible (`SpanBox::border_ring`).
    public var borderRing: (Color, Float)? {
        guard let c = borderColor, c.a > 0, borderWidth > 0 else { return nil }
        return (c, borderWidth)
    }
}

/// Emits per-line `PaintedDeco` fragments for `SpanBoxRun`s (`crates/rune-text/src/layout/box_decos.rs`).
public enum BoxDecorations: Sendable {
    public static func spanBoxDecorations(
        in shaped: ShapedText,
        textSystem: TextSystem = TextSystem(),
        spanBoxes: [SpanBoxRun],
        fontSize: Float,
        scale: Float,
        origin: Vec2 = .zero
    ) -> [PaintedDeco] {
        guard !spanBoxes.isEmpty, scale > 0, scale.isFinite else { return [] }
        var out: [PaintedDeco] = []
        let geometry = TextRangeGeometry(shaped, system: textSystem, scale: scale)
        var metrics: [Int: HighlightMetricLine] = [:]
        for sb in spanBoxes where sb.style.isPainted {
            let a = Int(clamping: sb.start), b = Int(clamping: sb.end)
            guard a < b else { continue }
            let style = sb.style
            let fill = style.bg ?? .transparent
            let ring = style.borderRing.map { ($0.0, $0.1 * scale) }
            let corners = style.corners.count == 4 ? style.corners.map { SpanBox.nonnegative($0) * scale } : [0, 0, 0, 0]
            let lead = PillMetrics.spacerPx(style.padLeft, scale: scale)
            let trail = PillMetrics.spacerPx(style.padRight, scale: scale)
            let padTop = SpanBox.nonnegative(style.padTop) * scale
            let padBottom = SpanBox.nonnegative(style.padBottom) * scale
            for part in RunBaseline.fragments(a..<b, in: shaped.runBaselines) {
                let boxes = geometry.boxes(part.range, pillBoxes: false)
                for (i, entry) in boxes.enumerated() {
                    let row = entry.line
                    let clipped = part.range.clamped(to: shaped.lineUTF8Range(at: row))
                    guard !clipped.isEmpty else { continue }
                    let box = entry.rect * scale
                    let gx0 = box.x, gx1 = box.x + box.z
                    guard gx0 < gx1 else { continue }
                    let (bytes, rtl) = geometry.spanFragment(clipped, row: row, minX: gx0, maxX: gx1)
                    let multiple = (i > 0 && boxes[i - 1].line == row) ||
                                   (i + 1 < boxes.count && boxes[i + 1].line == row)
                    let fragment = multiple ? bytes : clipped
                    let hasStart = !style.isOpenStart && fragment.lowerBound == a
                    let hasEnd = !style.isOpenEnd && fragment.upperBound == b
                    let left = rtl ? hasEnd : hasStart
                    let right = rtl ? hasStart : hasEnd

                    if metrics[row] == nil { metrics[row] = HighlightMetricLine(geometry, row: row) }
                    let ink = metrics[row]?.bounds(fragment, left: gx0, right: gx1)
                    let baseline = part.deltaPx + (shaped.lineBaselinesPx.indices.contains(row)
                        ? shaped.lineBaselinesPx[row] : (shaped.lineTopPt(row) + fontSize * 0.85) * scale)
                    let top = (origin.y + (ink?.top ?? (baseline - fontSize * scale * 0.95)) - padTop).rounded()
                    let bottom = (origin.y + (ink?.bottom ?? (baseline + fontSize * scale * 0.25)) + padBottom).rounded()
                    let leftPad = rtl ? trail : lead, rightPad = rtl ? lead : trail
                    let lo = (origin.x + gx0 - (left ? leftPad : 0)).rounded()
                    let hi = (origin.x + gx1 + (right ? rightPad : 0)).rounded()
                    guard hi > lo, bottom > top else { continue }
                    let half = min(hi - lo, bottom - top) * 0.5
                    let radii = [left ? min(corners[0], half) : 0, right ? min(corners[1], half) : 0,
                                 right ? min(corners[2], half) : 0, left ? min(corners[3], half) : 0]
                    let deco = Deco(rect: SIMD4(lo, top, hi - lo, bottom - top), color: fill, radius: 0)
                    var painted = PaintedDeco(deco: deco, ring: ring, corners: radii,
                                              byte: UInt32(clamping: fragment.upperBound - 1), line: UInt32(clamping: row))
                    if let (_, width) = ring, !left || !right {
                        painted.ringSides = SIMD4(width, right ? width : 0, width, left ? width : 0)
                    }
                    out.append(painted)
                }
            }
        }
        return out
    }

    /// A single projection keeps direct, snapshot and device paints on
    /// identical fragments when the text is elided, scaled or gliding.
    static func paint(
        _ style: TextStyle, in shaped: ShapedText, engine: TextSystem, shapeScale: Float,
        origin: SIMD2<Float>, glide: SIMD2<Float> = .zero, stretch: SIMD2<Float>,
        _ emit: (SIMD4<Float>, SIMD4<Float>, Color, Color, Float, SIMD4<Float>?, UInt32) -> Void
    ) {
        guard !style.spanBoxSpacers.isEmpty, shapeScale > 0, stretch.x > 0, stretch.y > 0 else { return }
        let boxes = shaped.elided?.spanBoxes(style.spanBoxSpacers) ?? style.spanBoxSpacers
        let projected = spanBoxDecorations(in: shaped, textSystem: engine, spanBoxes: boxes,
            fontSize: style.size, scale: shapeScale, origin: Vec2(origin.x, origin.y))
        let k = min(stretch.x, stretch.y)
        for item in projected {
            let box = item.deco.rect
            let rect = SIMD4(origin.x + (box.x - origin.x) * stretch.x + glide.x,
                             origin.y + (box.y - origin.y) * stretch.y + glide.y,
                             box.z * stretch.x, box.w * stretch.y)
            let corners = item.corners.map { SIMD4($0[0], $0[1], $0[2], $0[3]) * k } ?? .zero
            emit(rect, corners, item.deco.color, item.ringColor ?? .transparent, item.ringWidth * k,
                 item.ringSides.map { $0 * k }, item.byte)
        }
    }
}

extension TextDecorations {
    /// Strikethrough or overline decoration kind (`decorations::LineDecoKind`).
    public enum LineDecoKind: Sendable, Equatable {
        case strike
        case overline
    }

    /// Overline lines for `ranges` (`(startByte, endByte, optionalColor)`) drawn along the em-box
    /// top (`baseline - ascent`) with underline thickness (`TextSystem::overline_decorations`).
    public static func overlineDecorations(
        in shaped: ShapedText,
        textSystem: TextSystem = TextSystem(),
        spans: [RichSpan] = [],
        ranges: [(start: UInt32, end: UInt32, color: Color?)],
        defaultColor: Color,
        fontSize: Float = 14,
        scale: Float = 1.0,
        origin: Vec2 = .zero
    ) -> [PaintedDeco] {
        lineDecorations(
            in: shaped,
            textSystem: textSystem,
            spans: spans,
            ranges: ranges,
            defaultColor: defaultColor,
            fontSize: fontSize,
            scale: scale,
            origin: origin,
            kind: .overline
        )
    }

    /// Strikethrough lines taking their offset & thickness from the struck run rather than the
    /// line's first run (`TextSystem::strike_decorations`, commit `45a5ea7e9`).
    public static func strikeDecorations(
        in shaped: ShapedText,
        textSystem: TextSystem = TextSystem(),
        spans: [RichSpan] = [],
        ranges: [(start: UInt32, end: UInt32, color: Color?)],
        defaultColor: Color,
        fontSize: Float = 14,
        scale: Float = 1.0,
        origin: Vec2 = .zero
    ) -> [PaintedDeco] {
        lineDecorations(
            in: shaped,
            textSystem: textSystem,
            spans: spans,
            ranges: ranges,
            defaultColor: defaultColor,
            fontSize: fontSize,
            scale: scale,
            origin: origin,
            kind: .strike
        )
    }

    private static func lineDecorations(
        in shaped: ShapedText,
        textSystem: TextSystem,
        spans: [RichSpan],
        ranges: [(start: UInt32, end: UInt32, color: Color?)],
        defaultColor: Color,
        fontSize: Float,
        scale: Float,
        origin: Vec2,
        kind: LineDecoKind
    ) -> [PaintedDeco] {
        guard !ranges.isEmpty else { return [] }
        let colorMap = SpanMap<Color>(spans.compactMap { sp in
            sp.color.map { (sp.byteRange, $0) }
        })
        let sizeMap = SpanMap<Float>(spans.compactMap { sp in
            sp.size.map { (sp.byteRange, $0) }
        })
        let lineCount = max(1, shaped.cursorLineCount)
        var out: [PaintedDeco] = []

        for item in ranges {
            let a = Int(item.start)
            let b = Int(item.end)
            guard a < b else { continue }
            let color = item.color ?? colorMap.get(at: a) ?? defaultColor
            // Use the struck/overlined run's own font size rather than the line's first run (`#1443`).
            let runSize = sizeMap.get(at: a) ?? fontSize
            let runAscent = runSize * scale * 0.80
            let offset: Float = (kind == .strike) ? (runAscent * 0.32) : runAscent
            let thickness = max(1.0, (runSize * scale * 0.065).rounded())

            for lineIdx in 0..<lineCount {
                let lr = shaped.lineUTF8Range(at: lineIdx)
                guard lr.lowerBound < b && a < lr.upperBound else { continue }
                let clipped = max(a, lr.lowerBound)..<min(b, lr.upperBound)
                for part in RunBaseline.fragments(clipped, in: shaped.runBaselines) {
                    let clipped = part.range
                    let boxes = textSystem.selectionRects(
                        in: shaped,
                        lines: lineIdx..<(lineIdx + 1),
                        utf8Range: clipped,
                        pixelScale: scale
                    )
                    let baseY = origin.y + part.deltaPx + (lineIdx < shaped.lineBaselinesPx.count
                        ? shaped.lineBaselinesPx[lineIdx]
                        : (Float(lineIdx) * shaped.lineHeight + fontSize * 0.80) * scale)
                    let y = (baseY - offset).rounded()
                    for bb in boxes {
                        let w = bb.z * scale
                        guard w > 0 else { continue }
                        let x0 = origin.x + bb.x * scale
                        out.append(PaintedDeco(
                            deco: Deco(rect: SIMD4(x0, y, w, thickness), color: color, radius: 0),
                            ring: nil,
                            corners: nil,
                            byte: UInt32(max(0, clipped.upperBound - 1))
                        ))
                    }
                }
            }
        }
        return out
    }
}

// MARK: - Block Indent Padding, Bidi Caret Primary Edge & Zero-Width Letter-Spacing Skip

extension Block {
    /// Left indent and right padding in device px reserved during line breaking (`Block::pad_px`).
    public func padPx(fontSize: Float, scale: Float) -> (left: Float, right: Float) {
        let indent = (indentPt(fontSize: fontSize) * scale).rounded()
        let right: Float = (self == .code) ? indent : 0.0
        return (indent, right)
    }
}

/// Primary (enclosing-direction) caret geometry at embedded bidi run boundaries
/// (`crates/rune-text/src/layout/cursor.rs::primary_x_on_line`, commit `da204e141`).
public enum BidiPrimaryCaret: Sendable {
    public struct VisualCluster: Sendable, Equatable {
        public var start: Int
        public var end: Int
        public var x0: Float
        public var x1: Float
        public var rtl: Bool

        public init(start: Int, end: Int, x0: Float, x1: Float, rtl: Bool) {
            self.start = start
            self.end = end
            self.x0 = x0
            self.x1 = x1
            self.rtl = rtl
        }

        public var leadingX: Float { rtl ? x1 : x0 }
        public var trailingX: Float { rtl ? x0 : x1 }
    }

    /// Computes primary caret X on a visual line, attaching to the lower-level enclosing run
    /// at opposite-direction run boundaries (UAX #9 L2: `pi > ni` iff enclosing level is RTL),
    /// and placing line-edge carets on the base paragraph's leading/trailing edge.
    public static func primaryX(
        clusters: [VisualCluster],
        baseRTL: Bool,
        lineLeadingX: Float,
        lineTrailingX: Float,
        at rawAt: Int
    ) -> Float {
        guard !clusters.isEmpty else { return lineLeadingX }
        let at = clusters.first(where: { $0.start < rawAt && rawAt < $0.end })?.start ?? rawAt
        let prev = clusters.enumerated()
            .filter { $0.element.end <= at }
            .max { $0.element.end < $1.element.end }
        let next = clusters.enumerated()
            .filter { $0.element.start >= at }
            .min { $0.element.start < $1.element.start }

        switch (prev, next) {
        case let ((pi, p)?, (ni, n)?):
            if p.rtl == n.rtl {
                return p.trailingX
            }
            // By UAX #9 L2, logically adjacent opposite-direction clusters have `pi > ni` iff
            // their enclosing bidi level is odd (RTL).
            let enclosingRTL = pi > ni
            return (p.rtl == enclosingRTL) ? p.trailingX : n.leadingX
        case let ((_, p)?, nil):
            if p.rtl != baseRTL { return lineTrailingX }
            return p.trailingX
        case let (nil, (_, n)?):
            if n.rtl != baseRTL { return lineLeadingX }
            return n.leadingX
        case (nil, nil):
            return lineLeadingX
        }
    }
}

/// Format control classification for letter spacing (`cf78d499a`).
public enum TextFormatControls: Sendable {
    /// Returns `true` for Unicode bidi and zero-width format controls (`Cf`, ZWJ/ZWNJ/LRM/RLM/LRI/RLI/FSI/PDI/BOM)
    /// that must never receive added letter spacing (tracking).
    public static func shouldSkipLetterSpacing(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        switch v {
        case 0x00AD, // SOFT HYPHEN
             0x034F, // COMBINING GRAPHEME JOINER
             0x061C, // ARABIC LETTER MARK
             0x200B...0x200F, // ZWSP, ZWNJ, ZWJ, LRM, RLM
             0x202A...0x202E, // LRE, RLE, PDF, LRO, RLO
             0x2060...0x206F, // WORD JOINER, LRI, RLI, FSI, PDI, etc.
             0xFEFF: // BOM / ZWNBSP
            return true
        default:
            return scalar.properties.generalCategory == .format
        }
    }
}

// MARK: - InlineBox Placement & TextMeasure Extensions (`measure_inline`, `ascii_metrics`, `with_fonts`, `rest`)

/// Inline embedded box run positioned at a UTF-8 byte offset (`rune_text::InlineBoxRun`).
public struct InlineBoxRun: Sendable, Equatable, Hashable {
    public var offset: Int
    public var box: InlineBox

    public init(offset: Int, box: InlineBox) {
        self.offset = max(0, offset)
        self.box = box
    }
}

/// Placed inline box rectangle after measuring/shaping (`measure_inline` / layout placement).
public struct PlacedInlineBox: Sendable, Equatable {
    public var index: Int
    public var offset: Int
    public var rect: MotionRect
    public var lineIndex: Int
}

extension InlineBox {
    /// Computes the box's top `y` in layout coordinates given the line's baseline and font metrics
    /// (`InlineAlign` semantics from `crates/rune-text/src/layout/shape.rs`).
    public func resolvedTopY(
        baseline: Float,
        ascent: Float,
        descent: Float,
        xHeight: Float? = nil,
        lineTop: Float,
        lineHeight: Float
    ) -> Float {
        switch align {
        case .baseline:
            let b = self.baseline ?? height
            return baseline - b
        case .textCenter:
            let xh = xHeight ?? (ascent * 0.55)
            return baseline - xh * 0.5 - height * 0.5
        case .middle:
            return lineTop + (lineHeight - height) * 0.5
        case .textTop:
            return baseline - ascent
        case .textBottom:
            return baseline + descent - height
        }
    }
}

extension TextMeasure {
    /// Measures `text` with inline embedded boxes (`InlineBoxRun`) and returns the layout size in
    /// points plus each box's placed rectangle (`rune_text::measure_inline`, commit `0faedf345`).
    public static func measureInline(
        _ text: String,
        spans: [TextSpan] = [],
        inlineBoxes: [InlineBoxRun],
        style: TextStyle,
        maxWidth: Float? = nil
    ) -> (size: Vec2, boxes: [PlacedInlineBox]) {
        guard !inlineBoxes.isEmpty else {
            return (measure(text, spans: spans, style: style, maxWidth: maxWidth), [])
        }
        // Reserve horizontal space before line breaking, so inline boxes participate in wrapping.
        let sorted = inlineBoxes.enumerated().sorted { $0.element.offset < $1.element.offset }
        var effectiveStyle = style
        effectiveStyle.inlineBoxSpacers = inlineBoxes
        if maxWidth != nil && effectiveStyle.wrap == .noWrap {
            effectiveStyle.wrap = .wrap
        }
        return ThreadTextMeasurer.current.withSystem { system in
            let shaped = system.shape(
                text: text,
                spans: spans.isEmpty ? nil : spans,
                style: effectiveStyle,
                maxWidth: maxWidth,
                pixelScale: 1.0,
                emitGlyphs: false
            )
            let ascent = style.size * 0.80
            let descent = style.size * 0.20
            var extraAtByte: [Int: Float] = [:]
            var maxLineH = shaped.size.y
            var placed: [PlacedInlineBox] = []
            placed.reserveCapacity(sorted.count)

            for (origIndex, run) in sorted {
                let clamped = min(max(0, run.offset), text.utf8.count)
                let caret = system.caretRect(in: shaped, utf8Offset: clamped, affinity: .downstream, pixelScale: 1.0)
                let lineIdx = shaped.lineIndex(forUTF8Offset: clamped, affinity: .downstream)
                let lineTop = shaped.lineTopPt(lineIdx)
                let lineH = shaped.lineBoxHeightPt(lineIdx)
                let baseline = shaped.runBaselineDeltaPx(at: clamped) + (lineIdx < shaped.lineBaselinesPx.count
                    ? shaped.lineBaselinesPx[lineIdx]
                    : (lineTop + ascent))
                let y = run.box.resolvedTopY(
                    baseline: baseline,
                    ascent: ascent,
                    descent: descent,
                    lineTop: lineTop,
                    lineHeight: lineH
                )
                let x = caret.x + extraAtByte[clamped, default: 0]
                placed.append(PlacedInlineBox(
                    index: origIndex,
                    offset: clamped,
                    rect: MotionRect.fromXYWH(x, y, run.box.width, run.box.height),
                    lineIndex: lineIdx
                ))
                extraAtByte[clamped, default: 0] += run.box.width
                maxLineH = max(maxLineH, lineTop + run.box.height)
            }
            let fallback = text.isEmpty ? extraAtByte[0, default: 0] : 0
            let outW = TextBoxGeometry.textWidth(max(shaped.size.x, fallback))
            let outH = max(shaped.size.y, maxLineH)
            return (Vec2(outW, outH), placed.sorted { $0.index < $1.index })
        }
    }

    /// Printable-ASCII (`0x20..<0x7F`) glyph advances in points at `scale = 1.0`, the widest advance,
    /// and whether the resolved font face is fixed-pitch (`rune_text::measure::ascii_metrics`).
    public static func asciiMetrics(_ style: TextStyle) -> (advances: [Float], widest: Float, fixedPitch: Bool)? {
        var single = style
        single.wrap = .noWrap
        return ThreadTextMeasurer.current.withSystem { system in
            var advances: [Float] = []
            advances.reserveCapacity(95)
            var widest: Float = 0
            var firstNonZero: Float? = nil
            var fixedPitch = true
            for code in 0x20..<0x7F {
                let s = String(UnicodeScalar(code)!)
                let adv = system.shape(text: s, spans: nil, style: single, maxWidth: nil, pixelScale: 1.0, emitGlyphs: false).size.x
                advances.append(adv)
                if adv > widest { widest = adv }
                if adv > 0 {
                    if let f = firstNonZero {
                        if abs(adv - f) > 0.05 { fixedPitch = false }
                    } else {
                        firstNonZero = adv
                    }
                }
            }
            return (advances, widest, fixedPitch)
        }
    }

    /// Drops the current thread's fallback measurement system
    /// (`rune_text::measure::rest`).
    public static func rest() {
        ThreadTextMeasurer.current.restFallback()
    }
}

// MARK: - Anchored Inline-Box / Pill / SpanBox Line Breaking (`crates/rune-text/src/layout/line_break.rs`, r572)

/// Inline-box flow kind mirroring `parley::InlineBoxKind`.
public enum LineBreakInlineBoxKind: Sendable, Equatable, Hashable {
    case inFlow
    case customOutOfFlow
}

/// Per-line breaking constraint applied by capped multi-pass line breaking (`line_break.rs::LineCap`).
public enum LineBreakCap: Sendable, Equatable {
    case width(Float)
    case chars(UInt32)

    internal var bits: (tag: UInt8, value: UInt32) {
        switch self {
        case .width(let w):
            return (0, w == 0.0 ? Float(0.0).bitPattern : w.bitPattern)
        case .chars(let n):
            return (1, n)
        }
    }
}

/// Line start anchor (`line_break.rs::Anchor`, `5907df078`):
/// `(byteOffset, firstBoxId)` when the line begins with an in-flow inline box
/// (`boxStart <= textStart`), or `(textStart, nil)` when text precedes any inline box.
public struct LineBreakAnchor: Sendable, Equatable, Hashable {
    public var byteOffset: Int
    public var firstBoxId: UInt64?

    public init(byteOffset: Int, firstBoxId: UInt64?) {
        self.byteOffset = byteOffset
        self.firstBoxId = firstBoxId
    }
}

/// O(1) per-line cap map backed by `(paraIndex, LineBreakAnchor)` so shifted downstream lines never
/// inherit stale caps and inline-box-only lines never collide with following text at the same byte
/// offset (`line_break.rs::CapsMap`, `5907df078`).
public struct LineBreakCapsMap: Sendable {
    public struct LineKey: Sendable, Equatable, Hashable {
        public var para: Int
        public var line: Int

        public init(para: Int, line: Int) {
            self.para = para
            self.line = line
        }
    }

    public struct ActiveCap: Sendable, Equatable {
        public var cap: LineBreakCap
        /// `Some(anchor)` for a pill/span-box cap; `nil` for an initial `pretty` cap.
        public var anchor: LineBreakAnchor?

        public init(cap: LineBreakCap, anchor: LineBreakAnchor?) {
            self.cap = cap
            self.anchor = anchor
        }
    }

    private struct AnchoredKey: Hashable, Sendable {
        let para: Int
        let anchor: LineBreakAnchor
    }

    private struct TriedKey: Hashable, Sendable {
        let para: Int
        let anchor: LineBreakAnchor
        let tag: UInt8
        let bits: UInt32
    }

    private var base: [LineKey: LineBreakCap] = [:]
    private var active: [LineKey: ActiveCap] = [:]
    private var byAnchor: [AnchoredKey: LineBreakCap] = [:]
    private var tried: Set<TriedKey> = []

    public init() {}

    public static func fromPretty(_ pretty: [(LineKey, Float)]) -> LineBreakCapsMap {
        var map = LineBreakCapsMap()
        for (k, w) in pretty {
            let cap = LineBreakCap.width(w)
            map.base[k] = cap
            map.active[k] = ActiveCap(cap: cap, anchor: nil)
        }
        return map
    }

    public var isEmpty: Bool { active.isEmpty }

    public func get(_ key: LineKey) -> LineBreakCap? {
        active[key]?.cap
    }

    public func containsAnchored(para: Int, anchor: LineBreakAnchor, cap: LineBreakCap) -> Bool {
        let (tag, bits) = cap.bits
        return tried.contains(TriedKey(para: para, anchor: anchor, tag: tag, bits: bits))
    }

    @discardableResult
    public mutating func insertAnchored(key: LineKey, anchor: LineBreakAnchor, cap: LineBreakCap) -> Bool {
        let (tag, bits) = cap.bits
        let tk = TriedKey(para: key.para, anchor: anchor, tag: tag, bits: bits)
        guard tried.insert(tk).inserted else { return false }
        byAnchor[AnchoredKey(para: key.para, anchor: anchor)] = cap
        active[key] = ActiveCap(cap: cap, anchor: anchor)
        return true
    }

    /// Reconciles active per-line caps against each laid-out line's current `LineBreakAnchor`,
    /// returning per-line stale flags and whether `active` changed (`line_break.rs::collect_misplaced_pills`).
    public mutating func reconcile(
        lines: [(key: LineKey, anchor: LineBreakAnchor)]
    ) -> (staleLines: [Bool], changed: Bool) {
        var changed = false
        var staleLines = [Bool](repeating: false, count: lines.count)
        guard !byAnchor.isEmpty || !active.isEmpty else {
            return (staleLines, false)
        }
        var liveKeys = Set<LineKey>()
        liveKeys.reserveCapacity(lines.count)
        for (li, entry) in lines.enumerated() {
            liveKeys.insert(entry.key)
            let prev = active[entry.key]
            if let prevAnchor = prev?.anchor, prevAnchor != entry.anchor {
                staleLines[li] = true
            }
            let target: ActiveCap?
            if let anchoredCap = byAnchor[AnchoredKey(para: entry.key.para, anchor: entry.anchor)] {
                target = ActiveCap(cap: anchoredCap, anchor: entry.anchor)
            } else if let baseCap = base[entry.key] {
                target = ActiveCap(cap: baseCap, anchor: nil)
            } else {
                target = nil
            }
            if prev != target {
                if let t = target {
                    active[entry.key] = t
                } else {
                    active.removeValue(forKey: entry.key)
                }
                changed = true
            }
        }
        let beforeCount = active.count
        active = active.filter { liveKeys.contains($0.key) }
        if active.count != beforeCount {
            changed = true
        }
        return (staleLines, changed)
    }
}

/// Multi-pass capped line breaker for text containing `InlineBoxRun`s, `PillChip`s, and padded
/// `SpanBoxRun`s, using `(byteOffset, firstBoxId)` anchors (`crates/rune-text/src/layout/line_break.rs`, `5907df078`).
public enum InlineLineBreaker {
    /// Bit flag tagging embedded `InlineBoxRun` items (`rune_text::INLINE_BOX`).
    public static let inlineBoxFlag: UInt64 = 1 << 60
    /// Bit flag tagging pill lead/trail inline boxes (`rune_text::PILL_BOX`).
    public static let pillBoxFlag: UInt64 = 1 << 61
    /// Bit flag tagging span-box lead/trail spacer boxes (`rune_text::SPAN_BOX`).
    public static let spanBoxFlag: UInt64 = 1 << 62
    /// Bit flag tagging bare icon pill boxes (`rune_text::PILL_BARE`).
    public static let pillBareFlag: UInt64 = 1 << 59

    public struct PositionedBox: Sendable, Equatable {
        public var id: UInt64
        public var x: Float
        public var width: Float
        public var height: Float
        public var kind: LineBreakInlineBoxKind

        public init(
            id: UInt64,
            x: Float,
            width: Float,
            height: Float = 0,
            kind: LineBreakInlineBoxKind = .inFlow
        ) {
            self.id = id
            self.x = x
            self.width = width
            self.height = height
            self.kind = kind
        }
    }

    public struct BoxMeta: Sendable, Equatable {
        public var index: Int
        public var ordinal: Int

        public init(index: Int, ordinal: Int) {
            self.index = index
            self.ordinal = ordinal
        }
    }

    public struct Line: Sendable, Equatable {
        public var paraIndex: Int
        public var lineInPara: Int
        public var textRange: Range<Int>
        public var boxes: [PositionedBox]
        public var advance: Float
        public var hangingAdvance: Float
        public var anchor: LineBreakAnchor

        public func inlineBoxCount(mask: UInt64) -> Int {
            boxes.reduce(0) { $0 + (($1.id & mask) != 0 ? 1 : 0) }
        }
    }

    public struct Result: Sendable, Equatable {
        public var lines: [Line]
        public var passes: Int
    }

    /// Computes a line's start anchor (`line_break.rs::line_anchor`, `5907df078`).
    public static func lineAnchor(
        textRange: Range<Int>,
        boxes: [PositionedBox],
        boxMeta: [UInt64: BoxMeta]
    ) -> LineBreakAnchor {
        let textStart = textRange.lowerBound <= textRange.upperBound ? textRange.lowerBound : Int.max
        var firstBox: (index: Int, ordinal: Int, id: UInt64)?
        for box in boxes where box.kind == .inFlow {
            guard let meta = boxMeta[box.id] else { continue }
            if let cur = firstBox {
                if meta.index < cur.index || (meta.index == cur.index && meta.ordinal < cur.ordinal) {
                    firstBox = (meta.index, meta.ordinal, box.id)
                }
            } else {
                firstBox = (meta.index, meta.ordinal, box.id)
            }
        }
        if let first = firstBox, first.index <= textStart {
            return LineBreakAnchor(byteOffset: first.index, firstBoxId: first.id)
        }
        return LineBreakAnchor(byteOffset: textStart, firstBoxId: nil)
    }

    private enum Token {
        case paragraphEnd(Int)
        case box(id: UInt64, byteIndex: Int, width: Float, height: Float)
        case text(range: Range<Int>, width: Float, isWhitespace: Bool)
    }

    private struct RawLine {
        var paraIndex: Int
        var lineInPara: Int
        var room: Float
        var textRange: Range<Int>
        var boxes: [PositionedBox]
        var advance: Float
        var hangingAdvance: Float
        var tokens: [(token: Token, x: Float)]
    }

    /// Multi-pass capped layout matching `line_break.rs::break_lines_with_blocks_at` for
    /// single- or multi-paragraph text with `InlineBoxRun`, `PillChip`, and `SpanBoxRun` items.
    public static func layout(
        content: String,
        pills: [PillChip] = [],
        spanBoxes: [SpanBoxRun] = [],
        inlineBoxes: [InlineBoxRun] = [],
        style: TextStyle,
        scale: Float = 1.0,
        maxWidth: Float?,
        wrapAnywhere: Bool = false
    ) -> Result {
        let utf8 = Array(content.utf8)
        let totalBytes = utf8.count
        let pillMetrics = PillMetrics(size: style.size)

        // Build all inline boxes + their (byteIndex, ordinal) metadata.
        var allBoxes: [(byteIndex: Int, group: Int, ord: Int, id: UInt64, width: Float, height: Float)] = []
        var nextOrd = 0
        for (i, ib) in inlineBoxes.enumerated() {
            let at = min(max(0, ib.offset), totalBytes)
            allBoxes.append((at, 1, nextOrd, inlineBoxFlag | UInt64(i), ib.box.width * scale, ib.box.height * scale))
            nextOrd += 1
        }
        for (i, pill) in pills.enumerated() {
            let lo = min(max(0, pill.range.lowerBound), totalBytes)
            let hi = min(max(lo, pill.range.upperBound), totalBytes)
            let leadId = pillBoxFlag | (pill.isBare ? pillBareFlag : 0) | (UInt64(i) << 1)
            let trailId = leadId | 1
            let (leadW, trailW) = pillMetrics.spacersPx(for: pill, scale: scale)
            allBoxes.append((lo, 2, nextOrd, leadId, leadW, style.size * scale))
            nextOrd += 1
            if !pill.isBare && pill.inlineImage == nil {
                allBoxes.append((hi, 0, nextOrd, trailId, trailW, style.size * scale))
                nextOrd += 1
            }
        }
        for (i, sb) in spanBoxes.enumerated() {
            let lo = min(max(0, Int(sb.start)), totalBytes)
            let hi = min(max(lo, Int(sb.end)), totalBytes)
            let leadId = spanBoxFlag | (UInt64(i) << 1)
            let trailId = leadId | 1
            let leftPx = PillMetrics.spacerPx(sb.style.padLeft, scale: scale)
            let rightPx = PillMetrics.spacerPx(sb.style.padRight, scale: scale)
            if !sb.style.isOpenStart && leftPx > 0 {
                allBoxes.append((lo, 2, nextOrd, leadId, leftPx, style.size * scale))
                nextOrd += 1
            }
            if !sb.style.isOpenEnd && rightPx > 0 {
                allBoxes.append((hi, 0, nextOrd, trailId, rightPx, style.size * scale))
                nextOrd += 1
            }
        }

        // Order boxes deterministically: closing trailers (group 0) before inline boxes (group 1)
        // before opening pill/span leads (group 2) at the same byte offset.
        allBoxes.sort { a, b in
            if a.byteIndex != b.byteIndex { return a.byteIndex < b.byteIndex }
            if a.group != b.group { return a.group < b.group }
            return a.ord < b.ord
        }
        var boxMeta: [UInt64: BoxMeta] = [:]
        boxMeta.reserveCapacity(allBoxes.count)
        for (ord, b) in allBoxes.enumerated() {
            if boxMeta[b.id] == nil {
                boxMeta[b.id] = BoxMeta(index: b.byteIndex, ordinal: ord)
            }
        }

        // Collect all split byte boundaries (box attachment points + whitespace boundaries).
        var boundaries = Set<Int>([0, totalBytes])
        for b in allBoxes { boundaries.insert(b.byteIndex) }
        var idx = 0
        while idx < totalBytes {
            let isWS = utf8[idx] == 0x20 || utf8[idx] == 0x09
            if isWS {
                boundaries.insert(idx)
                while idx < totalBytes && (utf8[idx] == 0x20 || utf8[idx] == 0x09) { idx += 1 }
                boundaries.insert(idx)
            } else if utf8[idx] == 0x0A {
                boundaries.insert(idx)
                idx += 1
                boundaries.insert(idx)
            } else {
                idx += 1
            }
        }
        let sortedBounds = boundaries.sorted()

        // Pre-measure text tokens once via `TextMeasure.measure` so widths match font metrics.
        var measureStyle = style
        measureStyle.wrap = .noWrap
        var tokens: [Token] = []
        var boxCursor = 0
        var advances: [Character: Float] = [:]
        func emitBoxes(at offset: Int, groups: Set<Int>) {
            while boxCursor < allBoxes.count && allBoxes[boxCursor].byteIndex == offset && groups.contains(allBoxes[boxCursor].group) {
                let b = allBoxes[boxCursor]
                tokens.append(.box(id: b.id, byteIndex: b.byteIndex, width: b.width, height: b.height))
                boxCursor += 1
            }
        }
        for segIdx in 0..<(sortedBounds.count - 1) {
            let lo = sortedBounds[segIdx]
            let hi = sortedBounds[segIdx + 1]
            emitBoxes(at: lo, groups: [0, 1, 2])
            if hi > lo {
                let slice = String(decoding: utf8[lo..<hi], as: UTF8.self)
                if slice == "\n" { tokens.append(.paragraphEnd(hi)); continue }
                let isWS = utf8[lo..<hi].allSatisfy { $0 == 0x20 || $0 == 0x09 }
                let w = TextMeasure.measure(slice, style: measureStyle, maxWidth: nil).x * scale
                if wrapAnywhere, !isWS, let limit = maxWidth, w > limit * scale {
                    // Only an oversize word needs emergency opportunities. Preserve
                    // ligatures and kerning in the other premeasured chunks.
                    var start = lo
                    for cluster in slice {
                        let stop = start + cluster.utf8.count
                        let advance = advances[cluster] ?? TextMeasure.measure(
                            String(cluster), style: measureStyle, maxWidth: nil).x * scale
                        advances[cluster] = advance
                        tokens.append(.text(range: start..<stop, width: advance, isWhitespace: false))
                        start = stop
                    }
                } else {
                    tokens.append(.text(range: lo..<hi, width: w, isWhitespace: isWS))
                }
            }
        }
        emitBoxes(at: totalBytes, groups: [0, 1, 2])

        let scaledMax = maxWidth.map { $0 * scale }
        var caps = LineBreakCapsMap()
        let pillPairs = pills.count
        let spanBoxCount = allBoxes.filter { ($0.id & spanBoxFlag) != 0 }.count
        let maxPasses = 1 + 4 * (pillPairs + spanBoxCount)
        var passes = 0
        var lastRaw: [RawLine] = []

        for _ in 0..<maxPasses {
            passes += 1
            lastRaw = breakTokensCapped(tokens: tokens, maxWidth: scaledMax, caps: caps)
            guard scaledMax != nil, pillPairs > 0 || spanBoxCount > 0 else { break }
            let changed = collectMisplaced(
                lines: lastRaw,
                boxMeta: boxMeta,
                wrapAnywhere: wrapAnywhere,
                caps: &caps
            )
            if !changed { break }
        }

        let finalLines: [Line] = lastRaw.map { raw in
            let anchor = lineAnchor(textRange: raw.textRange, boxes: raw.boxes, boxMeta: boxMeta)
            return Line(
                paraIndex: raw.paraIndex,
                lineInPara: raw.lineInPara,
                textRange: raw.textRange,
                boxes: raw.boxes,
                advance: raw.advance,
                hangingAdvance: raw.hangingAdvance,
                anchor: anchor
            )
        }
        return Result(lines: finalLines, passes: passes)
    }

    private static func breakTokensCapped(
        tokens: [Token],
        maxWidth: Float?,
        caps: LineBreakCapsMap
    ) -> [RawLine] {
        let baseRoom = maxWidth ?? Float.greatestFiniteMagnitude
        var out: [RawLine] = []
        var paragraph = 0
        var lineInPara = 0
        var curTokens: [(token: Token, x: Float)] = []
        var curBoxes: [PositionedBox] = []
        var curX: Float = 0
        var curHanging: Float = 0
        var textLo: Int? = nil
        var textHi: Int = 0
        var fallbackOffset: Int = 0

        func currentCap() -> Float {
            if let cap = caps.get(LineBreakCapsMap.LineKey(para: paragraph, line: lineInPara)) {
                switch cap {
                case .width(let w): return max(0, w)
                case .chars(let n): return curTokens.count < Int(n) ? .greatestFiniteMagnitude : -1
                }
            }
            return baseRoom
        }

        func flushLine(force: Bool = false) {
            guard force || !curTokens.isEmpty else { return }
            let tr: Range<Int>
            if let lo = textLo {
                tr = lo..<textHi
            } else {
                tr = fallbackOffset..<fallbackOffset
            }
            out.append(RawLine(
                paraIndex: paragraph,
                lineInPara: lineInPara,
                room: baseRoom,
                textRange: tr,
                boxes: curBoxes,
                advance: curX,
                hangingAdvance: curHanging,
                tokens: curTokens
            ))
            lineInPara += 1
            curTokens = []
            curBoxes = []
            curX = 0
            curHanging = 0
            textLo = nil
            textHi = 0
        }

        for tok in tokens {
            let capW = currentCap()
            switch tok {
            case .paragraphEnd(let byte):
                flushLine(force: true)
                paragraph += 1
                lineInPara = 0
                fallbackOffset = byte
            case .box(let id, let byteIdx, let w, let h):
                if !curTokens.isEmpty && curX + w > capW + 1e-4 {
                    flushLine()
                }
                if curTokens.isEmpty { fallbackOffset = byteIdx }
                let x = curX
                curBoxes.append(PositionedBox(id: id, x: x, width: w, height: h, kind: .inFlow))
                curTokens.append((tok, x))
                curX += w
                curHanging = 0
            case .text(let range, let w, let isWS):
                if isWS {
                    if curTokens.isEmpty { fallbackOffset = range.lowerBound }
                    let x = curX
                    curTokens.append((tok, x))
                    if textLo == nil { textLo = range.lowerBound }
                    textHi = range.upperBound
                    curX += w
                    curHanging += w
                } else {
                    if !curTokens.isEmpty && curX + w > capW + 1e-4 {
                        flushLine()
                    }
                    if curTokens.isEmpty { fallbackOffset = range.lowerBound }
                    let x = curX
                    curTokens.append((tok, x))
                    if textLo == nil { textLo = range.lowerBound }
                    textHi = range.upperBound
                    curX += w
                    curHanging = 0
                }
            }
        }
        if case .paragraphEnd = tokens.last { flushLine(force: true) } else { flushLine() }
        return out
    }

    private static func hasLabelOnLine(_ line: RawLine, leadIndex: Int, trailEnd: Int) -> Bool {
        for (tok, _) in line.tokens {
            if case .text(let range, _, _) = tok, range.lowerBound < trailEnd && range.upperBound > leadIndex {
                return true
            }
        }
        return false
    }

    /// Tokens remain in logical order even for RTL paragraphs. The leading
    /// box may have a contiguous prefix such as an opening parenthesis.
    /// Back up to the previous whitespace or inline object in that case.
    private static func prefixWidth(_ box: PositionedBox, in line: RawLine) -> Float {
        var prefix: Float = 0
        for (token, _) in line.tokens {
            switch token {
            case .box(let id, _, _, _):
                if id == box.id { return prefix }
                prefix = 0
            case .text(_, let width, let space):
                prefix = space ? 0 : prefix + width
            case .paragraphEnd:
                prefix = 0
            }
        }
        return 0
    }

    private static func shrinkBefore(_ box: PositionedBox, prefix: Float, backstep: Bool) -> LineBreakCap {
        if prefix > 0 { return .width(box.x - min(prefix * 0.5, 0.5)) }
        if backstep && box.width <= 0 { return .width(max(0, box.x - 0.5)) }
        return .width(box.x + box.width * 0.5)
    }

    /// Attach a lead spacer to at least one visible grapheme. When an
    /// emergency break is necessary, a cluster count progresses even if
    /// a zero-width isolate would leave the pixel cap unchanged.
    private static func orphanFix(_ line: RawLine, next: RawLine, trail: UInt64,
                                  meta: [UInt64: BoxMeta], anywhere: Bool,
                                  previous: LineBreakCap?) -> LineBreakCap? {
        guard next.paraIndex == line.paraIndex else { return nil }
        var width: Float = 0
        var wordEnd = -1
        var extra: UInt32 = 0
        var visible = false
        for (token, _) in next.tokens {
            guard case .text(let range, let advance, let space) = token else { continue }
            if space { break }
            if anywhere && visible && line.advance + width + advance > line.room + 0.5 {
                let count = UInt32(clamping: line.tokens.count) &+ extra
                if case .chars(let old) = previous, count <= old { return .chars(old &+ 1) }
                return .chars(count)
            }
            width += advance
            wordEnd = range.upperBound
            extra &+= 1
            if advance > 0 { visible = true }
        }
        guard width > 0 else { return nil }
        let after = meta[trail]?.index == wordEnd ?
            next.boxes.first(where: { $0.id == trail })?.width ?? 0 : 0
        return .width(line.advance + width + after + 1)
    }

    private static func collectMisplaced(
        lines: [RawLine],
        boxMeta: [UInt64: BoxMeta],
        wrapAnywhere: Bool,
        caps: inout LineBreakCapsMap
    ) -> Bool {
        let lineAnchors: [(key: LineBreakCapsMap.LineKey, anchor: LineBreakAnchor)] = lines.map { raw in
            (
                key: LineBreakCapsMap.LineKey(para: raw.paraIndex, line: raw.lineInPara),
                anchor: lineAnchor(textRange: raw.textRange, boxes: raw.boxes, boxMeta: boxMeta)
            )
        }
        let reconciliation = caps.reconcile(lines: lineAnchors)
        let staleLines = reconciliation.staleLines
        var changed = reconciliation.changed
        var skipLine: LineBreakCapsMap.LineKey? = nil

        for (li, line) in lines.enumerated() {
            let key = lineAnchors[li].key
            if staleLines[li] || skipLine == key { continue }
            let anchor = lineAnchors[li].anchor
            let pillBoxes = line.boxes.filter { ($0.id & pillBoxFlag) != 0 }
            var adjusted = false

            for (k, lead) in pillBoxes.enumerated() where (lead.id & 1) == 0 {
                let trail = pillBoxes.first { $0.id == (lead.id | 1) }
                if let t = trail, t.x + t.width <= line.room + 0.5 {
                    continue
                }
                guard let leadMeta = boxMeta[lead.id] else { continue }
                let trailEnd = boxMeta[lead.id | 1]?.index ?? Int.max
                let isBare = (lead.id & pillBareFlag) != 0
                let hasLabel = hasLabelOnLine(line, leadIndex: leadMeta.index, trailEnd: trailEnd)
                if isBare && hasLabel && line.advance - line.hangingAdvance <= line.room + 0.5 {
                    continue
                }
                var first = k
                while first >= 2
                    && (pillBoxes[first - 1].id & 1) == 1
                    && abs(pillBoxes[first - 1].x + pillBoxes[first - 1].width - pillBoxes[first].x) < 0.5
                    && pillBoxes[first - 2].id == (pillBoxes[first - 1].id & ~UInt64(1)) {
                    first -= 2
                }
                let initial = pillBoxes[first]
                let prefix = prefixWidth(initial, in: line)
                let fix: LineBreakCap?
                if initial.x - prefix < 0.5 {
                    if trail != nil {
                        fix = nil
                    } else if !hasLabel, li + 1 < lines.count {
                        fix = orphanFix(line, next: lines[li + 1], trail: lead.id | 1,
                                        meta: boxMeta, anywhere: wrapAnywhere, previous: caps.get(key))
                    } else if li + 1 < lines.count {
                        let next = lines[li + 1]
                        if let t = next.boxes.first(where: { $0.id == (lead.id | 1) }), t.x < 0.5 {
                            fix = .width(line.advance + t.x + t.width + 1.0)
                        } else {
                            fix = nil
                        }
                    } else {
                        fix = nil
                    }
                } else {
                    fix = shrinkBefore(initial, prefix: prefix, backstep: true)
                }
                if let capVal = fix, caps.insertAnchored(key: key, anchor: anchor, cap: capVal) {
                    changed = true
                    skipLine = LineBreakCapsMap.LineKey(para: key.para, line: key.line + 1)
                    adjusted = true
                    break
                }
            }
            if adjusted { continue }

            // Padded `SpanBoxRun` orphan lead spacer at end of line (keep spacer with first word).
            let lr = line.textRange
            if let lead = line.boxes.first(where: { box in
                guard (box.id & spanBoxFlag) != 0, (box.id & 1) == 0, let meta = boxMeta[box.id] else { return false }
                let emptyAfter = lr.lowerBound >= lr.upperBound || meta.index >= lr.upperBound
                return emptyAfter
            }) {
                let prefix = prefixWidth(lead, in: line)
                let fix: LineBreakCap?
                if lead.x - prefix < 0.5 {
                    fix = li + 1 < lines.count
                        ? orphanFix(line, next: lines[li + 1], trail: lead.id | 1,
                                    meta: boxMeta, anywhere: wrapAnywhere, previous: caps.get(key))
                        : nil
                } else {
                    fix = shrinkBefore(lead, prefix: prefix, backstep: false)
                }
                if let fix, caps.insertAnchored(key: key, anchor: anchor, cap: fix) {
                    changed = true
                    skipLine = LineBreakCapsMap.LineKey(para: key.para, line: key.line + 1)
                    continue
                }
            }
            // A trailing pad by itself at the start of the next line:
            // move its last word down. When that word cannot move, widen
            // the current line once to contain the pad with its text.
            if li + 1 < lines.count, lines[li + 1].paraIndex == line.paraIndex {
                let next = lines[li + 1]
                if let trail = next.boxes.first(where: { box in
                    guard (box.id & spanBoxFlag) != 0, (box.id & 1) == 1,
                          let meta = boxMeta[box.id] else { return false }
                    return box.x < 0.5 && meta.index <= next.textRange.lowerBound
                }) {
                    let shrink = LineBreakCap.width(max(1, line.advance - 1))
                    let cap: LineBreakCap = line.advance > 1.5 &&
                        !caps.containsAnchored(para: key.para, anchor: anchor, cap: shrink)
                        ? shrink : .width(line.advance + trail.x + trail.width + 1)
                    if caps.insertAnchored(key: key, anchor: anchor, cap: cap) {
                        changed = true
                        skipLine = LineBreakCapsMap.LineKey(para: key.para, line: key.line + 1)
                    }
                }
            }
        }
        return changed
    }
}
