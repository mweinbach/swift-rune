import RuneMotion

/// Misspelling regions are in UTF-8 bytes of the string exposed to the reader.
/// Resolve them against the cells already used for painting. Splitting a
/// ligature, emoji or placeholder into guessed advances would move the caret.
internal enum AccessibilitySpelling {
    static func merged(_ input: [Range<Int>]) -> [Range<Int>] {
        guard input.count > 1 else { return input }
        var result = [Range<Int>]()
        for range in input.sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
            if let last = result.last, last.upperBound >= range.lowerBound {
                if range.upperBound > last.upperBound {
                    result[result.count - 1] = last.lowerBound..<range.upperBound
                }
            } else {
                result.append(range)
            }
        }
        return result
    }

    private static func intersects(_ ranges: [Range<Int>], _ start: Int, _ end: Int) -> Bool {
        guard start < end else { return false }
        var lo = 0, hi = ranges.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if ranges[mid].upperBound <= start { lo = mid + 1 } else { hi = mid }
        }
        return lo < ranges.count && ranges[lo].lowerBound < end
    }

    private struct Segment {
        var cells: Range<Int>
        var bytes: Range<Int>
        var error: Bool
    }

    static func split(_ lines: [PositionedA11yRun], content: String?, misspelled: [Range<Int>],
                      limit: Int = Int(A11yPositionedText.linkBase) - 2) -> [PositionedA11yRun] {
        guard !misspelled.isEmpty, !lines.isEmpty else { return lines }
        var result = [PositionedA11yRun]()
        result.reserveCapacity(min(limit, lines.count + 2 * misspelled.count))
        var segments = [Segment]()
        for (index, line) in lines.enumerated() {
            guard !line.lengths.isEmpty, line.positions.count == line.lengths.count,
                  line.widths.count == line.lengths.count,
                  intersects(misspelled, line.range.lowerBound, line.range.upperBound) else {
                result.append(line)
                continue
            }
            segments.removeAll(keepingCapacity: true)
            var start = line.range.lowerBound
            for (i, length) in line.lengths.enumerated() {
                let end = start + Int(length)
                let marked = intersects(misspelled, start, end)
                if let last = segments.last, last.error == marked {
                    segments[segments.count - 1].bytes = last.bytes.lowerBound..<end
                    segments[segments.count - 1].cells = last.cells.lowerBound..<(i + 1)
                } else {
                    segments.append(Segment(cells: i..<(i + 1), bytes: start..<end, error: marked))
                }
                start = end
            }
            if segments.count <= 1 {
                var copy = line
                copy.spellingError = segments.first?.error ?? false
                result.append(copy)
                continue
            }

            // Reserve one unsplit slot for every remaining line. Preserve
            // complete errors before a plain tail when nearing the ID ceiling.
            let budget = limit - result.count - (lines.count - 1 - index)
            if segments.count > budget {
                guard budget >= 2, let last = segments.prefix(budget - 1).lastIndex(where: \.error) else {
                    result.append(line)
                    continue
                }
                let tail = segments[last + 1]
                segments.removeSubrange((last + 1)...)
                segments.append(Segment(cells: tail.cells.lowerBound..<line.lengths.count,
                                        bytes: tail.bytes.lowerBound..<start, error: false))
            }

            for (k, segment) in segments.enumerated() {
                let cells = segment.cells
                var left = Float.infinity, right = -Float.infinity
                for i in cells {
                    left = min(left, line.positions[i])
                    right = max(right, line.positions[i] + max(0, line.widths[i]))
                }
                if !left.isFinite || !right.isFinite { left = 0; right = 0 }
                let x = line.rect[0] + (content != nil && line.rtl ? line.rect[2] - right : left)
                let lengths = Array(line.lengths[cells])
                var words = [UInt8]()
                if let content {
                    if cells.upperBound <= 256 {
                        words = line.wordStarts.compactMap {
                            let i = Int($0)
                            return cells.contains(i) ? UInt8(i - cells.lowerBound) : nil
                        }
                    } else {
                        let piece = String(decoding: content.utf8.dropFirst(segment.bytes.lowerBound)
                            .prefix(segment.bytes.count), as: UTF8.self)
                        words = TextSegmenter.wordStartsForLengths(piece, lengths: lengths)
                        if !result.isEmpty, k > 0, piece.first?.isWhitespace == false, words.first != 0 {
                            words.insert(0, at: 0)
                        }
                    }
                    let first = result.isEmpty
                    words.removeAll { first && $0 == 0 || Int($0) >= lengths.count }
                }
                result.append(PositionedA11yRun(
                    range: segment.bytes, rect: [x, line.rect[1], max(0, right - left), line.rect[3]],
                    lengths: lengths, positions: line.positions[cells].map { max(0, $0 - left) },
                    widths: Array(line.widths[cells]), wordStarts: words,
                    continuesLine: k > 0 || line.continuesLine, rtl: line.rtl, spellingError: segment.error))
            }
        }
        return result
    }

    /// A visible band can start halfway through a word. Extend only to
    /// neighbouring whitespace so huge fields do not trigger whole-document
    /// checks on every scroll.
    static func expandedWord(_ input: Range<Int>, in text: String) -> Range<Int> {
        let bytes = text.utf8, scalars = text.unicodeScalars
        var lower = SelectionMath.floorCharBoundary(in: text, offset: input.lowerBound)
        var upper = min(bytes.count, input.upperBound)
        while upper < bytes.count, bytes[bytes.index(bytes.startIndex, offsetBy: upper)] & 0xc0 == 0x80 {
            upper += 1
        }
        var left = bytes.index(bytes.startIndex, offsetBy: lower)
        var right = bytes.index(bytes.startIndex, offsetBy: upper)
        while left > scalars.startIndex {
            let prior = scalars.index(before: left)
            let c = scalars[prior]
            if c.properties.isWhitespace { break }
            lower -= c.utf8.count
            left = prior
        }
        while right < scalars.endIndex {
            let c = scalars[right]
            if c.properties.isWhitespace { break }
            upper += c.utf8.count
            scalars.formIndex(after: &right)
        }
        return lower..<upper
    }
}

extension Runtime {
    internal func accessibilitySpellingRanges(_ node: FlatNode, field: TextEdit, content: String,
                                              readOnly: Bool, bands: [Range<Int>]? = nil) -> [Range<Int>] {
        let el = node.el
        guard el.spellcheck || field.spellcheckEnabled, !el.isSecure, !el.inheritsSecureText,
              !field.isSecure, !readOnly, field.preedit == nil else { return [] }
        let pause = field.focused ? spellPauseCaret(path: node.path, range: field.selectedUTF8Range) : nil
        let model: [Range<Int>]
        if let bands {
            let skips = el.spellExclusions(for: field)
            let checker = fieldSpelling.checker ?? .shared
            let text = field.text
            let slices = AccessibilitySpelling.merged(bands.compactMap { band -> Range<Int>? in
                guard !band.isEmpty else { return nil }
                let from = field.hasDisplayTransforms ? field.modelIndexStart(band.lowerBound) : band.lowerBound
                let to = field.hasDisplayTransforms ? field.modelIndex(band.upperBound) : band.upperBound
                guard from < to else { return nil }
                return AccessibilitySpelling.expandedWord(from..<to, in: text)
            })
            var hits = [Range<Int>]()
            for slice in slices where !slice.isEmpty && !skips.fullyCovers(slice) {
                let part = String(decoding: text.utf8.dropFirst(slice.lowerBound).prefix(slice.count), as: UTF8.self)
                for r in checker.misspelledUTF8Ranges(in: part, wake: fieldSpelling.arrival) {
                    guard r.lowerBound >= 0, r.upperBound <= slice.count, !r.isEmpty else { continue }
                    let word = (r.lowerBound + slice.lowerBound)..<(r.upperBound + slice.lowerBound)
                    if skips.overlaps(word) { continue }
                    if let pause, (word.lowerBound...word.upperBound).contains(pause) { continue }
                    hits.append(word)
                }
            }
            model = hits
        } else {
            model = activeMisspelledRanges(el: el, edit: field, readOnly: readOnly, pauseCaret: pause)
        }
        let count = content.utf8.count
        return AccessibilitySpelling.merged(model.compactMap { range in
            let (a, b) = field.displaySelectionRange(range.lowerBound, range.upperBound)
            let upper = min(b, count)
            guard a < upper, SelectionMath.floorCharBoundary(in: content, offset: a) == a,
                  SelectionMath.floorCharBoundary(in: content, offset: upper) == upper else { return nil }
            return a..<upper
        })
    }
}

extension AccessibilityNode {
    /// Convert all intervals in one pass. AT-SPI counts Unicode scalars,
    /// whereas UI Automation and Cocoa both index UTF-16 code units.
    func nativeSpellingOffsets(_ unit: AccessibilityTextGeometry.OffsetUnit) -> [Int32] {
        guard !isSecure, let value else { return [] }
        let ranges = AccessibilitySpelling.merged(spellingErrorRanges)
        guard !ranges.isEmpty else { return [] }
        let length = value.utf8.count
        var offsets = [Int32](), prior = value.startIndex, count = 0
        offsets.reserveCapacity(ranges.count * 2)
        for range in ranges {
            guard range.lowerBound >= 0, range.upperBound <= length else { return [] }
            for byte in [range.lowerBound, range.upperBound] {
                let end = value.utf8.index(value.startIndex, offsetBy: byte)
                guard prior <= end, end.samePosition(in: value.unicodeScalars) != nil else { return [] }
                count += unit == .utf16 ? value.utf16.distance(from: prior, to: end)
                                         : value.unicodeScalars.distance(from: prior, to: end)
                guard let units = Int32(exactly: count) else { return [] }
                offsets.append(units)
                prior = end
            }
        }
        return offsets
    }
}

public extension AccessibilityNode {
    var isSpellingError: Bool { !isSecure && runMap?.spellingError == true }

    /// UTF-8 intervals in the exposed field value, ordered by document position.
    var spellingErrorRanges: [Range<Int>] {
        guard !isSecure else { return [] }
        if let lines = drawnLines { return lines.compactMap { $0.spellingError ? $0.range : nil } }
        var result = [Range<Int>]()
        for child in children where !child.isSecure {
            if let run = child.runMap {
                if run.spellingError { result.append(run.range) }
            } else if child.role == .heading {
                result.append(contentsOf: child.spellingErrorRanges)
            }
        }
        return result
    }

    var spellingErrors: [String] {
        guard !isSecure else { return [] }
        if let lines = drawnLines, let value {
            return lines.compactMap {
                guard $0.spellingError, !$0.range.isEmpty, $0.range.lowerBound >= 0,
                      $0.range.upperBound <= value.utf8.count else { return nil }
                return String(decoding: value.utf8.dropFirst($0.range.lowerBound).prefix($0.range.count), as: UTF8.self)
            }
        }
        var words = [String]()
        for child in children where !child.isSecure {
            if child.isSpellingError, let word = child.value { words.append(word) }
            else if child.role == .heading { words.append(contentsOf: child.spellingErrors) }
        }
        return words
    }
}
