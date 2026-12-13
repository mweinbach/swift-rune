#if !RuneKitCoreOnly || RuneKitCodeEditor
import Rune

extension CodeEditorGutter {
    /// A width difference smaller than half a point can change a line break.
    /// Keep text fingerprints out of this key so edits reuse the same measurements.
    struct RowsKey: Hashable, Sendable {
        var style: TextStyle
        var widthBits: UInt32
        var wrapAnywhere: Bool
        var epoch: UInt64
    }

    fileprivate struct WrapIdentity: Equatable, Sendable {
        var digest: Int
        var edges: SIMD2<UInt64>
        var byteCount: Int
        var lineCount: Int
        var starts: Int

        init(_ bytes: UnsafeBufferPointer<UInt8>, _ lineCount: Int, _ offsets: [Int]?) {
            self.lineCount = lineCount
            byteCount = bytes.count
            var hasher = Hasher()
            hasher.combine(bytes: UnsafeRawBufferPointer(bytes))
            digest = hasher.finalize()
            var edges = SIMD2<UInt64>.zero
            let count = min(8, byteCount)
            for i in 0..<count {
                edges.x |= UInt64(bytes[i]) << (8 * i)
                edges.y |= UInt64(bytes[byteCount - count + i]) << (8 * i)
            }
            self.edges = edges
            starts = offsets.map { $0.hashValue | 1 } ?? 0
        }
    }

    fileprivate struct WrapLine: Sendable {
        var digest: Int
        var byteCount: UInt32
        var rows: UInt32 = 1

        init(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) {
            var hasher = Hasher()
            hasher.combine(bytes: UnsafeRawBufferPointer(UnsafeBufferPointer(rebasing: bytes)))
            digest = hasher.finalize()
            byteCount = UInt32(clamping: bytes.count)
        }

        func matches(_ other: Self) -> Bool {
            digest == other.digest && byteCount == other.byteCount
        }
    }

    /// A window can host several documents at the same width. Only line metadata
    /// and the measured counts survive a render, never the edited document.
    struct WrapDocument: Sendable {
        fileprivate var identity: WrapIdentity
        fileprivate var lines: [WrapLine]
        fileprivate var rows: [Int]

        fileprivate var cost: Int {
            96 + lines.count * MemoryLayout<WrapLine>.stride + rows.count * MemoryLayout<Int>.stride
        }

        fileprivate func matchingEdges(_ current: [WrapLine]) -> (prefix: Int, suffix: Int) {
            let limit = min(lines.count, current.count)
            var prefix = 0, suffix = 0
            while prefix < limit && lines[prefix].matches(current[prefix]) { prefix += 1 }
            while suffix < limit - prefix,
                  lines[lines.count - suffix - 1].matches(current[current.count - suffix - 1]) {
                suffix += 1
            }
            return (prefix, suffix)
        }
    }

    static func visualRowsPerLogicalLine(
        _ displayText: String, _ lineCount: Int, _ style: TextStyle, _ wrapWidth: Float,
        wrapAnywhere: Bool = false, lineStarts: [Int]? = nil
    ) -> [Int] {
        // A caller may be drawing a slice with offsets into a larger document.
        let offsets: [Int]? = lineStarts.flatMap { starts in
            guard let first = starts.first else { return nil }
            return starts.map { value in
                guard value > first else { return 0 }
                let (difference, overflow) = value.subtractingReportingOverflow(first)
                return overflow ? .max : difference
            }
        }
        let count = max(1, offsets?.count ?? lineCount)
        guard !displayText.isEmpty else { return Array(repeating: 1, count: count) }
        let key = RowsKey(style: style, widthBits: wrapWidth == 0 ? 0 : wrapWidth.bitPattern,
                          wrapAnywhere: wrapAnywhere, epoch: fontEpoch())
        let cache = caches
        var text = displayText
        return text.withUTF8 { bytes in
            let id = WrapIdentity(bytes, count, offsets)
            let candidates = cache.rows.get(key) ?? []
            if let hit = candidates.first(where: { $0.identity == id }) { return hit.rows }
            var effective = style
            effective.wrapAnywhere = wrapAnywhere
            guard let ranges = wrapRanges(bytes, count, offsets) else {
                // Invalid UTF-8 boundaries can never become independent line keys.
                return measureRows(displayText, starts: offsets ?? [0], style: effective, width: wrapWidth)
            }
            var lines = ranges.map { WrapLine(bytes[$0]) }
            var best: WrapDocument?
            var prefix = 0, suffix = 0
            for candidate in candidates {
                let match = candidate.matchingEdges(lines)
                if match.prefix + match.suffix > prefix + suffix {
                    best = candidate
                    prefix = match.prefix
                    suffix = match.suffix
                }
            }
            if let best {
                for i in 0..<prefix { lines[i].rows = best.lines[i].rows }
                for i in 0..<suffix { lines[count - i - 1].rows = best.lines[best.lines.count - i - 1].rows }
            }
            let changed = prefix..<(count - suffix)
            measureChangedRows(bytes, ranges: ranges[changed], style: effective,
                               width: wrapWidth, cache: cache, lines: &lines)

            let doc = WrapDocument(identity: id, lines: lines, rows: lines.map { Int($0.rows) })
            if doc.cost <= wrapRowsBudget {
                // A custom measurer may re-enter the widget machinery. Refresh the
                // bucket after measurement before appending the new revision.
                var docs = cache.rows.get(key) ?? []
                if let best, (prefix + suffix) * 2 >= max(best.lines.count, count),
                   abs(best.lines.count - count) <= 4 {
                    docs.removeAll { $0.identity == best.identity }
                }
                docs.removeAll { $0.identity == id }
                docs.append(doc)
                var bytes = docs.reduce(0) { $0 + $1.cost }
                while docs.count > 8 || bytes > wrapRowsBudget {
                    bytes -= docs.removeFirst().cost
                }
                cache.rows.insert(key, value: docs, bytes: bytes)
            }
            return doc.rows
        }
    }

    private static func wrapRanges(
        _ bytes: UnsafeBufferPointer<UInt8>, _ count: Int, _ offsets: [Int]?
    ) -> [Range<Int>]? {
        var ranges = [Range<Int>]()
        ranges.reserveCapacity(count)
        if let offsets {
            for i in offsets.indices {
                let start = min(bytes.count, offsets[i])
                let next = i + 1 < count ? offsets[i + 1] : bytes.count
                var end = max(start, min(next, bytes.count))
                if end > start && bytes[end - 1] == 10 {
                    end -= 1
                    if end > start && bytes[end - 1] == 13 { end -= 1 }
                }
                if start < bytes.count && bytes[start] & 0xC0 == 0x80 { return nil }
                if end < bytes.count && bytes[end] & 0xC0 == 0x80 { return nil }
                ranges.append(start..<end)
            }
        } else {
            var start = 0
            for i in bytes.indices where bytes[i] == 10 {
                let end = i > start && bytes[i - 1] == 13 ? i - 1 : i
                ranges.append(start..<end)
                start = i + 1
                if ranges.count == count { return ranges }
            }
            ranges.append(start..<bytes.count)
            while ranges.count < count { ranges.append(bytes.count..<bytes.count) }
        }
        return ranges
    }

    private static func measureChangedRows(
        _ bytes: UnsafeBufferPointer<UInt8>, ranges: ArraySlice<Range<Int>>,
        style: TextStyle, width: Float, cache: Caches, lines: inout [WrapLine]
    ) {
        guard let start = ranges.first?.lowerBound, let end = ranges.last?.upperBound else { return }
        if ranges.count > 8,
           zip(ranges, ranges.dropFirst()).allSatisfy({ $0.upperBound < $1.lowerBound }) {
            guard end > start else { return }
            let source = String(decoding: bytes[start..<end], as: UTF8.self)
            let starts = ranges.map { $0.lowerBound - start }
            cache.measuredLines += ranges.count
            let counts = measureRows(source, starts: starts, style: style, width: width)
            for (i, n) in zip(ranges.indices, counts) { lines[i].rows = UInt32(clamping: n) }
        } else {
            for i in ranges.indices where !ranges[i].isEmpty {
                let source = String(decoding: bytes[ranges[i]], as: UTF8.self)
                cache.measuredLines += 1
                let n = TextMeasure.measureLines(source, style: style, maxWidth: width).count
                lines[i].rows = UInt32(clamping: max(1, n))
            }
        }
    }

    private static func measureRows(
        _ source: String, starts: [Int], style: TextStyle, width: Float
    ) -> [Int] {
        let length = source.utf8.count
        let omitTrailing = source.utf8.last == 10 && (starts.last ?? 0) < length
        var counts = Array(repeating: 0, count: starts.count)
        var line = 0
        for (range, _) in TextMeasure.measureLines(source, style: style, maxWidth: width) {
            let start = min(range.lowerBound, length)
            if omitTrailing && range.isEmpty && start == length { continue }
            while line + 1 < starts.count && starts[line + 1] <= start { line += 1 }
            counts[line] += 1
        }
        for i in counts.indices where counts[i] == 0 { counts[i] = 1 }
        return counts
    }
}
#endif
