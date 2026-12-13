import Rune
import RuneMotion

internal enum MarkdownRevealCaret: Sendable {
    case vector(Live<SIMD4<Float>>)
    case rect(Live<MotionRect>)

    func attach<State>(to node: El<State>) -> El<State> {
        switch self {
        case let .vector(output): node.revealCaretInto(output)
        case let .rect(output): node.revealCaretInto(output)
        }
    }
}

extension Markdown {
    /// The last source-mapped paragraph is complete after a blank line. In a quote,
    /// an otherwise empty line of quote markers also ends the current paragraph.
    static func tailParagraphClosed(_ source: String, map: MarkdownSpanMap?, quoted: Bool) -> Bool {
        guard let end = map?.segments.lazy.map({ $0.src.upperBound }).max(), end >= 0 else { return false }
        let bytes = source.utf8
        guard let i = bytes.index(bytes.startIndex, offsetBy: end, limitedBy: bytes.endIndex),
              i < bytes.endIndex, bytes[i] & 0xc0 != 0x80,
              let newline = bytes[i...].firstIndex(of: 10) else { return false }
        var start = bytes.index(after: newline)
        while let next = bytes[start...].firstIndex(of: 10) {
            var content = bytes[start..<next]
            while content.last == 13 { content.removeLast() }
            if content.allSatisfy({ $0 == 32 || $0 == 9 || (quoted && $0 == 62) }) { return true }
            start = bytes.index(after: next)
        }
        return false
    }

    /// Preserve inline code with its padding and contiguous link labels as units.
    static func justifiedAtoms(_ content: MarkdownInline) -> [Range<Int>] {
        let runs = content.spans.filter { $0.style == .code || $0.style == .codePad || $0.style == .link }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var result: [Range<Int>] = []
        for run in runs where run.start < run.end {
            if let last = result.last, run.start <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, run.end)
            } else {
                result.append(run.start..<run.end)
            }
        }
        return result
    }
}

public extension MarkdownView {
    func justify(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.config = config.justify(enabled)
        return copy
    }
    func revealLines(_ count: Float?) -> Self {
        var copy = self
        copy.config = config.revealLines(count)
        return copy
    }
    func revealUnit(_ unit: RevealUnit) -> Self {
        var copy = self
        copy.config = config.revealUnit(unit)
        return copy
    }
    func revealGraphemes(_ fade: Float) -> Self {
        var copy = self
        copy.config = config.revealGraphemes(fade)
        return copy
    }
    func revealCaretInto(_ output: Live<SIMD4<Float>>) -> Self {
        var copy = self
        copy.config = config.revealCaretInto(output)
        return copy
    }
    func revealCaretInto(_ output: Live<MotionRect>) -> Self {
        var copy = self
        copy.config = config.revealCaretInto(output)
        return copy
    }
}
