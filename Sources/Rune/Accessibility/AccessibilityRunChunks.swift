// AccessKit uses a byte-sized character index for word navigation. Run IDs
// remain stable by emitting consecutive chunks in logical text order.
extension PositionedA11yRun {
    static let maxCharacters = 255
    static let maxRuns = Int(A11yPositionedText.linkBase) - 2

    /// Word boundaries are determined on the complete spoken text, before
    /// chunking. In particular an apostrophe at a split stays in its word.
    private func boundaries(_ value: String) -> [Int] {
        let (visible, cells) = A11yPositionedText.stripTrailingBreak(value, lengths)
        var starts: [Int] = !cells.isEmpty && wordStarts.first == 0 ? [0] : []
        var byte = 0, index = 0
        let count = visible.utf8.count
        ImeWordBreak.visitSegments(visible) { range in
            let boundary = range.upperBound
            guard boundary < count else { return false }
            while index < cells.count && byte < boundary {
                byte += Int(cells[index])
                index += 1
            }
            if byte == boundary && index < cells.count { starts.append(index) }
            return index < cells.count
        }
        return starts
    }

    func forEachChunk(value: String, rawOffsets: [Int]? = nil,
                      _ emit: (Self, String, [Int]?, Bool) -> Void) {
        guard lengths.count > Self.maxCharacters else {
            emit(self, value, rawOffsets, false)
            return
        }
        let fullStarts = boundaries(value)
        let source = value.utf8
        var first = 0, byte = 0, word = 0
        while first < lengths.count {
            var end = min(first + Self.maxCharacters, lengths.count)
            if end < lengths.count, let rawOffsets {
                // A replacement label can represent a single source offset.
                // Keep that label together when it fits in the next chunk.
                var cut = end
                while cut > first && rawOffsets[cut] == rawOffsets[cut - 1] { cut -= 1 }
                if cut > first { end = cut }
            }
            let indices = first..<end
            let bytes = lengths[indices].reduce(0) { $0 + Int($1) }
            let next = min(byte + bytes, source.count)
            let text = String(decoding: source.dropFirst(byte).prefix(next - byte), as: UTF8.self)
            var left = Float.infinity, right = -Float.infinity
            for i in indices {
                left = min(left, positions[i])
                right = max(right, positions[i] + max(0, widths[i]))
            }
            if !left.isFinite || !right.isFinite { left = 0; right = 0 }
            let x = rtl ? rect[0] + rect[2] - right : rect[0] + left
            var starts: [UInt8] = []
            while word < fullStarts.count && fullStarts[word] < end {
                starts.append(UInt8(fullStarts[word] - first))
                word += 1
            }
            let raw = rawOffsets.map { Array($0[first...end]) }
            let mapped = raw.map { $0[0]..<$0[$0.count - 1] }
                ?? ((range.lowerBound + byte)..<(range.lowerBound + next))
            let part = Self(range: mapped, rect: [x, rect[1], max(0, right - left), rect[3]],
                lengths: Array(lengths[indices]), positions: positions[indices].map { max(0, $0 - left) },
                widths: Array(widths[indices]), wordStarts: starts, continuesLine: first > 0 || continuesLine,
                rtl: rtl, spellingError: spellingError)
            emit(part, text, raw, end < lengths.count)
            first = end
            byte = next
        }
    }
}
