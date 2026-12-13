/// Builds a label without copying a shared or static UTF-8 value.
@_disfavoredOverload
public func text<State>(_ content: TextStr) -> El<State> {
    var node = El<State>(direction: .row)
    node.role = .text
    node.textContent = content
    return node
}

public func text<State>(_ content: SharedText) -> El<State> {
    text(TextStr.fromShared(content))
}

public func textStatic<State>(_ content: StaticString) -> El<State> {
    text(TextStr.fromStatic(content))
}

/// Preserve the producer's slice for flat spans, or normalize overlapping
/// entries with the same precedence and geometry as a regular rich label.
public func richShared<State>(_ content: TextStr, _ spans: [RichSpan]) -> El<State> {
    text(content).spansShared(spans).wrap()
}

public func richShared<State>(_ content: SharedText, _ spans: [RichSpan]) -> El<State> {
    richShared(TextStr.fromShared(content), spans)
}

public func richShared<State>(_ content: String, _ spans: [RichSpan]) -> El<State> {
    richShared(TextStr.native(content), spans)
}
