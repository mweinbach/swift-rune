/// Sorted fragments of the layout-affecting parts of a rich text. Keep their
/// ranges separate from the attributes so paragraph keys never hash the same
/// shared text payload twice.
internal struct ParagraphSpanIndex {
    var ranges: [ParagraphLayoutSpan] = []
    private var attributes: [TextSpan] = []
    var normalized: [TextSpan]?
    private(set) var pills: [PillChip] = []
    private(set) var pillOrder: [Int] = []
    var isEmpty: Bool { ranges.isEmpty && pills.isEmpty }

    init(_ spans: [TextSpan]? = nil, proof: SpanProof = .uncertified) {
        guard !proof.isPaintOnly, let spans, !spans.isEmpty else { return }
        noteSpanLayoutScan(spans.count)
        guard let layout = TextSpan.layoutSpans(spans) else { return }
        normalized = layout
        var cursor = 0
        for var run in layout {
            let end = cursor + run.text.utf8.count
            if run.affectsLayout {
                run.text = ""
                var hasher = Hasher()
                hasher.combine(run)
                let key = UInt64(bitPattern: Int64(hasher.finalize()))
                ranges.append(.init(start: cursor, end: end, attrKey: key))
                attributes.append(run)
            }
            cursor = end
        }
    }

    /// Pill indexes are local to shaped paragraphs. Retain the caller's
    /// source order for the final document's quads, including unsorted pills.
    mutating func bindPills(_ authored: [PillChip], in text: String) -> Bool {
        guard !authored.isEmpty else { return true }
        let bytes = text.utf8
        var end = 0
        let sorted = authored.indices.sorted {
            authored[$0].range.lowerBound < authored[$1].range.lowerBound
        }
        for index in sorted {
            let range = authored[index].range
            guard !range.isEmpty, range.lowerBound >= end, range.upperBound <= bytes.count,
                  InlineIconLayout.isUTF8Boundary(range.lowerBound, in: text),
                  InlineIconLayout.isUTF8Boundary(range.upperBound, in: text) else { continue }
            let lower = bytes.index(bytes.startIndex, offsetBy: range.lowerBound)
            let upper = bytes.index(bytes.startIndex, offsetBy: range.upperBound)
            // Preserve the joined shaping fallback for a chip that crosses
            // a hard line boundary, which is indivisible in Swift.
            if bytes[lower..<upper].contains(0x0A) || bytes[lower..<upper].contains(0x0D) { return false }
            pills.append(authored[index])
            pillOrder.append(index)
            end = range.upperBound
        }
        return true
    }

    func pills(in range: Range<Int>) -> [PillChip] {
        guard !pills.isEmpty else { return [] }
        var i = partitionPoint(pills) { $0.range.upperBound <= range.lowerBound }
        var local: [PillChip] = []
        while i < pills.count && pills[i].range.lowerBound < range.upperBound {
            var chip = pills[i]
            chip.range = (chip.range.lowerBound - range.lowerBound)..<(chip.range.upperBound - range.lowerBound)
            local.append(chip)
            i += 1
        }
        return local
    }

    private func first(in range: Range<Int>) -> Int {
        partitionPoint(ranges) { $0.end <= range.lowerBound }
    }

    func hash(into hasher: inout Hasher) {
        if !pills.isEmpty { hasher.combine(pills) }
        if ranges.isEmpty { return }
        hasher.combine(ranges.count)
        for entry in ranges {
            hasher.combine(entry.start)
            hasher.combine(entry.end)
            hasher.combine(entry.attrKey)
        }
    }

    /// A paragraph moving after an insertion keeps its key if the same bytes
    /// have the same relative styles. Only the newly keyed region is visited.
    func mixKeys(in found: inout [FoundParagraph], indices: Range<Int>) {
        if !pills.isEmpty {
            for index in indices {
                let local = pills(in: found[index].start..<found[index].end)
                if local.isEmpty { continue }
                var h = Hasher()
                h.combine(found[index].key)
                h.combine(local)
                found[index].key = UInt64(bitPattern: Int64(h.finalize()))
            }
        }
        guard !ranges.isEmpty, let firstIndex = indices.first else { return }
        var cursor = first(in: found[firstIndex].start..<found[firstIndex].end)
        for k in indices {
            let piece = found[k]
            while cursor < ranges.count && ranges[cursor].end <= piece.start { cursor += 1 }
            guard cursor < ranges.count else { break }
            guard ranges[cursor].start < piece.end else { continue }
            var h = Hasher()
            h.combine(piece.key)
            var i = cursor
            while i < ranges.count && ranges[i].start < piece.end {
                let entry = ranges[i]
                h.combine(max(entry.start, piece.start) - piece.start)
                h.combine(min(entry.end, piece.end) - piece.start)
                h.combine(entry.attrKey)
                i += 1
            }
            found[k].key = UInt64(bitPattern: Int64(h.finalize()))
        }
    }

    func spans(in range: Range<Int>, content: [UInt8]) -> [TextSpan]? {
        guard !ranges.isEmpty, !range.isEmpty else { return nil }
        var index = first(in: range)
        guard index < ranges.count, ranges[index].start < range.upperBound else { return nil }
        var out: [TextSpan] = []
        var at = range.lowerBound
        while index < ranges.count && ranges[index].start < range.upperBound {
            let bounds = ranges[index]
            if at < bounds.start {
                out.append(TextSpan(String(decoding: content[at..<bounds.start], as: UTF8.self)))
                at = bounds.start
            }
            var run = attributes[index]
            let end = min(bounds.end, range.upperBound)
            run.text = String(decoding: content[at..<end], as: UTF8.self)
            out.append(run)
            at = end
            index += 1
        }
        if at < range.upperBound {
            out.append(TextSpan(String(decoding: content[at..<range.upperBound], as: UTF8.self)))
        }
        return out
    }
}

extension El {
    /// The proof describes the exact immutable array produced by the authored
    /// spans. Display transformations and arbitrary array edits drop the proof.
    internal func spanProof(for shown: [TextSpan]?) -> SpanProof {
        if compactSpans != nil, let shown, shown.count == 1, !shown[0].affectsLayout {
            return .empty
        }
        guard let proof = runtimeExtras["paragraphSpanProof"] as? SpanProof,
              let authored = richSpans, let shown, authored.count == shown.count,
              authored.withUnsafeBufferPointer({ a in
                  shown.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress }
              }) else { return .uncertified }
        return proof
    }
}

extension TextSystem {
    /// Lay out text as one string, as direction-aware paragraphs, or as
    /// independently cached lines. A previous layout can retain paragraphs
    /// that are still current after an edit or resize.
    public func layoutText(
        text: String, spans: [TextSpan]? = nil, pills: [PillChip] = [], style: TextStyle,
        maxWidth: Float?, pixelScale: Float, emitGlyphs: Bool = false,
        byParagraph: TextFlow? = nil, byLine: Bool = false, previous: TextLayoutBox? = nil
    ) -> TextLayoutBox {
        layoutTextWithProof(text: text, spans: spans, proof: .uncertified, pills: pills,
                            style: style, maxWidth: maxWidth, pixelScale: pixelScale,
                            emitGlyphs: emitGlyphs, byParagraph: byParagraph, byLine: byLine,
                            previous: previous)
    }

    /// The spans and their verification travel together. Pure ink changes
    /// retain the layout and apply the new colors at paint time.
    public func layoutTextCertified(
        text: String, spans: CertifiedSpans, pills: [PillChip] = [], style: TextStyle,
        maxWidth: Float?, pixelScale: Float, emitGlyphs: Bool = false,
        byParagraph: TextFlow? = nil, byLine: Bool = false, previous: TextLayoutBox? = nil
    ) -> TextLayoutBox {
        let runs = RichSpanFlattener.flatten(spans, in: text, base: style)
        let proof = style.italic || style.family == .monospace ? SpanProof.uncertified : spans.proof
        return layoutTextWithProof(text: text, spans: runs, proof: proof, pills: pills,
                                   style: style, maxWidth: maxWidth, pixelScale: pixelScale,
                                   emitGlyphs: emitGlyphs, byParagraph: byParagraph, byLine: byLine,
                                   previous: previous)
    }

    private func layoutTextWithProof(
        text: String, spans: [TextSpan]?, proof: SpanProof, pills: [PillChip], style: TextStyle,
        maxWidth: Float?, pixelScale: Float, emitGlyphs: Bool,
        byParagraph: TextFlow?, byLine: Bool, previous: TextLayoutBox?
    ) -> TextLayoutBox {
        guard byParagraph != nil || byLine else {
            let strip = proof.isPaintOnly && pills.isEmpty
            let single = layoutKeyed(text: text, spans: strip ? nil : spans, pills: pills, style: style,
                                     maxWidth: maxWidth, pixelScale: pixelScale, emitGlyphs: emitGlyphs,
                                     pretty: style.pretty ?? false)
            return strip ? single.applyingSpanInks(spans, atlas: emitGlyphs ? glyphAtlas : nil) : single
        }

        // Reserve a scratch field for detached layouts. Do not admit a layout
        // supplied by another window or a stale font epoch into this system.
        let field = UInt64.max
        let state = paragraphState
        state.lock.withLock {
            state.fields.removeValue(forKey: field)
            if let before = previous?.paragraphs, before.shapedEpoch == currentFontEpoch {
                let key = Self.paragraphBreakKey(before.whole, maxWidth: before.maxWidth, align: before.align)
                if state.cache[key]?.layout === before || state.lastParagraphs === before {
                    state.fields[field] = (before, state.generation)
                }
            }
        }
        var effective = style
        effective.byParagraphStart = byParagraph
        if !byLine { effective.pretty = false }
        let request = ParagraphRequest(field: field, forced: style.direction,
                                       startFlow: byParagraph ?? style.direction ?? .ltr,
                                       byLine: byLine, spanProof: proof)
        var result = layoutInput(text: text, spans: spans, pills: pills, style: effective,
                                 maxWidth: maxWidth, pixelScale: pixelScale, emitGlyphs: emitGlyphs,
                                 request: request)
        guard emitGlyphs, var layout = result.paragraphs else { return result }
        if layout.waiting, let (filled, _) = fillParagraphs(layout, budget: .infinity,
                                                           rows: (0, layout.height), reach: 0, field: field) {
            layout = filled
            result = paragraphBox(layout, text: result.authText, spans: spans, style: effective,
                                  pixelScale: result.pixelScale, layoutSpans: result.shapeKey.layoutSpans)
        }
        var shaped = result.shaped
        shaped.glyphs = layout.glyphs(top: 0, bottom: layout.height, using: self, inks: TextSpanInkMap(spans))
        result.shaped = shaped
        return result
    }
}
