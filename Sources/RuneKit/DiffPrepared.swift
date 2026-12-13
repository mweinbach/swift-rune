/// Immutable file snapshot. Retaining a handle allows a second pane to adopt
/// the same documents without allocating new arrays of hunks or line text.
public final class SharedFileDiffs: RandomAccessCollection, Sendable, Equatable {
    public let files: [FileDiff]
    public init(_ files: [FileDiff]) { self.files = files }
    public var startIndex: Int { files.startIndex }
    public var endIndex: Int { files.endIndex }
    public subscript(_ i: Int) -> FileDiff { files[i] }
    public static func == (lhs: SharedFileDiffs, rhs: SharedFileDiffs) -> Bool {
        lhs === rhs || lhs.files == rhs.files
    }
}

public enum DiffRowKind: Sendable, Hashable {
    case fileHeader, fileNote, gap(Int), line
}

public struct DiffRowMeta: Sendable, Hashable {
    public var index: Int
    public var file: Int
    public var kind: DiffRowKind
    public var oldLine: UInt32?
    public var newLine: UInt32?

    public init(index: Int, file: Int, kind: DiffRowKind, oldLine: UInt32? = nil, newLine: UInt32? = nil) {
        self.index = index
        self.file = file
        self.kind = kind
        self.oldLine = oldLine
        self.newLine = newLine
    }
}

/// Builds the same row index used by the virtualized view synchronously on
/// the caller's thread. A worker can hand the value to the UI in one move.
public struct PreparedDiff: Sendable {
    fileprivate var state: DiffState

    public init(_ files: [FileDiff], mode: DiffMode = .unified, wrap: Bool = false, only: Int? = nil) {
        state = DiffState(files: files, mode: mode, wrap: wrap)
        state.showOnly(only)
        prepareIndex()
    }

    public init(files: [FileDiff], mode: DiffMode = .unified, wrap: Bool = false, only: Int? = nil) {
        self.init(files, mode: mode, wrap: wrap, only: only)
    }

    private mutating func prepareIndex() {
        _ = state.rowIndex
        state.rev = 1
    }

    public var files: [FileDiff] { state.files }
    public consuming func intoFiles() -> [FileDiff] { state.files }

    public mutating func stripSources() {
        state.stripPreparedSources()
    }

    @discardableResult
    public mutating func attachFileText(file: Int, text: String) -> Bool {
        guard state.attachFileText(file: file, text: text) else { return false }
        prepareIndex()
        return true
    }

    public consuming func withAttachedTexts(_ texts: [(Int, String)]) -> Self {
        if state.attachFileTexts(texts) > 0 { prepareIndex() }
        return self
    }

    public consuming func intoState() -> DiffState { state }

    public consuming func intoStateReusing(_ shared: SharedFileDiffs?) -> (state: DiffState, discarded: [FileDiff]?) {
        guard let shared, !shared.isEmpty, shared.files == files else { return (state, nil) }
        let duplicate = files
        state.sharedStorage = shared
        return (state, duplicate)
    }
}

extension DiffState {
    public init(prepared: PreparedDiff) {
        self.init(files: [])
        self = prepared.state
    }
    public static func fromPrepared(_ prepared: PreparedDiff) -> Self { prepared.state }

    public var sharedFiles: SharedFileDiffs { sharedStorage }
    /// Identity for cache keys while the document snapshot is retained.
    public var filesPtr: UInt { UInt(bitPattern: ObjectIdentifier(sharedStorage)) }
    public var keysRev: UInt64 { rowIndex.keysRevision }
    public var rowCount: Int { rowIndex.entries.count }

    public func soleSide(file: Int = 0) -> DiffSide? {
        guard files.indices.contains(file) else { return nil }
        return preparedSides[file] ?? files[file].soleSide
    }

    public mutating func setSharedFiles(_ shared: SharedFileDiffs) {
        setFiles(shared.files)
        sharedStorage = shared
    }

    public mutating func takeFiles() -> [FileDiff] {
        let old = files
        setFiles([])
        return old
    }

    public consuming func intoFiles() -> [FileDiff]? {
        isKnownUniquelyReferenced(&sharedStorage) && !files.isEmpty ? files : nil
    }

    /// Move the large caches and singly-owned hunks to a worker for release.
    /// Shared panes keep their document independently.
    public consuming func intoSendDrop() -> some Sendable {
        if !isKnownUniquelyReferenced(&sharedStorage) {
            sharedStorage = SharedFileDiffs([])
        }
        return self
    }

    @discardableResult
    public mutating func adoptPrepared(_ prepared: PreparedDiff) -> [FileDiff]? {
        adoptPreparedReusing(prepared, shared: nil)
    }

    /// The optional array is the old or redundant storage now available for
    /// off-thread release. A snapshot still owned by a peer stays with it.
    @discardableResult
    public mutating func adoptPreparedReusing(_ prepared: PreparedDiff, shared: SharedFileDiffs?) -> [FileDiff]? {
        let next = prepared.state
        let oldUnique = isKnownUniquelyReferenced(&sharedStorage)
        var discarded: [FileDiff]?
        let chosen: SharedFileDiffs
        if let shared, !shared.isEmpty, shared.files == next.files {
            chosen = shared
            discarded = next.files
        } else if !files.isEmpty, files == next.files {
            chosen = sharedStorage
            discarded = next.files
        } else {
            chosen = next.sharedStorage
        }
        if chosen !== sharedStorage, oldUnique, !files.isEmpty {
            if discarded == nil { discarded = files } else { discarded?.append(contentsOf: files) }
        }
        applyPrepared(next, using: chosen)
        return discarded
    }

    public mutating func showOnly(_ file: Int?) {
        let target = file.flatMap { files.indices.contains($0) ? $0 : nil }
        guard only != target else { return }
        only = target
        storedCursor = nil
        setSelection(nil)
        visibleFile = target ?? 0
        stickyFile = nil
        firstVisibleRow = nil
        notifiedVisibleFile = nil
        visibleRows = 0..<0
        invalidateRows()
    }

    public func rowMeta(_ index: Int) -> DiffRowMeta? {
        let layout = rowIndex
        guard layout.entries.indices.contains(index) else { return nil }
        let entry = layout.entries[index]
        var meta = DiffRowMeta(index: index, file: entry.file, kind: .fileNote)
        switch entry.kind {
        case .header: meta.kind = .fileHeader
        case .binary, .empty: break
        case .line(let local):
            let row = layout.sections[entry.file].rows[local]
            switch row {
            case .gap(let gap): meta.kind = .gap(gap.index)
            case .annotation, .splitAnnotations: break
            case .splitOnly, .splitPair, .unified:
                meta.kind = .line
                meta.oldLine = row.line(on: .old)?.oldLine
                meta.newLine = row.line(on: .new)?.newLine
            }
        }
        return meta
    }

    public func lineText(file: Int = 0, at: DiffLineRef) -> String? {
        sideLine(file: file, side: at.side, line: at.line)
    }

    /// A per-section dictionary gives exact lookup even for non-monotonic
    /// hunk sequences and intentionally resolves duplicate positions last.
    public func rowOfLine(file: Int = 0, side: DiffSide, line: UInt32) -> Int? {
        let index = rowIndex
        guard index.sections.indices.contains(file), line > 0 else { return nil }
        let section = index.sections[file]
        guard let local = section.lineIndex[DiffLineRef(side: side, line: line)] else { return nil }
        return section.first + 1 + local
    }

    public func isFileMonotonic(_ file: Int) -> Bool {
        guard files.indices.contains(file) else { return false }
        let gaps = baseGaps(file: file)
        var old: UInt64 = 1
        var new: UInt64 = 1
        for (index, hunk) in files[file].hunks.enumerated() {
            let firstOld = hunk.firstU64(on: .old)
            let firstNew = hunk.firstU64(on: .new)
            let gap = gaps[index]
            guard firstOld >= old, firstNew >= new, firstOld - old == firstNew - new,
                  UInt64(gap.old) == old, UInt64(gap.new) == new,
                  gap.len.map(UInt64.init) == firstOld - old else { return false }
            old = firstOld
            new = firstNew
            for (position, line) in hunk.lines.enumerated() {
                if let number = line.oldLine {
                    guard UInt64(number) == old else { return false }
                    old += 1
                }
                if let number = line.newLine {
                    guard UInt64(number) == new else { return false }
                    new += 1
                }
                if let pair = line.pair, line.kind != .context {
                    guard hunk.lines.indices.contains(pair), hunk.lines[pair].pair == position,
                          hunk.lines[pair].kind == (line.kind == .addition ? .deletion : .addition) else { return false }
                }
            }
            guard old <= UInt32.max, new <= UInt32.max,
                  old == hunk.endU64(on: .old), new == hunk.endU64(on: .new) else { return false }
        }
        return true
    }

    public mutating func setAnnotations(_ notes: [DiffAnnotation]) {
        if annotations != notes { annotations = notes }
    }
}
