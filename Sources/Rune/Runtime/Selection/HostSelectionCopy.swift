import Foundation

/// Plain-text collection shared between synchronous host reads and the
/// incremental copy job. Only the job owns the output, never an app closure
/// or an offscreen row after that row has been consumed.
struct SelectionCopyBuffer {
    var texts: [SelectedText] = []
    var out = CopyJoin.Builder()
    var backward: Bool
    var unbuiltRows = 0
    var maxRows = VirtualCopyLimits.maxRows
    var maxBytes = VirtualCopyLimits.maxBytes
    var rowLimit = false
    var byteLimit = false
    var previousMounted: String?

    var capped: Bool { rowLimit || byteLimit }

    func selection(skipped: Bool = false) -> TextSelection {
        TextSelection(texts: texts, text: out.finish(), backward: backward, truncated: capped || skipped)
    }
}

private enum CopyRowSource {
    case mounted(Int)
    case offscreen(OffscreenSelectable)
}

extension Runtime {
    func selectionCopyOwner(_ first: Int, _ last: Int) -> Int? {
        guard flatNodes.indices.contains(first), flatNodes.indices.contains(last) else { return nil }
        var i: Int? = first
        let path = flatNodes[last].path
        while let owner = i {
            let node = flatNodes[owner]
            if selectionAllowed(owner), node.el.hasSelectionCopyHandler,
               owner == last || path.hasPrefix(node.path + "/") { return owner }
            i = node.parentIndex
        }
        return nil
    }

    func hostDocumentSelection(_ anchor: VirtualSelectionEndpoint, _ focus: VirtualSelectionEndpoint,
                               pieces: Bool) -> LazyDocumentSelection? {
        guard let (a, b) = resolveHostPair(anchor, focus),
              let order = compareVirtualEndpoints(anchor, focus).ready(), order != .orderedSame else { return nil }
        let backward = order == .orderedDescending
        let (first, last) = backward ? (b, a) : (a, b)
        let list = first.list
        var owner = documentProvider(at: list)
        if let x = first.mounted, let y = last.mounted, let provider = selectionCopyOwner(x, y), provider > list {
            owner = nil
        }
        let start = VirtualSelectionEndpoint(first.pin, offset: first.pin.offset).toDocumentEndpoint(first.pin.rowIndex)
        let end = VirtualSelectionEndpoint(last.pin, offset: last.pin.offset).toDocumentEndpoint(last.pin.rowIndex)
        let path = owner.map { VirtualSelectionEndpoint.relativePath(pathRelative(first.pin.listPath, to: $0.base)) }
        let range = VirtualDocumentCopyRange(revision: owner?.provider.revision ?? 0, start: start, end: end,
            backward: backward, listPath: path ?? first.pin.listPath)
        var ends: [SelectedText] = []
        var middle = first.mounted == nil || last.mounted == nil
        if pieces && owner != nil {
            if let x = first.mounted, x == last.mounted {
                ends.append(mountedPiece(x, start.byteOffset..<end.byteOffset, base: nil))
            } else {
                if let x = first.mounted, start.byteOffset < first.content.utf8.count {
                    ends.append(mountedPiece(x, start.byteOffset..<first.content.utf8.count, base: nil))
                }
                if let y = last.mounted, end.byteOffset > 0 { ends.append(mountedPiece(y, 0..<end.byteOffset, base: nil)) }
                if !middle {
                    middle = end.rowIndex > start.rowIndex + 1
                        || hostMountedRanges(backward ? focus : anchor, backward ? anchor : focus).count > ends.count
                }
            }
        }
        return LazyDocumentSelection(range: range, provider: owner?.provider, endpoints: ends, hasMiddle: middle)
    }

    /// Reads an arbitrary pair without altering the active selection or focus.
    public func virtualSelectionText(_ anchor: VirtualSelectionEndpoint, _ focus: VirtualSelectionEndpoint) -> String? {
        if let document = hostDocumentSelection(anchor, focus, pieces: false),
           let text = document.provider?.read(document.range) { return text }
        return collectHostSelection(anchor, focus, base: nil)?.text
    }

    func collectHostSelection(_ anchor: VirtualSelectionEndpoint, _ focus: VirtualSelectionEndpoint,
                              base: Int?, mountedOnly: Bool = false) -> TextSelection? {
        guard let (a, b) = resolveHostPair(anchor, focus), let src = virtualSelectionSources[a.pin.listPath] else { return nil }
        let backward = a.pin.rowIndex > b.pin.rowIndex
        let (first, last) = backward ? (b.pin, a.pin) : (a.pin, b.pin)
        let group = selectionGroupPath(atOrAbove: a.list)
        let requested = first.rowIndex..<(last.rowIndex + 1)
        var buffer = SelectionCopyBuffer(backward: backward)
        let basePath = base.map { flatNodes[$0].path }
        func append(_ row: Int) -> Bool {
            appendSelectionCopyRow(list: a.list, src: src, group: group, row: row,
                start: row == first.rowIndex ? first : nil, end: row == last.rowIndex ? last : nil,
                base: basePath, host: true, into: &buffer)
        }
        if mountedOnly {
            var visible = Set(src.mounted.clamped(to: requested))
            if let header = virtualLists[src.listPath]?.pinnedHeader, requested.contains(header) { visible.insert(header) }
            for row in visible.sorted() {
                if !append(row) { return nil }
                if buffer.capped { break }
            }
            return buffer.selection(skipped: visible.count != requested.count)
        }
        for row in requested {
            if !append(row) { return nil }
            if buffer.capped { break }
        }
        return buffer.selection()
    }

    func appendMountedSelectionPiece(_ i: Int, range: Range<Int>, base: String?, into buffer: inout SelectionCopyBuffer) {
        guard !range.isEmpty, let content = flatNodes[i].el.selectableContent else { return }
        let piece = mountedPiece(i, range, base: base)
        let el = flatNodes[i].el
        let breaks = el.copyBreaksPair
        let before = buffer.previousMounted.flatMap { nodeByPath[$0] }
        let beside = before.map { CopyJoin.beside(copyBox($0), copyBox(i)) } ?? false
        buffer.byteLimit = buffer.out.push(piece.text,
            fromStart: CopyJoin.fromStart(range: range, len: piece.len, uncopied: content.uncopied),
            copyBreakBefore: breaks.before, copyBreakAfter: breaks.after, copyPrefix: el.copyPrefixString,
            beside: beside, cap: buffer.maxBytes)
        buffer.texts.append(piece)
        buffer.previousMounted = flatNodes[i].path
    }

    /// Returns false if a keyed endpoint vanished. Missing interior text is
    /// allowed, so image-only or empty rows consume progress like normal rows.
    func appendSelectionCopyRow(list: Int, src: VirtualSelectionSource, group: String?, row: Int,
                                start: VirtualEnd?, end: VirtualEnd?, base: String?, host: Bool,
                                into buffer: inout SelectionCopyBuffer) -> Bool {
        guard src.keys.indices.contains(row) else { return false }
        let path = src.listPath + "/@" + src.keys[row]
        var items: [CopyRowSource] = []
        if src.mounted.contains(row) || virtualLists[src.listPath]?.pinnedHeader == row {
            guard let root = nodeByPath[path], flatNodes[root].parentIndex == list else { return false }
            if host { buffer.previousMounted = nil }
            var i = root
            let prefix = path + "/"
            while i < flatNodes.count, i == root || flatNodes[i].path.hasPrefix(prefix) {
                if selectableLive(i), group == nil || selectionGroupPath(ofMounted: i) == group {
                    items.append(.mounted(i))
                }
                i += 1
            }
        } else {
            buffer.previousMounted = nil
            if host || !virtualSelectionPinnedRows(src.listPath).contains(src.keys[row]) {
                if buffer.unbuiltRows >= buffer.maxRows { buffer.rowLimit = true; return true }
                if buffer.out.byteCount >= buffer.maxBytes { buffer.byteLimit = true; return true }
                buffer.unbuiltRows += 1
            }
            for text in offscreenRowSelectables(listPath: src.listPath, src: src, row: row)
                where group == nil || text.group == group {
                items.append(.offscreen(text))
            }
        }

        func endpoint(_ pin: VirtualEnd) -> (index: Int, byte: Int)? {
            let target = pin.fullPath()
            for (index, item) in items.enumerated() {
                let text: String
                switch item {
                case let .mounted(i):
                    guard flatNodes[i].path == target, let displayed = selectableNodeText(flatNodes[i]) else { continue }
                    text = displayed
                case let .offscreen(value):
                    guard value.relPath == pin.relPath else { continue }
                    text = value.text
                }
                let byte = SelectionMath.floorCharBoundary(in: text, offset: min(pin.offset, text.utf8.count))
                return (index, byte)
            }
            return nil
        }
        var first = start.flatMap(endpoint)
        var last = end.flatMap(endpoint)
        if start != nil && first == nil || end != nil && last == nil { return false }
        if let a = first, let b = last, a.index > b.index || (a.index == b.index && a.byte > b.byte) {
            swap(&first, &last)
            buffer.backward = true
        }
        var previous = false
        for (k, item) in items.enumerated() {
            if let first, k < first.index { continue }
            if let last, k > last.index { break }
            let lo = first?.index == k ? first?.byte ?? 0 : 0
            let upper = last?.index == k ? last?.byte : nil
            switch item {
            case let .mounted(i):
                let hi = upper ?? selectableNodeText(flatNodes[i])?.utf8.count ?? 0
                if lo < hi { appendMountedSelectionPiece(i, range: lo..<hi, base: base, into: &buffer) }
            case let .offscreen(t):
                let hi = upper ?? t.text.utf8.count
                if lo >= hi { continue }
                let piece = offscreenPiece(t, lo..<hi, base: base)
                buffer.byteLimit = buffer.out.push(piece.text,
                    fromStart: CopyJoin.fromStart(range: lo..<hi, len: piece.len, uncopied: t.uncopied),
                    copyBreakBefore: t.copyBreakBefore, copyBreakAfter: t.copyBreakAfter,
                    copyPrefix: t.copyPrefix, beside: previous && t.tabBefore, cap: buffer.maxBytes)
                buffer.texts.append(piece)
                previous = true
            }
            if buffer.capped { break }
        }
        return true
    }
}
