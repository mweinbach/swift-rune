import Foundation
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
#endif

/// Retention policy for shaped and broken text layouts (`layout_cache::Keep`).
public enum TextKeep: Sendable, Hashable {
    case cached
    case owned
    case secret
}

#if os(WASI) && RUNE_BROWSER_TEXT
internal final class BrowserLabelDecorations {
    var backgrounds: [(SIMD4<Float>, Color)] = []
    var underlines: [SIMD4<Float>] = []
    var strikethroughs: [SIMD4<Float>] = []
    var underlineEnds: [Float] = []

    func apply(to shaped: inout ShapedText) {
        shaped.backgrounds = backgrounds
        shaped.underlines = underlines
        shaped.strikethroughs = strikethroughs
        shaped.underlineLineEndsPt = underlineEnds
    }
}
#endif

/// Visible vertical interval in the text layout's local points.
public struct TextRasterWindow: Hashable, Sendable {
    public var lowerY: Float
    public var upperY: Float

    public init(lowerY: Float, upperY: Float) {
        self.lowerY = lowerY
        self.upperY = upperY
    }

    internal func intersects(_ top: Float, _ bottom: Float) -> Bool {
        lowerY < upperY && top < upperY && lowerY < bottom
    }

    /// The shaping band includes two ems, allowing a large span on a neighbouring line to reach the clip.
    internal func expanded(for style: TextStyle, spans: [TextSpan]?, scale: Float) -> Self {
        let em = max(style.size, style.lineHeight ?? style.size, spans?.compactMap(\.size).max() ?? 0)
        let pad = 2 * em + 2 / max(scale, 0.0625)
        return Self(lowerY: lowerY - pad, upperY: upperY + pad)
    }

    /// First line index whose bottom reaches or passes `bandStart` (in points)
    /// (`atlas/glyph_emit.rs::first_line_in_band`, `b765b9ad2`).
    internal static func firstLineInBand(in layout: ShapedText, bandStart: Float) -> Int {
        var lo = 0
        if bandStart > 0 {
            var hi = layout.lineCount
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if layout.lineTopPt(mid) + layout.lineBoxHeightPt(mid) < bandStart {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
        }
        return lo
    }

    /// Search the measured line boxes; glyph masks are requested only for candidate lines.
    internal func lines(in layout: ShapedText) -> Range<Int> {
        // Y coordinates restart in each column, so this one-dimensional
        // search can only cull single-column layouts.
        if layout.columns != nil { return 0..<layout.lineCount }
        let start = Self.firstLineInBand(in: layout, bandStart: lowerY)
        var lo = start
        var hi = layout.lineCount
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if layout.lineTopPt(mid) > upperY { hi = mid } else { lo = mid + 1 }
        }
        return start..<max(start, lo)
    }

    /// Clips and origins are device coordinates. Captured or turned layers paint in their own space.
    internal static func paint(top: Float, bottom: Float, viewport: Float, origin: Float,
                               scale: Float, margin: Float, transformed: Bool) -> Self? {
        guard !transformed, scale > 0, scale.isFinite else { return nil }
        return Self(lowerY: (max(top, -margin) - origin) / scale,
                    upperY: (min(bottom, viewport + margin) - origin) / scale)
    }
}

/// Result of classifying a text edit for incremental paragraph / prefix reuse (`text_layout::edited`).
public enum TextEditKind: Sendable, Equatable {
    case unchanged
    case prefixAppend(commonUTF8Bytes: Int)
    case edit(prefixUTF8Bytes: Int, suffixUTF8Bytes: Int)
    case fullReplace

    /// True when `was != now` and shared prefix + suffix covers at least half of `max(was.utf8.count, now.utf8.count)` (`text_layout::edited`).
    public var isEdit: Bool {
        switch self {
        case .prefixAppend, .edit:
            return true
        case .unchanged, .fullReplace:
            return false
        }
    }
}

public enum TextLayoutRebreak {
    /// Classifies an edit from `was` to `now` (`text_layout::edited`).
    public static func edited(was: String, now: String) -> TextEditKind {
        if was == now {
            return .unchanged
        }
        let a = Array(was.utf8)
        let b = Array(now.utf8)
        let minLen = min(a.count, b.count)
        var prefix = 0
        while prefix < minLen && a[prefix] == b[prefix] {
            prefix += 1
        }
        let maxSuffix = min(a.count - prefix, b.count - prefix)
        var suffix = 0
        while suffix < maxSuffix && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        guard 2 * (prefix + suffix) >= max(a.count, b.count) else {
            return .fullReplace
        }
        if suffix == 0 && prefix == a.count {
            return .prefixAppend(commonUTF8Bytes: prefix)
        }
        return .edit(prefixUTF8Bytes: prefix, suffixUTF8Bytes: suffix)
    }
}

extension TextSpan {
    /// The same font, decoration geometry and line breaking apply throughout a foreground-only run.
    var affectsLayout: Bool {
        !text.isEmpty && (weight != nil || italic || monospace || size != nil || background != nil
            || underline || strikethrough || overline || hasSpanStyle)
    }

    static func layoutSpans(_ spans: [TextSpan]?) -> [TextSpan]? {
        guard let spans else { return nil }
        var hasLayoutEffect = false
        var hasInlineMono = false
        for i in spans.indices {
            if spans[i].text.isEmpty { continue }
            if spans[i].affectsLayout { hasLayoutEffect = true }
            if spans[i].monospace { hasInlineMono = true }
        }
        guard hasLayoutEffect else { return nil }
        var result: [TextSpan] = []
        var plain = ""
        for i in spans.indices {
            let span = spans[i]
            if span.text.isEmpty { continue }
            if span.affectsLayout {
                if !plain.isEmpty {
                    result.append(TextSpan(plain))
                    plain = ""
                }
                // Flattened rich text splits even the enclosing font range at syntax-color edges.
                // Keep decoration edges and smaller padding spans next to inline code intact.
                let canMerge = !result.isEmpty
                    && result[result.count - 1].sharesFont(with: span)
                    && (span.size == nil || span.monospace || !hasInlineMono)
                if canMerge {
                    result[result.count - 1].text.append(span.text)
                } else {
                    var layout = span
                    layout.color = nil
                    result.append(layout)
                }
            } else {
                plain.append(span.text)
            }
        }
        if !plain.isEmpty { result.append(TextSpan(plain)) }
        return result
    }

    @inline(never)
    private func sharesFont(with other: TextSpan) -> Bool {
        background == nil && other.background == nil && !underline && !other.underline
            && !strikethrough && !other.strikethrough && !overline && !other.overline
            && weight == other.weight && size == other.size
            && italic == other.italic && monospace == other.monospace
            && fontFamily == other.fontFamily && fontFeatures == other.fontFeatures
    }
}

/// Foreground spans are ordered in logical UTF-8 coordinates. The glyph order can be visual (RTL).
/// Backed by `SpanMap<Color>` for O(N log N) flattening of overlapping ranges and O(log N) / O(1) cursor lookup.
enum TextSpanInkMap: Sendable {
    case full(SpanMap<Color>)
    /// A proven, disjoint array can be read directly from the producer's
    /// buffer. Avoid creating a table of layout spans for a paint-only edit.
    case compact([ColorSpan])

    init(_ spans: [TextSpan]?) {
        guard let spans else {
            self = .full(SpanMap())
            return
        }
        var items: [(Range<Int>, Color)] = []
        var byte = 0
        for span in spans {
            let end = byte + span.text.utf8.count
            if let color = span.color, end > byte { items.append((byte..<end, color)) }
            byte = end
        }
        self = .full(SpanMap(items))
    }

    /// Initializes directly from arbitrary (possibly overlapping) UTF-8 byte ranges; later spans win (`04ec41897`).
    init(ranges: [(Range<Int>, Color)]) {
        self = .full(SpanMap(ranges))
    }

    var isEmpty: Bool {
        switch self {
        case .full(let map): map.isEmpty
        case .compact(let colors): colors.isEmpty
        }
    }

    /// Fingerprint only ink that paints this paragraph. An adjacent recolor or
    /// appended text must leave settled lines eligible for replay.
    func colors(in bytes: Range<Int>) -> [SpanMap<Color>.Entry] {
        guard !isEmpty, !bytes.isEmpty else { return [] }
        var result: [SpanMap<Color>.Entry] = []
        let entries: [SpanMap<Color>.Entry]
        switch self {
        case .full(let map):
            entries = map.entries
        case .compact(let colors):
            for run in colors[colors.colorIndex(at: bytes.lowerBound)...] {
                guard run.start < bytes.upperBound else { break }
                result.append(.init(start: max(run.start, bytes.lowerBound), end: min(run.end, bytes.upperBound),
                                    value: run.color))
            }
            return result
        }
        var index = partitionPoint(entries) { $0.end <= bytes.lowerBound }
        while index < entries.count, entries[index].start < bytes.upperBound {
            let run = entries[index]
            result.append(.init(start: max(run.start, bytes.lowerBound), end: min(run.end, bytes.upperBound),
                                value: run.value))
            index += 1
        }
        return result
    }

    #if os(Linux)
    /// Native coverage can stay in its measured tiles when the entire row has one foreground.
    func varies(in bytes: Range<Int>) -> Bool {
        guard !bytes.isEmpty else { return false }
        let entries: [SpanMap<Color>.Entry]
        switch self {
        case .full(let map):
            entries = map.entries
        case .compact(let colors):
            var i = colors.colorIndex(at: bytes.lowerBound)
            guard i < colors.count else { return false }
            if colors[i].start > bytes.lowerBound { return colors[i].start < bytes.upperBound }
            while colors[i].end < bytes.upperBound {
                let next = i + 1
                guard next < colors.count, colors[next].start == colors[i].end,
                      colors[next].color == colors[i].color else { return true }
                i = next
            }
            return false
        }
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if bytes.lowerBound >= entries[mid].range.upperBound { lo = mid + 1 } else { hi = mid }
        }
        guard lo < entries.count else { return false }
        if entries[lo].range.lowerBound > bytes.lowerBound {
            return entries[lo].range.lowerBound < bytes.upperBound
        }
        var index = lo
        while entries[index].range.upperBound < bytes.upperBound {
            let next = index + 1
            guard next < entries.count, entries[next].range.lowerBound == entries[index].range.upperBound,
                  entries[next].value == entries[index].value else { return true }
            index = next
        }
        return false
    }
    #endif

    func drawn(in cut: TextElision) -> Self {
        var clipped: [(Range<Int>, Color)] = []
        switch self {
        case .full(let map):
            for entry in map.entries {
                let bytes = cut.mark(entry.start, entry.end, isLink: false)
                if !bytes.isEmpty { clipped.append((bytes, entry.value)) }
            }
        case .compact(let colors):
            for entry in colors {
                let bytes = cut.mark(entry.start, entry.end, isLink: false)
                if !bytes.isEmpty { clipped.append((bytes, entry.color)) }
            }
        }
        return Self(ranges: clipped)
    }
}

extension TextElision {
    /// Remaps `boxes` onto drawn UTF-8 byte offsets into `out`, clearing `out` first
    /// (`crates/rune/src/runtime/commit/text_layout.rs::Elision::inline_boxes_into`, commit `eeb2a18f3`).
    ///
    /// When `head == tail < contentLength` (empty cut before end of content, e.g. head/middle elision),
    /// boxes at or past `tail` shift past the marker (`afterEllipsis`), while an end-of-text
    /// box at `head == tail == contentLength` stays at `contentLength` before the ellipsis.
    public func inlineBoxesInto(_ boxes: [InlineBoxRun], contentLength: Int, into out: inout [InlineBoxRun]) {
        out.removeAll(keepingCapacity: true)
        guard !boxes.isEmpty else { return }
        out.reserveCapacity(boxes.count)
        for b in boxes {
            if let mapped = inlineOffset(b.offset, contentLength: contentLength) {
                out.append(InlineBoxRun(offset: mapped, box: b.box))
            }
        }
    }

    /// Project one ordinal without losing the identity of its sibling boxes.
    internal func inlineOffset(_ at: Int, contentLength: Int) -> Int? {
        if at < head { return at }
        if at > tail { return afterEllipsis + (at - tail) }
        if at == tail && tail < contentLength { return afterEllipsis }
        if head == tail && at == contentLength { return at }
        return nil
    }

    /// Convenience returning remapped inline boxes (`Elision::inline_boxes`).
    public func inlineBoxes(_ boxes: [InlineBoxRun], contentLength: Int) -> [InlineBoxRun] {
        var out: [InlineBoxRun] = []
        inlineBoxesInto(boxes, contentLength: contentLength, into: &out)
        return out
    }

    /// Remaps `spanBoxes` onto the drawn string into `out`, clearing `out` first
    /// (`text_layout.rs::Elision::span_boxes_into`, upstream `99e3b6c4a`).
    public func spanBoxesInto(_ boxes: [SpanBoxRun], into out: inout [SpanBoxRun]) {
        out.removeAll(keepingCapacity: true)
        guard !boxes.isEmpty else { return }
        out.reserveCapacity(boxes.count)
        for b in boxes {
            let mapped = mark(Int(b.start), Int(b.end), isLink: false)
            if mapped.lowerBound < mapped.upperBound {
                out.append(SpanBoxRun(
                    start: UInt32(mapped.lowerBound),
                    end: UInt32(mapped.upperBound),
                    style: b.style
                ))
            }
        }
    }

    /// Convenience returning remapped `SpanBoxRun`s (`Elision::span_boxes`).
    public func spanBoxes(_ boxes: [SpanBoxRun]) -> [SpanBoxRun] {
        var out: [SpanBoxRun] = []
        spanBoxesInto(boxes, into: &out)
        return out
    }

    /// Remaps `noWrapRanges` onto the drawn string into `out`, clearing `out` first
    /// (`text_layout.rs::Elision::no_wrap_ranges_into`, upstream `27807fd84`).
    public func noWrapRangesInto(_ ranges: [Range<Int>], into out: inout [Range<Int>]) {
        out.removeAll(keepingCapacity: true)
        guard !ranges.isEmpty else { return }
        out.reserveCapacity(ranges.count)
        for r in ranges {
            let mapped = mark(r.lowerBound, r.upperBound, isLink: false)
            if mapped.lowerBound < mapped.upperBound {
                out.append(mapped)
            }
        }
    }

    /// Convenience returning remapped no-wrap ranges (`Elision::no_wrap_ranges`).
    public func noWrapRanges(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        noWrapRangesInto(ranges, into: &out)
        return out
    }

    /// Drawn byte range of a pill covering `start..<end` when it lies wholly before or after the
    /// cut; `nil` when it falls inside or straddles the cut (`Elision::pill_range`, `99e3b6c4a`).
    public func pillRange(start: Int, end: Int) -> Range<Int>? {
        if start >= end {
            return nil
        } else if end <= head {
            return start..<end
        } else if start >= tail {
            let a = afterEllipsis
            return (a + start - tail)..<(a + end - tail)
        } else {
            return nil
        }
    }

    /// Keeps and remaps whole pills onto the drawn string into `out`, dropping any pill inside
    /// or straddling the cut (`Elision::pills_into`, upstream `99e3b6c4a`).
    public func pillsInto(_ pills: [PillChip], into out: inout [PillChip]) {
        out.removeAll(keepingCapacity: true)
        guard !pills.isEmpty else { return }
        out.reserveCapacity(pills.count)
        for p in pills {
            if let mapped = pillRange(start: p.range.lowerBound, end: p.range.upperBound) {
                var copy = p
                copy.range = mapped
                out.append(copy)
            }
        }
    }

    /// Convenience returning whole remapped pills (`Elision::pills`, upstream `99e3b6c4a`).
    public func pills(_ pills: [PillChip]) -> [PillChip] {
        var out: [PillChip] = []
        pillsInto(pills, into: &out)
        return out
    }

    /// Grapheme boundaries in `content[start..<end]`, omitting interior offsets of any pill so
    /// truncation and clamping keep or drop every pill (including replaced inline images) whole
    /// (`text_layout.rs::cut_bounds`, upstream `99e3b6c4a`).
    public static func cutBounds(in content: String, start: Int, end: Int, pills: [PillChip]) -> [Int] {
        let utf8 = content.utf8
        let lo = min(max(0, start), utf8.count)
        let hi = min(max(lo, end), utf8.count)
        #if DEBUG
        BoundedElision.probes?.recordCut(hi - lo)
        #endif
        let sIdx = utf8.index(utf8.startIndex, offsetBy: lo)
        let eIdx = utf8.index(utf8.startIndex, offsetBy: hi)
        let raw = graphemeByteBounds(in: content[sIdx..<eIdx], baseOffset: lo)
        guard !pills.isEmpty else { return raw }
        let sorted = pills.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var out: [Int] = []
        out.reserveCapacity(raw.count)
        var pi = 0
        for b in raw {
            while pi < sorted.count && sorted[pi].range.upperBound <= b { pi += 1 }
            if !(pi < sorted.count && sorted[pi].range.lowerBound < b && b < sorted[pi].range.upperBound) {
                out.append(b)
            }
        }
        return out
    }

    /// True if any pill in `pills` overlaps the byte interval `a..<b` (`has_pill_overlap`, `99e3b6c4a`).
    public static func hasPillOverlap(_ pills: [PillChip], _ a: Int, _ b: Int) -> Bool {
        guard !pills.isEmpty, a < b else { return false }
        let sorted = pills.sorted { $0.range.lowerBound < $1.range.lowerBound }
        let i = partitionPoint(sorted) { $0.range.upperBound <= a }
        return i < sorted.count && sorted[i].range.lowerBound < b
    }

    /// If `at` lies strictly inside a pill, returns that pill's start byte; otherwise `at`
    /// (`pill_start_before`, upstream `99e3b6c4a`).
    public static func pillStartBefore(_ pills: [PillChip], at: Int) -> Int {
        guard !pills.isEmpty else { return at }
        let sorted = pills.sorted { $0.range.lowerBound < $1.range.lowerBound }
        let i = partitionPoint(sorted) { $0.range.upperBound <= at }
        if i < sorted.count && sorted[i].range.lowerBound < at {
            return sorted[i].range.lowerBound
        }
        return at
    }

    /// If `at` lies strictly inside a pill, returns `min(pill.end, len)`; otherwise `at`
    /// (`pill_end_after`, upstream `99e3b6c4a`).
    public static func pillEndAfter(_ pills: [PillChip], at: Int, len: Int) -> Int {
        guard !pills.isEmpty else { return at }
        let sorted = pills.sorted { $0.range.lowerBound < $1.range.lowerBound }
        let i = partitionPoint(sorted) { $0.range.upperBound <= at }
        if i < sorted.count && sorted[i].range.lowerBound < at {
            return min(sorted[i].range.upperBound, len)
        }
        return at
    }
}

extension TextSpanInkMap {

    func color(at byte: Int) -> Color? {
        switch self {
        case .full(let map): return map.value(at: byte)
        case .compact(let colors):
            let i = colors.colorIndex(at: byte)
            return i < colors.count && colors[i].start <= byte ? colors[i].color : nil
        }
    }

    func color(at byte: Int, cursor: inout Int) -> Color? {
        switch self {
        case .full(let map): return map.value(at: byte, cursor: &cursor)
        case .compact(let colors):
            if cursor < 0 || cursor > colors.count || (cursor > 0 && colors[cursor - 1].end > byte) {
                cursor = colors.colorIndex(at: byte)
            } else if cursor < colors.count && colors[cursor].end <= byte {
                cursor += 1
                if cursor < colors.count && colors[cursor].end <= byte {
                    cursor = colors.colorIndex(at: byte)
                }
            }
            return cursor < colors.count && colors[cursor].start <= byte ? colors[cursor].color : nil
        }
    }
}

extension ShapedText {
    var requestedInkBucket: UInt8? {
        #if canImport(CoreText) && canImport(CoreGraphics)
        return glyphs.isEmpty ? nil : GlyphAtlas.baseInkBucket
        #else
        return nil
        #endif
    }

    func glyphPlacementsAreResident(in atlas: GlyphAtlas) -> Bool {
        #if canImport(CoreText) && canImport(CoreGraphics)
        return glyphPlacements?.retainSource(in: atlas) ?? glyphs.isEmpty
        #else
        return true
        #endif
    }

    func foregroundMasksAreResident(in atlas: GlyphAtlas) -> Bool {
        #if os(Linux)
        guard let owned = desktopRestingText?.ownedPages else { return true }
        return atlas.retainPages(owned.pages, since: owned.resets, glyphs: glyphs)
        #else
        return scopedInkBucket == nil || glyphPlacementsAreResident(in: atlas)
        #endif
    }

    /// Preserve the shaped lines while changing the mask and bearing for a different paint scope.
    mutating func applyScopedGlyphMasks(in atlas: GlyphAtlas) {
        #if canImport(CoreText) && canImport(CoreGraphics)
        let scope = GlyphAtlas.baseInkBucket
        guard !glyphs.isEmpty, scope != nil || scopedInkBucket != nil else { return }
        let base = scope ?? 0
        scopedInkBucket = scope
        hasInitialSpanMasks = false
        let generation = atlas.resets
        var changed = false
        var lastColor: Color?
        var lastBucket: UInt8?
        for index in glyphs.indices where glyphs[index].usesInkDilation {
            let source = glyphs[index]
            let ink = scope == nil ? nil : source.color
            if lastColor != ink {
                lastColor = ink
                lastBucket = lastColor.flatMap { GlyphAtlas.inkBucket(SIMD4($0.r, $0.g, $0.b, $0.a), encoded: false) }
            }
            let (mask, rect) = atlas.outlineInk(source, rect: source.rect, bucket: lastBucket ?? base)
            guard mask.classicInk?.source.bucket != source.classicInk?.source.bucket
                || mask.outlineGroup !== source.outlineGroup || mask.uv != source.uv
                || mask.atlasPage != source.atlasPage || rect != source.rect else { continue }
            var placed = mask
            placed.rect = rect
            glyphs[index] = placed
            if glyphPens.indices.contains(index),
               let variant = mask.classicInk?.source ?? mask.outlineGroup?.inkVariant,
               let size = mask.classicInk?.size ?? mask.outlineGroup?.size {
                glyphPens[index].bearingX = variant.bearing.x
                glyphPens[index].maskTexels = UInt32(size.x * size.y)
            }
            changed = true
        }
        if changed {
            glyphPlacements = TextBoxGeometry.GlyphPlacements(glyphs: glyphs, since: generation)
        }
        #endif
    }

    func applyingSpanInks(_ spans: [TextSpan]?, using originalInks: TextSpanInkMap? = nil) -> ShapedText {
        let source = originalInks ?? TextSpanInkMap(spans)
        let inks = elided.map(source.drawn(in:)) ?? source
        #if os(Linux) && canImport(CRuneDesktopText)
        return applyingOwnedForeground(inks, byteOffset: 0)
        #else
        var result = self
        var cursor = 0
        for index in result.glyphs.indices {
            let color = inks.color(at: result.glyphs[index].utf8Offset, cursor: &cursor)
            if result.glyphs[index].color != color { result.glyphs[index].color = color }
        }
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        result.desktopRestingText = desktopRestingText?.applyingSpanInks(inkAtByte: inks.color(at:))
        #endif
        return result
        #endif
    }
}

/// Preserve the exact constraint for hashing while retaining Swift's public
/// half-point accessors and their unbounded (-1) and invalid (.min) sentinels.
private struct TextConstraint: Hashable, Sendable {
    var bits: UInt32?

    init(_ width: Float?) { bits = width?.bitPattern }

    var halfPoints: Int {
        get {
            guard let bits else { return -1 }
            let width = Float(bitPattern: bits)
            guard width >= 0 else { return .min }
            return Int(exactly: (width * 2).rounded()) ?? .min
        }
        set {
            bits = newValue == -1 ? nil : (Float(newValue) / 2).bitPattern
        }
    }
}

/// Key identifying the font/shaping attributes of a text run independent of wrap width (`text::ShapeKey`).
public struct TextShapeKey: Hashable, Sendable {
    private var textKey: TextUTF8Key
    internal var utf8Source: TextUTF8Key { textKey }
    public var authText: String {
        get { textKey.source }
        set { textKey = TextUTF8Key(newValue) }
    }
    // Layout, retained memo leaves and glyph caches share these immutable, potentially rich
    // attributes. Copying a shape key preserves their storage and previously computed hash.
    private final class Attributes: Hashable, Sendable {
        let spans: [TextSpan]?
        let layoutSpans: [TextSpan]?
        let pills: [PillChip]
        let style: TextStyle
        let fingerprint: Int

        init(_ spans: [TextSpan]?, _ pills: [PillChip], _ style: TextStyle) {
            self.spans = spans
            self.layoutSpans = TextSpan.layoutSpans(spans)
            self.pills = pills
            self.style = style
            var hash = Hasher()
            hash.combine(layoutSpans)
            hash.combine(pills)
            hash.combine(style)
            fingerprint = hash.finalize()
        }

        init(paintSpans: [TextSpan]?, geometry: Attributes) {
            self.spans = paintSpans
            self.layoutSpans = geometry.layoutSpans
            self.pills = geometry.pills
            self.style = geometry.style
            self.fingerprint = geometry.fingerprint
        }

        func hash(into hasher: inout Hasher) { hasher.combine(fingerprint) }

        static func == (lhs: Attributes, rhs: Attributes) -> Bool {
            lhs === rhs || (lhs.fingerprint == rhs.fingerprint && lhs.style == rhs.style
                && lhs.layoutSpans == rhs.layoutSpans && lhs.pills == rhs.pills)
        }
    }

    private var attributes: Attributes
    public var spans: [TextSpan]? {
        get { attributes.spans }
        set { attributes = Attributes(newValue, pills, style) }
    }
    var layoutSpans: [TextSpan]? { attributes.layoutSpans }

    func matchesLayoutSpans(_ spans: [TextSpan]?) -> Bool {
        attributes.spans == spans || attributes.layoutSpans == TextSpan.layoutSpans(spans)
    }

    var layoutOnly: Self {
        guard spans != layoutSpans else { return self }
        return withPaintSpans(layoutSpans)
    }

    /// The caller has already verified that these spans share the current layout.
    func withPaintSpans(_ spans: [TextSpan]?) -> Self {
        var copy = self
        copy.attributes = Attributes(paintSpans: spans, geometry: attributes)
        return copy
    }

    public var pills: [PillChip] {
        get { attributes.pills }
        set { attributes = Attributes(spans, newValue, style) }
    }
    public var style: TextStyle {
        get { attributes.style }
        set { attributes = Attributes(spans, pills, newValue) }
    }
    private var inheritedSmoothing: FontSmoothing
    private var scaleBits: UInt32
    public var scale100: Int {
        get { Int(exactly: (Float(bitPattern: scaleBits) * 100).rounded()) ?? 100 }
        set { scaleBits = (Float(newValue) / 100).bitPattern }
    }
    public var fontEpoch: UInt64
    public var languageTag: String?
    private var ellipsisConstraint: TextConstraint
    public var ellipsisMaxWKey: Int {
        // The public shape accessor has always treated invalid widths as
        // unbounded. The replay key separately rejects them via Int.min.
        get { max(-1, ellipsisConstraint.halfPoints) }
        set { ellipsisConstraint.halfPoints = newValue }
    }
    /// An idle measurement or repeat max-content probe can keep another
    /// line break without replacing the mounted width.
    private var preparedWidth: UInt32?
    internal func prepared(at width: Float?) -> Self {
        var key = self
        key.preparedWidth = (width ?? .infinity).bitPattern
        return key
    }

    internal var unpreparedKey: Self {
        var key = self
        key.preparedWidth = nil
        return key
    }

    internal var hasPreparedWidth: Bool { preparedWidth != nil }
    /// Whether this layout breaks `text-wrap-style: pretty` (`#882`); a pretty and a greedy layout of
    /// the same text never share an entry (upstream folds `pretty` into `hash::break_key`).
    public var pretty: Bool

    public init(
        authText: String,
        spans: [TextSpan]?,
        pills: [PillChip],
        style: TextStyle,
        pixelScale: Float,
        fontEpoch: UInt64,
        languageTag: String?,
        maxWidth: Float?,
        pretty: Bool = false
    ) {
        self.init(authText: authText, spans: spans, pills: pills, style: style, pixelScale: pixelScale,
                  fontEpoch: fontEpoch, languageTag: languageTag, maxWidth: maxWidth, pretty: pretty,
                  defaultSmoothing: .platformDefault)
    }

    public init(
        authText: String,
        spans: [TextSpan]?,
        pills: [PillChip],
        style: TextStyle,
        pixelScale: Float,
        fontEpoch: UInt64,
        languageTag: String?,
        maxWidth: Float?,
        pretty: Bool = false,
        defaultSmoothing: FontSmoothing
    ) {
        self.textKey = TextUTF8Key(authText)
        self.attributes = Attributes(spans, pills, style)
        self.inheritedSmoothing = style.fontSmoothing == .systemDefault ? defaultSmoothing : .systemDefault
        self.scaleBits = max(1.0, pixelScale).bitPattern
        self.fontEpoch = fontEpoch
        self.languageTag = languageTag
        self.ellipsisConstraint = TextConstraint(style.wrap == .ellipsis ? maxWidth : nil)
        self.pretty = Self.layoutPretty(pretty, style: style)
    }

    /// Reuse an immutable label's UTF-8 and attribute fingerprints after a
    /// memo moves to another window, DPI or language. Never trust a caller's
    /// post-build edits or a different inherited text direction.
    internal func rebound(
        text: String, style: TextStyle, spans: [TextSpan]?, pills: [PillChip],
        scale: Float, epoch: UInt64, language: String?, pretty: Bool, smoothing: FontSmoothing
    ) -> Self? {
        guard TextUTF8Key.equalBytes(text, authText), style == self.style,
              spans == self.spans, pills == self.pills else { return nil }
        var key = self
        key.scaleBits = max(1, scale).bitPattern
        key.fontEpoch = epoch
        key.languageTag = language
        key.pretty = Self.layoutPretty(pretty, style: style)
        key.inheritedSmoothing = style.fontSmoothing == .systemDefault ? smoothing : .systemDefault
        return key
    }

    /// Keep the authored style on the layout while including its actual mask rasterizer in the cache key.
    /// Horizontal offsets and per-line wrapping affect line breaking only.
    /// Share the prepared run across those variants, while preserving distinct
    /// keys for measured, painted and accessibility layouts.
    var preparationKey: Self {
        guard !style.lineLayouts.isEmpty || style.textIndent != 0 else { return self }
        var copy = self
        var base = style
        base.lineLayouts = []
        base.textIndent = 0
        copy.style = base
        return copy
    }

    var rasterStyle: TextStyle {
        var result = style
        if result.fontSmoothing == .systemDefault { result.fontSmoothing = inheritedSmoothing }
        return result
    }

    /// A mounted key is width independent, but its runs and advances are
    /// shaped at one exact scale. Rounded atlas bins cannot establish reuse.
    func usesScale(_ scale: Float) -> Bool {
        scaleBits == max(1, scale).bitPattern
    }

    func usesSmoothing(_ mode: FontSmoothing) -> Bool {
        style.fontSmoothing != .systemDefault || inheritedSmoothing == mode
    }

    /// Pretty wrapping re-breaks only plainly wrapped, unclamped, unjustified proportional text
    /// (`text.rs::layout_keyed`: `pretty && max_width.is_some() && !mono`); `wrapAnywhere` text
    /// is scored too (`#933`), a paragraph with a word broken inside keeping its greedy lines. Width-independent so a
    /// retained layout keeps its pretty setting across `text_rebreak` width changes; a `nil`
    /// width never wraps, so `pretty` is inert there.
    public static func layoutPretty(_ pretty: Bool, style: TextStyle) -> Bool {
        (style.pretty ?? pretty)
            && style.wrap == .wrap
            && style.align != .justified
            && style.maxLines == 0
            && style.elide == .end
            && !style.family.isMonospace
    }
}

/// Native paragraph shapes shared by a single measured view while Taffy probes several widths.
internal final class IntrinsicTextShapes {
    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    var paragraphs: [TextShapeKey: ShapedText.DesktopParagraph] = [:]
    #endif
}

internal final class TextPreparedShape: @unchecked Sendable {
    let authText: String
    let shapedText: String
    let style: TextStyle
    let scale: Float
    let lhPt: Float
    let lhPx: Float
    var markerMap: ShapedText.MarkerMap
    let preparedPills: [TextSystem.PreparedPill]
    let decoratedRanges: [TextSystem.DecoratedRange]
    /// Inline code runs whose boxes may grow their lines (`#983`).
    let spanBoxes: [TextSystem.InlineSpanBox]
    /// Sanitized no-wrap ranges in shaped UTF-16 coordinates (`27807fd84`).
    let noWrapU16: [Range<Int>]
    /// Total horizontal spacer padding (device px) reserved by padded `SpanBoxRun`s (`99e3b6c4a`).
    let spanBoxPaddingWidthPx: Float
    #if canImport(CoreText) && canImport(CoreGraphics)
    var utf8AtUTF16: [Int]?
    let baseFont: CTFont
    let baseAscentPx: CGFloat
    let baseDescentPx: CGFloat
    let attrStr: CFAttributedString
    let hasRunDelegates: Bool
    enum LineSource {
        case singleLine(CTLine)
        case typesetter(CTTypesetter)
    }
    let lineSource: LineSource
    #endif
    let estimatedBytes: Int
    /// Layout commit (`TextSystem.layoutCommitSeq`) this shape was last used in through the
    /// typesetter cache; mutated only under `TextSystem.lock` (`#905` rest eviction).
    internal var lastUsedCommit: UInt64 = 0

    #if canImport(CoreText) && canImport(CoreGraphics)
    init(
        authText: String,
        shapedText: String,
        style: TextStyle,
        scale: Float,
        lhPt: Float,
        lhPx: Float,
        markerMap: ShapedText.MarkerMap,
        preparedPills: [TextSystem.PreparedPill],
        decoratedRanges: [TextSystem.DecoratedRange],
        baseFont: CTFont,
        baseAscentPx: CGFloat,
        baseDescentPx: CGFloat,
        attrStr: CFAttributedString,
        hasRunDelegates: Bool,
        lineSource: LineSource,
        spanBoxes: [TextSystem.InlineSpanBox] = [],
        noWrapU16: [Range<Int>] = [],
        spanBoxPaddingWidthPx: Float = 0
    ) {
        self.spanBoxes = spanBoxes
        self.noWrapU16 = noWrapU16
        self.spanBoxPaddingWidthPx = spanBoxPaddingWidthPx
        self.authText = authText
        self.shapedText = shapedText
        self.style = style
        self.scale = scale
        self.lhPt = lhPt
        self.lhPx = lhPx
        self.markerMap = markerMap
        self.preparedPills = preparedPills
        self.decoratedRanges = decoratedRanges
        self.baseFont = baseFont
        self.baseAscentPx = baseAscentPx
        self.baseDescentPx = baseDescentPx
        self.attrStr = attrStr
        self.hasRunDelegates = hasRunDelegates
        self.lineSource = lineSource
        self.estimatedBytes = max(128, authText.utf8.count * 24 + preparedPills.count * 64 + decoratedRanges.count * 32)
    }
    #else
    init(
        authText: String,
        shapedText: String,
        style: TextStyle,
        scale: Float,
        lhPt: Float,
        lhPx: Float,
        markerMap: ShapedText.MarkerMap,
        preparedPills: [TextSystem.PreparedPill],
        decoratedRanges: [TextSystem.DecoratedRange],
        spanBoxes: [TextSystem.InlineSpanBox] = [],
        noWrapU16: [Range<Int>] = [],
        spanBoxPaddingWidthPx: Float = 0
    ) {
        self.spanBoxes = spanBoxes
        self.noWrapU16 = noWrapU16
        self.spanBoxPaddingWidthPx = spanBoxPaddingWidthPx
        self.authText = authText
        self.shapedText = shapedText
        self.style = style
        self.scale = scale
        self.lhPt = lhPt
        self.lhPx = lhPx
        self.markerMap = markerMap
        self.preparedPills = preparedPills
        self.decoratedRanges = decoratedRanges
        self.estimatedBytes = max(128, authText.utf8.count * 24 + preparedPills.count * 64 + decoratedRanges.count * 32)
    }
    #endif
}

/// Reference-counted laid-out text box that supports CoW re-breaking when uniquely owned
/// (`Rc<TextLayoutBox>` + `Rc::make_mut` parity for `text_rebreak`).
public final class TextLayoutBox: @unchecked Sendable {
    public let shapeKey: TextShapeKey
    public let authText: String
    public let spans: [TextSpan]?
    public let pills: [PillChip]
    public let style: TextStyle
    public let pixelScale: Float
    public var maxWidth: Float?
    /// A run cache may outlive a paint or scroll, but never a re-shape.
    internal private(set) var shapeRevision: UInt64 = 0
    public var shaped: ShapedText {
        didSet {
            shapeRevision &+= 1
            recentPaint = nil
            #if os(WASI) && RUNE_BROWSER_TEXT
            browserPaint = nil
            #endif
        }
    }
    public var hasGlyphs: Bool {
        didSet {
            #if os(WASI) && RUNE_BROWSER_TEXT
            if hasGlyphs != oldValue { browserPaint = nil }
            #endif
        }
    }
    /// The pinned layout cache charges each entry by authored UTF-8 length.
    internal let cacheCost: Int
    internal let prepared: TextPreparedShape?
    internal var ordinaryCache: TextLayoutCacheIdentity?
    internal var lastUsedCommit: UInt64 = 0
    /// The idle pass that introduced this layout. Ordinary layouts have no pass.
    internal var preparedPass: UInt64?
    internal var preparedRunCells: TextRunCellLayout?
    /// A partial paint is owned by its measured layout, independent of complete glyph replays.
    internal var rasterWindow: TextRasterWindow?
    internal var windowPaint: (window: TextRasterWindow, glide: Vec2, resets: UInt64, box: TextLayoutBox)?
    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    internal var desktopRasterLayout: DesktopRasterLayout?
    #endif
    #if os(WASI) && RUNE_BROWSER_TEXT
    internal var browserPaint: (origin: DesktopTextLine.LabelOrigin, rgb: UInt32?, spans: GlyphPaintSpans, glyphs: [PositionedGlyph], decorations: BrowserLabelDecorations?, pages: Set<UInt16>, resets: UInt64, revision: UInt64)?
    #endif
    // Page recycling invalidates UVs in a cached desktop text layout.
    internal var desktopAtlasResets: UInt64?
    internal var desktopPages: Set<UInt16> = []
    /// A by-paragraph field's paragraphs (`TextLayout::Paragraphs`), whose stacked lines `shaped`
    /// holds; nil for one layout (`TextLayout::Single`).
    internal var paragraphs: ParagraphLayout? = nil

    public var estimatedBytes: Int {
        var bytes = (prepared?.estimatedBytes ?? max(128, authText.utf8.count * 16))
            + shaped.glyphs.count * MemoryLayout<PositionedGlyph>.stride + shaped.lineCount * 48
            + (recentPaint?.glyphBytes ?? 0)
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        bytes += shaped.desktopRestingText?.retainedGlyphBytes ?? 0
        #endif
        #if os(WASI) && RUNE_BROWSER_TEXT
        bytes += (browserPaint?.glyphs.count ?? 0) * MemoryLayout<PositionedGlyph>.stride
        if let decoration = browserPaint?.decorations {
            bytes += decoration.backgrounds.count * MemoryLayout<(SIMD4<Float>, Color)>.stride
            bytes += (decoration.underlines.count + decoration.strikethroughs.count) * MemoryLayout<SIMD4<Float>>.stride
            bytes += decoration.underlineEnds.count * MemoryLayout<Float>.stride
        }
        #endif
        if let partial = windowPaint?.box {
            bytes += partial.shaped.glyphs.count * MemoryLayout<PositionedGlyph>.stride
                + partial.shaped.lineGlyphRanges.count * MemoryLayout<Range<Int>>.stride
            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            bytes += partial.shaped.desktopRestingText?.retainedGlyphBytes ?? 0
            #endif
        }
        return bytes
    }

    internal init(
        shapeKey: TextShapeKey,
        authText: String,
        spans: [TextSpan]?,
        pills: [PillChip],
        style: TextStyle,
        pixelScale: Float,
        maxWidth: Float?,
        shaped: ShapedText,
        hasGlyphs: Bool,
        prepared: TextPreparedShape?
    ) {
        self.cacheCost = ParagraphState.layoutCost(textBytes: authText.utf8.count)
        self.shapeKey = shapeKey
        self.authText = authText
        self.spans = spans
        self.pills = pills
        self.style = style
        self.pixelScale = pixelScale
        self.maxWidth = maxWidth
        self.shaped = shaped
        self.hasGlyphs = hasGlyphs
        self.prepared = prepared
    }

    /// Keeps the original native layout alive while a mounted label presents its own syntax colors.
    /// Eligibility for rune-text's fast path from max-content to a definite
    /// line. The margin is a 26.6 pixel unit, so barely-fitting text rebreaks.
    internal func fitsOnOneLine(_ width: Float) -> Bool {
        guard style.wrap == .wrap, style.maxLines == 0, style.align == .leading,
              !shapeKey.pretty, !style.hasBlockInsets, style.hangingIndent.isNone,
              style.inlineBoxSpacers.isEmpty, style.spanBoxSpacers.isEmpty, style.noWrapRanges.isEmpty,
              pills.isEmpty, !shaped.primaryIsRTL, shaped.lineCount == 1,
              shaped.lineOriginXPt(at: 0) == 0,
              shaped.lineUTF8Range(at: 0) == 0..<authText.utf8.count,
              !authText.utf8.contains(10), !authText.utf8.contains(13),
              !TotalFit.eligible(authText, style: style) else { return false }
        let advance = max(shaped.size.x * pixelScale, shaped.lineAdvancesPx.first?.widthPx ?? 0)
        return advance.isFinite && advance >= 0 && width * pixelScale >= advance + 1 / 64
    }

    /// Adopt the new geometry of an exclusively owned cache entry. The
    /// shape key, style and source stay identical across line breaks.
    internal func replacePortableBreak(with replacement: TextLayoutBox) {
        maxWidth = replacement.maxWidth
        shaped = replacement.shaped
        hasGlyphs = replacement.hasGlyphs
        desktopAtlasResets = replacement.desktopAtlasResets
        desktopPages = replacement.desktopPages
        preparedRunCells = nil
        windowPaint = nil
        rasterWindow = replacement.rasterWindow
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        desktopRasterLayout = replacement.desktopRasterLayout
        #endif
    }

    private var spanInkGeometry: TextLayoutBox?
    private(set) var spanInks = TextSpanInkMap(nil)
    /// Keep the most recent glyph colors when its caller releases the box between frames.
    /// Only mounted boxes own the geometry. The snapshot never retains its owning box.
    final class SpanPaint {
        private let key: TextShapeKey
        private let shaped: ShapedText
        private let inks: TextSpanInkMap
        private weak var box: TextLayoutBox?

        init(_ box: TextLayoutBox) {
            self.key = box.shapeKey
            self.shaped = box.shaped
            self.inks = box.spanInks
            self.box = box
        }

        func view(
            of geometry: TextLayoutBox, spans: [TextSpan]?, bucket: UInt8? = nil, forMeasurement: Bool = false
        ) -> TextLayoutBox? {
            guard key.spans == spans, forMeasurement || shaped.scopedInkBucket == bucket else { return nil }
            if let box { return box }
            let painted = geometry.clone(key: key, shaped: shaped)
            painted.spanInks = inks
            painted.spanInkGeometry = geometry
            box = painted
            return painted
        }

        var glyphBytes: Int {
            inks.isEmpty && shaped.scopedInkBucket == nil ? 0 : shaped.glyphs.count * MemoryLayout<PositionedGlyph>.stride
        }
    }

    var recentPaint: SpanPaint?
    var cachedGeometry: TextLayoutBox { spanInkGeometry ?? self }

    func applyingSpanInks(_ spans: [TextSpan]?, atlas: GlyphAtlas? = nil) -> TextLayoutBox {
        let bucket = atlas == nil ? nil : shaped.requestedInkBucket
        if self.spans == spans, !shaped.hasInitialSpanMasks, shaped.scopedInkBucket == bucket { return self }
        let geometry = cachedGeometry
        if geometry.spans == spans, !geometry.shaped.hasInitialSpanMasks, geometry.shaped.scopedInkBucket == bucket { return geometry }
        let key = geometry.shapeKey.withPaintSpans(spans)
        let inks = TextSpanInkMap(spans)
        var shaped = inks.isEmpty ? geometry.shaped : geometry.shaped.applyingSpanInks(spans, using: inks)
        if let atlas {
            shaped.applyScopedGlyphMasks(in: atlas)
        }
        #if canImport(CoreText) && canImport(CoreGraphics)
        if atlas == nil, shaped.scopedInkBucket != nil {
            // A metrics-only view keeps the existing masks until paint supplies the current ink.
            shaped.hasInitialSpanMasks = true
        }
        #endif
        let out = geometry.clone(key: key, shaped: shaped)
        out.spanInks = inks
        out.spanInkGeometry = geometry
        return out
    }

    public func clone() -> TextLayoutBox {
        let out = clone(key: shapeKey, shaped: shaped)
        out.spanInkGeometry = spanInkGeometry
        out.spanInks = spanInks
        return out
    }

    private func clone(key: TextShapeKey, shaped: ShapedText) -> TextLayoutBox {
        let out = TextLayoutBox(
            shapeKey: key,
            authText: authText,
            spans: key.spans,
            pills: pills,
            style: style,
            pixelScale: pixelScale,
            maxWidth: maxWidth,
            shaped: shaped,
            hasGlyphs: hasGlyphs,
            prepared: prepared
        )
        out.rasterWindow = rasterWindow
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        out.desktopRasterLayout = desktopRasterLayout
        #endif
        out.desktopAtlasResets = desktopAtlasResets
        out.desktopPages = desktopPages
        #if os(Linux) && canImport(CRuneDesktopText)
        if let owned = shaped.desktopRestingText?.ownedPages {
            // A projection may also carry neutral masks from unchanged lines.
            out.desktopAtlasResets = min(desktopAtlasResets ?? owned.resets, owned.resets)
            out.desktopPages = owned.pages
        }
        #endif
        out.preparedPass = preparedPass
        out.preparedRunCells = preparedRunCells
        out.paragraphs = paragraphs
        return out
    }
}

/// A flattened glyph or retained draw already has its authored foreground applied.
/// The shape key covers the text and metrics. Painting also depends on the color at each byte.
internal struct GlyphPaintSpans: Hashable, Sendable {
    private let spans: [TextSpan]

    init(_ spans: [TextSpan]?) { self.spans = spans ?? [] }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.spans.count == rhs.spans.count else { return false }
        return lhs.spans.withUnsafeBufferPointer { a in
            rhs.spans.withUnsafeBufferPointer { b in
                a.baseAddress == b.baseAddress || a.indices.allSatisfy {
                    a[$0].color == b[$0].color && a[$0].text.utf8.count == b[$0].text.utf8.count
                }
            }
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(spans.count)
        for span in spans {
            hasher.combine(span.text.utf8.count)
            hasher.combine(span.color)
        }
    }
}

/// Cache key for flattened band-culled glyph quads (`glyph_cache.rs`).
public struct GlyphReplayKey: Hashable, Sendable {
    public var shapeKey: TextShapeKey {
        didSet { inkSpans = GlyphPaintSpans(shapeKey.spans) }
    }
    private var inkSpans: GlyphPaintSpans
    private var scopedInkBucket: UInt8?
    private var widthConstraint: TextConstraint
    public var maxWidthHalfPt: Int {
        get { widthConstraint.halfPoints }
        set { widthConstraint.halfPoints = newValue }
    }
    public var glideBinX: UInt8
    public var glideBinY: UInt8

    public init(
        shapeKey: TextShapeKey,
        maxWidth: Float?,
        glidePx: Vec2
    ) {
        self.init(shapeKey: shapeKey, spans: shapeKey.spans, maxWidth: maxWidth, glidePx: glidePx)
    }

    internal init(
        shapeKey: TextShapeKey,
        spans: [TextSpan]?,
        maxWidth: Float?,
        glidePx: Vec2,
        scopedInkBucket: UInt8? = nil
    ) {
        self.scopedInkBucket = scopedInkBucket
        self.shapeKey = shapeKey
        self.inkSpans = GlyphPaintSpans(spans)
        // Invalid or unrepresentable positions can still be drawn uncached.
        // Never alias them to an unbounded width or a valid pen phase.
        self.widthConstraint = TextConstraint(maxWidth)
        func phase(_ value: Float) -> UInt8 {
            guard let q = Int(exactly: (value * 4).rounded()) else { return .max }
            return UInt8(truncatingIfNeeded: q) & 3
        }
        self.glideBinX = glidePx.x == 0 ? 0 : phase(glidePx.x)
        self.glideBinY = glidePx.y == 0 ? 0 : phase(glidePx.y)
    }

    internal var supportsReplay: Bool { maxWidthHalfPt >= -1 && glideBinX < 4 && glideBinY < 4 }
}
