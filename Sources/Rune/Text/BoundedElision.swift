#if DEBUG
import Foundation
#endif

/// Shapes a sufficiently long prefix to prove a line clamp, then segments
/// only the graphemes close to each visible edge. Offsets are always in the
/// original UTF-8 buffer, even when a middle interval is never inspected.
internal enum BoundedElision {
    #if DEBUG
    /// Reset and read by tests within a single layout task.
    final class Probes: @unchecked Sendable {
        private let lock = NSLock()
        private var maxLayout = 0
        private var maxCut = 0
        func recordLayout(_ count: Int) { lock.withLock { maxLayout = max(maxLayout, count) } }
        func recordCut(_ count: Int) { lock.withLock { maxCut = max(maxCut, count) } }
        var layoutBytes: Int { lock.withLock { maxLayout } }
        var cutBytes: Int { lock.withLock { maxCut } }
    }
    @TaskLocal static var probes: Probes?
    #endif

    static func budget(length: Int, lines: Int, font: Float, width: Float?) -> Int {
        guard lines > 0, length > 256 else { return length }
        guard let width, width < Float.greatestFiniteMagnitude else { return min(length, 4096) }
        let perLine = max(32, (max(width, font) / max(1, font * 0.25)).rounded(.up))
        let bytes = 2 * Double(perLine) * (Double(lines) + 2)
        guard bytes < Double(length) else { return length }
        return max(256, Int(bytes))
    }

    static func grow(_ size: Int, to limit: Int) -> Int {
        size >= limit - size ? limit : size * 2
    }

    /// Unlike rounding to a scalar boundary, this also keeps combining
    /// sequences, regional indicator pairs, ZWJ emoji and CRLF intact.
    static func boundary(_ content: String, _ offset: Int, forward: Bool) -> Int {
        let bytes = content.utf8
        let i = min(bytes.count, max(0, offset))
        let index = bytes.index(bytes.startIndex, offsetBy: i)
        if String.Index(index, within: content) != nil { return i }
        // A grapheme may contain thousands of combining scalars. Walk
        // complete clusters from the nearby end instead of repeatedly
        // asking the segmenter to inspect every byte of that cluster.
        if i < bytes.count - i {
            var low = content.startIndex
            while low < index {
                let high = content.index(after: low)
                if high > index { return bytes.distance(from: content.startIndex, to: forward ? high : low) }
                low = high
            }
        } else {
            var high = content.endIndex
            while high > index {
                let low = content.index(before: high)
                if low < index { return bytes.distance(from: content.startIndex, to: forward ? high : low) }
                high = low
            }
        }
        return i
    }

    static func edge(_ text: String, _ offset: Int, forward: Bool, style: TextStyle, pills: [PillChip]) -> Int {
        var end = boundary(text, offset, forward: forward)
        let ranges = style.noWrapRanges
        // Extending past one indivisible run can land inside another.
        while end > 0 && end < text.utf8.count {
            let old = end
            func include(_ lo: Int, _ hi: Int) {
                if lo < end && end < hi { end = forward ? hi : lo }
            }
            for pill in pills { include(pill.range.lowerBound, pill.range.upperBound) }
            for box in style.spanBoxSpacers { include(Int(box.start), Int(box.end)) }
            for range in ranges { include(range.lowerBound, range.upperBound) }
            if old == end { break }
            end = boundary(text, end, forward: forward)
        }
        return end
    }

    /// Include a complete grapheme from the first omitted line so a
    /// trailing newline is distinguishable from a truncated paragraph.
    static func prefixBreak(_ text: String, lines: Int, limit: Int) -> Int? {
        guard lines > 0 else { return nil }
        var offset = 0, breaks = 0
        for ch in text {
            if offset >= limit { break }
            offset += ch.utf8.count
            if ch.isNewline {
                breaks += 1
                if breaks == lines {
                    guard offset < text.utf8.count else { return nil }
                    return boundary(text, offset + 1, forward: true)
                }
            }
        }
        return nil
    }

    static func suffixBreak(_ text: String, lines: Int, floor: Int) -> Int? {
        guard lines > 0 else { return nil }
        var offset = text.utf8.count, breaks = 0
        var foundText = false, index = text.endIndex
        while offset > floor && index > text.startIndex {
            index = text.index(before: index)
            let ch = text[index]
            if ch.isNewline {
                if foundText {
                    breaks += 1
                    if breaks > lines { return offset }
                }
            } else if ch != " " && ch != "\t" {
                foundText = true
            }
            offset -= ch.utf8.count
        }
        return nil
    }

    static func tailOffset(_ text: String, count: Int, style: TextStyle, pills: [PillChip]) -> Int? {
        let total = text.utf8.count
        guard count >= 0 && count < total else { return nil }
        var size = count > total / 6 ? total : min(total, max(128, count * 6))
        while true {
            let start = edge(text, total - size, forward: false, style: style, pills: pills)
            let cuts = TextElision.cutBounds(in: text, start: start, end: total, pills: pills)
            if cuts.count - 1 > count { return cuts[cuts.count - 1 - count] }
            if start == 0 { return nil }
            size = grow(total - start, to: total)
        }
    }

    static func unbreakable(_ text: String, at end: Int, anywhere: Bool) -> Bool {
        let bytes = text.utf8
        guard !anywhere, end > 0, end < bytes.count else { return false }
        return bytes[bytes.index(bytes.startIndex, offsetBy: end - 1)...].allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
        }
    }

    static func probe(
        text: String, style: TextStyle, pills: [PillChip], scale: Float,
        width: Float?, endMode: Bool, measure: (Int) throws -> ShapedText
    ) rethrows -> (ShapedText, Int) {
        let total = text.utf8.count, lines = style.maxLines
        let font = max(1, style.size * scale)
        var size = budget(length: total, lines: lines, font: font, width: width)
        var lastEnd = 0
        while size < total {
            let hard = (width != nil || endMode) ? prefixBreak(text, lines: lines, limit: size) : nil
            // Some native layout engines ignore individual Unicode breaks.
            // Always make progress if a previous sample didn't prove a cut.
            let hit = (hard ?? 0) > lastEnd
            let end = edge(text, hit ? (hard ?? size) : size, forward: true, style: style, pills: pills)
            if end >= total { break }
            let layout = try measure(end)
            let n = layout.lineCount
            let last = n > 0 ? layout.lineAdvancePx(at: n - 1) : 0
            if n > lines && (!endMode || n - lines >= 2 || hit || width == nil) {
                return (layout, end)
            }
            if let width {
                let room = width + font * 2 + 16
                if last > room && (n >= lines || unbreakable(text, at: end, anywhere: style.wrapAnywhere)) {
                    return (layout, end)
                }
            } else if layout.size.x > 16_384 {
                return (layout, end)
            }
            lastEnd = end
            size = grow(max(end, size), to: total)
        }
        return (try measure(total), total)
    }

    /// The two retained arrays are separated by a gap that may span
    /// megabytes of discarded text. The gap is never a candidate grapheme.
    struct Window {
        let cuts: [Int]
        let gap: Int?
        let maxKept: Int
        let hitLineLimit: Bool
    }

    static func window(
        text: String, style: TextStyle, pills: [PillChip], lines: Int, size: Int,
        fixedStart: Int?
    ) -> Window {
        let total = text.utf8.count
        func cuts(_ lo: Int, _ hi: Int) -> [Int] {
            TextElision.cutBounds(in: text, start: lo, end: hi, pills: pills)
        }
        func full() -> Window {
            Window(cuts: cuts(0, total), gap: nil, maxKept: .max, hitLineLimit: false)
        }
        guard size < total else { return full() }
        let suffixOnly = style.elide == .head
        // Balanced middle keeps the same number of graphemes on both
        // sides, so a short head may still admit a much longer suffix.
        let hardHead = fixedStart != nil ? prefixBreak(text, lines: lines, limit: size) : nil
        let hardTail = suffixOnly ? suffixBreak(text, lines: lines, floor: total - size) : nil
        let end = suffixOnly ? 0 : edge(text, hardHead ?? size, forward: true, style: style, pills: pills)
        let start = fixedStart ?? edge(text, hardTail ?? (total - size), forward: false, style: style, pills: pills)
        guard end < start else { return full() }
        let before = cuts(0, end), after = cuts(start, total)
        let left = before.count - 1, right = after.count - 1
        let maxKept = suffixOnly ? right : fixedStart != nil ? left : min(left * 2, right * 2 + 1)
        return Window(cuts: before + after, gap: left, maxKept: maxKept,
                      hitLineLimit: hardTail != nil || hardHead != nil)
    }
}
