extension HighlightSession {
    /// Absolute UTF-8 replacement. An edit may split an existing CRLF or join
    /// a standalone CR to a following LF. Stage such edits with both halves.
    @discardableResult
    public mutating func applyByteEdit(_ range: Range<Int>, _ newText: String) throws -> EditReport {
        try requireActive()
        let a = range.lowerBound, b = range.upperBound
        guard a >= 0, b <= byteLen else {
            throw EditError.byteOutOfBounds(offset: a < 0 ? a : b, len: byteLen)
        }
        var start: LineBytePos?
        var end: LineBytePos?
        var prependCR = false, appendLF = false
        let firstLine = frozen?.lineOfByte(a) ?? plain?.lineOfByte(a) ?? 0
        var offset = lineByteOffset(firstLine) ?? 0
        for line in firstLine..<lineCount {
            guard let size = lineByteLen(line), let ending = lineEnding(line) else { throw EditError.faulted }
            let last = offset + size
            if start == nil {
                if a <= last { start = .init(line, a - offset) }
                else if a == last + 1 && ending == .crlf {
                    start = .init(line, size)
                    prependCR = true
                }
            }
            if b <= last { end = .init(line, b - offset); break }
            if b == last + 1 && ending == .crlf {
                end = .init(line + 1, 0)
                appendLF = true
                break
            }
            offset = last + ending.lenBytes
        }
        guard var start, var end else { throw EditError.faulted }
        let afterCR = !prependCR && start.byte == 0 && start.line > 0 && lineEnding(start.line - 1) == .cr
        let beforeLF = !appendLF && lineByteLen(end.line) == end.byte && lineEnding(end.line) == .lf
        let joins = afterCR && beforeLF && newText.isEmpty
        let startsLF = newText.utf8.first == 10 || (newText.isEmpty && appendLF)
        let endsCR = newText.utf8.last == 13 || (newText.isEmpty && prependCR)
        if afterCR && (startsLF || joins) {
            start = .init(start.line - 1, lineByteLen(start.line - 1) ?? 0)
            prependCR = true
        }
        if beforeLF && (endsCR || joins) {
            end = .init(end.line + 1, 0)
            appendLF = true
        }
        let replacement = (prependCR ? "\r" : "") + newText + (appendLF ? "\n" : "")
        return try applyEdit(.fromLineBytes(start, end, replacement))
    }

    @discardableResult
    public mutating func applyEdit(_ edit: SessionEdit) throws -> EditReport { try applyEdits([edit]) }

    /// Validate and coalesce the entire batch before touching the document.
    /// No-op replacements and unsuccessful validation leave the revision intact.
    @discardableResult
    public mutating func applyEdits(_ edits: [SessionEdit]) throws -> EditReport {
        try requireActive()
        updateWebLexer()
        let previous = lineCount
        let batch = try resolve(edits)
        var changes: [LineChange] = []
        if !batch.isEmpty {
            try thawForEdit()
            if auto != nil {
                changes = replaceAuto(batch)
            } else if let plain {
                var next = [UInt8]()
                next.reserveCapacity(byteLen)
                var spans: [(Range<Int>, Int, Int)] = []
                var cursor = 0
                for item in batch {
                    let start = plain.lines[item.a.line].start + item.a.byte
                    let end = plain.lines[item.b.line].start + item.b.byte
                    next.append(contentsOf: plain.bytes[cursor..<start])
                    let offset = next.count
                    next.append(contentsOf: item.inserted.utf8)
                    spans.append((item.a.line..<(item.b.line + 1), offset, next.count))
                    cursor = end
                }
                next.append(contentsOf: plain.bytes[cursor...])
                replacePlain(next)
                guard let updated = self.plain else { throw EditError.faulted }
                changes = spans.map { old, a, b in
                    .init(oldLines: old, newLines: updated.lineOfByte(a)..<(updated.lineOfByte(b) + 1))
                }
            } else {
                let header = 4 + 24 * batch.count
                let inserted = batch.reduce(0) { $0 + $1.inserted.utf8.count }
                let length = byteLen - batch.reduce(0) { $0 + $1.removedBytes } + inserted
                guard let size = Int32(exactly: header + inserted), Int32(exactly: length) != nil else {
                    throw EditError.tooLarge
                }
                do {
                    let module = try uniqueLexer()
                    let base = try module.liveStage(size)
                    let start = Int(UInt32(bitPattern: base))
                    guard start <= module.mem.count - Int(size) else { throw WasmTrap.trap }
                    module.mem.withUnsafeMutableBytes { raw in
                        func put(_ value: Int, _ offset: Int) {
                            raw.storeBytes(of: UInt32(value).littleEndian, toByteOffset: start + offset, as: UInt32.self)
                        }
                        put(batch.count, 0)
                        var cursor = header
                        for (i, edit) in batch.enumerated() {
                            let row = 4 + i * 24
                            put(edit.a.line, row)
                            put(edit.startUnit, row + 4)
                            put(edit.b.line, row + 8)
                            put(edit.endUnit, row + 12)
                            put(cursor, row + 16)
                            put(edit.inserted.utf8.count, row + 20)
                            for byte in edit.inserted.utf8 {
                                raw[start + cursor] = byte
                                cursor += 1
                            }
                        }
                    }
                    try module.liveApplyEdits(base, 0)
                    if try finishEdit(module, length: length) {
                        changes = [.init(oldLines: 0..<previous, newLines: 0..<lineCount)]
                    } else {
                        changes = try Self.readChanges(module)
                    }
                } catch {
                    fault()
                    throw EditError.faulted
                }
            }
            bumpRevision()
        }
        return .init(revision: revision, changed: !batch.isEmpty, previousLineCount: previous, lineCount: lineCount,
                     pending: isPending, nextPendingLine: nextPendingLine, lineChanges: changes)
    }

    private static func readChanges(_ module: WasmHighlightsModule) throws -> [LineChange] {
        let ptr = Int(UInt32(bitPattern: try module.liveChangesPtr()))
        guard ptr <= module.mem.count - 4 else { throw WasmTrap.trap }
        let count = Int(readU32LE(module.mem, ptr))
        guard count <= (module.mem.count - ptr - 4) / 16 else { throw WasmTrap.trap }
        var changes: [LineChange] = []
        changes.reserveCapacity(count)
        for i in 0..<count {
            let base = ptr + 4 + i * 16
            func word(_ offset: Int) -> Int { Int(readU32LE(module.mem, base + offset)) }
            let a = word(0), b = word(4), c = word(8), d = word(12)
            guard a <= b, c <= d else { throw WasmTrap.trap }
            changes.append(.init(oldLines: a..<b, newLines: c..<d))
        }
        return changes
    }

    internal struct Resolved {
        var a: LineBytePos
        var b: LineBytePos
        let startUnit: Int
        var endUnit: Int
        var inserted: String
        var removedBytes = 0
    }

    private func resolve(_ edits: [SessionEdit]) throws -> [Resolved] {
        var resolved = try edits.map { edit -> Resolved in
            let a, b: LineBytePos
            let start, end: Utf16Pos
            switch edit.coordinates {
            case .bytes(let first, let last):
                a = first; b = last
                start = try utf8ToUTF16(a); end = try utf8ToUTF16(b)
            case .utf16(let first, let last):
                start = first; end = last
                a = try utf16ToUTF8(start); b = try utf16ToUTF8(end)
            }
            guard a <= b else { throw EditError.invertedRange }
            return Resolved(a: a, b: b, startUnit: start.unit, endUnit: end.unit, inserted: edit.newText)
        }
        resolved.sort { ($0.a, $0.b) < ($1.a, $1.b) }
        for (prev, next) in zip(resolved, resolved.dropFirst()) {
            if prev.b > next.a || (prev.a == prev.b && prev.a == next.a && next.a == next.b) {
                throw EditError.overlappingEdits
            }
        }
        var merged: [Resolved] = []
        for var item in resolved {
            item.removedBytes = try removedBytes(item)
            if item.removedBytes == item.inserted.utf8.count, try isUnchanged(item) { continue }
            // The live lexer takes one replacement per touched line span.
            if let last = merged.last, last.b.line == item.a.line {
                guard let text = lineText(item.a.line) else { throw EditError.faulted }
                let gap = text.utf8.dropFirst(last.b.byte).prefix(item.a.byte - last.b.byte)
                let i = merged.count - 1
                merged[i].inserted += String(decoding: gap, as: UTF8.self)
                merged[i].inserted += item.inserted
                merged[i].removedBytes += gap.count + item.removedBytes
                merged[i].b = item.b
                merged[i].endUnit = item.endUnit
            } else {
                merged.append(item)
            }
        }
        return merged
    }

    private func removedBytes(_ item: Resolved) throws -> Int {
        var size = item.b.byte - item.a.byte
        for line in item.a.line..<item.b.line {
            guard let n = lineByteLen(line), let ending = lineEnding(line) else { throw EditError.faulted }
            size += n + ending.lenBytes
        }
        return size
    }

    private func isUnchanged(_ item: Resolved) throws -> Bool {
        if item.removedBytes == 0 { return true }
        var target = item.inserted.utf8[...]
        for line in item.a.line...item.b.line {
            guard let text = lineText(line) else { throw EditError.faulted }
            let lower = line == item.a.line ? item.a.byte : 0
            let upper = line == item.b.line ? item.b.byte : text.utf8.count
            let bytes = text.utf8.dropFirst(lower).prefix(upper - lower)
            guard target.starts(with: bytes) else { return false }
            target = target.dropFirst(bytes.count)
            if line < item.b.line {
                guard let ending = lineEnding(line) else { throw EditError.faulted }
                guard target.starts(with: ending.rawValue.utf8) else { return false }
                target = target.dropFirst(ending.lenBytes)
            }
        }
        return target.isEmpty
    }
}
