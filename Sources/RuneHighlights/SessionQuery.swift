/// The plain and Swift-specific MSL paths do not allocate a WebAssembly arena.
internal struct PlainDocument: Sendable {
    struct Line: Sendable {
        let start: Int
        let end: Int
        let ending: LineEnding
    }

    let bytes: [UInt8]
    let lines: [Line]
    let mslTokens: [HighlightSpan]
    var memoryBytes: Int {
        bytes.capacity + lines.capacity * MemoryLayout<Line>.stride +
            mslTokens.capacity * MemoryLayout<HighlightSpan>.stride
    }

    init(_ source: String, highlightMSL: Bool) {
        bytes = Array(source.utf8)
        mslTokens = highlightMSL ? Highlighter().highlight(source, language: .msl) : []
        var lines: [Line] = []
        var start = 0, i = 0
        while i < bytes.count {
            let ending: LineEnding
            switch bytes[i] {
            case 10: ending = .lf
            case 13: ending = i + 1 < bytes.count && bytes[i + 1] == 10 ? .crlf : .cr
            default: i += 1; continue
            }
            lines.append(.init(start: start, end: i, ending: ending))
            i += ending.lenBytes
            start = i
        }
        lines.append(.init(start: start, end: i, ending: .none))
        self.lines = lines
    }

    func lineOfByte(_ byte: Int) -> Int {
        var low = 0, high = lines.count
        while low < high {
            let mid = low + (high - low) / 2
            if lines[mid].start <= byte { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }
}

extension HighlightSession {
    /// The exact document, including standalone CR and CRLF terminators.
    public var text: String {
        if let frozen { return frozen.text }
        if let auto { return auto.text }
        if let plain { return String(decoding: plain.bytes, as: UTF8.self) }
        var out = ""
        out.reserveCapacity(byteLen)
        for line in 0..<lineCount {
            out += lineText(line) ?? ""
            out += lineEnding(line)?.rawValue ?? ""
        }
        return out
    }

    public func lineText(_ line: Int) -> String? {
        guard (0..<lineCount).contains(line) else { return nil }
        if let frozen { return frozen.lineText(line) }
        if let auto { return auto.lines[line].text }
        if let plain {
            let record = plain.lines[line]
            return String(decoding: plain.bytes[record.start..<record.end], as: UTF8.self)
        }
        guard let wasm, let length = lineByteLen(line) else { return nil }
        if length == 0 { return "" }
        guard let ptr = try? wasm.liveLineTextPtr(Int32(line)) else { return nil }
        guard let bytes = try? wasm.read(at: Int(ptr), count: length) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    public func lineEnding(_ line: Int) -> LineEnding? {
        guard (0..<lineCount).contains(line) else { return nil }
        if let frozen { return frozen.lineEnding(line) }
        if let auto { return auto.lines[line].ending }
        if let plain { return plain.lines[line].ending }
        guard let wasm, let flags = try? wasm.liveLineFlags(Int32(line)) else { return nil }
        return LineEnding(flags: flags)
    }

    public func lineByteLen(_ line: Int) -> Int? {
        guard (0..<lineCount).contains(line) else { return nil }
        if let frozen { return frozen.lineByteLength(line) }
        if let auto { return auto.lines[line].bytes.count }
        if let plain { return plain.lines[line].end - plain.lines[line].start }
        guard let wasm else { return nil }
        return try? Int(wasm.liveLineByteLen(Int32(line)))
    }

    public func lineUTF16Len(_ line: Int) -> Int? {
        guard (0..<lineCount).contains(line) else { return nil }
        if let frozen { return frozen.lineUTF16Length(line) }
        if let auto { return auto.lines[line].utf16Length }
        if let wasm { return try? Int(wasm.liveLineLen(Int32(line))) }
        return lineText(line)?.utf16.count
    }

    public func lineByteOffset(_ line: Int) -> Int? {
        guard (0..<lineCount).contains(line) else { return nil }
        if let frozen { return frozen.lineOffset(line) }
        if let auto { return auto.lines[line].offset }
        if let plain { return plain.lines[line].start }
        var offset = 0
        for i in 0..<line {
            guard let size = lineByteLen(i), let ending = lineEnding(i) else { return nil }
            offset += size + ending.lenBytes
        }
        return offset
    }

    public func lineStatus(_ line: Int) -> LineStatus? {
        guard (0..<lineCount).contains(line) else { return nil }
        if let nextPendingLine, line >= nextPendingLine { return .pending }
        if language == .plain { return .plain }
        if let limit = config.maxLineBytes, let size = lineByteLen(line), size > limit { return .plain }
        return .ready
    }

    @discardableResult
    public func lineTokensInto(_ line: Int, _ out: inout [HighlightSpan]) -> LineStatus? {
        out.removeAll(keepingCapacity: true)
        guard let status = lineStatus(line) else { return nil }
        guard status != .plain, let len = lineByteLen(line), len > 0,
              len <= (config.maxLineBytes ?? .max) else { return status }
        if let frozen {
            frozen.tokens(line, into: &out)
            return status
        }
        if let auto {
            auto.tokens(line, into: &out)
            return status
        }
        if let plain {
            let record = plain.lines[line]
            for span in plain.mslTokens {
                if span.utf8Range.lowerBound >= record.end { break }
                let start = max(record.start, span.utf8Range.lowerBound)
                let end = min(record.end, span.utf8Range.upperBound)
                if start < end {
                    out.append(.init(utf8Range: (start - record.start)..<(end - record.start), token: span.token))
                }
            }
            return status
        }
        guard let wasm else { return status }
        do {
            let idx = Int32(line)
            let count = Int(try wasm.liveLineTokCount(idx))
            guard count > 0 else { return status }
            let wide = try wasm.liveLineFlags(idx) & 4 != 0
            let stride = wide ? 8 : 4
            let base = Int(try wasm.liveLineTokPtr(idx))
            guard base >= 0, count <= (wasm.memorySize - base) / stride else { throw WasmTrap.trap }
            let bytes = try wasm.read(at: base, count: count * stride)
            let ascii = try Int(wasm.liveLineLen(idx)) == len
            var cursor = Utf16Cursor(ascii ? "" : lineText(line) ?? "")
            var start = 0
            out.reserveCapacity(count)
            for i in 0..<count {
                let at = i * stride
                let word = bytes.lexerWord(at: at)
                guard let units = Int(exactly: wide ? word : word & 0x00ff_ffff) else { throw WasmTrap.trap }
                let type = wide ? bytes.lexerWord(at: at + 4) : word >> 24
                let end = ascii ? min(len, units) : cursor.byteAt(units)
                if end > start, type != 0, let id = UInt8(exactly: type), let kind = HighlightToken.Kind(rawValue: id) {
                    out.append(.init(utf8Range: start..<end, token: .init(kind)))
                }
                start = end
            }
            return status
        } catch {
            return status == .pending ? .pending : .plain
        }
    }

    public func lineTokens(_ line: Int) -> LineTokens? {
        var output: [HighlightSpan] = []
        guard let status = lineTokensInto(line, &output) else { return nil }
        return LineTokens(revision: revision, status: status, runs: output)
    }

    public func docTokensInLines(_ lines: Range<Int>) -> [HighlightSpan] {
        let low = max(0, lines.lowerBound), high = min(lineCount, lines.upperBound)
        guard low < high, var offset = lineByteOffset(low) else { return [] }
        var out: [HighlightSpan] = []
        var lineRuns: [HighlightSpan] = []
        for line in low..<high {
            lineTokensInto(line, &lineRuns)
            for span in lineRuns {
                out.append(.init(utf8Range: (offset + span.utf8Range.lowerBound)..<(offset + span.utf8Range.upperBound),
                                 token: span.token))
            }
            offset += (lineByteLen(line) ?? 0) + (lineEnding(line)?.lenBytes ?? 0)
        }
        return out
    }

    internal func requireActive() throws {
        if isEvicted { throw EditError.evicted }
        if isFaulted { throw EditError.faulted }
    }

    public func utf8ToUTF16(_ pos: LineBytePos) throws -> Utf16Pos {
        try requireActive()
        guard let length = lineByteLen(pos.line), let units = lineUTF16Len(pos.line) else {
            throw EditError.lineOutOfBounds(line: pos.line, lineCount: lineCount)
        }
        guard (0...length).contains(pos.byte) else {
            throw EditError.columnOutOfBounds(line: pos.line, column: pos.byte, lineLen: length)
        }
        if units == length || pos.byte == 0 { return .init(pos.line, pos.byte) }
        if pos.byte == length { return .init(pos.line, units) }
        guard let str = lineText(pos.line) else { throw EditError.faulted }
        let i = str.utf8.index(str.startIndex, offsetBy: pos.byte)
        guard let u = i.samePosition(in: str.utf16) else { throw EditError.invalidCharBoundary(offset: pos.byte) }
        return .init(pos.line, str.utf16.distance(from: str.startIndex, to: u))
    }

    public func utf16ToUTF8(_ pos: Utf16Pos) throws -> LineBytePos {
        try requireActive()
        guard let units = lineUTF16Len(pos.line), let length = lineByteLen(pos.line) else {
            throw EditError.lineOutOfBounds(line: pos.line, lineCount: lineCount)
        }
        guard (0...units).contains(pos.unit) else {
            throw EditError.columnOutOfBounds(line: pos.line, column: pos.unit, lineLen: units)
        }
        if units == length || pos.unit == 0 { return .init(pos.line, pos.unit) }
        if pos.unit == units { return .init(pos.line, length) }
        guard let str = lineText(pos.line) else { throw EditError.faulted }
        let i = str.utf16.index(str.startIndex, offsetBy: pos.unit)
        guard let b = i.samePosition(in: str.utf8) else {
            throw EditError.splitsSurrogatePair(line: pos.line, unit: pos.unit)
        }
        return .init(pos.line, str.utf8.distance(from: str.startIndex, to: b))
    }
}
