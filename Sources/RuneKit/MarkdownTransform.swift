/// One replacement in the UTF-8 bytes of the unmodified Markdown source.
public struct MarkdownInputEdit: Sendable, Hashable {
    public var range: Range<Int>
    public var replacement: String

    public init(_ range: Range<Int>, _ replacement: String) {
        self.range = range
        self.replacement = replacement
    }

    public init(range: Range<Int>, replacement: String) {
        self.init(range, replacement)
    }

    public static func insert(at offset: Int, _ text: String) -> Self { .init(offset..<offset, text) }
    public static func delete(_ range: Range<Int>) -> Self { .init(range, "") }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.range == rhs.range && lhs.replacement.utf8.elementsEqual(rhs.replacement.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(range)
        hasher.combine(KitSourceKey(replacement))
    }
}

/// Rewrites the Markdown passed to the parser without changing authored byte
/// positions for search, highlights, tasks, block identity or source copy.
/// The callback can receive just the changed tail of an appended document.
public struct MarkdownInputTransform: Sendable {
    public typealias Edit = MarkdownInputEdit
    private let rewrite: @Sendable (String) -> [Edit]
    internal private(set) var id: MarkdownDigest128

    /// The declaration site identifies the transform across builds of a view.
    /// Use key(_:) to include policy values captured by the closure.
    public init(file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
                _ transform: @escaping @Sendable (String) -> [Edit]) {
        var hash = MarkdownPairHasher()
        hash.writeString(file.description)
        hash.writeUInt64(UInt64(line))
        hash.writeUInt64(UInt64(column))
        id = hash.finish128()
        rewrite = transform
    }

    public func key<Key: Hashable>(_ value: Key) -> Self {
        var copy = self
        var hash = MarkdownPairHasher()
        hash.writeDigest(id)
        hash.writeString(String(reflecting: Key.self))
        if let string = value as? String {
            hash.writeString(string)
        } else {
            // Feed both lanes separately so a collision in one Swift Hasher
            // does not alias two unrelated policy versions in the cache.
            for lane in 0..<2 {
                var h = Hasher()
                h.combine(lane)
                h.combine(value)
                hash.writeInt(h.finalize())
            }
        }
        copy.id = hash.finish128()
        return copy
    }

    internal struct Applied: Sendable, Hashable {
        var raw: Range<Int>
        var output: Range<Int>
    }

    internal func apply(_ raw: String) -> Projection? {
        var edits = rewrite(raw)
        guard !edits.isEmpty else { return nil }
        let bytes = Array(raw.utf8)
        func valid(_ pos: Int) -> Bool {
            pos >= 0 && (pos == bytes.count || (pos < bytes.count && bytes[pos] & 0xC0 != 0x80))
        }
        edits.removeAll { edit in
            !valid(edit.range.lowerBound) || !valid(edit.range.upperBound)
                || bytes[edit.range].elementsEqual(edit.replacement.utf8)
        }
        guard !edits.isEmpty else { return nil }
        // Stable order for co-located insertions. Reject overlapping ranges
        // after the first accepted edit, including insertions inside them.
        edits.sort { $0.range.lowerBound < $1.range.lowerBound }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var applied: [Applied] = []
        applied.reserveCapacity(edits.count)
        var cursor = 0
        for edit in edits where edit.range.lowerBound >= cursor {
            output.append(contentsOf: bytes[cursor..<edit.range.lowerBound])
            let start = output.count
            output.append(contentsOf: edit.replacement.utf8)
            cursor = edit.range.upperBound
            let prev = applied.count - 1
            if edit.range.isEmpty, prev >= 0, applied[prev].raw == edit.range {
                applied[prev].output = applied[prev].output.lowerBound..<output.count
            } else if start == output.count, prev >= 0, applied[prev].output.isEmpty,
                      applied[prev].raw.upperBound == edit.range.lowerBound {
                applied[prev].raw = applied[prev].raw.lowerBound..<cursor
            } else {
                applied.append(.init(raw: edit.range, output: start..<output.count))
            }
        }
        output.append(contentsOf: bytes[cursor...])
        return Projection(raw: bytes, text: String(decoding: output, as: UTF8.self), edits: applied)
    }

    /// Map parsed positions back to raw byte boundaries. A transformed run
    /// maps to its whole replaced range. Inserted-only runs have no source.
    internal struct Projection: Sendable {
        let raw: [UInt8]
        let text: String
        let edits: [Applied]

        private func partition(_ at: Int, end: Bool = false) -> Int {
            var lo = 0, hi = edits.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                let pos = edits[mid].output.upperBound
                if pos < at || (!end && pos == at) { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }

        private func gap(_ index: Int, _ pos: Int) -> Int {
            guard index > 0 else { return min(pos, raw.count) }
            let prev = edits[index - 1]
            return min(raw.count, prev.raw.upperBound + (pos - prev.output.upperBound))
        }

        private func point(_ at: Int, end: Bool = false) -> Int {
            let t = min(text.utf8.count, max(0, at))
            let i = partition(t, end: end)
            if i < edits.count {
                let edit = edits[i]
                if end ? edit.output.lowerBound < t : edit.output.lowerBound <= t {
                    return end ? edit.raw.upperBound : edit.raw.lowerBound
                }
            }
            return gap(i, t)
        }

        private func cut(_ at: Int) -> Int? {
            guard at > 0 else { return at == 0 ? 0 : nil }
            guard at <= text.utf8.count else { return nil }
            let i = partition(at, end: true)
            guard i >= edits.count || edits[i].output.lowerBound >= at else { return nil }
            let pos = gap(i, at)
            return pos > 0 && raw[pos - 1] == 10 ? pos : nil
        }

        func remap(_ doc: inout MarkdownParsedDoc) {
            for i in doc.tasks.indices {
                guard let offset = doc.tasks[i]?.markerOffset else { continue }
                doc.tasks[i]?.markerOffset = point(offset)
            }
            // Several blocks may be synthesized from the same raw line.
            // Remember the previous start to avoid rescanning long prefixes.
            var scanned = 0, line = 0
            for i in doc.blockStarts.indices {
                let pos = point(doc.blockStarts[i])
                if pos < scanned { scanned = 0; line = 0 }
                if let lf = raw[scanned..<pos].lastIndex(of: 10) { line = lf + 1 }
                doc.blockStarts[i] = line
                scanned = pos
            }
            doc.cuts = doc.cuts.compactMap { original in
                guard let pos = cut(original.at) else { return nil }
                var mapped = original
                mapped.at = pos
                return mapped
            }
            for i in doc.maps.indices {
                doc.maps[i] = doc.maps[i].mappingSpans(remap)
            }
        }

        private func remap(_ map: MarkdownSpanMap) -> MarkdownSpanMap {
            var out = MarkdownSpanMap()
            out.segments.reserveCapacity(map.segments.count)
            var afterEdit = false
            func appendGap(_ src: Range<Int>, _ visible: Range<Int>) {
                guard !src.isEmpty, !visible.isEmpty else { return }
                if afterEdit {
                    out.segments.append(.init(src: src, out: visible))
                    afterEdit = false
                } else {
                    out.push(src: src, out: visible)
                }
            }
            for segment in map.segments {
                let t0 = max(0, segment.src.lowerBound)
                let t1 = min(text.utf8.count, segment.src.upperBound)
                guard t0 < t1, !segment.out.isEmpty else { continue }
                guard segment.src.count == segment.out.count, segment.src == t0..<t1 else {
                    let a = point(t0), b = point(t1, end: true)
                    if a < b { appendGap(a..<b, segment.out) }
                    continue
                }
                var i = partition(t0)
                var pos = t0
                func visible(_ start: Int, _ end: Int) -> Range<Int> {
                    let delta = segment.out.lowerBound - t0
                    return (delta + start)..<(delta + end)
                }
                while pos < t1 {
                    guard i < edits.count, edits[i].output.lowerBound < t1 else {
                        appendGap(gap(i, pos)..<gap(i, t1), visible(pos, t1))
                        break
                    }
                    let edit = edits[i]
                    if pos < edit.output.lowerBound {
                        let end = edit.output.lowerBound
                        appendGap(gap(i, pos)..<gap(i, end), visible(pos, end))
                        pos = end
                    }
                    let end = min(t1, edit.output.upperBound)
                    if pos < end, !edit.raw.isEmpty {
                        // Keep equal-byte replacements isolated too. A UTF-8
                        // character may have become two ASCII characters.
                        out.segments.append(.init(src: edit.raw, out: visible(pos, end)))
                        afterEdit = true
                    }
                    pos = end
                    i += 1
                }
            }
            return out
        }
    }
}

extension Markdown {
    public typealias InputTransform = MarkdownInputTransform
    public typealias InputEdit = MarkdownInputEdit

    public func inputTransform(_ transform: InputTransform?) -> Self {
        var copy = self
        copy.inputTransform = transform
        return copy
    }
}

extension MarkdownView {
    public func inputTransform(_ transform: MarkdownInputTransform?) -> Self {
        var copy = self
        copy.config.inputTransform = transform
        return copy
    }
}
