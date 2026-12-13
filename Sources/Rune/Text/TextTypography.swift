import Foundation

/// How paragraph and inline text boxes determine the line's height and baseline.
public enum LineHeightMode: UInt8, Codable, Sendable, Hashable {
    /// Resized runs receive the paragraph's line-height-to-font-size ratio.
    case relative
    /// Keep the authored line height across all sizes on one baseline.
    case absolute
    /// Use each run's own ascent, descent and leading.
    case fontMetrics
    /// Keep the authored line height and align each run's box to the line top.
    case topAligned
}

public let defaultMonoTabColumns = 4

public extension TextStyle {
    var lineHeightMode: LineHeightMode {
        get { _ext.value.lineHeightMode }
        set { _ext.modify { $0.lineHeightMode = newValue } }
    }

    /// A tab advances to the next multiple of this positive column count.
    /// Clamp Swift integer inputs to the upstream nonzero byte range.
    var monoTabColumns: Int {
        get { _ext.value.monoTabColumns }
        set { _ext.modify { $0.monoTabColumns = min(255, max(1, newValue)) } }
    }

    /// Nil inherits the global pretty wrapping preference.
    var pretty: Bool? {
        get { _ext.value.pretty }
        set { _ext.modify { $0.pretty = newValue } }
    }

    func lineHeightMode(_ mode: LineHeightMode) -> Self {
        var copy = self
        copy.lineHeightMode = mode
        return copy
    }

    func monoTabColumns(_ columns: Int) -> Self {
        var copy = self
        copy.monoTabColumns = columns
        return copy
    }

    func pretty(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.pretty = enabled
        return copy
    }
}

public extension El {
    @discardableResult
    mutating func setFont(_ style: TextStyle) -> Self { self = font(style); return self }

    @discardableResult
    mutating func setColor(_ value: Color) -> Self { self = color(value); return self }

    func align(_ alignment: Align) -> Self {
        var copy = self
        return copy.setAlign(alignment)
    }

    @discardableResult
    mutating func setAlign(_ alignment: Align) -> Self {
        switch alignment {
        case .start: textStyle.align = .leading
        case .center: textStyle.align = .center
        case .end: textStyle.align = .trailing
        }
        return self
    }

    func wrap() -> Self { wrap(.wrap) }

    @discardableResult
    mutating func setWrap(_ mode: TextWrap = .wrap) -> Self { textStyle.wrap = mode; return self }

    @discardableResult
    mutating func setMonoTabColumns(_ columns: Int) -> Self { textStyle.monoTabColumns = columns; return self }

    @discardableResult
    mutating func setLineHeightMode(_ mode: LineHeightMode) -> Self { textStyle.lineHeightMode = mode; return self }

    func monoTabColumns(_ columns: Int) -> Self {
        var copy = self
        copy.textStyle.monoTabColumns = columns
        return copy
    }

    func lineHeightMode(_ mode: LineHeightMode) -> Self {
        var copy = self
        copy.textStyle.lineHeightMode = mode
        return copy
    }

    func pretty(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.textStyle.pretty = enabled
        return copy
    }

    func spanBaselineOffset(_ range: Range<Int>, _ points: Float) -> Self {
        spanStyle(SpanStyle(range).baselineOffset(points))
    }

    func spanBaselineOffsets(_ offsets: [(Range<Int>, Float)]) -> Self {
        spanStyles(offsets.map { SpanStyle($0.0).baselineOffset($0.1) })
    }

    func spanLineHeightMode(_ range: Range<Int>, _ mode: LineHeightMode) -> Self {
        spanStyle(SpanStyle(range).lineHeightMode(mode))
    }

    func spanLetterSpacing(_ range: Range<Int>, _ points: Float) -> Self {
        spanStyle(SpanStyle(range).letterSpacing(points))
    }
}
