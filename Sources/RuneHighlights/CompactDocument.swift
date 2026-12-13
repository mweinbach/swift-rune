// rune-highlights/src/session/compact.rs

/// A read-only document without the lexer's WebAssembly heap. Each token
/// word stores an 8-bit kind and the UTF-8 end offset in its own line.
/// Kind zero advances through an unstyled gap. No line may be truncated.
struct CompactDocument: Sendable {
    static let maximumOffset = 0x00ff_ffff

    private let bytes: [UInt8]
    private let lineStarts: [UInt32]
    private let tokenStarts: [UInt32]
    private let flags: [UInt8]
    private let tokens: [UInt32]

    init?(_ session: HighlightSession) {
        guard session.phase == .ready, session.wasm != nil,
              session.lineCount > 0, UInt32(exactly: session.byteLen) != nil else { return nil }
        var bytes: [UInt8] = []
        var lineStarts: [UInt32] = []
        var tokenStarts: [UInt32] = []
        var flags: [UInt8] = []
        var packed: [UInt32] = []
        bytes.reserveCapacity(session.byteLen)
        lineStarts.reserveCapacity(session.lineCount)
        tokenStarts.reserveCapacity(session.lineCount + 1)
        flags.reserveCapacity(session.lineCount)

        // The rendering limit can be lifted later without re-tokenizing.
        var live = session
        live.config.maxLineBytes = nil
        var spans: [HighlightSpan] = []
        for i in 0..<session.lineCount {
            guard let size = live.lineByteLen(i), Self.canPack(lineBytes: size),
                  let text = live.lineText(i), text.utf8.count == size,
                  let ending = live.lineEnding(i), let utf16 = live.lineUTF16Len(i),
                  let offset = UInt32(exactly: bytes.count),
                  let tokenStart = UInt32(exactly: packed.count) else { return nil }
            lineStarts.append(offset)
            tokenStarts.append(tokenStart)
            bytes.append(contentsOf: text.utf8)
            bytes.append(contentsOf: ending.rawValue.utf8)
            let bits: UInt8 = switch ending {
            case .none: 0
            case .lf: 1
            case .crlf: 2
            case .cr: 3
            }
            flags.append(bits | (size == utf16 ? 4 : 0))
            guard live.lineTokensInto(i, &spans) == .ready else { return nil }
            var previous = 0
            for span in spans {
                let range = span.utf8Range
                guard range.lowerBound >= previous, !range.isEmpty,
                      range.upperBound <= size, span.token.kind != .none else { return nil }
                if range.lowerBound > previous { packed.append(UInt32(range.lowerBound)) }
                packed.append((UInt32(span.token.index) << 24) | UInt32(range.upperBound))
                previous = range.upperBound
            }
        }
        guard bytes.count == session.byteLen, let end = UInt32(exactly: packed.count) else { return nil }
        tokenStarts.append(end)
        self.bytes = bytes
        self.lineStarts = lineStarts
        self.tokenStarts = tokenStarts
        self.flags = flags
        if packed.capacity > packed.count + packed.count / 8 {
            var trimmed: [UInt32] = []
            trimmed.reserveCapacity(packed.count)
            trimmed.append(contentsOf: packed)
            tokens = trimmed
        } else {
            tokens = packed
        }
    }

    static func canPack(lineBytes: Int) -> Bool { (0...maximumOffset).contains(lineBytes) }

    var memoryBytes: Int {
        bytes.capacity + flags.capacity +
            (lineStarts.capacity + tokenStarts.capacity + tokens.capacity) * MemoryLayout<UInt32>.stride
    }

    var text: String { String(decoding: bytes, as: UTF8.self) }

    func lineEnding(_ line: Int) -> LineEnding {
        switch flags[line] & 3 {
        case 0: .none
        case 1: .lf
        case 2: .crlf
        default: .cr
        }
    }

    func lineOffset(_ line: Int) -> Int { Int(lineStarts[line]) }

    private func range(_ line: Int) -> Range<Int> {
        let next = line + 1 < lineStarts.count ? lineOffset(line + 1) : bytes.count
        return lineOffset(line)..<(next - lineEnding(line).lenBytes)
    }

    func lineByteLength(_ line: Int) -> Int { range(line).count }

    func lineText(_ line: Int) -> String { String(decoding: bytes[range(line)], as: UTF8.self) }

    func lineUTF16Length(_ line: Int) -> Int {
        flags[line] & 4 != 0 ? lineByteLength(line) : lineText(line).utf16.count
    }

    func lineOfByte(_ byte: Int) -> Int {
        var low = 0, high = lineStarts.count
        while low < high {
            let mid = low + (high - low) / 2
            if lineOffset(mid) <= byte { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    func tokens(_ line: Int, into out: inout [HighlightSpan]) {
        let start = Int(tokenStarts[line]), end = Int(tokenStarts[line + 1])
        out.reserveCapacity(end - start)
        var cursor = 0
        for word in tokens[start..<end] {
            let offset = Int(word & 0x00ff_ffff)
            if word >> 24 != 0, let kind = HighlightToken.Kind(rawValue: UInt8(word >> 24)) {
                out.append(.init(utf8Range: cursor..<offset, token: .init(kind)))
            }
            cursor = offset
        }
    }
}
