import Foundation

/// Only non-paragraph lines occupy space. Runs are sorted, disjoint and
/// coalesced. Snapshots share the native copy-on-write array with the editor.
internal struct SparseBlocks: Equatable, Sendable, ExpressibleByArrayLiteral {
    struct Run: Equatable, Sendable {
        fileprivate let lower: UInt32
        fileprivate var upper: UInt32
        let block: Block

        var start: Int { Int(lower) }
        var end: Int { Int(upper) }
    }

    private(set) var count: Int
    private(set) var runs: [Run] = []
    var isPlain: Bool { runs.isEmpty }
    var indices: Range<Int> { 0..<count }
    var last: Block? { count > 0 ? self[count - 1] : nil }

    init(count: Int) {
        self.count = count
    }

    init(_ dense: [Block]) {
        count = dense.count
        for (i, block) in dense.enumerated() where block != .paragraph {
            append(i, i + 1, block)
        }
    }

    init(arrayLiteral elements: Block...) {
        self.init(elements)
    }

    func dense() -> [Block] {
        var result = Array(repeating: Block.paragraph, count: count)
        for run in runs {
            for i in run.start..<run.end { result[i] = run.block }
        }
        return result
    }

    private mutating func append(_ start: Int, _ end: Int, _ block: Block) {
        guard block != .paragraph else { return }
        let a = UInt32(clamping: start), b = UInt32(clamping: end)
        guard a < b else { return }
        if let last = runs.last, last.upper == a, last.block == block {
            runs[runs.count - 1].upper = b
        } else {
            runs.append(Run(lower: a, upper: b, block: block))
        }
    }

    /// First run whose right edge lies beyond the queried line.
    private func firstRun(at line: Int) -> Int {
        var lo = 0, hi = runs.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if runs[mid].end <= line { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    subscript(line: Int) -> Block {
        get {
            let index = firstRun(at: line)
            return index < runs.count && runs[index].start <= line ? runs[index].block : .paragraph
        }
        set {
            guard self[line] != newValue else { return }
            update(line...line) { _ in newValue }
        }
    }

    func hasOverride(where predicate: (Block) -> Bool) -> Bool {
        runs.contains { predicate($0.block) }
    }

    /// Jump over a whole non-paragraph run in one lookup, including when
    /// the caret is trapped inside consecutive rule paragraphs.
    func nextLine(from line: Int, skipping block: Block) -> Int? {
        guard line < count else { return nil }
        let i = firstRun(at: line)
        guard i < runs.count, runs[i].start <= line, runs[i].block == block else { return line }
        return runs[i].end < count ? runs[i].end : nil
    }

    func previousLine(before line: Int, skipping block: Block) -> Int? {
        guard line > 0 else { return nil }
        let i = firstRun(at: line - 1)
        guard i < runs.count, runs[i].start < line, runs[i].block == block else { return line - 1 }
        return runs[i].start > 0 ? runs[i].start - 1 : nil
    }

    func all(in range: ClosedRange<Int>, satisfy test: (Block) -> Bool) -> Bool {
        var pos = range.lowerBound
        for run in runs.dropFirst(firstRun(at: pos)) {
            if run.start > range.upperBound { break }
            if run.start > pos && !test(.paragraph) { return false }
            if !test(run.block) { return false }
            pos = run.end
        }
        return pos > range.upperBound || test(.paragraph)
    }

    /// Copy clipped, translated source runs. Gaps stay implicit.
    private mutating func copy(_ source: Self, _ range: Range<Int>, to start: Int) {
        guard !range.isEmpty else { return }
        let delta = start - range.lowerBound
        let first = source.firstRun(at: range.lowerBound)
        for run in source.runs.dropFirst(first) {
            if run.start >= range.upperBound { break }
            append(max(run.start, range.lowerBound) + delta, min(run.end, range.upperBound) + delta, run.block)
        }
    }

    mutating func update(_ selected: ClosedRange<Int>, _ transform: (Block) -> Block) {
        let start = max(selected.lowerBound, 0), end = min(count, selected.upperBound + 1)
        guard start < end else { return }
        var out = Self(count: count)
        out.copy(self, 0..<start, to: 0)
        var cursor = start
        for run in runs.dropFirst(firstRun(at: start)) {
            if run.start >= end { break }
            if cursor < run.start { out.append(cursor, run.start, transform(.paragraph)) }
            cursor = min(end, run.end)
            out.append(max(start, run.start), cursor, transform(run.block))
        }
        if cursor < end { out.append(cursor, end, transform(.paragraph)) }
        out.copy(self, end..<count, to: end)
        if runs != out.runs { self = out }
    }

    mutating func spliceLines(_ lines: ClosedRange<Int>, merged: Block, inserted: Int, continuation: Block) {
        let start = lines.lowerBound, end = lines.upperBound + 1
        guard start >= 0, end <= count else { return }
        if start + 1 == end && inserted == 0 {
            self[start] = merged
            return
        }
        let tail = start + 1 + inserted
        var out = Self(count: count - end + tail)
        out.copy(self, 0..<start, to: 0)
        out.append(start, start + 1, merged)
        out.append(start + 1, tail, continuation)
        out.copy(self, end..<count, to: tail)
        if runs != out.runs { runs = out.runs }
        count = out.count
    }

    mutating func overlay(_ source: Self, _ range: Range<Int>, at start: Int) {
        guard start >= 0, start < count, !range.isEmpty else { return }
        let end = start + min(count - start, range.count)
        var out = Self(count: count)
        out.copy(self, 0..<start, to: 0)
        out.copy(source, range.lowerBound..<(range.lowerBound + end - start), to: start)
        out.copy(self, end..<count, to: end)
        if runs != out.runs { self = out }
    }

    /// Clamp overrides and drop rules on nonempty lines. Preserve the shared
    /// backing when all runs already match the document and style policy.
    mutating func sync(lines: Int, allowed: Block.AllowMask?, text: String) {
        count = lines
        guard !isPlain else { return }
        var invalid: [Int] = []
        if hasOverride(where: { $0 == .rule }) {
            var runIndex = 0, line = 0, nonempty = false
            for byte in text.utf8 {
                if byte == 10 {
                    line += 1
                    nonempty = false
                    while runIndex < runs.count && runs[runIndex].end <= line { runIndex += 1 }
                    if runIndex == runs.count { break }
                } else if !nonempty {
                    nonempty = true
                    let run = runs[runIndex]
                    if run.start <= line && run.block == .rule { invalid.append(line) }
                }
            }
        }
        if invalid.isEmpty && runs.allSatisfy({
            $0.end <= count && $0.block == $0.block.normalized() && allowed?.contains($0.block.allowBit) != false
        }) { return }
        var out = Self(count: lines)
        var index = 0
        for run in runs {
            let block = run.block.normalized()
            if allowed?.contains(block.allowBit) == false { continue }
            let end = min(lines, run.end)
            var start = run.start
            if block == .rule {
                while index < invalid.count && invalid[index] < end {
                    let line = invalid[index]
                    out.append(start, line, block)
                    start = line + 1
                    index += 1
                }
            }
            out.append(start, end, block)
        }
        self = out
    }
}

/// Compatibility view for Swift callers using TextEdit.blocks. It is shared
/// only between identical editor values and never retained by undo history.
internal final class DenseBlockCache: @unchecked Sendable {
    static let singleParagraph: [Block] = [.paragraph]

    private let lock = NSLock()
    private var value: [Block]?

    var hasValue: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value != nil
    }

    func get(_ blocks: SparseBlocks) -> [Block] {
        lock.lock()
        defer { lock.unlock() }
        if let value { return value }
        let result = blocks.dense()
        value = result
        return result
    }
}
