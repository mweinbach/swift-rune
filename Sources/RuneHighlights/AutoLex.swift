// rune-highlights/src/auto.rs
//
// All cursors and ranges are UTF-8 byte offsets. One-shot and incremental
// callers use the same scanner. The latter can pause inside a string or a
// comment without rescanning its prefix or splitting a Unicode scalar.

struct AutoRun: Sendable, Equatable {
    var start: UInt32
    var end: UInt32
    var kind: HighlightToken.Kind

    func span(at base: Int) -> HighlightSpan {
        .init(utf8Range: (base + Int(start))..<(base + Int(end)), token: .init(kind))
    }
}

enum AutoLineState: Sendable, Equatable {
    case normal
    case blockComment(depth: UInt8, doc: Bool)
    case tripleDouble, tripleSingle, backtick
    case raw(hashes: UInt8)
}

enum AutoScanState: Sendable, Equatable {
    case line(AutoLineState)
    case doubleQuote
    case comment(doc: Bool)

    var finished: AutoLineState {
        if case .line(let state) = self { return state }
        return .normal
    }
}

struct AutoScanner: Sendable {
    typealias Kind = HighlightToken.Kind

    let bytes: [UInt8]
    let initial: AutoLineState
    let collecting: Bool
    var state: AutoScanState
    var runs: [AutoRun] = []
    var offset = 0
    var previous: UInt8 = 0
    var afterDeclaration = false
    var afterDot = false

    // Cache unsuccessful lookahead as well as the next successful match.
    // This keeps runs of apostrophes or malformed attributes linear.
    var noClosingQuote = false
    var closingQuote = 0
    var closingOpensCharacter = false
    var noBracketBefore = 0

    #if DEBUG
    // Per-scanner probe count, used by the adversarial lookahead tests.
    private(set) var scanOperations = 0
    #endif

    @inline(__always)
    mutating func recordProbe(_ count: Int = 1) {
        #if DEBUG
        scanOperations += count
        #endif
    }

    init(_ bytes: [UInt8], initial: AutoLineState, collecting: Bool = true) {
        self.bytes = bytes
        self.initial = initial
        self.collecting = collecting
        state = .line(initial)
    }

    static func line(in bytes: [UInt8], from start: Int) -> (end: Int, next: Int, ending: LineEnding) {
        var i = start
        while i < bytes.count {
            switch bytes[i] {
            case 10: return (i, i + 1, .lf)
            case 13:
                if i + 1 < bytes.count, bytes[i + 1] == 10 { return (i, i + 2, .crlf) }
                return (i, i + 1, .cr)
            default: i += 1
            }
        }
        return (i, i, .none)
    }

    static func highlight(_ source: String) -> [HighlightSpan] {
        guard !source.isEmpty, UInt32(exactly: source.utf8.count) != nil else { return [] }
        let bytes = Array(source.utf8)
        var out: [HighlightSpan] = []
        out.reserveCapacity(bytes.count / 6)
        var state = AutoLineState.normal, start = 0
        while start < bytes.count {
            let (end, next, _) = line(in: bytes, from: start)
            var scanner = Self(Array(bytes[start..<end]), initial: state)
            scanner.scan()
            for run in scanner.runs { out.append(run.span(at: start)) }
            state = scanner.state.finished
            start = next
        }
        return out
    }

    @inline(__always)
    func at(_ index: Int) -> UInt8? { bytes.indices.contains(index) ? bytes[index] : nil }

    @inline(__always)
    mutating func push(_ start: Int, _ end: Int, _ kind: Kind) {
        guard collecting, start < end, kind != .none else { return }
        if let last = runs.last, last.kind == kind, Int(last.end) == start {
            runs[runs.count - 1].end = UInt32(end)
        } else {
            runs.append(AutoRun(start: UInt32(start), end: UInt32(end), kind: kind))
        }
    }

    @inline(__always)
    mutating func advance(_ last: UInt8, dot: Bool = false, declaration: Bool = false) {
        previous = last
        afterDot = dot
        afterDeclaration = declaration
    }

    @inline(__always)
    mutating func token(to end: Int, _ kind: Kind, dot: Bool = false, declaration: Bool = false) {
        push(offset, end, kind)
        advance(bytes[end - 1], dot: dot, declaration: declaration)
        offset = end
    }

    mutating func scan(maxBytes: Int? = nil) {
        let limit = offset + min(bytes.count - offset, max(1, maxBytes ?? Int.max))
        while offset < limit {
            recordProbe()
            switch state {
            case .line(.normal):
                scanCode(to: limit)
            case let .line(.blockComment(depth, doc)):
                scanBlockComment(depth: depth, doc: doc, to: limit)
            case .line(.tripleDouble), .line(.tripleSingle), .line(.backtick), .line(.raw), .doubleQuote:
                scanString(to: limit)
                if state == .line(.normal) { advance(34) }
            case let .comment(doc):
                var end = limit
                while end < bytes.count, bytes[end] & 0xc0 == 0x80 { end += 1 }
                push(offset, end, doc ? .commentDoc : .comment)
                offset = end
                if end == bytes.count { state = .line(.normal) }
            }
        }
    }

    private mutating func scanCode(to limit: Int) {
        let i = offset
        let b = bytes[i]
        if b.autoWhitespace {
            repeat { offset += 1 } while offset < limit && bytes[offset].autoWhitespace
            return
        }

        let next = at(i + 1)
        switch b {
        case 47 where next == 47: // //, /// and //!
            state = .comment(doc: (at(i + 2) == 47 && at(i + 3) != 47) || at(i + 2) == 33)
            return
        case 47 where next == 42: // Nested block comment.
            let doc = at(i + 2) == 33 || (at(i + 2) == 42 && at(i + 3) != 42 && at(i + 3) != 47)
            push(i, i + 2, doc ? .commentDoc : .comment)
            offset += 2
            state = .line(.blockComment(depth: 1, doc: doc))
            return
        case 45 where next == 45 && (i == 0 || !bytes[i - 1].autoValueEnd):
            switch at(i + 2) {
            case nil, 32, 9, 45: state = .comment(doc: false); return
            case 33, 124: state = .comment(doc: true); return
            default: break
            }
        case 35: scanHash(); return
        case 64: // @attribute, @(...) or a binary operator
            let end = strictIdentifier(i + 1)
            if end > i + 1 { token(to: end, .attribute) }
            else { token(to: i + 1, previous == 0 && (next == 40 || next == 91) ? .attribute : .operator) }
            return
        case 34:
            beginDoubleQuote(prefixEnd: i, raw: false)
            return
        case 96:
            push(i, i + 1, .string)
            offset += 1
            state = .line(.backtick)
            return
        case 39:
            if next == 39 && at(i + 2) == 39 {
                push(i, i + 3, .string)
                offset += 3
                state = .line(.tripleSingle)
            } else {
                offset = singleQuote(i)
                advance(bytes[offset - 1])
            }
            return
        case 48...57: token(to: number(i), .number); return
        case 36:
            if next == 34 {
                push(i, i + 2, .string)
                offset += 2
                state = .doubleQuote
            } else {
                let end = strictIdentifier(i + 1)
                if end > i + 1 { token(to: end, callSuffix(end) ? .function : .variable) }
                else { token(to: i + 1, .operator) }
            }
            return
        case 114, 98, 99, 102:
            if prefixedLiteral(i) { return }
        default: break
        }

        if b.autoIdentifierStart {
            let end = identifier(from: i + 1)
            let (kind, declaration) = classify(i, end)
            token(to: end, kind, declaration: declaration)
            return
        }
        if b >= 128 {
            let ch = scalar(i)
            offset = i + ch.utf8.count
            if ch.properties.isXIDStart {
                offset = identifier(from: offset)
                if afterDeclaration || callSuffix(offset) { push(i, offset, .function) }
                advance(97)
            } else { advance(b) }
            return
        }
        switch b {
        case 40, 41, 91, 93, 123, 125: token(to: i + 1, .punctuationBracket)
        case 46 where next == 46:
            var end = i + 2
            while at(end) == 46 { end += 1 }
            if at(end) == 61 { end += 1 }
            token(to: end, .operator)
        case 46: token(to: i + 1, .punctuationDelimiter, dot: true)
        case 58 where next == 61: token(to: i + 2, .operator)
        case 58 where next == 58: token(to: i + 2, .punctuationDelimiter)
        case 58, 44, 59: token(to: i + 1, .punctuationDelimiter)
        case 43, 45, 42, 47, 37, 61, 33, 60, 62, 38, 124, 94, 126, 63, 92:
            token(to: i + 1, .operator)
        default:
            advance(b)
            offset += 1
        }
    }
}
