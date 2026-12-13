// rune-highlights/src/session/auto_doc.rs
//
// A line carries both its incoming and outgoing lexical state. After an
// edit, only changed lines and their dependents are rescanned. Remaining
// lines retain their tokens for display while their revision is pending.
struct AutoDocument: Sendable {
    struct Line: Sendable {
        let bytes: [UInt8]
        let utf16Length: Int
        var ending: LineEnding
        var offset = 0
        var incoming: AutoLineState?
        var outgoing = AutoLineState.normal
        var runs: [AutoRun] = []

        init(_ bytes: ArraySlice<UInt8>, ending: LineEnding) {
            self.bytes = Array(bytes)
            self.ending = ending
            utf16Length = bytes.allSatisfy { $0 < 128 }
                ? bytes.count : String(decoding: bytes, as: UTF8.self).utf16.count
        }

        var tokenBytes: Int { runs.capacity * MemoryLayout<AutoRun>.stride }
        var text: String { String(decoding: bytes, as: UTF8.self) }
    }

    private(set) var lines: [Line] = []
    private(set) var byteLength = 0
    private(set) var nextPending: Int?
    private var scanner: AutoScanner?
    private var heapBytes = 0

    init(_ source: String) {
        if source.isEmpty {
            var empty = Line([], ending: .none)
            empty.incoming = .normal
            append(empty)
        } else {
            lines.reserveCapacity(source.utf8.count / 40 + 1)
            split(Array(source.utf8), last: .none)
            nextPending = 0
        }
    }

    var phase: SessionPhase {
        guard let nextPending else { return .ready }
        return .pending(nextLine: nextPending, midLine: scanner != nil)
    }

    var memoryBytes: Int {
        heapBytes + lines.capacity * MemoryLayout<Line>.stride
            + (scanner?.runs.capacity ?? 0) * MemoryLayout<AutoRun>.stride
    }

    var text: String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(byteLength)
        for line in lines {
            bytes.append(contentsOf: line.bytes)
            bytes.append(contentsOf: line.ending.rawValue.utf8)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func tokens(_ line: Int, into out: inout [HighlightSpan]) {
        guard scanner == nil || nextPending != line else { return }
        out.reserveCapacity(lines[line].runs.count)
        for run in lines[line].runs { out.append(run.span(at: 0)) }
    }

    private mutating func append(_ line: Line) {
        var line = line
        line.offset = byteLength
        byteLength += line.bytes.count + line.ending.lenBytes
        heapBytes += line.bytes.capacity + line.tokenBytes
        lines.append(line)
    }

    private mutating func split(_ bytes: [UInt8], from start: Int = 0, last: LineEnding) {
        var start = start
        while true {
            let (end, next, ending) = AutoScanner.line(in: bytes, from: start)
            append(Line(bytes[start..<end], ending: ending == .none ? last : ending))
            guard ending != .none else { break }
            start = next
        }
    }

    mutating func step(until target: Int, budget: StepBudget) -> (lines: Int, bytes: Int) {
        var processed = 0, bytes = 0
        while let i = nextPending {
            let incoming = i == 0 ? .normal : lines[i - 1].outgoing
            if scanner == nil, lines[i].incoming == incoming {
                // A converged suffix costs no scan budget. Skip it even when
                // the preceding line just consumed the last unit of work.
                nextPending = i + 1 < lines.count ? i + 1 : nil
                continue
            }
            guard i < target, processed < budget.maxLines, bytes < budget.maxBytes else { break }
            if scanner == nil {
                scanner = AutoScanner(lines[i].bytes, initial: incoming)
            }
            let start = scanner!.offset
            scanner!.scan(maxBytes: budget.maxBytes - bytes)
            bytes += scanner!.offset - start
            if scanner!.offset < lines[i].bytes.count { break }
            heapBytes -= lines[i].tokenBytes
            lines[i].incoming = incoming
            lines[i].outgoing = scanner!.state.finished
            lines[i].runs = scanner!.runs
            heapBytes += lines[i].tokenBytes
            scanner = nil
            bytes += lines[i].ending.lenBytes
            processed += 1
            nextPending = i + 1 < lines.count ? i + 1 : nil
        }
        return (processed, bytes)
    }

    /// Splice validated, sorted edits. Unaffected lines keep their UTF-8
    /// storage and tokens. Adjacent CR and LF must always form one ending,
    /// even when they originated in two separate replacements.
    mutating func apply(_ edits: [HighlightSession.Resolved]) -> [LineChange] {
        guard !edits.isEmpty else { return [] }
        var changes: [LineChange] = []
        let previous = lines
        lines = []
        lines.reserveCapacity(previous.count)
        byteLength = 0
        heapBytes = 0
        var line = 0
        for edit in edits {
            while line < edit.a.line {
                append(previous[line])
                line += 1
            }
            line = edit.b.line + 1
            var combined = Array(previous[edit.a.line].bytes.prefix(edit.a.byte))
            combined.append(contentsOf: edit.inserted.utf8)
            combined.append(contentsOf: previous[edit.b.line].bytes.dropFirst(edit.b.byte))
            var finalEnding = previous[edit.b.line].ending
            if finalEnding == .lf && combined.last == 13 {
                combined.removeLast()
                finalEnding = .crlf
            }
            var old = edit.a.line, new = lines.count, start = 0
            let joins = combined.isEmpty && finalEnding == .lf
            if lines.last?.ending == .cr && (joins || combined.first == 10) {
                lines[new - 1].ending = .crlf
                byteLength += 1
                let last = changes.last
                if last?.oldLines.upperBound != old {
                    old -= 1
                    new -= 1
                }
                if joins {
                    if let last, last.oldLines.upperBound == edit.a.line {
                        changes[changes.count - 1] = .init(
                            oldLines: last.oldLines.lowerBound..<line, newLines: last.newLines)
                    } else {
                        changes.append(.init(oldLines: old..<line, newLines: new..<lines.count))
                    }
                    continue
                }
                start = 1
            }
            split(combined, from: start, last: finalEnding)
            changes.append(.init(oldLines: old..<line, newLines: new..<lines.count))
        }
        for item in previous[line...] { append(item) }
        if lines.capacity > max(64, lines.count * 4) || byteLength == 0 {
            var trimmed: [Line] = []
            trimmed.reserveCapacity(lines.count)
            trimmed.append(contentsOf: lines)
            lines = trimmed
        }
        let first = changes[0].newLines.lowerBound
        if let nextPending, nextPending < first { return changes }
        nextPending = first
        scanner = nil
        return changes
    }
}
