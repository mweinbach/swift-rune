import RuneMotion

public extension TextHighlight {
    static let defaultCaretWidth: Float = 2
    static let minCaretWidth: Float = 0.5
    static let maxCaretWidth: Float = 64
    static let maxCaretInset: Float = 1024

    /// An insertion bar for a remote cursor or other passive marker. It
    /// paints over the glyphs and has no effect on shaping or local focus.
    static func caret(_ at: Int, _ color: Color) -> Self {
        let byte = max(0, at)
        return TextHighlight(byte..<byte, bg: color, pad: 0, radius: 0, vpad: 0)
            .caretWidth(defaultCaretWidth)
    }

    static func caret(_ at: Int, color: Color) -> Self { caret(at, color) }

    var isCaret: Bool { byteRange.isEmpty && authoredRange.isEmpty && caretWidth > 0 }
    var caretAffinity: TextAffinity { caretUpstream ? .upstream : .downstream }

    func caretWidth(_ points: Float) -> Self {
        var copy = self
        copy.caretWidth = points.isFinite
            ? min(Self.maxCaretWidth, max(Self.minCaretWidth, points))
            : Self.defaultCaretWidth
        return copy
    }

    func caretInset(_ points: Float) -> Self {
        var copy = self
        copy.caretInset = points.isFinite ? min(Self.maxCaretInset, max(0, points)) : 0
        return copy
    }

    func upstream() -> Self { var copy = self; copy.caretUpstream = true; return copy }
    func downstream() -> Self { var copy = self; copy.caretUpstream = false; return copy }

    func withRange(_ bytes: Range<Int>) -> Self {
        var copy = self
        copy.byteRange = max(0, bytes.lowerBound)..<max(0, bytes.upperBound)
        return copy
    }
}

extension TextElision {
    /// A cut retains an insertion point only when a visible prefix or
    /// suffix owns it. A marker hidden inside the ellipsis disappears.
    public func caretByte(_ byte: Int, contentLength: Int) -> Int? {
        let offset = min(max(0, byte), max(0, contentLength))
        if head == tail || head > 0 && offset <= head { return offset }
        if tail < contentLength && offset >= tail { return afterEllipsis + (offset - tail) }
        return nil
    }
}

extension Array where Element == TextHighlight {
    /// Project authored UTF-8 positions once for both glyphs and overlays.
    /// A collapsed caret remains collapsed at a replacement boundary.
    func projected(on edit: TextEdit) -> Self {
        guard !isEmpty, edit.hasDisplayTransforms || edit.preedit != nil else { return self }
        let projection = edit.displayMap()
        return map { original in
            let start = projection.modelToDisplay(original.byteRange.lowerBound)
            let end = original.byteRange.isEmpty ? start : projection.modelToDisplayEnd(original.byteRange.upperBound)
            return original.projected(to: start..<Swift.max(start, end))
        }
    }

    func projected(on source: TextCaseMapping?) -> Self {
        guard !isEmpty, let source else { return self }
        return map { original in
            original.projected(to: source.displayedRange(forSourceUTF8Range: original.byteRange))
        }
    }
}

extension TextHighlight {
    func projected(to range: Range<Int>) -> Self {
        var copy = self
        copy.byteRange = range
        copy.authoredRange = authoredRange
        return copy
    }

    var barStyle: CaretStyle {
        CaretStyle(width: caretWidth, inset: caretInset, radius: radius).sanitized()
    }

    func caretBar(
        text: String, shaped: ShapedText, system: TextSystem, origin: Vec2, transform: Vec2,
        layoutScale: Float, pixelScale: Float, glide: Float = 0
    ) -> DrawnCaret? {
        guard isCaret else { return nil }
        let bytes = text.utf8
        var at = min(bytes.count, max(0, byteRange.lowerBound))
        while at > 0 && at < bytes.count && bytes[bytes.index(bytes.startIndex, offsetBy: at)] & 0xc0 == 0x80 {
            at -= 1
        }
        if let cut = shaped.elided {
            guard let drawn = cut.caretByte(at, contentLength: bytes.count) else { return nil }
            at = drawn
        }
        let r = system.caretRect(in: shaped, utf8Offset: at, upstream: caretUpstream, pixelScale: layoutScale)
        let line = SIMD4(origin.x + r.x * transform.x, origin.y + r.y * transform.y,
                         r.z * transform.x, r.w * transform.y)
        return DrawnCaret(line: line, originX: origin.x, scale: transform,
                          pixelScale: pixelScale, style: barStyle, glide: glide)
    }
}

extension TextHighlightPainter {
    /// The geometry used by the two renderers and by readback is identical.
    static func carets(
        _ marks: [TextHighlight], text: String, shaped: ShapedText, system: TextSystem,
        origin: Vec2, transform: Vec2, layoutScale: Float, pixelScale: Float, glide: Float = 0,
        _ emit: (DrawnCaret, Color) -> Void
    ) {
        for mark in marks where mark.isCaret && mark.bg.a > 0 {
            if let bar = mark.caretBar(text: text, shaped: shaped, system: system, origin: origin,
                                       transform: transform, layoutScale: layoutScale,
                                       pixelScale: pixelScale, glide: glide) {
                emit(bar, mark.bg)
            }
        }
    }
}
