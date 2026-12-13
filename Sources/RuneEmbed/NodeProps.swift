public struct NodeProps: Sendable, Equatable, Codable {
    public var w: Float?
    public var h: Float?
    @DefaultFalse public var wFull: Bool = false
    @DefaultFalse public var hFull: Bool = false
    @DefaultFalse public var wFit: Bool = false
    @DefaultFalse public var hFit: Bool = false
    public var wFrac: Float?
    public var hFrac: Float?
    public var minW: Float?
    public var maxW: Float?
    public var minH: Float?
    public var maxH: Float?
    public var grow: Float?
    public var shrink: Float?
    public var aspectRatio: Float?
    public var pad: Float?
    public var px: Float?
    public var py: Float?
    public var pt: Float?
    public var pr: Float?
    public var pb: Float?
    public var pl: Float?
    public var mt: Float?
    public var mr: Float?
    public var mb: Float?
    public var ml: Float?
    public var gap: Float?
    @DefaultFalse public var flexWrap: Bool = false
    public var alignItems: ItemsAlign?
    public var justify: Justify?
    public var absolute: SIMD2<Float>?
    public var fill: ColorSpec?
    public var radius: Float?
    public var corners: SIMD4<Float>?
    public var borderWidth: Float?
    public var borderColor: ColorSpec?
    public var opacity: Float?
    public var clip: ClipMode?
    public var cursor: CursorKind?
    public var scroll: ScrollMode?
    public var text: String?
    public var fontSize: Float?
    public var fontWeight: Float?
    public var lineHeight: Float?
    public var tracking: Float?
    @DefaultFalse public var mono: Bool = false
    @DefaultFalse public var italic: Bool = false
    public var color: ColorSpec?
    public var textAlign: TextAlign?
    @DefaultFalse public var wrapText: Bool = false
    @DefaultFalse public var truncate: Bool = false
    public var maxLines: UInt?
    @DefaultFalse public var selectable: Bool = false
    public var value: String?
    public var ackSeq: UInt64?
    public var placeholder: String?
    public var placeholderColor: ColorSpec?
    public var caretColor: ColorSpec?
    public var selectionColor: ColorSpec?
    @DefaultFalse public var singleLine: Bool = false
    @DefaultFalse public var secure: Bool = false
    @DefaultFalse public var readOnly: Bool = false
    public var maxLen: UInt?
    public var inputMode: InputModeKind?
    @DefaultFalse public var onPress: Bool = false
    @DefaultFalse public var onDoublePress: Bool = false
    @DefaultFalse public var onInput: Bool = false
    @DefaultFalse public var onSubmit: Bool = false
    @DefaultFalse public var onFocus: Bool = false
    @DefaultFalse public var onHover: Bool = false
    @DefaultFalse public var wantRect: Bool = false
    public var focusable: Bool?
    @DefaultFalse public var disabled: Bool = false
    public var label: String?
    public var role: RoleKind?
    public var testId: String?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case w
        case h
        case wFull = "w_full"
        case hFull = "h_full"
        case wFit = "w_fit"
        case hFit = "h_fit"
        case wFrac = "w_frac"
        case hFrac = "h_frac"
        case minW = "min_w"
        case maxW = "max_w"
        case minH = "min_h"
        case maxH = "max_h"
        case grow
        case shrink
        case aspectRatio = "aspect_ratio"
        case pad
        case px
        case py
        case pt
        case pr
        case pb
        case pl
        case mt
        case mr
        case mb
        case ml
        case gap
        case flexWrap = "flex_wrap"
        case alignItems = "align_items"
        case justify
        case absolute
        case fill
        case radius
        case corners
        case borderWidth = "border_width"
        case borderColor = "border_color"
        case opacity
        case clip
        case cursor
        case scroll
        case text
        case fontSize = "font_size"
        case fontWeight = "font_weight"
        case lineHeight = "line_height"
        case tracking
        case mono
        case italic
        case color
        case textAlign = "text_align"
        case wrapText = "wrap_text"
        case truncate
        case maxLines = "max_lines"
        case selectable
        case value
        case ackSeq = "ack_seq"
        case placeholder
        case placeholderColor = "placeholder_color"
        case caretColor = "caret_color"
        case selectionColor = "selection_color"
        case singleLine = "single_line"
        case secure
        case readOnly = "read_only"
        case maxLen = "max_len"
        case inputMode = "input_mode"
        case onPress = "on_press"
        case onDoublePress = "on_double_press"
        case onInput = "on_input"
        case onSubmit = "on_submit"
        case onFocus = "on_focus"
        case onHover = "on_hover"
        case wantRect = "want_rect"
        case focusable
        case disabled
        case label
        case role
        case testId = "test_id"
    }
}

public struct PropsPatch: Sendable, Equatable, Codable {
    public var w: PropChange<Float> = .keep
    public var h: PropChange<Float> = .keep
    public var wFull: Bool?
    public var hFull: Bool?
    public var wFit: Bool?
    public var hFit: Bool?
    public var wFrac: PropChange<Float> = .keep
    public var hFrac: PropChange<Float> = .keep
    public var minW: PropChange<Float> = .keep
    public var maxW: PropChange<Float> = .keep
    public var minH: PropChange<Float> = .keep
    public var maxH: PropChange<Float> = .keep
    public var grow: PropChange<Float> = .keep
    public var shrink: PropChange<Float> = .keep
    public var aspectRatio: PropChange<Float> = .keep
    public var pad: PropChange<Float> = .keep
    public var px: PropChange<Float> = .keep
    public var py: PropChange<Float> = .keep
    public var pt: PropChange<Float> = .keep
    public var pr: PropChange<Float> = .keep
    public var pb: PropChange<Float> = .keep
    public var pl: PropChange<Float> = .keep
    public var mt: PropChange<Float> = .keep
    public var mr: PropChange<Float> = .keep
    public var mb: PropChange<Float> = .keep
    public var ml: PropChange<Float> = .keep
    public var gap: PropChange<Float> = .keep
    public var flexWrap: Bool?
    public var alignItems: PropChange<ItemsAlign> = .keep
    public var justify: PropChange<Justify> = .keep
    public var absolute: PropChange<SIMD2<Float>> = .keep
    public var fill: PropChange<ColorSpec> = .keep
    public var radius: PropChange<Float> = .keep
    public var corners: PropChange<SIMD4<Float>> = .keep
    public var borderWidth: PropChange<Float> = .keep
    public var borderColor: PropChange<ColorSpec> = .keep
    public var opacity: PropChange<Float> = .keep
    public var clip: PropChange<ClipMode> = .keep
    public var cursor: PropChange<CursorKind> = .keep
    public var scroll: PropChange<ScrollMode> = .keep
    public var text: PropChange<String> = .keep
    public var fontSize: PropChange<Float> = .keep
    public var fontWeight: PropChange<Float> = .keep
    public var lineHeight: PropChange<Float> = .keep
    public var tracking: PropChange<Float> = .keep
    public var mono: Bool?
    public var italic: Bool?
    public var color: PropChange<ColorSpec> = .keep
    public var textAlign: PropChange<TextAlign> = .keep
    public var wrapText: Bool?
    public var truncate: Bool?
    public var maxLines: PropChange<UInt> = .keep
    public var selectable: Bool?
    public var value: PropChange<String> = .keep
    public var ackSeq: PropChange<UInt64> = .keep
    public var placeholder: PropChange<String> = .keep
    public var placeholderColor: PropChange<ColorSpec> = .keep
    public var caretColor: PropChange<ColorSpec> = .keep
    public var selectionColor: PropChange<ColorSpec> = .keep
    public var singleLine: Bool?
    public var secure: Bool?
    public var readOnly: Bool?
    public var maxLen: PropChange<UInt> = .keep
    public var inputMode: PropChange<InputModeKind> = .keep
    public var onPress: Bool?
    public var onDoublePress: Bool?
    public var onInput: Bool?
    public var onSubmit: Bool?
    public var onFocus: Bool?
    public var onHover: Bool?
    public var wantRect: Bool?
    public var focusable: PropChange<Bool> = .keep
    public var disabled: Bool?
    public var label: PropChange<String> = .keep
    public var role: PropChange<RoleKind> = .keep
    public var testId: PropChange<String> = .keep

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case w
        case h
        case wFull = "w_full"
        case hFull = "h_full"
        case wFit = "w_fit"
        case hFit = "h_fit"
        case wFrac = "w_frac"
        case hFrac = "h_frac"
        case minW = "min_w"
        case maxW = "max_w"
        case minH = "min_h"
        case maxH = "max_h"
        case grow
        case shrink
        case aspectRatio = "aspect_ratio"
        case pad
        case px
        case py
        case pt
        case pr
        case pb
        case pl
        case mt
        case mr
        case mb
        case ml
        case gap
        case flexWrap = "flex_wrap"
        case alignItems = "align_items"
        case justify
        case absolute
        case fill
        case radius
        case corners
        case borderWidth = "border_width"
        case borderColor = "border_color"
        case opacity
        case clip
        case cursor
        case scroll
        case text
        case fontSize = "font_size"
        case fontWeight = "font_weight"
        case lineHeight = "line_height"
        case tracking
        case mono
        case italic
        case color
        case textAlign = "text_align"
        case wrapText = "wrap_text"
        case truncate
        case maxLines = "max_lines"
        case selectable
        case value
        case ackSeq = "ack_seq"
        case placeholder
        case placeholderColor = "placeholder_color"
        case caretColor = "caret_color"
        case selectionColor = "selection_color"
        case singleLine = "single_line"
        case secure
        case readOnly = "read_only"
        case maxLen = "max_len"
        case inputMode = "input_mode"
        case onPress = "on_press"
        case onDoublePress = "on_double_press"
        case onInput = "on_input"
        case onSubmit = "on_submit"
        case onFocus = "on_focus"
        case onHover = "on_hover"
        case wantRect = "want_rect"
        case focusable
        case disabled
        case label
        case role
        case testId = "test_id"
    }
}

extension NodeProps {
    mutating func apply(_ changes: PropsPatch, applyValue: Bool) {
        changes.w.apply(to: &w)
        changes.h.apply(to: &h)
        if let v = changes.wFull { wFull = v }
        if let v = changes.hFull { hFull = v }
        if let v = changes.wFit { wFit = v }
        if let v = changes.hFit { hFit = v }
        changes.wFrac.apply(to: &wFrac)
        changes.hFrac.apply(to: &hFrac)
        changes.minW.apply(to: &minW)
        changes.maxW.apply(to: &maxW)
        changes.minH.apply(to: &minH)
        changes.maxH.apply(to: &maxH)
        changes.grow.apply(to: &grow)
        changes.shrink.apply(to: &shrink)
        changes.aspectRatio.apply(to: &aspectRatio)
        changes.pad.apply(to: &pad)
        changes.px.apply(to: &px)
        changes.py.apply(to: &py)
        changes.pt.apply(to: &pt)
        changes.pr.apply(to: &pr)
        changes.pb.apply(to: &pb)
        changes.pl.apply(to: &pl)
        changes.mt.apply(to: &mt)
        changes.mr.apply(to: &mr)
        changes.mb.apply(to: &mb)
        changes.ml.apply(to: &ml)
        changes.gap.apply(to: &gap)
        if let v = changes.flexWrap { flexWrap = v }
        changes.alignItems.apply(to: &alignItems)
        changes.justify.apply(to: &justify)
        changes.absolute.apply(to: &absolute)
        changes.fill.apply(to: &fill)
        changes.radius.apply(to: &radius)
        changes.corners.apply(to: &corners)
        changes.borderWidth.apply(to: &borderWidth)
        changes.borderColor.apply(to: &borderColor)
        changes.opacity.apply(to: &opacity)
        changes.clip.apply(to: &clip)
        changes.cursor.apply(to: &cursor)
        changes.scroll.apply(to: &scroll)
        changes.text.apply(to: &text)
        changes.fontSize.apply(to: &fontSize)
        changes.fontWeight.apply(to: &fontWeight)
        changes.lineHeight.apply(to: &lineHeight)
        changes.tracking.apply(to: &tracking)
        if let v = changes.mono { mono = v }
        if let v = changes.italic { italic = v }
        changes.color.apply(to: &color)
        changes.textAlign.apply(to: &textAlign)
        if let v = changes.wrapText { wrapText = v }
        if let v = changes.truncate { truncate = v }
        changes.maxLines.apply(to: &maxLines)
        if let v = changes.selectable { selectable = v }
        changes.placeholder.apply(to: &placeholder)
        changes.placeholderColor.apply(to: &placeholderColor)
        changes.caretColor.apply(to: &caretColor)
        changes.selectionColor.apply(to: &selectionColor)
        if let v = changes.singleLine { singleLine = v }
        if let v = changes.secure { secure = v }
        if let v = changes.readOnly { readOnly = v }
        changes.maxLen.apply(to: &maxLen)
        changes.inputMode.apply(to: &inputMode)
        if let v = changes.onPress { onPress = v }
        if let v = changes.onDoublePress { onDoublePress = v }
        if let v = changes.onInput { onInput = v }
        if let v = changes.onSubmit { onSubmit = v }
        if let v = changes.onFocus { onFocus = v }
        if let v = changes.onHover { onHover = v }
        if let v = changes.wantRect { wantRect = v }
        changes.focusable.apply(to: &focusable)
        if let v = changes.disabled { disabled = v }
        changes.label.apply(to: &label)
        changes.role.apply(to: &role)
        changes.testId.apply(to: &testId)
        if applyValue {
            changes.value.apply(to: &value)
            changes.ackSeq.apply(to: &ackSeq)
        }
    }

    mutating func validateAndSanitize(_ limits: Limits) throws {
        _ = try fill?.toColor()
        _ = try borderColor?.toColor()
        try limits.check(text, "text")
        _ = try color?.toColor()
        try limits.check(value, "value")
        try limits.check(placeholder, "placeholder")
        _ = try placeholderColor?.toColor()
        _ = try caretColor?.toColor()
        _ = try selectionColor?.toColor()
        try limits.check(label, "label")
        try limits.check(testId, "test_id")
        func clean(_ value: Float?) -> Float? {
            guard let value, value.isFinite else { return nil }
            return value == 0 ? 0 : value
        }
        w = clean(w)
        h = clean(h)
        wFrac = clean(wFrac)
        hFrac = clean(hFrac)
        minW = clean(minW)
        maxW = clean(maxW)
        minH = clean(minH)
        maxH = clean(maxH)
        grow = clean(grow)
        shrink = clean(shrink)
        aspectRatio = clean(aspectRatio)
        pad = clean(pad)
        px = clean(px)
        py = clean(py)
        pt = clean(pt)
        pr = clean(pr)
        pb = clean(pb)
        pl = clean(pl)
        mt = clean(mt)
        mr = clean(mr)
        mb = clean(mb)
        ml = clean(ml)
        gap = clean(gap)
        radius = clean(radius)
        borderWidth = clean(borderWidth)
        opacity = clean(opacity).map { min(1, max(0, $0)) }
        fontSize = clean(fontSize)
        fontWeight = clean(fontWeight)
        lineHeight = clean(lineHeight)
        tracking = clean(tracking)
        if let v = absolute, !v.x.isFinite || !v.y.isFinite { absolute = nil }
        if let v = corners, !v.x.isFinite || !v.y.isFinite || !v.z.isFinite || !v.w.isFinite { corners = nil }
        switch clip {
        case .rounded(let r): clip = clean(r).map { .rounded(radius: max(0, $0)) }
        case .soft(let f): clip = clean(f).map { .soft(fade: max(0, $0)) }
        default: break
        }
    }
}
