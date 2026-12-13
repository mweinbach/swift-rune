/// Tooltip attached to an authored UTF-8 byte range in static text.
/// Ranges do not participate in click handling, cursor selection or focus.
public struct TextHelp: Hashable, Sendable {
    public private(set) var range: Range<Int>
    public let text: String
    public private(set) var preferredSide: Side?
    public private(set) var hoverDelay: Double?

    public init(_ range: Range<Int>, _ text: String) {
        self.range = range
        self.text = text
    }

    public init(range: Range<Int>, text: String) { self.init(range, text) }

    public func withRange(_ range: Range<Int>) -> Self {
        var copy = self
        copy.range = range
        return copy
    }

    public func side(_ side: Side) -> Self {
        var copy = self
        copy.preferredSide = side
        return copy
    }

    public func delay(_ seconds: Double) -> Self {
        var copy = self
        copy.hoverDelay = seconds.isFinite ? max(0, seconds) : 0
        return copy
    }
}

struct DescendantHelp {
    let target: String
    let title: String
    let hasDetail: Bool
}

extension El {
    var textHelpRanges: [TextHelp] {
        get { runtimeExtra("textHelpRanges") as? [TextHelp] ?? [] }
        set { ensureCold().runtimeExtras["textHelpRanges"] = newValue.isEmpty ? nil : newValue }
    }

    var descendantHelp: DescendantHelp? { runtimeExtra("descendantHelp") as? DescendantHelp }

    public func textHelp(_ range: Range<Int>, _ text: String) -> Self {
        textHelps([TextHelp(range, text)])
    }

    public func textHelps(_ helps: some Sequence<TextHelp>) -> Self {
        guard !isSecure, !hasEditLens, liveText == nil else { return self }
        let source = _cold?.positionedTextPayload?.text ?? plainText ?? richSpans?.map(\.text).joined() ?? ""
        let length = source.utf8.count
        guard length > 0 else { return self }
        var entries = textHelpRanges
        let startCount = entries.count
        for help in helps where !help.text.isEmpty {
            let a = min(length, max(0, help.range.lowerBound))
            let b = min(length, max(0, help.range.upperBound))
            guard a < b, DisplayTransforms.floorCharBoundary(source, a) == a,
                  DisplayTransforms.floorCharBoundary(source, b) == b else { continue }
            entries.append(help.withRange(a..<b))
        }
        guard entries.count > startCount else { return self }
        var copy = self
        copy.textHelpRanges = entries
        return copy
    }

    /// Retain the detail when the named subtree fits. Its title is needed
    /// only while its foremost label is cut by truncation or clamping.
    public func helpWhenDescendantTruncated(_ target: String, _ title: String, _ detail: String? = nil) -> Self {
        let detail = detail.flatMap { $0.isEmpty ? nil : $0 }
        guard !target.isEmpty, !title.isEmpty else { return detail.map(help) ?? self }
        var copy = help(title)
        if let detail { copy = copy.helpRow(detail) }
        copy.isHelpWhenTruncated = true
        copy.ensureCold().runtimeExtras["descendantHelp"] = DescendantHelp(target: target, title: title, hasDetail: detail != nil)
        return copy
    }

    public func helpWhenDescendantTruncated(_ target: String, title: String, detail: String? = nil) -> Self {
        helpWhenDescendantTruncated(target, title, detail)
    }
}
