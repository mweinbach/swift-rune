import Foundation
import Rune

// Shared visual rendering for segmented spinbutton slots and separators in `TimeField`,
// `DateTimeField`, and `DateField` (`crates/rune-kit/src/controls/time_field/segment_ui.rs`,
// upstream 0e48b55fc + 0f417b4a3).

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
internal func segKey(_ prefix: String, _ suffix: String) -> String {
    "\(prefix)-\(suffix)"
}

/// Formatted display text and assistive-technology range/value metadata for one segment.
internal struct FormattedSegment: Sendable, Equatable {
    var display: String
    var placeholder: Bool
    /// `(value, min, max, step)`.
    var range: SegmentRange?
    var a11yValue: String
}

/// `(value, min, max, step)` spinbutton range metadata.
internal struct SegmentRange: Sendable, Equatable {
    var value: Double
    var min: Double
    var max: Double
    var step: Double

    init(_ value: Double, _ min: Double, _ max: Double, _ step: Double) {
        self.value = value
        self.min = min
        self.max = max
        self.step = step
    }
}

/// Presentation parameters for a single editable segment pill.
internal struct SegmentProps {
    var key: String
    var label: String
    var display: String
    var placeholder: Bool
    var active: Bool
    var invalid: Bool
    var readOnly: Bool
    var disabled: Bool
    var minWidth: Float
    var range: SegmentRange?
    var a11yValue: String
    var style: TextStyle
    var ink: Color
    var hint: Color
}

/// Builds a focusable `role="spinbutton"` segment styled with `Kit` tokens.
internal func buildSegment<State>(_ k: Kit, _ props: SegmentProps) -> El<State> {
    let c = k.c
    var fg = props.placeholder ? props.hint : props.ink
    var seg: El<State> = row()
        .key(props.key)
        .role(.spinbutton)
        .label(props.label)
        .a11yValue(props.a11yValue)
        .minW(props.minWidth)
        .px(3.0)
        .py(1.0)
        .center()
        .rounded(k.radius.xs)
        .invalid(props.invalid)
        .readOnly(props.readOnly)
        .disabled(props.disabled)

    if let r = props.range {
        seg = seg.rangeValue(r.value, min: r.min, max: r.max).rangeStep(r.step)
    }

    if !props.disabled {
        seg = seg.focusable(true).noFocusRing().hit()
        if props.active {
            if let highlight = k.forced {
                seg = seg.bg(highlight)
                fg = c.bgBase
            } else {
                seg = seg.bg(k.selection())
            }
        } else {
            seg = seg.hover(c.hover)
        }
    }

    return seg.child(text(props.display).font(props.style).color(fg).unselectable().a11yHidden())
}

/// Builds a muted non-interactive separator (`:`, `-`, `/`) between segments.
internal func segmentSeparator<State>(_ k: Kit, _ glyph: String, _ style: TextStyle, disabled: Bool) -> El<State> {
    let color = disabled ? k.c.textFaint : k.c.textMuted
    return text(glyph).font(style).color(color).unselectable().a11yHidden()
}

/// Builds a subtle vertical divider between the date and time sections of `DateTimeField`.
internal func segmentSectionDivider<State>(_ k: Kit) -> El<State> {
    el().key("divider").w(1.0).h(14.0).mx(4.0).bg(k.c.borderMuted).selfCenter().a11yHidden()
}

/// Builds a decorative leading icon inside the field box.
internal func segmentLeadingIcon<State>(_ k: Kit, _ glyph: SVGIcon, size: Float) -> El<State> {
    el().key("leading").center().child(icon(glyph, size: size).color(k.c.iconMuted)).a11yHidden()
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
    let hint = red ? c.danger.fg : c.textFaint
    let resolved = style ?? k.ty.uiCompact
    let m = k.fieldMetrics()
    let base = large ? m.largeHeight : m.height
    let linePx = resolved.linePx()
    let h = height.map { Swift.max($0, linePx) } ?? Swift.max(base, linePx + 12.0)
    return (resolved, h, ink, hint)
}
