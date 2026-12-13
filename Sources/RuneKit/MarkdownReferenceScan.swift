// Incremental reference-definition recognition. This scanner only decides
// whether an append can invalidate old inline links. The block parser remains
// authoritative for destinations, titles and reference resolution.
internal struct MarkdownListStack: Sendable, Equatable {
    private var entries = SIMD4<UInt16>.zero
    private var count = 0
    private var overflow: Bool { count >= 4 }

    mutating func push(quotes: UInt8, indent: UInt16) {
        guard !overflow else { return }
        guard count < 3, quotes <= 31, indent <= 2047 else { count = 4; return }
        entries[count] = (UInt16(quotes) << 11) | indent
        count += 1
    }

    private var top: (quotes: UInt8, indent: UInt16)? {
        guard count > 0 && !overflow else { return nil }
        let entry = entries[count - 1]
        return (UInt8(entry >> 11), entry & 2047)
    }

    mutating func pop(to quotes: UInt8, at col: UInt16) {
        if overflow {
            if quotes == 0 && col == 0 { count = 0 }
            return
        }
        while let current = top,
              current.quotes > quotes || (current.quotes == quotes && current.indent > col) {
            count -= 1
        }
    }

    func relative(quotes: UInt8, col: UInt16, indent: UInt8) -> UInt8 {
        guard !overflow else { return 0 }
        guard let active = activeIndent(at: quotes), col >= active else { return indent }
        return UInt8(clamping: col - active)
    }

    func activeIndent(at quotes: UInt8) -> UInt16? {
        guard let current = top, current.quotes == quotes else { return nil }
        return current.indent
    }
}

private extension FixedWidthInteger where Self: UnsignedInteger {
    @inline(__always) func advancing(_ amount: Self = 1) -> Self {
        let (next, overflow) = addingReportingOverflow(amount)
        return overflow ? .max : next
    }
}

internal struct MarkdownReferenceScan: Sendable {
    private struct Fence: Sendable {
        var kind: UInt8
        var length: UInt16
        var quotes: UInt8
    }

    private enum Continuation: Sendable {
        case label(UInt16, Bool, UInt8)
        case code(UInt16, UInt8)

        var quotes: UInt8 {
            switch self {
            case .label(_, _, let quotes), .code(_, let quotes): quotes
            }
        }

        func resume(consumed: UInt16 = 0) -> Mode {
            switch self {
            case let .label(count, content, q):
                let total = count.advancing(consumed)
                return total <= 999 ? .label(total, content || consumed != 0, q) : .body(q)
            case let .code(opener, q):
                return .code(opener, q)
            }
        }
    }

    private enum Mode: Sendable {
        case line(UInt16, UInt8, UInt8)                   // column, relative indentation, quotes
        case afterQuote(UInt16, UInt8)
        case digits(UInt8, UInt16, UInt8)
        case list(UInt16, UInt8, UInt16, UInt8)           // end of marker, spaces, column, quotes
        case fenceOpen(UInt8, UInt16, UInt8)
        case fenceInfo(Fence)
        case fenceLine(Fence, UInt8, UInt8, UInt16)
        case fenceQuote(Fence, UInt8, UInt16)
        case fenceClose(Fence, UInt16)
        case fenceTrail(Fence)
        case fenceBody(Fence)
        case label(UInt16, Bool, UInt8)
        case labelEscape(UInt16, UInt8)
        case continuation(Continuation, UInt8, UInt16, UInt8)
        case continuedFence(Continuation, UInt8, UInt16, UInt8)
        case labelFenceInfo(UInt16, UInt16, UInt8, UInt8)
        case contQuote(Continuation, UInt8, UInt16)
        case interrupt(Continuation, UInt8, UInt8, UInt8, UInt16)
        case ruleTrail(Continuation, UInt8, UInt8)
        case heading(Continuation, UInt8)
        case orderedOne(Continuation, UInt8, UInt16, Bool)
        case afterLabel(UInt8)
        case afterColon(UInt8, UInt8?, UInt8)
        case bare, angle, angleEscape, angleClosed, afterDestination
        case body(UInt8)
        case bodyEscape(UInt8)
        case codeOpen(UInt16, UInt8)
        case code(UInt16, UInt8)
        case codeClose(UInt16, UInt16, UInt8)
        case skip

        static var start: Self { .line(0, 0, 0) }
        static func fenceStart(_ spec: Fence) -> Self { .fenceLine(spec, 0, 0, 0) }
    }

    private enum Step {
        case next(Mode), replay(Mode), found(Mode)
    }

    private var mode = Mode.start
    private var lists = MarkdownListStack()
    private var afterCR = false

    var inFence: Bool {
        switch mode {
        case .fenceLine, .fenceQuote, .fenceClose, .fenceTrail, .fenceBody: true
        default: false
        }
    }

    struct Result: Equatable {
        var completed: Bool
        var candidate: Bool
        var mayDefine: Bool { completed || candidate }
    }

    /// Handles split UTF-8 scalars and split CRLFs without retaining the input.
    @discardableResult
    mutating func scan<B: Collection>(_ bytes: B) -> Result where B.Element == UInt8 {
        var found = false
        for raw in bytes {
            if afterCR {
                afterCR = false
                if raw == 10 { continue }
            }
            if raw != 10 && raw != 13 {
                switch mode {
                case .skip, .fenceBody: continue
                case .body where raw != 92 && raw != 96: continue
                case .code where raw != 96: continue
                default: break
                }
            }
            afterCR = raw == 13
            let b: UInt8 = afterCR ? 10 : raw
            while true {
                switch transition(b) {
                case let .replay(next): mode = next; continue
                case let .next(next): mode = next
                case let .found(next): mode = next; found = true
                }
                break
            }
        }
        let candidate: Bool = switch mode {
        case .bare, .angleClosed, .afterDestination: true
        default: false
        }
        return .init(completed: found, candidate: candidate)
    }

    private func width(_ col: UInt16, _ byte: UInt8) -> UInt16 {
        byte == 32 ? 1 : 4 - col % 4
    }

    private func isRule(_ ch: UInt8, _ count: UInt8) -> Bool {
        ch == 61 || ch == 45 || ((ch == 42 || ch == 95) && count >= 3)
    }

    private func isPunctuation(_ byte: UInt8) -> Bool {
        switch byte {
        case 33...47, 58...64, 91...96, 123...126: true
        default: false
        }
    }

    private mutating func transition(_ b: UInt8) -> Step {
        let ws = b == 32 || b == 9
        switch mode {
        case let .line(col, indent, quotes):
            if ws {
                let w = width(col, b)
                return .next(.line(col.advancing(w), indent.advancing(UInt8(w)), quotes))
            }
            if b == 10 { return .next(.start) }
            if b != 62 { lists.pop(to: quotes, at: col) }
            guard lists.relative(quotes: quotes, col: col, indent: indent) < 4 else { return .next(.skip) }
            let next = col.advancing()
            switch b {
            case 62: return .next(.afterQuote(next, quotes.advancing()))
            case 45, 42, 43: return .next(.list(next, 0, next, quotes))
            case 48...57: return .next(.digits(1, next, quotes))
            case 96, 126: return .next(.fenceOpen(b, 1, quotes))
            case 91: return .next(.label(0, false, quotes))
            case 35: return .next(.skip)
            case 92: return .next(.bodyEscape(quotes))
            default: return .next(.body(quotes))
            }

        case let .afterQuote(col, quotes):
            guard ws else { return .replay(.line(col, 0, quotes)) }
            let w = width(col, b)
            return .next(.line(col.advancing(w), UInt8(w - 1), quotes))

        case let .digits(n, col, quotes):
            if b >= 48 && b <= 57 && n < 9 { return .next(.digits(n + 1, col.advancing(), quotes)) }
            if b == 46 || b == 41 { return .next(.list(col.advancing(), 0, col.advancing(), quotes)) }
            return .replay(.body(quotes))

        case let .list(marker, spaces, col, quotes):
            if ws {
                let w = width(col, b)
                let total = spaces.advancing(UInt8(w))
                if total >= 5 {
                    lists.push(quotes: quotes, indent: marker.advancing())
                    return .next(.line(col.advancing(w), total - 1, quotes))
                }
                return .next(.list(marker, total, col.advancing(w), quotes))
            }
            if b == 10 {
                lists.push(quotes: quotes, indent: marker.advancing())
                return .next(.start)
            }
            guard spaces > 0 else { return .replay(.body(quotes)) }
            lists.push(quotes: quotes, indent: col)
            return .replay(.line(col, 0, quotes))

        case let .fenceOpen(kind, count, quotes):
            if b == kind { return .next(.fenceOpen(kind, count.advancing(), quotes)) }
            if count >= 3 { return .replay(.fenceInfo(.init(kind: kind, length: count, quotes: quotes))) }
            return .replay(kind == 96 ? .code(count, quotes) : .body(quotes))

        case .fenceInfo(let spec):
            if b == 10 { return .next(.fenceStart(spec)) }
            if b == 96 && spec.kind == 96 { return .next(.skip) }
            return .next(mode)

        case let .fenceLine(spec, seen, indent, col):
            if ws {
                let w = width(col, b)
                return .next(.fenceLine(spec, seen, indent.advancing(UInt8(w)), col.advancing(w)))
            }
            if b == 62 && seen < spec.quotes && indent < 4 { return .next(.fenceQuote(spec, seen + 1, col.advancing())) }
            if b == 10 {
                if seen < spec.quotes { lists.pop(to: seen, at: 0); return .next(.start) }
                return .next(.fenceStart(spec))
            }
            if seen < spec.quotes || (lists.activeIndent(at: seen).map { col < $0 } ?? false) {
                lists.pop(to: seen, at: col)
                return .replay(.line(col, indent, seen))
            }
            if b == spec.kind && lists.relative(quotes: seen, col: col, indent: indent) < 4 {
                return .next(.fenceClose(spec, 1))
            }
            return .next(.fenceBody(spec))

        case let .fenceQuote(spec, seen, col):
            guard ws else { return .replay(.fenceLine(spec, seen, 0, col)) }
            let w = width(col, b)
            return .next(.fenceLine(spec, seen, UInt8(w - 1), col.advancing(w)))

        case let .fenceClose(spec, count):
            if b == spec.kind { return .next(.fenceClose(spec, count.advancing())) }
            if count >= spec.length {
                if ws { return .next(.fenceTrail(spec)) }
                if b == 10 { return .next(.start) }
            }
            return .next(b == 10 ? .fenceStart(spec) : .fenceBody(spec))

        case let .fenceTrail(spec):
            if ws { return .next(mode) }
            return .next(b == 10 ? .start : .fenceBody(spec))

        case .fenceBody(let spec): return .next(b == 10 ? .fenceStart(spec) : mode)

        case let .label(chars, content, quotes):
            let next = chars.advancing(b & 0xc0 == 0x80 ? 0 : 1)
            if b == 92 { return .next(next <= 999 ? .labelEscape(next, quotes) : .bodyEscape(quotes)) }
            if b == 91 { return .next(.body(quotes)) }
            if b == 93 { return .next(content ? .afterLabel(quotes) : .body(quotes)) }
            if b == 10 {
                return .next(next <= 999 ? .continuation(.label(next, content, quotes), 0, 0, 0) : .start)
            }
            return .next(next <= 999 ? .label(next, content || !ws, quotes) : .body(quotes))

        case let .labelEscape(chars, quotes):
            if isPunctuation(b) { return .next(chars < 999 ? .label(chars + 1, true, quotes) : .body(quotes)) }
            return .replay(.label(chars, true, quotes))

        case let .continuation(ctx, seen, col, indent):
            if ws {
                let w = width(col, b)
                return .next(.continuation(ctx, seen, col.advancing(w), indent.advancing(UInt8(w))))
            }
            if b == 10 { return .next(.start) }
            if indent < 4 {
                switch b {
                case 96, 126: return .next(.continuedFence(ctx, b, 1, seen))
                case 62 where seen < ctx.quotes: return .next(.contQuote(ctx, seen + 1, col.advancing()))
                case 62: return .replay(.line(col, indent, seen))
                case 45, 42, 43, 61, 95: return .next(.interrupt(ctx, b, 1, seen, col.advancing()))
                case 35: return .next(.heading(ctx, 1))
                case 49: return .next(.orderedOne(ctx, seen, col.advancing(), false))
                default: break
                }
            }
            return .replay(ctx.resume())

        case let .continuedFence(ctx, kind, count, seen):
            if b == kind { return .next(.continuedFence(ctx, kind, count.advancing(), seen)) }
            switch ctx {
            case let .label(chars, _, q):
                if count >= 3 && kind == 96 {
                    return .replay(.labelFenceInfo(count, chars.advancing(count), q, seen))
                }
            case let .code(opener, q):
                if kind == 96 && count < 3 && count == opener { return .replay(.body(q)) }
            }
            if count >= 3 { return .replay(.fenceInfo(.init(kind: kind, length: count, quotes: seen))) }
            return .replay(ctx.resume(consumed: count))

        case let .labelFenceInfo(length, chars, quotes, seen):
            if b == 10 { return .next(.fenceStart(.init(kind: 96, length: length, quotes: seen))) }
            let next = chars.advancing(b & 0xc0 == 0x80 ? 0 : 1)
            if b == 96 { return .next(next <= 999 ? .label(next, true, quotes) : .body(quotes)) }
            return .next(.labelFenceInfo(length, next, quotes, seen))

        case let .contQuote(ctx, seen, col):
            guard ws else { return .replay(.continuation(ctx, seen, col, 0)) }
            let w = width(col, b)
            return .next(.continuation(ctx, seen, col.advancing(w), UInt8(w - 1)))

        case let .interrupt(ctx, ch, count, seen, col):
            if b == ch { return .next(.interrupt(ctx, ch, count.advancing(), seen, col.advancing())) }
            if ws && count == 1 && (ch == 45 || ch == 42 || ch == 43) {
                return .replay(.list(col, 0, col, seen))
            }
            if ws { return .next(.ruleTrail(ctx, ch, count)) }
            if b == 10 && isRule(ch, count) { return .next(.start) }
            return .replay(ctx.resume(consumed: UInt16(count)))

        case let .ruleTrail(ctx, ch, count):
            if ws { return .next(mode) }
            if b == ch && (ch == 45 || ch == 42 || ch == 95) {
                return .next(.ruleTrail(ctx, ch, count.advancing()))
            }
            if b == 10 && isRule(ch, count) { return .next(.start) }
            return .replay(ctx.resume(consumed: UInt16(count)))

        case let .heading(ctx, count):
            if b == 35 && count < 6 { return .next(.heading(ctx, count + 1)) }
            if ws { return .next(.skip) }
            if b == 10 { return .next(.start) }
            return .replay(ctx.resume(consumed: UInt16(count)))

        case let .orderedOne(ctx, seen, col, delim):
            if !delim && (b == 46 || b == 41) { return .next(.orderedOne(ctx, seen, col.advancing(), true)) }
            if delim && ws { return .replay(.list(col, 0, col, seen)) }
            return .replay(ctx.resume(consumed: delim ? 2 : 1))

        case .afterLabel(let quotes):
            return b == 58 ? .next(.afterColon(quotes, nil, 0)) : .replay(.body(quotes))

        case let .afterColon(quotes, indent, seen):
            if ws { return .next(.afterColon(quotes, indent?.advancing(b == 9 ? 4 : 1), seen)) }
            if b == 10 { return .next(indent == nil ? .afterColon(quotes, 0, 0) : .start) }
            if b == 62, let indent, indent < 4 {
                if seen < quotes { return .next(.afterColon(quotes, 0, seen + 1)) }
                return .replay(.line(UInt16(indent), indent, seen))
            }
            if b == 60 { return .next(.angle) }
            return .next(b <= 32 || b == 127 ? .body(quotes) : .bare)

        case .bare:
            if b == 10 { return .found(.start) }
            if ws { return .next(.afterDestination) }
            return .next(b < 32 || b == 127 ? .body(0) : .bare)

        case .angle:
            switch b {
            case 10: return .next(.start)
            case 60: return .next(.body(0))
            case 92: return .next(.angleEscape)
            case 62: return .next(.angleClosed)
            default: return .next(mode)
            }

        case .angleEscape: return .next(b == 10 ? .start : .angle)
        case .angleClosed:
            if b == 10 { return .found(.start) }
            return ws ? .next(.afterDestination) : .replay(.body(0))
        case .afterDestination:
            if ws { return .next(mode) }
            if b == 10 { return .found(.start) }
            if b == 34 || b == 39 || b == 40 { return .found(.body(0)) }
            return .replay(.body(0))

        case .body(let quotes):
            if b == 10 { return .next(.start) }
            if b == 92 { return .next(.bodyEscape(quotes)) }
            if b == 96 { return .next(.codeOpen(1, quotes)) }
            return .next(mode)

        case .bodyEscape(let quotes): return .next(b == 10 ? .start : .body(quotes))

        case let .codeOpen(ticks, q):
            if b == 96 { return .next(.codeOpen(ticks.advancing(), q)) }
            return .next(b == 10 ? .continuation(.code(ticks, q), 0, 0, 0) : .code(ticks, q))

        case let .code(opener, q):
            if b == 96 { return .next(.codeClose(opener, 1, q)) }
            return .next(b == 10 ? .continuation(.code(opener, q), 0, 0, 0) : mode)

        case let .codeClose(opener, run, q):
            if b == 96 { return .next(.codeClose(opener, run.advancing(), q)) }
            return .replay(run == opener ? .body(q) : .code(opener, q))

        case .skip: return .next(b == 10 ? .start : mode)
        }
    }
}
