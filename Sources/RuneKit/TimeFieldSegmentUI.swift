import Foundation
import Rune

// Shared visual rendering for segmented spinbutton slots and separators in `TimeField`,
// `DateTimeField`, and `DateField` (`crates/rune-kit-core/src/controls/time_field/segment_ui.rs`).

private final class TimeFieldIdCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var next: UInt64 = 1

    func take() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let id = next
        next &+= 1
        return id
    }
}

private let timeFieldIds = TimeFieldIdCounter()

/// Allocates a unique per-instance ID so multiple fields in the same window keep distinct
/// segment keys for `Tx.focus` navigation.
internal func nextFieldId() -> UInt64 {
    timeFieldIds.take()
}

/// Builds the segment key for a field prefix and segment suffix.
public func segKey(_ prefix: String, _ suffix: String) -> String {
    "\(prefix)-\(suffix)"
}

/// Formatted display text and assistive-technology range/value metadata for one segment.
internal struct FormattedSegment: Sendable, Equatable {
    var display: String
    var placeholder: Bool
    /// `(value, min, max, step)`.
    var range: SegmentRange?
    var a11yValue: String

    /// Apply the same civil date bounds and placeholder policy in both
    /// date-only and combined fields. Typed digits take precedence over slots.
    static func date(
        _ segment: DateSegment, year: Int32?, month: UInt8?, day: UInt8?,
        maxDay: UInt8, typing: (UInt32, UInt8)?, labels: DateLabels?
    ) -> Self {
        let value: UInt32?
        let low: Double, high: Double, fallback: Double
        switch segment {
        case .year:
            value = year.map(UInt32.init)
            low = Double(dateValueMinYear)
            high = Double(dateValueMaxYear)
            fallback = Double(dateTimeDefaultStepYear)
        case .month:
            value = month.map(UInt32.init)
            (low, high, fallback) = (1, 12, 1)
        case .day:
            value = day.map(UInt32.init)
            (low, high, fallback) = (1, Double(maxDay), 1)
        }
        if let current = typing?.0 ?? value {
            let display = segment == .year ? timeFieldPad4(current) : timeFieldPad2(current)
            return Self(display: display, placeholder: false,
                        range: SegmentRange(Double(current), low, high, 1), a11yValue: display)
        }
        let empty = labels?.datePlaceholder(segment) ?? (segment == .year ? "----" : "--")
        return Self(display: empty, placeholder: true, range: SegmentRange(fallback, low, high, 1),
                    a11yValue: labels?.emptyValue ?? "empty")
    }
}

/// `(value, min, max, step)` spinbutton range metadata.
public struct SegmentRange: Sendable, Equatable {
    public var value: Double
    public var min: Double
    public var max: Double
    public var step: Double

    public init(_ value: Double, _ min: Double, _ max: Double, _ step: Double) {
        self.value = value
        self.min = min
        self.max = max
        self.step = step
    }
}

/// Visual slots shared by the three segmented fields.
struct SegmentSlots<State, Segment: FieldSegment> {
    var container: El<State>?
    var segments: El<State>?
    var leading: El<State>?
    var trailing: El<State>?
    var divider: El<State>?
    var render: ((SegmentState<Segment>) -> El<State>)?
    var dateSeparator: ((String) -> El<State>)?
    var timeSeparator: ((TimeSeparator) -> El<State>)?
    var pickerButton: ((PickerButtonState) -> El<State>)?

    func rowElement() -> El<State> {
        let result = segments ?? row()
        return result.keyId == nil ? result.key("segments") : result
    }

    func dateSep(_ glyph: String) -> El<State> {
        dateSeparator?(glyph) ?? text(glyph).unselectable().a11yHidden()
    }

    func timeSep(_ segment: TimeSegment) -> El<State> {
        let kind: TimeSeparator = segment == .period ? .space : .colon
        if let timeSeparator { return timeSeparator(kind) }
        return kind == .space ? el().a11yHidden() : text(":").unselectable().a11yHidden()
    }

    mutating func style(
        _ kit: Kit, large: Bool, textStyle: TextStyle?, height: Float?, width: Float?,
        plain: Bool, state: ControlVisualState, invalid: Bool, picker: Bool, date: Bool,
        icon: SVGIcon?, segmentWidth: @escaping (Segment) -> Float
    ) {
        let disabled = state == .disabled
        let (style, h, ink, hint) = segmentFieldColorsAndHeight(
            kit, large: large, style: textStyle, height: height, plain: plain, visualState: state, showInvalid: invalid
        )
        let padding = kit.fieldMetrics().paddingX
        if container == nil {
            let frame: El<State> = row().h(h).pl(padding).pr(picker ? 4 : padding).gap(6).centerY()
            container = width.map { frame.w($0) } ?? frame.wFull()
        }
        if segments == nil {
            let strip: El<State> = row().centerY().gap(1)
            segments = date ? strip.grow().shrink().minW(0) : strip
        }
        if let icon, leading == nil { leading = segmentLeadingIcon(kit, icon, size: 14) }
        if date, divider == nil { divider = segmentSectionDivider(kit) }
        if dateSeparator == nil {
            dateSeparator = { segmentSeparator(kit, $0, style, disabled: disabled) }
        }
        if timeSeparator == nil {
            timeSeparator = { kind in
                kind == .space ? el().w(4).a11yHidden() : segmentSeparator(kit, ":", style, disabled: disabled)
            }
        }
        if pickerButton == nil {
            pickerButton = { styledCalendarButton(kit, height: h, disabled: $0.disabled) }
        }
        if render == nil {
            render = { part in
                var fg = part.placeholder ? hint : ink
                var frame: El<State> = row().minW(kit.textSize(segmentWidth(part.segment)))
                    .px(3).py(1).center().rounded(kit.radius.xs)
                if !part.disabled {
                    frame = frame.noFocusRing()
                    if part.active {
                        if let highlight = kit.forced {
                            frame = frame.bg(highlight)
                            fg = kit.c.bgBase
                        } else { frame = frame.bg(kit.selection()) }
                    } else { frame = frame.hover(kit.c.hover) }
                }
                return frame.child(text(part.display).font(style).color(fg).unselectable().a11yHidden())
            }
        }
    }
}

/// Applies the same semantics after a default, styled or custom slot has
/// rendered. The optional binding is read at event time.
struct SegmentFieldParts<State, Model: SegmentEditor> {
    typealias Segment = Model.Segment
    let slots: SegmentSlots<State, Segment>
    let prefix: String
    let active: Segment?
    let invalid: Bool
    let readOnly: Bool
    let disabled: Bool
    let onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    let wire: SegmentFieldWiring<State, Model>?
    let labels: DateLabels?

    func segment(_ part: Segment, _ format: FormattedSegment) -> El<State> {
        let key = segKey(prefix, part.keySuffix)
        let name = labels.map(part.label(with:)) ?? part.label
        let info = SegmentState(
            segment: part, key: key, label: name, display: format.display, placeholder: format.placeholder,
            active: !disabled && active == part, invalid: invalid, readOnly: readOnly, disabled: disabled,
            range: format.range, a11yValue: format.a11yValue
        )
        let visual = slots.render?(info) ?? row().child(text(format.display).unselectable().a11yHidden())
        var value = visual.key(key).role(.spinbutton).a11yValue(format.a11yValue)
            .invalid(invalid).readOnly(readOnly).disabled(disabled)
        if value.a11yLabel.flatMap(kitNonblank) == nil { value = value.label(name) }
        if let range = format.range {
            value = value.rangeValue(range.value, min: range.min, max: range.max).rangeStep(range.step)
        }
        if !disabled { value = value.focusable().hit() }
        if let wire { return wire.bindSegment(value, part) }
        if !disabled, let onKey { return value.onKey(onKey) }
        return value
    }

    func finish(
        _ field: El<State>, key: String?, label: String?, description: String?,
        trailing: El<State>?, onFocus: ((inout State, Bool, inout Tx) -> Void)?
    ) -> El<State> {
        var frame = (slots.container ?? row()).role(.group).invalid(invalid).disabled(disabled)
        if let key, frame.keyId == nil { frame = frame.key(key) }
        if let label = label.flatMap(kitNonblank) { frame = frame.label(label) }
        if let desc = description.flatMap(kitNonblank) { frame = frame.description(desc) }
        if let leading = slots.leading { frame = frame.child(leading) }
        frame = frame.child(field)
        if let trailing { frame = frame.child(trailing) }
        if let wire { return wire.bindContainer(frame, onFocusChange: onFocus) }
        if !disabled, let onFocus { return frame.onFocusWithinChange(onFocus) }
        return frame
    }
}

internal func segmentSeparator<State>(_ k: Kit, _ glyph: String, _ style: TextStyle, disabled: Bool) -> El<State> {
    let color = disabled ? k.c.textFaint : k.c.textMuted
    return text(glyph).font(style).color(color).unselectable().a11yHidden()
}

/// Builds a subtle vertical divider between the date and time sections of `DateTimeField`.
internal func segmentSectionDivider<State>(_ k: Kit) -> El<State> {
    el().key("divider").w(1.0).h(k.textSize(14)).mx(4.0).bg(k.c.borderMuted).selfCenter().a11yHidden()
}

/// Builds a decorative leading icon inside the field box.
internal func segmentLeadingIcon<State>(_ k: Kit, _ glyph: SVGIcon, size: Float) -> El<State> {
    el().key("leading").center().child(icon(glyph, size: k.textSize(size)).color(k.c.iconMuted)).a11yHidden()
}

/// Computes resolved field height and text ink/hint colors matching `TextInput` and `NumberField`.
internal func segmentFieldColorsAndHeight(
    _ k: Kit,
    large: Bool,
    style: TextStyle?,
    height: Float?,
    plain: Bool,
    visualState: ControlVisualState,
    showInvalid: Bool
) -> (style: TextStyle, height: Float, ink: Color, hint: Color) {
    let c = k.c
    let disabled = visualState == .disabled
    let red = showInvalid && !disabled && (k.invalidText || plain)
    let ink = red ? c.danger.fg : c.textBase
    let hint = red ? c.danger.fg : k.fieldPlaceholderColor()
    let resolved = style ?? k.ty.uiCompact
    let m = k.fieldMetrics()
    let base = large ? m.largeHeight : m.height
    let linePx = resolved.linePx()
    let h = height.map { Swift.max($0, linePx) } ?? Swift.max(base, linePx + 12.0)
    return (resolved, h, ink, hint)
}
