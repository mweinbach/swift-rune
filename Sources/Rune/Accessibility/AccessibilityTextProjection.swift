/// Reader-only edits address authored UTF-8 bytes. Clipboard and layout
/// continue to use their own projections of the same source text.
public extension El {
    /// Suppress a span of static text for assistive technology.
    func a11yExclude(_ range: Range<Int>) -> Self {
        a11yReplace(range, "")
    }

    /// Speak `label` once in place of the covered bytes, including when
    /// the range crosses a line or splits a Unicode scalar.
    func a11yReplace(_ range: Range<Int>, _ label: String) -> Self {
        guard !isSecure, !hasEditLens, liveText == nil, !range.isEmpty,
              let raw = readerTextSource,
              let span = AccessibilityTextProjection.scalarRange(range, in: raw) else { return self }
        var replacements = a11yReplacements
        if let last = replacements.last, last.range.upperBound == span.lowerBound,
           last.text.isEmpty, label.isEmpty {
            replacements[replacements.count - 1].range = last.range.lowerBound..<span.upperBound
        } else {
            let ordered = replacements.last.map { $0.range.upperBound <= span.lowerBound } ?? true
            replacements.append(TextReplacement(span, label))
            if !ordered { replacements = AccessibilityTextProjection.normalize(replacements) }
        }
        var result = self
        result.runtimeExtras[Self.a11yReplacementsKey] = replacements
        return result
    }

    func a11yReplace(_ range: Range<Int>, label: String) -> Self {
        a11yReplace(range, label)
    }
}

extension El {
    static var a11yReplacementsKey: String { "rune.text.a11yReplacements" }
    var a11yReplacements: [TextReplacement] {
        runtimeExtra(Self.a11yReplacementsKey) as? [TextReplacement] ?? []
    }

    var readerTextSource: String? {
        plainText ?? richSpans?.map(\.text).joined() ?? _cold?.positionedTextPayload?.text
    }

    func canSplitReaderRanges(_ paragraphs: [Range<Int>]) -> Bool {
        func inParagraph(_ span: Range<Int>) -> Bool {
            paragraphs.contains { $0.lowerBound <= span.lowerBound && $0.upperBound >= span.upperBound }
        }
        return a11yReplacements.allSatisfy { inParagraph($0.range) }
            && (concealedOverride ?? []).allSatisfy(inParagraph)
            && (replacementsOverride?.list ?? []).allSatisfy { inParagraph($0.range) }
    }
}

/// Disjoint, ordered edits. A replacement wins over an inline image or an
/// uncopied span. A slice beginning inside an edit skips the rest of its
/// raw bytes without repeating the label from the preceding slice.
struct AccessibilityTextProjection {
    let source: String
    let edits: [TextReplacement]

    static func scalarRange(_ range: Range<Int>, in text: String) -> Range<Int>? {
        let bytes = text.utf8
        let start = max(0, range.lowerBound)
        var end = min(range.upperBound, bytes.count)
        guard start < end else { return nil }
        let lo = SelectionMath.floorCharBoundary(in: text, offset: start)
        while end < bytes.count && (bytes[bytes.index(bytes.startIndex, offsetBy: end)] & 0xc0) == 0x80 {
            end += 1
        }
        return lo..<end
    }

    static func normalize(_ input: [TextReplacement]) -> [TextReplacement] {
        var result: [TextReplacement] = []
        result.reserveCapacity(input.count)
        let sorted = input.sorted {
            if $0.range.lowerBound != $1.range.lowerBound { return $0.range.lowerBound < $1.range.lowerBound }
            return $0.range.upperBound < $1.range.upperBound
        }
        for edit in sorted {
            let previous = result.last
            let start = max(edit.range.lowerBound, previous?.range.upperBound ?? 0)
            let end = edit.range.upperBound
            guard start < end else { continue }
            if let previous, start == previous.range.upperBound, previous.text.isEmpty, edit.text.isEmpty {
                result[result.count - 1].range = previous.range.lowerBound..<end
            } else {
                result.append(TextReplacement(start..<end, edit.text))
            }
        }
        return result
    }

    init(source: String, edits: [TextReplacement]) {
        self.source = source
        self.edits = edits
    }

    init<State>(_ source: String, element el: borrowing El<State>) {
        self.source = source
        let replacements = el.a11yReplacements
        let uncopied = el.uncopiedRanges
        let pills = el.pillChips
        if uncopied.isEmpty && pills.isEmpty {
            edits = replacements
            return
        }
        var cuts = replacements
        for pill in pills {
            guard pill.inlineImage != nil, let label = pill.replacedImageLabel,
                  let span = Self.scalarRange(pill.range, in: source),
                  !replacements.contains(where: { $0.range.overlaps(span) }) else { continue }
            cuts.append(TextReplacement(span, label))
        }
        let labelled = Self.normalize(cuts)
        var first = 0
        for range in uncopied {
            guard let span = Self.scalarRange(range, in: source) else { continue }
            while first < labelled.count && labelled[first].range.upperBound <= span.lowerBound { first += 1 }
            var cursor = span.lowerBound
            for i in first..<labelled.count {
                let edit = labelled[i].range
                if edit.lowerBound >= span.upperBound { break }
                if cursor < edit.lowerBound { cuts.append(TextReplacement(cursor..<edit.lowerBound, "")) }
                cursor = max(cursor, edit.upperBound)
            }
            if cursor < span.upperBound { cuts.append(TextReplacement(cursor..<span.upperBound, "")) }
        }
        edits = Self.normalize(cuts)
    }

    func firstEdit(after offset: Int) -> Int {
        var lo = 0, hi = edits.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if edits[mid].range.upperBound > offset { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    func slice(_ range: Range<Int>) -> String {
        let start = SelectionMath.floorCharBoundary(in: source, offset: range.lowerBound)
        let end = SelectionMath.floorCharBoundary(in: source, offset: range.upperBound)
        guard start < end else { return "" }
        if edits.isEmpty, start == 0, end == source.utf8.count { return source }
        let bytes = source.utf8
        var out = ""
        var cursor = start
        func append(until stop: Int) {
            guard stop > cursor else { return }
            let i = bytes.index(bytes.startIndex, offsetBy: cursor)
            out += String(decoding: bytes[i..<bytes.index(i, offsetBy: stop - cursor)], as: UTF8.self)
        }
        for i in firstEdit(after: start)..<edits.count {
            let edit = edits[i]
            guard edit.range.lowerBound < end else { break }
            append(until: edit.range.lowerBound)
            if edit.range.lowerBound >= start { out += edit.text }
            cursor = edit.range.upperBound
        }
        append(until: end)
        return out
    }

    var text: String { slice(0..<source.utf8.count) }
}
