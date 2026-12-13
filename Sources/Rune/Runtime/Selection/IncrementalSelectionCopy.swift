import Foundation

/// A resumable clipboard read. Copying the job preserves a checkpoint, sharing
/// the collected bytes until either copy advances. The runtime retains no job.
public struct SelectionCopyJob {
    fileprivate var storage: CopyJobStorage?

    fileprivate init(_ state: CopyJobState) {
        storage = CopyJobStorage(state)
    }

    fileprivate mutating func uniqueStorage() -> CopyJobStorage? {
        if !isKnownUniquelyReferenced(&storage), let old = storage {
            storage = CopyJobStorage(old.state)
        }
        return storage
    }

    public func withMaxUnbuiltRows(_ limit: Int) -> Self {
        var copy = self
        copy.uniqueStorage()?.state.buffer.maxRows = max(0, limit)
        return copy
    }

    public func withMaxBytes(_ limit: Int) -> Self {
        var copy = self
        copy.uniqueStorage()?.state.buffer.maxBytes = max(0, limit)
        return copy
    }

    public func progress() -> SelectionCopyProgress { storage?.state.progress ?? .init() }
}

private final class CopyJobStorage {
    var state: CopyJobState
    init(_ state: CopyJobState) { self.state = state }
}

private struct CopyWindow {
    let list: String
    let group: String?
    let keys: ArraySlice<String>
    let startsInList: Bool
    let endsInList: Bool
    var firstRow: Int
    var commit: Int
    var nextRow = 0
}

private struct CopyPoint: Equatable {
    let path: String
    let byte: Int
}

private struct CopyJobState {
    var start: CopyPoint
    var end: CopyPoint
    var host: Bool
    var documentRevision: UInt64?
    var window: CopyWindow?
    var buffer: SelectionCopyBuffer
    var checkedProvider = false

    var progress: SelectionCopyProgress {
        guard let window else { return SelectionCopyProgress() }
        return SelectionCopyProgress(rowsProcessed: window.nextRow, totalRows: window.keys.count,
            unbuiltRowsBuilt: buffer.unbuiltRows, bytesCollected: buffer.out.byteCount)
    }
}

extension Runtime {
    /// Captures addresses and key storage only. The app is never asked for a
    /// document payload or additional unbuilt rows until the first positive step.
    public func beginSelectionCopy() -> SelectionCopyJob? {
        guard let selection = selectionState.coordinator.phase.selection, hasNonemptySelection() else { return nil }
        var window: CopyWindow?
        var providerRevision: UInt64?
        var backward = virtualSelectionBackward()
        if let (anchor, focus) = activeHostEndpoints() {
            guard let (a, b) = resolveHostPair(anchor, focus), let source = virtualSelectionSources[anchor.listPath] else { return nil }
            let order = compareVirtualEndpoints(anchor, focus)
            guard !order.isMissing, order.ready() != .orderedSame else { return nil }
            if a.pin.rowIndex == b.pin.rowIndex { backward = false }
            let first = min(a.pin.rowIndex, b.pin.rowIndex), last = max(a.pin.rowIndex, b.pin.rowIndex)
            window = CopyWindow(list: anchor.listPath, group: selectionGroupPath(atOrAbove: a.list),
                keys: source.keys[first...last], startsInList: true, endsInList: true,
                firstRow: first, commit: viewCommitCount)
            providerRevision = documentProvider(at: a.list)?.provider.revision
        } else {
            guard let h = selectionHolderEnd(), let f = focusHolderEnd(h) else { return nil }
            let (first, last) = backward ? (f, h) : (h, f)
            let a = virtualEnd(forPath: first.path, offset: 0)
            let b = virtualEnd(forPath: last.path, offset: 0)
            if let list = a?.listPath, b?.listPath == list, let i = liveNode(list) {
                providerRevision = documentProvider(at: i)?.provider.revision
            }
            if let span = crossRowVirtualSpan(first, last), let src = virtualSelectionSources[span.listPath],
               let group = first.groupPath, span.r0 <= span.r1, src.keys.indices.contains(span.r1) {
                window = CopyWindow(list: span.listPath, group: group, keys: src.keys[span.r0...span.r1],
                    startsInList: a?.listPath == span.listPath, endsInList: b?.listPath == span.listPath,
                    firstRow: span.r0, commit: viewCommitCount)
            }
        }
        let a = CopyPoint(path: selection.path, byte: selection.anchor)
        let b = CopyPoint(path: selection.far?.path ?? selection.path, byte: selection.focus)
        return SelectionCopyJob(CopyJobState(start: backward ? b : a, end: backward ? a : b,
            host: selection.hostOwned, documentRevision: providerRevision, window: window,
            buffer: SelectionCopyBuffer(backward: backward)))
    }

    /// A zero budget is a validation-only probe. Completed and invalidated
    /// jobs relinquish the buffered rows, and subsequent steps report finished.
    public func stepSelectionCopy(_ job: inout SelectionCopyJob, budget: SelectionCopyBudget = .init()) -> SelectionCopyStep {
        guard let storage = job.uniqueStorage() else { return .invalidated(.finished) }
        let step = advanceSelectionCopy(&storage.state, budget: budget)
        if case .pending = step { return step }
        job.storage = nil
        return step
    }

    public func stepSelectionCopy(_ job: inout SelectionCopyJob, _ budget: SelectionCopyBudget) -> SelectionCopyStep {
        stepSelectionCopy(&job, budget: budget)
    }

    private func validateCopyWindow(_ window: inout CopyWindow, revision: UInt64?) -> Bool {
        guard let src = virtualSelectionSources[window.list] else { return false }
        if window.commit == viewCommitCount { return window.firstRow + window.keys.count <= src.keys.count }
        guard let firstKey = window.keys.first, let row = src.places.index(of: firstKey),
              window.keys.count <= src.keys.count - row,
              window.startsInList || row == 0,
              window.endsInList || row + window.keys.count == src.keys.count,
              let list = virtualListAllowed(window.list), isSelectionEnabledInSubtree(at: list) else { return false }
        // Rechecking an unchanged slice is constant time when the key table
        // is shared. A new table must match the entire interval, including
        // middle rows. Prepending or removing rows outside it is harmless.
        let current = src.keys[row..<(row + window.keys.count)]
        let shared = current.withUnsafeBufferPointer { a in
            window.keys.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
        }
        guard shared || current.elementsEqual(window.keys) else { return false }
        if let group = window.group, liveNode(group) == nil { return false }
        if window.startsInList && window.endsInList, documentProvider(at: list)?.provider.revision != revision {
            return false
        }
        window.firstRow = row
        window.commit = viewCommitCount
        return true
    }

    private func advanceSelectionCopy(_ job: inout CopyJobState, budget: SelectionCopyBudget) -> SelectionCopyStep {
        if var w = job.window {
            guard validateCopyWindow(&w, revision: job.documentRevision) else { return .invalidated(.virtualKeysChanged) }
            job.window = w
        }
        guard let selection = selectionState.coordinator.phase.selection,
              !job.host || selection.hostOwned else { return .invalidated(.selectionCleared) }
        let a = CopyPoint(path: selection.path, byte: selection.anchor)
        let b = CopyPoint(path: selection.far?.path ?? selection.path, byte: selection.focus)
        if a == b { return .invalidated(.selectionCleared) }
        if job.host {
            let reversed = job.buffer.backward
            if (reversed ? b : a) != job.start || (reversed ? a : b) != job.end {
                return .invalidated(.endpointsMoved)
            }
        } else {
            guard let h = selectionHolderEnd(), focusHolderEnd(h) != nil else { return .invalidated(.selectionCleared) }
            let reversed = virtualSelectionBackward()
            guard (reversed ? b : a) == job.start, (reversed ? a : b) == job.end else {
                return .invalidated(.endpointsMoved)
            }
            job.buffer.backward = reversed
            if job.window == nil, let x = virtualEnd(forPath: job.start.path, offset: 0),
               virtualEnd(forPath: job.end.path, offset: 0)?.listPath == x.listPath, let list = liveNode(x.listPath),
               documentProvider(at: list)?.provider.revision != job.documentRevision {
                return .invalidated(.virtualKeysChanged)
            }
        }
        if budget.maxRows <= 0 || budget.maxBytes <= 0 { return .pending(job.progress) }
        if !job.checkedProvider {
            job.checkedProvider = true
            if let document = documentSelection(pieces: !job.host), let answer = document.explicitRead() {
                return .complete(SelectionCopyResult(text: answer.text, html: nil, selection: answer,
                    rowLimitReached: false, byteLimitReached: false))
            }
        }
        if var w = job.window {
            guard let source = virtualSelectionSources[w.list], let list = virtualListAllowed(w.list) else {
                return .invalidated(.virtualKeysChanged)
            }
            if w.nextRow == 0 && !w.startsInList {
                guard let first = liveNode(job.start.path), first < list else { return .invalidated(.endpointsMoved) }
                appendMountedInterval(first..<list, first: job.start, last: job.end, group: w.group, into: &job.buffer)
            }
            let consumed = w.nextRow, initial = job.buffer.out.byteCount
            let pinA = w.startsInList ? virtualEnd(forPath: job.start.path, offset: job.start.byte) : nil
            let pinB = w.endsInList ? virtualEnd(forPath: job.end.path, offset: job.end.byte) : nil
            if w.startsInList && pinA == nil || w.endsInList && pinB == nil { return .invalidated(.endpointsMoved) }
            while w.nextRow < w.keys.count && !job.buffer.capped {
                if w.nextRow > consumed, w.nextRow - consumed >= budget.maxRows
                    || job.buffer.out.byteCount - initial >= budget.maxBytes {
                    job.window = w
                    return .pending(job.progress)
                }
                let row = w.firstRow + w.nextRow
                guard appendSelectionCopyRow(list: list, src: source, group: w.group, row: row,
                    start: w.nextRow == 0 ? pinA : nil, end: w.nextRow == w.keys.count - 1 ? pinB : nil,
                    base: nil, host: job.host, into: &job.buffer) else { return .invalidated(.endpointsMoved) }
                w.nextRow += 1
            }
            if !w.endsInList && !job.buffer.capped {
                guard let last = liveNode(job.end.path), last > list else { return .invalidated(.endpointsMoved) }
                var after = list + 1
                let prefix = w.list + "/"
                while after < last, flatNodes[after].path.hasPrefix(prefix) { after += 1 }
                appendMountedInterval(after..<(last + 1), first: job.start, last: job.end, group: w.group, into: &job.buffer)
            }
            job.window = w
        } else if let first = liveNode(job.start.path), let last = liveNode(job.end.path), first <= last {
            appendMountedInterval(first..<(last + 1), first: job.start, last: job.end,
                group: selectionGroupPath(ofMounted: first), into: &job.buffer)
        } else if let x = virtualEnd(forPath: job.start.path, offset: job.start.byte),
                  let y = virtualEnd(forPath: job.end.path, offset: job.end.byte), x.rowIndex == y.rowIndex,
                  let src = virtualSelectionSources[x.listPath], let i = liveNode(x.listPath) {
            guard appendSelectionCopyRow(list: i, src: src, group: selectionGroupPath(atOrAbove: i),
                row: x.rowIndex, start: x, end: y, base: nil, host: false, into: &job.buffer) else {
                return .invalidated(.endpointsMoved)
            }
        } else { return .invalidated(.selectionCleared) }
        return finishSelectionCopy(job)
    }

    private func appendMountedInterval(_ indices: Range<Int>, first: CopyPoint, last: CopyPoint,
                                       group: String?, into buffer: inout SelectionCopyBuffer) {
        for i in indices {
            let node = flatNodes[i]
            if let group, selectionGroupPath(ofMounted: i) != group { continue }
            guard selectableLive(i), let text = selectableNodeText(node) else { continue }
            let lo = node.path == first.path ? first.byte : 0
            let hi = node.path == last.path ? last.byte : text.utf8.count
            if lo < hi && hi <= text.utf8.count { appendMountedSelectionPiece(i, range: lo..<hi, base: nil, into: &buffer) }
            if buffer.capped { break }
        }
    }

    private func finishSelectionCopy(_ job: CopyJobState) -> SelectionCopyStep {
        var selection = job.buffer.selection()
        guard !selection.text.isEmpty || selection.truncated() else { return .invalidated(.selectionCleared) }
        var text = selection.text
        var html: String?
        let anchor = liveNode(job.start.path) ?? nearestVirtualList(forPath: job.start.path).flatMap { liveNode($0.listPath) }
        let focus = liveNode(job.end.path) ?? nearestVirtualList(forPath: job.end.path).flatMap { liveNode($0.listPath) }
        if let anchor, let focus, let i = selectionCopyOwner(anchor, focus) {
            let provider = flatNodes[i]
            if job.window == nil, anchor != focus, !selectionSpansUnmounted() {
                let group = selectionGroupPath(ofMounted: anchor)
                let ranges = computeActiveSelectionRangesByPath()
                var pieces: [SelectedText] = []
                var j = i
                while j < flatNodes.count, j == i || flatNodes[j].path.hasPrefix(provider.path + "/") {
                    if selectableLive(j), selectionGroupPath(ofMounted: j) == group {
                        pieces.append(mountedPiece(j, ranges[flatNodes[j].path] ?? 0..<0, base: provider.path))
                    }
                    j += 1
                }
                selection.texts = pieces
            } else {
                for k in selection.texts.indices {
                    selection.texts[k].path = pathRelative(selection.texts[k].path, to: provider.path)
                }
            }
            if let answer = provider.el.invokeSelectionCopy(selection) {
                text = answer
                html = provider.el.hasSelectionCopyHtmlHandler ? provider.el.invokeSelectionCopyHtml(selection) : copySelectionHTML()
            } else { html = copySelectionHTML() }
        } else { html = copySelectionHTML() }
        return .complete(SelectionCopyResult(text: text, html: html, selection: selection,
            rowLimitReached: job.buffer.rowLimit, byteLimitReached: job.buffer.byteLimit))
    }
}
