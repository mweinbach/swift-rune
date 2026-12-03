// AccessKit-style `Role::TextRun` projection and bounded word-start cache for `PositionedText`
// (upstream 4713dca96: a11y/text/positioned.rs, the positioned branch of a11y/text.rs
// `a11y_lines`, and runtime/selection/positioned.rs `PositionedTransform`).
//
// `PositionedText` is immutable once built, so each page's per-chunk Unicode word starts are
// computed once and retained in a shared cache bounded by both entry count and memory footprint.
// Scaling (`PositionedText.viewBox`, live scale) and scrolling transform source coordinates
// linearly without re-segmenting the page.

import Foundation

/// Affine scale + translation mapping `PositionedText` source coordinates onto window points
/// (`runtime::selection::positioned::PositionedTransform`).
internal struct PositionedTransform: Sendable, Equatable {
    var ox: Float
    var oy: Float
    var sx: Float
    var sy: Float

    /// Transform from `pt` source coordinates to window points for border box `rect`
    /// (`[x0, y0, x1, y1]`) with padding-plus-border `inset` (`[left, top, right, bottom]`) drawn at
    /// scale `z` (pass `1` for layout-space queries) (`PositionedTransform::from_window_box`).
    static func fromWindowBox(_ pt: PositionedText, inset: [Float], rect: [Float], z: Float) -> PositionedTransform {
        let ox = rect[0] + inset[0] * z
        let oy = rect[1] + inset[1] * z
        let cw = max(rect[2] - rect[0] - (inset[0] + inset[2]) * z, 0)
        let ch = max(rect[3] - rect[1] - (inset[1] + inset[3]) * z, 0)
        let s: [Float] = pt.viewBoxSize != nil ? pt.scaleFor(contentW: cw, contentH: ch) : [z, z]
        return PositionedTransform(ox: ox, oy: oy, sx: s[0], sy: s[1])
    }

    /// Maps a point in target space back into `PositionedText` source coordinates (`to_source`).
    func toSource(_ x: Float, _ y: Float) -> [Float]? {
        guard sx > 1e-6, sy > 1e-6, x.isFinite, y.isFinite else { return nil }
        return [(x - ox) / sx, (y - oy) / sy]
    }

    /// Maps a source `[x, y, w, h]` rect into target `[x, y, w, h]` (`rect_xywh`).
    func rectXYWH(_ r: [Float]) -> [Float] {
        [ox + r[0] * sx, oy + r[1] * sy, r[2] * sx, r[3] * sy]
    }
}

/// One AccessKit `Role::TextRun` line of a `PositionedText` in window points (`a11y::text::runs::Line`).
internal struct PositionedA11yRun: Sendable, Equatable {
    var range: Range<Int>
    var rect: [Float]
    var lengths: [UInt8]
    var positions: [Float]
    var widths: [Float]
    var wordStarts: [UInt8]
    var continuesLine: Bool
}

/// Flat, immutable per-chunk word-start indices for one `PositionedText` (`WordStarts`).
internal final class PositionedWordStarts: @unchecked Sendable, Equatable {
    let offsets: [UInt32]
    let data: [UInt8]

    init(offsets: [UInt32], data: [UInt8]) {
        self.offsets = offsets
        self.data = data
    }

    /// Resident bytes, as upstream's `size_of::<Self>() + offsets * 4 + data` (two boxed slices).
    var byteSize: Int { 32 + offsets.count * MemoryLayout<UInt32>.size + data.count }

    var chunkCount: Int { max(0, offsets.count - 1) }

    func chunk(_ idx: Int) -> [UInt8] {
        Array(data[Int(offsets[idx])..<Int(offsets[idx + 1])])
    }

    static func == (a: PositionedWordStarts, b: PositionedWordStarts) -> Bool {
        a.offsets == b.offsets && a.data == b.data
    }
}

/// FIFO-evicting cache bounded in both entry count and resident bytes (`WordStartCache`).
/// Upstream keeps one per UI thread; Swift shares one lock-guarded instance.
internal final class PositionedWordStartCache: @unchecked Sendable {
    /// Maximum cached pages (`MAX_CACHE_ENTRIES`).
    static let maxEntries = 64
    /// Maximum resident bytes (`MAX_CACHE_BYTES`).
    static let maxBytes = 512 * 1024

    static let shared = PositionedWordStartCache()

    private let lock = NSLock()
    private var entries: [UInt64: PositionedWordStarts] = [:]
    private var order: [UInt64] = []
    private var residentBytes = 0
    private let maxEntries: Int
    private let maxBytes: Int
    /// Number of word-start builds (cache misses), for tests (`builds`).
    private(set) var builds = 0

    init(maxEntries: Int = PositionedWordStartCache.maxEntries, maxBytes: Int = PositionedWordStartCache.maxBytes) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return entries.count }
    var bytes: Int { lock.lock(); defer { lock.unlock() }; return residentBytes }
    var buildCount: Int { lock.lock(); defer { lock.unlock() }; return builds }

    func get(_ id: UInt64) -> PositionedWordStarts? {
        lock.lock(); defer { lock.unlock() }
        return entries[id]
    }

    func insert(_ id: UInt64, _ starts: PositionedWordStarts) {
        lock.lock(); defer { lock.unlock() }
        insertLocked(id, starts)
    }

    private func insertLocked(_ id: UInt64, _ starts: PositionedWordStarts) {
        let size = starts.byteSize
        if maxEntries == 0 || size > maxBytes { return }
        residentBytes += size
        if let old = entries.updateValue(starts, forKey: id) {
            residentBytes = max(0, residentBytes - old.byteSize)
        } else {
            order.append(id)
        }
        while entries.count > maxEntries || residentBytes > maxBytes {
            guard !order.isEmpty else { break }
            let oldest = order.removeFirst()
            if let old = entries.removeValue(forKey: oldest) {
                residentBytes = max(0, residentBytes - old.byteSize)
            }
        }
    }

    func getOrBuild(_ id: UInt64, text: String, chunks: [PositionedA11yChunk]) -> PositionedWordStarts {
        lock.lock()
        if let hit = entries[id], hit.offsets.count == chunks.count + 1 {
            lock.unlock()
            return hit
        }
        builds += 1
        lock.unlock()
        let built = A11yPositionedText.buildWordStarts(text, chunks)
        lock.lock()
        insertLocked(id, built)
        lock.unlock()
        return built
    }

    /// Clears every entry and the build counter (`reset_cache_for_test`).
    func reset() {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll()
        order.removeAll()
        residentBytes = 0
        builds = 0
    }
}

internal enum A11yPositionedText {
    /// Largest text an assistive text-run projection carries (`RUN_MAX_BYTES`).
    static let runMaxBytes = 64 * 1024
    /// First synthetic link node id (`a11y::tree::LINK_BASE`); positioned pages cap their runs below it.
    static let linkBase: UInt64 = 0x8000

    private static func slice(_ bytes: [UInt8], _ range: Range<Int>) -> String {
        let lo = max(0, min(range.lowerBound, bytes.count)), hi = max(lo, min(range.upperBound, bytes.count))
        return String(decoding: bytes[lo..<hi], as: UTF8.self)
    }

    /// Strips a trailing `"\r\n"` or `"\n"` line break from a chunk so word segmentation never
    /// marks the trailing newline as a word start (`strip_trailing_break`).
    static func stripTrailingBreak(_ text: String, _ lengths: [UInt8]) -> (String, [UInt8]) {
        let u = Array(text.utf8)
        if u.count >= 2, u[u.count - 2] == 0x0D, u[u.count - 1] == 0x0A, lengths.last == 2 {
            return (String(decoding: u.dropLast(2), as: UTF8.self), Array(lengths.dropLast()))
        }
        if u.last == 0x0A, lengths.last == 1 {
            return (String(decoding: u.dropLast(), as: UTF8.self), Array(lengths.dropLast()))
        }
        return (text, lengths)
    }

    /// Whether the split point `splitByte` inside a `> 255`-character logical line falls on a
    /// Unicode word boundary, checked over a small window around it (`is_continuation_word_start`).
    static func isContinuationWordStart(_ bytes: [UInt8], lineStart: Int, splitByte: Int, lineVisEnd: Int) -> Bool {
        guard splitByte > lineStart, splitByte < lineVisEnd else { return false }
        // Character start offsets (UTF-8 lead bytes) on each side of the split.
        func isLead(_ b: UInt8) -> Bool { b & 0xC0 != 0x80 }
        var before: [Int] = []
        var i = splitByte - 1
        while i >= lineStart && before.count < 2 {
            if isLead(bytes[i]) { before.append(i) }
            i -= 1
        }
        let leftStart = before.count >= 2 ? before[1] : lineStart
        var after: [Int] = []
        var j = splitByte
        while j < lineVisEnd && after.count < 3 {
            if isLead(bytes[j]) { after.append(j) }
            j += 1
        }
        let rightEnd = after.count >= 3 ? after[2] : lineVisEnd
        let window = slice(bytes, leftStart..<rightEnd)
        var lengths: [UInt8] = []
        var splitChar = 0
        var off = leftStart
        for ch in window.unicodeScalars {
            if off < splitByte { splitChar += 1 }
            let n = String(ch).utf8.count
            lengths.append(UInt8(n))
            off += n
        }
        return TextSegmenter.wordStartsForLengths(window, lengths: lengths).contains(UInt8(truncatingIfNeeded: splitChar))
    }

    /// Per-chunk word starts for every chunk of a page (`build_word_starts`).
    static func buildWordStarts(_ text: String, _ chunks: [PositionedA11yChunk]) -> PositionedWordStarts {
        let bytes = Array(text.utf8)
        var offsets: [UInt32] = [0]
        offsets.reserveCapacity(chunks.count + 1)
        var data: [UInt8] = []
        var i = 0
        while i < chunks.count {
            let lineIdx = chunks[i].lineIdx
            var end = i + 1
            while end < chunks.count && chunks[end].lineIdx == lineIdx { end += 1 }
            let lineStart = chunks[i].range.lowerBound
            let last = chunks[end - 1]
            let (lastVis, _) = stripTrailingBreak(slice(bytes, last.range), last.lengths)
            let lineVisEnd = last.range.lowerBound + lastVis.utf8.count

            for k in i..<end {
                let chunk = chunks[k]
                let (visText, visLengths) = stripTrailingBreak(slice(bytes, chunk.range), chunk.lengths)
                var ws = TextSegmenter.wordStartsForLengths(visText, lengths: visLengths)
                let startWord: Bool
                if k == 0 {
                    startWord = false
                } else if !chunk.continuesLine {
                    startWord = visText.first.map { !$0.isWhitespace } ?? false
                } else {
                    startWord = isContinuationWordStart(bytes, lineStart: lineStart, splitByte: chunk.range.lowerBound, lineVisEnd: lineVisEnd)
                }
                if startWord && ws.first != 0 { ws.insert(0, at: 0) }
                ws.removeAll { Int($0) >= chunk.lengths.count }
                data.append(contentsOf: ws)
                offsets.append(UInt32(data.count))
            }
            i = end
        }
        return PositionedWordStarts(offsets: offsets, data: data)
    }

    /// AccessKit text-run lines for `pt` transformed into window points (before scroll shift)
    /// through `tf`, reusing cached Unicode word starts (`positioned_lines`). `nil` for empty,
    /// oversized (`> runMaxBytes`), or malformed pages.
    static func positionedLines(_ pt: PositionedText, _ tf: PositionedTransform,
                                cache: PositionedWordStartCache = .shared) -> [PositionedA11yRun]? {
        let text = pt.text
        let len = text.utf8.count
        guard len > 0, len <= runMaxBytes else { return nil }
        let maxRuns = Int(linkBase) - 2
        var chunks: [PositionedA11yChunk] = []
        chunks.reserveCapacity(min(pt.lineCount, maxRuns))
        var covered = 0
        for chunk in pt.a11yLines() {
            if chunks.count >= maxRuns || chunk.range.lowerBound != covered || chunk.range.upperBound > len { return nil }
            covered = chunk.range.upperBound
            chunks.append(chunk)
        }
        guard !chunks.isEmpty, covered == len else { return nil }

        let starts = cache.getOrBuild(pt.id, text: text, chunks: chunks)
        let sx: Float = tf.sx.isFinite ? max(tf.sx, 0) : 0
        var out: [PositionedA11yRun] = []
        out.reserveCapacity(chunks.count)
        for (idx, chunk) in chunks.enumerated() {
            out.append(PositionedA11yRun(
                range: chunk.range,
                rect: tf.rectXYWH(chunk.rect),
                lengths: chunk.lengths,
                positions: chunk.positions.map { $0 * sx },
                widths: chunk.widths.map { $0 * sx },
                wordStarts: starts.chunk(idx),
                continuesLine: chunk.continuesLine
            ))
        }
        return out
    }
}

extension AccessibilityTreeBuilder {
    /// Projects a `positionedText` element's text runs as `.text` children with AccessKit-style
    /// character geometry and word starts (the positioned branch of `a11y_lines`, 4713dca96).
    /// Returns `nil` for secure, unselectable, empty, or oversized pages, which expose no runs.
    internal static func projectPositionedText<State>(
        _ element: El<State>,
        nodeId: String,
        rect: MotionRect,
        scale z: Float = 1
    ) -> [AccessibilityNode]? {
        guard let pt = element._cold?.positionedTextPayload, positionedTextExposesRuns(element) else { return nil }
        let pad = element.layout.padding
        let bw = element.borderWidth
        let inset = [pad.left + bw, pad.top + bw, pad.right + bw, pad.bottom + bw]
        let zz = max(z.isFinite ? z : 1, 1e-4)
        let tf = PositionedTransform.fromWindowBox(pt, inset: inset, rect: [rect.left, rect.top, rect.right, rect.bottom], z: zz)
        guard let runs = A11yPositionedText.positionedLines(pt, tf) else { return nil }
        let bytes = Array(pt.text.utf8)
        return runs.enumerated().map { k, run in
            let lo = min(run.range.lowerBound, bytes.count), hi = min(max(run.range.upperBound, lo), bytes.count)
            var node = AccessibilityNode(
                id: "\(nodeId)/run:\(k)",
                role: .text,
                value: String(decoding: bytes[lo..<hi], as: UTF8.self),
                frame: MotionRect.fromXYWH(run.rect[0], run.rect[1], run.rect[2], run.rect[3]),
                characterLengths: run.lengths,
                characterPositions: run.positions,
                characterWidths: run.widths,
                wordStarts: run.wordStarts
            )
            node.roleNameOverride = "text-run"
            return node
        }
    }

    /// Whether a `positionedText` element publishes text runs: not secure and not
    /// `selectable(false)` (positioned text is selectable by default).
    internal static func positionedTextExposesRuns<State>(_ element: El<State>) -> Bool {
        guard !element.isSecure else { return false }
        return (element.runtimeExtras[El<State>.selectableExtraKey] as? Bool) ?? true
    }

    /// The text a `positionedText` element reads as its value (`a11y_drawn_text`), `nil` when secure.
    internal static func positionedTextValue<State>(_ element: El<State>) -> String? {
        guard !element.isSecure, let pt = element._cold?.positionedTextPayload else { return nil }
        let text = pt.text
        return text.isEmpty ? nil : text
    }
}
