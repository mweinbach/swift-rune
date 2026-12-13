import Foundation
import Rune

// MARK: - Myers Linear-Space Diff (`rune_kit::diff::myers`)

/// Edit script operation emitted by `Myers.diff`.
public enum MyersOp: Sendable, Equatable, Hashable {
    case equal(Int)
    case delete(Int)
    case insert(Int)
}

/// Linear-space divide-and-conquer Myers diff (`crate::diff::myers`).
public enum Myers {
    /// Maximum edit distance searched in one subproblem before splitting at its furthest advance.
    public static let maxD = 1024

    public static func diff<T: Equatable>(_ a: [T], _ b: [T]) -> [MyersOp] {
        var oldChanged = Array(repeating: false, count: a.count)
        var newChanged = Array(repeating: false, count: b.count)
        var search = Frontiers(oldCount: a.count, newCount: b.count)
        conquer(a, a.indices, b, b.indices, &search, &oldChanged, &newChanged)
        var ops: [MyersOp] = []
        var old = 0
        var new = 0
        while old < a.count || new < b.count {
            let start = old, newStart = new
            while old < a.count && new < b.count && !oldChanged[old] && !newChanged[new] {
                old += 1
                new += 1
            }
            if old > start { ops.append(.equal(old - start)) }
            let deletion = old
            while old < a.count && oldChanged[old] { old += 1 }
            if old > deletion { ops.append(.delete(old - deletion)) }
            let addition = new
            while new < b.count && newChanged[new] { new += 1 }
            if new > addition { ops.append(.insert(new - addition)) }
            if old == start && new == newStart { break }
        }
        return ops
    }

    /// The furthest x reached on each absolute x−y diagonal. All recursive boxes share these arrays.
    private struct Frontiers {
        var forward: [Int]
        var backward: [Int]
        let offset: Int

        init(oldCount: Int, newCount: Int) {
            forward = Array(repeating: 0, count: oldCount + newCount + 3)
            backward = forward
            offset = newCount + 1
        }
    }

    private static func conquer<T: Equatable>(
        _ a: [T], _ old: Range<Int>, _ b: [T], _ new: Range<Int>,
        _ search: inout Frontiers, _ oldChanged: inout [Bool], _ newChanged: inout [Bool]
    ) {
        var x0 = old.lowerBound, x1 = old.upperBound
        var y0 = new.lowerBound, y1 = new.upperBound
        while x0 < x1 && y0 < y1 && a[x0] == b[y0] {
            x0 += 1
            y0 += 1
        }
        while x0 < x1 && y0 < y1 && a[x1 - 1] == b[y1 - 1] {
            x1 -= 1
            y1 -= 1
        }
        if x0 < x1 && y0 < y1,
           let (x, y) = middleSnake(a, x0..<x1, b, y0..<y1, &search) {
            conquer(a, x0..<x, b, y0..<y, &search, &oldChanged, &newChanged)
            conquer(a, x..<x1, b, y..<y1, &search, &oldChanged, &newChanged)
        } else {
            for i in x0..<x1 { oldChanged[i] = true }
            for i in y0..<y1 { newChanged[i] = true }
        }
    }

    private static func middleSnake<T: Equatable>(
        _ a: [T], _ old: Range<Int>, _ b: [T], _ new: Range<Int>, _ v: inout Frontiers
    ) -> (Int, Int)? {
        let x0 = old.lowerBound, x1 = old.upperBound
        let y0 = new.lowerBound, y1 = new.upperBound
        let minDiagonal = x0 - y1, maxDiagonal = x1 - y0
        var fMin = x0 - y0, fMax = fMin
        var bMin = x1 - y1, bMax = bMin
        let odd = (fMin - bMin) & 1 != 0
        let offset = v.offset
        v.forward[fMin + offset] = x0
        v.backward[bMin + offset] = x1

        func split(_ rawX: Int, _ rawY: Int) -> (Int, Int)? {
            let x = min(x1, max(x0, rawX)), y = min(y1, max(y0, rawY))
            return (x == x0 && y == y0) || (x == x1 && y == y1) ? nil : (x, y)
        }
        for _ in 1...maxD {
            if fMin > minDiagonal {
                fMin -= 1
                v.forward[fMin - 1 + offset] = -1
            } else { fMin += 1 }
            if fMax < maxDiagonal {
                fMax += 1
                v.forward[fMax + 1 + offset] = -1
            } else { fMax -= 1 }
            var d = fMax
            while d >= fMin {
                let i = d + offset
                var x = max(v.forward[i - 1] + 1, v.forward[i + 1])
                var y = x - d
                while x < x1 && y < y1 && a[x] == b[y] { x += 1; y += 1 }
                v.forward[i] = x
                if odd && bMin <= d && d <= bMax && v.backward[i] <= x { return split(x, y) }
                d -= 2
            }
            if bMin > minDiagonal {
                bMin -= 1
                v.backward[bMin - 1 + offset] = Int.max
            } else { bMin += 1 }
            if bMax < maxDiagonal {
                bMax += 1
                v.backward[bMax + 1 + offset] = Int.max
            } else { bMax -= 1 }
            d = bMax
            while d >= bMin {
                let i = d + offset
                var x = min(v.backward[i - 1], v.backward[i + 1] - 1)
                var y = x - d
                while x0 < x && y0 < y && a[x - 1] == b[y - 1] { x -= 1; y -= 1 }
                v.backward[i] = x
                if !odd && fMin <= d && d <= fMax && x <= v.forward[i] { return split(x, y) }
                d -= 2
            }
        }
        // xdiff's bounded-search fallback. Keep the last diagonal on a tie, as Rust's max_by_key does.
        var best = fMin
        for d in stride(from: fMin, through: fMax, by: 2) {
            if 2 * v.forward[d + offset] - d >= 2 * v.forward[best + offset] - best { best = d }
        }
        let x = v.forward[best + offset]
        return split(x, x - best)
    }
}

// MARK: - Word-Level Intra-Line Diff (`rune_kit::diff::words`)

/// Token-level Myers diff on a single changed line pair (`crate::diff::words`).
public enum DiffWords {
    /// Maximum UTF-16 length of a line before skipping intra-line word diff (`MAX_LINE_DIFF_LENGTH = 1000`).
    public static let maxLineDiffLength = 1000

    public struct Token: Sendable, Equatable {
        public var utf8Range: Range<Int>
        public var text: String
    }

    @inline(__always)
    static func isWordScalar(_ s: UnicodeScalar) -> Bool {
        switch s.value {
        case 0x61...0x7A, 0x41...0x5A, 0x30...0x39, 0x5F,
             0xAD, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x2C6,
             0x2C8...0x2D7, 0x2DE...0x2FF, 0x1E00...0x1EFF:
            return true
        default:
            return false
        }
    }

    @inline(__always)
    static func isJsSpace(_ s: UnicodeScalar) -> Bool {
        switch s.value {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680,
             0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    /// Tokenizes a line into `jsdiff` `WordsWithSpace` tokens with UTF-8 byte offsets.
    public static func tokenize(_ line: String) -> [Token] {
        enum Kind: Equatable { case word, space }
        func kindOf(_ c: UnicodeScalar) -> Kind? {
            if isWordScalar(c) { return .word }
            if isJsSpace(c) && c.value != 0x0A && c.value != 0x0D { return .space }
            return nil
        }

        var result: [Token] = []
        let scalars = line.unicodeScalars
        let utf8View = line.utf8
        var i = scalars.startIndex
        var prevKind: Kind? = nil

        while i < scalars.endIndex {
            let start = i
            let ch = scalars[i]
            let next = scalars.index(after: i)
            if ch.value == 0x0D && next < scalars.endIndex && scalars[next].value == 0x0A {
                i = scalars.index(after: next)
                let startOff = utf8View.distance(from: utf8View.startIndex, to: start.samePosition(in: utf8View) ?? utf8View.endIndex)
                let endOff = utf8View.distance(from: utf8View.startIndex, to: i.samePosition(in: utf8View) ?? utf8View.endIndex)
                result.append(Token(utf8Range: startOff..<endOff, text: String(scalars[start..<i])))
                prevKind = nil
                continue
            }
            let k = kindOf(ch)
            i = next
            let startOff = utf8View.distance(from: utf8View.startIndex, to: start.samePosition(in: utf8View) ?? utf8View.endIndex)
            let endOff = utf8View.distance(from: utf8View.startIndex, to: i.samePosition(in: utf8View) ?? utf8View.endIndex)
            if let k, prevKind == k, !result.isEmpty {
                let prevLo = result[result.count - 1].utf8Range.lowerBound
                result[result.count - 1].utf8Range = prevLo..<endOff
                result[result.count - 1].text += String(scalars[start..<i])
            } else {
                result.append(Token(utf8Range: startOff..<endOff, text: String(scalars[start..<i])))
            }
            prevKind = k
        }
        return result
    }

    /// Single first-to-last changed byte range on each side (`diff::words::words`).
    public static func words(old: String, new: String) -> (old: Range<Int>?, new: Range<Int>?) {
        func tooLong(_ text: String) -> Bool {
            text.utf8.count > maxLineDiffLength && text.utf16.prefix(maxLineDiffLength + 1).count > maxLineDiffLength
        }
        if tooLong(old) || tooLong(new) {
            return (nil, nil)
        }
        return changedWords(tokenize(old), tokenize(new))
    }

    /// Computes UTF-8 byte ranges in `old` (deleted) and `new` (inserted) matching Pierre `word-line` (at most 1 span per side).
    public static func changedRanges(old: String, new: String) -> (old: [Range<Int>], new: [Range<Int>]) {
        let (o, n) = words(old: old, new: new)
        return (o.map { [$0] } ?? [], n.map { [$0] } ?? [])
    }

    /// Token-level diff returning sequential `(kind, text)` chunks for compatibility helpers.
    public static func wordDiff(old: String, new: String) -> [(kind: DiffLineKind, text: String)] {
        let aTokens = tokenize(old)
        let bTokens = tokenize(new)
        let ops = Myers.diff(aTokens.map { DiffByteKey(text: $0.text[...]) },
                             bTokens.map { DiffByteKey(text: $0.text[...]) })
        var result: [(kind: DiffLineKind, text: String)] = []
        var ai = 0
        var bi = 0

        func appendChunk(_ kind: DiffLineKind, _ text: String) {
            guard !text.isEmpty else { return }
            if let last = result.last, last.kind == kind {
                result[result.count - 1].text += text
            } else {
                result.append((kind, text))
            }
        }

        for op in ops {
            switch op {
            case .equal(let count):
                let joined = aTokens[ai..<(ai + count)].map(\.text).joined()
                appendChunk(.context, joined)
                ai += count
                bi += count
            case .delete(let count):
                let joined = aTokens[ai..<(ai + count)].map(\.text).joined()
                appendChunk(.deletion, joined)
                ai += count
            case .insert(let count):
                let joined = bTokens[bi..<(bi + count)].map(\.text).joined()
                appendChunk(.addition, joined)
                bi += count
            }
        }
        return result
    }
}

// MARK: - Line Pairing & Split Rows (`rune_kit::diff::pairs`)

/// Row in side-by-side (`DiffMode.split`) mode (`crate::diff::pairs::SplitRow`).
public enum SplitRow: Sendable, Equatable {
    case pair(old: DiffLine, new: DiffLine, oldChanged: [Range<Int>], newChanged: [Range<Int>])
    case only(DiffLine)
}

enum DiffPairs {
    static let maxComparisons = 4096
    static let minGain: Double = 0.5

    static func strippedUTF16(_ s: String) -> [UInt16] {
        var out: [UInt16] = []
        out.reserveCapacity(s.utf16.count)
        for scalar in s.unicodeScalars where !DiffWords.isJsSpace(scalar) {
            for cu in scalar.utf16 {
                out.append(cu)
            }
        }
        return out
    }

    /// Common prefix + suffix share over longer length (`pairs.rs:similarity`).
    static func similarity(_ a: [UInt16], _ b: [UInt16]) -> Double {
        if a == b { return 1.0 }
        let maxLen = max(a.count, b.count)
        let minLen = min(a.count, b.count)
        if minLen == 0 { return 0.0 }
        var prefix = 0
        while prefix < minLen && a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        let maxSuffix = minLen - prefix
        while suffix < maxSuffix && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        return Double(prefix + suffix) / Double(maxLen)
    }

    /// Contiguous block alignment `(removedCount, addedCount)` (`pairs.rs:blocks`).
    static func blocks(_ removed: [DiffLine], _ added: [DiffLine]) -> [(Int, Int)] {
        let d = removed.count
        let a = added.count
        let pairs = min(d, a)
        let surplus = abs(d - a)
        let (comparisons, overflow) = pairs.multipliedReportingOverflow(by: surplus &+ 1)
        if pairs == 0 || surplus == 0 || overflow || comparisons > maxComparisons {
            return [(d, a)]
        }
        let remKeys = removed.map { strippedUTF16($0.text) }
        let addKeys = added.map { strippedUTF16($0.text) }
        let longerAdded = a > d
        var bestOffset = 0
        var bestScore = -1.0
        for offset in 0...surplus {
            let sr = longerAdded ? 0 : offset
            let sa = longerAdded ? offset : 0
            var score = 0.0
            for k in 0..<pairs {
                score += similarity(remKeys[k + sr], addKeys[k + sa])
            }
            if offset == 0 {
                bestOffset = 0
                bestScore = score + Double(pairs) * minGain
            } else if score > bestScore {
                bestOffset = offset
                bestScore = score
            }
        }
        if bestOffset == 0 {
            return [(d, a)]
        }
        let raw: [(Int, Int)] = longerAdded
            ? [(0, bestOffset), (pairs, pairs), (0, a - pairs - bestOffset)]
            : [(bestOffset, 0), (pairs, pairs), (d - pairs - bestOffset, 0)]
        return raw.filter { $0.0 + $0.1 > 0 }
    }

    private static func pushRun(lines: inout [DiffLine], removed: inout [DiffLine], added: inout [DiffLine]) {
        guard !removed.isEmpty || !added.isEmpty else { return }
        let blockList = blocks(removed, added)
        var rIdx = 0
        var aIdx = 0
        for (d, a) in blockList {
            let start = lines.count
            lines.append(contentsOf: removed[rIdx..<(rIdx + d)])
            lines.append(contentsOf: added[aIdx..<(aIdx + a)])
            rIdx += d
            aIdx += a
            for k in 0..<min(d, a) {
                let i = start + k
                let j = start + d + k
                let (oldCh, newCh) = DiffWords.changedRanges(old: lines[i].text, new: lines[j].text)
                lines[i].pair = j
                lines[i].changes = oldCh
                lines[j].pair = i
                lines[j].changes = newCh
            }
        }
        removed.removeAll(keepingCapacity: true)
        added.removeAll(keepingCapacity: true)
    }

    /// Reorders runs block-by-block and precomputes `pair` + `changes` on every `DiffHunk` (`pairs.rs:pair_lines`).
    static func pairLines(_ hunks: inout [DiffHunk]) {
        for hIdx in hunks.indices {
            var newLines: [DiffLine] = []
            newLines.reserveCapacity(hunks[hIdx].lines.count)
            var rem: [DiffLine] = []
            var add: [DiffLine] = []
            for var l in hunks[hIdx].lines {
                l.pair = nil
                l.changes = []
                switch l.kind {
                case .deletion:
                    rem.append(l)
                case .addition:
                    add.append(l)
                case .context:
                    pushRun(lines: &newLines, removed: &rem, added: &add)
                    newLines.append(l)
                }
            }
            pushRun(lines: &newLines, removed: &rem, added: &add)
            hunks[hIdx].lines = newLines
        }
    }

    static func splitRows(for rawLines: [DiffLine]) -> [SplitRow] {
        var lines = rawLines
        // If any line has precomputed `pair`, trust them directly; otherwise compute pairing once.
        let alreadyPaired = lines.contains(where: { $0.pair != nil })
        if !alreadyPaired && lines.contains(where: { $0.kind == .deletion }) && lines.contains(where: { $0.kind == .addition }) {
            var temp = [DiffHunk(oldStart: 1, oldCount: 0, newStart: 1, newCount: 0, lines: lines)]
            pairLines(&temp)
            lines = temp[0].lines
        }

        var rows: [SplitRow] = []
        rows.reserveCapacity(lines.count)
        for l in lines {
            switch (l.kind, l.pair) {
            case (.addition, .some(let del)) where lines.indices.contains(del):
                continue
            case (.deletion, .some(let j)) where lines.indices.contains(j):
                let addedLine = lines[j]
                rows.append(.pair(old: l, new: addedLine, oldChanged: l.changes, newChanged: addedLine.changes))
            default:
                rows.append(.only(l))
            }
        }
        return rows
    }
}

// MARK: - Diff Data Model (`rune_kit::diff::model` & `copy`)

/// Side of a file comparison (`crate::diff::model::Side`).
public enum DiffSide: String, Sendable, Equatable, Hashable, Codable {
    case old
    case new
}

/// Which text to copy from a selection or hunk (`crate::diff::copy::CopySide`).
public enum DiffCopySide: Sendable, Equatable {
    case old
    case new
    case both
}

/// Classification of a single line inside a diff hunk (`crate::diff::model::LineKind`).
public enum DiffLineKind: String, Sendable, Equatable, Hashable {
    case context
    case addition
    case deletion

    /// Legacy compatibility aliases.
    public static let added: Self = .addition
    public static let removed: Self = .deletion
}

/// Status of a changed file (`crate::diff::model::FileStatus`).
public enum FileStatus: Sendable, Equatable, Hashable {
    case modified
    case added
    case deleted
    case renamed(from: String)
    case copied

    public var label: String {
        switch self {
        case .modified: "Modified"
        case .added: "Added"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .copied: "Copied"
        }
    }
}

/// A single diff line with 1-based old/new file line numbers (`crate::diff::model::Line`).
public struct DiffLine: Sendable, Equatable, Hashable {
    public var kind: DiffLineKind
    public var oldNumber: Int?
    public var newNumber: Int?
    public var text: String
    public var noNewline: Bool
    public var changes: [Range<Int>]
    public var pair: Int?

    public var oldLine: UInt32? { oldNumber.map { UInt32(clamping: max(0, $0)) } }
    public var newLine: UInt32? { newNumber.map { UInt32(clamping: max(0, $0)) } }

    public init(
        kind: DiffLineKind,
        oldNumber: Int?,
        newNumber: Int?,
        text: String,
        noNewline: Bool = false,
        changes: [Range<Int>] = [],
        pair: Int? = nil
    ) {
        self.kind = kind
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.text = text
        self.noNewline = noNewline
        self.changes = changes
        self.pair = pair
    }

    public func lineNumber(for side: DiffSide) -> UInt32? {
        switch side {
        case .old: oldLine
        case .new: newLine
        }
    }
}

/// Contiguous context hunk inside a `FileDiff` (`crate::diff::model::Hunk`).
public struct DiffHunk: Sendable, Equatable, Hashable {
    public var header: String
    public var section: String?
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    public var lines: [DiffLine]

    public init(
        header: String? = nil,
        section: String? = nil,
        oldStart: Int,
        oldCount: Int,
        newStart: Int,
        newCount: Int,
        lines: [DiffLine]
    ) {
        self.section = section
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        if let header {
            self.header = header
        } else {
            let oldRange = (oldCount == 1) ? "\(oldStart)" : "\(oldStart),\(oldCount)"
            let newRange = (newCount == 1) ? "\(newStart)" : "\(newStart),\(newCount)"
            let suffix = section.map { $0.isEmpty ? "" : " \($0)" } ?? ""
            self.header = "@@ -\(oldRange) +\(newRange) @@\(suffix)"
        }
        self.lines = lines
    }

    /// Pairs consecutive deletions and additions into side-by-side `SplitRow` entries.
    public func splitRows() -> [SplitRow] {
        DiffPairs.splitRows(for: lines)
    }

    public var additionsCount: Int {
        lines.reduce(0) { $0 + ($1.kind == .addition ? 1 : 0) }
    }

    public var deletionsCount: Int {
        lines.reduce(0) { $0 + ($1.kind == .deletion ? 1 : 0) }
    }

    /// The first 1-based line number the hunk covers on `side` (`Hunk::first`).
    public func first(on side: DiffSide) -> UInt32 {
        let (start, count) = side == .old ? (oldStart, oldCount) : (newStart, newCount)
        let s = UInt32(clamping: max(0, start))
        let c = UInt32(clamping: max(0, count))
        if c == 0 {
            return s == UInt32.max ? UInt32.max : s + 1
        }
        return max(1, s)
    }

    /// The first line number the hunk covers on `side`, in `UInt64` so a hunk at `UInt32.max`
    /// never saturates before range checks (`Hunk::first_u64`).
    public func firstU64(on side: DiffSide) -> UInt64 {
        let (start, count) = side == .old ? (oldStart, oldCount) : (newStart, newCount)
        let s = UInt64(max(0, start))
        let c = UInt64(max(0, count))
        return c == 0 ? s &+ 1 : max(1, s)
    }

    /// One past the last line number the hunk covers on `side`, in `UInt64` so a hunk at
    /// `UInt32.max` still covers line `UInt32.max` (`Hunk::end_u64`).
    public func endU64(on side: DiffSide) -> UInt64 {
        let count = UInt64(max(0, side == .old ? oldCount : newCount))
        let (sum, overflow) = firstU64(on: side).addingReportingOverflow(count)
        return overflow ? UInt64.max : sum
    }
}

/// Options for diffing two texts with `FileDiff.fromTexts(path:old:new:options:)` or
/// `FileDiff.between(oldPath:newPath:old:new:options:)` (`crate::diff::DiffOptions`).
///
/// Defaults to three lines of context around each change and exact line comparison.
public struct DiffOptions: Sendable, Equatable, Hashable {
    public var context: Int
    public var ignoreEdgeWhitespace: Bool

    /// Default diff options: three lines of context and exact whitespace comparison.
    public static let `default` = DiffOptions()

    public init(context: Int = 3, ignoreEdgeWhitespace: Bool = false) {
        self.context = max(0, context)
        self.ignoreEdgeWhitespace = ignoreEdgeWhitespace
    }

    /// Unchanged lines to keep around each change (default `3`).
    public func context(_ context: Int) -> DiffOptions {
        var copy = self
        copy.context = max(0, context)
        return copy
    }

    /// Unchanged lines to keep around each change (default `3`).
    public func context(_ context: UInt32) -> DiffOptions {
        var copy = self
        copy.context = Int(clamping: context)
        return copy
    }

    /// Ignore leading and trailing ASCII spaces (`' '`) and tabs (`'\t'`) when comparing lines
    /// (default `false`). Interior whitespace changes and missing trailing newlines still count
    /// as changes, and each side keeps its original text for rendering, selection, and copying.
    public func ignoreEdgeWhitespace(_ ignore: Bool) -> DiffOptions {
        var copy = self
        copy.ignoreEdgeWhitespace = ignore
        return copy
    }
}

/// Rendering layout style (legacy compatibility alias alongside `DiffMode`).
public enum DiffStyle: Sendable, Equatable {
    case unified
    case split

    public var mode: DiffMode {
        switch self {
        case .unified: .unified
        case .split: .split
        }
    }
}

/// Complete file diff with context hunks, status, optional source buffer, and copy/folding helpers (`crate::diff::model::FileDiff`).
public struct FileDiff: Sendable, Equatable {
    public var oldPath: String
    public var newPath: String
    public var status: FileStatus
    public var similarity: UInt8?
    public var oldMode: String?
    public var newMode: String?
    public var hunks: [DiffHunk]
    public var isBinary: Bool
    public var source: DiffSource?

    public var path: String { newPath.isEmpty || newPath == "/dev/null" ? oldPath : newPath }

    public var additionsCount: Int {
        hunks.reduce(0) { $0 + $1.additionsCount }
    }

    public var deletionsCount: Int {
        hunks.reduce(0) { $0 + $1.deletionsCount }
    }

    /// Syntax language name inferred from the file path.
    public var language: String? {
        Syntax.langForPath(path)
    }

    /// The only side that has content for an added, deleted, or one-sided text diff.
    public var soleSide: DiffSide? {
        switch status {
        case .added: return .new
        case .deleted: return .old
        case .modified:
            guard let source else { return nil }
            if source.old.isEmpty && !source.new.isEmpty {
                return .new
            }
            if source.new.isEmpty && !source.old.isEmpty { return .old }
            return nil
        case .renamed, .copied: return nil
        }
    }

    /// True if gap lines between or around hunks can be expanded from `source`.
    public var expandable: Bool {
        source != nil
    }

    /// Line `n` (1-based) of `side` from its stored whole text, returning `nil` when the diff
    /// has no stored whole texts (such as a parsed patch) or `n` is out of bounds (`FileDiff::side_text_line`).
    public func sideTextLine(side: DiffSide, line n: UInt32) -> String? {
        guard let src = source, n > 0, let idx = Int(exactly: n - 1) else { return nil }
        let primary = side == .old ? src.old : src.new
        return primary.indices.contains(idx) ? primary[idx] : nil
    }

    /// Unchanged line `old` of the old side (with `new` its number on the new side), from
    /// whichever whole text the diff has (`FileDiff::context_line`).
    public func contextLine(old: UInt32, new: UInt32) -> String? {
        guard let src = source else { return nil }
        if old > 0, let oi = Int(exactly: old - 1), src.old.indices.contains(oi) {
            return src.old[oi]
        }
        if new > 0, let ni = Int(exactly: new - 1), src.new.indices.contains(ni) {
            return src.new[ni]
        }
        return nil
    }

    /// How many lines the old side has, when the diff knows (`FileDiff::old_len`).
    public func oldLen() -> UInt32? {
        guard let source else { return nil }
        if !source.old.isEmpty || source.new.isEmpty || status == .added {
            return UInt32(clamping: source.old.count)
        }
        // Swift callers may supply only the new side of a modified patch.
        // Reconstruct the old length so unchanged gap lines remain readable.
        let estimated = Int64(source.new.count) - Int64(additionsCount) + Int64(deletionsCount)
        return UInt32(clamping: estimated)
    }

    /// Highest 1-based line number on the given side present in hunks or source.
    public func lastLine(side: DiffSide) -> UInt32 {
        var maxLine: UInt64 = 0
        for hunk in hunks {
            let end = hunk.endU64(on: side)
            if end > 0 {
                maxLine = max(maxLine, end - 1)
            }
            for l in hunk.lines {
                if let n = l.lineNumber(for: side) {
                    maxLine = max(maxLine, UInt64(n))
                }
            }
        }
        if let src = source {
            let count = (side == .old) ? src.old.count : src.new.count
            maxLine = max(maxLine, UInt64(max(0, count)))
        }
        return UInt32(min(UInt64(UInt32.max), maxLine))
    }

    /// Digit columns needed to display the largest line number across both sides.
    public var columns: Int {
        let maxN = max(lastLine(side: .old), lastLine(side: .new))
        return max(2, String(maxN).count)
    }

    /// Width in monospace columns, including lines that can be revealed from a folded gap.
    internal func textColumns(tabSize: Int) -> Int {
        let step = max(1, tabSize)
        func columns(_ line: String) -> Int {
            if !line.utf8.contains(9) { return line.unicodeScalars.count }
            return line.unicodeScalars.reduce(0) { col, scalar in
                col + (scalar == "\t" ? step - col % step : 1)
            }
        }
        var widest = 0
        for hunk in hunks {
            for line in hunk.lines { widest = max(widest, columns(line.text)) }
        }
        if let source {
            for line in source.old { widest = max(widest, columns(line)) }
            for line in source.new { widest = max(widest, columns(line)) }
        }
        return widest
    }

    /// Folds a single-hunk full-context diff around its changes with `context` lines each side
    /// (`FileDiff::fold`), preserving pairing and source texts for later gap expansion.
    public func fold(context: Int) -> FileDiff {
        guard let only = hunks.first, hunks.count == 1, !isBinary,
              only.firstU64(on: .old) <= 1, only.firstU64(on: .new) <= 1 else { return self }
        var copy = foldUnpaired(context: context)
        DiffPairs.pairLines(&copy.hunks)
        return copy
    }

    func foldUnpaired(context: Int) -> FileDiff {
        guard hunks.count == 1, !isBinary else { return self }
        let only = hunks[0]
        if only.firstU64(on: .old) > 1 || only.firstU64(on: .new) > 1 {
            return self
        }
        let ctx = max(0, context)
        let lines = only.lines
        var oldBytes = 0, newBytes = 0
        for line in lines {
            let bytes = line.text.utf8.count + (line.noNewline ? 0 : 1)
            if line.kind != .addition { oldBytes += bytes }
            if line.kind != .deletion { newBytes += bytes }
        }
        var oldStr = "", newStr = ""
        oldStr.reserveCapacity(oldBytes)
        newStr.reserveCapacity(newBytes)
        for line in lines {
            if line.kind != .addition {
                oldStr.append(line.text)
                if !line.noNewline { oldStr.append("\n") }
            }
            if line.kind != .deletion {
                newStr.append(line.text)
                if !line.noNewline { newStr.append("\n") }
            }
        }
        let newSrc = DiffSource(old: oldStr, new: newStr)

        var ranges: [(Int, Int)] = []
        for (i, l) in lines.enumerated() where l.kind != .context {
            let start = max(0, i - ctx)
            let (rawEnd, endOverflow) = i.addingReportingOverflow(ctx)
            let end = endOverflow ? (lines.count - 1) : min(lines.count - 1, rawEnd)
            if let lastIdx = ranges.indices.last {
                let (limit, limitOverflow) = ranges[lastIdx].1.addingReportingOverflow(1)
                if limitOverflow || start <= limit {
                    ranges[lastIdx].1 = max(ranges[lastIdx].1, end)
                    continue
                }
            }
            ranges.append((start, end))
        }
        var cursor = 0
        var oldBefore = 0
        var newBefore = 0
        var copy = self
        copy.hunks = ranges.map { start, end in
            while cursor < start {
                if lines[cursor].oldNumber != nil { oldBefore += 1 }
                if lines[cursor].newNumber != nil { newBefore += 1 }
                cursor += 1
            }
            let slice = Array(lines[start...end])
            let ob = oldBefore
            let nb = newBefore
            for line in slice {
                if line.oldNumber != nil { oldBefore += 1 }
                if line.newNumber != nil { newBefore += 1 }
            }
            cursor = end + 1
            let oc = oldBefore - ob
            let nc = newBefore - nb
            let os = oc == 0 ? ob : (ob == Int.max ? Int.max : ob + 1)
            let ns = nc == 0 ? nb : (nb == Int.max ? Int.max : nb + 1)
            return DiffHunk(
                section: FileDiff.findSection(in: newSrc.old, before: ob),
                oldStart: os,
                oldCount: oc,
                newStart: ns,
                newCount: nc,
                lines: slice
            )
        }
        copy.source = newSrc
        return copy
    }

    public init(
        oldPath: String,
        newPath: String,
        status: FileStatus = .modified,
        similarity: UInt8? = nil,
        oldMode: String? = nil,
        newMode: String? = nil,
        hunks: [DiffHunk],
        isBinary: Bool = false,
        source: DiffSource? = nil
    ) {
        self.oldPath = oldPath
        self.newPath = newPath
        self.status = status
        self.similarity = similarity
        self.oldMode = oldMode
        self.newMode = newMode
        self.hunks = hunks
        self.isBinary = isBinary
        self.source = source
    }

    /// Computes a structured context diff between two strings using linear-space `Myers`.
    public static func between(
        old: String,
        new: String,
        path: String = "file",
        context: Int = 3
    ) -> FileDiff {
        var diff = fromTexts(path: path, old: old, new: new, options: DiffOptions(context: max(0, context)))
        if old.isEmpty && !new.isEmpty {
            diff.status = .added
            diff.oldPath = "/dev/null"
        } else if new.isEmpty && !old.isEmpty {
            diff.status = .deleted
            diff.newPath = "/dev/null"
        }
        return diff
    }

    /// Computes a diff for a file whose path changed (a rename), was added (`oldPath == nil`),
    /// or was deleted (`newPath == nil`), configured with `options` (`FileDiff::between_with`).
    public static func betweenWith(
        oldPath: String?,
        newPath: String?,
        old: String,
        new: String,
        options: DiffOptions = .default
    ) -> FileDiff {
        let status: FileStatus
        let resolvedOldPath: String
        let resolvedNewPath: String
        switch (oldPath, newPath) {
        case (nil, let b):
            status = .added
            resolvedOldPath = "/dev/null"
            resolvedNewPath = b ?? ""
        case (let a?, nil):
            status = .deleted
            resolvedOldPath = a
            resolvedNewPath = "/dev/null"
        case (let a?, let b?) where a != b:
            status = .renamed(from: a)
            resolvedOldPath = a
            resolvedNewPath = b
        case (let a?, let b?):
            status = .modified
            resolvedOldPath = a
            resolvedNewPath = b
        }

        if old.utf8.contains(0) || new.utf8.contains(0) {
            return FileDiff(
                oldPath: resolvedOldPath,
                newPath: resolvedNewPath,
                status: status,
                hunks: [],
                isBinary: true,
                source: nil
            )
        }

        let source = DiffSource(old: old, new: new)
        let oldLines = source.old
        let newLines = source.new

        let missingOldBreak = !old.isEmpty && old.utf8.last != 10
        let missingNewBreak = !new.isEmpty && new.utf8.last != 10
        let (aIds, bIds) = intern(
            oldLines,
            newLines,
            missingOldBreak: missingOldBreak,
            missingNewBreak: missingNewBreak,
            ignoreEdgeWhitespace: options.ignoreEdgeWhitespace
        )
        let ops = Myers.diff(aIds, bIds)
        var hunks = buildContextHunks(
            oldLines: oldLines,
            newLines: newLines,
            ops: ops,
            context: max(0, options.context),
            missingOldBreak: missingOldBreak,
            missingNewBreak: missingNewBreak
        )
        DiffPairs.pairLines(&hunks)

        return FileDiff(
            oldPath: resolvedOldPath,
            newPath: resolvedNewPath,
            status: status,
            hunks: hunks,
            isBinary: false,
            source: source
        )
    }

    /// Computes a diff for two versions of the same path (`FileDiff::from_texts`).
    public static func fromTexts(
        path: String,
        old: String,
        new: String,
        context: Int = 3
    ) -> FileDiff {
        fromTextsWith(path: path, old: old, new: new, options: DiffOptions(context: max(0, context)))
    }

    /// Computes a diff for two versions of the same path configured with `options` (`FileDiff::from_texts_with`).
    public static func fromTexts(
        path: String,
        old: String,
        new: String,
        options: DiffOptions
    ) -> FileDiff {
        fromTextsWith(path: path, old: old, new: new, options: options)
    }

    /// Computes a diff for two versions of the same path configured with `options` (`FileDiff::from_texts_with`).
    public static func fromTextsWith(
        path: String,
        old: String,
        new: String,
        options: DiffOptions
    ) -> FileDiff {
        betweenWith(oldPath: path, newPath: path, old: old, new: new, options: options)
    }

    /// Builds a `FileDiff` when either `old` or `new` may be nil (`FileDiff::patch`).
    public static func patch(
        old: String?,
        new: String?,
        path: String,
        oldPath: String? = nil,
        context: Int = 3
    ) -> FileDiff {
        patch(old: old, new: new, path: path, oldPath: oldPath, options: DiffOptions(context: max(0, context)))
    }

    /// Builds a `FileDiff` when either `old` or `new` may be nil, configured with `options`.
    public static func patch(
        old: String?,
        new: String?,
        path: String,
        oldPath: String? = nil,
        options: DiffOptions
    ) -> FileDiff {
        if old == nil && new != nil {
            return betweenWith(oldPath: nil, newPath: path, old: "", new: new ?? "", options: options)
        } else if new == nil && old != nil {
            return betweenWith(oldPath: oldPath ?? path, newPath: nil, old: old ?? "", new: "", options: options)
        } else if let oldPath, oldPath != path {
            return betweenWith(oldPath: oldPath, newPath: path, old: old ?? "", new: new ?? "", options: options)
        }
        return betweenWith(oldPath: path, newPath: path, old: old ?? "", new: new ?? "", options: options)
    }

    /// Attaches a full `DiffSource` to a parsed patch for gap expansion (`fold`).
    public func withSource(_ source: DiffSource) -> FileDiff {
        var copy = self
        copy.source = source
        return copy
    }

    /// Word-level intra-line diff (`FileDiff.wordDiff`).
    public static func wordDiff(old: String, new: String) -> [(kind: DiffLineKind, text: String)] {
        DiffWords.wordDiff(old: old, new: new)
    }

    /// Parses a unified diff (`git diff` / `diff -u`) string into `FileDiff` values.
    public static func parseUnified(_ patch: String) -> [FileDiff] {
        parse(patch)
    }

    /// Parses a unified diff (`git diff` / `diff -u`) string into `FileDiff` values (`FileDiff::parse`).
    public static func parse(_ patch: String) -> [FileDiff] {
        var files = parseUnpaired(patch)
        for i in files.indices { DiffPairs.pairLines(&files[i].hunks) }
        return files
    }

    static func parseUnpaired(_ patch: String) -> [FileDiff] {
        let lines = DiffSourceLines(patch)
        var files: [FileDiff] = []
        var cur: FileDiff? = nil
        var inHeader = false

        func flushCur() {
            guard var f = cur else { return }
            cur = nil
            if f.status == .modified {
                if f.oldPath == "/dev/null" {
                    f.status = .added
                } else if f.newPath == "/dev/null" {
                    f.status = .deleted
                } else if !f.oldPath.isEmpty && !f.newPath.isEmpty && f.oldPath != f.newPath {
                    f.status = .renamed(from: f.oldPath)
                }
            }
            files.append(f)
        }

        func stripGitPrefix(_ raw: String) -> String {
            let p = unquoteGitPath(raw)
            if p.hasPrefix("a/") || p.hasPrefix("b/") {
                return String(p.dropFirst(2))
            }
            return p
        }

        func pathOf(_ raw: String) -> String {
            let s: String = if raw.hasPrefix("\"") {
                raw
            } else {
                raw.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? raw
            }
            let trimmed = String(s.reversed().drop(while: { $0.isWhitespace }).reversed())
            if trimmed == "/dev/null" {
                return "/dev/null"
            }
            return stripGitPrefix(trimmed)
        }

        func applyHeaderLine(_ f: inout FileDiff, _ l: String) {
            func afterPrefix(_ p: String) -> String? {
                guard l.hasPrefix(p) else { return nil }
                return String(l.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            }
            if let m = afterPrefix("old mode ") {
                f.oldMode = m
            } else if let m = afterPrefix("new mode ") {
                f.newMode = m
            } else if let m = afterPrefix("new file mode ") {
                f.newMode = m
                f.status = .added
                f.oldPath = "/dev/null"
            } else if let m = afterPrefix("deleted file mode ") {
                f.oldMode = m
                f.status = .deleted
                f.newPath = "/dev/null"
            } else if let p = afterPrefix("rename from ") {
                let u = unquoteGitPath(p)
                f.oldPath = u
                f.status = .renamed(from: u)
            } else if let p = afterPrefix("rename to ") {
                f.newPath = unquoteGitPath(p)
                if case .renamed = f.status {} else {
                    f.status = .renamed(from: f.oldPath)
                }
            } else if let p = afterPrefix("copy from ") {
                f.oldPath = unquoteGitPath(p)
                f.status = .copied
            } else if let p = afterPrefix("copy to ") {
                f.newPath = unquoteGitPath(p)
                f.status = .copied
            } else if let s = afterPrefix("similarity index ") {
                let digits = s.hasSuffix("%") ? String(s.dropLast()) : s
                f.similarity = UInt8(digits)
            } else if let rest = afterPrefix("index ") {
                if let sp = rest.firstIndex(of: " ") {
                    let mode = String(rest[rest.index(after: sp)...])
                    if f.oldMode == nil { f.oldMode = mode }
                    if f.newMode == nil { f.newMode = mode }
                }
            } else if l.hasPrefix("Binary files ") || l == "GIT binary patch" {
                f.isBinary = true
            }
        }

        func parseHunkBody(
            header: String,
            parsed: (oldStart: UInt32, oldCount: UInt32, newStart: UInt32, newCount: UInt32, section: String?),
            startIndex: Int
        ) -> (DiffHunk, Int) {
            @inline(__always)
            func firstLine(_ start: UInt32, _ count: UInt32) -> UInt32 {
                if count == 0 {
                    return start == UInt32.max ? UInt32.max : start + 1
                }
                return max(1, start)
            }
            @inline(__always)
            func saturatingInc(_ v: UInt32) -> UInt32 {
                v == UInt32.max ? UInt32.max : v + 1
            }

            var oldNum = firstLine(parsed.oldStart, parsed.oldCount)
            var newNum = firstLine(parsed.newStart, parsed.newCount)
            var oldLeft = parsed.oldCount
            var newLeft = parsed.newCount
            var outLines: [DiffLine] = []
            var idx = startIndex
            while idx < lines.count {
                let l = lines[idx]
                if l.hasPrefix("\\") {
                    if !outLines.isEmpty {
                        outLines[outLines.count - 1].noNewline = true
                    }
                    idx += 1
                    continue
                }
                if oldLeft == 0 && newLeft == 0 {
                    break
                }
                let firstByte = l.utf8.first
                let kind: DiffLineKind
                let bodyText: String
                if firstByte == UInt8(ascii: " ") {
                    kind = .context
                    bodyText = String(l.dropFirst())
                } else if l.isEmpty && idx + 1 < lines.count {
                    kind = .context
                    bodyText = ""
                } else if firstByte == UInt8(ascii: "-") && oldLeft > 0 {
                    kind = .deletion
                    bodyText = String(l.dropFirst())
                } else if firstByte == UInt8(ascii: "+") && newLeft > 0 {
                    kind = .addition
                    bodyText = String(l.dropFirst())
                } else {
                    break
                }

                switch kind {
                case .context:
                    guard oldLeft > 0 && newLeft > 0 else {
                        let hunk = DiffHunk(
                            header: header,
                            section: parsed.section,
                            oldStart: Int(clamping: parsed.oldStart),
                            oldCount: Int(clamping: parsed.oldCount - oldLeft),
                            newStart: Int(clamping: parsed.newStart),
                            newCount: Int(clamping: parsed.newCount - newLeft),
                            lines: outLines
                        )
                        return (hunk, idx)
                    }
                    oldLeft -= 1
                    newLeft -= 1
                    outLines.append(DiffLine(
                        kind: .context,
                        oldNumber: Int(clamping: oldNum),
                        newNumber: Int(clamping: newNum),
                        text: bodyText
                    ))
                    oldNum = saturatingInc(oldNum)
                    newNum = saturatingInc(newNum)
                case .deletion:
                    oldLeft -= 1
                    outLines.append(DiffLine(
                        kind: .deletion,
                        oldNumber: Int(clamping: oldNum),
                        newNumber: nil,
                        text: bodyText
                    ))
                    oldNum = saturatingInc(oldNum)
                case .addition:
                    newLeft -= 1
                    outLines.append(DiffLine(
                        kind: .addition,
                        oldNumber: nil,
                        newNumber: Int(clamping: newNum),
                        text: bodyText
                    ))
                    newNum = saturatingInc(newNum)
                }
                idx += 1
            }
            let hunk = DiffHunk(
                header: header,
                section: parsed.section,
                oldStart: Int(clamping: parsed.oldStart),
                oldCount: Int(clamping: parsed.oldCount - oldLeft),
                newStart: Int(clamping: parsed.newStart),
                newCount: Int(clamping: parsed.newCount - newLeft),
                lines: outLines
            )
            return (hunk, idx)
        }

        var i = 0
        while i < lines.count {
            let l = lines[i]
            if l.hasPrefix("diff --git ") {
                flushCur()
                let rest = String(l.dropFirst("diff --git ".count))
                let parts = parseGitDiffPaths(rest)
                cur = FileDiff(oldPath: parts.old, newPath: parts.new, hunks: [])
                inHeader = true
                i += 1
                continue
            }
            if l.hasPrefix("--- "),
               i + 1 < lines.count, lines[i + 1].hasPrefix("+++ "),
               i + 2 < lines.count, lines[i + 2].hasPrefix("@@ ") {
                let a = pathOf(String(l.dropFirst(4)))
                let b = pathOf(String(lines[i + 1].dropFirst(4)))
                if var f = cur, inHeader {
                    f.oldPath = a
                    f.newPath = b
                    cur = f
                } else {
                    flushCur()
                    cur = FileDiff(oldPath: a, newPath: b, hunks: [])
                }
                inHeader = false
                i += 2
                continue
            }
            if cur != nil {
                if l.hasPrefix("@@ "), let parsed = parseHunkHeader(l) {
                    inHeader = false
                    let (hunk, nextIdx) = parseHunkBody(header: l, parsed: parsed, startIndex: i + 1)
                    cur?.hunks.append(hunk)
                    i = nextIdx
                    continue
                } else if inHeader {
                    applyHeaderLine(&cur!, l)
                }
            }
            i += 1
        }
        flushCur()
        return files
    }

    /// Reconstructs plain file text for the specified side (when `source` is present, returns full source; else reconstructs from hunks).
    public func text(side: DiffSide) -> String {
        if let src = source {
            let lines = (side == .old) ? src.old : src.new
            return lines.joined(separator: "\n")
        }
        var out: [String] = []
        for h in hunks {
            for l in h.lines {
                switch (side, l.kind) {
                case (.old, .context), (.old, .deletion):
                    out.append(l.text)
                case (.new, .context), (.new, .addition):
                    out.append(l.text)
                default:
                    break
                }
            }
        }
        return out.joined(separator: "\n")
    }

    /// Flattens hunks to clean copyable text (`includeRemoved: false` copies only `new` / `context` lines).
    public func copyableText(includeRemoved: Bool = false) -> String {
        var out: [String] = []
        for h in hunks {
            for l in h.lines {
                if l.kind == .deletion && !includeRemoved { continue }
                out.append(l.text)
            }
        }
        return out.joined(separator: "\n")
    }

    // MARK: Interning, Section Detection & Context Hunk Builder

    private static func trimAsciiEdgeWhitespace(_ s: String) -> Substring {
        var lo = s.startIndex
        var hi = s.endIndex
        while lo < hi {
            let b = s.utf8[lo]
            if b == 0x20 || b == 0x09 {
                lo = s.utf8.index(after: lo)
            } else {
                break
            }
        }
        while hi > lo {
            let prev = s.utf8.index(before: hi)
            let b = s.utf8[prev]
            if b == 0x20 || b == 0x09 {
                hi = prev
            } else {
                break
            }
        }
        return s[lo..<hi]
    }

    private static func intern(
        _ old: DiffSourceLines,
        _ new: DiffSourceLines,
        missingOldBreak: Bool,
        missingNewBreak: Bool,
        ignoreEdgeWhitespace: Bool = false
    ) -> ([Int], [Int]) {
        var table: [DiffByteKey: Int] = [:]
        table.reserveCapacity(old.count + new.count)
        func idFor(_ s: String) -> Int {
            let key = DiffByteKey(text: ignoreEdgeWhitespace ? trimAsciiEdgeWhitespace(s) : s[...])
            if let id = table[key] { return id }
            let next = table.count
            table[key] = next
            return next
        }
        func ids(_ lines: DiffSourceLines, missingBreak: Bool) -> [Int] {
            var ids = lines.map(idFor)
            // Interned IDs are nonnegative. Use their complement for the unterminated last line.
            if missingBreak, !ids.isEmpty { ids[ids.count - 1] = ~ids[ids.count - 1] }
            return ids
        }
        return (ids(old, missingBreak: missingOldBreak), ids(new, missingBreak: missingNewBreak))
    }

    private static func findSection(in lines: DiffSourceLines, before index: Int) -> String? {
        let end = min(index, lines.count)
        let start = max(0, end - 2000)
        var i = end - 1
        while i >= start {
            let line = lines[i]
            if let first = line.unicodeScalars.first, first.properties.isAlphabetic || first == "_" || first == "$" {
                var scalars = line.unicodeScalars
                while scalars.last?.properties.isWhitespace == true { scalars.removeLast() }
                return String(scalars.prefix(80))
            }
            if i == start { break }
            i -= 1
        }
        return nil
    }

    private static func buildContextHunks(
        oldLines: DiffSourceLines,
        newLines: DiffSourceLines,
        ops: [MyersOp],
        context: Int,
        missingOldBreak: Bool,
        missingNewBreak: Bool
    ) -> [DiffHunk] {
        // Track only changes. Expanding every equal run would allocate storage
        // proportional to an entire file even for a one-line insertion.
        struct Change {
            let old: Int
            let new: Int
            var oldEnd: Int
            var newEnd: Int
        }
        var changes: [Change] = []
        var old = 0
        var new = 0
        for op in ops {
            if case .equal(let count) = op {
                old += count
                new += count
                continue
            }
            if changes.last?.oldEnd != old || changes.last?.newEnd != new {
                changes.append(.init(old: old, new: new, oldEnd: old, newEnd: new))
            }
            if case .delete(let count) = op { old += count }
            if case .insert(let count) = op { new += count }
            let last = changes.count - 1
            changes[last].oldEnd = old
            changes[last].newEnd = new
        }
        let join = context > Int.max / 2 ? Int.max : context * 2
        var hunks: [DiffHunk] = []
        var first = 0
        while first < changes.count {
            var last = first
            while last + 1 < changes.count, changes[last + 1].old - changes[last].oldEnd <= join { last += 1 }
            let pad = min(context, changes[first].old)
            let os = changes[first].old - pad
            let ns = changes[first].new - pad
            let end = changes[last].oldEnd + min(context, oldLines.count - changes[last].oldEnd)
            var i = os
            var j = ns
            var lines: [DiffLine] = []
            func contextTo(_ limit: Int) {
                while i < limit {
                    lines.append(.init(kind: .context, oldNumber: i + 1, newNumber: j + 1, text: oldLines[i],
                                       noNewline: missingOldBreak && i + 1 == oldLines.count))
                    i += 1
                    j += 1
                }
            }
            for change in changes[first...last] {
                contextTo(change.old)
                for n in change.old..<change.oldEnd {
                    lines.append(.init(kind: .deletion, oldNumber: n + 1, newNumber: nil, text: oldLines[n],
                                       noNewline: missingOldBreak && n + 1 == oldLines.count))
                }
                for n in change.new..<change.newEnd {
                    lines.append(.init(kind: .addition, oldNumber: nil, newNumber: n + 1, text: newLines[n],
                                       noNewline: missingNewBreak && n + 1 == newLines.count))
                }
                i = change.oldEnd
                j = change.newEnd
            }
            contextTo(end)
            hunks.append(.init(section: findSection(in: oldLines, before: os),
                               oldStart: i == os ? os : os + 1, oldCount: i - os,
                               newStart: j == ns ? ns : ns + 1, newCount: j - ns, lines: lines))
            first = last + 1
        }
        return hunks
    }

    private static func unquoteGitPath(_ p: String) -> String {
        guard p.hasPrefix("\"") && p.hasSuffix("\"") && p.count >= 2 else { return p }
        let inner = p.dropFirst().dropLast()
        let raw = Array(inner.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(raw.count)
        var idx = 0
        while idx < raw.count {
            let c = raw[idx]
            idx += 1
            if c != UInt8(ascii: "\\") {
                out.append(c)
                continue
            }
            guard idx < raw.count else {
                out.append(UInt8(ascii: "\\"))
                break
            }
            let esc = raw[idx]
            idx += 1
            switch esc {
            case UInt8(ascii: "n"): out.append(UInt8(ascii: "\n"))
            case UInt8(ascii: "t"): out.append(UInt8(ascii: "\t"))
            case UInt8(ascii: "r"): out.append(UInt8(ascii: "\r"))
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var val = Int(esc - UInt8(ascii: "0"))
                for _ in 0..<2 {
                    if idx < raw.count, raw[idx] >= UInt8(ascii: "0"), raw[idx] <= UInt8(ascii: "7") {
                        val = val * 8 + Int(raw[idx] - UInt8(ascii: "0"))
                        idx += 1
                    } else {
                        break
                    }
                }
                out.append(UInt8(truncatingIfNeeded: val))
            default:
                out.append(esc)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func quotedEnd(_ s: String) -> String.Index? {
        var escaped = false
        var idx = s.index(after: s.startIndex)
        while idx < s.endIndex {
            let ch = s[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                return s.index(after: idx)
            }
            idx = s.index(after: idx)
        }
        return nil
    }

    private static func stripAB(_ p: String) -> String {
        let u = unquoteGitPath(p)
        if u.hasPrefix("a/") || u.hasPrefix("b/") {
            return String(u.dropFirst(2))
        }
        return u
    }

    private static func parseGitDiffPaths(_ s: String) -> (old: String, new: String) {
        if s.hasPrefix("\""), let end = quotedEnd(s) {
            let a = stripAB(String(s[..<end]))
            let tail = String(s[end...]).trimmingCharacters(in: .whitespaces)
            let b = stripAB(tail)
            return (a, b)
        }
        let utf8 = Array(s.utf8)
        let half = utf8.count / 2
        if utf8.count % 2 == 1, utf8[half] == UInt8(ascii: " "),
           let midIdx = s.utf8.index(s.utf8.startIndex, offsetBy: half, limitedBy: s.utf8.endIndex),
           let nextIdx = s.utf8.index(after: midIdx) as String.Index? {
            let left = String(s[..<midIdx])
            let right = String(s[nextIdx...])
            if left.hasPrefix("a/"), right.hasPrefix("b/"), left.dropFirst(2) == right.dropFirst(2) {
                return (stripAB(left), stripAB(right))
            }
        }
        let markers = [s.range(of: " b/"), s.range(of: " \"b/")].compactMap { $0 }
        if let bRange = markers.min(by: { $0.lowerBound < $1.lowerBound }) {
            let old = stripAB(String(s[..<bRange.lowerBound]))
            let new = stripAB(String(s[s.index(after: bRange.lowerBound)...]))
            return (old, new)
        }
        return ("", "")
    }

    private static func parseHunkHeader(_ line: String) -> (oldStart: UInt32, oldCount: UInt32, newStart: UInt32, newCount: UInt32, section: String?)? {
        guard line.hasPrefix("@@ -") else { return nil }
        let rest = line.dropFirst(4)
        guard let endAt = rest.range(of: " @@") else { return nil }
        let ranges = rest[..<endAt.lowerBound]
        let after = String(rest[endAt.upperBound...]).trimmingCharacters(in: .whitespaces)
        let section = after.isEmpty ? nil : after

        guard let plusAt = ranges.range(of: " +") else { return nil }
        let oldStr = ranges[..<plusAt.lowerBound]
        let newStr = ranges[plusAt.upperBound...]

        func parseRange(_ raw: Substring) -> (UInt32, UInt32)? {
            if let comma = raw.firstIndex(of: ",") {
                guard let start = UInt32(raw[..<comma]),
                      let count = UInt32(raw[raw.index(after: comma)...]) else { return nil }
                return (start, count)
            }
            guard let start = UInt32(raw) else { return nil }
            return (start, 1)
        }
        guard let (os, oc) = parseRange(oldStr),
              let (ns, nc) = parseRange(newStr) else { return nil }
        return (os, oc, ns, nc, section)
    }
}

// MARK: - Interactive Diff State (`rune_kit::diff::state`)

/// Visual layout mode of `DiffState` (`crate::diff::state::DiffMode`).
public enum DiffMode: String, Sendable, Equatable, Hashable, Codable {
    case unified
    case split
}

/// Folded header display mode (`crate::diff::view::line_info::FoldRow`).
public enum DiffFoldRow: Sendable, Equatable, Hashable {
    case summary
    case lineInfo
}

/// Gap expansion direction (`crate::diff::state::Expand`).
public enum DiffExpand: Sendable, Equatable, Hashable {
    case up
    case down
    case all
}

/// Point inside a diff selection (`crate::diff::state::LineRef`).
public struct DiffLineRef: LinePoint, Comparable {
    public var side: DiffSide
    public var line: UInt32

    public init(side: DiffSide, line: UInt32) {
        self.side = side
        self.line = line
    }

    public func joins(with other: DiffLineRef) -> Bool {
        // DiffState scopes each gesture to its file. Both sides of that file can join.
        true
    }

    public static func < (lhs: DiffLineRef, rhs: DiffLineRef) -> Bool {
        if lhs.side != rhs.side {
            return lhs.side == .old
        }
        return lhs.line < rhs.line
    }
}

/// Selected lines in gesture order (`crate::diff::state::LineRange`).
public struct DiffLineRange: Sendable, Equatable, Hashable {
    public var file: Int
    public var start: DiffLineRef
    public var end: DiffLineRef

    public init(file: Int = 0, start: DiffLineRef, end: DiffLineRef) {
        self.file = file
        self.start = start
        self.end = end
    }

    public init?(file: Int = 0, from range: LineRange<DiffLineRef>?) {
        guard let range else { return nil }
        self.init(file: file, start: range.start, end: range.end)
    }

    /// Tests a range on one side by line number. DiffState resolves cross-side ranges by row.
    public func contains(_ ref: DiffLineRef) -> Bool {
        if ref == start || ref == end { return true }
        guard start.side == end.side, ref.side == start.side else { return false }
        return (min(start.line, end.line)...max(start.line, end.line)).contains(ref.line)
    }

    /// Single-line selection range (`LineRange::line`).
    public static func line(_ ref: DiffLineRef) -> DiffLineRange {
        line(ref, file: 0)
    }

    public static func line(_ ref: DiffLineRef, file: Int) -> DiffLineRange {
        DiffLineRange(file: file, start: ref, end: ref)
    }
}

/// Changes during selection, its final value, or a second click on the sole selected line.
public enum DiffSelectPhase: Sendable, Equatable {
    case active(DiffLineRange?)
    case ended(DiffLineRange?)
    case singleLineReclick(DiffLineRange)
}

public struct DiffSelectEvent: Sendable, Equatable {
    public let file: Int
    public let phase: DiffSelectPhase

    public init(file: Int, phase: DiffSelectPhase) {
        self.phase = phase
        switch phase {
        case .active(let range), .ended(let range): self.file = range?.file ?? file
        case .singleLineReclick(let range): self.file = range.file
        }
    }
}

/// Inline review comment attached to a line (`crate::diff::state::Annotation`).
public struct DiffAnnotation: Sendable, Equatable, Hashable {
    public var id: String
    public var file: Int
    public var side: DiffSide
    public var line: UInt32
    public var author: String?
    public var body: String

    public init(id: String, file: Int = 0, side: DiffSide, line: UInt32, author: String? = nil, body: String) {
        self.id = id
        self.file = file
        self.side = side
        self.line = line
        self.author = author
        self.body = body
    }
}

/// Collapsed gap between two context hunks (or file start/end) (`crate::diff::state::Gap`).
public struct DiffGap: Sendable, Equatable, Hashable {
    public var index: Int
    public var oldStart: Int
    public var oldEnd: Int
    public var newStart: Int
    public var newEnd: Int
    public var atStart: Bool
    public var atEnd: Bool

    public var count: Int {
        max(oldEnd - oldStart, newEnd - newStart)
    }

    public var canStep: Bool {
        count > DiffLayout.expandStep
    }
}

/// Constants matching `crate::diff::state` pixel metrics.
public enum DiffLayout {
    public static let expandStep = 20
    public static let lineHeight: Float = 20
    public static let headerHeight: Float = 44
    public static let gapHeight: Float = 32
    public static let noteHeight: Float = 40
    fileprivate static let columnAdvance: Float = 7.8
    fileprivate static let barWidth: Float = 3
    fileprivate static let expandUpIcon = SVGIcon(viewBox: 16, paths: ["M4.5 9.5L8 6L11.5 9.5"], strokeWidth: 1.25)
    fileprivate static let expandDownIcon = SVGIcon(viewBox: 16, paths: ["M4.5 6.5L8 10L11.5 6.5"], strokeWidth: 1.25)
    fileprivate static let expandAllIcon = SVGIcon(viewBox: 16, paths: ["M5 5.5L8 2.5L11 5.5M5 10.5L8 13.5L11 10.5"], strokeWidth: 1.25)
    fileprivate static let lineInfoUpIcon = SVGIcon(viewBox: 16, body: #"<path fill="currentColor" d="M3.47 5.47a.75.75 0 0 1 1.06 0L8 8.94l3.47-3.47a.75.75 0 1 1 1.06 1.06l-4 4a.75.75 0 0 1-1.06 0l-4-4a.75.75 0 0 1 0-1.06"/>"#)
    fileprivate static let lineInfoDownIcon = SVGIcon(viewBox: 16, body: #"<g transform="matrix(1 0 0 -1 0 16)"><path fill="currentColor" d="M3.47 5.47a.75.75 0 0 1 1.06 0L8 8.94l3.47-3.47a.75.75 0 1 1 1.06 1.06l-4 4a.75.75 0 0 1-1.06 0l-4-4a.75.75 0 0 1 0-1.06"/></g>"#)
    fileprivate static let lineInfoAllIcon = SVGIcon(viewBox: 16, body: #"<path fill="currentColor" d="M11.47 9.47a.75.75 0 1 1 1.06 1.06l-4 4a.75.75 0 0 1-1.06 0l-4-4a.75.75 0 1 1 1.06-1.06L8 12.94zM7.526 1.418a.75.75 0 0 1 1.004.052l4 4a.75.75 0 1 1-1.06 1.06L8 3.06 4.53 6.53a.75.75 0 1 1-1.06-1.06l4-4z"/>"#)
    static let commentIcon = SVGIcon(viewBox: 16, paths: ["M8 4V12M4 8H12"], strokeWidth: 1.5)
    // The same 12-point glyph centered in its 16-point button canvas.
    static let commentButtonIcon = SVGIcon(viewBox: 16, paths: ["M8 5V11M5 8H11"], strokeWidth: 1.125)
    fileprivate static let codeLeading: Float = 12
    fileprivate static let codeTrailing: Float = 24

    fileprivate static func numberWidth(_ digits: Int, advance: Float = columnAdvance) -> Float {
        (Float(max(3, digits)) * advance + 16).rounded(.up)
    }
}

/// Single flattened virtualized row emitted by `DiffState.rows()` (`crate::diff::state::Row`).
public enum DiffRow: Sendable, Equatable {
    case gap(DiffGap)
    case unified(DiffLine, intraOld: [Range<Int>] = [], intraNew: [Range<Int>] = [])
    case splitPair(old: DiffLine, new: DiffLine, oldChanged: [Range<Int>], newChanged: [Range<Int>])
    case splitOnly(DiffLine)
    case annotation(DiffAnnotation)
    case splitAnnotations(owner: DiffLineRef, old: [DiffAnnotation], new: [DiffAnnotation])

    public var baseHeight: Float {
        switch self {
        case .gap: DiffLayout.gapHeight
        case .unified, .splitPair, .splitOnly: DiffLayout.lineHeight
        case .annotation: DiffLayout.noteHeight
        case let .splitAnnotations(_, old, new): Float(max(old.count, new.count)) * DiffLayout.noteHeight
        }
    }

    func line(on side: DiffSide) -> DiffLine? {
        switch self {
        case .gap, .annotation, .splitAnnotations:
            return nil
        case .unified(let line, _, _), .splitOnly(let line):
            return line.lineNumber(for: side) == nil ? nil : line
        case let .splitPair(old, new, _, _):
            return side == .old ? old : new
        }
    }

    public func lineRef(for mode: DiffMode, preferredSide: DiffSide? = nil) -> DiffLineRef? {
        func ref(on side: DiffSide) -> DiffLineRef? {
            line(on: side)?.lineNumber(for: side).map { DiffLineRef(side: side, line: $0) }
        }
        let side = preferredSide ?? .new
        if let preferred = ref(on: side) { return preferred }
        if mode == .split && preferredSide != nil { return nil }
        return ref(on: side == .old ? .new : .old)
    }
}

struct GapExpansion: Sendable, Equatable, Hashable {
    var top: Int = 0
    var bottom: Int = 0
}

struct DiffFileUI: Sendable, Equatable, Hashable {
    var collapsed: Bool = false
    var expansions: [Int: GapExpansion] = [:]
    var pending: [Int: DiffGapReveal] = [:]
    var expandedGaps: Set<Int> = []
}

private struct DiffRowStyle: Equatable {
    let lexerGeneration = Syntax.webReadyGeneration()
    let kit: Kit
    let look: DiffLook
    let syntaxTheme: SyntaxTheme
    let codeFont: TextStyle
    let labelsVersion: UInt64
    let highlighter: Data
    let highlightVersion: UUID
    let pixelScale: Float
    let wrap: Bool
    let forcedMode: DiffMode?
    let hasComment: Bool
    let columnAdvance: Float
}

private struct DiffRowAppearance: Equatable {
    let styleVersion: UUID
    let indexVersion: UUID
    let selected: Bool
    let marked: Bool
    let touchSelectCode: Bool
    let trailingSpaceOnDoubleClick: Bool
    let keyboardEnabled: Bool
    let cursor: DiffSide?
    let lineVersions: DiffHighlightVersions
    let highlights: DiffRowHighlights
    let canCommentOld: Bool
    let canCommentNew: Bool
    let position: Int
    let count: Int
}

private final class DiffViewportMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Float = DiffLayout.lineHeight
    private var width: Float = 0
    private var header: Float = DiffLayout.headerHeight
    private var sticky = true
    private var scale: Float = 1
    private var firstAnchor: (row: String, resetOrigin: Bool)?

    func stageFirstAnchor(_ key: String?, resetOrigin: Bool = false) {
        lock.withLock { firstAnchor = key.map { ($0, resetOrigin) } }
    }

    var hasFirstAnchor: Bool { lock.withLock { firstAnchor != nil } }

    func takeFirstAnchor() -> (row: String, resetOrigin: Bool)? {
        lock.withLock {
            defer { firstAnchor = nil }
            return firstAnchor
        }
    }

    var textScale: Float { lock.withLock { scale } }

    func setHeader(height: Float, sticky: Bool, scale: Float) {
        lock.withLock {
            self.scale = scale
            header = max(0, height)
            self.sticky = sticky
        }
    }

    var headerHeight: Float { lock.withLock { header } }
    var coveredHeight: Float { lock.withLock { sticky ? header : 0 } }

    var viewportWidth: Float {
        get { lock.withLock { width } }
        set { lock.withLock { width = max(0, newValue) } }
    }

    func get() -> Float {
        lock.withLock { value }
    }

    func set(_ h: Float) {
        lock.withLock { value = h > 0 ? h : DiffLayout.lineHeight }
    }
}

// A structural edit replaces the cache on that DiffState value. Unedited copies, scrolls,
// selections, and alternate-mode views can share their immutable row indexes.
private final class DiffRowCache: @unchecked Sendable {
    private let lock = NSLock()
    private var byMode: [DiffMode: DiffRowIndex] = [:]

    private var lastStyle: (value: DiffRowStyle, version: UUID)?

    func styleVersion(for value: DiffRowStyle) -> UUID {
        lock.withLock {
            if let lastStyle, lastStyle.value == value { return lastStyle.version }
            let version = UUID()
            lastStyle = (value, version)
            return version
        }
    }

    func index(for state: DiffState) -> DiffRowIndex {
        lock.lock()
        defer { lock.unlock() }
        let opposite: DiffMode = state.mode == .split ? .unified : .split
        if let alternate = byMode[opposite], alternate.allocatedBytes > DiffRowIndex.maxAlternateBytes {
            byMode.removeValue(forKey: opposite)
        }
        if let existing = byMode[state.mode] { return existing }
        let index = DiffRowIndex(state)
        byMode[state.mode] = index
        return index
    }

    func cached(_ mode: DiffMode) -> DiffRowIndex? {
        lock.withLock { byMode[mode] }
    }

    func clearAlternate(_ mode: DiffMode) {
        let alternate: DiffMode = mode == .split ? .unified : .split
        _ = lock.withLock { byMode.removeValue(forKey: alternate) }
    }
}

struct DiffRowIndex: Sendable {
    enum Kind: Sendable {
        case header, binary, empty, line(Int)
    }

    struct Entry: Sendable {
        let kind: Kind
        let identity: DiffRowIdentity
        var key: String { identity.string }
        var file: Int { identity.file }
    }

    struct GapLocation: Sendable {
        let number: UInt32
        let row: Int
    }

    struct Section: Sendable {
        let rows: [DiffRow]
        let first: Int
        let firstBody: Int
        let lineIndex: [DiffLineRef: Int]
        let gaps: [GapLocation]
        let editRow: Int?
        let monotonic: Bool
        let estimatedTop: Float
        let linesBefore: Int
        let digits: Int
        let additions: Int
        let deletions: Int
    }

    let version = UUID()
    var sections: [Section] = []
    var entries: [Entry] = []
    var withoutHeaders: [Entry] = []
    var hunks: [Int] = []
    private(set) var keysRevision: UInt64 = 0

    // Reveal a whole number of preceding model rows, as in Rune's reveal_below_header.
    func anchorBelowHeader(for row: Int, lineHeight: Float = DiffLayout.lineHeight,
                           headerHeight: Float = DiffLayout.headerHeight, textScale: Float = 1) -> Int {
        guard !entries.isEmpty else { return 0 }
        var top = min(max(0, row), entries.count - 1)
        var room: Float = 0
        while top > 0 && room < headerHeight {
            if case .header = entries[top].kind { break }
            top -= 1
            room += estimatedHeight(at: top, lineHeight: lineHeight, headerHeight: headerHeight, textScale: textScale)
        }
        return top
    }

    func estimatedHeight(at row: Int, lineHeight: Float = DiffLayout.lineHeight,
                         headerHeight: Float = DiffLayout.headerHeight, textScale: Float = 1) -> Float {
        guard entries.indices.contains(row) else { return lineHeight }
        let entry = entries[row]
        switch entry.kind {
        case .header: return headerHeight
        case .empty, .binary: return DiffLayout.noteHeight * textScale
        case .line(let local):
            guard sections.indices.contains(entry.file),
                  sections[entry.file].rows.indices.contains(local) else { return lineHeight }
            let model = sections[entry.file].rows[local]
            switch model {
            case .unified, .splitPair, .splitOnly:
                return lineHeight
            case .gap, .annotation, .splitAnnotations:
                return model.baseHeight * textScale
            }
        }
    }

    /// An entry can point at a gap or annotation as well as a code line.
    func codeRow(for entry: Entry) -> DiffRow? {
        guard case let .line(local) = entry.kind else { return nil }
        let row = sections[entry.file].rows[local]
        switch row {
        case .unified, .splitPair, .splitOnly: return row
        case .gap, .annotation, .splitAnnotations: return nil
        }
    }

    private(set) var allocatedBytes = 0
    static let maxAlternateBytes = 64 * 1024 * 1024

    private struct Plan {
        let rows: [DiffRow]
        let hunkRows: [Int]
        let note: Bool
    }

    /// Compute the expanded rows first so both entry vectors, including
    /// the Swift headerless variant, reserve the actual number of rows.
    init(_ state: DiffState) {
        let annotations = Dictionary(grouping: state.annotations, by: { $0.file })
        var plans: [Plan?] = []
        plans.reserveCapacity(state.files.count)
        var bodyCount = 0, fileCount = 0, hunkCount = 0
        for (file, diff) in state.files.enumerated() {
            if let only = state.only, only != file {
                plans.append(nil)
                continue
            }
            var hunkRows: [Int] = []
            hunkRows.reserveCapacity(diff.hunks.count)
            var rows = state.makeRows(file: file, annotations: annotations[file] ?? [], hunkRows: &hunkRows)
            if !state.collapsed(file: file) { state.appendEditRows(file: file, rows: &rows) }
            // A split pair can consume two source lines. Discard excess
            // capacity once, before either mode enters the shared cache.
            if rows.capacity > rows.count { rows = rows.map { $0 } }
            let note = rows.isEmpty && !state.collapsed(file: file)
            fileCount += 1
            bodyCount += note ? 1 : rows.count
            hunkCount += hunkRows.count
            plans.append(Plan(rows: rows, hunkRows: hunkRows, note: note))
        }
        entries.reserveCapacity(fileCount + bodyCount)
        withoutHeaders.reserveCapacity(bodyCount)
        sections.reserveCapacity(state.files.count)
        hunks.reserveCapacity(hunkCount)

        var estimatedTop: Float = 0
        var linesBefore = 0
        for (file, diff) in state.files.enumerated() {
            let first = entries.count
            let firstBody = withoutHeaders.count
            let digits = state.digits(file: file)
            guard let plan = plans[file] else {
                sections.append(Section(rows: [], first: first, firstBody: firstBody, lineIndex: [:],
                                        gaps: [], editRow: nil, monotonic: true, estimatedTop: estimatedTop,
                                        linesBefore: linesBefore, digits: digits, additions: 0, deletions: 0))
                continue
            }
            let id = UInt32(file)
            entries.append(Entry(kind: .header, identity: .compact(CompactDiffKey(id, .file))))
            let bodyStart = entries.count
            let rows = plan.rows
            if plan.note {
                entries.append(Entry(kind: diff.isBinary ? .binary : .empty, identity: .compact(CompactDiffKey(id, .note))))
            }
            var lineIndex: [DiffLineRef: Int] = [:]
            lineIndex.reserveCapacity(rows.count)
            var gaps: [GapLocation] = []
            var seen: [CompactDiffKey: UInt32] = [:]
            var seenAnnotations: [String: Int] = [:]
            if state.mode == .unified, let notes = annotations[file] {
                // A user ID may already end in a duplicate suffix. Reserve
                // authored spellings before assigning suffixes to repeats.
                for note in notes { seenAnnotations[note.id] = 0 }
            }
            let monotonic = state.isFileMonotonic(file)
            func compact(_ kind: CompactDiffKey.Kind, _ number: UInt32) -> DiffRowIdentity {
                let base = CompactDiffKey(id, kind, number)
                guard !monotonic || (number == 0 && kind != .gap) else { return .compact(base) }
                var value = base
                value.duplicate = seen[base, default: 0]
                seen[base] = value.duplicate + 1
                return .compact(value)
            }
            func annotation(_ suffix: String) -> DiffRowIdentity {
                var count = seenAnnotations[suffix, default: 0]
                if count > 0 {
                    while seenAnnotations["\(suffix)#\(count)"] != nil { count += 1 }
                }
                seenAnnotations[suffix] = count + 1
                let base = "df\(file).a\(suffix)"
                return .annotation(file: file, key: count == 0 ? base : "\(base)#\(count)")
            }
            func lineKey(_ line: DiffLine) -> DiffRowIdentity {
                switch line.kind {
                case .addition: compact(.new, line.newLine ?? 0)
                case .deletion: compact(.old, line.oldLine ?? 0)
                case .context: compact(.context, line.oldLine ?? 0)
                }
            }
            var bodyHeight: Float = 0
            var codeLines = 0
            for (i, row) in rows.enumerated() {
                let identity: DiffRowIdentity
                func indexLine(_ line: DiffLine) {
                    if let n = line.oldLine { lineIndex[DiffLineRef(side: .old, line: n)] = i }
                    if let n = line.newLine { lineIndex[DiffLineRef(side: .new, line: n)] = i }
                }
                switch row {
                case .gap(let gap):
                    let number = UInt32(gap.index)
                    gaps.append(GapLocation(number: number, row: entries.count))
                    identity = compact(.gap, number)
                case .annotation(let ann): identity = annotation(ann.id)
                case .splitAnnotations(let owner, let old, let new):
                    identity = annotation("\(owner.side.rawValue)\(owner.line)")
                    allocatedBytes += (old.capacity + new.capacity) * MemoryLayout<DiffAnnotation>.stride
                case .unified(let line, let old, let new):
                    indexLine(line)
                    identity = lineKey(line)
                    codeLines += 1
                    allocatedBytes += (old.capacity + new.capacity) * MemoryLayout<Range<Int>>.stride
                case .splitOnly(let line):
                    indexLine(line)
                    identity = lineKey(line)
                    codeLines += 1
                case .splitPair(let old, let new, let removed, let inserted):
                    indexLine(old)
                    indexLine(new)
                    identity = lineKey(old)
                    codeLines += 1
                    allocatedBytes += (removed.capacity + inserted.capacity) * MemoryLayout<Range<Int>>.stride
                }
                if case let .annotation(_, key) = identity, key.utf8.count > 15 {
                    allocatedBytes += key.utf8.count
                }
                bodyHeight += row.baseHeight
                entries.append(Entry(kind: .line(i), identity: identity))
            }
            var editRow: Int?
            if state.editing == file, let caret = state.editLine, let local = lineIndex[caret] {
                editRow = bodyStart + local
                entries[bodyStart + local] = Entry(kind: .line(local), identity: .compact(CompactDiffKey(id, .edit)))
            }
            for local in plan.hunkRows {
                let global = bodyStart + local
                if entries.indices.contains(global) { hunks.append(global) }
            }
            withoutHeaders.append(contentsOf: entries[bodyStart...])
            sections.append(Section(rows: rows, first: first, firstBody: firstBody, lineIndex: lineIndex,
                                    gaps: gaps, editRow: editRow, monotonic: monotonic, estimatedTop: estimatedTop,
                                    linesBefore: linesBefore, digits: digits,
                                    additions: diff.additionsCount, deletions: diff.deletionsCount))
            linesBefore += codeLines
            estimatedTop += DiffLayout.headerHeight
            estimatedTop += plan.note ? DiffLayout.noteHeight : bodyHeight
            allocatedBytes += rows.capacity * MemoryLayout<DiffRow>.stride
            allocatedBytes += gaps.capacity * MemoryLayout<GapLocation>.stride
            // Swift reports how many entries fit before growth. Allow for
            // the Dictionary load factor and its occupied-bucket bitmap.
            let buckets = (lineIndex.capacity * 4 + 2) / 3
            allocatedBytes += buckets * (MemoryLayout<DiffLineRef>.stride + MemoryLayout<Int>.stride) + (buckets + 7) / 8
        }
        allocatedBytes += (entries.capacity + withoutHeaders.capacity) * MemoryLayout<Entry>.stride
        allocatedBytes += sections.capacity * MemoryLayout<Section>.stride
        allocatedBytes += hunks.capacity * MemoryLayout<Int>.stride
        var hash = Hasher()
        for entry in entries { hash.combine(entry.identity) }
        keysRevision = UInt64(truncatingIfNeeded: hash.finalize()) | 1
    }
}

private struct DiffCopyTracker: Sendable, Equatable, Hashable {
    private struct Entry: Sendable, Equatable, Hashable {
        var side: DiffSide
        var cell: String
    }

    private(set) var side: DiffSide = .new
    private var cells: [Entry] = []

    /// Updates active copy side as pointer enters/leaves text cells (`diff::copy::CopySide`).
    mutating func step(side: DiffSide, cell: String, inside: Bool) -> Bool {
        let prev = self.side
        if inside {
            if !cells.contains(where: { $0.cell == cell }) {
                cells.append(Entry(side: side, cell: cell))
            }
            if cells.allSatisfy({ $0.side == side }) {
                self.side = side
            }
        } else {
            cells.removeAll { $0.cell == cell }
        }
        return self.side != prev
    }
}

/// Interactive diff state tracking mode, multi-file folding, gap expansion, annotations, copy side, navigation, and line selection (`crate::diff::state::DiffState`).
public struct DiffState: Sendable, Equatable {
    /// Model changes and structural key changes are tracked independently.
    public internal(set) var rev: UInt64 = 1
    public internal(set) var only: Int?
    var attachedLines: [Int: DiffSourceLines] = [:]
    var sharedStorage: SharedFileDiffs
    var preparedSides: [Int: DiffSide] = [:]
    var storedCursor: DiffCursor?
    var cursorBeforePress: DiffCursor?
    var cursorSide: DiffSide = .new
    var editSession: DiffEditing?

    public var files: [FileDiff] {
        get { sharedStorage.files }
        set {
            editSession = nil
            sharedStorage = SharedFileDiffs(newValue)
            preparedSides.removeAll()
            attachedLines.removeAll()
            if let only, !files.indices.contains(only) { self.only = nil }
            highlightCache = DiffHighlightCache()
            measuredWidths = DiffMeasuredWidths()
            if ui.count > files.count { ui.removeLast(ui.count - files.count) }
            if ui.count < files.count { ui += Array(repeating: DiffFileUI(), count: files.count - ui.count) }
            visibleFile = min(visibleFile, max(0, files.count - 1))
            invalidateRows()
        }
    }
    private var activeMode: DiffMode
    public var mode: DiffMode {
        get { activeMode }
        set { setMode(newValue) }
    }
    public var wrap: Bool {
        didSet { if wrap != oldValue { rev &+= 1 } }
    }
    /// Whether long lines wrap as drawn, in both `DiffMode.unified` and `DiffMode.split` (`DiffState::wraps`).
    var wraps: Bool { wrap }
    /// Per file, widest rendered unwrapped code line in points, cached per `(font, fontEpoch)`
    /// (`DiffState::file_widths`).
    internal var measuredWidths = DiffMeasuredWidths()
    /// Horizontal code shift `[-scrollX, 0]` for unwrapped split mode, updated live from the
    /// viewport's `onScrollOffset` with zero view commits (`DiffState::split_scroll_x`).
    internal let splitScrollX = Live<Vec2>(Vec2(0, 0))
    public var annotations: [DiffAnnotation] {
        didSet { invalidateRows() }
    }
    public var selection: LineSelectionState<DiffLineRef>
    public var hoveredRow: Int?
    public var copiedToastVisible: Bool
    public var visibleFile: Int
    /// The visible range in the virtual list, excluding mounted overscan rows.
    public internal(set) var visibleRows: Range<Int> = 0..<0
    public var highlighter: SyntaxHighlighter = .builtin {
        didSet {
            highlightCache = DiffHighlightCache()
            highlighterRevision &+= 1
            rev &+= 1
        }
    }
    internal var notifiedVisibleFile: Int?
    var highlighterRevision: UInt64 = 0
    var highlightProvider: (any DiffHighlightProvider)?
    internal var highlightCache = DiffHighlightCache()
    fileprivate var highlightVersion: UUID { highlightCache.version }
    fileprivate var viewportMetrics = DiffViewportMetrics()
    fileprivate var viewportWidth: Float {
        get { viewportMetrics.viewportWidth }
        nonmutating set { viewportMetrics.viewportWidth = newValue }
    }

    /// The height `DiffView` draws a code line at, so row estimates match what it lays out (`DiffState::set_line_height`).
    public func setLineHeight(_ height: Float) {
        viewportMetrics.set(height)
    }

    /// Current code-line height estimate used by row navigation (`DiffState::line_h`).
    public var currentLineHeight: Float {
        viewportMetrics.get()
    }

    /// Digit columns needed for line numbers in `file` (at least 3) (`DiffState::digits`).
    public func digits(file: Int = 0) -> Int {
        guard files.indices.contains(file) else { return 3 }
        return max(3, files[file].columns, String(attachedLines[file]?.count ?? 0).count)
    }

    /// Virtual row keys across all files in the current mode (guaranteed unique).
    internal var allRowKeys: [String] {
        rowIndex.entries.map(\.key)
    }

    /// Line `n` (1-based) of `side` of `file`, from its whole text, its hunks, or an unchanged gap (`DiffState::side_line`).
    public func sideLine(file: Int, side: DiffSide, line n: UInt32) -> String? {
        guard files.indices.contains(file), n > 0 else { return nil }
        let diff = files[file]
        if let text = diff.sideTextLine(side: side, line: n) {
            return text
        }
        let hunks = diff.hunks
        func lineIn(_ hIdx: Int) -> String? {
            guard hunks.indices.contains(hIdx) else { return nil }
            let hunk = hunks[hIdx]
            let first = hunk.firstU64(on: side)
            guard UInt64(n) >= first else { return nil }
            let off = UInt64(n) - first
            guard off < UInt64(Int.max) else { return nil }
            let positions = highlightCache.sideRowIndices(file: file, hunkIndex: hIdx, hunk: hunk, side: side)
            let idx = Int(off)
            guard positions.indices.contains(idx) else { return nil }
            let lineIdx = positions[idx]
            guard hunk.lines.indices.contains(lineIdx) else { return nil }
            return hunk.lines[lineIdx].text
        }
        let n64 = UInt64(n)
        var lo = 0
        var hi = hunks.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if hunks[mid].endU64(on: side) <= n64 { lo = mid + 1 } else { hi = mid }
        }
        if let text = lineIn(lo) {
            return text
        }
        if !highlightCache.hunksOrdered(file: file, diff: diff, side: side) {
            for idx in hunks.indices {
                if let text = lineIn(idx) {
                    return text
                }
            }
        }
        let baseGaps = baseGaps(file: file)
        guard baseGaps.indices.contains(lo) else { return nil }
        let g = baseGaps[lo]
        let start = side == .old ? g.old : g.new
        guard n >= start else { return nil }
        let off = n - start
        if let len = g.len, off >= len {
            return nil
        }
        let (oLine, oOverflow) = g.old.addingReportingOverflow(off)
        let (nLine, nOverflow) = g.new.addingReportingOverflow(off)
        guard !oOverflow && !nOverflow else { return nil }
        return diff.contextLine(old: oLine, new: nLine) ?? attachedLine(file: file, new: nLine)
    }

    func highlights(file: Int, side: DiffSide, line: UInt32, using highlighter: SyntaxHighlighter? = nil) -> [SyntaxHighlight] {
        guard files.indices.contains(file), line > 0 else { return [] }
        if let highlightProvider {
            guard let text = sideLine(file: file, side: side, line: line) else { return [] }
            return highlightProvider.lineHighlights(file: file, at: DiffLineRef(side: side, line: line), text: text).runs
        }
        let diff = files[file]
        return highlightCache.highlights(
            file: file,
            diff: diff,
            side: side,
            line: line,
            language: diff.language,
            highlighter: highlighter ?? self.highlighter
        ) { m in
            sideLine(file: file, side: side, line: m)
        }
    }

    /// Colour-only highlights of `text` at line `n` of `side` of `file` (`DiffState::highlights_for`).
    /// Uses the cached chunk when `sideLine` holds `text`, and highlights `text` alone when
    /// colliding or saturated line numbers map `n` to a different line.
    func highlightsFor(
        file: Int,
        side: DiffSide,
        line n: UInt32,
        text: String,
        using highlighter: SyntaxHighlighter? = nil
    ) -> [SyntaxHighlight] {
        if let highlightProvider {
            guard n > 0, files.indices.contains(file) else { return [] }
            return highlightProvider.lineHighlights(file: file, at: DiffLineRef(side: side, line: n), text: text).runs
        }
        if n > 0 && sideLine(file: file, side: side, line: n)?.utf8.elementsEqual(text.utf8) == true {
            return highlights(file: file, side: side, line: n, using: highlighter)
        }
        guard files.indices.contains(file) else { return [] }
        let diff = files[file]
        let resolved = highlighter ?? self.highlighter
        let lang = diff.language
        if resolved.isBuiltin && lang.map(Syntax.known) != true {
            return []
        }
        return resolved.highlight(language: lang, code: text)
    }

    private var rowCache = DiffRowCache()
    fileprivate func styleVersion(for style: DiffRowStyle) -> UUID { rowCache.styleVersion(for: style) }
    var rowIndex: DiffRowIndex { rowCache.index(for: self) }
    public internal(set) var stickyFile: Int?
    var firstVisibleRow: Int?
    fileprivate var hasInlineHeaders = true
    fileprivate var selectionFile = 0
    fileprivate var selectionBeforePress: DiffLineRange?
    var navigationRow: Int?
    var ui: [DiffFileUI]
    private var copyTracker = DiffCopyTracker()

    public static func == (lhs: DiffState, rhs: DiffState) -> Bool {
        lhs.files == rhs.files
            && lhs.mode == rhs.mode
            && lhs.only == rhs.only
            && lhs.preparedSides == rhs.preparedSides
            && lhs.storedCursor == rhs.storedCursor
            && lhs.editSession == rhs.editSession
            && lhs.cursorBeforePress == rhs.cursorBeforePress
            && lhs.cursorSide == rhs.cursorSide
            && lhs.attachedLines == rhs.attachedLines
            && lhs.wrap == rhs.wrap
            && lhs.annotations == rhs.annotations
            && lhs.selection == rhs.selection
            && lhs.selectionFile == rhs.selectionFile
            && lhs.selectionBeforePress == rhs.selectionBeforePress
            && lhs.hoveredRow == rhs.hoveredRow
            && lhs.copiedToastVisible == rhs.copiedToastVisible
            && lhs.visibleFile == rhs.visibleFile
            && lhs.visibleRows == rhs.visibleRows
            && lhs.highlighterRevision == rhs.highlighterRevision
            && lhs.highlighter.id.utf8.elementsEqual(rhs.highlighter.id.utf8)
            && lhs.ui == rhs.ui
    }

    /// Compatibility accessor for the primary file (`files[0]`).
    public var diff: FileDiff {
        get { files.first ?? FileDiff(oldPath: "", newPath: "", hunks: []) }
        set {
            if files.isEmpty {
                files = [newValue]
                ui = [DiffFileUI()]
            } else {
                files[0] = newValue
                if ui.isEmpty { ui = [DiffFileUI()] }
            }
        }
    }

    /// Compatibility accessor for the primary file's expanded state (`!collapsed(file: 0)`).
    public var expanded: Bool {
        get { !collapsed(file: 0) }
        set { setCollapsed(file: 0, !newValue) }
    }

    /// Active copy side tracked from pointer hover over old/new code cells (`copy_side`).
    public var copySide: DiffSide {
        copyTracker.side
    }

    public init(
        files: [FileDiff],
        mode: DiffMode = .unified,
        expanded: Bool = true,
        wrap: Bool = false,
        annotations: [DiffAnnotation] = []
    ) {
        self.sharedStorage = SharedFileDiffs(files)
        self.ui = files.map { _ in DiffFileUI(collapsed: !expanded, expansions: [:]) }
        self.activeMode = mode
        self.wrap = wrap
        self.annotations = annotations
        self.selection = .idle(selected: nil)
        self.hoveredRow = nil
        self.copiedToastVisible = false
        self.visibleFile = 0
    }

    public init(
        diff: FileDiff,
        mode: DiffMode = .unified,
        expanded: Bool = true,
        wrap: Bool = false,
        annotations: [DiffAnnotation] = []
    ) {
        self.init(files: [diff], mode: mode, expanded: expanded, wrap: wrap, annotations: annotations)
    }

    public mutating func setFiles(_ files: [FileDiff]) {
        let session = editSession
        self.visibleRows = 0..<0
        self.files = files
        self.only = nil
        storedCursor = nil
        cursorBeforePress = nil
        cursorSide = .new
        self.ui = files.map { _ in DiffFileUI() }
        restoreEditing(session)
        self.selection = .idle(selected: nil)
        self.hoveredRow = nil
        self.visibleFile = 0
        selectionFile = 0
        selectionBeforePress = nil
        stickyFile = nil
        notifiedVisibleFile = nil
        navigationRow = nil
        firstVisibleRow = nil
    }

    /// Install a layout computed on a worker, preserving the viewer's theme,
    /// highlighter and annotations. Array assignment retains shared COW storage.
    mutating func applyPrepared(_ prepared: DiffState, using shared: SharedFileDiffs) {
        let revision = rev
        editSession = nil
        setSharedFiles(shared)
        preparedSides = prepared.preparedSides
        activeMode = prepared.mode
        wrap = prepared.wrap
        only = prepared.only
        ui = prepared.ui
        attachedLines = prepared.attachedLines
        visibleFile = prepared.visibleFile
        if annotations.isEmpty { rowCache = prepared.rowCache }
        rev = revision &+ 1
    }

    mutating func stripPreparedSources() {
        var compact = files
        for i in compact.indices {
            if let side = soleSide(file: i) { preparedSides[i] = side }
            compact[i].stripSources()
        }
        sharedStorage = SharedFileDiffs(compact)
    }

    public mutating func setDiff(_ diff: FileDiff) {
        setFiles([diff])
    }

    public func fileIndex(path: String) -> Int? {
        files.firstIndex { $0.path == path || $0.oldPath == path }
    }

    public func collapsed(file: Int) -> Bool {
        guard files.indices.contains(file), ui.indices.contains(file) else { return false }
        return ui[file].collapsed
    }

    /// Visible ranges use the exact index passed to virtualRows. A view
    /// without file headers has no header slots in this coordinate space.
    internal func visibleEntries(in index: DiffRowIndex) -> ArraySlice<DiffRowIndex.Entry> {
        let entries = hasInlineHeaders ? index.entries : index.withoutHeaders
        return entries[visibleRows.clamped(to: entries.indices)]
    }

    private func displayRow(_ row: Int, in index: DiffRowIndex) -> Int {
        guard !hasInlineHeaders else { return row }
        let section = index.sections[index.entries[row].file]
        return section.firstBody + (row - section.first - 1)
    }

    /// Cursor and edit positions always use the full (headered) index.
    func reachesVisibleBottom(_ row: Int) -> Bool {
        if visibleRows.isEmpty { return true }
        return displayRow(row, in: rowIndex) + 1 >= visibleRows.upperBound
    }

    private func visibleAnchor(_ index: DiffRowIndex) -> DiffRowIdentity? {
        visibleEntries(in: index).first?.identity
    }

    private mutating func remapVisibleRows(_ anchor: DiffRowIdentity?, _ index: DiffRowIndex) {
        guard !visibleRows.isEmpty else { return }
        guard let anchor, let row = index.findRow(anchor) else {
            firstVisibleRow = nil
            visibleRows = 0..<0
            stickyFile = nil
            return
        }
        let start = displayRow(row, in: index)
        let total = hasInlineHeaders ? index.entries.count : index.withoutHeaders.count
        visibleRows = start..<(start + min(visibleRows.count, total - start))
        firstVisibleRow = row
        visibleFile = anchor.file
    }

    mutating func invalidateRows() {
        let anchor = rowCache.cached(mode).flatMap(visibleAnchor)
        rev &+= 1
        rowCache = DiffRowCache()
        navigationRow = nil
        if !visibleRows.isEmpty { remapVisibleRows(anchor, rowIndex) }
    }

    /// Release the other display mode's row layout, keeping the current
    /// rows, navigation, visible range and syntax-highlight chunks intact.
    public func clearAltLayout() {
        rowCache.clearAlternate(mode)
    }

    internal func hasAltLayout(_ alternate: DiffMode) -> Bool {
        alternate != mode && rowCache.cached(alternate) != nil
    }

    internal var altLayoutAllocatedBytes: Int? {
        rowCache.cached(mode == .unified ? .split : .unified)?.allocatedBytes
    }

    public mutating func setCollapsed(file: Int, _ collapsed: Bool) {
        guard files.indices.contains(file), ui.indices.contains(file) else { return }
        guard ui[file].collapsed != collapsed else { return }
        ui[file].collapsed = collapsed
        if collapsed && storedCursor?.file == file { storedCursor = nil }
        if collapsed && stickyFile == file {
            stickyFile = nil
        }
        invalidateRows()
    }

    public mutating func setMode(_ mode: DiffMode) {
        guard mode != activeMode else { return }
        let anchor = visibleAnchor(rowIndex)
        activeMode = mode
        navigationRow = nil
        rev &+= 1
        let next = rowIndex
        remapVisibleRows(anchor, next)
        if storedCursor != nil && cursor == nil { storedCursor = nil }
    }

    /// Wrap long lines (rows grow), or keep them on one line and scroll sideways (the default),
    /// in both `DiffMode.unified` and `DiffMode.split` (`DiffState::set_wrap`).
    public mutating func setWrap(_ wrap: Bool) {
        self.wrap = wrap
    }

    public mutating func setSelection(_ range: DiffLineRange?) {
        select(range)
    }

    /// In split mode, returns the sole side `file` shows across the whole width when added or deleted (`DiffState::single_column`).
    public func singleColumn(file: Int = 0) -> DiffSide? {
        guard mode == .split, files.indices.contains(file) else { return nil }
        let side = soleSide(file: file)
        return side == .old && editing == file ? nil : side
    }

    /// Replaces the syntax highlighter used by `DiffState` / `DiffView` (`DiffState::set_highlighter`).
    public mutating func setHighlighter(_ highlighter: SyntaxHighlighter) {
        self.highlighter = highlighter
    }

    public mutating func toggleExpanded() {
        setCollapsed(file: 0, !collapsed(file: 0))
    }

    public mutating func toggleWrap() {
        wrap.toggle()
    }

    /// Tracks pointer entering/leaving a code cell (`copy_side`). Returns true if copy side changed.
    @discardableResult
    public mutating func hoverText(side: DiffSide, cell: String, inside: Bool) -> Bool {
        copyTracker.step(side: side, cell: cell, inside: inside)
    }

    /// Convenience single-file wrapper preserved for callers.
    public mutating func expand(gapIndex: Int, direction: DiffExpand) {
        expand(file: 0, gapIndex: gapIndex, direction: direction)
    }

    /// Selects a single line or range on `side`.
    public mutating func select(_ range: DiffLineRange?) {
        selectionFile = range?.file ?? 0
        selectionBeforePress = nil
        let lr = range.map { LineRange(start: $0.start, end: $0.end) }
        selection.step(.set(lr))
    }

    /// Currently active range, from the gesture's anchor to its moving end.
    public var selectedRange: DiffLineRange? {
        DiffLineRange(file: selectionFile, from: selection.selected)
    }

    private func selectedRows(_ selection: DiffLineRange) -> ClosedRange<Int>? {
        guard files.indices.contains(selection.file) else { return nil }
        let index = rowIndex.sections[selection.file].lineIndex
        guard let a = index[selection.start], let b = index[selection.end] else { return nil }
        return min(a, b)...max(a, b)
    }

    /// Whether the given line belongs to this selection in the current row layout.
    public func contains(_ selection: DiffLineRange, at point: DiffLineRef) -> Bool {
        guard let interval = selectedRows(selection),
              let row = rowIndex.sections[selection.file].lineIndex[point] else { return false }
        return interval.contains(row)
    }

    fileprivate func rowSelected(_ row: Int, file: Int, side: DiffSide?) -> Bool {
        guard let sel = selectedRange, sel.file == file,
              selectedRows(sel)?.contains(row) == true else { return false }
        return side == nil || side == sel.start.side || side == sel.end.side
    }

    /// Selected text in document order from the side on which the gesture started.
    public func selectedText() -> String? {
        guard let selection = selectedRange else { return nil }
        return selectedText(selection, side: selection.start.side)
    }

    private func selectedText(_ selection: DiffLineRange, side: DiffSide) -> String? {
        guard let interval = selectedRows(selection) else { return nil }
        let rows = rowIndex.sections[selection.file].rows
        var out: [String] = []
        for idx in interval {
            guard rows.indices.contains(idx), let line = rows[idx].line(on: side) else { continue }
            if line.kind == .context, let n = line.lineNumber(for: side),
               let sideText = sideLine(file: selection.file, side: side, line: n) {
                out.append(sideText)
            } else {
                out.append(line.text)
            }
        }
        return out.joined(separator: "\n")
    }

    /// Copies selected lines, or the visible file when there is no selection.
    public func copyText(side: DiffCopySide? = nil) -> String {
        if let selection = selectedRange {
            let source: DiffSide = switch side {
            case .old: .old
            case .new: .new
            case .both, nil: selection.start.side
            }
            return selectedText(selection, side: source) ?? ""
        }
        let targetFile = files.indices.contains(visibleFile) ? files[visibleFile] : diff
        switch side {
        case .old: return targetFile.text(side: .old)
        case .new: return targetFile.text(side: .new)
        case .both: return targetFile.copyableText(includeRemoved: true)
        case nil: return targetFile.text(side: copySide)
        }
    }

    /// The file covering the given position at the base line and annotation heights.
    public func fileAtY(_ y: Float) -> Int {
        if let only { return only }
        let sections = rowIndex.sections
        var lo = 0
        var hi = sections.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let lines = Float(sections[mid].linesBefore)
            let other = sections[mid].estimatedTop - Float(mid) * DiffLayout.headerHeight - lines * DiffLayout.lineHeight
            let top = lines * currentLineHeight + other * viewportMetrics.textScale + Float(mid) * viewportMetrics.headerHeight
            if top <= y + 0.5 { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }

    private var hasScrollableHeader: Bool { hasInlineHeaders && (firstVisibleRow != nil || files.count > 1) }

    /// A requested file is only a navigation hint until layout clamps the
    /// scroll position. Empty intermediate windows cannot confirm that hint.
    mutating func setVisibleRows(
        _ rows: Range<Int>, index supplied: DiffRowIndex? = nil, inlineHeaders: Bool = true
    ) -> (reported: Int?, stickyChanged: Bool, stateChanged: Bool) {
        let index = supplied ?? rowIndex
        let entries = inlineHeaders ? index.entries : index.withoutHeaders
        guard !rows.isEmpty, entries.indices.contains(rows.lowerBound),
              files.indices.contains(entries[rows.lowerBound].file) else {
            let changed = stickyFile != nil
            let needsWrite = changed || visibleRows != rows || firstVisibleRow != nil
            visibleRows = rows
            stickyFile = nil
            firstVisibleRow = nil
            return (nil, changed, needsWrite)
        }
        let file = entries[rows.lowerBound].file
        let top = rows.lowerBound + (inlineHeaders ? 0 : (only == nil ? file + 1 : 1))
        let sticky = inlineHeaders && viewportMetrics.coveredHeight > 0 && top > index.sections[file].first ? file : nil
        let changed = sticky != stickyFile
        let report = notifiedVisibleFile != file ? file : nil
        let needsWrite = changed || report != nil || visibleRows != rows || firstVisibleRow != top
            || visibleFile != file || hasInlineHeaders != inlineHeaders
        visibleRows = rows
        stickyFile = sticky
        visibleFile = file
        notifiedVisibleFile = file
        firstVisibleRow = top
        hasInlineHeaders = inlineHeaders
        return (report, changed, needsWrite)
    }

    public mutating func scrollToFile(_ file: Int, keyPrefix: String = "diff", tx: inout Tx) {
        guard files.indices.contains(file), only == nil || only == file else { return }
        let index = rowIndex
        var row = index.sections[file].first
        if !hasScrollableHeader {
            let firstBody = row + 1
            if index.entries.indices.contains(firstBody), index.entries[firstBody].file == file {
                row = firstBody
            }
        }
        reveal(row, belowHeader: false, keyPrefix: keyPrefix, tx: &tx)
    }

    public mutating func scrollToLine(_ file: Int, at: DiffLineRef, keyPrefix: String = "diff", tx: inout Tx) {
        guard files.indices.contains(file), only == nil || only == file else { return }
        if collapsed(file: file) { setCollapsed(file: file, false) }
        if rowIndex.sections[file].lineIndex[at] == nil {
            for gap in computeGaps(file: file) {
                let start = UInt64(max(0, (at.side == .old) ? gap.oldStart : gap.newStart))
                let end = UInt64(max(0, (at.side == .old) ? gap.oldEnd : gap.newEnd))
                let target = UInt64(at.line)
                if target >= start && target < end {
                    expand(file: file, gapIndex: gap.index, direction: .all)
                    break
                }
            }
        }
        let section = rowIndex.sections[file]
        if let local = section.lineIndex[at] {
            reveal(section.first + 1 + local, belowHeader: true, keyPrefix: keyPrefix, tx: &tx)
        }
    }

    /// The global virtual row reached by moving `dy` points vertically from the top of row `from` (`DiffState::row_from`).
    public func rowFrom(_ from: Int, dy: Float) -> Int? {
        let index = rowIndex
        guard !index.entries.isEmpty, from >= 0 else { return nil }
        let lineH = currentLineHeight
        var r = min(from, index.entries.count - 1)
        var y = dy
        while y < 0 && r > 0 {
            r -= 1
            y += index.estimatedHeight(at: r, lineHeight: lineH, headerHeight: viewportMetrics.headerHeight,
                                   textScale: viewportMetrics.textScale)
        }
        while r + 1 < index.entries.count {
            let h = index.estimatedHeight(at: r, lineHeight: lineH, headerHeight: viewportMetrics.headerHeight,
                                   textScale: viewportMetrics.textScale)
            if y < h { break }
            y -= h
            r += 1
        }
        return r
    }

    mutating func reveal(_ row: Int, belowHeader: Bool, keyPrefix: String, tx: inout Tx) {
        let index = rowIndex
        guard index.entries.indices.contains(row) else { return }
        let lineH = currentLineHeight
        if hasScrollableHeader, files.count == 1 {
            // Approach from below to place the target at the top without forcing
            // extra virtual-list layout passes before the first frame.
            if let last = index.entries.last { tx.scrollIntoView("\(keyPrefix)-\(last.key)") }
            let top = belowHeader ? index.anchorBelowHeader(for: row, lineHeight: lineH, headerHeight: viewportMetrics.coveredHeight,
                                                               textScale: viewportMetrics.textScale) : row
            guard index.entries.indices.contains(top) else { return }
            tx.scrollIntoView("\(keyPrefix)-\(index.entries[top].key)")
        } else {
            let offset = belowHeader && hasScrollableHeader ? viewportMetrics.coveredHeight : 0
            tx.scrollKeyTo("\(keyPrefix)-\(index.entries[row].key)", at: offset)
        }
        visibleFile = index.entries[row].file
        navigationRow = row
    }

    func navigationPosition() -> Int {
        guard let firstVisibleRow else { return navigationRow ?? 0 }
        let index = rowIndex
        guard !index.entries.isEmpty else { return 0 }
        var row = min(firstVisibleRow, max(0, index.entries.count - 1))
        if stickyFile != nil {
            var height: Float = 0
            let lineH = currentLineHeight
            while row + 1 < index.entries.count && height < viewportMetrics.coveredHeight {
                height += index.estimatedHeight(at: row, lineHeight: lineH, headerHeight: viewportMetrics.headerHeight,
                                   textScale: viewportMetrics.textScale)
                row += 1
            }
        }
        if let navigationRow, abs(navigationRow - row) <= 3 { return navigationRow }
        return row
    }

    @discardableResult
    public mutating func nextHunk(forward: Bool, keyPrefix: String = "diff", tx: inout Tx) -> Bool {
        let from = navigationPosition()
        let index = rowIndex
        let hunks = index.hunks
        let target = forward ? hunks.first { $0 > from } : hunks.last { $0 < from }
        guard let target, index.entries.indices.contains(target) else { return false }
        reveal(target, belowHeader: true, keyPrefix: keyPrefix, tx: &tx)
        return true
    }

    @discardableResult
    public mutating func nextFile(forward: Bool, keyPrefix: String = "diff", tx: inout Tx) -> Bool {
        let row = navigationPosition()
        guard rowIndex.entries.indices.contains(row) else { return false }
        let file = rowIndex.entries[row].file
        guard only == nil else { return false }
        let target = forward ? file + 1 : file - 1
        guard files.indices.contains(target) else { return false }
        scrollToFile(target, keyPrefix: keyPrefix, tx: &tx)
        return true
    }

    /// Keyboard navigation and copy/clear handler (`DiffState::key`).
    public mutating func key(_ event: KeyEvent, keyPrefix: String = "diff", tx: inout Tx) -> Bool {
        switch handleKey(event, keyPrefix: keyPrefix, tx: &tx) {
        case .handled, .select: return true
        case .ignored, .comment: return false
        }
    }

    struct BaseGap {
        let old: UInt32
        let new: UInt32
        let len: UInt32?
    }

    /// Unexpanded unchanged ranges before each hunk and after the last (`diff::state::layout::gaps`).
    func baseGaps(file: Int) -> [BaseGap] {
        guard files.indices.contains(file) else { return [] }
        let diff = files[file]
        var out: [BaseGap] = []
        out.reserveCapacity(diff.hunks.count + 1)
        let maxEnd = diff.oldLen().map { UInt64($0) + 1 }
        @inline(__always)
        func clampU32(_ v: UInt64) -> UInt32 {
            UInt32(min(v, UInt64(UInt32.max)))
        }
        var old: UInt64 = 1
        var new: UInt64 = 1
        for h in diff.hunks {
            let first = h.firstU64(on: .old)
            let target = maxEnd.map { min(first, $0) } ?? first
            let len = target > old ? target - old : 0
            out.append(BaseGap(old: clampU32(old), new: clampU32(new), len: clampU32(len)))
            old = h.endU64(on: .old)
            new = h.endU64(on: .new)
        }
        let trailingLen: UInt32? = if diff.hunks.isEmpty {
            0
        } else {
            maxEnd.map { limit in clampU32(limit > old ? limit - old : 0) }
                ?? attachedLines[file].map {
                    let limit = UInt64($0.count) + 1
                    return clampU32(limit > new ? limit - new : 0)
                }
        }
        out.append(BaseGap(old: clampU32(old), new: clampU32(new), len: trailingLen))
        return out
    }

    /// Returns gap descriptors for `file` accounting for expansions so far.
    public func computeGaps(file: Int = 0) -> [DiffGap] {
        guard files.indices.contains(file) else { return [] }
        guard !files[file].hunks.isEmpty else { return [] }
        let expansions = ui.indices.contains(file) ? ui[file].expansions : [:]
        let rawGaps = baseGaps(file: file)
        var gaps: [DiffGap] = []

        for (idx, raw) in rawGaps.enumerated() {
            guard let totalLen = raw.len, totalLen > 0 else { continue }
            let exp = expansions[idx, default: GapExpansion()]
            let total64 = UInt64(totalLen)
            let top64 = min(total64, UInt64(max(0, exp.top)))
            let bottom64 = min(total64 - top64, UInt64(max(0, exp.bottom)))
            let remaining = total64 - top64 - bottom64
            guard remaining > 0 else { continue }
            let oStart = min(UInt64(UInt32.max), UInt64(raw.old) &+ top64)
            let nStart = min(UInt64(UInt32.max), UInt64(raw.new) &+ top64)
            let oEnd = min(UInt64(UInt32.max), oStart &+ remaining)
            let nEnd = min(UInt64(UInt32.max), nStart &+ remaining)
            gaps.append(DiffGap(
                index: idx,
                oldStart: Int(clamping: oStart),
                oldEnd: Int(clamping: oEnd),
                newStart: Int(clamping: nStart),
                newEnd: Int(clamping: nEnd),
                atStart: idx == 0,
                atEnd: idx == files[file].hunks.count
            ))
        }
        return gaps
    }

    private func contextLinesFromSource(
        file: Int,
        oldStart1: UInt64,
        newStart1: UInt64,
        count: Int
    ) -> [DiffLine] {
        guard files.indices.contains(file), count > 0, canExpand(file: file) else { return [] }
        let src = files[file].source
        let attached = attachedLines[file]
        var out: [DiffLine] = []
        let bounded = min(count, max(src?.old.count ?? 0, src?.new.count ?? 0, attached?.count ?? 0))
        out.reserveCapacity(bounded)
        for i in 0..<bounded {
            let oNum64 = oldStart1 &+ UInt64(i)
            let nNum64 = newStart1 &+ UInt64(i)
            let text: String
            if let src, oNum64 >= 1 && oNum64 <= UInt64(src.old.count) {
                text = src.old[Int(oNum64 - 1)]
            } else if let src, nNum64 >= 1 && nNum64 <= UInt64(src.new.count) {
                text = src.new[Int(nNum64 - 1)]
            } else if let attached, nNum64 >= 1 && nNum64 <= UInt64(attached.count) {
                text = attached[Int(nNum64 - 1)]
            } else {
                continue
            }
            out.append(DiffLine(
                kind: .context,
                oldNumber: Int(clamping: min(UInt64(UInt32.max), oNum64)),
                newNumber: Int(clamping: min(UInt64(UInt32.max), nNum64)),
                text: text
            ))
        }
        return out
    }

    /// Returns hunks including lines expanded out of adjacent gaps.
    public func effectiveHunks(file: Int = 0) -> [DiffHunk] {
        guard files.indices.contains(file) else { return [] }
        let targetDiff = files[file]
        guard !targetDiff.hunks.isEmpty else { return [] }
        let hunks = targetDiff.hunks
        let rawGaps = baseGaps(file: file)
        let expansions = ui.indices.contains(file) ? ui[file].expansions : [:]
        var result: [DiffHunk] = []
        for (k, h) in hunks.enumerated() {
            var lines = h.lines
            // Prepend expanded bottom of gap `k` (and top of gap 0 when .all opened it) above this hunk
            let gapAbove = expansions[k, default: GapExpansion()]
            if (gapAbove.bottom > 0 || (k == 0 && gapAbove.top > 0)),
               canExpand(file: file),
               rawGaps.indices.contains(k),
               let availU32 = rawGaps[k].len, availU32 > 0 {
                let raw = rawGaps[k]
                let avail = UInt64(availU32)
                let top = min(avail, UInt64(max(0, gapAbove.top)))
                let bottom = min(avail - top, UInt64(max(0, gapAbove.bottom)))
                let take64: UInt64
                let oldStart1: UInt64
                let newStart1: UInt64
                if k == 0 {
                    take64 = min(avail, top &+ bottom)
                    oldStart1 = UInt64(raw.old) &+ (avail - take64)
                    newStart1 = UInt64(raw.new) &+ (avail - take64)
                } else {
                    take64 = bottom
                    oldStart1 = UInt64(raw.old) &+ (avail - take64)
                    newStart1 = UInt64(raw.new) &+ (avail - take64)
                }
                if take64 > 0, take64 <= UInt64(Int.max) {
                    let pre = contextLinesFromSource(
                        file: file,
                        oldStart1: oldStart1,
                        newStart1: newStart1,
                        count: Int(take64)
                    )
                    lines = pre + lines.map { original in
                        var line = original
                        if let pair = line.pair { line.pair = pair + pre.count }
                        return line
                    }
                }
            }

            // Append expanded top of gap `k + 1` below this hunk
            let gapBelow = expansions[k + 1, default: GapExpansion()]
            if gapBelow.top > 0,
               canExpand(file: file),
               rawGaps.indices.contains(k + 1),
               let availU32 = rawGaps[k + 1].len, availU32 > 0 {
                let raw = rawGaps[k + 1]
                let topTake64 = min(UInt64(availU32), UInt64(max(0, gapBelow.top)))
                if topTake64 > 0, topTake64 <= UInt64(Int.max) {
                    let post = contextLinesFromSource(
                        file: file,
                        oldStart1: UInt64(raw.old),
                        newStart1: UInt64(raw.new),
                        count: Int(topTake64)
                    )
                    lines.append(contentsOf: post)
                }
            }

            result.append(DiffHunk(
                header: h.header,
                section: h.section,
                oldStart: lines.first?.oldNumber ?? h.oldStart,
                oldCount: lines.filter { $0.kind != .addition }.count,
                newStart: lines.first?.newNumber ?? h.newStart,
                newCount: lines.filter { $0.kind != .deletion }.count,
                lines: lines
            ))
        }
        return result
    }

    /// Flattens hunks, gaps, intra-line diffs, and annotations into renderable `DiffRow` values.
    public func rows(file: Int = 0) -> [DiffRow] {
        guard files.indices.contains(file) else { return [] }
        return rowIndex.sections[file].rows
    }

    fileprivate func makeRows(file: Int, annotations: [DiffAnnotation], hunkRows: inout [Int]) -> [DiffRow] {
        guard !files[file].isBinary, !collapsed(file: file) else { return [] }
        let hunks = ui[file].expansions.isEmpty ? files[file].hunks : effectiveHunks(file: file)
        guard !hunks.isEmpty else { return [] }
        let gaps = computeGaps(file: file)
        let gapByIndex = Dictionary(uniqueKeysWithValues: gaps.map { ($0.index, $0) })

        // Index annotations by (side, line) for this file
        var annsByLine: [DiffLineRef: [DiffAnnotation]] = [:]
        for ann in annotations {
            annsByLine[DiffLineRef(side: ann.side, line: ann.line), default: []].append(ann)
        }

        var out: [DiffRow] = []
        var estimate = gaps.count + annotations.count
        for hunk in hunks { estimate += hunk.lines.count }
        if let session = editSession, session.file == file {
            let last = hunks.lazy.flatMap(\.lines).compactMap(\.newNumber).max() ?? 0
            estimate += max(0, session.lineCount - last)
        }
        out.reserveCapacity(estimate)

        func appendAnnotations(forOld o: UInt32?, new n: UInt32?) {
            let old = o.flatMap { annsByLine[DiffLineRef(side: .old, line: $0)] } ?? []
            let new = n.flatMap { annsByLine[DiffLineRef(side: .new, line: $0)] } ?? []
            guard !old.isEmpty || !new.isEmpty else { return }
            if mode == .split, let owner = o.map({ DiffLineRef(side: .old, line: $0) }) ?? n.map({ DiffLineRef(side: .new, line: $0) }) {
                out.append(.splitAnnotations(owner: owner, old: old, new: new))
            } else {
                out.append(contentsOf: old.map { .annotation($0) })
                out.append(contentsOf: new.map { .annotation($0) })
            }
        }

        if let g0 = gapByIndex[0] {
            out.append(.gap(g0))
        }

        for (k, h) in hunks.enumerated() {
            let beforeHunk = out.count
            if k > 0, let g = gapByIndex[k] {
                out.append(.gap(g))
            }
            switch mode {
            case .unified:
                let split = h.splitRows()
                var intraOldByLine: [Int: [Range<Int>]] = [:]
                var intraNewByLine: [Int: [Range<Int>]] = [:]
                for r in split {
                    if case let .pair(old, new, oCh, nCh) = r {
                        if let on = old.oldNumber { intraOldByLine[on] = oCh }
                        if let nn = new.newNumber { intraNewByLine[nn] = nCh }
                    }
                }
                for l in h.lines {
                    let iOld = (l.kind == .deletion ? l.oldNumber.flatMap { intraOldByLine[$0] } : nil) ?? []
                    let iNew = (l.kind == .addition ? l.newNumber.flatMap { intraNewByLine[$0] } : nil) ?? []
                    out.append(.unified(l, intraOld: iOld, intraNew: iNew))
                    appendAnnotations(forOld: l.oldLine, new: l.newLine)
                }
            case .split:
                for r in h.splitRows() {
                    switch r {
                    case let .pair(old, new, oldChanged, newChanged):
                        out.append(.splitPair(old: old, new: new, oldChanged: oldChanged, newChanged: newChanged))
                        appendAnnotations(forOld: old.oldLine, new: new.newLine)
                    case .only(let l):
                        out.append(.splitOnly(l))
                        appendAnnotations(forOld: l.oldLine, new: l.newLine)
                    }
                }
            }
            if out.count > beforeHunk {
                hunkRows.append(k == 0 ? 0 : beforeHunk)
            }
        }

        if let gEnd = gapByIndex[hunks.count] {
            out.append(.gap(gEnd))
        }

        return out
    }

    /// Computes total body height and visible `[start..<end)` row slice for virtualization.
    public func visibleWindow(
        for rows: [DiffRow],
        scrollY: Float,
        viewportHeight: Float,
        lineHeightMultiplier: Float = 1.0,
        overscan: Int = 8
    ) -> (range: Range<Int>, beforeHeight: Float, afterHeight: Float) {
        guard !rows.isEmpty else { return (0..<0, 0, 0) }
        var ys: [Float] = []
        ys.reserveCapacity(rows.count + 1)
        var acc: Float = 0
        for row in rows {
            ys.append(acc)
            let h: Float = switch row {
            case .gap, .annotation, .splitAnnotations: row.baseHeight
            case .unified, .splitPair, .splitOnly: row.baseHeight * lineHeightMultiplier
            }
            acc += h
        }
        ys.append(acc)

        if viewportHeight <= 0 {
            return (0..<rows.count, 0, 0)
        }

        let topY = max(0, scrollY)
        let botY = topY + viewportHeight

        // Binary search first visible row
        var lo = 0
        var hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ys[mid + 1] <= topY { lo = mid + 1 } else { hi = mid }
        }
        let firstVis = max(0, lo - overscan)

        lo = firstVis
        hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ys[mid] < botY { lo = mid + 1 } else { hi = mid }
        }
        let lastVis = min(rows.count, lo + overscan)

        let beforeH = ys[firstVis]
        let afterH = acc - ys[lastVis]
        return (firstVis..<lastVis, beforeH, afterH)
    }
}

private struct DiffRowPalette {
    struct Row {
        var line: Color
        var gutter: Color
        var number: Color
        var word: Color
    }

    let context: Row
    let addition: Row
    let deletion: Row
    let selectedLine: Color
    let selectedGutter: Color
    let selectedNumber: Color
    let gap: Color
    let separator: Color
    let empty: Color

    init(_ paints: DiffPaints, overrides: DiffTints) {
        context = Row(line: paints[.background], gutter: paints[.background], number: paints[.faint], word: .transparent)
        addition = Row(line: overrides.addition ?? paints[.addLine],
                       gutter: overrides.addition ?? paints[.addGutter], number: paints[.addNumber],
                       word: overrides.additionWord ?? paints[.addWord])
        deletion = Row(line: overrides.deletion ?? paints[.removeLine],
                       gutter: overrides.deletion ?? paints[.removeGutter], number: paints[.removeNumber],
                       word: overrides.deletionWord ?? paints[.removeWord])
        selectedLine = paints[.selected]
        selectedGutter = paints[.selectedGutter]
        selectedNumber = paints[.text]
        gap = paints[.gap]
        separator = paints[.separator]
        empty = paints[.empty]
    }

    func row(_ kind: DiffLineKind, selected: Bool) -> Row {
        var colors = switch kind {
        case .context: context
        case .addition: addition
        case .deletion: deletion
        }
        if selected {
            colors.line = selectedLine
            colors.gutter = selectedGutter
            colors.number = selectedNumber
        }
        return colors
    }
}

// MARK: - DiffView Component (`rune_kit::diff::view`)

/// Tint overrides for `DiffView` (`crate::diff::view::Tints`).
public struct DiffTints: Sendable, Hashable {
    public var addition: Color?
    public var deletion: Color?
    public var additionWord: Color?
    public var deletionWord: Color?

    public init(
        addition: Color? = nil,
        deletion: Color? = nil,
        additionWord: Color? = nil,
        deletionWord: Color? = nil
    ) {
        self.addition = addition
        self.deletion = deletion
        self.additionWord = additionWord
        self.deletionWord = deletionWord
    }
}

/// Visual configuration options for `DiffView` (`crate::diff::view::Look`).
public struct DiffLook: Sendable, Hashable {
    var swatches: [DiffSlot: Color] = [:]
    public var foldRow: DiffFoldRow
    public var showHeader: Bool
    public var lineHeightMultiplier: Float
    public var tabSize: Int
    public var viewportHeight: Float
    public var tints: DiffTints

    public init(
        foldRow: DiffFoldRow = .summary,
        showHeader: Bool = true,
        lineHeightMultiplier: Float = 1.0,
        tabSize: Int = 4,
        viewportHeight: Float = 0,
        tints: DiffTints = DiffTints()
    ) {
        self.foldRow = foldRow
        self.showHeader = showHeader
        self.lineHeightMultiplier = lineHeightMultiplier
        self.tabSize = tabSize
        self.viewportHeight = viewportHeight
        self.tints = tints
    }
}

private enum DiffScrollBar: Sendable, Equatable {
    case none
    case kit
    case styled(KitScrollBarStyle)
}

/// Virtualized, syntax-highlighted, interactive diff viewer (`crate::diff::view::DiffView`).
public struct DiffView<State>: Sendable {
    public var key: String
    public let kit: Kit
    public let get: @Sendable (State) -> DiffState
    public let set: @Sendable (inout State, DiffState) -> Void
    private var paints: DiffPaints
    public var look: DiffLook {
        didSet {
            if oldValue.swatches != look.swatches { paints = DiffPaints(kit, overrides: look.swatches) }
        }
    }
    public var highlighter: SyntaxHighlighter {
        didSet { hasCustomHighlighter = true }
    }
    private var hasCustomHighlighter: Bool = false
    public var forcedMode: DiffMode?
    public var customSyntaxTheme: SyntaxTheme?
    public var customCodeFont: TextStyle?
    private var scrollBarMode: DiffScrollBar = .none
    public var labelsHandler: DiffLabelsFn?
    public var onCopyHandler: (@Sendable (inout State, String, inout Tx) -> Void)?
    public var onSelectHandler: (@Sendable (inout State, DiffLineRange?, inout Tx) -> Void)?
    private var onSelectEventHandler: (@Sendable (inout State, DiffSelectEvent, inout Tx) -> Void)?
    private var marksHandler: (@Sendable (State, Int, DiffLineRef) -> [(Range<Int>, DiffMark)])?
    private var highlightsHandler: (@Sendable (State, Int, DiffLineRef) -> [TextHighlight])?
    private var rowHighlights = DiffRowHighlights()
    private var markedLineHandler: (@Sendable (State, Int, DiffSide, UInt32) -> Bool)?
    private var touchSelectCodeEnabled = false
    private var trailingSpaceOnDoubleClickEnabled = false
    private var keyboardEnabled = false
    private var wholeDocument = false
    private var stickyHeadersEnabled = true
    private var customHeaderHeight: Float?
    private var onEditHandler: (@Sendable (inout State, Int, DiffEdit, inout Tx) -> Void)?
    private var fileToggle: (@Sendable (inout State, Int, Bool, inout Tx) -> Void)?
    private var noteBuilder: (@Sendable (State, Int) -> El<State>)?
    private var rowDecoration: (@Sendable (State, DiffRowMeta, El<State>) -> El<State>)?

    private var measuredHeaderHeight: Float { customHeaderHeight ?? DiffLayout.headerHeight * kit.textScale() }
    private var useStickyHeaders: Bool { stickyHeadersEnabled && !wholeDocument && look.showHeader }
    private var fetchText: (@Sendable (inout State, Int, inout Tx) -> Void)?
    private var cursorPane: DiffSide?
    private var markedOld = false
    private var markedNew = false
    public var onLineClickHandler: (@Sendable (inout State, DiffLineRef, inout Tx) -> Void)?
    public var onCommentHandler: (@Sendable (inout State, DiffLineRange, inout Tx) -> Void)?
    public var commentFilterHandler: (@Sendable (Int, DiffLineRef) -> Bool)?
    public var onVisibleFileHandler: (@Sendable (inout State, Int) -> Void)?
    private var onVisibleRowsHandler: (@Sendable (inout State, Range<Int>) -> Bool)?
    private var onScrollOffsetHandler: (@Sendable (ScrollPos) -> Void)?
    public var annotationBuilder: (@Sendable (State, DiffAnnotation) -> El<State>)?
    public var fileHeaderBuilder: (@Sendable (State, Int, Bool) -> El<State>)?
    public var headerActionsBuilder: (@Sendable (State, Int) -> El<State>)?

    public init(
        key: String = "diff",
        kit: Kit,
        get: @escaping @Sendable (State) -> DiffState,
        set: @escaping @Sendable (inout State, DiffState) -> Void
    ) {
        self.key = key
        self.kit = kit
        self.get = get
        self.set = set
        self.look = DiffLook()
        self.paints = DiffPaints(kit)
        self.highlighter = .builtin
    }

    public init(
        key: String = "diff",
        kit: Kit,
        state keyPath: WritableKeyPath<State, DiffState> & Sendable
    ) {
        self.init(
            key: key,
            kit: kit,
            get: { $0[keyPath: keyPath] },
            set: { $0[keyPath: keyPath] = $1 }
        )
    }

    public func key(_ key: String) -> Self { var c = self; c.key = key; return c }
    public func mode(_ mode: DiffMode) -> Self { var c = self; c.forcedMode = mode; return c }
    public func foldRow(_ row: DiffFoldRow) -> Self { var c = self; c.look.foldRow = row; return c }
    public func showHeader(_ show: Bool) -> Self { var c = self; c.look.showHeader = show; return c }

    /// A finite header height is shared by inline and sticky headers, scrollbar
    /// insets and programmatic line navigation.
    public func headerHeight(_ height: Float) -> Self {
        guard height.isFinite else { return self }
        var copy = self
        copy.customHeaderHeight = max(0, height)
        return copy
    }

    public func stickyHeaders(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.stickyHeadersEnabled = enabled
        return copy
    }

    /// Stack all rows directly in the caller's scroll view.
    public func whole(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.wholeDocument = enabled
        return copy
    }

    /// Include whitespace immediately after a double-clicked word during code selection.
    public func trailingSpaceOnDoubleClick(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.trailingSpaceOnDoubleClickEnabled = enabled
        return copy
    }

    public func onFileToggle(_ handler: @escaping @Sendable (inout State, Int, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.fileToggle = handler
        return copy
    }

    /// Observe source changes, switching editable files and Escape. Without
    /// this callback Escape ends editing and keeps the resulting patch.
    public func onEdit(_ handler: @escaping @Sendable (inout State, Int, DiffEdit, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onEditHandler = handler
        return copy
    }

    public func fileNote(_ build: @escaping @Sendable (State, Int) -> El<State>) -> Self {
        var copy = self
        copy.noteBuilder = build
        return copy
    }

    public func decorateRow(_ build: @escaping @Sendable (State, DiffRowMeta, El<State>) -> El<State>) -> Self {
        var copy = self
        copy.rowDecoration = build
        return copy
    }
    /// Apply a color palette without resetting wrapping, headers or Swift tint overrides.
    public func look(_ appearance: DiffLook) -> Self {
        var copy = self
        copy.look.swatches = appearance.swatches
        return copy
    }

    public func lineHeight(_ mult: Float) -> Self { var c = self; c.look.lineHeightMultiplier = max(0.8, mult); return c }
    public func tabSize(_ spaces: Int) -> Self { var c = self; c.look.tabSize = max(1, spaces); return c }
    public func viewportHeight(_ h: Float) -> Self { var c = self; c.look.viewportHeight = max(0, h); return c }
    public func tints(_ tints: DiffTints) -> Self { var c = self; c.look.tints = tints; return c }
    public func highlighter(_ hl: SyntaxHighlighter) -> Self {
        var c = self
        c.highlighter = hl
        return c
    }

    /// Override the syntax highlighting palette (by default `SyntaxTheme.fromKit(kit)`) (`DiffView::syntax_theme`).
    public func syntaxTheme(_ theme: SyntaxTheme) -> Self {
        var c = self
        c.customSyntaxTheme = theme
        return c
    }

    /// The face code and line numbers draw in (`DiffView::code_font`).
    /// Each code line is the font's line height tall (`ceil(1.25 * size)` when `lineHeight <= 0`),
    /// and horizontal scroll extents and line-number gutters follow the font's measured glyph widths.
    public func codeFont(_ font: TextStyle) -> Self {
        var c = self
        c.customCodeFont = font
        return c
    }

    /// Localise or rename every visible and accessible string `DiffView` emits (`DiffView::labels`).
    /// Returning `nil` or a blank string keeps the default English text.
    public func labels(_ fn: @escaping DiffLabelsFn) -> Self {
        var c = self
        c.labelsHandler = fn
        return c
    }

    /// Draws kit scroll bars on the diff's viewport when `on` is true (`DiffView::scroll_bar`).
    /// When lines are unwrapped (unified or split), both vertical and horizontal bars are
    /// attached; when lines wrap, only a vertical bar is attached. Off by default.
    public func scrollBar(_ on: Bool = true) -> Self {
        var c = self
        c.scrollBarMode = on ? .kit : .none
        return c
    }

    /// Draws scroll bars on the diff's viewport in `style` (`DiffView::scroll_bar_styled`).
    /// When lines are unwrapped (unified or split), the vertical bar uses `style` and the horizontal
    /// bar uses `style.horizontal()`; when lines wrap, only the vertical bar is attached.
    public func scrollBarStyled(_ style: KitScrollBarStyle) -> Self {
        var c = self
        c.scrollBarMode = .styled(style)
        return c
    }

    public func onCopy(_ fn: @escaping @Sendable (inout State, String, inout Tx) -> Void) -> Self {
        var c = self; c.onCopyHandler = fn; return c
    }
    /// Allow the comparison to own arrow-key navigation, range selection,
    /// paging, copying and keyboard comments. Embedded editors retain their keys.
    public func focusable(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.keyboardEnabled = enabled
        return copy
    }

    /// Request a patch's missing new-side source once per pending gap. The
    /// handler may attach synchronously or complete later through DiffState.
    public func onFetchText(_ handler: @escaping @Sendable (inout State, Int, inout Tx) -> Void) -> Self {
        var copy = self
        copy.fetchText = handler
        return copy
    }

    public func onSelect(_ fn: @escaping @Sendable (inout State, DiffLineRange?, inout Tx) -> Void) -> Self {
        var c = self; c.onSelectHandler = fn; return c
    }
    /// Reports live and cancelled selections in addition to the legacy release callback.
    public func onSelectEvent(_ fn: @escaping @Sendable (inout State, DiffSelectEvent, inout Tx) -> Void) -> Self {
        var c = self; c.onSelectEventHandler = fn; return c
    }

    public func touchSelectCode(_ enabled: Bool = true) -> Self {
        var c = self; c.touchSelectCodeEnabled = enabled; return c
    }

    /// Apply selection styling to matching lines without modifying the user's selection.
    public func markedLine(_ fn: @escaping @Sendable (State, Int, DiffSide, UInt32) -> Bool) -> Self {
        var c = self; c.markedLineHandler = fn; return c
    }

    /// Highlight search matches at UTF-8 byte ranges in the original source.
    public func marks(
        _ find: @escaping @Sendable (State, Int, DiffLineRef) -> [(Range<Int>, DiffMark)]
    ) -> Self {
        var copy = self
        copy.marksHandler = find
        return copy
    }

    /// Overlay custom paint after search matches, preserving highlight keys
    /// used by scroll, geometry and accessibility queries.
    public func textHighlights(
        _ find: @escaping @Sendable (State, Int, DiffLineRef) -> [TextHighlight]
    ) -> Self {
        var copy = self
        copy.highlightsHandler = find
        return copy
    }

    public func annotationGutterWidth(_ state: DiffState, file: Int = 0) -> Float {
        let advance = DiffMeasure.monoAdvance(customCodeFont ?? kit.ty.diffCodeFont)
        let number = DiffLayout.numberWidth(state.digits(file: file), advance: advance)
        return DiffLayout.barWidth + ((forcedMode ?? state.mode) == .unified ? 2 : 1) * number
    }

    public static func stickyAnnotation(_ state: DiffState, _ element: El<State>) -> El<State> {
        guard !state.wraps, state.viewportWidth > 0 else { return element }
        return element.w(state.viewportWidth).stickyLeft(0)
    }

    public func onLineClick(_ fn: @escaping @Sendable (inout State, DiffLineRef, inout Tx) -> Void) -> Self {
        var c = self; c.onLineClickHandler = fn; return c
    }
    public func onComment(_ fn: @escaping @Sendable (inout State, DiffLineRange, inout Tx) -> Void) -> Self {
        var c = self; c.onCommentHandler = fn; return c
    }

    /// Restrict which lines show the `+` comment button (when `onComment` is set) and can invoke
    /// it (`DiffView::comment_filter`). In `DiffMode.unified`, unchanged context lines try `.new`
    /// first and fall back to `.old`.
    public func commentFilter(_ fn: @escaping @Sendable (Int, DiffLineRef) -> Bool) -> Self {
        var c = self; c.commentFilterHandler = fn; return c
    }

    public func onVisibleFile(_ fn: @escaping @Sendable (inout State, Int) -> Void) -> Self {
        var c = self; c.onVisibleFileHandler = fn; return c
    }

    /// Runs after the diff updates its visible row range on scroll or resize.
    /// Return true if a change to the host state needs a view rebuild.
    public func onVisibleRows(_ fn: @escaping @Sendable (inout State, Range<Int>) -> Bool) -> Self {
        var c = self; c.onVisibleRowsHandler = fn; return c
    }

    /// Reports viewport metrics before paint, suitable for driving Live values without rebuilding the view.
    public func onScrollOffset(_ fn: @escaping @Sendable (ScrollPos) -> Void) -> Self {
        var c = self; c.onScrollOffsetHandler = fn; return c
    }

    public func annotation(_ fn: @escaping @Sendable (State, DiffAnnotation) -> El<State>) -> Self {
        var c = self; c.annotationBuilder = fn; return c
    }

    /// Replace the inner built-in file header for each file (`DiffView::file_header`).
    /// `DiffView` keeps the 44-point header row, its heading accessible label, horizontal
    /// left-pinning in unwrapped mode, and the sticky top header overlay. When set, `headerActions`
    /// is ignored.
    public func fileHeader(_ fn: @escaping @Sendable (State, Int, Bool) -> El<State>) -> Self {
        var c = self; c.fileHeaderBuilder = fn; return c
    }

    public func headerActions(_ fn: @escaping @Sendable (State, Int) -> El<State>) -> Self {
        var c = self; c.headerActionsBuilder = fn; return c
    }

    /// Builds a read-only `El<State>` without evaluating any `State` value (`Kit.diffView` compatibility).
    public func buildReadOnly(diffState: DiffState, cx: Cx<State> = Cx<State>(viewport: .zero)) -> El<State> {
        var st = diffState
        if let forcedMode {
            st.mode = forcedMode
        }
        return renderContainer(hostState: nil, diffState: st, cx: cx)
    }

    public func build(state: State, cx: Cx<State>) -> El<State> {
        var diffState = get(state)
        if let forcedMode {
            diffState.mode = forcedMode
        }
        var root = renderContainer(hostState: state, diffState: diffState, cx: cx)
        if let target = diffState.cursorKey(keyPrefix: key) { root = root.activeDescendant(target) }
        if keyboardEnabled {
            root = root.focusable().focusRing(2, offset: -2, kit.c.textAccent)
                .onKey { s, event, tx in handleRootKey(&s, event: event, tx: &tx) }
        } else if onSelectEventHandler != nil {
            root = root.focusable().onKey { s, event, tx in
                guard event.key == .escape else { return false }
                return handleRootKey(&s, event: event, tx: &tx)
            }
        }
        return root
    }

    private func handleRootKey(_ state: inout State, event: KeyEvent, tx: inout Tx) -> Bool {
        var d = get(state)
        if let forcedMode { d.mode = forcedMode }
        let before = d.selectedRange
        let action = d.handleKey(event, keyPrefix: key, tx: &tx)
        switch action {
        case .ignored: return false
        case .comment(let range):
            guard let onCommentHandler, let cursor = d.cursor else { return false }
            if canComment(file: cursor.file, at: cursor.at) {
                onCommentHandler(&state, range, &tx)
            } else if d.mode == .unified, let row = d.cursorRow, let meta = d.rowMeta(row) {
                let other: DiffSide = cursor.at.side == .old ? .new : .old
                guard let line = other == .old ? meta.oldLine : meta.newLine else { return false }
                let at = DiffLineRef(side: other, line: line)
                guard canComment(file: cursor.file, at: at) else { return false }
                onCommentHandler(&state, d.commentRange(for: DiffCursor(file: cursor.file, at: at)), &tx)
            } else { return false }
            return true
        case .handled, .select:
            set(&state, d)
            if !tx.keyOnFocused() {
                switch event.key {
                case .arrowUp, .arrowDown, .arrowLeft, .arrowRight, .home, .end, .pageUp, .pageDown:
                    tx.focus(key, ring: true)
                default: break
                }
            }
            if case .select(let selection) = action {
                let file = selection?.file ?? before?.file ?? d.cursor?.file ?? d.only ?? d.visibleFile
                onSelectHandler?(&state, selection, &tx)
                onSelectEventHandler?(&state, DiffSelectEvent(file: file, phase: .active(selection)), &tx)
                onSelectEventHandler?(&state, DiffSelectEvent(file: file, phase: .ended(selection)), &tx)
            }
            return true
        }
    }

    private func filePrefix(_ fileIndex: Int) -> String {
        fileIndex == 0 ? key : "\(key)-f\(fileIndex)"
    }

    private func resolveLabel(_ label: DiffLabel) -> String {
        DiffLabels.resolve(labelsHandler, label)
    }

    private func canComment(file: Int, at point: DiffLineRef) -> Bool {
        guard onCommentHandler != nil else { return false }
        return commentFilterHandler?(file, point) ?? true
    }

    private func unifiedCommentTarget(file: Int, line: DiffLine) -> DiffLineRef? {
        guard onCommentHandler != nil else { return nil }
        if let n = line.newLine {
            let at = DiffLineRef(side: .new, line: n)
            if canComment(file: file, at: at) { return at }
        }
        if let o = line.oldLine {
            let at = DiffLineRef(side: .old, line: o)
            if canComment(file: file, at: at) { return at }
        }
        return nil
    }

    private func commentSides(file: Int, line: DiffLine) -> (old: Bool, new: Bool) {
        guard onCommentHandler != nil else { return (false, false) }
        let o = line.oldLine.map { canComment(file: file, at: DiffLineRef(side: .old, line: $0)) } ?? false
        let n = line.newLine.map { canComment(file: file, at: DiffLineRef(side: .new, line: $0)) } ?? false
        return (o, n)
    }

    private func lineLabel(_ line: DiffLine, side: DiffSide? = nil, overrideText: String? = nil) -> String {
        let number: UInt32 = (side == .old ? line.oldLine : side == .new ? line.newLine : nil)
            ?? line.newLine
            ?? line.oldLine
            ?? 0
        return resolveLabel(.line(kind: line.kind, number: number, text: overrideText ?? line.text))
    }

    // The visual subtree may outlive this invocation of the host's view builder.
    // Resolve the lens and actions from the current invocation when an event actually fires.
    private final class RowDefinition: Sendable {
        let get: @Sendable (State) -> DiffState
        let set: @Sendable (inout State, DiffState) -> Void
        let edit: (@Sendable (inout State, Int, DiffEdit, inout Tx) -> Void)?
        let lineClick: (@Sendable (inout State, DiffLineRef, inout Tx) -> Void)?
        let selectEvent: (@Sendable (inout State, DiffSelectEvent, inout Tx) -> Void)?
        let select: (@Sendable (inout State, DiffLineRange?, inout Tx) -> Void)?
        let comment: (@Sendable (inout State, DiffLineRange, inout Tx) -> Void)?
        let commentFilter: (@Sendable (Int, DiffLineRef) -> Bool)?

        init(_ view: DiffView) {
            get = view.get
            set = view.set
            edit = view.onEditHandler
            lineClick = view.onLineClickHandler
            select = view.onSelectHandler
            selectEvent = view.onSelectEventHandler
            comment = view.onCommentHandler
            commentFilter = view.commentFilterHandler
        }
    }

    private final class RowActions: @unchecked Sendable {
        private let lock = NSLock()
        private var definition: RowDefinition

        init(_ definition: RowDefinition) { self.definition = definition }

        func update(_ definition: RowDefinition) { lock.withLock { self.definition = definition } }

        var current: RowDefinition { lock.withLock { definition } }
    }

    private var boundRowActions: RowActions?

    private func withRowActions(_ actions: RowActions) -> Self {
        var view = self
        view.boundRowActions = actions
        return view
    }

    private var eventSource: RowActions {
        boundRowActions ?? RowActions(RowDefinition(self))
    }

    private func renderContainer(hostState: State?, diffState st: DiffState, cx: Cx<State>) -> El<State> {
        let k = kit
        let syntaxTheme = customSyntaxTheme ?? SyntaxTheme.fromKit(k)
        let font: TextStyle
        let baseLineH: Float
        if let customCodeFont {
            var resolved = customCodeFont
            let resolvedH: Float
            if let explicit = resolved.lineHeight, explicit > 0 {
                resolvedH = explicit
            } else {
                resolvedH = (resolved.size * 1.25).rounded(.up)
                resolved.lineHeight = resolvedH
            }
            font = resolved
            baseLineH = resolvedH
        } else {
            font = k.ty.diffCodeFont
            baseLineH = DiffLayout.lineHeight * k.textScale()
        }
        let lineH = baseLineH * look.lineHeightMultiplier
        // Line-number gutters follow the font's measured digit advance (`Look::adv`, upstream a916e15cb).
        let columnAdvance = DiffMeasure.monoAdvance(font)
        let plusY: Float = max(0, (lineH - 16 * k.textScale()) / 2)
        st.setLineHeight(lineH)
        st.viewportMetrics.setHeader(height: look.showHeader ? measuredHeaderHeight : 0, sticky: useStickyHeaders, scale: k.textScale())

        let scrollBarStyle: KitScrollBarStyle? = switch scrollBarMode {
        case .none: nil
        case .kit: KitScrollBarStyle.fromKit(k)
        case .styled(let style): style
        }
        let labelsVersion = DiffLabels.fingerprint(labelsHandler)

        let addColor = paints[.addCount]
        let delColor = paints[.removeCount]
        let palette = DiffRowPalette(paints, overrides: look.tints)

        var container = El<State>(direction: .column)
            .key(key)
            .dir(.ltr)
            .wFull()
            .bg(paints[.background])
            .border(1, k.c.borderMuted)
            .rounded(k.radius.md)
            .clip()
        if !wholeDocument && scrollBarStyle != nil {
            container = container.grow(1).minH(0)
        }
        if !wholeDocument && look.viewportHeight == 0 && cx.viewport.y > 0 {
            container = container.maxH(cx.viewport.y)
        }

        let index = st.rowIndex
        let multiple = st.files.count > 1
        let singleInteractiveHeader = st.files.count == 1 && hostState != nil && !st.collapsed(file: 0) && look.showHeader
        let inlineHeaders = singleInteractiveHeader || ((wholeDocument || multiple) && look.showHeader)
        let fixedHeader = !st.files.isEmpty && !multiple && !inlineHeaders && look.showHeader
        let entries = inlineHeaders ? index.entries : index.withoutHeaders
        let bodyKey = "\(key)-body"
        let measuredWidth = wholeDocument ? nil : cx.layoutWith(bodyKey, token: "diff-width") { $0[2] }
        let width = measuredWidth ?? max(0, cx.viewport.x - 2)
        st.viewportWidth = width
        let contentWidth = st.wraps || wholeDocument ? 0 : unwrappedContentWidth(st, index: index, font: font, columnAdvance: columnAdvance, viewWidth: width)

        if fixedHeader {
            container = container.child(buildHeader(hostState: hostState, fileIndex: 0, state: st, diff: st.diff,
                                                    addColor: addColor, delColor: delColor))
        }

        // Preserve collapsed single-file behavior (no body mounted while collapsed).
        if fixedHeader && entries.isEmpty {
            return container
        }

        // At fractional DPI a flex child's intrinsic trailing edge may fall between the
        // pixels of its parent's snapped box. Keep the upstream flex layout on that grid.
        let useSingleNodeNumbers = cx.pixelScale == cx.pixelScale.rounded()
        // Allow for whole-pixel rounding when the font does not request exact line heights.
        let scale = max(1, cx.pixelScale)
        let upperLineHeight = (font.resolvedLineHeight * scale).rounded(.up) / scale
        let gutterFitsCode = !st.wraps && font.family == .monospace && font.maxLines == 0
            && upperLineHeight <= lineH
            && syntaxTheme.weights.allSatisfy { $0 == nil || $0 == font.weight }

        let rowStyle = DiffRowStyle(kit: k, look: look, syntaxTheme: syntaxTheme, codeFont: font,
                                    labelsVersion: labelsVersion,
                                    highlighter: Data((hasCustomHighlighter ? highlighter : st.highlighter).id.utf8),
                                    highlightVersion: st.highlightVersion, pixelScale: cx.pixelScale,
                                    wrap: st.wraps, forcedMode: forcedMode, hasComment: onCommentHandler != nil,
                                    columnAdvance: columnAdvance)
        let styleVersion = st.styleVersion(for: rowStyle)
        let rowDefinition = RowDefinition(self)
        let uncachedView = withRowActions(RowActions(rowDefinition))

        var list = El<State>(direction: .column)
            .key("\(key)-rows")
            .wFull()
            .shrink(0)
            .selectionGroup()
            .role(.list)
            .label(resolveLabel(.list))
        if !wholeDocument && !st.wraps && !entries.isEmpty {
            list = list.minW(max(contentWidth, measuredWidth ?? 0))
        }
        // The runtime gives each virtual row its model key. The inner element preserves the
        // app-facing key for its header, code row, gap, or custom annotation.
        let makeRow: (State?, Int) -> VirtualRowContent<State> = { current, i in
            let entry = entries[i]
            let file = entry.file
            let diff = st.files[file]
            let section = index.sections[file]
            let prefix = filePrefix(file)
            // This keyed layout shell preserves the model identity for virtualization.
            // Its content carries the accessible role, name, and position within the list.
            let shell = El<State>(direction: .column).wFull().shrink(0).role(.presentation)
            func decorated(_ element: El<State>) -> El<State> {
                guard let rowDecoration, let current else { return element }
                let global = i + (inlineHeaders ? 0 : (st.only == nil ? file + 1 : 1))
                guard let meta = st.rowMeta(global) else { return element }
                return rowDecoration(current, meta, element)
            }
            let row: El<State>
            switch entry.kind {
            case .header:
                if useStickyHeaders && st.stickyFile == file && inlineHeaders {
                    row = el().h(measuredHeaderHeight)
                } else {
                    row = buildHeader(hostState: hostState == nil ? nil : current, fileIndex: file, state: st,
                                      diff: diff, addColor: addColor, delColor: delColor,
                                      fixedWidth: width > 0 ? width : nil, stickyLeft: !st.wraps)
                }
            case .binary, .empty:
                if let noteBuilder, let current {
                    row = noteBuilder(current, file)
                    break
                }
                let noteKind: DiffLabel
                if diff.isBinary {
                    noteKind = .binaryFile
                } else if case .renamed = diff.status {
                    noteKind = .movedWithoutChanges
                } else if diff.status == .copied {
                    noteKind = .movedWithoutChanges
                } else if diff.status == .added || diff.status == .deleted {
                    noteKind = .emptyFile
                } else if let a = diff.oldMode, let b = diff.newMode, a != b {
                    noteKind = .modeChanged
                } else {
                    noteKind = .noChanges
                }
                let message = resolveLabel(noteKind)
                row = El<State>(direction: .row).key("\(prefix)-\(diff.isBinary ? "binary" : "empty")")
                    .wFull().h(DiffLayout.noteHeight * k.textScale()).itemsCenter()
                    .px(12)
                    .bg(paints[.background])
                    .role("note").label(message)
                    .child(text(message).font(k.ty.caption()).color(paints[.muted]))
            case .line(let local):
                let model = section.rows[local]
                let gutterWidth = DiffLayout.numberWidth(section.digits, advance: columnAdvance)
                func marked(_ side: DiffSide) -> Bool {
                    guard let current, let markedLineHandler, let n = model.line(on: side)?.lineNumber(for: side) else { return false }
                    return markedLineHandler(current, file, side, n)
                }
                let oldMark = marked(.old), newMark = marked(.new)
                let rowPaint: DiffRowHighlights
                if let current, marksHandler != nil || highlightsHandler != nil {
                    rowPaint = DiffRowHighlights.collect(host: current, file: file, row: model, state: st,
                        marks: marksHandler, highlights: highlightsHandler, colors: kit.findHighlightColors())
                } else {
                    rowPaint = DiffRowHighlights()
                }
                let cursor = st.cursorRow == section.first + local + 1 ? st.cursor?.at.side : nil
                func buildLine(_ original: Self) -> El<State> {
                    var view = original
                    view.rowHighlights = rowPaint
                    view.markedOld = oldMark
                    view.markedNew = newMark
                    view.cursorPane = cursor
                    var rendered = view.renderRow(hostState: hostState == nil ? nil : current, fileIndex: file,
                                                  prefix: prefix, rowIdx: local, rows: section.rows, st: st,
                                                  syntaxTheme: syntaxTheme, font: font, columnAdvance: columnAdvance,
                                                  plusY: plusY, useSingleNodeNumbers: useSingleNodeNumbers,
                                                  gutterWidth: gutterWidth, lineH: lineH, palette: palette,
                                                  annotationFixedWidth: !st.wraps && width > 0 ? width : nil,
                                                  annotationStickyLeft: !st.wraps)
                    if rendered.role == .listItem {
                        rendered = rendered.positionInSet(i + 1, size: entries.count)
                    }
                    if rowDecoration != nil { return shell.child(decorated(rendered)) }
                    // An ordinary unwrapped ASCII line fits the gutter's fixed height.
                    if gutterFitsCode, case .unified(let line, _, _) = model, !line.noNewline,
                       line.text.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }) {
                        var fixed = shell.h(lineH).child(rendered.h(lineH))
                        if useSingleNodeNumbers {
                            switch line.kind {
                            case .context: fixed.fixedUnifiedLineKind = .context
                            case .deletion: fixed.fixedUnifiedLineKind = .deletion
                            case .addition: fixed.fixedUnifiedLineKind = .addition
                            }
                        }
                        return fixed
                    }
                    return shell.child(rendered)
                }
                guard entry.key != st.editKey, !wholeDocument, rowDecoration == nil, case .unified(let line, _, _) = model else {
                    return VirtualRowContent(buildLine(uncachedView))
                }
                let copy = line.kind == .context || st.copySide == (line.kind == .deletion ? .old : .new)
                let sides = commentSides(file: file, line: line)
                let appearance = DiffRowAppearance(styleVersion: styleVersion, indexVersion: index.version,
                                                   selected: st.rowSelected(local, file: file, side: nil),
                                                   marked: oldMark || newMark, touchSelectCode: touchSelectCodeEnabled,
                                                   trailingSpaceOnDoubleClick: trailingSpaceOnDoubleClickEnabled,
                                                   keyboardEnabled: keyboardEnabled, cursor: cursor,
                                                   lineVersions: st.lineVersions(file: file, row: model), highlights: rowPaint,
                                                   canCommentOld: sides.old, canCommentNew: sides.new,
                                                   position: i, count: entries.count)
                return memoizedVirtualRow("\(key)-\(entry.key)", deps: appearance, variant: line.kind == .context ? nil : copy,
                            variantsShareLayout: true, makeContext: { RowActions(rowDefinition) },
                            updateContext: { $0.update(rowDefinition) }) { actions in
                    buildLine(withRowActions(actions))
                }
            }
            return VirtualRowContent(shell.child(decorated(row)))
        }
        if wholeDocument {
            let rows = entries.indices.map { i in
                makeRow(hostState, i).element.key("\(key)-\(entries[i].key)")
            }
            return container.child(list.children(rows))
        }
        list = list.virtualRowsKeyWith(count: entries.count, estimatedRowHeight: lineH, keyUTF8: { _, i, emit in
            entries[i].identity.emit(prefix: key, emit)
        }, buildContent: { current, i in makeRow(current, i) })
            .virtualRowsVersion(index.version)
            .virtualOverscan(0.6, 0.3)
        if hostState != nil {
            list = list.onVisibleRows { [get, set, onVisibleFileHandler, onVisibleRowsHandler] host, visible in
                var d = get(host)
                let update = d.setVisibleRows(visible, index: index, inlineHeaders: inlineHeaders)
                if update.stateChanged { set(&host, d) }
                if let file = update.reported { onVisibleFileHandler?(&host, file) }
                let rebuild = onVisibleRowsHandler?(&host, visible) ?? false
                return rebuild || update.stickyChanged || (update.reported != nil && onVisibleFileHandler != nil)
            }
        }
        var body = El<State>(direction: .column).key(bodyKey).wFull()
        if st.wraps {
            body = body.scrollY()
        } else if st.mode == .split {
            // Unwrapped split panes stay pinned inside the viewport; both code columns follow the
            // viewport's horizontal offset live, with zero view commits.
            let sx = st.splitScrollX
            body = body.scrollXY().onScrollOffset { at in
                sx.set(Vec2(-at.offset.x, 0))
            }
        } else {
            body = body.scrollXY()
        }
        if let onScrollOffsetHandler {
            body = body.chainScrollOffset(onScrollOffsetHandler)
        }
        if scrollBarStyle != nil {
            body = body.grow(1).minH(0)
        }
        if look.viewportHeight > 0 {
            // A custom height capped the body below a single-file header.
            body = body.maxH(look.viewportHeight + (singleInteractiveHeader ? measuredHeaderHeight : 0))
        } else if cx.viewport.y > 0 {
            let header = fixedHeader ? measuredHeaderHeight : 0
            body = body.maxH(singleInteractiveHeader ? cx.viewport.y : max(0, cx.viewport.y - header - 2)).shrink(1)
        }
        body = body.child(list)
        // A pre-frame request cannot know whether a header will be shown.
        // A visible-row report can rebuild the view before its first geometry
        // callback. Keep the pending anchor through that rebuild, then consume
        // it once so later hand scrolling does not replay the request.
        let metrics = st.viewportMetrics
        if !singleInteractiveHeader || st.navigationRow == nil {
            metrics.stageFirstAnchor(nil)
        } else if st.firstVisibleRow == nil, let row = st.navigationRow, index.entries.indices.contains(row) {
            let top = index.anchorBelowHeader(for: row, lineHeight: lineH,
                                              headerHeight: metrics.coveredHeight, textScale: kit.textScale())
            metrics.stageFirstAnchor("\(key)-\(index.entries[top].key)", resetOrigin: row == 0)
        }
        if metrics.hasFirstAnchor {
            body = body.onScroll { _, _, tx in
                guard let anchor = metrics.takeFirstAnchor() else { tx.liveOnly(); return }
                if anchor.resetOrigin { tx.scrollToInstant(bodyKey, x: 0, y: 0) }
                tx.scrollKeyTo(anchor.row, at: 0)
            }
        }

        let stickyOverlayHeader: El<State>? = if useStickyHeaders, inlineHeaders, let file = st.stickyFile,
            st.files.indices.contains(file), !st.collapsed(file: file) {
            buildHeader(hostState: hostState, fileIndex: file, state: st, diff: st.files[file],
                        addColor: addColor, delColor: delColor, fixedWidth: width > 0 ? width : nil,
                        isSticky: true)
        } else {
            nil
        }

        if let stickyOverlayHeader, !singleInteractiveHeader && scrollBarStyle == nil {
            let overlay = El<State>(direction: .column).absolute(x: 0, y: 0)
                .w(max(width, contentWidth)).stickyTop()
                .child(stickyOverlayHeader.stickyLeft())
            body = body.child(overlay)
        }

        var scrollableBody = body
        if let style = scrollBarStyle {
            let defaultTop: Float = useStickyHeaders ? measuredHeaderHeight : 0
            let vStyle = style.topOffset == 0
                ? style.trackOffset(top: defaultTop, end: style.endOffset)
                : style
            scrollableBody = st.wraps
                ? scrollableBody.scrollBarStyled(vStyle, viewportKey: bodyKey)
                : scrollableBody.scrollBarsXYStyled(vertical: vStyle, horizontal: style.horizontal(), viewportKey: bodyKey)
        }

        if let stickyOverlayHeader, singleInteractiveHeader || scrollBarStyle != nil {
            return container.child(scrollableBody).child(stickyOverlayHeader.absolute(x: 0, y: 0).wFull())
        }
        return container.child(scrollableBody)
    }

    /// How wide unwrapped content is, so the list doesn't change width as rows are built
    /// (`View::content_width`). Uses measured rendered line widths (cached per `(font, fontEpoch)`)
    /// so the trailing end of every line is reachable regardless of platform monospace metrics,
    /// wide scripts, tabs, or custom `codeFont` settings. In split mode, both panes stay inside the
    /// viewport while the list grows by the widest pane's horizontal overflow so `scrollXY` drives
    /// synchronized horizontal scrolling.
    private func unwrappedContentWidth(
        _ st: DiffState, index: DiffRowIndex, font: TextStyle, columnAdvance: Float, viewWidth w: Float
    ) -> Float {
        let pads = DiffLayout.codeLeading + DiffLayout.codeTrailing
        func digits(_ f: Int) -> Int { index.sections.indices.contains(f) ? index.sections[f].digits : 3 }
        if st.mode == .split {
            let halfW = max(0, (w - 1) / 2)
            var overflow: Float = 0
            for f in st.files.indices where st.only == nil || st.only == f {
                let lineW = st.fileCodeWidth(file: f, font: font, tabSize: look.tabSize)
                guard lineW > 0 else { continue }
                let codeW = lineW + pads
                let colW = st.singleColumn(file: f) != nil ? w : halfW
                let gutterW = DiffLayout.barWidth + DiffLayout.numberWidth(digits(f), advance: columnAdvance)
                overflow = max(overflow, max(0, codeW - max(0, colW - gutterW)))
            }
            return w + overflow
        }
        var widest: Float = 0
        for f in st.files.indices where st.only == nil || st.only == f {
            let lineW = st.fileCodeWidth(file: f, font: font, tabSize: look.tabSize)
            guard lineW > 0 else { continue }
            widest = max(widest, DiffLayout.barWidth + 2 * DiffLayout.numberWidth(digits(f), advance: columnAdvance) + lineW + pads)
        }
        return widest
    }

    private func renderRow(
        hostState: State?,
        fileIndex: Int,
        prefix: String,
        rowIdx: Int,
        rows: [DiffRow],
        st: DiffState,
        syntaxTheme: SyntaxTheme,
        font: TextStyle,
        columnAdvance: Float,
        plusY: Float,
        useSingleNodeNumbers: Bool,
        gutterWidth: Float,
        lineH: Float,
        palette: DiffRowPalette,
        annotationFixedWidth: Float? = nil,
        annotationStickyLeft: Bool = false
    ) -> El<State> {
        switch rows[rowIdx] {
        case .gap(let gap):
            let totalGutterW = DiffLayout.barWidth + (st.mode == .unified ? 2 * gutterWidth : gutterWidth)
            let file = st.files[fileIndex]
            return buildGapRow(fileIndex: fileIndex, prefix: prefix, gap: gap, height: DiffLayout.gapHeight * kit.textScale(), gutterWidth: totalGutterW,
                               columnAdvance: columnAdvance, expandable: st.canExpand(file: fileIndex) || fetchText != nil,
                               nextHeader: file.hunks.indices.contains(gap.index) ? file.hunks[gap.index].header : nil,
                               fixedWidth: annotationFixedWidth, fill: look.foldRow == .lineInfo ? palette.separator : palette.gap)
        case .annotation(let ann):
            var note = buildAnnotation(hostState: hostState, prefix: prefix, ann: ann)
            if annotationStickyLeft { note = note.stickyLeft(0) }
            return annotationFixedWidth.map { note.w($0) } ?? note.wFull()
        case let .splitAnnotations(owner, old, new):
            return buildSplitAnnotations(hostState: hostState, prefix: prefix, owner: owner, old: old, new: new,
                                         single: st.singleColumn(file: fileIndex), viewWidth: annotationFixedWidth)
        case let .unified(line, intraOld, intraNew):
            return buildUnifiedRow(
                prefix: prefix,
                rowIdx: rowIdx,
                file: fileIndex,
                line: line,
                intraOld: intraOld,
                intraNew: intraNew,
                st: st,
                syntaxTheme: syntaxTheme,
                font: font,
                plusY: plusY,
                useSingleNodeNumbers: useSingleNodeNumbers,
                gutterWidth: gutterWidth,
                lineH: lineH,
                palette: palette
            )
        case let .splitPair(oldLine, newLine, oldChanged, newChanged):
            return buildSplitPairRow(
                prefix: prefix,
                rowIdx: rowIdx,
                file: fileIndex,
                oldLine: oldLine,
                newLine: newLine,
                oldChanged: oldChanged,
                newChanged: newChanged,
                st: st,
                syntaxTheme: syntaxTheme,
                font: font,
                plusY: plusY,
                useSingleNodeNumbers: useSingleNodeNumbers,
                gutterWidth: gutterWidth,
                lineH: lineH,
                palette: palette,
                viewWidth: annotationFixedWidth
            )
        case .splitOnly(let line):
            return buildSplitOnlyRow(
                prefix: prefix,
                rowIdx: rowIdx,
                file: fileIndex,
                line: line,
                st: st,
                syntaxTheme: syntaxTheme,
                font: font,
                plusY: plusY,
                useSingleNodeNumbers: useSingleNodeNumbers,
                gutterWidth: gutterWidth,
                lineH: lineH,
                palette: palette,
                viewWidth: annotationFixedWidth
            )
        }
    }

    // MARK: Header

    private func buildHeader(
        hostState: State?,
        fileIndex: Int,
        state st: DiffState,
        diff: FileDiff,
        addColor: Color,
        delColor: Color,
        fixedWidth: Float? = nil,
        stickyLeft: Bool = false,
        isSticky: Bool = false
    ) -> El<State> {
        let k = kit
        let prefix = filePrefix(fileIndex)
        let collapsed = st.collapsed(file: fileIndex)
        let section = st.files.indices.contains(fileIndex) ? st.rowIndex.sections[fileIndex] : nil
        let additions = section?.additions ?? 0
        let deletions = section?.deletions ?? 0
        let renamedFrom: String? = if case .renamed(let from) = diff.status { from } else { nil }
        let headerLabel = resolveLabel(.fileSummary(
            path: diff.path,
            renamedFrom: renamedFrom,
            additions: additions,
            deletions: deletions
        ))

        var hdr: El<State>
        if let customHeader = fileHeaderBuilder, let hostState {
            let inner = El<State>(direction: .row)
                .key("\(prefix)-inner")
                .wFull()
                .hFull()
                .grow(1)
                .minW(0)
                .minH(0)
                .itemsCenter()
                .child(customHeader(hostState, fileIndex, collapsed))
            hdr = El<State>(direction: .row)
                .key("\(prefix)-header")
                .role(.heading)
                .label(headerLabel)
                .shrink(0)
                .h(measuredHeaderHeight)
                .itemsCenter()
                .bg(paints[.header])
                .child(inner)
        } else {
            let titleText: String = switch diff.status {
            case .renamed(let from): "\(from) → \(diff.newPath)"
            default: diff.path
            }

            let foldSummaryText: String = {
                switch look.foldRow {
                case .summary:
                    return titleText
                case .lineInfo:
                    return "\(titleText)  (\(diff.hunks.count) hunk\(diff.hunks.count == 1 ? "" : "s"))"
                }
            }()

            let statusColor: Color = switch diff.status {
            case .added: k.c.success.fg
            case .deleted: k.c.danger.fg
            case .modified: k.c.warning.fg
            case .renamed, .copied: k.c.textAccent
            }

            let foldBtn = k.applyHoverMotion(
                El<State>(direction: .row)
                    .key("\(prefix)-fold")
                    .role(.button)
                    .label(resolveLabel(collapsed ? .expandFile : .collapseFile))
                    .expanded(!collapsed)
                    .focusable()
                    .itemsCenter()
                    .gap(6)
                    .child(icon(collapsed ? KitIcons.chevronRight : KitIcons.chevronDown, size: 14).color(paints[.muted]))
                    .child(text(foldSummaryText).font(k.ty.uiMedium).color(paints[.text]))
                    .onClick { [get, set, key] (s: inout State, tx: inout Tx) in
                        var d = get(s)
                        let sticky = d.stickyFile == fileIndex
                        let collapsing = !d.collapsed(file: fileIndex)
                        d.setCollapsed(file: fileIndex, collapsing)
                        if sticky || (!collapsing && d.files.count == 1) {
                            if d.files.count == 1 {
                                // A single-file body is unmounted while closed.
                                // Its first report must anchor the newly mounted
                                // header, even when the viewport was parked.
                                d.firstVisibleRow = nil
                                d.navigationRow = 0
                                tx.scrollTo("\(key)-body", offset: .zero, animated: false)
                            } else {
                                d.scrollToFile(fileIndex, keyPrefix: key, tx: &tx)
                            }
                        }
                        set(&s, d)
                        fileToggle?(&s, fileIndex, !collapsing, &tx)
                    }
            )

            let statusBadge = El<State>(direction: .row)
                .key("\(prefix)-status")
                .px(6)
                .py(2)
                .rounded(k.radius.sm)
                .bg(k.alpha(statusColor, 0.14))
                .child(text(resolveLabel(.fileStatus(diff.status))).font(k.ty.caption()).color(statusColor))

            var stats = El<State>(direction: .row)
                .gap(6)
                .itemsCenter()
            if additions > 0 {
                stats = stats.child(text("+\(additions)").key("\(prefix)-adds").font(k.ty.mono).color(addColor))
            }
            if deletions > 0 {
                stats = stats.child(text("−\(deletions)").key("\(prefix)-dels").font(k.ty.mono).color(delColor))
            }

            let modeLabel = (st.mode == .unified) ? "Split" : "Unified"
            let modeBtn = k.applyHoverMotion(
                El<State>(direction: .row)
                    .key("\(prefix)-mode")
                    .role(.button).label(st.mode == .unified ? "Switch to split view" : "Switch to unified view")
                    .focusable()
                    .px(8)
                    .py(3)
                    .rounded(k.radius.sm)
                    .border(1, k.c.borderMuted)
                    .hover(k.c.surfaceHover)
                    .onClick { [get, set] s in
                        var d = get(s)
                        d.setMode(d.mode == .unified ? .split : .unified)
                        set(&s, d)
                    }
                    .child(text(modeLabel).font(k.ty.caption()).color(paints[.muted]).a11yHidden())
            )

            let wrapBtn = k.applyHoverMotion(
                El<State>(direction: .row)
                    .key("\(prefix)-wrap")
                    .role(.button).label(st.wrap ? "Unwrap lines" : "Wrap lines")
                    .focusable()
                    .px(8)
                    .py(3)
                    .rounded(k.radius.sm)
                    .border(1, st.wrap ? k.c.textAccent : k.c.borderMuted)
                    .hover(k.c.surfaceHover)
                    .onClick { [get, set] s in
                        var d = get(s)
                        d.toggleWrap()
                        set(&s, d)
                    }
                    .child(text("Wrap").font(k.ty.caption()).color(st.wrap ? k.c.textAccent : paints[.muted]).a11yHidden())
            )

            let copyBtn = k.applyHoverMotion(
                El<State>(direction: .row)
                    .key("\(prefix)-copy")
                    .role(.button).label(st.copiedToastVisible ? "Copied" : "Copy")
                    .focusable()
                    .px(8)
                    .py(3)
                    .rounded(k.radius.sm)
                    .border(1, k.c.borderMuted)
                    .hover(k.c.surfaceHover)
                    .gap(4)
                    .itemsCenter()
                    .onClick { [get, set, onCopyHandler] (s: inout State, tx: inout Tx) in
                        var d = get(s)
                        let txt = d.copyText()
                        d.copiedToastVisible = true
                        set(&s, d)
                        tx.copyText(txt)
                        onCopyHandler?(&s, txt, &tx)
                    }
                    .child(icon(st.copiedToastVisible ? KitIcons.check : KitIcons.copy, size: 12).color(paints[.muted]))
                    .child(text(st.copiedToastVisible ? "Copied" : "Copy").font(k.ty.caption()).color(paints[.muted]).a11yHidden())
            )

            var actionsRow = El<State>(direction: .row)
                .gap(8)
                .itemsCenter()
                .child(stats)
                .child(modeBtn)
                .child(wrapBtn)
                .child(copyBtn)
            if let custom = headerActionsBuilder, let hostState {
                actionsRow = actionsRow.child(
                    El<State>(direction: .row)
                        .key("\(prefix)-actions")
                        .itemsCenter()
                        .child(custom(hostState, fileIndex))
                )
            }

            var leftHeader = El<State>(direction: .row)
                .gap(8)
                .itemsCenter()
                .child(foldBtn)
            if diff.status != .modified {
                leftHeader = leftHeader.child(statusBadge)
            }
            if let oldMode = diff.oldMode, let newMode = diff.newMode, oldMode != newMode {
                leftHeader = leftHeader.child(
                    text("\(oldMode) → \(newMode)").key("\(prefix)-mode-change").font(k.ty.caption()).color(paints[.faint])
                )
            }
            hdr = El<State>(direction: .row)
                .key("\(prefix)-header")
                .role(.heading)
                .label(headerLabel)
                .shrink(0)
                .h(measuredHeaderHeight)
                .px(12)
                .itemsCenter()
                .justifyBetween()
                .bg(paints[.header])
                .child(leftHeader)
                .child(actionsRow)
        }

        let divider = El<State>(direction: .column).h(1).bg(paints[.border]).a11yHidden()
        if fileIndex > 0 && !isSticky && st.stickyFile != fileIndex {
            hdr = hdr.child(divider.key("\(prefix)-header-top").pin(top: 0, right: 0, left: 0))
        }
        hdr = hdr.child(divider.key("\(prefix)-header-bottom").pin(right: 0, bottom: 0, left: 0))
        if stickyLeft { hdr = hdr.stickyLeft(0) }
        return if let fixedWidth { hdr.w(fixedWidth) } else { hdr.wFull() }
    }

    // MARK: Gap & Annotation Rows

    private func buildGapRow(
        fileIndex: Int,
        prefix: String,
        gap: DiffGap,
        height: Float,
        gutterWidth: Float,
        columnAdvance: Float,
        expandable: Bool,
        nextHeader: String?,
        fixedWidth: Float?,
        fill: Color
    ) -> El<State> {
        let k = kit
        if look.foldRow == .lineInfo {
            let hidden = expandable ? max(0, gap.count) : 0
            let hiddenU32 = UInt32(clamping: hidden)
            let labelStr = resolveLabel(.unmodifiedLines(hiddenU32))
            let bar = El<State>(direction: .row).key("\(prefix)-gap-\(gap.index)")
                .wFull().h(height).itemsCenter().bg(fill).role(.group).label(labelStr)
            var separatorFont = k.ty.ui.lh(height)
            separatorFont.size = customCodeFont?.size ?? k.ty.diffCodeFont.size
            let countKey = "\(prefix)-gap-\(gap.index)-count"
            var inner = El<State>(direction: .row).key("\(prefix)-gap-\(gap.index)-inner").h(height).minW(0)
            if let fixedWidth { inner = inner.maxW(fixedWidth).stickyLeft(0) }
            guard hidden > 0 else {
                return bar.child(inner.px(columnAdvance).itemsCenter()
                    .child(text(labelStr).key(countKey).font(separatorFont).color(paints[.faint])))
            }
            let w = max(24, gutterWidth - 2)
            let stepU32 = UInt32(clamping: min(hidden, DiffLayout.expandStep))
            let steps: [(DiffExpand, String, String)] = if gap.atStart {
                [(.up, "\(prefix)-gap-\(gap.index)-up", resolveLabel(.showMoreLinesAbove(stepU32)))]
            } else if gap.atEnd {
                [(.down, "\(prefix)-gap-\(gap.index)-down", resolveLabel(.showMoreLinesBelow(stepU32)))]
            } else if hidden <= DiffLayout.expandStep {
                [(.all, "\(prefix)-gap-\(gap.index)-all", resolveLabel(.showHiddenLines(hiddenU32)))]
            } else {
                [
                    (.down, "\(prefix)-gap-\(gap.index)-down", resolveLabel(.showMoreLinesBelow(UInt32(DiffLayout.expandStep)))),
                    (.up, "\(prefix)-gap-\(gap.index)-up", resolveLabel(.showMoreLinesAbove(UInt32(DiffLayout.expandStep)))),
                ]
            }
            let btnH: Float = steps.count == 2 ? (height - 2) / 2 : height
            var btnCol = El<State>(direction: .column).key("\(prefix)-gap-\(gap.index)-btns").w(w + 2).h(height).gap(2).bg(paints[.background])
            for (how, btnKey, a11yLabel) in steps {
                let glyph = switch how {
                case .up: DiffLayout.lineInfoDownIcon
                case .down: DiffLayout.lineInfoUpIcon
                case .all: DiffLayout.lineInfoAllIcon
                }
                let size = 16 * k.textScale()
                btnCol = btnCol.child(
                    El<State>(direction: .row)
                        .key(btnKey)
                        .w(w).h(btnH)
                        .itemsCenter().justifyCenter()
                        .bg(fill)
                        .hoverGroup().hoverMotion(Anim<Float>.instant, Anim<Float>.instant).cursor(.pointer)
                        .role(.button)
                        .label(a11yLabel)
                        .child(icon(glyph, size: size).color(paints[.faint]).groupColor(paints[.text])
                            .absolute(x: (w - size) / 2, y: (btnH - size) / 2))
                        .onClick { [get, set] (s: inout State, tx: inout Tx) in
                            var d = get(s)
                            let fetch = d.requestExpand(file: fileIndex, gap: gap.index, direction: tx.mods.shift ? .all : how)
                            set(&s, d)
                            if fetch { fetchText?(&s, fileIndex, &tx) }
                        }
                )
            }
            let underlined: El<State> = rich(labelStr, [RichSpan(0..<labelStr.utf8.count).underline(color: paints[.faint])])
            let wordsBtn = El<State>(direction: .row)
                .key("\(prefix)-gap-\(gap.index)-words")
                .h(height)
                .itemsCenter()
                .cursor(.pointer)
                .role(.button)
                .label(labelStr)
                .onClick { [get, set] (s: inout State, tx: inout Tx) in
                    var d = get(s)
                    let fetch = d.requestExpandAround(file: fileIndex, gap: gap.index)
                    set(&s, d)
                    if fetch { fetchText?(&s, fileIndex, &tx) }
                }
                .child(text(labelStr).key(countKey).font(separatorFont).color(paints[.faint]).groupOpacity(1, 0))
                .child(underlined.key("\(prefix)-gap-\(gap.index)-underlined").font(separatorFont)
                    .color(paints[.faint]).groupOpacity(0, 1).absolute(x: 0, y: 0).a11yHidden())
            let content = El<State>(direction: .row).h(height).px(columnAdvance).itemsCenter()
                .hoverGroup().hoverMotion(Anim<Float>.instant, Anim<Float>.instant).cursor(.pointer)
                .child(wordsBtn)
            return bar.child(inner.child(btnCol).child(content))
        }

        let id = "\(prefix)-gap-\(gap.index)"
        let hidden = expandable ? max(0, gap.count) : 0
        let hiddenU32 = UInt32(clamping: hidden)
        let stepU32 = UInt32(clamping: min(hidden, DiffLayout.expandStep))
        let count = resolveLabel(.unchangedLines(hiddenU32))
        var small = k.ty.mono.lh(16)
        small.size = 12

        let expand: @Sendable (DiffExpand, inout State, inout Tx) -> Void = { [get, set, fetchText] direction, state, tx in
            var diff = get(state)
            let fetch = diff.requestExpand(file: fileIndex, gap: gap.index, direction: direction)
            set(&state, diff)
            if fetch { fetchText?(&state, fileIndex, &tx) }
        }
        func button(_ suffix: String, _ label: String, _ glyph: SVGIcon, _ direction: DiffExpand) -> El<State> {
            k.applyHoverMotion(
                El<State>(direction: .row).key("\(id)-\(suffix)").size(24, 24)
                    .itemsCenter().justifyCenter().rounded(6).hover(k.c.surfaceHover).cursor(.pointer)
                    .role(.button).focusable().label(label)
                    .child(icon(glyph, size: 16).color(paints[.muted]))
                    .onClick { state, tx in expand(direction, &state, &tx) }
            )
        }
        var buttons = El<State>(direction: .row).key("\(id)-buttons")
            .w(gutterWidth).h(height).gap(2).itemsCenter().justifyCenter()
        if expandable {
            if hidden <= DiffLayout.expandStep {
                buttons = buttons.child(button("all", resolveLabel(.showHiddenLines(hiddenU32)), DiffLayout.expandAllIcon, .all))
            } else {
                if !gap.atStart {
                    buttons = buttons.child(button("down", resolveLabel(.showMoreLinesBelow(stepU32)), DiffLayout.expandDownIcon, .down))
                }
                if !gap.atEnd {
                    buttons = buttons.child(button("up", resolveLabel(.showMoreLinesAbove(stepU32)), DiffLayout.expandUpIcon, .up))
                }
            }
        }

        var inner = El<State>(direction: .row).key("\(id)-inner").h(height).itemsCenter().gap(12).child(buttons)
        if let fixedWidth { inner = inner.maxW(fixedWidth).stickyLeft(0) }
        if hidden > 0 {
            var words = El<State>(direction: .row).px(6)
            if hidden > DiffLayout.expandStep {
                words = k.applyHoverMotion(
                    words.key("\(id)-all").h(24).itemsCenter().rounded(6).hover(k.c.surfaceHover).cursor(.pointer)
                        .role(.button).focusable().label(resolveLabel(.showAllLines(hiddenU32))).onClick { state, tx in expand(.all, &state, &tx) }
                )
            }
            inner = inner.child(words.child(text(count).key("\(id)-count").font(small).color(paints[.muted])))
        }
        if let nextHeader {
            inner = inner.child(text(nextHeader).key("\(id)-header").font(small).color(paints[.faint]).singleLine())
        }
        let label = nextHeader.map { resolveLabel(.unchangedLinesBefore(count: hiddenU32, header: $0)) }
            ?? resolveLabel(.unchangedLines(hiddenU32))
        return El<State>(direction: .row).key(id).wFull().h(height).itemsCenter().bg(fill).role(.group).label(label).child(inner)
    }

    private func buildAnnotation(hostState: State?, prefix: String, ann: DiffAnnotation) -> El<State> {
        let noteBody: El<State>
        if let custom = annotationBuilder, let hostState {
            noteBody = custom(hostState, ann)
        } else {
            let k = kit
            noteBody = El<State>(direction: .column)
                .minH(DiffLayout.noteHeight * k.textScale())
                .px(16)
                .py(6)
                .bg(k.c.surfaceFloat)
                .borderSides(top: 1, bottom: 1, color: k.c.borderMuted)
                .child(
                    El<State>(direction: .row)
                        .gap(6)
                        .child(text(ann.author ?? "Note").font(k.ty.caption()).color(k.c.textAccent))
                        .child(text("L\(ann.line)").font(k.ty.mono).color(paints[.faint]))
                )
                .child(text(ann.body).font(k.ty.body).color(paints[.text]))
        }

        return El<State>(direction: .column).key("\(prefix)-note-\(ann.id)").child(noteBody)
    }

    private func buildSplitAnnotations(
        hostState: State?, prefix: String, owner: DiffLineRef, old: [DiffAnnotation], new: [DiffAnnotation], single: DiffSide?,
        viewWidth: Float? = nil
    ) -> El<State> {
        var row = El<State>(direction: .row)
            .key("\(prefix)-split-\(owner.side.rawValue)-\(owner.line)-notes")
            .wFull()
            .itemsStart()
        // Unwrapped, the notes pin inside their respective halves of the viewport (`View::line`).
        if let viewWidth { row = row.w(viewWidth).stickyLeft(0) }
        for side in [DiffSide.old, .new] where single == nil || single == side {
            var column = El<State>(direction: .column).key(side.rawValue).wFrac(single == nil ? 0.5 : 1).minW(0)
            if let viewWidth { column = column.maxW(single == nil ? (viewWidth / 2).rounded(.down) : viewWidth) }
            for ann in side == .old ? old : new {
                column = column.child(buildAnnotation(hostState: hostState, prefix: prefix, ann: ann).wFull())
            }
            row = row.child(column)
        }
        return row
    }

    // MARK: Gutter & Line Selection Helpers

    // `numberCell` is split into `@inline(never)` pieces so the long `El` builder chains don't
    // all share one debug-build frame on top of `renderContainer`/`buildUnifiedRow` (their
    // combined frames overflowed the 512 KB Swift Testing thread stack). No behavior change.
    private func numberCell(
        cellKey: String,
        number: Int?,
        font: TextStyle,
        useSingleNodeNumbers: Bool,
        width: Float,
        rowIdx: Int,
        file: Int,
        side: DiffSide,
        lineH: Float,
        colors: DiffRowPalette.Row,
        unifiedLine: DiffLine? = nil
    ) -> El<State> {
        let labelStr = number.map(String.init) ?? ""
        let opposite: DiffSide = side == .old ? .new : .old
        let point = number.map { DiffLineRef(side: side, line: UInt32(clamping: max(0, $0))) }
            ?? unifiedLine?.lineNumber(for: opposite).map { DiffLineRef(side: opposite, line: $0) }
        let cell: El<State>
        if useSingleNodeNumbers && !labelStr.isEmpty {
            cell = text(labelStr).font(font).noWrap().textAlign(.trailing).color(colors.number)
                .key(cellKey).w(width).minH(lineH).selfStretch().px(8).shrink(0)
        } else {
            cell = numberLabelCell(labelStr: labelStr, cellKey: cellKey, font: font, width: width, lineH: lineH, ink: colors.number)
        }
        // In unified mode the enclosing sticky gutter already paints this fill.
        let painted = (unifiedLine == nil ? cell.bg(colors.gutter) : cell).a11yHidden()
        guard let point else { return painted }
        return attachNumberCellHandlers(painted, point: point, rowIdx: rowIdx, file: file, side: side, lineH: lineH)
    }

    @inline(never)
    private func numberLabelCell(labelStr: String, cellKey: String, font: TextStyle, width: Float, lineH: Float, ink: Color) -> El<State> {
        let cell = El<State>(direction: .row).key(cellKey).w(width).minH(lineH)
            .selfStretch().px(8).justifyEnd().itemsStart().shrink(0).color(ink)
        guard !labelStr.isEmpty else { return cell }
        return cell.child(text(labelStr).font(font).color(ink).noWrap().shrink(0))
    }

    @inline(never)
    private func commentButton(
        key: String, file: Int, point: DiffLineRef, centeredIcon: Bool, visible: Bool
    ) -> El<State> {
        // Fractional DPI rounds the child box separately. Keep that layout where the
        // glyph and its hit target cannot share a single pixel-aligned canvas.
        let size = 16 * kit.textScale()
        let button: El<State>
        if centeredIcon {
            button = icon(DiffLayout.commentButtonIcon, size: size).color(paints[.onAccent])
        } else {
            button = El<State>(direction: .row).itemsCenter().justifyCenter()
                .child(icon(DiffLayout.commentIcon, size: 12 * kit.textScale()).color(paints[.onAccent]))
        }
        var element = button
            .key(key)
            .size(size, size)
            .rounded(4)
            .bg(paints[.accent])
            .cursor(.pointer)
        if !visible { element.groupOpacity = (0, 1) }
        element.role = .button
        element.a11yLabel = resolveLabel(.commentLine)
        let events = eventSource
        return element.onClick { [events, forcedMode] (s: inout State, tx: inout Tx) in
            let actions = events.current
            if let filter = actions.commentFilter, !filter(file, point) {
                return
            }
            var d = actions.get(s)
            if let forcedMode { d.mode = forcedMode }
            let lines = if let sel = d.selectedRange, sel.file == file, d.contains(sel, at: point) {
                sel
            } else {
                DiffLineRange(file: file, start: point, end: point)
            }
            actions.comment?(&s, lines, &tx)
        }
    }

    @inline(never)
    private func attachNumberCellHandlers(
        _ cell: El<State>,
        point: DiffLineRef,
        rowIdx: Int,
        file: Int,
        side: DiffSide,
        lineH: Float
    ) -> El<State> {
        let mode = forcedMode
        let events = eventSource
        let focusKey = key
        let focusOnPress = keyboardEnabled
        func install(_ handlers: inout ElementHandlers<State>) {
            handlers.onPointerDown = { [events] (s: inout State, press: PointerPress, tx: inout Tx) in
                let actions = events.current
                var d = actions.get(s)
                if let mode { d.mode = mode }
                guard d.files.indices.contains(file) else { return }
                if focusOnPress || actions.selectEvent != nil { tx.focus(focusKey, ring: false) }
                d.cursorBeforePress = d.cursor
                d.setCursor(DiffCursor(file: file, at: point))
                d.selectionBeforePress = d.selectedRange
                if d.selectionFile != file { d.selection.step(.set(nil)) }
                d.selectionFile = file
                let lineIndex = d.rowIndex.sections[file].lineIndex
                d.selection.step(.press(at: point, column: .numbers, shift: press.mods.shift)) { ref in
                    lineIndex[ref].map(UInt32.init)
                }
                actions.set(&s, d)
                actions.lineClick?(&s, point, &tx)
                if d.selectionBeforePress != d.selectedRange {
                    actions.selectEvent?(&s, DiffSelectEvent(file: file, phase: .active(d.selectedRange)), &tx)
                }
            }
            handlers.onDrag = { [events] (s: inout State, drag: Drag, tx: inout Tx) in
                let actions = events.current
                var d = actions.get(s)
                if let mode { d.mode = mode }
                guard d.selection.isTracking, d.selectionFile == file else { return }
                let rows = d.rows(file: file)
                guard rows.indices.contains(rowIdx) else { return }
                var targetIdx = rowIdx
                var remaining = drag.local.y
                func height(at i: Int) -> Float {
                    switch rows[i] {
                    case .gap, .annotation, .splitAnnotations: rows[i].baseHeight * d.viewportMetrics.textScale
                    case .unified, .splitOnly, .splitPair: lineH
                    }
                }
                while remaining < 0 && targetIdx > 0 {
                    targetIdx -= 1
                    remaining += height(at: targetIdx)
                }
                while targetIdx + 1 < rows.count && remaining >= height(at: targetIdx) {
                    remaining -= height(at: targetIdx)
                    targetIdx += 1
                }
                guard remaining >= 0,
                      remaining < height(at: targetIdx) || file + 1 == d.files.count,
                      let target = rows[targetIdx].lineRef(for: d.mode, preferredSide: side) else { return }
                let before = d.selectedRange
                d.selection.step(.move(at: target))
                d.setCursor(DiffCursor(file: file, at: target))
                actions.set(&s, d)
                if before != d.selectedRange {
                    actions.selectEvent?(&s, DiffSelectEvent(file: file, phase: .active(d.selectedRange)), &tx)
                }
            }
            handlers.onDragEnd = { [events] (s: inout State, cancelled: Bool, tx: inout Tx) in
                let actions = events.current
                var d = actions.get(s)
                guard d.selection.isTracking, d.selectionFile == file else { return }
                let before = d.selectedRange
                let reclick: DiffLineRange?
                if !cancelled, case .unselecting = d.selection { reclick = before } else { reclick = nil }
                let eff = d.selection.step(cancelled ? .cancel : .release)
                if cancelled {
                    d.select(d.selectionBeforePress)
                    d.setCursor(d.cursorBeforePress)
                }
                d.cursorBeforePress = nil
                d.selectionBeforePress = nil
                actions.set(&s, d)
                if case let .ended(range) = eff {
                    actions.select?(&s, DiffLineRange(file: file, from: range), &tx)
                }
                if reclick == nil && before != d.selectedRange {
                    actions.selectEvent?(&s, DiffSelectEvent(file: file, phase: .active(d.selectedRange)), &tx)
                }
                let end = reclick.map(DiffSelectPhase.singleLineReclick) ?? .ended(d.selectedRange)
                actions.selectEvent?(&s, DiffSelectEvent(file: file, phase: end), &tx)
            }
        }

        var element = cell.cursor(.pointer)
        install(&element.handlers)
        return element
    }

    // MARK: Unified & Split Rows

    private func gutterBar(_ kind: DiffLineKind?, height: Float) -> El<State> {
        let color: Color = switch kind {
        case .addition: paints[.addBar]
        case .deletion: paints[.removeBar]
        case .context: kit.c.textAccent
        case nil: .transparent
        }
        return El<State>(direction: .column).w(DiffLayout.barWidth).minH(height).selfStretch().shrink(0).bg(color).a11yHidden()
    }

    private func noNewlineNote(liveOffset: Binding<Vec2>? = nil) -> El<State> {
        var note: El<State> = text(resolveLabel(.noNewlineAtEndOfFile)).font(kit.ty.caption()).color(paints[.muted]).opacity(0.6)
        if let liveOffset { note = note.noWrap().liveOffset(liveOffset) }
        return El<State>(direction: .row)
            .key("eof")
            .pb(2)
            .child(note)
    }

    private struct CodeAppearance: Equatable {
        let lexerGeneration = Syntax.webReadyGeneration()
        let text: String
        let changes: [Range<Int>]
        let overlays: [TextHighlight]
        let document: UUID
        let source: DiffLineRef
        let lineVersion: UInt64
        let highlighter: String
        let theme: SyntaxTheme
        let font: TextStyle
        let textColor: Color
        let wordColor: Color
        let lineColor: Color
        let muted: Color
        let contrastFloor: Float
        let tabSize: Int
        let wrap: Bool
    }

    /// Only the new side receives a text field. A separate field key keeps
    /// keyboard focus stable when a changed line switches hunk or split pane.
    private func editCode(
        state: DiffState, file: Int, point: DiffLineRef, field: TextEdit, spans: [TextSpan], line: DiffLine, lineBg: Color,
        font: TextStyle, lineH: Float, splitUnwrapped: Bool
    ) -> El<State> {
        let events = eventSource
        let root = key
        let fieldKey = "\(root)-edit-field"
        let access: OptionalEditAccessor<State> = editAccessOpt(get: { host in
            let diff = events.current.get(host)
            return diff.editAt(file, point) ? diff.editField : nil
        }, set: { host, value in
            let actions = events.current
            var diff = actions.get(host)
            guard diff.editAt(file, point) else { return }
            diff.editField = value
            actions.set(&host, diff)
        })
        var start = 0
        let decorations = spans.map { span in
            let end = start + span.text.utf8.count
            var style = RichSpan(start..<end)
            style.color = span.color
            style.background = span.background
            start = end
            return style
        }
        let ink = legible(paints[.text], lineBg.alpha(1), min: kit.textFloor())
        var input: El<State> = textInput(key: fieldKey, access)
            .font(font).singleLine().color(ink)
            .label(lineLabel(line, side: .new, overrideText: field.text))
            .caret(ink, selection: paints[.selection])
            .minH(lineH).minW(1).autofocus(field.focused)
            .spans(decorations)
            .onInputChange { host, tx in
                let actions = events.current
                var diff = actions.get(host)
                guard diff.editAt(file, point), let changed = diff.editInput(keyPrefix: root, tx: &tx) else { return }
                actions.set(&host, diff)
                tx.focus(fieldKey, ring: false)
                actions.edit?(&host, changed, .changed, &tx)
            }
            .onInputKey { host, event, tx in
                let actions = events.current
                var diff = actions.get(host)
                guard diff.editAt(file, point) else { return false }
                let result = diff.editTyped(event, keyPrefix: root, tx: &tx)
                if result == .done && actions.edit == nil { diff.stopEdit() }
                actions.set(&host, diff)
                switch result {
                case .pass: return false
                case .kept: break
                case .moved: tx.focus(fieldKey, ring: false)
                case .changed:
                    tx.focus(fieldKey, ring: false)
                    actions.edit?(&host, file, .changed, &tx)
                case .done: actions.edit?(&host, file, .escape, &tx)
                }
                return true
            }
            .onInputPaste { host, content, tx in
                let actions = events.current
                var diff = actions.get(host)
                guard diff.editAt(file, point), diff.editPaste(content.text, keyPrefix: root, tx: &tx) else { return false }
                actions.set(&host, diff)
                tx.focus(fieldKey, ring: false)
                actions.edit?(&host, file, .changed, &tx)
                return true
            }
        if field.text.utf8.elementsEqual(line.text.utf8), !rowHighlights.new.isEmpty {
            input = input.textHighlights(DiffRowHighlights.project(rowHighlights.new, code: field.text, offsets: nil))
        }
        var box = El<State>(direction: .column).key("\(key)-edit-code")
            .grow(1).minW(0).minH(lineH).pl(DiffLayout.codeLeading).pr(DiffLayout.codeTrailing)
        if splitUnwrapped {
            input = input.liveOffset(state.splitScrollX.binding)
            box = box.itemsStart().clipSoft(0)
        } else {
            input = input.wFull()
        }
        return box.child(input)
    }

    private func placeEdit(_ cell: El<State>, file: Int, point: DiffLineRef, font: TextStyle) -> El<State> {
        let events = eventSource
        let advance = DiffMeasure.monoAdvance(font)
        let fieldKey = "\(key)-edit-field"
        return cell.cursor(.text).onDrag { host, drag, tx in
            guard drag.phase == .down else { return }
            let actions = events.current
            let before = actions.get(host)
            guard before.editPlaces(file) else { return }
            let previous = before.editing.flatMap { $0 == file ? nil : $0 }
            if let previous { actions.edit?(&host, previous, .left, &tx) }
            var diff = actions.get(host)
            let shift = !diff.wraps && diff.mode == .split ? diff.splitScrollX.get().x : 0
            let column = advance > 0 ? (drag.local.x - DiffLayout.codeLeading - shift) / advance : 0
            diff.editPlace(file, line: point.line, column: column)
            guard diff.editing == file else { return }
            actions.set(&host, diff)
            tx.focus(fieldKey, ring: false)
            if previous != nil { actions.edit?(&host, file, .started, &tx) }
        }
    }

    private func codeBlock(
        cellKey: String,
        state: DiffState,
        file: Int,
        side: DiffSide,
        line: DiffLine,
        displayText: String? = nil,
        changed: [Range<Int>],
        wordBg: Color,
        lineBg: Color,
        syntaxTheme: SyntaxTheme,
        font: TextStyle,
        lineH: Float,
        wrap: Bool
    ) -> El<State> {
        let resolved = hasCustomHighlighter ? highlighter : state.highlighter
        let lineText = displayText ?? line.text
        let source: DiffLineRef
        if side == .old, let n = line.oldLine {
            source = DiffLineRef(side: .old, line: n)
        } else if side == .new, let n = line.newLine {
            source = DiffLineRef(side: .new, line: n)
        } else {
            let sourceSide: DiffSide = line.oldLine != nil && (line.kind == .deletion || line.newLine == nil) ? .old : .new
            source = DiffLineRef(side: sourceSide, line: line.lineNumber(for: sourceSide) ?? 1)
        }
        let writable = side == .new && line.kind != .deletion && line.newLine != nil
        if writable, state.editAt(file, source), let field = state.editField {
            let highlights = state.highlightsFor(file: file, side: .new, line: source.line, text: field.text, using: resolved)
            let spans = DiffViewHelpers.mergeCodeSpans(code: field.text, offsetMap: nil, highlights: highlights,
                changedRanges: lineText.utf8.elementsEqual(field.text.utf8) ? changed : [],
                defaultColor: paints[.text], syntaxTheme: syntaxTheme, wordBg: wordBg, lineBg: lineBg, contrastFloor: kit.textFloor())
            return editCode(state: state, file: file, point: source, field: field, spans: spans, line: line, lineBg: lineBg,
                            font: font, lineH: lineH, splitUnwrapped: !wrap && state.mode == .split)
        }
        let canPlace = writable && state.editPlaces(file)
        let copy = !canPlace && (state.copySide == side || (state.mode == .unified && line.kind == .context))
        let selection = copy ? paints[.selection] : nil
        // Keep text selection out of the syntax-highlighting memo key so toggling copy-side
        // variants reuses the already highlighted and span-merged code element.
        let overlays = state.mode == .unified || side == .new ? rowHighlights.new : rowHighlights.old
        let appearance = CodeAppearance(text: lineText, changes: changed, overlays: overlays, document: state.highlightVersion,
                                        source: source, lineVersion: state.highlightProvider?.lineVersion(file: file, at: source) ?? 0,
                                        highlighter: resolved.id, theme: syntaxTheme, font: font,
                                        textColor: paints[.text], wordColor: wordBg, lineColor: lineBg, muted: paints[.muted],
                                        contrastFloor: kit.textFloor(), tabSize: look.tabSize, wrap: wrap)
        var codeEl: El<State> = memo(cellKey, deps: appearance) {
            let highlights = state.highlightsFor(file: file, side: source.side, line: source.line, text: lineText, using: resolved)
            let shown = DiffViewHelpers.prepareCode(lineText, tabSize: look.tabSize, wrap: wrap)
            var spans = DiffViewHelpers.mergeCodeSpans(
                code: shown.body, offsetMap: shown.sourceOffsets,
                highlights: shown.clamp(highlights), changedRanges: changed,
                defaultColor: paints[.text], syntaxTheme: syntaxTheme, wordBg: wordBg,
                lineBg: lineBg, contrastFloor: kit.textFloor())
            if shown.truncated { spans.append(TextSpan("…", color: paints[.muted])) }
            var code: El<State> = rich(spans).font(font)
            if !overlays.isEmpty {
                code = code.textHighlights(DiffRowHighlights.project(overlays, code: shown.raw, offsets: shown.sourceOffsets))
            }
            for range in shown.uncopied { code = code.uncopied(range) }
            return wrap ? code.wrapText().wFull() : code.noWrap()
        }
        if let selection {
            codeEl = codeEl.selectable().trailingSpaceOnDoubleClick(trailingSpaceOnDoubleClickEnabled)
            codeEl.selectionColor = selection
        }
        // Unwrapped split panes translate both sides synchronously from the viewport's live
        // horizontal offset, inside a soft-clipped code box (upstream 3be7f0191).
        let splitUnwrapped = !wrap && state.mode == .split
        let shift: Binding<Vec2>? = splitUnwrapped ? state.splitScrollX.binding : nil
        if let shift { codeEl = codeEl.liveOffset(shift) }
        let events = eventSource
        let hoverHandler: (inout State, Bool, inout Tx) -> Void = { s, inside, tx in
            let actions = events.current
            var d = actions.get(s)
            let changedSide = d.hoverText(side: side, cell: cellKey, inside: inside)
            actions.set(&s, d)
            if !changedSide { tx.liveOnly() }
        }
        var content = El<State>(direction: .column).child(codeEl.key("\(cellKey)-text"))
        if line.noNewline { content = content.child(noNewlineNote(liveOffset: shift)) }
        if splitUnwrapped { content = content.itemsStart().clipSoft(0) }
        if canPlace {
            content = placeEdit(content, file: file, point: source, font: font)
        } else if touchSelectCodeEnabled {
            content = content.onBackgroundPressTx { s, tx in
                guard tx.touchTap() else { tx.liveOnly(); return }
                let actions = events.current
                var d = actions.get(s)
                let before = d.selectedRange
                let line = DiffLineRange.line(source, file: file)
                let next = before == line ? nil : line
                d.select(next)
                d.setCursor(DiffCursor(file: file, at: source))
                actions.set(&s, d)
                actions.select?(&s, next, &tx)
                actions.selectEvent?(&s, DiffSelectEvent(file: file, phase: .active(next)), &tx)
                actions.selectEvent?(&s, DiffSelectEvent(file: file, phase: .ended(next)), &tx)
            }
        }
        return content.key(cellKey).grow(1).minW(0).minH(lineH)
            .pl(DiffLayout.codeLeading).pr(DiffLayout.codeTrailing).followsScrollForSelection()
            .onHoverChange(hoverHandler)
    }

    private func buildUnifiedRow(
        prefix: String,
        rowIdx: Int,
        file: Int,
        line: DiffLine,
        intraOld: [Range<Int>],
        intraNew: [Range<Int>],
        st: DiffState,
        syntaxTheme: SyntaxTheme,
        font: TextStyle,
        plusY: Float,
        useSingleNodeNumbers: Bool,
        gutterWidth: Float,
        lineH: Float,
        palette: DiffRowPalette
    ) -> El<State> {
        let side: DiffSide = line.kind == .deletion ? .old : .new
        let colors = palette.row(line.kind, selected: markedOld || markedNew || st.rowSelected(rowIdx, file: file, side: nil))
        let changed = line.kind == .deletion ? intraOld : intraNew
        let codeEl = codeBlock(
            cellKey: "\(prefix)-code-\(rowIdx)",
            state: st,
            file: file,
            side: side,
            line: line,
            changed: changed,
            wordBg: colors.word,
            lineBg: colors.line,
            syntaxTheme: syntaxTheme,
            font: font,
            lineH: lineH,
            wrap: st.wraps
        )

        var gutter = El<State>(direction: .row)
            .key("\(prefix)-gutter-\(rowIdx)")
            .w(DiffLayout.barWidth + 2 * gutterWidth)
            .minH(lineH)
            .selfStretch()
            .bg(colors.gutter)
            .itemsStretch()
            .shrink(0)
        if line.kind == .context && (markedOld || markedNew) {
            gutter = gutter.child(gutterBar(.context, height: lineH))
        } else if line.kind == .context {
            gutter = gutter.pl(DiffLayout.barWidth)
        } else {
            gutter = gutter.child(gutterBar(line.kind, height: lineH))
        }
        gutter = gutter
            .child(numberCell(cellKey: "\(prefix)-o-\(rowIdx)", number: line.oldNumber, font: font, useSingleNodeNumbers: useSingleNodeNumbers, width: gutterWidth, rowIdx: rowIdx, file: file, side: .old, lineH: lineH, colors: colors, unifiedLine: line))
            .child(numberCell(cellKey: "\(prefix)-n-\(rowIdx)", number: line.newNumber, font: font, useSingleNodeNumbers: useSingleNodeNumbers, width: gutterWidth, rowIdx: rowIdx, file: file, side: .new, lineH: lineH, colors: colors, unifiedLine: line))
        if let point = unifiedCommentTarget(file: file, line: line) {
            let sideKey = point.side == .new ? "n" : "o"
            gutter = gutter.child(
                commentButton(key: "\(prefix)-\(sideKey)-\(rowIdx)-plus", file: file, point: point, centeredIcon: useSingleNodeNumbers,
                              visible: cursorPane != nil)
                    .absolute(x: DiffLayout.barWidth + 2 * gutterWidth - 10, y: plusY)
            )
        }
        if !st.wraps { gutter = gutter.stickyLeft(0) }

        let row = kit.applyHoverMotion(
            El<State>(direction: .row)
                .key("\(prefix)-row-\(rowIdx)")
                .focusSelected(st.rowSelected(rowIdx, file: file, side: nil))
                .role(.listItem)
                .label(lineLabel(line))
                .wFull()
                .minH(lineH)
                .bg(colors.line)
                .itemsStart()
                .hover(paints[.hover])
                .hoverGroup()
                .child(gutter)
                .child(codeEl)
        )
        return cursorPane != nil ? row.outline(width: 1, offset: -1, color: kit.c.textAccent) : row
    }

    private func splitPane(
        _ content: El<State>,
        numberKey: String,
        side: DiffSide,
        line: DiffLine,
        displayText: String? = nil,
        file: Int,
        gutterWidth: Float,
        plusY: Float,
        centeredIcon: Bool
    ) -> El<State> {
        var pane = kit.applyHoverMotion(
            content.key(numberKey + "-pane").role(.listItem)
                .label(lineLabel(line, side: side, overrideText: displayText))
                .hover(paints[.hover])
                .hoverGroup()
        )
        if cursorPane == side { pane = pane.outline(width: 1, offset: -1, color: kit.c.textAccent) }
        guard onCommentHandler != nil, let number = line.lineNumber(for: side) else { return pane }
        let point = DiffLineRef(side: side, line: number)
        guard canComment(file: file, at: point) else { return pane }
        return pane.child(commentButton(key: "\(numberKey)-plus", file: file, point: point,
                                        centeredIcon: centeredIcon, visible: cursorPane == side)
            .absolute(x: DiffLayout.barWidth + gutterWidth - 10, y: plusY))
    }

    private func splitDivider(_ rowKey: String) -> El<State> {
        El<State>(direction: .column).key("\(rowKey)-divider").w(1).shrink(0).selfStretch().bg(paints[.border])
    }

    private func buildSplitPairRow(
        prefix: String,
        rowIdx: Int,
        file: Int,
        oldLine: DiffLine,
        newLine: DiffLine,
        oldChanged: [Range<Int>],
        newChanged: [Range<Int>],
        st: DiffState,
        syntaxTheme: SyntaxTheme,
        font: TextStyle,
        plusY: Float,
        useSingleNodeNumbers: Bool,
        gutterWidth: Float,
        lineH: Float,
        palette: DiffRowPalette,
        viewWidth: Float? = nil
    ) -> El<State> {
        // Unwrapped, the row's viewport-width frame (left pane, divider, right pane) stays pinned
        // while the code inside each pane scrolls sideways (`View::split`, upstream 3be7f0191).
        func frame(_ key: String) -> El<State> {
            let row = El<State>(direction: .row).key(key).wFull().minH(lineH).itemsStretch()
            guard let viewWidth else { return row }
            return row.w(viewWidth).stickyLeft(0)
        }
        let oldColors = palette.row(.deletion, selected: markedOld || st.rowSelected(rowIdx, file: file, side: .old))
        let newColors = palette.row(.addition, selected: markedNew || st.rowSelected(rowIdx, file: file, side: .new))

        let oldCode = codeBlock(cellKey: "\(prefix)-scode-o-\(rowIdx)", state: st, file: file, side: .old, line: oldLine, changed: oldChanged, wordBg: oldColors.word, lineBg: oldColors.line, syntaxTheme: syntaxTheme, font: font, lineH: lineH, wrap: st.wraps)
        let newCode = codeBlock(cellKey: "\(prefix)-scode-n-\(rowIdx)", state: st, file: file, side: .new, line: newLine, changed: newChanged, wordBg: newColors.word, lineBg: newColors.line, syntaxTheme: syntaxTheme, font: font, lineH: lineH, wrap: st.wraps)

        let leftPane = El<State>(direction: .row)
            .grow(1).minW(0)
            .minH(lineH)
            .selfStretch()
            .bg(oldColors.line)
            .itemsStart()
            .child(gutterBar(.deletion, height: lineH))
            .child(numberCell(cellKey: "\(prefix)-so-\(rowIdx)", number: oldLine.oldNumber, font: font, useSingleNodeNumbers: useSingleNodeNumbers, width: gutterWidth, rowIdx: rowIdx, file: file, side: .old, lineH: lineH, colors: oldColors))
            .child(oldCode)

        let rightPane = El<State>(direction: .row)
            .grow(1).minW(0)
            .minH(lineH)
            .selfStretch()
            .bg(newColors.line)
            .itemsStart()
            .child(gutterBar(.addition, height: lineH))
            .child(numberCell(cellKey: "\(prefix)-sn-\(rowIdx)", number: newLine.newNumber, font: font, useSingleNodeNumbers: useSingleNodeNumbers, width: gutterWidth, rowIdx: rowIdx, file: file, side: .new, lineH: lineH, colors: newColors))
            .child(newCode)

        return frame("\(prefix)-srow-\(rowIdx)")
            .child(splitPane(leftPane, numberKey: "\(prefix)-so-\(rowIdx)", side: .old, line: oldLine,
                                file: file, gutterWidth: gutterWidth, plusY: plusY, centeredIcon: useSingleNodeNumbers))
            .child(splitDivider("\(prefix)-srow-\(rowIdx)"))
            .child(splitPane(rightPane, numberKey: "\(prefix)-sn-\(rowIdx)", side: .new, line: newLine,
                                file: file, gutterWidth: gutterWidth, plusY: plusY, centeredIcon: useSingleNodeNumbers))
    }

    private func buildSplitOnlyRow(
        prefix: String,
        rowIdx: Int,
        file: Int,
        line: DiffLine,
        st: DiffState,
        syntaxTheme: SyntaxTheme,
        font: TextStyle,
        plusY: Float,
        useSingleNodeNumbers: Bool,
        gutterWidth: Float,
        lineH: Float,
        palette: DiffRowPalette,
        viewWidth: Float? = nil
    ) -> El<State> {
        // Unwrapped, the row's viewport-width frame (left pane, divider, right pane) stays pinned
        // while the code inside each pane scrolls sideways (`View::split`, upstream 3be7f0191).
        func frame(_ key: String) -> El<State> {
            let row = El<State>(direction: .row).key(key).wFull().minH(lineH).itemsStretch()
            guard let viewWidth else { return row }
            return row.w(viewWidth).stickyLeft(0)
        }
        let emptySide = { (sideKey: String, bg: Color) -> El<State> in
            El<State>(direction: .row)
                .key(sideKey)
                .grow(1).minW(0)
                .minH(lineH)
                .selfStretch()
                .bg(bg)
        }

        switch line.kind {
        case .context:
            let oldColors = palette.row(.context, selected: markedOld || st.rowSelected(rowIdx, file: file, side: .old))
            let newColors = palette.row(.context, selected: markedNew || st.rowSelected(rowIdx, file: file, side: .new))
            let oldText = line.oldLine.flatMap { st.sideLine(file: file, side: .old, line: $0) } ?? line.text
            let newText = line.newLine.flatMap { st.sideLine(file: file, side: .new, line: $0) } ?? line.text
            let leftCode = codeBlock(cellKey: "\(prefix)-ccode-o-\(rowIdx)", state: st, file: file, side: .old, line: line, displayText: oldText, changed: [], wordBg: .transparent, lineBg: oldColors.line, syntaxTheme: syntaxTheme, font: font, lineH: lineH, wrap: st.wraps)
            let rightCode = codeBlock(cellKey: "\(prefix)-ccode-n-\(rowIdx)", state: st, file: file, side: .new, line: line, displayText: newText, changed: [], wordBg: .transparent, lineBg: newColors.line, syntaxTheme: syntaxTheme, font: font, lineH: lineH, wrap: st.wraps)
            let leftPane = El<State>(direction: .row)
                .grow(1).minW(0).minH(lineH).selfStretch().bg(oldColors.line).itemsStart()
                .child(gutterBar(markedOld ? .context : nil, height: lineH))
                .child(numberCell(cellKey: "\(prefix)-co-\(rowIdx)", number: line.oldNumber, font: font, useSingleNodeNumbers: useSingleNodeNumbers, width: gutterWidth, rowIdx: rowIdx, file: file, side: .old, lineH: lineH, colors: oldColors))
                .child(leftCode)
            let rightPane = El<State>(direction: .row)
                .grow(1).minW(0).minH(lineH).selfStretch().bg(newColors.line).itemsStart()
                .child(gutterBar(markedNew ? .context : nil, height: lineH))
                .child(numberCell(cellKey: "\(prefix)-cn-\(rowIdx)", number: line.newNumber, font: font, useSingleNodeNumbers: useSingleNodeNumbers, width: gutterWidth, rowIdx: rowIdx, file: file, side: .new, lineH: lineH, colors: newColors))
                .child(rightCode)
            return frame("\(prefix)-crow-\(rowIdx)")
                .child(splitPane(leftPane, numberKey: "\(prefix)-co-\(rowIdx)", side: .old, line: line, displayText: oldText,
                                file: file, gutterWidth: gutterWidth, plusY: plusY, centeredIcon: useSingleNodeNumbers))
                .child(splitDivider("\(prefix)-crow-\(rowIdx)"))
                .child(splitPane(rightPane, numberKey: "\(prefix)-cn-\(rowIdx)", side: .new, line: line, displayText: newText,
                                file: file, gutterWidth: gutterWidth, plusY: plusY, centeredIcon: useSingleNodeNumbers))

        case .deletion:
            let colors = palette.row(line.kind, selected: markedOld || st.rowSelected(rowIdx, file: file, side: .old))
            let code = codeBlock(cellKey: "\(prefix)-dcode-\(rowIdx)", state: st, file: file, side: .old, line: line, changed: [], wordBg: .transparent, lineBg: colors.line, syntaxTheme: syntaxTheme, font: font, lineH: lineH, wrap: st.wraps)
            let leftPane = El<State>(direction: .row)
                .grow(1).minW(0).minH(lineH).selfStretch().bg(colors.line).itemsStart()
                .child(gutterBar(.deletion, height: lineH))
                .child(numberCell(cellKey: "\(prefix)-do-\(rowIdx)", number: line.oldNumber, font: font, useSingleNodeNumbers: useSingleNodeNumbers, width: gutterWidth, rowIdx: rowIdx, file: file, side: .old, lineH: lineH, colors: colors))
                .child(code)
            let row = frame("\(prefix)-drow-\(rowIdx)")
            let content = splitPane(leftPane, numberKey: "\(prefix)-do-\(rowIdx)", side: .old, line: line,
                                    file: file, gutterWidth: gutterWidth, plusY: plusY, centeredIcon: useSingleNodeNumbers)
            if st.singleColumn(file: file) == .old { return row.child(content.wFull()) }
            return row.child(content).child(splitDivider("\(prefix)-drow-\(rowIdx)"))
                .child(emptySide("\(prefix)-dempty-\(rowIdx)", palette.empty))

        case .addition:
            let colors = palette.row(line.kind, selected: markedNew || st.rowSelected(rowIdx, file: file, side: .new))
            let code = codeBlock(cellKey: "\(prefix)-acode-\(rowIdx)", state: st, file: file, side: .new, line: line, changed: [], wordBg: .transparent, lineBg: colors.line, syntaxTheme: syntaxTheme, font: font, lineH: lineH, wrap: st.wraps)
            let rightPane = El<State>(direction: .row)
                .grow(1).minW(0).minH(lineH).selfStretch().bg(colors.line).itemsStart()
                .child(gutterBar(.addition, height: lineH))
                .child(numberCell(cellKey: "\(prefix)-an-\(rowIdx)", number: line.newNumber, font: font, useSingleNodeNumbers: useSingleNodeNumbers, width: gutterWidth, rowIdx: rowIdx, file: file, side: .new, lineH: lineH, colors: colors))
                .child(code)
            let row = frame("\(prefix)-arow-\(rowIdx)")
            let content = splitPane(rightPane, numberKey: "\(prefix)-an-\(rowIdx)", side: .new, line: line,
                                    file: file, gutterWidth: gutterWidth, plusY: plusY, centeredIcon: useSingleNodeNumbers)
            if st.singleColumn(file: file) == .new { return row.child(content.wFull()) }
            return row.child(emptySide("\(prefix)-aempty-\(rowIdx)", palette.empty))
                .child(splitDivider("\(prefix)-arow-\(rowIdx)"))
                .child(content)
        }
    }
}

// MARK: - Kit Diff Entry Points (`diffView`, `layer`, `tabbed`)

private struct ReadOnlyDiffAppearance: Equatable {
    let file: FileDiff
    let style: DiffStyle
    let kit: Kit
}

extension Kit {
    /// Renders a read-only unified or split diff element using the full `DiffView` renderer.
    public func diffView<State>(
        key: String,
        _ diff: FileDiff,
        style: DiffStyle = .unified
    ) -> El<State> {
        memo(key, deps: ReadOnlyDiffAppearance(file: diff, style: style, kit: self)) {
            let fixedState = DiffState(diff: diff, mode: style.mode)
            return DiffView<State>(key: key, kit: self, get: { _ in fixedState }, set: { _, _ in })
                .buildReadOnly(diffState: fixedState)
        }
    }

    /// Renders a stateful `DiffView` element driven by a `DiffState` lens.
    public func diffView<State>(
        key: String,
        state: State,
        cx: Cx<State>,
        at keyPath: WritableKeyPath<State, DiffState> & Sendable,
        configure: (DiffView<State>) -> DiffView<State> = { $0 }
    ) -> El<State> {
        let base = DiffView<State>(key: key, kit: self, state: keyPath)
        return configure(base).build(state: state, cx: cx)
    }

    /// Renders multiple file diffs stacked vertically (`diff::view::layer`).
    public func diffLayer<State>(
        key: String,
        state: State,
        cx: Cx<State>,
        get: @escaping @Sendable (State) -> [DiffState],
        set: @escaping @Sendable (inout State, [DiffState]) -> Void,
        gap: Float = 12
    ) -> El<State> {
        let list = get(state)
        var col = El<State>(direction: .column).key(key).wFull().gap(gap)
        for i in list.indices {
            let itemView = DiffView<State>(
                key: "\(key)-\(i)",
                kit: self,
                get: { s in
                    let arr = get(s)
                    return i < arr.count ? arr[i] : list[i]
                },
                set: { s, newVal in
                    var arr = get(s)
                    if i < arr.count {
                        arr[i] = newVal
                        set(&s, arr)
                    }
                }
            )
            col = col.child(itemView.build(state: state, cx: cx))
        }
        return col
    }

    /// Renders multiple file diffs behind a file-selector tab strip (`diff::view::tabbed`).
    public func diffTabbed<State>(
        key: String,
        state: State,
        cx: Cx<State>,
        activeIndex: @escaping @Sendable (State) -> Int,
        setActiveIndex: @escaping @Sendable (inout State, Int) -> Void,
        get: @escaping @Sendable (State) -> [DiffState],
        set: @escaping @Sendable (inout State, [DiffState]) -> Void
    ) -> El<State> {
        let list = get(state)
        let active = max(0, min(max(0, list.count - 1), activeIndex(state)))

        var tabBar = El<State>(direction: .row)
            .key("\(key)-tabs")
            .wFull()
            .gap(4)
            .px(8)
            .py(6)
            .bg(c.surfaceRaised)
            .borderSides(bottom: 1, color: c.borderMuted)

        for (i, item) in list.enumerated() {
            let isActive = (i == active)
            tabBar = tabBar.child(
                El<State>(direction: .row)
                    .key("\(key)-tab-\(i)")
                    .role(.tab)
                    .focusable()
                    .selected(isActive ? item.diff.path : nil)
                    .px(10)
                    .py(4)
                    .rounded(radius.sm)
                    .bg(isActive ? c.surfaceHover : .transparent)
                    .border(1, isActive ? c.borderStrong : .transparent)
                    .onClick { s in setActiveIndex(&s, i) }
                    .child(Rune.text(item.diff.path).font(ty.caption()).color(isActive ? c.textBase : c.textMuted))
            )
        }

        var root = El<State>(direction: .column).key(key).wFull().child(tabBar)
        if !list.isEmpty {
            let idx = active
            let view = DiffView<State>(
                key: "\(key)-panel-\(idx)",
                kit: self,
                get: { s in
                    let arr = get(s)
                    return idx < arr.count ? arr[idx] : list[idx]
                },
                set: { s, newVal in
                    var arr = get(s)
                    if idx < arr.count {
                        arr[idx] = newVal
                        set(&s, arr)
                    }
                }
            )
            root = root.child(view.build(state: state, cx: cx))
        }
        return root
    }
}

// MARK: - DiffView Helpers (exposed internally for unit testing)

/// Pure helper functions used by `DiffView` (`rune_kit::diff::view` free helpers).
internal enum DiffViewHelpers: Sendable {
    /// Excludes the trailing ellipsis. Only the display layer is capped.
    /// Editing, search and line selection retain the complete document.
    static let maxShapedLineBytes = 4096

    static func truncateShapedLine(_ source: String) -> (prefix: String, truncated: Bool) {
        let bytes = source.utf8
        guard bytes.count > maxShapedLineBytes else { return (source, false) }
        var end = bytes.index(bytes.startIndex, offsetBy: maxShapedLineBytes)
        while bytes[end] & 0xc0 == 0x80 { bytes.formIndex(before: &end) }
        return (String(decoding: bytes[..<end], as: UTF8.self), true)
    }

    struct PreparedCode {
        /// Only the source bytes present in the body participate in the
        /// projection of syntax marks and external highlight ranges.
        var raw: String
        var body: String
        var sourceOffsets: [Int]?
        var uncopied: [Range<Int>]
        var truncated: Bool

        var text: String { truncated ? body + "…" : body }

        func clamp(_ highlights: [SyntaxHighlight]) -> [SyntaxHighlight] {
            guard truncated else { return highlights }
            let end = raw.utf8.count
            return highlights.compactMap { span in
                let lower = max(0, span.range.lowerBound)
                let upper = min(end, span.range.upperBound)
                guard lower < upper else { return nil }
                return SyntaxHighlight(range: lower..<upper, paint: span.paint)
            }
        }
    }

    static func formattedCode(
        _ raw: String, tabSize: Int = 4, wrap: Bool
    ) -> (text: String, sourceOffsets: [Int]?, uncopied: [Range<Int>]) {
        let shown = prepareCode(raw, tabSize: tabSize, wrap: wrap)
        return (shown.text, shown.sourceOffsets, shown.uncopied)
    }

    /// Bound expansion before appending any scalar or tab padding. Offsets
    /// always stop before the ellipsis, including a cut through a tab stop.
    static func prepareCode(_ source: String, tabSize: Int, wrap: Bool) -> PreparedCode {
        var (raw, truncated) = truncateShapedLine(source)
        guard raw.utf8.contains(where: { $0 == 9 || (wrap && ($0 == 46 || $0 == 40 || $0 == 91 || $0 == 47)) }) else {
            let end = raw.utf8.count
            return PreparedCode(raw: raw, body: raw, uncopied: truncated ? [end..<(end + 3)] : [],
                                truncated: truncated)
        }
        let step = max(1, tabSize)
        var shown = ""
        var offsets: [Int] = []
        var inserted: [Range<Int>] = []
        shown.reserveCapacity(min(maxShapedLineBytes, raw.utf8.count + 8))
        offsets.reserveCapacity(raw.utf8.count + 1)
        var col = 0
        let scalars = raw.unicodeScalars
        var i = scalars.startIndex
        while i < scalars.endIndex {
            let scalar = scalars[i]
            let byte = shown.utf8.count
            guard scalar.utf8.count <= maxShapedLineBytes - byte else { truncated = true; break }
            i = scalars.index(after: i)
            offsets.append(contentsOf: byte..<(byte + scalar.utf8.count))
            shown.unicodeScalars.append(scalar)
            let start = shown.utf8.count
            if scalar == "\t" {
                let wanted = step - 1 - col % step
                let pad = min(wanted, maxShapedLineBytes - start)
                shown.append(String(repeating: " ", count: pad))
                if pad < wanted { truncated = true }
                col += pad
            } else if wrap, scalar == "." || scalar == "(" || scalar == "[" || scalar == "/",
                      i < scalars.endIndex, !scalars[i].properties.isWhitespace {
                guard maxShapedLineBytes - start >= 3 else { truncated = true; break }
                shown.unicodeScalars.append("\u{200B}")
            }
            if shown.utf8.count > start { inserted.append(start..<shown.utf8.count) }
            col += 1
        }
        let end = shown.utf8.count
        if offsets.count < raw.utf8.count {
            raw = String(decoding: raw.utf8.prefix(offsets.count), as: UTF8.self)
        }
        offsets.append(end)
        if truncated { inserted.append(end..<(end + 3)) }
        return PreparedCode(raw: raw, body: shown, sourceOffsets: offsets,
                            uncopied: inserted, truncated: truncated)
    }

    /// Merges syntax highlight spans and intra-line changed word ranges into coalesced `TextSpan` slices.
    static func mergeCodeSpans(
        code: String,
        offsetMap: [Int]?,
        highlights: [SyntaxHighlight],
        changedRanges: [Range<Int>],
        defaultColor: Color,
        syntaxTheme: SyntaxTheme,
        wordBg: Color,
        lineBg: Color? = nil,
        contrastFloor: Float = 0
    ) -> [TextSpan] {
        let utf8 = code.utf8
        let total = utf8.count
        guard total > 0 else { return [] }

        func mapRawOffset(_ rawOffset: Int) -> Int {
            guard let offsetMap else { return min(max(0, rawOffset), total) }
            let clamped = min(max(0, rawOffset), offsetMap.count - 1)
            return min(max(0, offsetMap[clamped]), total)
        }

        let mappedChanges: [Range<Int>] = changedRanges.compactMap { r in
            let lo = mapRawOffset(r.lowerBound)
            let hi = mapRawOffset(r.upperBound)
            return lo < hi ? (lo..<hi) : nil
        }
        let mappedHighlights = offsetMap == nil ? highlights : highlights.map { h in
            SyntaxHighlight(range: mapRawOffset(h.range.lowerBound)..<mapRawOffset(h.range.upperBound), paint: h.paint)
        }

        // Snap byte offsets to valid UTF-8 scalar boundaries in `code`.
        func snapBoundary(_ offset: Int) -> Int? {
            guard offset >= 0, offset <= total else { return nil }
            let idx = utf8.index(utf8.startIndex, offsetBy: offset)
            return idx.samePosition(in: code.unicodeScalars) != nil ? offset : nil
        }

        let lineFill = lineBg?.alpha(1)
        let wordFill = lineFill.map { opaqueOver(wordBg, $0) } ?? wordBg
        let lineInk = lineFill.map { legible(defaultColor, $0, min: contrastFloor) } ?? defaultColor
        let wordInk = lineFill == nil ? defaultColor : legible(defaultColor, wordFill, min: contrastFloor)
        var spans: [TextSpan] = []
        func append(_ a: Int, _ b: Int, _ h: SyntaxHighlight?, _ word: Color?) {
            let bg: Color? = word != nil ? wordFill : nil
            var fg = bg == nil ? lineInk : wordInk
            var weight: Float? = nil
            if let h {
                let raw = syntaxTheme.paint(h.paint)
                // Swift callers can supply literal syntax colors. Keep that
                // choice on a normal line, while enforcing contrast for token
                // themes, changed words and increased-contrast palettes.
                if case .color = h.paint, bg == nil, contrastFloor <= 4.5 {
                    fg = raw
                } else if let lineFill {
                    fg = legible(raw, bg ?? lineFill, min: contrastFloor)
                } else {
                    fg = raw
                }
                if case .kind(let kind) = h.paint {
                    weight = syntaxTheme.weight(for: kind)
                }
            }

            let startIdx = utf8.index(utf8.startIndex, offsetBy: a)
            let endIdx = utf8.index(utf8.startIndex, offsetBy: b)
            let textSlice = String(decoding: utf8[startIdx..<endIdx], as: UTF8.self)

            if let last = spans.last,
               last.color == fg,
               last.background == bg,
               last.weight == weight {
                spans[spans.count - 1].text += textSlice
            } else {
                spans.append(TextSpan(textSlice, color: fg, background: bg, weight: weight))
            }
        }

        func validOrdered<Entry>(_ entries: [Entry], bounds: (Entry) -> Range<Int>) -> Bool {
            var end = 0
            for entry in entries {
                let range = bounds(entry)
                guard range.lowerBound >= end, range.lowerBound < range.upperBound,
                      snapBoundary(range.lowerBound) != nil, snapBoundary(range.upperBound) != nil else { return false }
                end = range.upperBound
            }
            return true
        }

        // The highlighter and word differ return disjoint, ordered ranges. Merge
        // their boundaries in one pass, preserving the syntax under each word.
        if validOrdered(mappedHighlights, bounds: { $0.range }) && validOrdered(mappedChanges, bounds: { $0 }) {
            func nextBoundary(_ range: Range<Int>?, after start: Int) -> Int {
                guard let range else { return total }
                return start < range.lowerBound ? range.lowerBound : range.upperBound
            }
            var start = 0, syntax = 0, change = 0
            while start < total {
                let ink = syntax < mappedHighlights.count ? mappedHighlights[syntax] : nil
                let word = change < mappedChanges.count ? mappedChanges[change] : nil
                let end = min(nextBoundary(ink?.range, after: start), nextBoundary(word, after: start))
                append(start, end, ink?.range.contains(start) == true ? ink : nil, word?.contains(start) == true ? wordBg : nil)
                if end == ink?.range.upperBound { syntax += 1 }
                if end == word?.upperBound { change += 1 }
                start = end
            }
            return spans
        }

        // A caller can also supply intersecting or unsorted ranges. The first
        // covering syntax entry has priority at each valid UTF-8 cut.
        func layer<Cut: FixedWidthInteger>(_ cuts: inout [Cut]) {
            cuts.reserveCapacity(2 + (mappedHighlights.count + mappedChanges.count) * 2)
            cuts.append(0)
            cuts.append(Cut(total))
            func add(_ range: Range<Int>) {
                guard let lo = snapBoundary(range.lowerBound),
                      let hi = snapBoundary(range.upperBound), lo < hi else { return }
                cuts.append(Cut(lo))
                cuts.append(Cut(hi))
            }
            for highlight in mappedHighlights { add(highlight.range) }
            for change in mappedChanges { add(change) }
            cuts.sort()
            spans.reserveCapacity(min(cuts.count - 1, total))
            var a = 0
            for cut in cuts {
                let b = Int(cut)
                guard a < b else { continue }
                let ink = mappedHighlights.first { $0.range.contains(a) }
                let bg: Color? = mappedChanges.contains { $0.contains(a) } ? wordBg : nil
                append(a, b, ink, bg)
                a = b
            }
        }
        if UInt32(exactly: total) != nil {
            DiffSpanCuts.current.withBuffer { layer(&$0) }
        } else {
            // Keep Swift's full Int offset range for extremely large lines.
            var cuts: [Int] = []
            layer(&cuts)
        }
        return spans
    }

    /// Accessibility label for a diff line row (`added|removed|unchanged line N: text`).
    static func rowLabel(_ line: DiffLine, side: DiffSide? = nil) -> String {
        let kindWord: String = switch line.kind {
        case .addition: "added"
        case .deletion: "removed"
        case .context: "unchanged"
        }
        let n: Int = (side == .old ? line.oldNumber : side == .new ? line.newNumber : nil)
            ?? line.newNumber
            ?? line.oldNumber
            ?? 0
        return "\(kindWord) line \(n): \(line.text)"
    }
}

