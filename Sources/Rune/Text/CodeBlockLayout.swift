import Foundation

/// Layout spacing and gutter settings for `Block.code` paragraphs, in logical points
/// (`rune_text::CodeBlockLayout`, `crates/rune-text/src/block.rs`, upstream `19d4ccfee` / #3209).
public struct CodeBlockLayout: Sendable, Hashable {
    /// Horizontal inner padding in points left of the code block (before any line-number gutter)
    /// and right of the code text. `nil` uses `Block.code`'s default indent (`pad_x`).
    public var padX: Float?
    /// Vertical inner padding in points above the first and below the last line of each contiguous
    /// `Block.code` run, inside its background. `nil` keeps the legacy zero-layout-shift behaviour
    /// (paint uses its 2 pt background overhang) (`pad_y`).
    public var padY: Float?
    /// Outer vertical margin in points above and below each contiguous `Block.code` run, outside
    /// its background (`margin_y`).
    public var marginY: Float
    /// Reserve a left gutter for 1-based line numbers inside `Block.code` paragraphs (`line_numbers`).
    public var lineNumbers: Bool
    /// Explicit digit count for the enclosing code run when laying out one paragraph in isolation
    /// (`0` infers it from the blocks) (`digits_override`).
    public var digitsOverride: UInt8

    /// `CodeBlockLayout::DEFAULT`.
    public static let `default` = CodeBlockLayout()

    public init(padX: Float? = nil, padY: Float? = nil, marginY: Float = 0, lineNumbers: Bool = false, digitsOverride: UInt8 = 0) {
        self.padX = padX
        self.padY = padY
        self.marginY = marginY
        self.lineNumbers = lineNumbers
        self.digitsOverride = digitsOverride
    }

    /// `CodeBlockLayout::is_default`.
    public var isDefault: Bool { padX == nil && padY == nil && marginY == 0 && !lineNumbers }

    /// Whether inner top/bottom padding or the outer margin shifts lines (`has_vertical_spacing`).
    public var hasVerticalSpacing: Bool { (padY.map { $0 > 0 } ?? false) || marginY > 0 }

    /// `CodeBlockLayout::with_digits`.
    public func withDigits(_ digits: UInt8) -> CodeBlockLayout {
        var c = self
        c.digitsOverride = digits
        return c
    }

    /// Inner vertical padding in device px reserved in layout; `0` when `padY` is `nil`
    /// (`layout_pad_y_px`).
    public func layoutPadYPx(scale: Float) -> Float {
        guard let p = padY, p.isFinite, p > 0 else { return 0 }
        return (p * scale).rounded()
    }

    /// Outer vertical margin in device px above and below a contiguous code run (`margin_y_px`).
    public func marginYPx(scale: Float) -> Float {
        marginY.isFinite && marginY > 0 ? (marginY * scale).rounded() : 0
    }

    /// The device-px gap laid out before a code run's first line and after its last
    /// (`paragraphs/layout.rs` `code_vgap`): outer margin plus inner vertical padding.
    public func verticalGapPx(scale: Float) -> Float {
        marginYPx(scale: scale) + layoutPadYPx(scale: scale)
    }

    /// Vertical padding in device px for the painted code background: `padY`, or the legacy 2 pt
    /// overhang when `nil` (`paint_pad_y_px`). `tk` is the paint zoom (`1` when still).
    public func paintPadYPx(scale: Float, tk: Float) -> Float {
        let pt: Float
        if let p = padY {
            pt = p.isFinite && p >= 0 ? p : 0
        } else {
            pt = 2
        }
        return tk == 1 ? (pt * scale).rounded() : pt * scale * tk
    }

    /// Horizontal device-pixel geometry of a `Block.code` line in a run needing `digits` number
    /// columns; shared by line breaking, carets/selection and block painting (`line_geometry`).
    public func lineGeometry(fontSize: Float, scale: Float, digits: UInt8) -> CodeLineGeometry {
        let defaultPad = Block.code.indentPt(fontSize: fontSize)
        let padXPt: Float
        if let p = padX {
            padXPt = p.isFinite && p >= 0 ? p : 0
        } else {
            padXPt = defaultPad
        }
        let padXPx = (padXPt * scale).rounded()
        guard lineNumbers else {
            return CodeLineGeometry(textX: padXPx, rightPad: padXPx, numberRightX: 0, dividerX: nil)
        }
        let d = Float(max(digits, 2))
        let numWPt = (d * fontSize * 0.65).rounded(.up)
        let gapLPt = max((fontSize * 0.5).rounded(), 6)
        let divWPt: Float = 1
        let gapRPt = max((fontSize * 0.65).rounded(), 8)
        let numberRightX = ((padXPt + numWPt) * scale).rounded()
        let dividerX = ((padXPt + numWPt + gapLPt) * scale).rounded()
        let textX = ((padXPt + numWPt + gapLPt + divWPt + gapRPt) * scale).rounded()
        return CodeLineGeometry(textX: textX, rightPad: padXPx, numberRightX: numberRightX, dividerX: dividerX)
    }
}

/// Resolved horizontal device-pixel geometry for one `Block.code` line (`rune_text::CodeLineGeometry`).
public struct CodeLineGeometry: Sendable, Hashable {
    /// Left edge of the code text (device px from the layout origin).
    public var textX: Float
    /// Trailing right padding (device px).
    public var rightPad: Float
    /// Right alignment edge of line-number glyphs (device px from the layout origin), `0` when
    /// line numbers are off.
    public var numberRightX: Float
    /// X of the 1 pt gutter divider (device px from the layout origin), `nil` without numbers.
    public var dividerX: Float?

    public init(textX: Float, rightPad: Float, numberRightX: Float, dividerX: Float?) {
        self.textX = textX
        self.rightPad = rightPad
        self.numberRightX = numberRightX
        self.dividerX = dividerX
    }
}

/// Monospace digit columns reserved for a code block with `lineCount` lines, at least 2
/// (`rune_text::code_digits_for_count`).
public func codeDigitsForCount(_ lineCount: Int) -> UInt8 {
    let n = max(lineCount, 1)
    return UInt8(max(String(n).count, 2))
}

/// Digit columns for the contiguous `Block.code` run holding paragraph `idx`
/// (`rune_text::code_run_digits`).
public func codeRunDigits(_ blocks: [Block], _ idx: Int) -> UInt8 {
    guard idx >= 0, idx < blocks.count, blocks[idx] == .code else { return codeDigitsForCount(1) }
    var start = idx
    while start > 0, blocks[start - 1] == .code { start -= 1 }
    var end = idx + 1
    while end < blocks.count, blocks[end] == .code { end += 1 }
    return codeDigitsForCount(end - start)
}

extension Block {
    /// Left indent and right padding in device px, applying `code` to `Block.code`
    /// (`Block::pad_px_with`).
    public func padPxWith(fontSize: Float, scale: Float, code: CodeBlockLayout, digits: UInt8) -> SIMD2<Float> {
        if self == .code {
            let g = code.lineGeometry(fontSize: fontSize, scale: scale, digits: digits)
            return SIMD2(g.textX, g.rightPad)
        }
        return SIMD2((indentPt(fontSize: fontSize) * scale).rounded(), 0)
    }
}

extension CodeBlockLayout {
    /// Every line `lineHeightPx` tall from the top, as unshifted line boxes for `applyVerticalGaps`.
    internal static func uniformBoxes(count: Int, lineHeightPx: Float) -> [InlineCodeBox.LineBox] {
        (0..<max(0, count)).map {
            InlineCodeBox.LineBox(topPx: Float($0) * lineHeightPx, bottomPx: Float($0 + 1) * lineHeightPx, heightPx: lineHeightPx)
        }
    }

    /// Each visual line's paragraph index: the `\n`s in `text` before its UTF-16 start.
    internal static func paragraphIndices(lineU16Starts: [Int], in text: NSString) -> [Int] {
        var out: [Int] = []
        out.reserveCapacity(lineU16Starts.count)
        var para = 0
        var at = 0
        let n = text.length
        for start in lineU16Starts {
            let upTo = min(start, n)
            while at < upTo {
                if text.character(at: at) == 0x0A { para += 1 }
                at += 1
            }
            out.append(para)
        }
        return out
    }

    /// Shifts `boxes` down by `gapPx` before the first line of every contiguous `Block.code` run
    /// and after its last (`paragraphs/layout.rs` `code_vgap`), returning the total added height.
    internal static func applyVerticalGaps(_ boxes: inout [InlineCodeBox.LineBox], paragraphs: [Int], blocks: [Block], gapPx: Float) -> Float {
        guard gapPx > 0, boxes.count == paragraphs.count else { return 0 }
        func isCode(_ p: Int) -> Bool { p >= 0 && p < blocks.count && blocks[p] == .code }
        var offset: Float = 0
        for i in boxes.indices {
            let p = paragraphs[i]
            let firstOfPara = i == 0 || paragraphs[i - 1] != p
            if firstOfPara, isCode(p), !isCode(p - 1) { offset += gapPx }
            boxes[i].topPx += offset
            boxes[i].bottomPx += offset
            let lastOfPara = i == boxes.count - 1 || paragraphs[i + 1] != p
            if lastOfPara, isCode(p), !isCode(p + 1) { offset += gapPx }
        }
        return offset
    }
}

extension TextStyle {
    /// `blockInsetsPx` for a `Block.code` paragraph: `[text_x, right_pad]` of its line geometry
    /// (`Block::pad_px_with` in `line_break::break_lines_capped`).
    internal func codeBlockInsetsPx(at paragraph: Int, scale: Float) -> SIMD2<Float> {
        let code = codeBlockStyle.layout
        let digits: UInt8 = code.lineNumbers
            ? (code.digitsOverride > 0 ? code.digitsOverride : codeRunDigits(paragraphBlocks, paragraph))
            : 0
        return Block.code.padPxWith(fontSize: size, scale: scale, code: code, digits: digits)
    }

    /// Device-px gap around each code run when this style's blocks hold `Block.code` and its
    /// code layout spaces them (`0` otherwise).
    internal func codeVerticalGapPx(scale: Float) -> Float {
        let code = codeBlockStyle.layout
        guard code.hasVerticalSpacing, paragraphBlocks.contains(.code) else { return 0 }
        return code.verticalGapPx(scale: scale)
    }
}

/// Line-number gutter painting for `Block.code` runs (`runtime/paint/helpers.rs`
/// `emit_block_decorations` gutter half, upstream `19d4ccfee`).
internal enum CodeBlockGutter {
    /// One painted code run: its background's top and height (device px), its paragraph count,
    /// and each paragraph's first-line baseline (device px) with its 1-based number.
    struct Run {
        var top: Float
        var height: Float
        var paragraphCount: Int
        var numbers: [(baseline: Float, number: Int, line: Int)]
    }

    static func paint(
        runs: [Run],
        style: CodeBlockStyle,
        richStyle: RichStyle,
        font: TextStyle,
        textColor: Color,
        textSystem: TextSystem,
        originX: Float,
        scaleVec: Vec2,
        pxScale: Float,
        shapingScale: Float,
        rect: (SIMD4<Float>, Float, Color) -> Void,
        glyph: (SIMD4<Float>, PositionedGlyph, Color) -> Void,
        snapshotMarker: RichTextFieldRender.Marker? = nil
    ) {
        guard !runs.isEmpty, style.hasLineNumbers else { return }
        let sx = pxScale * scaleVec.x
        let sy = pxScale * scaleVec.y
        let numInk = style.lineNumberColorValue ?? richStyle.marker ?? textColor.alpha(0.5)
        let divInk = style.gutterDividerValue ?? richStyle.quoteBar.alpha(richStyle.quoteBar.a * 0.45)
        var numFont = font
        numFont.family = .monospace
        numFont.paragraphBlocks = []
        numFont.placeholderIndent = 0
        numFont.byParagraphStart = nil
        numFont.direction = nil
        numFont.align = .leading
        numFont.hangingIndent = .none
        numFont.codeBlockStyle = .default
        let divW = scaleVec.x == 1 ? max(1, pxScale.rounded()) : max(scaleVec.x, pxScale * scaleVec.x)
        for run in runs {
            let geom = style.layout.lineGeometry(fontSize: font.size, scale: pxScale, digits: codeDigitsForCount(run.paragraphCount))
            if let divX = geom.dividerX, divInk.a > 0 {
                let dx = originX + divX * scaleVec.x
                rect(SIMD4(scaleVec.x == 1 ? dx.rounded() : dx, run.top, divW, run.height), 0, divInk)
            }
            for (baselineY, number, line) in run.numbers {
                if let snapshotMarker {
                    snapshotMarker(String(number), numFont, numInk, line,
                                   originX + geom.numberRightX * scaleVec.x, baselineY)
                    continue
                }
                let label = textSystem.shape(text: String(number), style: numFont, maxWidth: nil, pixelScale: shapingScale)
                let base = label.lineBaselinesPx.first.map { $0 / shapingScale } ?? font.size * 0.8
                let width = label.lastLineWidthPx / shapingScale
                let x = originX + geom.numberRightX * scaleVec.x - width * sx
                let y = baselineY - base * sy
                let left = scaleVec.x == 1 ? x.rounded() : x
                let top = scaleVec.y == 1 ? y.rounded() : y
                for q in label.glyphs {
                    glyph(SIMD4(left + q.rect.x * sx, top + q.rect.y * sy, q.rect.z * sx, q.rect.w * sy), q, numInk)
                }
            }
        }
    }
}

extension El {
    private func updatingCodeBlockStyle(_ f: (CodeBlockStyle) -> CodeBlockStyle) -> Self {
        var copy = self
        copy.textStyle.codeBlockStyle = f(copy.textStyle.codeBlockStyle)
        return copy
    }

    /// Sets the `CodeBlockStyle` (gutter line numbers, inner padding, outer spacing and gutter
    /// colours) for `Block.code` runs inside a rich `textInput` (`El::code_block_style`, upstream
    /// `19d4ccfee`). Survives a later `font(_:)`.
    public func codeBlockStyle(_ style: CodeBlockStyle) -> Self {
        updatingCodeBlockStyle { _ in style }
    }

    /// Shows 1-based right-aligned monospace line numbers in a left gutter inside every
    /// `Block.code` run, shifting code text, caret, selection and hit-testing past the gutter
    /// (`El::code_line_numbers`).
    public func codeLineNumbers(_ on: Bool) -> Self {
        updatingCodeBlockStyle { $0.lineNumbers(on) }
    }

    /// Inner horizontal (`padX`) and vertical (`padY`) padding in points inside each `Block.code`
    /// background (`El::code_padding`).
    public func codePadding(_ padX: Float, _ padY: Float) -> Self {
        updatingCodeBlockStyle { $0.padding(padX, padY) }
    }

    /// Outer vertical spacing (margin) in points above and below each contiguous `Block.code`
    /// block (`El::code_spacing`).
    public func codeSpacing(_ marginY: Float) -> Self {
        updatingCodeBlockStyle { $0.spacing(marginY) }
    }

    /// Colour of `Block.code` gutter line numbers when `codeLineNumbers(true)` (`El::code_line_number_color`).
    public func codeLineNumberColor(_ color: Color) -> Self {
        updatingCodeBlockStyle { $0.lineNumberColor(color) }
    }

    /// Colour of the 1 pt gutter divider between line numbers and code text; `Color.transparent`
    /// hides it (`El::code_gutter_divider`).
    public func codeGutterDivider(_ color: Color) -> Self {
        updatingCodeBlockStyle { $0.gutterDivider(color) }
    }
}
