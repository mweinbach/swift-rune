/// Per-source-line offsets measured from the inline start. A negative value
/// extends into the gutter. RTL paragraphs mirror these offsets.
public struct LineLayout: Sendable, Hashable {
    public var firstLineX: Float
    public var wrapX: Float
    public var nowrap: Bool

    public init(firstLineX: Float = 0, wrapX: Float = 0, nowrap: Bool = false) {
        self.firstLineX = firstLineX
        self.wrapX = wrapX
        self.nowrap = nowrap
    }

    public func normalized() -> Self {
        Self(
            firstLineX: firstLineX.isFinite && firstLineX != 0 ? firstLineX : 0,
            wrapX: wrapX.isFinite && wrapX != 0 ? wrapX : 0,
            nowrap: nowrap
        )
    }

    public var isDefault: Bool { normalized() == Self() }
    public var hasNegativeOffset: Bool {
        (firstLineX.isFinite && firstLineX < 0) || (wrapX.isFinite && wrapX < 0)
    }
    public var hashBits: (UInt32, UInt32, Bool) {
        let clean = normalized()
        return (clean.firstLineX.bitPattern, clean.wrapX.bitPattern, clean.nowrap)
    }
}

/// Trailing defaults carry no information and share the empty cache key.
public func trimLineLayouts(_ layouts: [LineLayout]) -> ArraySlice<LineLayout> {
    var end = layouts.endIndex
    while end > 0, layouts[end - 1].isDefault { end -= 1 }
    return layouts[..<end]
}

extension TextStyle {
    /// Source lines are delimited by LF. Missing entries use the default geometry.
    public var lineLayouts: [LineLayout] {
        get { _ext.value.lineLayouts }
        set {
            let trimmed = trimLineLayouts(newValue)
            if trimmed.isEmpty, _ext.value.lineLayouts.isEmpty { return }
            _ext.modify { $0.lineLayouts = trimmed.map { $0.normalized() } }
        }
    }

    public func lineLayouts(_ layouts: [LineLayout]) -> Self {
        var copy = self
        copy.lineLayouts = layouts
        return copy
    }

    @inline(__always)
    internal func layoutOfLine(_ index: Int) -> LineLayout {
        let entries = lineLayouts
        return entries.indices.contains(index) ? entries[index] : LineLayout()
    }

    internal mutating func restrictLineLayout(to paragraph: Int) {
        if paragraph != 0 { textIndent = 0 }
        if !lineLayouts.isEmpty { lineLayouts = [layoutOfLine(paragraph)] }
    }

    internal var hasNowrapLine: Bool { lineLayouts.contains { $0.nowrap } }
    internal var hasOutdent: Bool {
        textIndent < 0 || lineLayouts.contains { $0.hasNegativeOffset }
    }

    /// The first-line indent on the entire text and per-line offsets round
    /// independently to device pixels. Clamp after scaling to handle overflow.
    internal func lineIndentPx(_ index: Int, continuation: Bool, scale: Float) -> Float {
        func px(_ points: Float) -> Float {
            guard points.isFinite, points != 0 else { return 0 }
            return min(1e7, max(-1e7, points * scale)).rounded()
        }
        let ll = layoutOfLine(index)
        if continuation { return px(ll.wrapX) }
        return px(ll.firstLineX) + (index == 0 ? px(textIndent) : 0)
    }
}
