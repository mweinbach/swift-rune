import Foundation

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

/// Highlights for a 128-line slice of one side of a diff file (`diff::state::layout::Chunk`).
internal final class DiffHighlightChunk: Sendable {
    /// UTF-8 byte offset of each line in the chunk's concatenated text, plus one past the last.
    let starts: [Int]
    let colors: [SyntaxHighlight]

    init(starts: [Int], colors: [SyntaxHighlight]) {
        self.starts = starts
        self.colors = colors
    }

    /// Estimated memory footprint in bytes: object metadata, line offsets, and highlights (`Chunk::bytes`).
    var bytes: Int {
        MemoryLayout<DiffHighlightChunk>.size
            + starts.capacity * MemoryLayout<Int>.stride
            + colors.count * MemoryLayout<SyntaxHighlight>.stride
    }

    /// Extracts line-relative highlight spans for 0-based `line` inside this chunk.
    func highlights(line: Int) -> [SyntaxHighlight] {
        guard line >= 0, line + 1 < starts.count else { return [] }
        let start = starts[line]
        let end = max(start, starts[line + 1] - 1)
        var lo = 0
        var hi = colors.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if colors[mid].range.upperBound <= start { lo = mid + 1 } else { hi = mid }
        }
        var result: [SyntaxHighlight] = []
        for color in colors[lo...] {
            if color.range.lowerBound >= end { break }
            let a = max(start, color.range.lowerBound)
            let b = min(end, color.range.upperBound)
            if a < b {
                result.append(SyntaxHighlight(range: (a - start)..<(b - start), paint: color.paint))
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
    static let defaultMaxBytes = 8 << 20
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
    private var sideRows: [HunkSide: [Int]] = [:]
    private var orderedFlags: [FileOrderKey: Bool] = [:]

    func setLimits(maxEntries: Int, maxBytes: Int) {
        lock.withLock {
            cache = ChunkCache(maxEntries: maxEntries, maxBytes: maxBytes)
        }
    }

    func clear() {
        lock.withLock {
            cache.clear()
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
            var starts: [Int] = []
            starts.reserveCapacity(Int(chunkSize) + 1)
            for i: UInt32 in 0..<chunkSize {
                starts.append(text.utf8.count)
                let (m, overflow) = base.addingReportingOverflow(i)
                if !overflow, let lineText = lineLookup(m) {
                    text += lineText
                }
                text.append("\n")
            }
            starts.append(text.utf8.count)
            let computed = DiffHighlightChunk(
                starts: starts,
                colors: highlighter.highlight(language: language, code: text)
            )
            chunk = lock.withLock {
                if let cached = cache.get(key) { return cached }
                cache.insert(key, computed)
                return computed
            }
        }
        return chunk.highlights(line: Int((line - 1) % chunkSize))
    }
}
