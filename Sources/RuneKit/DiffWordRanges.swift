/// The line-level Myers search intentionally prefers different ties from
/// jsdiff's word search. Preserve first/last changed byte positions on each
/// frontier, so a repeated word takes the same path without retaining a tree
/// of edits merely to compute two highlight ranges.
extension DiffWords {
    private struct WordPath {
        var oldPosition = -1
        var oldSpan: Range<Int>?
        var newSpan: Range<Int>?

        mutating func consume(_ old: [Token], _ new: [Token], diagonal: Int) -> Int {
            var newPosition = oldPosition - diagonal
            while oldPosition + 1 < old.count, newPosition + 1 < new.count,
                  old[oldPosition + 1].text.utf8.elementsEqual(new[newPosition + 1].text.utf8) {
                oldPosition += 1
                newPosition += 1
            }
            return newPosition
        }

        mutating func remove(_ old: [Token]) {
            oldPosition += 1
            let range = old[oldPosition].utf8Range
            oldSpan = (oldSpan?.lowerBound ?? range.lowerBound)..<range.upperBound
        }

        mutating func add(_ new: [Token], diagonal: Int) {
            let range = new[oldPosition - diagonal].utf8Range
            newSpan = (newSpan?.lowerBound ?? range.lowerBound)..<range.upperBound
        }
    }

    static func changedWords(
        _ old: [Token], _ new: [Token]
    ) -> (old: Range<Int>?, new: Range<Int>?) {
        var initial = WordPath()
        let end = initial.consume(old, new, diagonal: 0)
        if initial.oldPosition + 1 == old.count && end + 1 == new.count { return (nil, nil) }
        let offset = old.count + new.count + 1
        var best = [WordPath?](repeating: nil, count: 2 * offset + 1)
        best[offset] = initial
        var minDiagonal = -offset
        var maxDiagonal = offset
        for distance in 1..<offset {
            var diagonal = max(minDiagonal, -distance)
            while diagonal <= min(maxDiagonal, distance) {
                let index = diagonal + offset
                let remove = best[index - 1]
                best[index - 1] = nil
                let add = best[index + 1]
                let canRemove = remove.map { $0.oldPosition + 1 < old.count } ?? false
                var candidate: WordPath
                if let add, new.indices.contains(add.oldPosition - diagonal),
                   !canRemove || (remove?.oldPosition ?? -1) < add.oldPosition {
                    candidate = add
                    candidate.add(new, diagonal: diagonal)
                } else if let remove, canRemove {
                    candidate = remove
                    candidate.remove(old)
                } else {
                    best[index] = nil
                    diagonal += 2
                    continue
                }
                let newPosition = candidate.consume(old, new, diagonal: diagonal)
                let oldDone = candidate.oldPosition + 1 == old.count
                let newDone = newPosition + 1 == new.count
                if oldDone && newDone { return (candidate.oldSpan, candidate.newSpan) }
                best[index] = candidate
                if oldDone { maxDiagonal = min(maxDiagonal, diagonal - 1) }
                if newDone { minDiagonal = max(minDiagonal, diagonal + 1) }
                diagonal += 2
            }
        }
        return (nil, nil)
    }
}

/// Index-based split rows let a headless renderer retrieve the original hunk
/// entries without copying presentation data.
public enum DiffSplitRow: Sendable, Equatable, Codable {
    case line(Int)
    case pair(del: Int, add: Int)
}

public extension DiffHunk {
    var indexedSplitRows: [DiffSplitRow] {
        lines.enumerated().compactMap { index, line in
            guard let other = line.pair, lines.indices.contains(other) else { return .line(index) }
            switch line.kind {
            case .context: return .line(index)
            case .deletion: return .pair(del: index, add: other)
            case .addition: return nil
            }
        }
    }
}

/// Recompute pairing and word ranges after mutating public hunk contents.
public func pairLines(_ hunks: inout [DiffHunk]) { DiffPairs.pairLines(&hunks) }
