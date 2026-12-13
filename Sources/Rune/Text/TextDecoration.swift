/// Placement of a line relative to the font's metrics.
public enum DecorationLine: Hashable, Sendable {
    case underline, strikethrough, overline
}

public enum DecorationStyle: Hashable, Sendable {
    case solid, double, dotted, dashed, wavy
}

/// Paint-only decoration over a UTF-8 byte range. Several lines may cover the same text.
public struct TextDecoration: Hashable, Sendable {
    public private(set) var range: Range<Int>
    public private(set) var line: DecorationLine
    public private(set) var style: DecorationStyle = .solid
    public private(set) var color: Color?
    public private(set) var thickness: Float?
    public private(set) var offset: Float?
    public var start: Int { range.lowerBound }
    public var end: Int { range.upperBound }

    private static func checkedRange(_ bytes: Range<Int>) -> Range<Int> {
        bytes.clamped(to: 0..<Int(clamping: UInt32.max))
    }

    public init(_ range: Range<Int>, line: DecorationLine = .underline) {
        self.range = Self.checkedRange(range)
        self.line = line
    }

    public func decorationLine() -> DecorationLine { line }
    public func decorationStyle() -> DecorationStyle { style }
    public func decorationColor() -> Color? { color }
    public func decorationThickness() -> Float? { thickness }
    public func decorationOffset() -> Float? { offset }

    public static func underline(_ range: Range<Int>) -> Self { Self(range) }
    public static func overline(_ range: Range<Int>) -> Self { Self(range, line: .overline) }
    public static func strikethrough(_ range: Range<Int>) -> Self { Self(range, line: .strikethrough) }

    public func withRange(_ range: Range<Int>) -> Self {
        var copy = self
        copy.range = Self.checkedRange(range)
        return copy
    }

    public func line(_ line: DecorationLine) -> Self {
        var copy = self
        copy.line = line
        return copy
    }

    public func style(_ style: DecorationStyle) -> Self {
        var copy = self
        copy.style = style
        return copy
    }

    public func solid() -> Self { style(.solid) }
    public func double() -> Self { style(.double) }
    public func dotted() -> Self { style(.dotted) }
    public func dashed() -> Self { style(.dashed) }
    public func wavy() -> Self { style(.wavy) }

    public func color(_ color: Color) -> Self {
        var copy = self
        copy.color = color
        return copy
    }

    public func thickness(_ points: Float) -> Self {
        var copy = self
        copy.thickness = points.isFinite && points > 0 ? points : nil
        return copy
    }

    /// Positive offsets move the line down from the font's preferred location.
    public func offset(_ points: Float) -> Self {
        var copy = self
        copy.offset = points.isFinite ? points : nil
        return copy
    }
}

extension El {
    public var textDecorations: [TextDecoration] { _cold?.textDecorations ?? [] }

    public func textDecoration(_ decoration: TextDecoration) -> Self {
        guard !decoration.range.isEmpty else { return self }
        return textDecorations([decoration])
    }

    public func textDecorations(_ decorations: [TextDecoration]) -> Self {
        guard hasEditLens || plainText != nil, decorations.contains(where: { !$0.range.isEmpty }) else { return self }
        var copy = self
        copy.ensureCold().textDecorations.append(contentsOf: decorations.lazy.filter { !$0.range.isEmpty })
        return copy
    }

    var hasFieldTextDecorations: Bool {
        !textDecorations.isEmpty || !elStrikes.isEmpty
    }

    /// The field passes its display transforms along with its active preedit.
    /// Labels paint single strikes separately in their original paint order.
    func displayTextDecorations(_ edit: TextEdit?) -> [TextDecoration] {
        guard !isSecure else { return [] }
        guard let edit else { return textDecorations }
        guard !edit.isSecure, hasFieldTextDecorations else { return [] }
        let strikes = elStrikes
        let map = edit.displayMapCow()
        var projected: [TextDecoration] = []
        projected.reserveCapacity(strikes.count + textDecorations.count)
        func append(_ line: TextDecoration) {
            edit.forEachDisplayRange(in: map, line.start, line.end) {
                projected.append(line.withRange($0..<$1))
            }
        }
        for strike in strikes {
            let line = TextDecoration.strikethrough(strike.byteRange)
            append(strike.color.map(line.color) ?? line)
        }
        for line in textDecorations { append(line) }
        return projected
    }
}
