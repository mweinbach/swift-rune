/// A directional request opens a bounded number of rows at one edge. A
/// contextual reveal opens both edges of an interior gap, or its nearest hunk.
enum DiffGapReveal: Sendable, Hashable {
    case step(DiffExpand)
    case around
}

extension DiffState {
    public func canExpand(file: Int = 0) -> Bool {
        files.indices.contains(file) && (files[file].expandable || attachedLines[file] != nil)
    }

    public func gapPending(file: Int = 0, gap: Int) -> Bool {
        ui.indices.contains(file) && ui[file].pending[gap] != nil
    }

    /// Lines hidden in a gap, even before externally supplied text arrives.
    /// A patch with no complete source cannot determine the length of its tail.
    public func hidden(_ file: Int, _ gap: Int) -> Int? {
        let gaps = baseGaps(file: file)
        guard gaps.indices.contains(gap), let len = gaps[gap].len else { return nil }
        let expansion = ui[file].expansions[gap] ?? GapExpansion()
        return max(0, Int(clamping: len) - expansion.top - expansion.bottom)
    }

    /// The original Swift query describes immediately expandable lines only.
    public func hidden(file: Int = 0, gap: Int) -> Int? {
        canExpand(file: file) ? hidden(file, gap) : nil
    }

    public mutating func expand(file: Int = 0, gapIndex: Int, direction: DiffExpand) {
        guard canExpand(file: file) else { return }
        _ = revealGap(file: file, gap: gapIndex, how: .step(direction))
    }

    /// Returns true once when the caller must request the file's new-side text.
    @discardableResult
    public mutating func requestExpand(file: Int = 0, gap: Int, direction: DiffExpand) -> Bool {
        revealGap(file: file, gap: gap, how: .step(direction))
    }

    @discardableResult
    public mutating func requestExpandAround(file: Int = 0, gap: Int) -> Bool {
        revealGap(file: file, gap: gap, how: .around)
    }

    private mutating func revealGap(file: Int, gap: Int, how: DiffGapReveal) -> Bool {
        let gaps = baseGaps(file: file)
        guard gaps.indices.contains(gap), !gapPending(file: file, gap: gap),
              hidden(file, gap) != 0 else { return false }
        let fetch = !canExpand(file: file)
        if fetch {
            ui[file].pending[gap] = how
        } else if let length = gaps[gap].len {
            openGap(file: file, gap: gap, length: Int(clamping: length), how: how)
        } else {
            return false
        }
        invalidateRows()
        return fetch
    }

    private mutating func openGap(file: Int, gap: Int, length: Int, how: DiffGapReveal) {
        var expansion = ui[file].expansions[gap] ?? GapExpansion()
        let remaining = max(0, length - expansion.top - expansion.bottom)
        let step = min(DiffLayout.expandStep, remaining)
        let last = gap == files[file].hunks.count
        switch how {
        case .step(.all):
            expansion = GapExpansion(top: length)
        case .step(.up) where !last, .around where gap == 0:
            expansion.bottom += step
        case .around where !last:
            expansion.top += step
            expansion.bottom += min(remaining - step, step)
        default:
            expansion.top += step
        }
        if expansion.top + expansion.bottom >= length {
            ui[file].expandedGaps.insert(gap)
            expansion = GapExpansion(top: length)
        }
        ui[file].expansions[gap] = expansion
    }

    public mutating func setGapsExpanded(_ expanded: Bool) {
        var changed = false
        for file in files.indices {
            let before = ui[file]
            if !expanded {
                resetGaps(file: file)
            } else if canExpand(file: file) {
                for (gap, item) in baseGaps(file: file).enumerated() {
                    guard let length = item.len, length > 0 else { continue }
                    openGap(file: file, gap: gap, length: Int(clamping: length), how: .step(.all))
                }
            }
            if before != ui[file] { changed = true }
        }
        if changed { invalidateRows() }
    }

    private mutating func resetGaps(file: Int) {
        ui[file].pending.removeAll()
        ui[file].expansions.removeAll()
        ui[file].expandedGaps.removeAll()
    }

    func attachedLine(file: Int, new: UInt32) -> String? {
        guard new > 0, let n = Int(exactly: new - 1), let text = attachedLines[file],
              text.indices.contains(n) else { return nil }
        return text[n]
    }

    public func attachedText(file: Int) -> String? { attachedLines[file]?.text }

    @discardableResult
    public mutating func attachFileText(file: Int, text: String) -> Bool {
        attachFileTexts([(file, text)]) > 0
    }

    /// Whole files remain independent of the original patch so that callers can
    /// release the attached document without cloning or modifying its hunks.
    @discardableResult
    public mutating func attachFileTexts(_ texts: [(Int, String)]) -> Int {
        var count = 0
        for (file, text) in texts where files.indices.contains(file) {
            attachedLines[file] = DiffSourceLines(text)
            let pending = ui[file].pending
            ui[file].pending.removeAll()
            for (gap, item) in baseGaps(file: file).enumerated() {
                guard let length = item.len else { continue }
                if let how = pending[gap] {
                    openGap(file: file, gap: gap, length: Int(clamping: length), how: how)
                } else if ui[file].expandedGaps.contains(gap) {
                    openGap(file: file, gap: gap, length: Int(clamping: length), how: .step(.all))
                }
            }
            count += 1
        }
        if count > 0 { invalidateFileText(Set(texts.map(\.0))) }
        return count
    }

    public mutating func failFileText(file: Int) {
        guard ui.indices.contains(file), !ui[file].pending.isEmpty else { return }
        ui[file].pending.removeAll()
        invalidateRows()
    }

    @discardableResult
    public mutating func detachFileText(file: Int) -> String? {
        guard let text = attachedLines.removeValue(forKey: file) else { return nil }
        if !files[file].expandable { resetGaps(file: file) }
        invalidateFileText([file])
        return text.text
    }

    @discardableResult
    public mutating func clearAttachedTexts() -> [String] {
        guard !attachedLines.isEmpty else { return [] }
        let detached = attachedLines
        attachedLines.removeAll()
        for file in detached.keys where !files[file].expandable { resetGaps(file: file) }
        invalidateFileText(Set(detached.keys))
        return detached.keys.sorted().compactMap { detached[$0]?.text }
    }

    private mutating func invalidateFileText(_ affected: Set<Int>) {
        measuredWidths = DiffMeasuredWidths()
        if highlightProvider == nil { highlightCache = highlightCache.dropping(affected) }
        invalidateRows()
    }
}
