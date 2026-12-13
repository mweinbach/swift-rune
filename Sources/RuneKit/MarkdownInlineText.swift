import Foundation
import Rune

/// The rendered block whose UTF-8 text is passed to `Markdown.onInlineText`.
public enum InlineBlockKind: Hashable, Sendable {
    case paragraph, heading(Int), tableHeader, tableCell
}

public struct InlineTextCtx: Sendable {
    public let kind: InlineBlockKind
    public let font: TextStyle
    public let color: Color
    public let style: MarkdownStyle
    public let text: String
    public let spans: [MarkdownStyleSpan]
    public let links: [MarkdownLinkSpan]
    public let listDepth: Int
    public let inQuote: Bool
    public let streaming: Bool
    public let selectable: Bool
    internal var imageRanges: [Range<Int>] = []

    public var inList: Bool { listDepth > 0 }
    public var headingLevel: Int? {
        if case .heading(let level) = kind { return level }
        return nil
    }

    private var excluded: [Range<Int>] {
        var ranges = imageRanges
        for span in spans where span.start < span.end {
            switch span.style {
            case .code, .codePad, .link, .math: ranges.append(span.start..<span.end)
            case .strong, .em, .strike: break
            }
        }
        for link in links where link.start < link.end { ranges.append(link.start..<link.end) }
        return ranges
    }

    /// Plain runs exclude code, links, images and math. Emphasis does not split a run.
    public func plainRuns() -> [Range<Int>] {
        var start = 0
        let length = text.utf8.count
        var result: [Range<Int>] = []
        for range in excluded.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let end = min(length, range.lowerBound)
            if start < end { result.append(start..<end) }
            start = max(start, range.upperBound)
        }
        if start < length { result.append(start..<length) }
        return result
    }

    public func isPlain(_ range: Range<Int>) -> Bool {
        guard isBoundary(range.lowerBound), isBoundary(range.upperBound) else { return false }
        return !excluded.contains { $0.lowerBound < range.upperBound && range.lowerBound < $0.upperBound }
    }

    fileprivate func isBoundary(_ byte: Int) -> Bool {
        let bytes = text.utf8
        guard byte >= 0, byte <= bytes.count else { return false }
        return byte == bytes.count || bytes[bytes.index(bytes.startIndex, offsetBy: byte)] & 0xc0 != 0x80
    }
}

public enum InlineBoxPlacement: Equatable, Sendable {
    case at(Int), replace(Range<Int>)

    var anchor: Int {
        switch self {
        case .at(let offset): offset
        case .replace(let range): range.lowerBound
        }
    }
}

public struct InlineBoxItem<State> {
    public let placement: InlineBoxPlacement
    public let slot: InlineBox
    public let child: El<State>
    public private(set) var copiesReplaced = true
    public private(set) var excludesReplacedFromA11y = false

    public static func at(_ offset: Int, slot: InlineBox, child: El<State>) -> Self {
        Self(placement: .at(offset), slot: slot, child: child)
    }

    public static func replace(_ range: Range<Int>, slot: InlineBox, child: El<State>) -> Self {
        Self(placement: .replace(range), slot: slot, child: child)
    }

    public func copyReplaced(_ copy: Bool) -> Self {
        var c = self; c.copiesReplaced = copy; return c
    }

    public func a11yExcludeReplaced(_ exclude: Bool) -> Self {
        var c = self; c.excludesReplacedFromA11y = exclude; return c
    }
}

/// Inline offsets refer to the rendered block's UTF-8 bytes, including Markdown's code padding.
public struct InlineDecorations<State> {
    public var spans: [RichSpan]
    public var highlights: [TextHighlight]
    public var boxes: [InlineBoxItem<State>]

    public init(spans: [RichSpan] = [], highlights: [TextHighlight] = [], boxes: [InlineBoxItem<State>] = []) {
        self.spans = spans
        self.highlights = highlights
        self.boxes = boxes
    }

    public var isEmpty: Bool { spans.isEmpty && highlights.isEmpty && boxes.isEmpty }

    public func withSpans<S: Sequence>(_ items: S) -> Self where S.Element == RichSpan {
        var result = self
        result.spans.append(contentsOf: items)
        return result
    }
    public func withHighlights<S: Sequence>(_ items: S) -> Self where S.Element == TextHighlight {
        var result = self
        result.highlights.append(contentsOf: items)
        return result
    }

    public mutating func pushSpan(_ span: RichSpan) { spans.append(span) }
    public mutating func pushHighlight(_ highlight: TextHighlight) { highlights.append(highlight) }
    public mutating func pushInlineBox(_ box: InlineBoxItem<State>) { boxes.append(box) }
    public mutating func pushBoxAt(_ offset: Int, slot: InlineBox, child: El<State>) {
        pushInlineBox(.at(offset, slot: slot, child: child))
    }
    public mutating func pushBoxReplacing(_ range: Range<Int>, slot: InlineBox, child: El<State>) {
        pushInlineBox(.replace(range, slot: slot, child: child))
    }

    public func withSpan(_ span: RichSpan) -> Self {
        var c = self; c.spans.append(span); return c
    }
    public func withHighlight(_ highlight: TextHighlight) -> Self {
        var c = self; c.highlights.append(highlight); return c
    }
    public func withInlineBox(_ box: InlineBoxItem<State>) -> Self {
        var c = self; c.boxes.append(box); return c
    }
    public func withBoxAt(_ offset: Int, slot: InlineBox, child: El<State>) -> Self {
        withInlineBox(.at(offset, slot: slot, child: child))
    }
    public func withBoxReplacing(_ range: Range<Int>, slot: InlineBox, child: El<State>) -> Self {
        withInlineBox(.replace(range, slot: slot, child: child))
    }

    /// Stable ordering gives the earliest non-overlapping replacement precedence.
    func validated(in ctx: InlineTextCtx, reserved: [Range<Int>] = []) -> Self? {
        func valid(_ r: Range<Int>) -> Bool {
            !r.isEmpty && ctx.isBoundary(r.lowerBound) && ctx.isBoundary(r.upperBound)
        }
        var output = Self(spans: spans.filter { valid($0.byteRange) }, highlights: highlights.filter { valid($0.byteRange) })
        var lastEnd = 0
        var lastStart = 0
        // At a shared byte offset reserve the replacement before insertions.
        // Swift's stable sort retains the declaration order within each group.
        for box in boxes.sorted(by: { a, b in
            if a.placement.anchor != b.placement.anchor { return a.placement.anchor < b.placement.anchor }
            if case .replace = a.placement, case .at = b.placement { return true }
            return false
        }) {
            guard box.slot.width.isFinite, box.slot.height.isFinite else { continue }
            switch box.placement {
            case .at(let offset):
                guard ctx.isBoundary(offset), offset == lastStart || offset >= lastEnd,
                      !reserved.contains(where: { $0.lowerBound < offset && offset < $0.upperBound }) else { continue }
            case .replace(let r):
                guard valid(r), r.lowerBound >= lastEnd, !reserved.contains(where: { $0.overlaps(r) }) else { continue }
                lastStart = r.lowerBound
                lastEnd = r.upperBound
            }
            output.boxes.append(box)
        }
        return output.isEmpty ? nil : output
    }

    func styled(_ base: [TextSpan], in text: String, font: TextStyle) -> [TextSpan] {
        guard !spans.isEmpty else { return base }
        var offset = 0
        let authored = base.map { run -> RichSpan in
            let end = offset + run.text.utf8.count
            var span = RichSpan(offset..<end)
            offset = end
            span.color = run.color
            span.background = run.background
            span.pad = run.pad
            span.weight = run.weight
            span.size = run.size
            span.italic = run.italic
            span.monospace = run.monospace
            span.underline = run.underline
            span.underlineColor = run.underlineColor
            span.strikethrough = run.strikethrough
            span.overline = run.overline
            span.fontFamily = run.fontFamily
            span.fontFeatures = run.fontFeatures
            return span
        }
        return RichSpanFlattener.flatten(authored + spans, in: text, base: font)
    }

    func applying(to element: El<State>, text: String, selectable: Bool) -> El<State> {
        var result = element
        if !highlights.isEmpty { result.textHighlights = (result.textHighlights ?? []) + highlights }
        var excluded: [Range<Int>] = []
        for box in boxes {
            result = result.inline(at: box.placement.anchor, slot: box.slot, child: box.child)
            if case let .replace(range) = box.placement {
                // Keep an atomic mapping for Find, clipboard and selection in authored bytes.
                result = result.replaceRange(range, "\u{2060}")
                if !box.copiesReplaced && selectable { result = result.uncopied(range) }
                if box.excludesReplacedFromA11y { excluded.append(range) }
            }
        }
        if !excluded.isEmpty {
            var bytes = Array(text.utf8)
            for range in excluded.reversed() { bytes.removeSubrange(range) }
            result = result.label(String(decoding: bytes, as: UTF8.self))
        }
        return result
    }

    func widths(_ measured: (Float, Float), spans: [TextSpan], font: TextStyle) -> (Float, Float) {
        var maxWidth = measured.1
        var widest: Float = 0
        var reader = MarkdownSpanReader(spans)
        for box in boxes {
            widest = max(widest, box.slot.width)
            maxWidth += box.slot.width
            guard case .replace(let range) = box.placement else { continue }
            let slice = reader.slice(range)
            maxWidth -= TextMeasure.measure(slice.map(\.text).joined(), spans: slice, style: font).x
        }
        return (max(widest, min(measured.0, maxWidth)), max(widest, maxWidth))
    }
}

/// Extract styled slices in source order while visiting settled runs once.
internal struct MarkdownSpanReader {
    private var index = 0
    private var start = 0
    private let spans: [TextSpan]

    init(_ spans: [TextSpan]) { self.spans = spans }

    mutating func slice(_ range: Range<Int>) -> [TextSpan] {
        var label: [TextSpan] = []
        while index < spans.count && start < range.upperBound {
            var item = spans[index]
            let end = start + item.text.utf8.count
            if end > range.lowerBound {
                let lower = max(start, range.lowerBound) - start
                let upper = min(end, range.upperBound) - start
                if lower > 0 || end > range.upperBound {
                    item.text = String(decoding: item.text.utf8.prefix(upper).dropFirst(lower), as: UTF8.self)
                }
                label.append(item)
            }
            if end > range.upperBound { break }
            index += 1
            start = end
        }
        return label
    }
}

public typealias InlineTextHandler<State> = @Sendable (InlineTextCtx, String) -> InlineDecorations<State>


/// A Swift function with no captured context. The explicitly labelled overload
/// allows the renderer to reuse settled blocks without a user-supplied key.
public typealias PureInlineTextHandler<State> = @convention(thin) @Sendable (InlineTextCtx, String) -> InlineDecorations<State>

extension Markdown {
    public func onInlineText<State>(
        _ handler: @escaping InlineTextHandler<State>,
        file: String = #fileID, line: Int = #line, column: Int = #column
    ) -> MarkdownView<State> {
        view(for: State.self).onInlineText(handler, file: file, line: line, column: column)
    }

    @_disfavoredOverload
    public func onInlineText<State>(pure handler: @escaping PureInlineTextHandler<State>) -> MarkdownView<State> {
        view(for: State.self).onInlineText(pure: handler)
    }
}

extension MarkdownView {
    /// Capturing closures opt in to memoization via `onInlineTextKey`. A call-site
    /// identity keeps unrelated hooks with equal dependency values distinct.
    public func onInlineText(
        _ handler: @escaping InlineTextHandler<State>,
        file: String = #fileID, line: Int = #line, column: Int = #column
    ) -> Self {
        var identity = Hasher()
        identity.combine(file)
        identity.combine(line)
        identity.combine(column)
        var c = self
        c.inlineTextID = UInt64(truncatingIfNeeded: identity.finalize())
        c.pureInlineText = false
        c.inlineTextHandler = handler
        return c
    }

    /// Memoize a noncapturing Swift function by its process-local identity.
    @_disfavoredOverload
    public func onInlineText(pure handler: @escaping PureInlineTextHandler<State>) -> Self {
        var identity = Hasher()
        withUnsafeBytes(of: handler) { identity.combine(bytes: $0) }
        var c = self
        c.inlineTextID = UInt64(truncatingIfNeeded: identity.finalize())
        c.pureInlineText = true
        c.inlineTextHandler = { context, text in handler(context, text) }
        return c
    }

    /// Include every value captured by the hook to opt into settled-block and table-width caching.
    public func onInlineTextKey<K: Hashable>(_ key: K) -> Self {
        var c = self
        c.config = config.onInlineTextKey(key)
        return c
    }
}
