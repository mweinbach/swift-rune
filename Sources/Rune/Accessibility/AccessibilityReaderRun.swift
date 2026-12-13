import RuneMotion

/// Mapping for a published run. Reader indices count entries in
/// `characterLengths`. Authored offsets still count source UTF-8 bytes.
struct AccessibilityRunMap: Hashable, Sendable {
    let range: Range<Int>
    let rawOffsets: [Int]?
    let previous: String?
    let next: String?
    let rtl: Bool
    var spellingError: Bool = false
}

extension AccessibilityNode {
    public var previousOnLine: String? { runMap?.previous }
    public var nextOnLine: String? { runMap?.next }
    public var isRightToLeft: Bool { runMap?.rtl ?? proxyFlags.contains(.rightToLeft) }

    func rawByte(at index: Int) -> Int? {
        guard let map = runMap, let lengths = characterLengths, (0...lengths.count).contains(index) else { return nil }
        if let offsets = map.rawOffsets { return offsets[index] }
        return lengths.prefix(index).reduce(map.range.lowerBound) { $0 + Int($1) }
    }
}

extension AccessibilityTextProjection {
    /// A label spans the full width of the characters it replaced on its
    /// first run. Its scalars get equal widths, hiding the original advances.
    private func replacing(_ line: PositionedA11yRun) -> (PositionedA11yRun, [Int]?) {
        var edit = firstEdit(after: line.range.lowerBound)
        guard edit < edits.count, edits[edit].range.lowerBound < line.range.upperBound else { return (line, nil) }
        var result = line
        result.lengths = []
        result.positions = []
        result.widths = []
        var offsets = [Int]()
        var raw = line.range.lowerBound
        var left = Float.infinity, right = -Float.infinity
        func finish(_ change: TextReplacement) {
            guard change.range.lowerBound >= line.range.lowerBound,
                  !change.text.isEmpty, left.isFinite, right.isFinite else { return }
            let width = max(0, right - left) / Float(change.text.unicodeScalars.count)
            for (i, scalar) in change.text.unicodeScalars.enumerated() {
                offsets.append(change.range.lowerBound)
                result.lengths.append(UInt8(scalar.utf8.count))
                result.positions.append(left + Float(i) * width)
                result.widths.append(width)
            }
        }
        for (i, length) in line.lengths.enumerated() {
            let end = min(line.range.upperBound, raw + Int(length))
            let x = line.positions[i], width = line.widths[i]
            var first = true
            while raw < end {
                if edit < edits.count, edits[edit].range.contains(raw) {
                    let change = edits[edit]
                    left = min(left, x)
                    right = max(right, x + max(0, width))
                    raw = min(end, change.range.upperBound)
                    if raw == change.range.upperBound || raw == line.range.upperBound {
                        finish(change)
                        left = .infinity
                        right = -.infinity
                        edit += 1
                    }
                } else {
                    let last = edit < edits.count ? min(end, edits[edit].range.lowerBound) : end
                    offsets.append(raw)
                    result.lengths.append(UInt8(last - raw))
                    result.positions.append(first ? x : x + width)
                    result.widths.append(first ? width : 0)
                    first = false
                    raw = last
                }
            }
        }
        offsets.append(result.lengths.isEmpty ? line.range.lowerBound : line.range.upperBound)
        let (visible, lengths) = A11yPositionedText.stripTrailingBreak(slice(line.range), result.lengths)
        result.wordStarts = TextSegmenter.wordStartsForLengths(visible, lengths: lengths)
        if line.continuesLine, line.wordStarts.first != 0, result.wordStarts.first == 0 {
            result.wordStarts.removeFirst()
        }
        return (result, offsets)
    }

    func readerNodes(for runs: [PositionedA11yRun], nodeID: String) -> [AccessibilityNode] {
        readerNodes(for: runs, nodeID: nodeID, field: nil)
    }

    func readerNodes(for runs: [PositionedA11yRun], nodeID: String, field: TextEdit?) -> [AccessibilityNode] {
        func id(_ k: Int) -> String { "\(nodeID)/run:\(k)" }
        var children: [AccessibilityNode] = []
        children.reserveCapacity(min(runs.count, PositionedA11yRun.maxRuns))
        for i in runs.indices {
            let (line, raw) = replacing(runs[i])
            let linked = i + 1 < runs.count && runs[i + 1].continuesLine
            line.forEachChunk(value: slice(line.range), rawOffsets: raw) { run, value, rawOffsets, more in
                let k = children.count
                guard k <= PositionedA11yRun.maxRuns else { return }
                var node = AccessibilityNode(
                    id: id(k), role: .text, value: value,
                    frame: .fromXYWH(run.rect[0], run.rect[1], run.rect[2], run.rect[3]),
                    characterLengths: run.lengths, characterPositions: run.positions,
                    characterWidths: run.widths, wordStarts: run.wordStarts)
                node.roleNameOverride = "text-run"
                node.runMap = AccessibilityRunMap(range: run.range, rawOffsets: rawOffsets,
                    previous: k > 0 && run.continuesLine ? id(k - 1) : nil,
                    next: more || linked ? id(k + 1) : nil, rtl: run.rtl, spellingError: run.spellingError)
                children.append(node)
            }
            if children.count > PositionedA11yRun.maxRuns { return [] }
        }
        guard let field, !field.isSecure,
              field.blockStorage.hasOverride(where: { $0.isHeading }) else { return children }
        let groups = RichHeadingA11y.group(
            content: source, lineStarts: children.map { $0.runMap?.range.lowerBound ?? 0 },
            lineTexts: children.map { $0.value ?? "" }, softBreaks: field.softBreaks,
            blockAt: { field.blockStorage[$0] })
        var headings = 0
        return groups.map { group in
            let first = children[group.lines[0]]
            guard let level = group.level else { return first }
            let lines = group.lines.map { children[$0] }
            let frame = lines.dropFirst().reduce(first.frame) { $0.union($1.frame) }
            defer { headings += 1 }
            return AccessibilityNode(
                id: "\(nodeID)/heading:\(headings)", role: .heading,
                label: group.label.isEmpty ? nil : group.label,
                frame: frame, level: Int(level) - 1, children: lines)
        }
    }
}

/// A selection endpoint in a published text run. The index counts entries
/// in the run's characterLengths, including for multibyte characters.
public struct AccessibilityRunPosition: Hashable, Sendable {
    public let runID: String
    public let characterIndex: Int

    public init(runID: String, characterIndex: Int) {
        self.runID = runID
        self.characterIndex = characterIndex
    }
}

extension AccessibilityNode {
    private var fieldTextRuns: [AccessibilityNode] {
        var runs = [AccessibilityNode]()
        for child in children {
            if child.runMap != nil {
                runs.append(child)
            } else if child.role == .heading {
                runs.append(contentsOf: child.children.lazy.filter { $0.runMap != nil })
            }
        }
        return runs
    }

    /// Run-addressed equivalent of a field's directional UTF-8 selection.
    /// A caret at a soft wrap belongs to the following visual line.
    public var runSelection: (anchor: AccessibilityRunPosition, focus: AccessibilityRunPosition)? {
        guard !isSecure, documentSelection == nil, let offsets = textSelection,
              offsets.count == 4 else { return nil }
        let runs = fieldTextRuns
        if role == .terminal {
            guard runs.indices.contains(offsets[0]), runs.indices.contains(offsets[2]) else { return nil }
            return (.init(runID: runs[offsets[0]].id, characterIndex: offsets[1]),
                    .init(runID: runs[offsets[2]].id, characterIndex: offsets[3]))
        }
        guard offsets[0] == 0, offsets[2] == 0 else { return nil }
        func position(_ byte: Int) -> AccessibilityRunPosition? {
            guard let line = runs.first(where: { byte < ($0.runMap?.range.upperBound ?? 0) }) ?? runs.last,
                  let map = line.runMap, let lengths = line.characterLengths else { return nil }
            let index: Int
            if let raw = map.rawOffsets {
                index = min(raw.firstIndex { $0 >= byte } ?? raw.count, lengths.count)
            } else {
                var at = map.range.lowerBound
                index = lengths.firstIndex {
                    at += Int($0)
                    return byte < at
                } ?? lengths.count
            }
            return .init(runID: line.id, characterIndex: index)
        }
        guard let anchor = position(offsets[1]), let focus = position(offsets[3]) else { return nil }
        return (anchor, focus)
    }

    fileprivate func fieldSelection(path: String, anchor: AccessibilityRunPosition,
                                    focus: AccessibilityRunPosition) -> (Int, Int)? {
        guard !isSecure else { return nil }
        guard let runtimePath, TextUTF8Key.equalBytes(runtimePath, path) else {
            for child in children {
                if let bytes = child.fieldSelection(path: path, anchor: anchor, focus: focus) { return bytes }
            }
            return nil
        }
        let runs = fieldTextRuns
        func offset(_ pos: AccessibilityRunPosition) -> Int? {
            runs.first { TextUTF8Key.equalBytes($0.id, pos.runID) }?.rawByte(at: pos.characterIndex)
        }
        guard let a = offset(anchor), let f = offset(focus) else { return nil }
        return (a, f)
    }
}

extension Runtime {
    /// Select in a mounted field using its current text-run identifiers.
    @discardableResult
    public func accessibilitySelectText(_ id: String, anchor: AccessibilityRunPosition,
                                        focus: AccessibilityRunPosition, at now: Double = 0) -> Bool {
        guard let i = a11yTargetIndex(id), a11yAllowed(i), flatNodes[i].el.hasEditAccess,
              let (a, f) = accessibilitySnapshot().fieldSelection(
                  path: flatNodes[i].path, anchor: anchor, focus: focus) else { return false }
        return accessibilitySelectText(id, anchor: a, focus: f, at: now)
    }
}
