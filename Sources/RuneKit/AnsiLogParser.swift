#if !RuneKitCoreOnly || RuneKitAnsiLog
/// ECMA-48 stream state is independent of the current output row. A partial
/// escape, CR or UTF-8 scalar can span any number of incoming chunks.
struct AnsiStreamParser: Sendable {
    private enum State: Sendable {
        case ground, escape, intermediate, csi, osc, string, terminator
    }

    private var state = State.ground
    private var escape: [UInt8] = []
    private var utf8: [UInt8] = []
    private var pendingCR = false
    var maximum = AnsiLog.defaultMaxEscapeBytes
    var overwriteCR = true
    var style = AnsiStyle()
    var hasPending: Bool { state != .ground || !utf8.isEmpty }
    var pendingCount: Int { escape.count + utf8.count }

    mutating func reset() {
        discard()
        style = AnsiStyle()
        pendingCR = false
        utf8.removeAll(keepingCapacity: true)
    }

    mutating func finish(buffer: inout AnsiLogBuffer) {
        if !utf8.isEmpty {
            utf8.removeAll(keepingCapacity: true)
            push("\u{fffd}", buffer: &buffer)
        }
        if state != .ground { flushLiteral(buffer: &buffer) }
        pendingCR = false
    }

    // A positive width is a complete scalar, zero is an incomplete prefix,
    // and a negative width gives the length of an ill-formed subsequence.
    private static func scalarWidth(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Int {
        let first = bytes[index]
        if first < 0x80 { return 1 }
        guard first >= 0xc2, first <= 0xf4 else { return -1 }
        let width = first < 0xe0 ? 2 : (first < 0xf0 ? 3 : 4)
        for i in 1..<width {
            guard index + i < bytes.count else { return 0 }
            let byte = bytes[index + i]
            if byte & 0xc0 != 0x80 { return -i }
            if i == 1 {
                if first == 0xe0 && byte < 0xa0 || first == 0xed && byte >= 0xa0 ||
                   first == 0xf0 && byte < 0x90 || first == 0xf4 && byte >= 0x90 { return -1 }
            }
        }
        return width
    }

    mutating func pushBytes(_ bytes: UnsafeBufferPointer<UInt8>, buffer: inout AnsiLogBuffer) {
        var start = 0
        while !utf8.isEmpty, start < bytes.count {
            utf8.append(bytes[start])
            let width = utf8.withUnsafeBufferPointer { Self.scalarWidth($0, at: 0) }
            if width == 0 {
                start += 1
            } else {
                let scalar = width < 0 ? "\u{fffd}" : String(decoding: utf8, as: UTF8.self)
                utf8.removeAll(keepingCapacity: true)
                if width > 0 { start += 1 }
                push(scalar, buffer: &buffer)
            }
        }
        var pos = start
        while pos < bytes.count {
            if bytes[pos] < 0x80 { pos += 1; continue }
            let width = Self.scalarWidth(bytes, at: pos)
            if width > 0 { pos += width; continue }
            if pos > start { consume(.init(rebasing: bytes[start..<pos]), buffer: &buffer) }
            guard width < 0 else {
                utf8.append(contentsOf: bytes[pos...])
                return
            }
            push("\u{fffd}", buffer: &buffer)
            pos -= width
            start = pos
        }
        if start < bytes.count { consume(.init(rebasing: bytes[start...]), buffer: &buffer) }
    }

    mutating func push(_ chunk: String, buffer: inout AnsiLogBuffer) {
        var chunk = chunk
        chunk.withUTF8 { consume($0, buffer: &buffer) }
    }

    private mutating func consume(_ bytes: UnsafeBufferPointer<UInt8>, buffer: inout AnsiLogBuffer) {
        var pos = 0
        while pos < bytes.count {
            let byte = bytes[pos]
            switch state {
            case .ground:
                let start = pos
                while pos < bytes.count {
                    let b = bytes[pos]
                    if b < 0x20 && b != 9 || b == 0x7f { break }
                    pos += 1
                }
                if start < pos {
                    emit(String(decoding: bytes[start..<pos], as: UTF8.self), buffer: &buffer)
                }
                guard pos < bytes.count else { return }
                let control = bytes[pos]
                pos += 1
                switch control {
                case 0x1b: beginEscape()
                case 10: pendingCR = false; buffer.newline()
                case 13: pendingCR = true
                default: break
                }

            case .escape, .intermediate, .csi:
                if byte == 0x1b { beginEscape(); pos += 1; continue }
                if byte == 0x18 || byte == 0x1a { discard(); pos += 1; continue }
                if state == .csi {
                    switch byte {
                    case 0x20...0x3f:
                        pushPending(byte, next: .csi, buffer: &buffer)
                    case 0x40...0x7e:
                        dispatchCSI(final: byte, buffer: &buffer)
                        discard()
                    default:
                        flushLiteral(buffer: &buffer)
                        continue
                    }
                } else if state == .escape && byte == 0x5b {
                    pushPending(byte, next: .csi, buffer: &buffer)
                } else if state == .escape && byte == 0x5d {
                    pushPending(byte, next: .osc, buffer: &buffer)
                } else if state == .escape && (byte == 0x50 || byte == 0x58 || byte == 0x5e || byte == 0x5f) {
                    pushPending(byte, next: .string, buffer: &buffer)
                } else if (0x20...0x2f).contains(byte) {
                    pushPending(byte, next: .intermediate, buffer: &buffer)
                } else if (0x30...0x7e).contains(byte) {
                    discard()
                } else {
                    if state == .escape { discard() }
                    else { flushLiteral(buffer: &buffer) }
                    continue
                }
                pos += 1

            case .osc, .string:
                switch byte {
                case 0x1b:
                    state = .terminator
                    pos += 1
                case 0x18, 0x1a:
                    discard()
                    pos += 1
                case 7 where state == .osc:
                    discard()
                    pos += 1
                case 10 where state == .osc, 13 where state == .osc:
                    flushLiteral(buffer: &buffer)
                default:
                    // Input has already been validated. Keep a complete scalar
                    // when the payload reaches the maximum escape length.
                    let width = byte < 0x80 ? 1 : Self.scalarWidth(bytes, at: pos)
                    guard width <= maximum - escape.count else {
                        flushLiteral(buffer: &buffer)
                        continue
                    }
                    escape.append(contentsOf: bytes[pos..<(pos + width)])
                    pos += width
                }

            case .terminator:
                if byte == 0x5c { discard(); pos += 1 }
                else {
                    beginEscape()
                    if byte == 0x1b { pos += 1 }
                }
            }
        }
    }

    private mutating func discard() {
        state = .ground
        escape.removeAll(keepingCapacity: true)
    }
    private mutating func beginEscape() {
        escape.removeAll(keepingCapacity: true)
        escape.append(0x1b)
        state = .escape
    }
    private mutating func pushPending(_ byte: UInt8, next: State, buffer: inout AnsiLogBuffer) {
        guard escape.count < maximum else {
            flushLiteral(buffer: &buffer)
            if (byte >= 0x20 || byte == 9) && byte != 0x7f {
                emit(String(Unicode.Scalar(byte)), buffer: &buffer)
            }
            return
        }
        escape.append(byte)
        state = next
    }
    private mutating func flushLiteral(buffer: inout AnsiLogBuffer) {
        let visible = escape.filter { $0 == 9 || ($0 >= 0x20 && $0 != 0x7f) }
        discard()
        if !visible.isEmpty { emit(String(decoding: visible, as: UTF8.self), buffer: &buffer) }
    }
    private mutating func emit(_ text: String, buffer: inout AnsiLogBuffer) {
        if pendingCR {
            pendingCR = false
            if overwriteCR { buffer.clearOpenLine() }
        }
        buffer.appendText(text, style: style)
    }
    private mutating func dispatchCSI(final: UInt8, buffer: inout AnsiLogBuffer) {
        let params = escape.dropFirst(2)
        switch final {
        case 0x6d:
            if params.allSatisfy({ (0x30...0x3b).contains($0) }) { style.applySGR(params) }
        case 0x4b where overwriteCR:
            if params.elementsEqual("2".utf8) || (pendingCR && (params.isEmpty || params.elementsEqual("0".utf8))) {
                buffer.clearOpenLine()
                pendingCR = false
            }
        default: break
        }
    }
}

private extension AnsiStyle {
    static func number(_ bytes: ArraySlice<UInt8>) -> UInt16? {
        guard !bytes.isEmpty else { return nil }
        var result = 0
        for b in bytes {
            guard (48...57).contains(b) else { return nil }
            result = min(65_535, result * 10 + Int(b - 48))
        }
        return UInt16(result)
    }

    mutating func applySGR(_ params: ArraySlice<UInt8>) {
        guard !params.isEmpty else { self = .init(); return }
        var parts = params.split(separator: 59, omittingEmptySubsequences: false).makeIterator()
        while let segment = parts.next() {
            if segment.contains(58) { applyColon(segment); continue }
            let code = Self.number(segment) ?? 0
            switch code {
            case 0: self = .init()
            case 1: bold = true
            case 2: dim = true
            case 3: italic = true
            case 4: underline = .single
            case 7: inverse = true
            case 8: hidden = true
            case 9: strikethrough = true
            case 21: underline = .double
            case 22: bold = false; dim = false
            case 23: italic = false
            case 24: underline = .none
            case 27: inverse = false
            case 28: hidden = false
            case 29: strikethrough = false
            case 30...37: fg = .indexed(UInt8(code - 30))
            case 39: fg = nil
            case 40...47: bg = .indexed(UInt8(code - 40))
            case 49: bg = nil
            case 53: overline = true
            case 55: overline = false
            case 59: underlineColor = nil
            case 90...97: fg = .indexed(UInt8(code - 90 + 8))
            case 100...107: bg = .indexed(UInt8(code - 100 + 8))
            case 38, 48, 58:
                guard let mode = parts.next().flatMap(Self.number) else { continue }
                if mode == 5, let byte = parts.next().flatMap(Self.component) {
                    setColor(code, .indexed(byte))
                } else if mode == 2, let a = parts.next(), let b = parts.next(), let c = parts.next(),
                          let r = Self.component(a), let g = Self.component(b), let blue = Self.component(c) {
                    setColor(code, .rgb(r, g, blue))
                }
            default: break
            }
        }
    }

    static func component(_ bytes: ArraySlice<UInt8>) -> UInt8? { number(bytes).flatMap(UInt8.init(exactly:)) }

    mutating func setColor(_ code: UInt16, _ color: AnsiColor) {
        switch code {
        case 38: fg = color
        case 48: bg = color
        case 58: underlineColor = color
        default: break
        }
    }

    mutating func applyColon(_ segment: ArraySlice<UInt8>) {
        let fields = segment.split(separator: 58, maxSplits: 8, omittingEmptySubsequences: false).prefix(8).map(Self.number)
        guard fields.count >= 2, let code = fields[0] else { return }
        if code == 4 {
            switch fields[1] ?? 1 {
            case 0: underline = .none
            case 2: underline = .double
            case 1, 3, 4, 5: underline = .single
            default: break
            }
            return
        }
        switch fields[1] {
        case 5 where fields.count >= 3:
            if let byte = fields[2].flatMap(UInt8.init(exactly:)) { setColor(code, .indexed(byte)) }
        case 2 where fields.count >= 5:
            // A six-field sequence reserves a color-space ID, commonly empty.
            let base = fields.count >= 6 ? 3 : 2
            let blank: UInt16? = base == 3 ? 0 : nil
            if let r = (fields[base] ?? blank).flatMap(UInt8.init(exactly:)),
               let g = (fields[base + 1] ?? blank).flatMap(UInt8.init(exactly:)),
               let b = (fields[base + 2] ?? blank).flatMap(UInt8.init(exactly:)) {
                setColor(code, .rgb(r, g, b))
            }
        default: break
        }
    }
}
#endif
