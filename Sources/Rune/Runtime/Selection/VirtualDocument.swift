import Foundation

/// A displayed UTF-8 position in a child of a keyed virtual row.
public struct VirtualDocumentEndpoint: Sendable, Hashable {
    public let rowIndex: Int
    public let rowKey: String
    public let childPath: String
    public let byteOffset: Int

    public init(rowIndex: Int, rowKey: String, childPath: String, byteOffset: Int) {
        self.rowIndex = rowIndex
        self.rowKey = rowKey
        self.childPath = childPath
        self.byteOffset = byteOffset
    }
}

public struct VirtualDocumentCopyRange: Sendable, Hashable {
    public let revision: UInt64
    public let start: VirtualDocumentEndpoint
    public let end: VirtualDocumentEndpoint
    public let backward: Bool
    /// Relative to the provider, or the full list path when no provider is present.
    public let listPath: String
    public var anchor: VirtualDocumentEndpoint { backward ? end : start }
    public var focus: VirtualDocumentEndpoint { backward ? start : end }
}

struct VirtualDocumentCopy: Sendable {
    let revision: UInt64
    let read: @Sendable (VirtualDocumentCopyRange) -> String?
}

extension El {
    /// Copy long selections directly from the document model. Return nil
    /// to use normal selectionCopy and drawn text. Bump revision when row
    /// contents change so a pinned selection cannot copy stale text.
    public func virtualDocumentCopy(_ revision: UInt64,
                                    _ read: @escaping @Sendable (VirtualDocumentCopyRange) -> String?) -> Self {
        var copy = self
        copy.runtimeExtras["rune.virtualDocumentCopy"] = VirtualDocumentCopy(revision: revision, read: read)
        return copy
    }

    public func virtualDocumentCopy(revision: UInt64,
                                    _ read: @escaping @Sendable (VirtualDocumentCopyRange) -> String?) -> Self {
        virtualDocumentCopy(revision, read)
    }

    /// Limit implicit event snapshots to mounted and pinned rows. Explicit
    /// copy and currentTextSelection still collect the full selection.
    public func virtualSelectionSkipEager(_ skip: Bool = true) -> Self {
        guard skip || skipsEagerSelection else { return self }
        var copy = self
        copy.runtimeExtras["rune.skipEagerSelection"] = skip
        return copy
    }

    var documentCopyProvider: VirtualDocumentCopy? {
        runtimeExtra("rune.virtualDocumentCopy") as? VirtualDocumentCopy
    }

    var skipsEagerSelection: Bool {
        runtimeExtra("rune.skipEagerSelection") as? Bool == true
    }
}

/// The range is cheap and immutable. Reading text through Tx and observer
/// copies shares the callback and its answer, including a declined answer.
final class LazyDocumentSelection: @unchecked Sendable {
    let range: VirtualDocumentCopyRange
    let provider: VirtualDocumentCopy?
    let endpoints: [SelectedText]
    let hasMiddle: Bool
    private let lock = NSRecursiveLock()
    private var materialized = false
    private var value: TextSelection?

    init(range: VirtualDocumentCopyRange, provider: VirtualDocumentCopy?, endpoints: [SelectedText], hasMiddle: Bool) {
        self.range = range
        self.provider = provider
        self.endpoints = endpoints
        self.hasMiddle = hasMiddle
    }

    func explicitRead() -> TextSelection? {
        guard let text = provider?.read(range) else { return nil }
        return TextSelection(texts: endpoints, text: text, backward: range.backward)
    }

    func read() -> TextSelection? {
        guard provider != nil else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if !materialized {
            materialized = true
            value = explicitRead()
            if value == nil {
                let text = endpoints.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
                if !text.isEmpty {
                    value = TextSelection(texts: endpoints, text: text, backward: range.backward, truncated: hasMiddle)
                }
            }
        }
        return value
    }
}

struct SelectionSnapshot: Sendable {
    var text: TextSelection?
    var document: LazyDocumentSelection?
    var skipEager = false
}

extension Runtime {
    func documentProvider(at listIndex: Int) -> (base: String, provider: VirtualDocumentCopy)? {
        var index: Int? = listIndex
        while let i = index, flatNodes.indices.contains(i) {
            if let provider = flatNodes[i].el.documentCopyProvider { return (flatNodes[i].path, provider) }
            index = flatNodes[i].parentIndex
        }
        return nil
    }

    private func documentPiece(_ end: SelectionEndRef, _ range: Range<Int>) -> SelectedText? {
        guard !range.isEmpty else { return nil }
        if let mounted = end.mountedIdx { return mountedPiece(mounted, range, base: nil) }
        if let text = offscreenText(of: end) { return offscreenPiece(text, range, base: nil) }
        return nil
    }

    private func hasIntermediateDocumentText(_ first: SelectionEndRef, _ last: SelectionEndRef,
                                              list: String, start: Int, end: Int) -> Bool {
        if start + 1 < end { return true }
        guard let group = first.groupPath, let src = virtualSelectionSources[list] else { return false }
        let lo = selectionTreeOrder(of: first), hi = selectionTreeOrder(of: last)
        for row in start...end {
            if src.mounted.contains(row) {
                guard let host = liveNode(group) else { continue }
                for i in browseRowTexts(host, list: list, row: row) {
                    let order = selectionTreeOrder(mountedIdx: i)
                    if lo < order && order < hi && selectableNodeText(flatNodes[i])?.isEmpty == false { return true }
                }
            } else if let listIndex = currentNodeIndex(list) {
                for t in offscreenRowSelectables(listPath: list, src: src, row: row)
                    where t.group == group && !t.text.isEmpty {
                    let order = VirtualTreeOrder(slot: listIndex * 2 + 1, row: row, sub: t.orderInRow)
                    if lo < order && order < hi { return true }
                }
            }
        }
        return false
    }

    func documentSelection(pieces: Bool) -> LazyDocumentSelection? {
        if let (a, b) = activeHostEndpoints() { return hostDocumentSelection(a, b, pieces: pieces) }
        guard !virtualSelectionSources.isEmpty, let active = selectionState.coordinator.phase.selection,
              let anchor = selectionHolderEnd(), let focus = focusHolderEnd(anchor) else { return nil }
        let same = anchor.path == focus.path
        if same && active.anchor == active.focus { return nil }
        let backward = same ? active.focus < active.anchor : selectionTreeOrder(of: focus) < selectionTreeOrder(of: anchor)
        let first = backward ? focus : anchor
        let last = backward ? anchor : focus
        let lo = min(first.text.utf8.count, backward ? active.focus : active.anchor)
        let hi = min(last.text.utf8.count, backward ? active.anchor : active.focus)
        guard let a = virtualEnd(forPath: first.path, offset: lo),
              let b = virtualEnd(forPath: last.path, offset: hi), a.listPath == b.listPath,
              let list = liveNode(a.listPath) else { return nil }
        var owner = documentProvider(at: list)
        // A nearer ordinary copy handler in a single row owns both ends.
        if owner != nil, var i = first.mountedIdx, last.mountedIdx != nil {
            while i != list {
                let node = flatNodes[i]
                if node.el.hasSelectionCopyHandler && (last.path == node.path || last.path.hasPrefix(node.path + "/")) {
                    owner = nil
                    break
                }
                guard let parent = node.parentIndex else { break }
                i = parent
            }
        }
        // Runtime paths prefix authored keys with @. Document paths expose
        // child names, as supplied to the model, without this storage marker.
        func relativeName(_ path: String) -> String {
            path.split(separator: "/").map { part in
                part.first == "@" ? String(part.dropFirst()) : String(part)
            }.joined(separator: "/")
        }
        func endpoint(_ pinned: VirtualEnd) -> VirtualDocumentEndpoint {
            let key = VirtualRowKeyEncoding.authoredKey(pinned.rowKey) ?? pinned.rowKey
            return .init(rowIndex: pinned.rowIndex, rowKey: key, childPath: relativeName(pinned.relPath), byteOffset: pinned.offset)
        }
        let range = VirtualDocumentCopyRange(revision: owner?.provider.revision ?? 0,
            start: endpoint(a), end: endpoint(b), backward: backward,
            listPath: owner.map { relativeName(pathRelative(a.listPath, to: $0.base)) } ?? a.listPath)
        var ends: [SelectedText] = []
        var middle = false
        if pieces && owner != nil {
            if same {
                if let piece = documentPiece(first, lo..<hi) { ends.append(piece) }
            } else {
                if let piece = documentPiece(first, lo..<first.text.utf8.count) { ends.append(piece) }
                if let piece = documentPiece(last, 0..<hi) { ends.append(piece) }
                middle = hasIntermediateDocumentText(first, last, list: a.listPath, start: a.rowIndex, end: b.rowIndex)
            }
        }
        return LazyDocumentSelection(range: range, provider: owner?.provider, endpoints: ends, hasMiddle: middle)
    }

    public func virtualDocumentSelection() -> VirtualDocumentCopyRange? {
        documentSelection(pieces: false)?.range
    }

    func skipsEagerVirtualSelection() -> Bool {
        if selectionState.coordinator.phase.selection?.hostOwned == true { return selectionSpansUnmounted() }
        guard !virtualSelectionSources.isEmpty, selectionSpansUnmounted(),
              let anchor = selectionHolderEnd(), let focus = focusHolderEnd(anchor) else { return false }
        let a = selectionTreeOrder(of: anchor), b = selectionTreeOrder(of: focus)
        let start = min(a, b), end = max(a, b)
        for (list, source) in virtualSelectionSources {
            guard let i = currentNodeIndex(list), flatNodes[i].el.skipsEagerSelection,
                  !source.keys.isEmpty, source.mounted.count != source.keys.count else { continue }
            let slot = i * 2 + 1
            if start.slot <= slot && end.slot >= slot { return true }
        }
        return false
    }

    func handlerSelectionSnapshot() -> SelectionSnapshot? {
        selectionState.coordinator.selectionSnapshot(commit: viewCommitCount, focusedPath: focusedPath) {
            let document = documentSelection(pieces: true)
            if document?.provider != nil { return SelectionSnapshot(document: document) }
            let skip = skipsEagerVirtualSelection()
            let selection = skip ? collectVirtualSelection(base: nil, mountedOnly: true) : currentTextSelection()
            if selection == nil && document == nil { return nil }
            return SelectionSnapshot(text: selection, document: document, skipEager: skip)
        }
    }
}
