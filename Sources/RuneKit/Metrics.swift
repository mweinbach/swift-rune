import Foundation
import Rune

// MARK: - Sanitization Helpers (`tokens/metrics.rs`)

internal func kitNonNeg(_ v: Float) -> Float {
    (v.isFinite && v > 0.0) ? v : 0.0
}

internal func kitUnitAlpha(_ v: Float) -> Float {
    v.isNaN ? 1.0 : min(max(v, 0.0), 1.0)
}

// MARK: - Per-Size Lookup (`BySize<T>`)

/// One value per `ControlSize` (`rune_kit::BySize`).
public struct BySize<T: Sendable>: Sendable {
    public var mini: T
    public var small: T
    public var regular: T
    public var large: T
    public var extraLarge: T

    public init(mini: T, small: T, regular: T, large: T, extraLarge: T) {
        self.mini = mini
        self.small = small
        self.regular = regular
        self.large = large
        self.extraLarge = extraLarge
    }

    /// Returns the value for `size`. Legacy aliases `.sm`/`.md`/`.lg` map to `.small`/`.regular`/`.large`.
    public func get(_ size: ControlSize) -> T {
        switch size {
        case .mini: return mini
        case .small, .sm: return small
        case .regular, .md: return regular
        case .large, .lg: return large
        case .extraLarge: return extraLarge
        }
    }
}

extension BySize: Equatable where T: Equatable {}
extension BySize: Hashable where T: Hashable {}

// MARK: - Component Metric Structs (`tokens/metrics.rs`)

/// A push `Button`'s box at one size (`rune_kit::ButtonMetrics`).
public struct ButtonMetrics: Sendable, Equatable, Hashable {
    public var height: Float
    /// Padding left and right of the label.
    public var paddingX: Float
    public var radius: Float
    public var icon: Float

    public init(height: Float, paddingX: Float, radius: Float, icon: Float) {
        self.height = height
        self.paddingX = paddingX
        self.radius = radius
        self.icon = icon
    }

    /// The built-in table (16, 20, 24, 28, and 36 points tall) with corners from `k.radius`.
    public static func kit(_ k: Kit) -> BySize<ButtonMetrics> {
        BySize(
            mini: ButtonMetrics(height: 16.0, paddingX: 8.0, radius: k.radius.sm, icon: 12.0),
            small: ButtonMetrics(height: 20.0, paddingX: 10.0, radius: k.radius.sm, icon: 14.0),
            regular: ButtonMetrics(height: 24.0, paddingX: 12.0, radius: k.radius.md, icon: 16.0),
            large: ButtonMetrics(height: 28.0, paddingX: 14.0, radius: k.radius.lg, icon: 16.0),
            extraLarge: ButtonMetrics(height: 36.0, paddingX: 18.0, radius: k.radius.xl, icon: 16.0)
        )
    }
}

/// A square `IconButton`'s box and glyph size at one size (`rune_kit::IconButtonMetrics`).
public struct IconButtonMetrics: Sendable, Equatable, Hashable {
    /// Width and height of the square button, in points.
    public var size: Float
    public var radius: Float
    /// Glyph size, in points.
    public var icon: Float

    public init(size: Float, radius: Float, icon: Float) {
        self.size = size
        self.radius = radius
        self.icon = icon
    }

    /// The built-in table: 16, 20, 24, 28, and 36 point squares with `k.radius` corners.
    public static func kit(_ k: Kit) -> BySize<IconButtonMetrics> {
        BySize(
            mini: IconButtonMetrics(size: 16.0, radius: k.radius.sm, icon: 12.0),
            small: IconButtonMetrics(size: 20.0, radius: k.radius.sm, icon: 16.0),
            regular: IconButtonMetrics(size: 24.0, radius: k.radius.md, icon: 16.0),
            large: IconButtonMetrics(size: 28.0, radius: k.radius.md, icon: 16.0),
            extraLarge: IconButtonMetrics(size: 36.0, radius: k.radius.lg, icon: 18.0)
        )
    }
}

/// A compact `Switch`'s track and knob at one size (`rune_kit::SwitchMetrics`).
public struct SwitchMetrics: Sendable, Equatable, Hashable {
    public var trackWidth: Float
    public var trackHeight: Float
    public var knobWidth: Float
    public var knobHeight: Float
    public var inset: Float

    public init(trackWidth: Float, trackHeight: Float, knobWidth: Float, knobHeight: Float, inset: Float) {
        self.trackWidth = trackWidth
        self.trackHeight = trackHeight
        self.knobWidth = knobWidth
        self.knobHeight = knobHeight
        self.inset = inset
    }

    /// The built-in table: `NSSwitch`'s track and knob measured on macOS 27.
    public static let nsSwitch = BySize(
        mini: SwitchMetrics(trackWidth: 36.0, trackHeight: 16.0, knobWidth: 21.0, knobHeight: 14.0, inset: 1.0),
        small: SwitchMetrics(trackWidth: 44.0, trackHeight: 20.0, knobWidth: 26.0, knobHeight: 16.0, inset: 2.0),
        regular: SwitchMetrics(trackWidth: 54.0, trackHeight: 24.0, knobWidth: 32.0, knobHeight: 20.0, inset: 2.0),
        large: SwitchMetrics(trackWidth: 64.0, trackHeight: 28.0, knobWidth: 38.0, knobHeight: 24.0, inset: 2.0),
        extraLarge: SwitchMetrics(trackWidth: 80.0, trackHeight: 36.0, knobWidth: 48.0, knobHeight: 30.0, inset: 3.0)
    )
}

/// How a compact or web `Switch` paints its track and knob over their fills (`rune_kit::SwitchLook`).
public struct SwitchLook: Sendable, Equatable, Hashable {
    /// The track's sheen: a white gradient that brightens towards its bottom.
    public var sheen: Bool
    /// The knob's depth gradient and its 0.5 point rim.
    public var knobDepth: Bool
    /// The track's border width; 0 draws none.
    public var trackBorder: Float
    /// The track border's colour while off.
    public var trackBorderOff: Color
    /// The track border's colour while on.
    public var trackBorderOn: Color

    public init(
        sheen: Bool,
        knobDepth: Bool,
        trackBorder: Float,
        trackBorderOff: Color,
        trackBorderOn: Color
    ) {
        self.sheen = sheen
        self.knobDepth = knobDepth
        self.trackBorder = trackBorder
        self.trackBorderOff = trackBorderOff
        self.trackBorderOn = trackBorderOn
    }

    /// The built-in look: sheen and knob depth, no track border.
    public static func kit(_ k: Kit) -> SwitchLook {
        SwitchLook(
            sheen: true,
            knobDepth: true,
            trackBorder: 0.0,
            trackBorderOff: k.c.borderBase,
            trackBorderOn: k.c.bgAccent
        )
    }

    /// Plain fills: no sheen, no knob gradient or rim, no track border.
    public static func flat(_ k: Kit) -> SwitchLook {
        var look = kit(k)
        look.sheen = false
        look.knobDepth = false
        return look
    }
}

/// A boxed `TextInput`'s, `TextArea`'s, and `NumberField`'s box (`rune_kit::FieldMetrics`).
public struct FieldMetrics: Sendable, Equatable, Hashable {
    /// A `TextInput`'s height unless `.height` is set (at least its line plus 12).
    public var height: Float
    /// The same with `.large()`.
    public var largeHeight: Float
    /// Padding left and right of text or leading icon.
    public var paddingX: Float
    public var radius: Float
    /// The focus outline's width (`c.borderFocus`; invalid uses `c.danger.fg`).
    public var focusWidth: Float
    /// The focus outline's outward offset (`-focusWidth` draws just inside the edge).
    public var focusOffset: Float

    public init(
        height: Float,
        largeHeight: Float,
        paddingX: Float,
        radius: Float,
        focusWidth: Float,
        focusOffset: Float
    ) {
        self.height = height
        self.largeHeight = largeHeight
        self.paddingX = paddingX
        self.radius = radius
        self.focusWidth = focusWidth
        self.focusOffset = focusOffset
    }

    /// Built-in box: 28 pt tall (32 large), 8 pt in, `k.radius.md` corners, 1 pt inset focus ring.
    public static func kit(_ k: Kit) -> FieldMetrics {
        FieldMetrics(
            height: 28.0,
            largeHeight: 32.0,
            paddingX: 8.0,
            radius: k.radius.md,
            focusWidth: 1.0,
            focusOffset: -1.0
        )
    }
}

/// A `TextArea`'s text style and padding (`rune_kit::TextAreaMetrics`).
public struct TextAreaMetrics: Sendable, Equatable, Hashable {
    public var style: TextStyle
    /// Padding on every side.
    public var padding: Float

    public init(style: TextStyle, padding: Float) {
        self.style = style
        self.padding = padding
    }

    /// Built-in look: `k.ty.ui` on a 1.35 line (17.5 pt), 8 points in.
    public static func kit(_ k: Kit) -> TextAreaMetrics {
        var s = k.ty.ui
        s.lineHeight = ((13.0 * 1.35 * 2.0).rounded()) / 2.0
        return TextAreaMetrics(style: s, padding: 8.0)
    }
}

/// A checked or mixed `Checkbox`'s colours at rest and focused (`rune_kit::CheckboxColors`).
public struct CheckboxColors: Sendable, Equatable, Hashable {
    public var fill: Color
    public var border: Color
    public var mark: Color

    public var uncheckedFill: Color?
    public var uncheckedBorder: Color?
    public var size: Float
    public var radius: Float
    public var borderWidth: Float

    public init(
        fill: Color, border: Color, mark: Color, uncheckedFill: Color? = nil, uncheckedBorder: Color? = nil,
        size: Float = 16, radius: Float = 4, borderWidth: Float = 1
    ) {
        self.fill = fill
        self.border = border
        self.mark = mark
        self.uncheckedFill = uncheckedFill
        self.uncheckedBorder = uncheckedBorder
        self.size = size
        self.radius = radius
        self.borderWidth = borderWidth
    }

    /// Built-in colours: `c.surfaceWeak` fill, `c.stdBorder` border, `c.stdIcon` mark.
    public static func kit(_ k: Kit) -> CheckboxColors {
        CheckboxColors(fill: k.c.surfaceWeak, border: k.c.stdBorder, mark: k.c.stdIcon, radius: k.radius.sm)
    }
}

/// A `SegmentedControl`'s height, horizontal segment padding, corner radius, groove inset, and gap (`rune_kit::SegmentedMetrics`).
public struct SegmentedMetrics: Sendable, Equatable, Hashable {
    public var height: Float
    /// Padding left and right of each segment's content.
    public var paddingX: Float
    public var radius: Float
    /// Groove between the control's edge and its segments (clamped at most half the height).
    public var inset: Float
    /// Space between neighbouring segments.
    public var gap: Float

    public init(height: Float, paddingX: Float, radius: Float, inset: Float = 0.0, gap: Float = 0.0) {
        self.height = height
        self.paddingX = paddingX
        self.radius = radius
        self.inset = inset
        self.gap = gap
    }

    /// Built-in box: 28 pt tall, 12 pt side padding, `k.radius.md` corners, no inset or gap.
    public static func kit(_ k: Kit) -> SegmentedMetrics {
        SegmentedMetrics(height: 28.0, paddingX: 12.0, radius: k.radius.md, inset: 0.0, gap: 0.0)
    }
}

/// A linear `Progress` bar's track height, rim width, and fill corner radius (`rune_kit::ProgressMetrics`).
public struct ProgressMetrics: Sendable, Equatable, Hashable {
    public var height: Float
    /// Track rim width; `0.0` omits the border.
    public var borderWidth: Float
    /// Corner radius of the filled bar (`999.0` for a pill end; `0.0` for square end).
    public var fillRadius: Float

    public var trackRadius: Float

    public init(height: Float, borderWidth: Float, trackRadius: Float = 999, fillRadius: Float = 999.0) {
        self.height = height
        self.borderWidth = borderWidth
        self.trackRadius = trackRadius
        self.fillRadius = fillRadius
    }

    /// Built-in track: 8 pt tall, 1 pt rim, pill fill (`fillRadius: 999.0`).
    public static func kit(_ k: Kit) -> ProgressMetrics {
        ProgressMetrics(height: 8.0, borderWidth: 1.0, fillRadius: 999.0)
    }
}

/// A `Keybind` keycap's dimensions, corner radius, optional rim, and label text style (`rune_kit::KeybindMetrics`).
public struct KeybindMetrics: Sendable, Equatable, Hashable {
    /// Keycap height and minimum width.
    public var height: Float
    /// Padding left and right of each keycap's label.
    public var paddingX: Float
    public var radius: Float
    /// Keycap rim width on `neutral` keycaps; `0.0` omits the border. `ghost` stays unbordered.
    public var borderWidth: Float
    /// Keycap border colour once `borderWidth > 0`; fully transparent omits it.
    public var borderColor: Color
    /// Label text style.
    public var label: TextStyle
    public var fill: Color?
    public var textColor: Color?

    public init(
        height: Float,
        paddingX: Float,
        radius: Float,
        borderWidth: Float = 0.0,
        borderColor: Color = .transparent,
        label: TextStyle,
        fill: Color? = nil,
        textColor: Color? = nil
    ) {
        self.height = height
        self.paddingX = paddingX
        self.radius = radius
        self.borderWidth = borderWidth
        self.borderColor = borderColor
        self.label = label
        self.fill = fill
        self.textColor = textColor
    }

    /// Built-in keycap: 14 pt tall, 4 pt side padding, `k.radius.xs` corners, no border, `k.ty.smallMedium.lh(11)`.
    public static func kit(_ k: Kit) -> KeybindMetrics {
        KeybindMetrics(
            height: 14.0,
            paddingX: 4.0,
            radius: k.radius.xs,
            borderWidth: 0.0,
            borderColor: k.c.borderBase,
            label: k.ty.smallMedium.lh(11.0)
        )
    }
}

/// A standard `Switch` (`Switch.standard()`) track and thumb geometry (`rune_kit::StandardSwitchMetrics`).
public struct StandardSwitchMetrics: Sendable, Equatable, Hashable {
    public var trackWidth: Float
    public var trackHeight: Float
    /// Diameter of the checked thumb; unchecked adds the 1 pt border on each side.
    public var thumb: Float
    /// Space between the track edge and the checked thumb.
    public var inset: Float

    public init(trackWidth: Float, trackHeight: Float, thumb: Float, inset: Float) {
        self.trackWidth = trackWidth
        self.trackHeight = trackHeight
        self.thumb = thumb
        self.inset = inset
    }

    /// Built-in standard switch: 28 x 16 track with 14 pt thumb, 1 pt inside.
    public static func kit(_ k: Kit) -> StandardSwitchMetrics {
        StandardSwitchMetrics(trackWidth: 28.0, trackHeight: 16.0, thumb: 14.0, inset: 1.0)
    }
}

/// A `Dialog`'s panel corner radius, header padding, and optional title style (`rune_kit::DialogMetrics`).
public struct DialogMetrics: Sendable, Equatable, Hashable {
    public var radius: Float
    /// Padding on every side of the header.
    public var padding: Float
    /// Override for the title text style (`nil` keeps built-in styles).
    public var title: TextStyle?

    public var fill: Color?
    public var borderWidth: Float
    public var borderColor: Color?
    public var closeButtonSize: ControlSize?

    public init(
        radius: Float, padding: Float, title: TextStyle? = nil, fill: Color? = nil,
        borderWidth: Float = 0, borderColor: Color? = nil, closeButtonSize: ControlSize? = nil
    ) {
        self.radius = radius
        self.padding = padding
        self.title = title
        self.fill = fill
        self.borderWidth = borderWidth
        self.borderColor = borderColor
        self.closeButtonSize = closeButtonSize
    }

    /// Built-in dialog: `k.radius.md` corners, 16 pt header padding, built-in title styles.
    public static func kit(_ k: Kit) -> DialogMetrics {
        DialogMetrics(radius: k.radius.md, padding: 16.0, title: nil)
    }
}

/// Row height and highlight corner radius shared by compact `Menu`, `Select`, and `PopupList` rows (`rune_kit::PopupRowMetrics`).
public struct PopupRowMetrics: Sendable, Equatable, Hashable {
    public var height: Float
    public var radius: Float
    public var selectedFill: Color?

    public init(height: Float, radius: Float, selectedFill: Color? = nil) {
        self.selectedFill = selectedFill
        self.height = height
        self.radius = radius
    }

    /// Built-in row: 28 pt tall with `k.radius.sm` corners.
    public static func kit(_ k: Kit) -> PopupRowMetrics {
        PopupRowMetrics(height: 28.0, radius: k.radius.sm)
    }
}

/// A `Select` trigger's chevron icon size and bounding box in field appearance (`rune_kit::SelectMetrics`).
public struct SelectMetrics: Sendable, Equatable, Hashable {
    public var chevron: Float
    public var chevronBox: Float

    public init(chevron: Float, chevronBox: Float) {
        self.chevron = chevron
        self.chevronBox = chevronBox
    }

    /// Built-in chevron: 16 pt icon inside a 20 pt box.
    public static func kit(_ k: Kit) -> SelectMetrics {
        SelectMetrics(chevron: 16.0, chevronBox: 20.0)
    }
}

/// A `Popover`'s default minimum and maximum surface width (`rune_kit::PopoverMetrics`).
public struct PopoverMetrics: Sendable, Equatable, Hashable {
    public var minWidth: Float
    public var maxWidth: Float

    public var borderWidth: Float
    public var borderColor: Color?

    public init(minWidth: Float, maxWidth: Float, borderWidth: Float = 1, borderColor: Color? = nil) {
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.borderWidth = borderWidth
        self.borderColor = borderColor
    }

    /// Built-in width clamp: 200 to 320 points.
    public static func kit(_ k: Kit) -> PopoverMetrics {
        PopoverMetrics(minWidth: 200.0, maxWidth: 320.0)
    }
}

/// Which side of a menu item holds its check mark.
public enum MenuCheckPlacement: Sendable, Hashable {
    case trailing
    case leading

    public init() { self = .trailing }
}

/// Theme-wide defaults for `Menu` padding, separator spacing, and standard inner border (`rune_kit::MenuMetrics`).
public struct MenuMetrics: Sendable, Equatable, Hashable {
    public var padding: Float
    public var standardPadding: Float
    public var separatorAbove: Float
    public var separatorBelow: Float
    public var standardSeparatorAbove: Float
    public var standardSeparatorBelow: Float
    public var standardInnerBorder: Float
    public var borderWidth: Float
    public var borderColor: Color?
    public var fill: Color?
    public var checkPlacement: MenuCheckPlacement
    public var checkColor: Color?
    public var selectedFill: Color?

    public init(
        padding: Float,
        standardPadding: Float,
        separatorAbove: Float,
        separatorBelow: Float,
        standardSeparatorAbove: Float,
        standardSeparatorBelow: Float,
        standardInnerBorder: Float,
        borderWidth: Float = 0,
        borderColor: Color? = nil,
        fill: Color? = nil,
        checkPlacement: MenuCheckPlacement = .trailing,
        checkColor: Color? = nil,
        selectedFill: Color? = nil
    ) {
        self.checkPlacement = checkPlacement
        self.checkColor = checkColor
        self.selectedFill = selectedFill
        self.padding = padding
        self.standardPadding = standardPadding
        self.separatorAbove = separatorAbove
        self.separatorBelow = separatorBelow
        self.standardSeparatorAbove = standardSeparatorAbove
        self.standardSeparatorBelow = standardSeparatorBelow
        self.standardInnerBorder = standardInnerBorder
        self.borderWidth = borderWidth
        self.borderColor = borderColor
        self.fill = fill
    }

    /// Built-in menu spacing: 2 pt compact, 4 pt standard, 1 pt standard inner border.
    public static func kit(_ k: Kit) -> MenuMetrics {
        MenuMetrics(
            padding: 2.0,
            standardPadding: 4.0,
            separatorAbove: 2.0,
            separatorBelow: 2.0,
            standardSeparatorAbove: 4.0,
            standardSeparatorBelow: 4.0,
            standardInnerBorder: 1.0
        )
    }
}

/// Backdrop blur and surface tint shared by transient overlay surfaces (`rune_kit::PopupBackdrop`).
public struct PopupBackdrop: Sendable, Equatable, Hashable {
    /// Gaussian backdrop blur standard deviation in points (`0.0` disables blur).
    public var sigma: Float
    /// Opacity multiplier applied to the theme surface fill when `fill == nil` (clamped to `0...1`).
    public var fillAlpha: Float
    /// Optional explicit tint colour replacing the surface's default theme fill.
    public var fill: Color?

    public init(sigma: Float, fillAlpha: Float = 1.0, fill: Color? = nil) {
        self.sigma = sigma
        self.fillAlpha = fillAlpha
        self.fill = fill
    }

    /// No backdrop blur and unchanged theme fill.
    public static let none = PopupBackdrop(sigma: 0.0, fillAlpha: 1.0, fill: nil)

    /// Built-in default: no backdrop blur and unchanged theme fill.
    public static func kit(_ k: Kit) -> PopupBackdrop {
        .none
    }

    /// Frosted surface: blur behind the overlay at `sigma` points and scale theme fill opacity by `fillAlpha`.
    public static func frosted(_ sigma: Float, _ fillAlpha: Float) -> PopupBackdrop {
        PopupBackdrop(sigma: kitNonNeg(sigma), fillAlpha: kitUnitAlpha(fillAlpha), fill: nil)
    }

    /// Frosted surface with an explicit tint `fill` over a `sigma`-point backdrop blur.
    public static func tinted(_ sigma: Float, _ fill: Color) -> PopupBackdrop {
        PopupBackdrop(sigma: kitNonNeg(sigma), fillAlpha: 1.0, fill: fill)
    }
}

/// Overrides for component metrics (`rune_kit::Metrics`). Default overrides nothing (`nil`).
public struct Metrics: Sendable, Equatable, Hashable {
    public var button: BySize<ButtonMetrics>? = nil
    public var iconButton: BySize<IconButtonMetrics>? = nil
    public var iconButtonLook: IconButtonLook?
    var hourCycle: HourCycle?
    public var `switch`: BySize<SwitchMetrics>? = nil
    public var switchLook: SwitchLook? = nil
    public var field: FieldMetrics? = nil
    public var textArea: TextAreaMetrics? = nil
    public var checkbox: CheckboxColors? = nil
    public var focusRing: FocusRingMetrics? = nil
    public var radioLook: RadioLook? = nil
    public var badge: BadgeMetrics? = nil
    public var callout: CalloutMetrics? = nil
    public var imageZoom: ImageZoomMetrics? = nil

    // Controls and containers (#2362)
    public var segmented: SegmentedMetrics? = nil
    public var disclosureHeaderHeight: Float? = nil
    public var progress: ProgressMetrics? = nil
    public var dividerThickness: Float? = nil
    public var keybind: KeybindMetrics? = nil
    public var textAreaMinHeight: Float? = nil
    public var standardSwitch: StandardSwitchMetrics? = nil

    // Overlays (#2362, #2364, #2621)
    public var dialog: DialogMetrics? = nil
    public var popupRow: PopupRowMetrics? = nil
    public var select: SelectMetrics? = nil
    public var popover: PopoverMetrics? = nil
    public var menu: MenuMetrics? = nil
    public var popupBackdrop: PopupBackdrop? = nil
    public var increasedContrast: Bool = false
    public var textScale: Float? = nil

    public init(
        button: BySize<ButtonMetrics>? = nil,
        iconButton: BySize<IconButtonMetrics>? = nil,
        iconButtonLook: IconButtonLook? = nil,
        switch switchMetrics: BySize<SwitchMetrics>? = nil,
        switchLook: SwitchLook? = nil,
        field: FieldMetrics? = nil,
        textArea: TextAreaMetrics? = nil,
        checkbox: CheckboxColors? = nil,
        focusRing: FocusRingMetrics? = nil,
        radioLook: RadioLook? = nil,
        badge: BadgeMetrics? = nil,
        callout: CalloutMetrics? = nil,
        imageZoom: ImageZoomMetrics? = nil,
        segmented: SegmentedMetrics? = nil,
        disclosureHeaderHeight: Float? = nil,
        progress: ProgressMetrics? = nil,
        dividerThickness: Float? = nil,
        keybind: KeybindMetrics? = nil,
        textAreaMinHeight: Float? = nil,
        standardSwitch: StandardSwitchMetrics? = nil,
        dialog: DialogMetrics? = nil,
        popupRow: PopupRowMetrics? = nil,
        select: SelectMetrics? = nil,
        popover: PopoverMetrics? = nil,
        menu: MenuMetrics? = nil,
        popupBackdrop: PopupBackdrop? = nil,
        increasedContrast: Bool = false,
        textScale: Float? = nil
    ) {
        self.button = button
        self.iconButton = iconButton
        self.iconButtonLook = iconButtonLook
        self.`switch` = switchMetrics
        self.switchLook = switchLook
        self.field = field
        self.textArea = textArea
        self.checkbox = checkbox
        self.focusRing = focusRing
        self.radioLook = radioLook
        self.badge = badge
        self.callout = callout
        self.imageZoom = imageZoom
        self.segmented = segmented
        self.disclosureHeaderHeight = disclosureHeaderHeight
        self.progress = progress
        self.dividerThickness = dividerThickness
        self.keybind = keybind
        self.textAreaMinHeight = textAreaMinHeight
        self.standardSwitch = standardSwitch
        self.dialog = dialog
        self.popupRow = popupRow
        self.select = select
        self.popover = popover
        self.menu = menu
        self.popupBackdrop = popupBackdrop
        self.increasedContrast = increasedContrast
        self.textScale = textScale
    }
}

public typealias KitMetrics = Metrics

// MARK: - Sanitized `Kit` Metric Resolvers (`tokens/metrics.rs`)

extension Kit {
    public func buttonMetrics(_ size: ControlSize) -> ButtonMetrics {
        (metrics.button ?? ButtonMetrics.kit(self)).get(size)
    }

    public func iconButtonLook() -> IconButtonLook { metrics.iconButtonLook ?? .kit(self) }

    public func iconButtonMetrics(_ size: ControlSize) -> IconButtonMetrics {
        let m = (metrics.iconButton ?? IconButtonMetrics.kit(self)).get(size)
        return IconButtonMetrics(size: kitNonNeg(m.size), radius: kitNonNeg(m.radius), icon: kitNonNeg(m.icon))
    }

    public func switchMetrics(_ size: ControlSize) -> SwitchMetrics {
        (metrics.`switch` ?? SwitchMetrics.nsSwitch).get(size)
    }

    public func switchLook() -> SwitchLook {
        var look = metrics.switchLook ?? SwitchLook.kit(self)
        look.trackBorder = kitNonNeg(look.trackBorder)
        return look
    }

    public func fieldMetrics() -> FieldMetrics {
        metrics.field ?? FieldMetrics.kit(self)
    }

    public func textAreaMetrics() -> TextAreaMetrics {
        metrics.textArea ?? TextAreaMetrics.kit(self)
    }

    public func checkboxColors() -> CheckboxColors {
        var m = metrics.checkbox ?? CheckboxColors.kit(self)
        m.size = kitNonNeg(m.size)
        m.radius = kitNonNeg(m.radius)
        m.borderWidth = kitNonNeg(m.borderWidth)
        return m
    }

    public func segmentedMetrics() -> SegmentedMetrics {
        let m = metrics.segmented ?? SegmentedMetrics.kit(self)
        let height = kitNonNeg(m.height)
        return SegmentedMetrics(
            height: height,
            paddingX: kitNonNeg(m.paddingX),
            radius: kitNonNeg(m.radius),
            inset: min(kitNonNeg(m.inset), height * 0.5),
            gap: kitNonNeg(m.gap)
        )
    }

    public func disclosureHeaderHeight() -> Float {
        kitNonNeg(metrics.disclosureHeaderHeight ?? 32.0)
    }

    public func progressMetrics() -> ProgressMetrics {
        let m = metrics.progress ?? ProgressMetrics.kit(self)
        return ProgressMetrics(
            height: kitNonNeg(m.height),
            borderWidth: kitNonNeg(m.borderWidth),
            trackRadius: kitNonNeg(m.trackRadius),
            fillRadius: kitNonNeg(m.fillRadius)
        )
    }

    public func dividerThickness() -> Float {
        kitNonNeg(metrics.dividerThickness ?? 1.0)
    }

    public func keybindMetrics() -> KeybindMetrics {
        let m = metrics.keybind ?? KeybindMetrics.kit(self)
        return KeybindMetrics(
            height: kitNonNeg(m.height),
            paddingX: kitNonNeg(m.paddingX),
            radius: kitNonNeg(m.radius),
            borderWidth: kitNonNeg(m.borderWidth),
            borderColor: m.borderColor,
            label: m.label,
            fill: m.fill,
            textColor: m.textColor
        )
    }

    public func textAreaMinHeight() -> Float {
        kitNonNeg(metrics.textAreaMinHeight ?? 80.0)
    }

    public func standardSwitchMetrics() -> StandardSwitchMetrics {
        let m = metrics.standardSwitch ?? StandardSwitchMetrics.kit(self)
        return StandardSwitchMetrics(
            trackWidth: kitNonNeg(m.trackWidth),
            trackHeight: kitNonNeg(m.trackHeight),
            thumb: kitNonNeg(m.thumb),
            inset: kitNonNeg(m.inset)
        )
    }

    public func radiusSm() -> Float {
        kitNonNeg(radius.sm)
    }

    public func radiusMd() -> Float {
        kitNonNeg(radius.md)
    }

    public func dialogMetrics() -> DialogMetrics {
        let m = metrics.dialog ?? DialogMetrics.kit(self)
        return DialogMetrics(
            radius: kitNonNeg(m.radius), padding: kitNonNeg(m.padding), title: m.title, fill: m.fill,
            borderWidth: kitNonNeg(m.borderWidth), borderColor: m.borderColor, closeButtonSize: m.closeButtonSize
        )
    }

    public func popupRowMetrics() -> PopupRowMetrics {
        let m = metrics.popupRow ?? PopupRowMetrics.kit(self)
        return PopupRowMetrics(height: kitNonNeg(m.height), radius: kitNonNeg(m.radius), selectedFill: m.selectedFill)
    }

    public func selectMetrics() -> SelectMetrics {
        let m = metrics.select ?? SelectMetrics.kit(self)
        return SelectMetrics(chevron: kitNonNeg(m.chevron), chevronBox: kitNonNeg(m.chevronBox))
    }

    public func popoverMetrics() -> PopoverMetrics {
        let m = metrics.popover ?? PopoverMetrics.kit(self)
        let minW = kitNonNeg(m.minWidth)
        let maxW = max(kitNonNeg(m.maxWidth), minW)
        return PopoverMetrics(minWidth: minW, maxWidth: maxW, borderWidth: kitNonNeg(m.borderWidth), borderColor: m.borderColor)
    }

    public func menuMetrics() -> MenuMetrics {
        let m = metrics.menu ?? MenuMetrics.kit(self)
        return MenuMetrics(
            padding: kitNonNeg(m.padding),
            standardPadding: kitNonNeg(m.standardPadding),
            separatorAbove: kitNonNeg(m.separatorAbove),
            separatorBelow: kitNonNeg(m.separatorBelow),
            standardSeparatorAbove: kitNonNeg(m.standardSeparatorAbove),
            standardSeparatorBelow: kitNonNeg(m.standardSeparatorBelow),
            standardInnerBorder: kitNonNeg(m.standardInnerBorder),
            borderWidth: kitNonNeg(m.borderWidth),
            borderColor: m.borderColor,
            fill: m.fill,
            checkPlacement: m.checkPlacement,
            checkColor: m.checkColor,
            selectedFill: m.selectedFill
        )
    }

    public func popupBackdrop() -> PopupBackdrop {
        let b = metrics.popupBackdrop ?? .none
        return PopupBackdrop(
            sigma: kitNonNeg(b.sigma),
            fillAlpha: kitUnitAlpha(b.fillAlpha),
            fill: b.fill
        )
    }

    /// Applies the resolved backdrop blur and surface fill to a transient overlay surface element,
    /// combining `Kit.metrics.popupBackdrop` with any per-instance overrides.
    public func applyPopupSurface<State>(
        _ element: El<State>,
        baseFill: Color,
        overrideSigma: Float? = nil,
        overrideFill: Color? = nil
    ) -> El<State> {
        let b = popupBackdrop()
        let sigma = overrideSigma.map(kitNonNeg) ?? b.sigma
        let fill = resolvePopupFill(baseFill: baseFill, override: overrideFill)
        var out = element
        if sigma > 0.0 {
            out = out.backdropBlur(sigma)
        }
        return out.bg(fill)
    }

    internal func resolvePopupFill(baseFill: Color, override: Color?) -> Color {
        let b = popupBackdrop()
        return override ?? b.fill ?? (
            b.fillAlpha >= 1 ? baseFill : alpha(baseFill, baseFill.a * b.fillAlpha)
        )
    }
}
