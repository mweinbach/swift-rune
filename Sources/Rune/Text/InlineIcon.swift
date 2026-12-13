import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef

/// Minimal standalone vector/image icon descriptor (`rune::el::BareIcon`) used by inline pills and badges.
public struct BareIcon: Sendable, Hashable {
    public var svg: SVGIcon?
    public var image: RGBA8Atlas?
    public var size: Float
    public var gap: Float
    public var radius: Float
    public var color: Color?

    public init(_ svg: SVGIcon, size: Float = 14.0, color: Color? = nil, gap: Float = 4.0, radius: Float = 0.0) {
        self.svg = svg
        self.image = nil
        self.size = max(1.0, size)
        self.gap = max(0.0, gap)
        self.radius = max(0.0, radius)
        self.color = color
    }

    public init(image: RGBA8Atlas, size: Float = 14.0, gap: Float = 4.0, radius: Float = 0.0) {
        self.svg = nil
        self.image = image
        self.size = max(1.0, size)
        self.gap = max(0.0, gap)
        self.radius = max(0.0, radius)
        self.color = nil
    }

    /// The live image itself belongs to PillChip. Text shaping only needs
    /// the authored square and spacing, including before the first decode.
    fileprivate init(size: Float, gap: Float, radius: Float) {
        self.size = max(1, size)
        self.gap = max(0, gap)
        self.radius = max(0, radius)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(svg)
        hasher.combine(image?.width)
        hasher.combine(image?.height)
        hasher.combine(image?.texels)
        hasher.combine(size)
        hasher.combine(gap)
        hasher.combine(radius)
        hasher.combine(color)
    }
}

/// Visual styling for an inline rounded pill span (`rune::el::PillStyle`).
public struct PillStyle: Sendable, Hashable {
    public var background: Color?
    public var ring: TextRing?
    public var color: Color?
    public var pad: Float
    public var padX: Float?
    // The authored value may be zero. Absence follows the size-derived
    // default even though the compatibility getter historically returned 0.
    internal var authoredMargin: Float?
    public var marginX: Float {
        get { authoredMargin ?? 0 }
        set { authoredMargin = newValue.isFinite ? max(0, newValue) : 0 }
    }
    public var radius: Float?
    public var gap: Float
    public var bold: Bool
    public var italic: Bool
    public var mono: Bool
    public var icon: BareIcon?
    /// A missing value inherits the enclosing element, even when its default rate changes.
    public private(set) var iconAnimRateValue: AnimRate?
    public private(set) var iconPlaybackValue: AnimPlayback?

    public func iconAnimFps(_ fps: Float) -> Self {
        var copy = self
        copy.iconAnimRateValue = .fromFps(fps)
        return copy
    }

    public func iconPlayback(_ playback: AnimPlayback) -> Self {
        var copy = self
        copy.iconPlaybackValue = playback
        return copy
    }

    public func iconProgress(_ progress: Float) -> Self {
        iconPlayback(.progress(progress))
    }

    fileprivate func inlineControls(_ icon: InlineIcon) -> Self {
        var copy = self
        copy.iconAnimRateValue = icon.animRate
        copy.iconPlaybackValue = icon.playbackValue
        return copy
    }

    public init(
        background: Color? = Color(r: 0.22, g: 0.25, b: 0.32, a: 0.22),
        ring: TextRing? = nil,
        color: Color? = nil,
        pad: Float = 4.0,
        padX: Float? = nil,
        marginX: Float? = nil,
        radius: Float? = nil,
        gap: Float = 4.0,
        bold: Bool = false,
        italic: Bool = false,
        mono: Bool = false,
        icon: BareIcon? = nil
    ) {
        self.background = background
        self.ring = ring
        self.color = color
        self.pad = max(0, pad)
        self.padX = padX.map { max(0, $0) }
        self.authoredMargin = marginX.map { $0.isFinite ? max(0, $0) : 0 }
        self.radius = radius.map { max(0, $0) }
        self.gap = max(0, gap)
        self.bold = bold
        self.italic = italic
        self.mono = mono
        self.icon = icon
    }

    public static let `default` = PillStyle()

    /// Extra width around a label, including its margins, padding and optional leading visual.
    public func extraWidth(_ fontSize: Float, hasImage: Bool = false) -> Float {
        let metrics = PillMetrics(size: fontSize)
        return metrics.lead(icon: hasImage || icon != nil, style: self) + metrics.trail(style: self)
    }

    public static func tint(_ color: Color, backgroundAlpha: Float = 0.16, ringAlpha: Float = 0.35) -> PillStyle {
        PillStyle(
            background: Color(r: color.r, g: color.g, b: color.b, a: backgroundAlpha),
            ring: TextRing(color: Color(r: color.r, g: color.g, b: color.b, a: ringAlpha), width: 1.0),
            color: color
        )
    }

    public func bg(_ c: Color) -> PillStyle { var s = self; s.background = c; return s }
    public func fg(_ c: Color) -> PillStyle { var s = self; s.color = c; return s }
    public func ring(_ c: Color, width: Float = 1.0) -> PillStyle { var s = self; s.ring = TextRing(color: c, width: width); return s }
    public func color(_ c: Color) -> PillStyle { var s = self; s.color = c; return s }
    public func pad(_ p: Float) -> PillStyle { var s = self; s.pad = max(0, p); return s }
    public func padX(_ points: Float) -> PillStyle { var s = self; s.padX = max(0, points); return s }
    public func marginX(_ points: Float) -> PillStyle { var s = self; s.marginX = max(0, points); return s }
    public func radius(_ points: Float) -> PillStyle { var s = self; s.radius = max(0, points); return s }
    public func gap(_ g: Float) -> PillStyle { var s = self; s.gap = max(0, g); return s }
    public func bold(_ on: Bool = true) -> PillStyle { var s = self; s.bold = on; return s }
    public func italic(_ on: Bool = true) -> PillStyle { var s = self; s.italic = on; return s }
    public func mono(_ on: Bool = true) -> PillStyle { var s = self; s.mono = on; return s }
    public func icon(_ icon: SVGIcon, size: Float = 12.0, color: Color? = nil) -> PillStyle {
        var s = self
        s.icon = BareIcon(icon, size: size, color: color)
        return s
    }
}

/// Byte-ranged inline pill or bare inline-icon descriptor (`rune::text::PillChip`).
public struct PillChip: Sendable, Hashable {
    public var range: Range<Int>
    public var style: PillStyle
    public var icon: BareIcon?
    public var isBare: Bool
    public var bareGap: Float
    public var bareRadius: Float
    public var bareImage: RGBA8Atlas?
    public var inlineImage: InlineImage?
    public var pillPixels: Pixels?
    internal var needsLeadingIcon: Bool { icon != nil || pillPixels != nil || bareImage != nil }

    /// Read mutable Pixels during paint. The measured quads only retain
    /// their handles, so updates do not require rebuilding text geometry.
    internal var resolvedImage: RGBA8Atlas? {
        if let bareImage { return bareImage }
        guard let source = (inlineImage?.pixels ?? pillPixels)?.toRGBA(), source.width > 0, source.height > 0 else {
            return nil
        }
        return RGBA8Atlas(width: Int(clamping: source.width), height: Int(clamping: source.height), texels: source.rgba)
    }
    public var label: String?
    public var help: String?

    public init(
        _ range: Range<Int>,
        style: PillStyle = .default,
        icon: BareIcon? = nil,
        isBare: Bool = false,
        bareGap: Float = 0.0,
        bareRadius: Float = 0.0,
        bareImage: RGBA8Atlas? = nil,
        inlineImage: InlineImage? = nil,
        pillPixels: Pixels? = nil,
        label: String? = nil,
        help: String? = nil
    ) {
        let lower = max(0, range.lowerBound)
        let upper = max(lower, range.upperBound)
        self.range = lower..<upper
        self.style = style
        if isBare && pillPixels != nil {
            self.icon = icon
        } else {
            self.icon = pillPixels == nil && inlineImage == nil ? (icon ?? style.icon) : nil
        }
        self.isBare = isBare
        self.bareGap = max(0, bareGap)
        self.bareRadius = max(0, bareRadius)
        self.bareImage = bareImage ?? self.icon?.image
        self.inlineImage = inlineImage
        self.pillPixels = pillPixels
        self.label = label
        self.help = help
    }

    public static func == (lhs: PillChip, rhs: PillChip) -> Bool {
        lhs.range == rhs.range
            && lhs.style == rhs.style
            && lhs.icon == rhs.icon
            && lhs.isBare == rhs.isBare
            && lhs.bareGap == rhs.bareGap
            && lhs.bareRadius == rhs.bareRadius
            && lhs.bareImage == rhs.bareImage
            && lhs.inlineImage == rhs.inlineImage
            && lhs.pillPixels === rhs.pillPixels
            && lhs.label == rhs.label
            && lhs.help == rhs.help
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(range)
        hasher.combine(style)
        hasher.combine(icon)
        hasher.combine(isBare)
        hasher.combine(bareGap)
        hasher.combine(bareRadius)
        hasher.combine(bareImage?.width)
        hasher.combine(bareImage?.height)
        hasher.combine(bareImage?.texels)
        hasher.combine(inlineImage)
        hasher.combine(pillPixels.map(ObjectIdentifier.init))
        hasher.combine(label)
        hasher.combine(help)
    }
}

/// An icon set inline in text by `El.inlineIcon` (`crates/rune/src/el/pills.rs`).
public struct InlineIcon: Sendable, Hashable {
    public var byteOffset: Int
    public var icon: SVGIcon?
    public var image: RGBA8Atlas?
    public private(set) var animRate: AnimRate?
    public private(set) var playbackValue: AnimPlayback?

    /// Overrides the enclosing icon cadence for this SVG only.
    public func animFps(_ fps: Float) -> Self {
        var copy = self
        copy.animRate = .fromFps(fps)
        return copy
    }

    public func playback(_ playback: AnimPlayback) -> Self {
        var copy = self
        copy.playbackValue = playback
        return copy
    }

    public func progress(_ progress: Float) -> Self {
        playback(.progress(progress))
    }

    /// Sampled at paint time, so an image can load, animate or change in
    /// place without rebuilding the surrounding text.
    public internal(set) var pixels: Pixels?
    public var size: Float
    public var color: Color?
    public var gap: Float
    public var radius: Float
    /// Accessible image name for assistive technology (`InlineIcon::label`, upstream #2215).
    public var label: String?
    /// Tooltip text hit-tested on the inline icon's square (`InlineIcon::help`, upstream #2215).
    public var help: String?

    /// Minimum advance reserve for wrapping calculation (`size + gap`).
    public var reserveWidth: Float { size + gap }

    public init(
        byteOffset: Int = 0,
        icon: SVGIcon,
        size: Float = 14.0,
        color: Color? = nil,
        gap: Float = 4.0,
        radius: Float = 0.0,
        label: String? = nil,
        help: String? = nil
    ) {
        self.byteOffset = max(0, byteOffset)
        self.icon = icon
        self.image = nil
        self.size = size.isFinite ? max(0.0, size) : 0.0
        self.color = color
        self.gap = gap.isFinite ? max(0.0, gap) : 0.0
        self.radius = radius.isFinite ? max(0.0, radius) : 0.0
        self.label = label.flatMap { $0.isEmpty ? nil : $0 }
        self.help = help.flatMap { $0.isEmpty ? nil : $0 }
    }

    public init(
        image: RGBA8Atlas,
        size: Float = 14.0,
        gap: Float = 4.0,
        radius: Float = 0.0,
        label: String? = nil,
        help: String? = nil
    ) {
        self.byteOffset = 0
        self.icon = nil
        self.image = image
        self.size = size.isFinite ? max(0.0, size) : 0.0
        self.color = nil
        self.gap = gap.isFinite ? max(0.0, gap) : 0.0
        self.radius = radius.isFinite ? max(0.0, radius) : 0.0
        self.label = label.flatMap { $0.isEmpty ? nil : $0 }
        self.help = help.flatMap { $0.isEmpty ? nil : $0 }
    }

    public init(
        image: Pixels, size: Float = 14.0, gap: Float = 4.0, radius: Float = 0.0,
        label: String? = nil, help: String? = nil
    ) {
        byteOffset = 0
        pixels = image
        self.size = size.isFinite ? max(0, size) : 0
        self.gap = gap.isFinite ? max(0, gap) : 0
        self.radius = radius.isFinite ? max(0, radius) : 0
        self.label = label.flatMap { $0.isEmpty ? nil : $0 }
        self.help = help.flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func glyph(_ svg: SVGIcon) -> InlineIcon {
        InlineIcon(icon: svg, size: 14.0, color: nil, gap: 4.0, radius: 0.0)
    }

    public static func image(_ pixels: RGBA8Atlas) -> InlineIcon {
        InlineIcon(image: pixels, size: 14.0, gap: 4.0, radius: 0.0)
    }

    public static func image(_ pixels: Pixels) -> InlineIcon {
        InlineIcon(image: pixels)
    }

    fileprivate var bareDescriptor: BareIcon? {
        if pixels != nil { return BareIcon(size: size, gap: gap, radius: radius) }
        if let image { return BareIcon(image: image, size: size, gap: gap, radius: radius) }
        return icon.map { BareIcon($0, size: size, color: color, gap: gap, radius: radius) }
    }

    public func size(_ points: Float) -> InlineIcon {
        var copy = self
        copy.size = points.isFinite ? max(0.0, points) : 0.0
        return copy
    }

    public func gap(_ points: Float) -> InlineIcon {
        var copy = self
        copy.gap = points.isFinite ? max(0.0, points) : 0.0
        return copy
    }

    public func radius(_ points: Float) -> InlineIcon {
        var copy = self
        copy.radius = points.isFinite ? max(0.0, points) : 0.0
        return copy
    }

    public func color(_ c: Color) -> InlineIcon {
        var copy = self
        copy.color = c
        return copy
    }

    /// Names this inline icon for assistive technology (`InlineIcon::label`); empty clears it.
    public func label(_ text: String) -> InlineIcon {
        var copy = self
        copy.label = text.isEmpty ? nil : text
        return copy
    }

    /// Sets tooltip text hit-tested on this inline icon's bounds (`InlineIcon::help`); empty clears it.
    public func help(_ text: String) -> InlineIcon {
        var copy = self
        copy.help = text.isEmpty ? nil : text
        return copy
    }

    public static func == (lhs: InlineIcon, rhs: InlineIcon) -> Bool {
        lhs.byteOffset == rhs.byteOffset && lhs.icon == rhs.icon &&
            lhs.animRate == rhs.animRate && lhs.playbackValue == rhs.playbackValue &&
            lhs.image == rhs.image && lhs.pixels === rhs.pixels &&
            lhs.size == rhs.size && lhs.color == rhs.color && lhs.gap == rhs.gap &&
            lhs.radius == rhs.radius && lhs.label == rhs.label && lhs.help == rhs.help
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(byteOffset)
        hasher.combine(animRate)
        hasher.combine(playbackValue)
        hasher.combine(pixels.map(ObjectIdentifier.init))
        hasher.combine(icon)
        hasher.combine(image?.width)
        hasher.combine(image?.height)
        hasher.combine(image?.texels)
        hasher.combine(size)
        hasher.combine(color)
        hasher.combine(gap)
        hasher.combine(radius)
        hasher.combine(label)
        hasher.combine(help)
    }
}

/// Placed inline icon geometry inside shaped text bounds.
public struct PlacedInlineIcon: Sendable, Equatable {
    public var inlineIcon: InlineIcon
    /// UTF-8 byte index in `sourceText` where the icon sits.
    public var byteOffset: Int
    /// Zero-based wrapped line index in the shaped text layout.
    public var lineIndex: Int
    /// Drawable icon frame in local text coordinates.
    public var rect: MotionRect
    /// Full reserved advance span (including trailing `gap`).
    public var reservedWidth: Float
}

/// Layout and validation helper for `InlineIcon` and `PillChip` inside wrapped/unwrapped text (`crates/rune/src/el/pills.rs`).
public enum InlineIconLayout {
    /// Returns `true` iff `offset` lies on a valid UTF-8 scalar boundary in `text` (`0...text.utf8.count`).
    public static func isUTF8Boundary(_ offset: Int, in text: String) -> Bool {
        let utf8 = text.utf8
        guard offset >= 0, offset <= utf8.count else { return false }
        if offset == 0 || offset == utf8.count { return true }
        let idx = utf8.index(utf8.startIndex, offsetBy: offset)
        // Swift's String.Index(_:within:) accepts only grapheme boundaries.
        // Rust byte ranges may begin at a combining mark inside a grapheme.
        return utf8[idx] & 0xC0 != 0x80
    }

    /// Snaps an arbitrary byte offset downward to the nearest valid UTF-8 scalar boundary in `text`.
    public static func snapUTF8Boundary(_ offset: Int, in text: String) -> Int {
        let count = text.utf8.count
        var cur = min(max(0, offset), count)
        let utf8 = text.utf8
        while cur > 0 && cur < count {
            let idx = utf8.index(utf8.startIndex, offsetBy: cur)
            if utf8[idx] & 0xC0 != 0x80 { break }
            cur -= 1
        }
        return cur
    }

    /// Returns `true` iff `icon` starts at a valid scalar boundary before a non-empty word
    /// and does not collide with an existing `InlineIcon` or `PillChip`.
    public static func canPlace(_ icon: InlineIcon, in text: String, existing: [InlineIcon], pills: [PillChip] = []) -> Bool {
        let count = text.utf8.count
        guard icon.byteOffset >= 0, icon.byteOffset < count, isUTF8Boundary(icon.byteOffset, in: text) else {
            return false
        }
        let wLen = wordByteLength(startingAt: icon.byteOffset, in: text)
        guard wLen > 0 else { return false }
        let end = icon.byteOffset + wLen
        if existing.contains(where: { $0.byteOffset == icon.byteOffset }) {
            return false
        }
        if pills.contains(where: { $0.range.lowerBound < end && icon.byteOffset < $0.range.upperBound }) {
            return false
        }
        return true
    }

    /// Computes UTF-8 byte length of the whitespace-delimited word starting at `byteOffset`.
    public static func wordByteLength(startingAt byteOffset: Int, in text: String) -> Int {
        let utf8 = text.utf8
        guard byteOffset >= 0, byteOffset < utf8.count, isUTF8Boundary(byteOffset, in: text) else {
            return 0
        }
        let startIdx = utf8.index(utf8.startIndex, offsetBy: byteOffset)
        var endIdx = startIdx
        while endIdx < text.endIndex {
            let scalar = text.unicodeScalars[endIdx]
            if scalar.properties.isWhitespace {
                break
            }
            endIdx = text.unicodeScalars.index(after: endIdx)
        }
        return text.utf8.distance(from: startIdx, to: endIdx)
    }

    /// Strips any `\u{FFFC}` inline-icon placeholder scalars so clipboard copy emits pure text (`pills.rs:51`).
    public static func copyablePlainText(from displayText: String) -> String {
        guard displayText.unicodeScalars.contains(where: { $0.value == 0xFFFC }) else {
            return displayText
        }
        var out = ""
        out.unicodeScalars.reserveCapacity(displayText.unicodeScalars.count)
        for s in displayText.unicodeScalars where s.value != 0xFFFC {
            out.unicodeScalars.append(s)
        }
        return out
    }

    /// Computes placed inline icon rects and layout size using `TextSystem` (`pills.rs:47-56`).
    /// Keeps inline icons glued to the following URL/word using U+2060 WORD JOINER (`pill_chips.rs`, upstream #2498).
    public static func nonBreakingWrappedText(_ text: String, iconOffsets: [Int]) -> String {
        guard !iconOffsets.isEmpty, !text.isEmpty else { return text }
        let sorted = Set(iconOffsets.filter { $0 >= 0 && $0 < text.utf8.count && isUTF8Boundary($0, in: text) }).sorted()
        guard !sorted.isEmpty else { return text }
        var out = ""
        out.reserveCapacity(text.utf8.count + sorted.count * 3)
        var cursor = text.utf8.startIndex
        var bytePos = 0
        for off in sorted {
            let nextIdx = text.utf8.index(cursor, offsetBy: off - bytePos)
            out.append(contentsOf: text[cursor..<nextIdx])
            out.unicodeScalars.append("\u{2060}") // WORD JOINER prevents line break between icon & URL
            cursor = nextIdx
            bytePos = off
        }
        out.append(contentsOf: text[cursor..<text.utf8.endIndex])
        return out
    }

    /// Computes fractional device-pixel layout metrics (width, ascent, descent, vertical rise) for a
    /// replaced `InlineImage` pill (`07bf8c5d3`, `e08594ce7`).
    internal static func includeInlineHeight(
        _ image: InlineImage, scale: Float, baselinePx: Float, lineHeightPx: Float,
        growth: inout (over: Float, under: Float)
    ) {
        let m = inlineImageMetrics(image, scale: scale)
        let above = m.ascentPx + m.risePx
        let below = m.descentPx - m.risePx
        if above.isFinite { growth.over = max(growth.over, above - baselinePx) }
        if below.isFinite { growth.under = max(growth.under, below - (lineHeightPx - baselinePx)) }
    }

    public static func inlineImageMetrics(
        _ image: InlineImage,
        scale: Float
    ) -> (widthPx: Float, ascentPx: Float, descentPx: Float, risePx: Float, bleedPx: Float) {
        let s = max(scale, 0.0625)
        let widthPx = max(0, image.width * s)
        let ascentPx = max(0, image.ascent * s)
        let descentPx = max(0, image.descent * s)
        let risePx = image.rise * s
        let bleedPx = max(0, image.bleed * s)
        return (widthPx, ascentPx, descentPx, risePx, bleedPx)
    }

    public static func layout(
        text: String,
        icons: [InlineIcon],
        style: TextStyle,
        maxWidth: Float?,
        textSystem: TextSystem = TextSystem(),
        pixelScale: Float = 1.0
    ) -> (size: Vec2, placed: [PlacedInlineIcon]) {
        let chips = icons.compactMap { icon -> PillChip? in
            let wLen = wordByteLength(startingAt: icon.byteOffset, in: text)
            guard wLen > 0 else { return nil }
            return PillChip(
                icon.byteOffset..<(icon.byteOffset + wLen),
                style: PillStyle(background: nil, color: icon.color, pad: 0, gap: icon.gap).inlineControls(icon),
                icon: icon.bareDescriptor,
                isBare: true,
                bareGap: icon.gap,
                bareRadius: icon.radius,
                bareImage: icon.image,
                pillPixels: icon.pixels,
                label: icon.label,
                help: icon.help
            )
        }
        let shaped = textSystem.shape(
            text: text,
            spans: nil,
            pills: chips,
            style: style,
            maxWidth: maxWidth,
            pixelScale: pixelScale,
            emitGlyphs: false
        )
        let lh = max(1.0, shaped.lineHeight)
        var placed: [PlacedInlineIcon] = []
        for quad in shaped.inlineIcons {
            let lineIdx = max(0, Int(floor(quad.rect.y / lh)))
            let iconDef: InlineIcon
            if let pixels = quad.pixelSource {
                iconDef = InlineIcon(image: pixels, size: quad.rect.z, gap: quad.pill.bareGap,
                                     radius: quad.cornerRadius, label: quad.pill.label, help: quad.pill.help)
            } else if let img = quad.image {
                iconDef = InlineIcon(image: img, size: quad.rect.z, gap: quad.pill.bareGap, radius: quad.cornerRadius)
            } else {
                iconDef = InlineIcon(
                    byteOffset: quad.pill.range.lowerBound,
                    icon: quad.icon ?? SVGIcon(paths: []),
                    size: quad.rect.z,
                    color: quad.color,
                    gap: quad.pill.bareGap,
                    radius: quad.cornerRadius
                )
            }
            placed.append(PlacedInlineIcon(
                inlineIcon: iconDef,
                byteOffset: quad.pill.range.lowerBound,
                lineIndex: lineIdx,
                rect: MotionRect.fromXYWH(quad.rect.x, quad.rect.y, quad.rect.z, quad.rect.w),
                reservedWidth: quad.rect.z + quad.pill.bareGap
            ))
        }
        return (shaped.size, placed)
    }
}

/// Builds a rich text element from a base string and authored byte-ranged spans (`rune::el::rich`).
public func rich<State>(_ content: String, _ spans: [RichSpan] = []) -> El<State> {
    var node = El<State>(direction: .row)
    node.role = .text
    node.plainText = content
    node.runtimeExtras["richSpanDefs"] = spans
    node.richSpans = RichSpanFlattener.flatten(spans, in: content, base: node.textStyle)
    return node
}

extension El {
    private static func rebuildRichSpans(
        content: String,
        authoredSpans: [RichSpan],
        pills: [PillChip],
        base: TextStyle
    ) -> [TextSpan] {
        var combined = authoredSpans
        for pill in pills where !pill.isBare {
            var span = RichSpan(pill.range)
            if let fg = pill.style.color { span = span.color(fg) }
            if pill.style.bold { span = span.bold() }
            if pill.style.italic { span = span.italic(true) }
            if pill.style.mono { span = span.mono(true) }
            combined.append(span)
        }
        return RichSpanFlattener.flatten(combined, in: content, base: base)
    }

    /// Set byte-ranged styles on static text, preserving pills, or decorate an input without
    /// changing its edit history.
    public func spans(_ newSpans: [RichSpan]) -> Self {
        applyingSpans(newSpans, proof: .uncertified, share: false)
    }

    internal func applyingSpans(_ newSpans: [RichSpan], proof: SpanProof, share: Bool) -> Self {
        if handlers.editLens != nil { return decorations(newSpans) }
        var copy = self
        copy.runtimeExtras["richSpanDefs"] = newSpans
        let content = copy.plainText ?? copy.richSpans?.map(\.text).joined() ?? ""
        let pills = copy.pillChips
        if share, !newSpans.isEmpty, pills.isEmpty, proof.isSortedDisjoint || spansAlreadyFlat(newSpans) {
            copy.runtimeExtras["richSpansShared"] = true
            copy.richSpans = RichSpanFlattener.flattenSorted(newSpans, in: content, base: copy.textStyle)
            if proof.isPaintOnlyAndDisjoint && !copy.textStyle.italic && copy.textStyle.family != .monospace {
                copy.runtimeExtras["paragraphSpanProof"] = proof
            }
        } else {
            copy.runtimeExtras.removeValue(forKey: "richSpansShared")
            copy.richSpans = Self.rebuildRichSpans(
                content: content, authoredSpans: newSpans, pills: pills, base: copy.textStyle
            )
        }
        return copy
    }

    /// Enables or disables justified paragraph alignment for wrapped text (`El::justify`).
    public func justify(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.textStyle = textStyle.justify(enabled)
        return copy
    }

    /// Choose all line breaks together, allowing spaces to shrink or stretch.
    public func justifyTotalFit() -> Self {
        var copy = self
        copy.textStyle = textStyle.justifyTotalFit()
        return copy
    }

    /// Draws `byteRange` of a static `text`/`rich` element as a rounded pill (`crates/rune/src/el/pills.rs:22`).
    /// Empty, overlapping, out-of-bounds, or non-char-boundary ranges, and text fields, are skipped.
    public func pill(_ byteRange: Range<Int>, _ style: PillStyle = .default, icon: BareIcon? = nil) -> Self {
        let chip = PillChip(byteRange, style: style, icon: icon)
        return pills([chip])
    }

    /// Draws several `(range, style)` pill chips (`crates/rune/src/el/pills.rs:27`).
    public func pills(_ items: [(Range<Int>, PillStyle)]) -> Self {
        pills(items.map { PillChip($0.0, style: $0.1) })
    }

    /// Applies multiple validated `PillChip` entries, skipping invalid, non-boundary, overlapping, or field targets.
    public func pills(_ items: [PillChip]) -> Self {
        var copy = self
        // Ignore static pills on editable text fields (`pills.rs:28`).
        guard !copy.hasEditLens else { return copy }
        let content = copy.plainText ?? copy.richSpans?.map(\.text).joined() ?? ""
        let len = content.utf8.count
        guard len > 0 else { return copy }

        var chips = copy.pillChips
        var changed = false
        for item in items {
            let s = item.range.lowerBound
            let e = item.range.upperBound
            let valid = s >= 0 && s < e && e <= len
                && InlineIconLayout.isUTF8Boundary(s, in: content)
                && InlineIconLayout.isUTF8Boundary(e, in: content)
            guard valid else { continue }
            guard !chips.contains(where: { $0.range.lowerBound < e && s < $0.range.upperBound }) else {
                continue
            }
            let at = chips.partitionPoint { $0.range.lowerBound < s }
            chips.insert(item, at: at)
            changed = true
        }
        guard changed else { return copy }

        copy.runtimeExtras["pillChips"] = chips
        let authoredSpans: [RichSpan]
        if let colors = copy.compactColors {
            authoredSpans = colors.map { $0.toSpan() }
            copy.runtimeExtras["richSpanDefs"] = authoredSpans
        } else {
            authoredSpans = (copy.runtimeExtras["richSpanDefs"] as? [RichSpan]) ?? []
        }
        if !authoredSpans.isEmpty || chips.contains(where: { !$0.isBare && ($0.style.color != nil || $0.style.bold || $0.style.italic || $0.style.mono) }) {
            copy.richSpans = Self.rebuildRichSpans(
                content: content,
                authoredSpans: authoredSpans,
                pills: chips,
                base: copy.textStyle
            )
        }
        return copy
    }

    /// Places an `InlineIcon` before UTF-8 byte `byteOffset` (`crates/rune/src/el/pills.rs:57`).
    public func inlineIcon(at byteOffset: Int, _ icon: InlineIcon) -> Self {
        var copy = self
        guard !copy.hasEditLens else { return copy }
        let content = copy.plainText ?? copy.richSpans?.map(\.text).joined() ?? ""
        let len = content.utf8.count
        guard byteOffset >= 0, byteOffset < len, InlineIconLayout.isUTF8Boundary(byteOffset, in: content) else {
            return copy
        }
        let wordLen = InlineIconLayout.wordByteLength(startingAt: byteOffset, in: content)
        guard wordLen > 0 else { return copy }
        let end = byteOffset + wordLen

        var chips = copy.pillChips
        guard !chips.contains(where: { $0.range.lowerBound < end && byteOffset < $0.range.upperBound }) else {
            return copy
        }
        var placedIcon = icon
        placedIcon.byteOffset = byteOffset
        var bareIcons = copy.inlineIcons
        let iconIdx = bareIcons.partitionPoint { $0.byteOffset < byteOffset }
        bareIcons.insert(placedIcon, at: iconIdx)
        copy.runtimeExtras["inlineIcons"] = bareIcons

        let chip = PillChip(
            byteOffset..<end,
            style: PillStyle(background: nil, color: icon.color, pad: 0, gap: icon.gap).inlineControls(icon),
            icon: icon.bareDescriptor,
            isBare: true,
            bareGap: icon.gap,
            bareRadius: icon.radius,
            bareImage: icon.image,
            pillPixels: icon.pixels,
            label: icon.label,
            help: icon.help
        )
        let chipIdx = chips.partitionPoint { $0.range.lowerBound < byteOffset }
        chips.insert(chip, at: chipIdx)
        copy.runtimeExtras["pillChips"] = chips
        return copy
    }

    /// Convenience overload matching earlier SVG inline icon calls (`El.inlineIcon(at:svg:size:color:gap:)`).
    public func inlineIcon(
        at byteOffset: Int,
        _ svg: SVGIcon,
        size: Float? = nil,
        color: Color? = nil,
        gap: Float = 4.0
    ) -> Self {
        let resolvedSize = max(1.0, size ?? (textStyle.size * 0.9))
        return inlineIcon(
            at: byteOffset,
            InlineIcon(byteOffset: byteOffset, icon: svg, size: resolvedSize, color: color ?? textColor, gap: gap)
        )
    }

    /// Inline icons anchored inside this element.
    public var inlineIcons: [InlineIcon] {
        runtimeExtras["inlineIcons"] as? [InlineIcon] ?? []
    }

    /// Pill chips (including bare inline icons) attached to this element.
    public var pillChips: [PillChip] {
        runtimeExtras["pillChips"] as? [PillChip] ?? []
    }
}

private extension Array {
    func partitionPoint(where predicate: (Element) -> Bool) -> Int {
        var lo = 0
        var hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if predicate(self[mid]) {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }
}

/// A sampled image has both frame-specific atlas coordinates and the
/// fitted rectangle used for the current presentation.
internal struct InlinePixels {
    let rect: SIMD4<Float>
    let region: ImageAtlasRegion
    let size: SIMD2<Float>
    let flags: UInt32
}

/// Byte positions come from the displayed pills, including any elision.
/// Static labels and text fields have no reveal clock and avoid this work.
internal struct InlineReveal {
    let phase: WordRevealFade
    let time: Double
    let pills: [PillChip]

    init?(_ phase: WordRevealFade?, time: Double, pills: [PillChip], elided: TextElision?) {
        guard let phase, !pills.isEmpty else { return nil }
        self.phase = phase
        self.time = time
        self.pills = elided?.pills(pills) ?? pills
    }

    func alpha(_ index: Int) -> Float {
        guard pills.indices.contains(index) else { return 1 }
        return phase.alpha(atUTF8Byte: UInt32(clamping: pills[index].range.lowerBound), now: time)
    }
}

extension TextSystem {
    /// An authored colour SVG belongs in the image atlas. The mask atlas
    /// represents coverage alone and would turn all its fills into one tint.
    internal func inlineColorImage(_ svg: SVGIcon, pixels: Int, color: Color) -> RGBA8Atlas? {
        guard iconKind(svg) == .color,
              let mip = colorIcons.rasterize(svg, pixelSize: pixels, currentColor: color)?.mips.first,
              mip.width > 0, mip.height > 0 else { return nil }
        return RGBA8Atlas(width: Int(mip.width), height: Int(mip.height), texels: Array(mip.rgba))
    }

    /// Emits shaped background boxes, pill chip backgrounds/rings/icons, bare inline icons, and underlines/strikethroughs.
    ///
    /// Upright at its own size, each decoration rounds to whole device pixels where it lands, as
    /// `decorations.rs` rounds them at their absolute place, against its line's baseline as the
    /// glyphs round it (`roundedBaselines`, #935); a glide (`glideOffPx`, device px from where the
    /// text lays out to where it is) moves them after. An underline's edges always come from
    /// `underline_edges` (`decorations.rs:134`, #963).
    /// Returns `true` when any pill or bare inline icon in `pills` is a live monochrome SMIL animation
    /// at `(t, mountTime(icon))`, used by `El.cache` liveness checks (`cache_layer.rs`).
    internal func hasLiveAnimatedIcon(in pills: [PillChip], at t: Double, mountTime: (SVGIcon) -> Double) -> Bool {
        guard hasAnimatedIcons else { return false }
        for pill in pills {
            if let svg = pill.icon?.svg, iconAnimLive(svg, at: t, mountTime: mountTime(svg)) {
                return true
            }
        }
        return false
    }

    internal func emitTextDecorationsAndPills(
        shaped: ShapedText,
        textOriginX: Float,
        textOriginY: Float,
        scaleVec: Vec2,
        pxScale: Float,
        defaultTextColor: Color,
        localAlpha: Float,
        srgbBlend: Bool,
        devClip: SIMD4<Float>,
        rot: Float,
        spanRadius: Float = TextDecorations.spanRadius,
        backgroundRings: [Int: TextRing] = [:],
        roundedBaselines: [Float] = [],
        glideOffPx: SIMD2<Float> = .zero,
        reveal: InlineReveal? = nil,
        restingImage: Bool = false,
        placePixels: ((Pixels, SIMD4<Float>) -> InlinePixels?)? = nil,
        insertImage: (RGBA8Atlas) -> ImageAtlasRegion,
        glyphPage: (Int, UInt16) -> Void = { _, _ in },
        emitInlineIcon: ((SVGIcon, Int, SIMD4<Float>, Color, inout [Primitive]) -> Bool)? = nil,
        emitControlledIcon: ((SVGIcon, Int, SIMD4<Float>, Color, InlineIconPlayback?, inout [Primitive]) -> Bool)? = nil,
        into primitives: inout [Primitive]
    ) {
        let place = TextDecorationPlacement(
            shaped: shaped,
            textOrigin: SIMD2<Float>(textOriginX, textOriginY),
            scale: SIMD2<Float>(scaleVec.x, scaleVec.y),
            pxScale: pxScale,
            roundedBaselines: roundedBaselines,
            glideOffPx: glideOffPx
        )
        for (index, (bgRect, bgColor)) in shaped.backgrounds.enumerated() {
            let col = bgColor.scaleAlpha(localAlpha).simd4(srgb: srgbBlend)
            let ring = backgroundRings[index]
            let border = ring?.color.scaleAlpha(localAlpha).simd4(srgb: srgbBlend) ?? .zero
            if col.w <= 0.0005 && border.w <= 0.0005 { continue }
            let clampedRadius = min(max(0, spanRadius), bgRect.w * 0.5)
            primitives.append(.roundedRect(
                rect: place.edges(bgRect),
                radii: SIMD4<Float>(repeating: clampedRadius * pxScale),
                fill: col,
                borderColor: border,
                borderWidth: (ring?.width ?? 0) * pxScale,
                clip: devClip,
                turn: rot
            ))
        }

        func emitIcon(_ svg: SVGIcon, rect: SIMD4<Float>, color: Color, opacity: Float, playback: InlineIconPlayback?) {
            guard opacity > 0.0005 else { return }
            let size = min(rect.z, rect.w) * pxScale
            guard size.isFinite, size > 0 else { return }
            let px = max(4, Int(min(8192, size).rounded()))
            let dst = place.origin(rect)
            if let atlas = inlineColorImage(svg, pixels: px, color: color) {
                let region = insertImage(atlas)
                primitives.append(.image(rect: dst, radii: .zero, uv: region.edges,
                    tint: Color.white.scaleAlpha(opacity * localAlpha).simd4(srgb: srgbBlend),
                    clip: devClip, turn: rot, page: region.page))
                return
            }
            let tint = color.scaleAlpha(opacity)
            if emitControlledIcon?(svg, px, dst, tint, playback, &primitives) == true || emitInlineIcon?(svg, px, dst, tint, &primitives) == true { return }
            let entry = glyphAtlas.rasterizeIcon(svg, pixelSize: px)
            glyphPage(primitives.count, entry.page)
            primitives.append(.glyph(rect: dst, uv: entry.uv,
                color: tint.scaleAlpha(localAlpha).simd4(srgb: srgbBlend), gamma: 1.0, clip: devClip, turn: rot))
        }

        for chip in shaped.pillChips {
            let fade = reveal?.alpha(chip.pillIndex) ?? 1
            guard fade > 0.0005 else { continue }
            let chipCol = (chip.background ?? Color(r: 0.22, g: 0.25, b: 0.32, a: 0.22))
                .scaleAlpha(localAlpha * fade).simd4(srgb: srgbBlend)
            let ringCol = chip.ring.map { $0.color.scaleAlpha(localAlpha * fade).simd4(srgb: srgbBlend) } ?? .zero
            let ringW = (chip.ring?.width ?? 0) * pxScale
            primitives.append(.roundedRect(
                rect: place.edges(chip.rect),
                radii: SIMD4<Float>(repeating: chip.cornerRadius * pxScale),
                fill: chipCol,
                borderColor: ringCol,
                borderWidth: ringW,
                clip: devClip,
                turn: rot
            ))
            if let svg = chip.icon, let ir = chip.iconRect {
                emitIcon(svg, rect: ir, color: chip.iconColor ?? defaultTextColor, opacity: fade, playback: chip.playback)
            }
        }

        for inline in shaped.inlineIcons {
            if let pixels = inline.pixelSource, let placePixels {
                guard let image = placePixels(pixels, place.origin(inline.rect)) else { continue }
                let radius = min(inline.cornerRadius * pxScale * min(scaleVec.x, scaleVec.y),
                                 min(image.rect.z, image.rect.w) * 0.5)
                primitives.append(.image(rect: image.rect, radii: SIMD4(repeating: radius),
                    uv: image.region.edges, tint: Color.white.scaleAlpha(localAlpha).simd4(srgb: srgbBlend),
                    clip: devClip, turn: rot, page: image.region.page, flags: image.flags))
            } else if let img = inline.image, img.width > 0, img.height > 0 {
                let box = place.origin(inline.rect)
                let rect = PixelSnap.translatedInlineImageRect(
                    at: SIMD2(box.x, box.y), glide: glideOffPx, drawn: SIMD2(box.z, box.w),
                    size: SIMD2(Float(img.width), Float(img.height)), resting: restingImage)
                let region = insertImage(img)
                let radius = min(inline.cornerRadius * pxScale * min(scaleVec.x, scaleVec.y),
                                 min(rect.z, rect.w) * 0.5)
                primitives.append(.image(
                    rect: rect, radii: SIMD4(repeating: radius), uv: region.edges,
                    tint: Color.white.scaleAlpha(localAlpha).simd4(srgb: srgbBlend),
                    clip: devClip, turn: rot, page: region.page))
            } else if let svg = inline.icon {
                emitIcon(svg, rect: inline.rect, color: inline.color ?? defaultTextColor,
                         opacity: reveal?.alpha(inline.pillIndex) ?? 1, playback: InlineIconPlayback(inline.pill))
            }
        }

        let lineColor = defaultTextColor.scaleAlpha(localAlpha).simd4(srgb: srgbBlend)
        let colored = shaped.underlineColors.count == shaped.underlines.count
        for (i, u) in shaped.underlines.enumerated() {
            // `Span::underline` colour (89c85b2aa), else the text colour.
            let fill = colored ? (shaped.underlineColors[i]?.scaleAlpha(localAlpha).simd4(srgb: srgbBlend) ?? lineColor) : lineColor
            guard fill.w > 0.0005 else { continue }
            primitives.append(.roundedRect(
                rect: place.underline(u, lineEndPt: i < shaped.underlineLineEndsPt.count ? shaped.underlineLineEndsPt[i] : nil),
                fill: fill,
                clip: devClip,
                turn: rot
            ))
        }
        if lineColor.w > 0.0005 {
            for st in shaped.strikethroughs {
                primitives.append(.roundedRect(
                    rect: place.line(st),
                    fill: lineColor,
                    clip: devClip,
                    turn: rot
                ))
            }
        }
    }
}
