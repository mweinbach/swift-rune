// runtime/paint/content/text/mod.rs, runtime/paint/quads.rs
import RuneMotion

extension El {
    /// A revealed byte can be compared with the end of a paragraph only
    /// when both sides index the same UTF-8 string. Display substitutions
    /// and synthetic bidi marks keep their normal projected paint path.
    func hasPlainParagraphBytes(_ resolved: ElResolvedText) -> Bool {
        guard isByLine, !isSecure, !resolved.isSecure, resolved.caseMap == nil,
              resolved.advanceRun == nil, resolved.pills.isEmpty, liveText == nil,
              !resolved.style.textColumns.isActive, !hasLineWidgets,
              _cold?.inlineBoxes?.isEmpty != false, _cold?.trailingLastLine == nil,
              _cold?.positionedTextPayload == nil, isolatesSpec.isEmpty,
              caseRangeOverrides.isEmpty, concealedOverride == nil, replacementsOverride == nil,
              resolved.authoredText.utf8.elementsEqual(resolved.displayedText.utf8) else { return false }
        for bytes in uncopiedRanges where bytes.count == 3 {
            let text = resolved.displayedText.utf8
            guard bytes.lowerBound >= 0, bytes.upperBound <= text.count else { continue }
            let start = text.index(text.startIndex, offsetBy: bytes.lowerBound)
            let mark = text[start...].prefix(3)
            if mark.starts(with: [0xe2, 0x81]), let last = mark.last, (0xa6...0xa9).contains(last) { return false }
        }
        return true
    }
}

/// Retains complete alpha-mask draws for independently shaped paragraphs.
/// The live layout owns text and glyph positions. This cache keeps a weak
/// reference and stores only the final quads and the colors used for them.
internal final class ParagraphDraws {
    static let maxEntries = 4_096
    static let maxBytes = 4 << 20
    static let idleEntries = 1_024
    static let idleBytes = 1 << 20

    struct Key: Hashable {
        var node: NodeId
        var start: Int
    }

    struct Paint {
        var origin: SIMD2<Float>
        var visible: SIMD4<Float>
        var clip: SIMD4<Float>
        var fade: SIMD4<UInt32>
        var ink: SIMD4<Float>
        var opacity: Float
        var scale: Float
        var smoothing: FontSmoothing
        var srgb: Bool
        var epoch: UInt64
    }

    struct Piece {
        var key: Key
        var layout: TextLayoutBox
        var end: Int
        var x: Float
        var y: Float
        var colors: [SpanMap<Color>.Entry]

        init?(node: NodeId, paragraph: ParagraphPiece, plan: Plan) {
            let start = paragraph.start, end = paragraph.end
            let content = plan.layout.content
            guard start >= 0, end > start, end <= content.count,
                  end <= plan.firstFadingByte, end <= Int(clamping: UInt32.max),
                  content[start] & 0xc0 != 0x80,
                  end == content.count || content[end] & 0xc0 != 0x80,
                  paragraph.layout.authText.utf8.elementsEqual(content[start..<end]) else { return nil }
            key = Key(node: node, start: start)
            layout = paragraph.layout
            self.end = end
            x = paragraph.x
            y = paragraph.y
            colors = plan.inks.colors(in: start..<end)
        }
    }

    struct Plan {
        let layout: ParagraphLayout
        let inks: TextSpanInkMap
        let pieces: [ParagraphPiece]
        let firstFadingByte: Int

        init(_ layout: ParagraphLayout, inks: TextSpanInkMap, rows: (Float, Float),
             system: TextSystem, reveal: WordRevealFade?) {
            self.layout = layout
            self.inks = inks
            self.firstFadingByte = reveal?.firstFadingByte ?? Int.max
            pieces = layout.paintedPieces(top: rows.0, bottom: rows.1, using: system)
        }
    }

    #if DEBUG
    /// The Swift paint verifier regenerates every replay before publishing
    /// the frame. Roll back just this paragraph and compare its mask pages too.
    struct Verification {
        let draws: [RenderInstance]
        let pages: [UInt16]

        init(start: Int, fixupStart: Int, instances: inout [RenderInstance], marks: inout [UInt32],
             fixups: inout [GlyphUVFixup]) {
            draws = Array(instances[start...])
            pages = fixups[fixupStart...].map(\.page)
            instances.removeLast(draws.count)
            marks.removeLast(draws.count)
            fixups.removeLast(pages.count)
        }

        func matches(_ instances: ArraySlice<RenderInstance>, _ fixups: ArraySlice<GlyphUVFixup>) -> Bool {
            draws.elementsEqual(instances) && pages.elementsEqual(fixups.lazy.map(\.page))
        }
    }
    #endif

    private typealias Quad = RetainedLabelDraws.Draw

    private struct Entry {
        weak var layout: TextLayoutBox?
        let revision: UInt64
        let width: Float?
        let end: Int
        let x: Float
        let y: Float
        let colors: [SpanMap<Color>.Entry]
        let paint: Paint
        let pages: Set<UInt16>
        let resets: UInt64
        let relative: Bool
        var draws: [Quad]
        var used: UInt64
        var order: UInt64

        init(_ piece: Piece, paint: Paint, pages: Set<UInt16>, resets: UInt64,
             relative: Bool, draws: [Quad], used: UInt64, order: UInt64) {
            layout = piece.layout
            revision = piece.layout.shapeRevision
            width = piece.layout.maxWidth
            end = piece.end
            x = piece.x
            y = piece.y
            colors = piece.colors
            self.paint = paint
            self.pages = pages
            self.resets = resets
            self.relative = relative
            self.draws = draws
            self.used = used
            self.order = order
        }

        var bytes: Int {
            MemoryLayout<(Key, Entry)>.stride + PaintKeep.bytes(draws)
                + PaintKeep.bytes(colors) + pages.capacity * MemoryLayout<UInt16>.stride
        }

        /// A new pen phase requires fresh masks even if the text is identical.
        /// Local offsets are added once on replay, so crossing zero never
        /// translates a previously rounded sum.
        private static func samePhase(_ old: Float, _ new: Float) -> Bool {
            if old == new { return true }
            let delta = new - old
            return abs(old) < 16_384 && abs(new) < 16_384
                && delta != 0 && delta.rounded(.towardZero) == delta && old + delta == new
                && (new * 256).truncatingRemainder(dividingBy: 1) == 0
        }

        func matches(_ piece: Piece, _ current: Paint, _ atlas: GlyphAtlas) -> Bool {
            layout === piece.layout && revision == piece.layout.shapeRevision && width == piece.layout.maxWidth
                && end == piece.end && x == piece.x && y == piece.y && colors == piece.colors
                && paint.ink == current.ink && paint.opacity == current.opacity && paint.scale == current.scale
                && paint.smoothing == current.smoothing && paint.srgb == current.srgb && paint.epoch == current.epoch
                && (relative
                    ? Self.samePhase(paint.origin.x, current.origin.x) && Self.samePhase(paint.origin.y, current.origin.y)
                    : paint.origin == current.origin && paint.visible == current.visible)
                && atlas.retainPages(pages, since: resets, glyphs: piece.layout.shaped.glyphs)
        }
    }

    private var entries: [Key: Entry] = [:]
    private var spare: [Quad] = []
    private var serial: UInt64 = 0
    private var order: UInt64 = 0
    private var limits = (count: maxEntries, bytes: maxBytes)
    private(set) var bytes = 0
    private(set) var copied: UInt64 = 0
    var count: Int { entries.count }
    var enabled: Bool { limits.count > 0 && limits.bytes > 0 }
    var retainedBytes: Int {
        bytes + (entries.capacity - entries.count) * MemoryLayout<(Key, Entry)>.stride + PaintKeep.bytes(spare)
    }

    func shareBudget(with labels: RetainedLabelDraws.Budget, idle: Bool = false) {
        let n = idle ? Self.idleEntries : Self.maxEntries
        let b = idle ? Self.idleBytes : Self.maxBytes
        bound(count: max(0, min(limits.count, n - labels.count)),
              bytes: max(0, min(limits.bytes, b - labels.bytes)))
        if idle { spare = [] }
    }

    func beginFrame() {
        serial &+= 1
        if serial % 64 == 0 { discard { _, entry in entry.layout == nil || serial &- entry.used >= 64 } }
    }

    func clear() {
        entries = [:]
        spare = []
        bytes = 0
    }

    func remove(node: NodeId) {
        discard { key, _ in key.node == node }
    }

    func trim(idle: Bool, mounted: (NodeId) -> Bool) {
        var newest: [NodeId: UInt64] = [:]
        if idle {
            for (key, entry) in entries where entry.layout != nil {
                newest[key.node] = max(newest[key.node, default: 0], entry.used)
            }
        }
        discard { key, entry in
            entry.layout == nil || !mounted(key.node) || (idle && newest[key.node] != entry.used)
        }
        if idle {
            for key in entries.keys {
                guard var entry = entries[key], entry.draws.capacity > entry.draws.count else { continue }
                let before = entry.bytes
                entry.draws = entry.draws.map { $0 }
                entries[key] = entry
                bytes += entry.bytes - before
            }
            bound(count: min(limits.count, Self.idleEntries), bytes: min(limits.bytes, Self.idleBytes))
            if entries.isEmpty { entries = [:] }
        }
        spare = []
        if entries.capacity > max(idle ? 32 : 64, 2 * entries.count) {
            entries = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
        }
    }

    /// Keep at most one reusable buffer. Dropping a large document should
    /// never pin its high-water allocation once the visible text shrinks.
    private func remove(_ key: Key) {
        guard let old = entries.removeValue(forKey: key) else { return }
        bytes -= old.bytes
        let cost = PaintKeep.bytes(old.draws)
        if enabled, cost > PaintKeep.bytes(spare), cost <= min(32 << 10, limits.bytes) {
            // The next store clears this buffer after all copies from the
            // eviction pass have gone away, so it can reuse the allocation.
            spare = old.draws
        }
    }

    private func discard(_ shouldRemove: (Key, Entry) -> Bool) {
        let doomed = entries.compactMap { shouldRemove($0.key, $0.value) ? $0.key : nil }
        for key in doomed { remove(key) }
    }

    private func bound(count: Int, bytes target: Int) {
        if entries.count <= count && bytes <= target { return }
        let oldest = entries.sorted { ($0.value.used, $0.value.order) < ($1.value.used, $1.value.order) }
        for (key, _) in oldest {
            if entries.count <= count && bytes <= target { break }
            remove(key)
        }
    }

    func setLimits(count: Int, bytes: Int) {
        limits = (min(Self.maxEntries, max(0, count)), min(Self.maxBytes, max(0, bytes)))
        bound(count: limits.count, bytes: limits.bytes)
        if !enabled { clear() } else if PaintKeep.bytes(spare) > limits.bytes { spare = [] }
    }

    func cachedPages(node: NodeId, start: Int) -> Set<UInt16>? {
        entries[Key(node: node, start: start)]?.pages
    }

    #if DEBUG
    func buffer(node: NodeId, start: Int) -> (address: UInt, capacity: Int)? {
        guard let draws = entries[Key(node: node, start: start)]?.draws else { return nil }
        let address = draws.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        return (address, draws.capacity)
    }
    #endif

    func replay(_ piece: Piece, paint: Paint, atlas: GlyphAtlas, into instances: inout [RenderInstance],
                marks: inout [UInt32], fixups: inout [GlyphUVFixup]) -> Bool {
        guard let entry = entries[piece.key], entry.matches(piece, paint, atlas) else { return false }
        for draw in entry.draws {
            var rect = draw.rect
            if entry.relative {
                // Add the exact local coordinate to the new origin once. Moving
                // the previous rounded sum can change low bits at fractional DPI.
                rect.x += paint.origin.x
                rect.y += paint.origin.y
                if rect.y + rect.w < paint.visible.y || rect.y > paint.visible.w
                    || rect.x + rect.z < paint.visible.x || rect.x > paint.visible.z { continue }
            }
            let glyph = draw.materialize(rect: rect, clip: paint.clip, fade: paint.fade)
            fixups.append((instances.count, glyph.uv, rect.z, rect.w, draw.page, false))
            instances.append(glyph)
            marks.append(0)
        }
        copied &+= 1
        order &+= 1
        entries[piece.key]?.used = serial
        entries[piece.key]?.order = order
        return true
    }

    func store(_ piece: Piece, paint: Paint, glyphs: ArraySlice<PositionedGlyph>, resets: UInt64,
               atlas: GlyphAtlas, instances: ArraySlice<RenderInstance>, fixups: ArraySlice<GlyphUVFixup>) {
        guard enabled, !instances.isEmpty, instances.count == fixups.count,
              !atlas.missedThisFrame,
              atlas.pageCount < GlyphAtlas.maxOverflowPages, instances.count <= limits.bytes / MemoryLayout<Quad>.stride,
              !glyphs.contains(where: { $0.hasLCDMask || $0.colorGlyphIndex != nil || $0.maskShiftY != 0 }) else {
            remove(piece.key)
            return
        }
        var pages = Set<UInt16>()
        var quads: [Quad] = []
        if let old = entries.removeValue(forKey: piece.key) {
            bytes -= old.bytes
            quads = old.draws
        } else {
            swap(&spare, &quads)
        }
        quads.removeAll(keepingCapacity: quads.capacity <= max(16, 2 * instances.count))
        quads.reserveCapacity(instances.count)
        var relative = glyphs.count == instances.count
        for (index, fixup) in zip(instances.indices, fixups) {
            let item = instances[index]
            guard fixup.index == index, !fixup.forceScaled, item.params.y == KIND_GLYPH,
                  item.radii.x == 0, item.radii.w == 0 else { return }
            if relative {
                let glyph = glyphs[glyphs.startIndex + quads.count]
                relative = paint.origin.x + glyph.rect.x * paint.scale == item.rect.x
                    && paint.origin.y + glyph.rect.y * paint.scale == item.rect.y
            }
            pages.insert(fixup.page)
            quads.append(Quad(instance: item, page: fixup.page))
        }
        guard atlas.pagesAreIntact(pages, since: resets) else { return }
        // A clipped run omits glyphs that may later scroll into view. It can
        // be reused at the same origin and visible band only.
        if relative {
            for (i, glyph) in glyphs.enumerated() {
                quads[i].setLocalOrigin(SIMD2(glyph.rect.x, glyph.rect.y) * paint.scale)
            }
        }
        order &+= 1
        let entry = Entry(piece, paint: paint, pages: pages, resets: resets,
                          relative: relative, draws: quads, used: serial, order: order)
        guard entry.bytes <= limits.bytes else { return }
        if entries.count >= limits.count || bytes > limits.bytes - entry.bytes {
            bound(count: max(0, limits.count - limits.count / 4 - 1),
                  bytes: max(0, limits.bytes - limits.bytes / 4 - entry.bytes))
        }
        entries[piece.key] = entry
        bytes += entry.bytes
    }
}
