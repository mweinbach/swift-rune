import Foundation

/// Placement of a text element's `trailingOnLastLine` child (e.g. a chat timestamp), shared
/// between layout measurement and post-layout placement so frame-1 height and coordinates agree
/// without a second shaping pass (`crates/rune/src/runtime/commit/inline.rs::TrailingPlacement`,
/// upstream `53f8eada8` / `#3011`).
public struct TrailingPlacement: Sendable, Equatable {
    /// Whether the trailing child fits on the text's last visible line.
    public var onLastLine: Bool
    /// Trailing child X relative to the text content box left edge (`x0`), in logical points.
    public var x: Float
    /// Trailing child Y relative to the text layout top (`oy` when on last line, `y0` otherwise),
    /// in logical points.
    public var y: Float
    /// Total content-box height (text + trailing child) in logical points.
    public var totalHeight: Float
    /// Minimum content-box width required by this placement in logical points.
    public var minWidth: Float

    public init(
        onLastLine: Bool,
        x: Float,
        y: Float,
        totalHeight: Float,
        minWidth: Float
    ) {
        self.onLastLine = onLastLine
        self.x = x
        self.y = y
        self.totalHeight = totalHeight
        self.minWidth = minWidth
    }
}

/// Text-side `trailingOnLastLine` layout geometry for `El.trailingOnLastLine` and `RuneKit/Markdown`
/// (`crates/rune/src/runtime/commit/inline.rs`, upstream `53f8eada8` / `#3011`).
public enum TrailingLastLineLayout {
    /// Returns true when the last visible line of `shaped` resolves right-to-left
    /// (`inline.rs::last_line_is_rtl`).
    public static func lastLineIsRTL(
        shaped: ShapedText,
        lineIndex: Int,
        content: String?
    ) -> Bool {
        if shaped.forcedDirection == .rtl || shaped.primaryIsRTL {
            return true
        }
        if let content {
            let range = shaped.lineUTF8Range(at: lineIndex)
            let utf8 = content.utf8
            if range.lowerBound >= 0, range.upperBound <= utf8.count, range.lowerBound < range.upperBound {
                let s = utf8.index(utf8.startIndex, offsetBy: range.lowerBound)
                let e = utf8.index(utf8.startIndex, offsetBy: range.upperBound)
                if let slice = String(content[s..<e]) as String?, Direction.of(slice) == .rtl {
                    return true
                }
            }
        }
        return shaped.lineIsRTL(at: lineIndex)
    }

    /// Computes whether a trailing child of size `childSize` (`(width, height)` in points) fits on
    /// the last visible line of `shaped` with at least `gap` points between them, and its exact
    /// coordinates and resulting container dimensions in logical points (`inline.rs::trailing_layout`).
    ///
    /// - Parameters:
    ///   - shaped: Laid-out text whose last visible line is checked.
    ///   - style: Text style (`align`, `maxLines`, `textIndent`, `resolvedLineHeight`, `exactLines`).
    ///   - nodeFlow: Resolved layout flow direction of the text node (`.ltr` or `.rtl`).
    ///   - content: Authored string when un-elided (`nil` when elided), used for RTL detection on
    ///     the last visible line slice.
    ///   - gap: Minimum horizontal spacing in points between the last line's ink end and the child.
    ///   - childSize: Intrinsic (or clamped) width and height of the trailing child in points.
    ///   - containerWidth: Available content-box width in points, or `nil` for unconstrained
    ///     intrinsic sizing.
    ///   - scale: Display backing scale factor (`>= 1`).
    ///   - textHeightPt: Optional explicit clamped text height in points; defaults to `shaped`'s
    ///     visible height clamped to `style.maxLines`.
    public static func compute(
        shaped: ShapedText,
        style: TextStyle,
        nodeFlow: TextFlow = .ltr,
        content: String? = nil,
        gap: Float,
        childSize: Vec2,
        containerWidth: Float?,
        scale: Float = 1.0,
        textHeightPt: Float? = nil
    ) -> TrailingPlacement {
        let s = max(scale, 0.0625)
        let childW = max(0, childSize.x)
        let childH = max(0, childSize.y)
        let safeGap = max(0, gap.isFinite ? gap : 0)

        let shownLines = style.maxLines > 0 ? min(shaped.lineCount, style.maxLines) : shaped.lineCount
        let textH: Float
        if let explicit = textHeightPt {
            textH = max(0, explicit)
        } else if shownLines > 0 && shownLines < shaped.lineCount {
            // The full layout already accounts for the line height mode.
            // Clamp to the last visible line's bottom edge in device pixels
            // before positioning the child (text_layout.rs, clamped_style_height).
            let last = shownLines - 1
            let bottomPx = (shaped.lineTopPt(last) + shaped.lineBoxHeightPt(last)) * s
            textH = min(bottomPx.rounded(.up), shaped.size.y * s) / s
        } else {
            textH = max(0, shaped.size.y)
        }

        let lastLineTop: Float
        let lastLineBottom: Float
        let lastLineW: Float
        let lastLineRTL: Bool

        if shownLines > 0 {
            let idx = shownLines - 1
            let top = shaped.lineTopPt(idx)
            let bot = top + shaped.lineBoxHeightPt(idx)
            let inkWPx = shaped.lineInkAdvancePx(at: idx, scale: s)
            // Parley's `m.inline_min_coord + m.indent + ink_w` excludes center/end alignment shift
            // while preserving block/first-line indentation.
            let lineStartPx: Float
            if style.align == .center {
                let firstLineIndent = (idx == 0 && style.textIndent > 0) ? style.textIndent * s : 0
                let hangingIndent = (idx > 0 && style.textIndent < 0) ? (-style.textIndent) * s : 0
                lineStartPx = firstLineIndent + hangingIndent
            } else {
                lineStartPx = shaped.lineOriginXPt(at: idx) * s
            }
            let endPx: Float = inkWPx > 0 ? max(0, lineStartPx + inkWPx) : 0
            let rtl = lastLineIsRTL(shaped: shaped, lineIndex: idx, content: content) || nodeFlow == .rtl
            lastLineTop = top
            lastLineBottom = bot
            lastLineW = endPx / s
            lastLineRTL = rtl
        } else {
            lastLineTop = 0
            lastLineBottom = textH
            lastLineW = 0
            lastLineRTL = (shaped.forcedDirection == .rtl || shaped.primaryIsRTL) || nodeFlow == .rtl
        }

        let slack = TextBoxGeometry.fitSlack / s + 1e-3
        let needForStart: Float = lastLineW > 0 ? (lastLineW + safeGap + childW) : childW

        let onLastLine: Bool
        if lastLineRTL || style.align == .trailing {
            onLastLine = false
        } else if let cw = containerWidth {
            switch style.align {
            case .leading, .justified:
                onLastLine = needForStart <= cw + slack
            case .center:
                let rightEdge = (cw + lastLineW) * 0.5
                let needRight: Float = lastLineW > 0 ? (rightEdge + safeGap + childW) : childW
                onLastLine = needRight <= cw + slack
            case .trailing:
                onLastLine = false
            }
        } else {
            onLastLine = true
        }

        if onLastLine {
            let minW: Float = (style.align == .center && lastLineW > 0)
                ? (lastLineW + 2.0 * (safeGap + childW))
                : needForStart
            let minWidth = containerWidth.map { min(minW, $0) } ?? minW
            let cw = containerWidth ?? minWidth
            let lineBot = min(lastLineBottom, textH)
            let totalHeight = max(textH, lastLineTop + childH)
            let y = max(lastLineTop, lineBot - childH)
            let x = max(0, cw - childW)
            return TrailingPlacement(
                onLastLine: true,
                x: x,
                y: y,
                totalHeight: totalHeight,
                minWidth: minWidth
            )
        } else {
            let minWidth = childW
            let cw = containerWidth ?? childW
            let totalHeight = textH + childH
            let y = textH
            let x: Float = (nodeFlow == .rtl) ? 0 : max(0, cw - childW)
            return TrailingPlacement(
                onLastLine: false,
                x: x,
                y: y,
                totalHeight: totalHeight,
                minWidth: minWidth
            )
        }
    }
}
