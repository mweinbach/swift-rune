/// A nonblocking provider may return partial runs while its worker computes
/// the final result. Versions change independently for each side of each line.
public struct ProvidedHighlights: Sendable, Equatable {
    public var runs: [SyntaxHighlight]
    public var pending: Bool

    public init(runs: [SyntaxHighlight] = [], pending: Bool = false) {
        self.runs = runs
        self.pending = pending
    }
}

public protocol DiffHighlightProvider: Sendable {
    func lineVersion(file: Int, at: DiffLineRef) -> UInt64
    func lineHighlights(file: Int, at: DiffLineRef, text: String) -> ProvidedHighlights
}

struct DiffHighlightVersions: Equatable {
    var old: UInt64 = 0
    var new: UInt64 = 0
}

extension DiffState {
    public mutating func setHighlightProvider(_ provider: any DiffHighlightProvider) {
        highlightProvider = provider
        highlightCache = DiffHighlightCache()
        invalidateHighlights()
    }

    public mutating func clearHighlightProvider() {
        guard highlightProvider != nil else { return }
        highlightProvider = nil
        highlightCache = DiffHighlightCache()
        invalidateHighlights()
    }

    /// Notify the view that a provider has new results. Memoized rows are
    /// rebuilt only when one of their own versions changed.
    public mutating func invalidateHighlights() {
        rev &+= 1
        highlighterRevision &+= 1
    }

    public func lineHighlights(file: Int = 0, at: DiffLineRef, text: String) -> ProvidedHighlights {
        providedHighlights(file: file, at: at, text: text)
    }

    public func providedHighlights(file: Int = 0, at: DiffLineRef, text: String) -> ProvidedHighlights {
        guard files.indices.contains(file), at.line > 0 else { return ProvidedHighlights() }
        if let highlightProvider { return highlightProvider.lineHighlights(file: file, at: at, text: text) }
        return ProvidedHighlights(runs: highlightsFor(file: file, side: at.side, line: at.line, text: text))
    }

    func lineVersions(file: Int, row: DiffRow) -> DiffHighlightVersions {
        guard let highlightProvider else { return DiffHighlightVersions() }
        func version(_ side: DiffSide) -> UInt64 {
            guard let n = row.line(on: side)?.lineNumber(for: side), n > 0 else { return 0 }
            return highlightProvider.lineVersion(file: file, at: DiffLineRef(side: side, line: n))
        }
        return DiffHighlightVersions(old: version(.old), new: version(.new))
    }

    /// Drop all syntax storage except the visible chunks and one neighbor
    /// on either side. Byte accounting and insertion order remain consistent.
    public func trimChunksToVisible() {
        clearAltLayout()
        guard !visibleRows.isEmpty else { return }
        let layout = rowIndex
        let visible = visibleEntries(in: layout)
        guard !visible.isEmpty else { return }
        var keep = Set<ChunkKey>()
        func add(file: Int, side: DiffSide, line: UInt32?) {
            guard let line, line > 0 else { return }
            let chunk = (line - 1) / ChunkCache.chunkSize
            for index in (chunk == 0 ? 0 : chunk - 1)...(chunk + 1) {
                keep.insert(ChunkKey(file: UInt32(clamping: file), side: side, chunk: index))
            }
        }
        for entry in visible {
            guard let row = layout.codeRow(for: entry) else { continue }
            add(file: entry.file, side: .old, line: row.line(on: .old)?.oldLine)
            add(file: entry.file, side: .new, line: row.line(on: .new)?.newLine)
        }
        highlightCache.retain { keep.contains(ChunkKey(file: $0.file, side: $0.side, chunk: $0.chunk)) }
    }

    public func rest() {
        clearAltLayout()
        highlightCache.retain { _ in false }
    }
}
