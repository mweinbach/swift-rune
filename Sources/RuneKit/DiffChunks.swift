import Foundation
import Rune
import RuneHighlights
import RunePerf

/// Sorted highlighter output merges in a single pass with no cut storage.
/// Unordered and overlapping custom ranges reuse a compact scratch buffer.
final class DiffSpanCuts {
    static let maximumCapacity = 512
    static var current: DiffSpanCuts {
        runeExecutionLocal(forKey: "rune.kit.diff.spanCuts") {
            let storage = DiffSpanCuts()
            registerThreadRestHook { storage.release() }
            registerThreadTrimHook { storage.release() }
            return storage
        }
    }

    private var cuts: [UInt32] = []
    var capacity: Int { cuts.capacity }
    var count: Int { cuts.count }

    private func release() {
        cuts.removeAll(keepingCapacity: false)
    }

    func withBuffer(_ body: (inout [UInt32]) -> Void) {
        // Borrow independently of the holder. Rest and trim callbacks, or
        // nested layouts, can safely access the holder while it is in use.
        var buffer: [UInt32] = []
        swap(&cuts, &buffer)
        body(&buffer)
        if buffer.capacity > Self.maximumCapacity {
            buffer.removeAll(keepingCapacity: false)
            buffer.reserveCapacity(Self.maximumCapacity / 2)
        } else {
            buffer.removeAll(keepingCapacity: true)
        }
        cuts = buffer
    }
}

// MARK: - Bounded Diff Highlight Chunk Cache (`rune_kit::diff::state::chunks`)

/// Cache key identifying a 128-line highlight chunk by file, side, chunk index, and highlighter ID.
internal struct ChunkKey: Hashable, Sendable {
    let file: UInt32
    let side: DiffSide
    let chunk: UInt32
    let highlighter: Data

    init(file: UInt32, side: DiffSide, chunk: UInt32, highlighter: Data = Data()) {
        self.file = file
        self.side = side
        self.chunk = chunk
        self.highlighter = highlighter
    }
}

/// A chunk stores byte boundaries and a syntax kind, or the palette index
/// of an exact custom colour. All fields stay 32-bit on 64-bit hosts.
internal struct PackedChunkRun: Sendable {
    static let customColorBit: UInt32 = 1 << 31
    let start: UInt32
    var end: UInt32
    let tag: UInt32

    func paint(palette: [Color]) -> SyntaxPaint {
        if tag & Self.customColorBit != 0 {
            return .color(palette[Int(tag & ~Self.customColorBit)])
        }
        // Kind tags are only constructed from Syntax.rawValue.
        return .kind(Syntax(rawValue: Int(tag))!)
    }
}

/// Highlights for a 128-line slice of one side of a diff file.
internal final class DiffHighlightChunk: Sendable {
    let starts: [UInt32]
    let runs: [PackedChunkRun]
    let customColors: [Color]
    let provisional: Bool

    init(starts: [UInt32], language: String?, text: String, highlighter: SyntaxHighlighter) {
        self.starts = starts
        if highlighter.isBuiltin {
            // The chunk cache owns these tokens. Avoid retaining another
            // source string and an unpacked highlight array in the code cache.
            let result = Syntax.lexBuiltinChecked(language: language, code: text)
            provisional = result.provisional
            runs = Self.packBuiltin(result.tokens)
            customColors = []
        } else {
            provisional = false
            (runs, customColors) = Self.pack(highlighter.highlight(language: language, code: text))
        }
    }

    private static func packBuiltin(_ tokens: [HighlightSpan]) -> [PackedChunkRun] {
        var runs: [PackedChunkRun] = []
        runs.reserveCapacity(min(tokens.count, Syntax.maxTokens))
        for token in tokens {
            guard let kind = Syntax.kind(for: token.token),
                  let start = UInt32(exactly: token.utf8Range.lowerBound),
                  let end = UInt32(exactly: token.utf8Range.upperBound),
                  start < end else { continue }
            let tag = UInt32(kind.rawValue)
            if let last = runs.last, last.end == start && last.tag == tag {
                runs[runs.count - 1].end = end
                continue
            }
            if runs.count == Syntax.maxTokens { break }
            runs.append(PackedChunkRun(start: start, end: end, tag: tag))
        }
        if runs.capacity > runs.count + 16 {
            return runs.withUnsafeBufferPointer { Array($0) }
        }
        return runs
    }

    private static func bits(_ color: Color) -> SIMD4<UInt32> {
        SIMD4(color.r.bitPattern, color.g.bitPattern, color.b.bitPattern, color.a.bitPattern)
    }

    /// Most custom highlighters emit a handful of colours. Only build the
    /// reverse index when a linear search would exceed 32 palette entries.
    private static func pack(_ spans: [SyntaxHighlight]) -> ([PackedChunkRun], [Color]) {
        var runs: [PackedChunkRun] = []
        runs.reserveCapacity(spans.count)
        var colors: [Color] = []
        var indices: [SIMD4<UInt32>: UInt32]?
        for span in spans {
            guard let start = UInt32(exactly: span.range.lowerBound),
                  let end = UInt32(exactly: span.range.upperBound),
                  start < end else { continue }
            let tag: UInt32
            switch span.paint {
            case .kind(let kind):
                tag = UInt32(kind.rawValue)
            case .color(let color):
                let key = bits(color)
                let existing: UInt32?
                if indices != nil {
                    existing = indices?[key]
                } else {
                    existing = colors.firstIndex { bits($0) == key }.map(UInt32.init)
                }
                if let existing {
                    tag = PackedChunkRun.customColorBit | existing
                } else {
                    guard let next = UInt32(exactly: colors.count),
                          next < PackedChunkRun.customColorBit else { continue }
                    tag = PackedChunkRun.customColorBit | next
                    colors.append(color)
                    if colors.count == 32 {
                        indices = Dictionary(uniqueKeysWithValues: colors.enumerated().map {
                            (bits($0.element), UInt32($0.offset))
                        })
                    } else {
                        indices?[key] = next
                    }
                }
            }
            runs.append(PackedChunkRun(start: start, end: end, tag: tag))
        }
        return (runs, colors)
    }

    /// Swift class header plus three array references and their payloads.
    static let headerBytes = MemoryLayout<(UInt, UInt, [UInt32], [PackedChunkRun], [Color])>.stride
    var bytes: Int {
        Self.headerBytes
            + starts.count * MemoryLayout<UInt32>.stride
            + runs.count * MemoryLayout<PackedChunkRun>.stride
            + customColors.count * MemoryLayout<Color>.stride
    }

    func highlights(line: Int) -> [SyntaxHighlight] {
        guard line >= 0, line < starts.count - 1 else { return [] }
        let start = starts[line]
        let after = starts[line + 1]
        guard start < after else { return [] }
        let end = after - 1
        guard start < end, !runs.isEmpty else { return [] }
        var lo = 0
        var hi = runs.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if runs[mid].end <= start { lo = mid + 1 } else { hi = mid }
        }
        var result: [SyntaxHighlight] = []
        for run in runs[lo...] {
            if run.start >= end { break }
            let a = max(start, run.start)
            let b = min(end, run.end)
            if a < b {
                result.append(SyntaxHighlight(
                    range: Int(a - start)..<Int(b - start),
                    paint: run.paint(palette: customColors)
                ))
            }
        }
        return result
    }
}

/// Bounded FIFO cache of highlighted diff chunks, capped in both entries and bytes (`diff::state::chunks::ChunkCache`).
///
/// Oldest entries are dropped first when either bound is exceeded, while the newest inserted
/// chunk always stays even if it alone exceeds `maxBytes`.
internal struct ChunkCache: Sendable {
    static let defaultMaxEntries = 512
    static let defaultMaxBytes = 3 << 19
    static let chunkSize: UInt32 = 128

    private var map: [ChunkKey: DiffHighlightChunk] = [:]
    private var order: [ChunkKey] = []
    private var orderHead: Int = 0
    private(set) var bytes: Int = 0
    let maxEntries: Int
    let maxBytes: Int

    init(maxEntries: Int = Self.defaultMaxEntries, maxBytes: Int = Self.defaultMaxBytes) {
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = maxBytes
    }

    var count: Int { map.count }

    func contains(_ key: ChunkKey) -> Bool {
        map[key] != nil
    }

    func get(_ key: ChunkKey) -> DiffHighlightChunk? {
        map[key]
    }

    /// Inserts `chunk`, dropping the oldest entries until both bounds hold again.
    /// The newest chunk always stays, even when it alone exceeds `maxBytes`.
    mutating func insert(_ key: ChunkKey, _ chunk: DiffHighlightChunk) {
        if let old = map.removeValue(forKey: key) {
            bytes = max(0, bytes - old.bytes)
            removeFromOrder(key)
        }
        bytes += chunk.bytes
        map[key] = chunk
        order.append(key)

        while activeOrderCount > 1 && (activeOrderCount > maxEntries || bytes > maxBytes) {
            guard let oldest = popOldest() else { break }
            if let old = map.removeValue(forKey: oldest) {
                bytes = max(0, bytes - old.bytes)
            }
        }
    }

    mutating func clear() {
        map.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
        orderHead = 0
        bytes = 0
    }

    mutating func retain(_ keep: (ChunkKey) -> Bool) {
        guard !map.isEmpty else { return }
        let kept = order[orderHead...].filter(keep)
        guard kept.count != activeOrderCount else { return }
        let old = map
        clear()
        for key in kept {
            if let chunk = old[key] { insert(key, chunk) }
        }
    }

    private var activeOrderCount: Int {
        order.count - orderHead
    }

    private mutating func popOldest() -> ChunkKey? {
        guard orderHead < order.count else { return nil }
        let key = order[orderHead]
        orderHead += 1
        if orderHead > 64 && orderHead * 2 >= order.count {
            order.removeFirst(orderHead)
            orderHead = 0
        }
        return key
    }

    private mutating func removeFromOrder(_ key: ChunkKey) {
        guard orderHead < order.count else { return }
        if orderHead > 0 {
            order.removeFirst(orderHead)
            orderHead = 0
        }
        order.removeAll { $0 == key }
    }
}

/// Thread-safe highlight chunk and hunk-side index cache owned by `DiffState`.
internal final class DiffHighlightCache: @unchecked Sendable {
    private struct HunkSide: Hashable {
        let file: Int
        let hunk: Int
        let side: DiffSide
    }

    private struct FileOrderKey: Hashable {
        let file: Int
        let side: DiffSide
    }

    let version = UUID()
    private let lock = NSLock()
    private var cache = ChunkCache()
    private static let gauge = MemoryGauge.heap("rune.kit.diff")
    private let lease = MemoryLease.empty(gauge: DiffHighlightCache.gauge)
    private var sideRows: [HunkSide: [Int]] = [:]
    private var orderedFlags: [FileOrderKey: Bool] = [:]

    func setLimits(maxEntries: Int, maxBytes: Int) {
        lock.withLock {
            cache = ChunkCache(maxEntries: maxEntries, maxBytes: maxBytes)
            lease.set(0)
        }
    }

    func clear() {
        lock.withLock {
            cache.clear()
            lease.set(0)
            sideRows.removeAll(keepingCapacity: false)
            orderedFlags.removeAll(keepingCapacity: false)
        }
    }

    var count: Int {
        lock.withLock { cache.count }
    }

    var bytes: Int {
        lock.withLock { cache.bytes }
    }

    func retain(_ keep: (ChunkKey) -> Bool) {
        lock.withLock {
            cache.retain(keep)
            lease.set(Int64(clamping: cache.bytes))
        }
    }

    /// Incremental attachment invalidates the changed file only. Preserve all
    /// unrelated chunk objects, while never mutating a sibling value's cache.
    func dropping(_ files: Set<Int>, side: DiffSide? = nil) -> DiffHighlightCache {
        let next = DiffHighlightCache()
        next.cache = lock.withLock { cache }
        next.retain { key in
            !files.contains(Int(clamping: key.file)) || (side != nil && side != key.side)
        }
        return next
    }

    func contains(file: UInt32, side: DiffSide, chunk: UInt32, highlighterId: String) -> Bool {
        let key = ChunkKey(file: file, side: side, chunk: chunk, highlighter: Data(highlighterId.utf8))
        return lock.withLock { cache.contains(key) }
    }

    func cachedChunk(file: UInt32, side: DiffSide, chunk: UInt32, highlighterId: String) -> DiffHighlightChunk? {
        let key = ChunkKey(file: file, side: side, chunk: chunk, highlighter: Data(highlighterId.utf8))
        return lock.withLock { cache.get(key) }
    }

    func sideRowIndices(file: Int, hunkIndex: Int, hunk: DiffHunk, side: DiffSide) -> [Int] {
        let key = HunkSide(file: file, hunk: hunkIndex, side: side)
        return lock.withLock {
            if let existing = sideRows[key] { return existing }
            let positions = hunk.lines.indices.filter { hunk.lines[$0].lineNumber(for: side) != nil }
            sideRows[key] = positions
            return positions
        }
    }

    func hunksOrdered(file: Int, diff: FileDiff, side: DiffSide) -> Bool {
        let key = FileOrderKey(file: file, side: side)
        if let existing = lock.withLock({ orderedFlags[key] }) {
            return existing
        }
        let hunks = diff.hunks
        var ordered = true
        for (idx, h) in hunks.enumerated() {
            let expected = side == .old ? h.oldCount : h.newCount
            let positions = sideRowIndices(file: file, hunkIndex: idx, hunk: h, side: side)
            if positions.count != expected {
                ordered = false
                break
            }
        }
        if ordered && hunks.count >= 2 {
            for idx in 0..<(hunks.count - 1) {
                if hunks[idx].endU64(on: side) > hunks[idx + 1].firstU64(on: side) {
                    ordered = false
                    break
                }
            }
        }
        lock.withLock { orderedFlags[key] = ordered }
        return ordered
    }

    func highlights(
        file: Int,
        diff: FileDiff,
        side: DiffSide,
        line: UInt32,
        language: String?,
        highlighter: SyntaxHighlighter,
        lineLookup: (UInt32) -> String?
    ) -> [SyntaxHighlight] {
        guard line > 0 else { return [] }
        if highlighter.isBuiltin && language.map(Syntax.known) != true { return [] }
        let chunkSize = ChunkCache.chunkSize
        let chunkIndex = (line - 1) / chunkSize
        let key = ChunkKey(
            file: UInt32(truncatingIfNeeded: max(0, file)),
            side: side,
            chunk: chunkIndex,
            highlighter: Data(highlighter.id.utf8)
        )
        let chunk: DiffHighlightChunk
        if let cached = lock.withLock({ cache.get(key) }) {
            chunk = cached
        } else {
            // Highlight outside the lock: a custom highlighter may call back into the app.
            let base = chunkIndex &* chunkSize &+ 1
            var text = ""
            var starts: [UInt32] = []
            starts.reserveCapacity(Int(chunkSize) + 1)
            for i: UInt32 in 0..<chunkSize {
                starts.append(UInt32(clamping: text.utf8.count))
                let (m, overflow) = base.addingReportingOverflow(i)
                if !overflow, let lineText = lineLookup(m) {
                    text += lineText
                }
                text.append("\n")
            }
            starts.append(UInt32(clamping: text.utf8.count))
            let computed = DiffHighlightChunk(
                starts: starts, language: language, text: text, highlighter: highlighter
            )
            chunk = lock.withLock {
                if let cached = cache.get(key) { return cached }
                if computed.provisional { return computed }
                cache.insert(key, computed)
                lease.set(Int64(clamping: cache.bytes))
                return computed
            }
        }
        return chunk.highlights(line: Int((line - 1) % chunkSize))
    }
}
