import Foundation
import Rune
import RuneMotion

public enum ControlVisualState: Sendable, Hashable, Equatable {
    case rest
    case hover
    case pressed
    case focus
    case disabled
}

public enum ControlSize: Sendable, Hashable {
    case mini
    case small
    case regular
    case large
    case extraLarge
    case sm
    case md
    case lg

    public var height: Float {
        switch self {
        case .mini: return 16
        case .small: return 20
        case .regular: return 24
        case .large: return 28
        case .extraLarge: return 36
        case .sm: return 26
        case .md: return 32
        case .lg: return 38
        }
    }

    public var horizontalPadding: Float {
        switch self {
        case .mini: return 6
        case .small: return 8
        case .regular: return 10
        case .large: return 12
        case .extraLarge: return 14
        case .sm: return 10
        case .md: return 14
        case .lg: return 18
        }
    }

    /// Upstream `NSSwitch` dimensions `(trackW, trackH, knobW, knobH, inset)`.
    fileprivate var switchMetrics: (tw: Float, th: Float, kw: Float, kh: Float, inset: Float) {
        switch self {
        case .mini: return (36, 16, 21, 14, 1)
        case .small, .sm: return (44, 20, 26, 16, 2)
        case .regular, .md: return (54, 24, 32, 20, 2)
        case .large, .lg: return (64, 28, 38, 24, 2)
        case .extraLarge: return (80, 36, 48, 30, 3)
        }
    }
}

/// Source-over composite matching `rune_kit::over`.
internal func kitOver(_ top: Color, _ bottom: Color) -> Color {
    if top.a == 0 { return bottom.a == 0 ? .transparent : bottom }
    if bottom.a == 0 || top.a == 1 { return top }
    let srgb = Tok.blendsSrgb()
    let rgba = srgb
        ? Color.over(top.premulSRGB(), bottom.premulSRGB())
        : Color.over(top.premul(), bottom.premul())
    guard rgba.w > 0 else { return .transparent }
    let rgb = rgba / rgba.w
    return srgb ? .srgb(rgb.x, rgb.y, rgb.z, rgba.w) : Color(r: rgb.x, g: rgb.y, b: rgb.z, a: rgba.w)
}

/// Press overlay that composites cleanly over `hover` (`rune_kit::press_over`).
internal func kitPressOver(_ hover: Color, _ pressed: Color) -> Color {
    if hover.a >= 0.999 { return pressed }
    let a = ((pressed.a - hover.a) / (1.0 - hover.a)).clamped(to: 0...1)
    return pressed.alpha(a)
}

/// Fluent toggle switch matching `rune_kit::Switch`.
public struct Switch<State> {
    private var labelText: String?
    private var checked: Bool
    private var isStandard: Bool = false
    private var isWeb: Bool = false
    private var isFlat: Bool = false
    private var controlSize: ControlSize = .mini
    private var hidesLabel: Bool = false
    private var descriptionText: String?
    private var visualState: ControlVisualState = .rest
    private var onPress: ((inout State, inout Tx) -> Void)?

    public init(checked: Bool) {
        self.checked = checked
    }

    public func label(_ l: String) -> Self { var c = self; c.labelText = l; return c }
    public func hideLabel(_ hide: Bool = true) -> Self { var c = self; c.hidesLabel = hide; return c }
    public func description(_ d: String) -> Self { var c = self; c.descriptionText = d; return c }
    public func standard(_ on: Bool = true) -> Self { var c = self; c.isStandard = on; return c }
    public func web(_ on: Bool = true) -> Self { var c = self; c.isWeb = on; return c }
    /// Omits track sheen, knob depth gradient/rim, and track/knob shadows on compact or web switches (`Switch::flat`).
    public func flat(_ on: Bool = true) -> Self { var c = self; c.isFlat = on; return c }
    public func controlSize(_ s: ControlSize) -> Self { var c = self; c.controlSize = s; return c }
    public func state(_ s: ControlVisualState) -> Self { var c = self; c.visualState = s; return c }
    public func disabled(_ d: Bool) -> Self {
        var c = self
        if d { c.visualState = .disabled }
        return c
    }
    public func onToggle(_ f: @escaping (inout State) -> Void) -> Self {
        var c = self
        c.onPress = { st, _ in f(&st) }
        return c
    }
    public func onToggleTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self
        c.onPress = f
        return c
    }

    public func build(_ k: Kit, key: String = "switch") -> El<State> {
        let c = k.c
        let hover = visualState == .hover
        let disabled = visualState == .disabled
        var control: El<State> = switch (isStandard, isWeb) {
        case (true, _): standardControl(k, key: key, hover: hover)
        case (false, true): webControl(k, key: key)
        case (false, false): compactControl(k, key: key)
        }
        control = k.disabledDim(control, disabled && !isStandard)
        control = k.focusRingState(control, 2.0, 2.0, visualState == .focus)

        var root: El<State> = row()
            .key(key)
            .role(.switchControl)
            .checked(checked)
            .gap(8)
            .itemsCenter()

        if let labelText {
            root = root.label(labelText)
            if !hidesLabel {
                let font = isStandard ? k.ty.textSmall.lh(16) : k.ty.small.lh(16)
                let col = isStandard ? c.stdText : c.textFaint
                root = root.child(text(labelText).key("\(key)-label").font(font).color(col).a11yHidden())
            }
        }
        if let descriptionText {
            root = root
                .description(descriptionText)
                .child(
                    text(descriptionText)
                        .key("\(key)-description")
                        .font(k.ty.textXsmall.lh(15.6))
                        .color(c.stdText)
                        .wrapText()
                        .shrink(1)
                        .a11yHidden()
                )
        }

        control = control.key("\(key)-control")
        root = root.child(control.a11yHidden()).focusable(!disabled).disabled(disabled)
        if !disabled, let onPress {
            root = root.onClick(onPress)
        }
        return root
    }

    private func raisedSwitch(
        _ k: Kit,
        key: String,
        trackBox: (tw: Float, th: Float, tr: Float),
        thumbBox: (w: Float, h: Float, x: Float, y: Float, r: Float)
    ) -> El<State> {
        let c = k.c
        let look = k.switchLook()
        let (base, sheenBottom, elev, knob, borderColor): (Color, Color, [Shadow], Color, Color) = checked
            ? (c.bgAccent, k.lightOn(0.1, backdrop: c.bgAccent), k.elevation.switchOn, c.knobOn, look.trackBorderOn)
            : (c.layer04, k.lightOn(0.2, backdrop: c.layer04), k.elevation.switchOff, c.knob, look.trackBorderOff)
        let overlay = checked ? k.on(c.contrastHover, backdrop: c.bgAccent) : c.hover

        var thumb: El<State> = el()
            .key("\(key)-thumb")
            .size(thumbBox.w, thumbBox.h)
            .absolute(x: thumbBox.x, y: thumbBox.y)
            .rounded(thumbBox.r)
            .bg(knob)
        if !isFlat && look.knobDepth {
            thumb = thumb
                .linearGradient(top: k.on(c.depthTop, backdrop: knob), bottom: k.on(c.depthBottom, backdrop: knob))
                .border(0.5, k.on(c.depthTop, backdrop: knob))
        }
        thumb = (isFlat ? thumb : k.elevate(thumb, k.elevation.elements))
            .animate(k.motion.control)
            .animateLayout(k.motion.control)

        var track: El<State> = el()
            .size(trackBox.tw, trackBox.th)
            .rounded(trackBox.tr)
        if !isFlat && look.sheen {
            track = track.linearGradient(top: k.light(0.0), bottom: sheenBottom)
        }
        if look.trackBorder > 0.0 && borderColor.a > 0.0 {
            track = track.border(look.trackBorder, borderColor)
        }
        track = k.hoverSurface(
            track,
            base: base,
            hover: overlay,
            forcedHover: visualState == .hover,
            liveHover: visualState == .rest
        )
        track = isFlat ? track : k.elevate(track, elev)
        return track.animate(k.motion.control).child(thumb)
    }

    private func compactControl(_ k: Kit, key: String) -> El<State> {
        let m = k.switchMetrics(controlSize)
        let (tw, th, kw, kh, inset) = (m.trackWidth, m.trackHeight, m.knobWidth, m.knobHeight, m.inset)
        let stretch: Float = switch visualState {
        case .hover: (kh * 0.15).rounded()
        case .pressed: (kh * 0.35).rounded()
        default: 0
        }
        let w = kw + stretch
        let x = checked ? (tw - inset - w) : inset
        return raisedSwitch(
            k,
            key: key,
            trackBox: (tw, th, th * 0.5),
            thumbBox: (w, kh, x, inset, kh * 0.5)
        )
    }

    private func webControl(_ k: Kit, key: String) -> El<State> {
        let hover = visualState == .hover
        let (w, r): (Float, Float) = hover ? (13, 3) : (12, 2)
        let x: Float = 2 + (checked ? (24 - 4 - w) : 0)
        return raisedSwitch(
            k,
            key: key,
            trackBox: (24, 16, 4),
            thumbBox: (w, 12, x, 2, r)
        )
    }

    private func standardControl(_ k: Kit, key: String, hover: Bool) -> El<State> {
        let c = k.c
        let disabled = visualState == .disabled
        let (fill, border): (Color, Color) = if disabled {
            (c.surfaceDisabled, c.borderDisabled)
        } else if hover {
            (c.surfaceHover, c.borderHover)
        } else if checked {
            (c.stdIconStrong, c.stdIconStrong)
        } else {
            (c.surfaceBase, c.borderWeak)
        }
        let m = k.standardSwitchMetrics()
        let (tw, th, thumbSize, inset) = (m.trackWidth, m.trackHeight, m.thumb, m.inset)
        let thumbFill = disabled ? c.stdIcon : c.stdIconInvert
        var thumb: El<State> = el().key("\(key)-thumb").bg(thumbFill)
        if checked {
            let maxStretch = max(0.0, tw - 2.0 * inset - thumbSize)
            let stretch: Float = (visualState == .pressed) ? min(4.0, maxStretch) : 0.0
            let x = max(0.0, tw - inset - thumbSize - stretch)
            let y = max(0.0, (th - thumbSize) * 0.5)
            thumb = thumb.size(thumbSize + stretch, thumbSize).absolute(x: x, y: y).rounded(thumbSize * 0.5)
        } else {
            let offSize = thumbSize + 2.0
            let x = max(0.0, inset - 1.0)
            let y = max(0.0, (th - offSize) * 0.5)
            let maxStretch = max(0.0, tw - x - offSize)
            let stretch: Float = (visualState == .pressed) ? min(4.0, maxStretch) : 0.0
            thumb = thumb
                .size(offSize + stretch, offSize)
                .absolute(x: x, y: y)
                .rounded(offSize * 0.5)
                .border(1, c.stdBorder)
        }
        thumb = k.elevate(thumb, k.elevation.knob).animate(k.motion.control).animateLayout(k.motion.control)
        return el()
            .size(tw, th)
            .rounded(th * 0.5)
            .bg(fill)
            .border(1, border)
            .animate(k.motion.control)
            .child(thumb)
    }
}

/// Fluent checkbox matching `rune_kit::Checkbox`.
public struct Checkbox<State> {
    private var labelText: String?
    private var checked: Bool
    private var isIndeterminate: Bool = false
    private var hidesLabel: Bool = false
    private var descriptionText: String?
    private var customIcon: SVGIcon?
    private var visualState: ControlVisualState = .rest
    private var onPress: ((inout State, inout Tx) -> Void)?

    public init(checked: Bool) {
        self.checked = checked
    }

    public func label(_ l: String) -> Self { var c = self; c.labelText = l; return c }
    public func hideLabel(_ hide: Bool = true) -> Self { var c = self; c.hidesLabel = hide; return c }
    public func description(_ d: String) -> Self { var c = self; c.descriptionText = d; return c }
    public func indeterminate(_ on: Bool = true) -> Self { var c = self; c.isIndeterminate = on; return c }
    public func icon(_ svg: SVGIcon) -> Self { var c = self; c.customIcon = svg; return c }
    public func state(_ s: ControlVisualState) -> Self { var c = self; c.visualState = s; return c }
    public func disabled(_ d: Bool) -> Self {
        var c = self
        if d { c.visualState = .disabled }
        return c
    }
    public func onToggle(_ f: @escaping (inout State) -> Void) -> Self {
        var c = self
        c.onPress = { st, _ in f(&st) }
        return c
    }
    public func onToggleTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self
        c.onPress = f
        return c
    }

    public func build(_ k: Kit, key: String = "checkbox") -> El<State> {
        let c = k.c
        let on = checked || isIndeterminate
        let custom = on && k.metrics.checkbox != nil
        let checkedColors = k.checkboxColors()
        let (fill, border, ink): (Color, Color, Color) = switch visualState {
        case .disabled:
            (c.surfaceDisabled, c.borderDisabled, c.stdIcon)
        case .hover where custom:
            (kitOver(c.hover, checkedColors.fill), checkedColors.border, checkedColors.mark)
        case .hover:
            (c.surfaceHover, c.borderHover, c.stdIcon)
        default:
            on
                ? (checkedColors.fill, checkedColors.border, checkedColors.mark)
                : (.transparent, c.borderWeak, c.stdIcon)
        }
        let glyphEl: El<State> = if let customIcon {
            Rune.icon(customIcon, size: 14)
        } else if isIndeterminate {
            Rune.icon(k.glyph.dash, size: 10)
        } else {
            Rune.icon(k.glyph.check, size: 10)
        }
        var control: El<State> = el()
            .key("\(key)-control")
            .size(16, 16)
            .center()
            .rounded(k.radius.sm)
            .bg(fill)
            .border(1.0, border)
            .animate(k.motion.control)
            .child(glyphEl.key("\(key)-mark").color(ink).opacity(on ? 1.0 : 0.0))
        if visualState == .rest {
            control = k.applyHoverMotion(control.hover(custom ? c.hover : c.surfaceHover))
        }

        let disabled = visualState == .disabled
        var root: El<State> = row()
            .key(key)
            .role(.checkbox)
            .gap(12)
            .itemsCenter()
            .child(k.focusRingState(control, 2.0, 2.0, visualState == .focus).a11yHidden())
            .focusable(!disabled)
            .disabled(disabled)
        root = isIndeterminate ? root.checkedMixed() : root.checked(checked)

        if let descriptionText {
            root = root.description(descriptionText)
        }
        if let labelText {
            root = root.label(labelText)
            var content: El<State> = col().key("\(key)-content").shrink(1).a11yHidden()
            if !hidesLabel {
                content = content.child(text(labelText).key("\(key)-label").font(k.ty.textSmall.lh(24)).color(c.stdText))
            }
            if let descriptionText {
                content = content.child(
                    text(descriptionText)
                        .key("\(key)-description")
                        .font(k.ty.textXsmall.lh(15.6))
                        .color(c.stdText)
                        .wrapText()
                )
            }
            if !content.children.isEmpty {
                root = root.child(content)
            }
        }
        if !disabled, let onPress {
            root = root.onClick(onPress)
        }
        return root
    }
}

/// What a radio group's controls sit on (`rune_kit::RadioSurface`).
public enum RadioSurface: Sendable, Equatable, Hashable {
    /// `c.bgBase`, for a group on the window's or a dialog's own background.
    case base
    /// `c.layer01`, for a group on a raised layer (`surface="layer-1"`).
    case layer1
}

/// Fluent radio item matching `rune_kit::RadioItem`.
public struct RadioItem<State> {
    public var labelText: String
    public var descriptionText: String?
    public var checked: Bool
    public var visualState: ControlVisualState = .rest
    public var isInvalid: Bool = false
    public var surfaceValue: RadioSurface = .base
    private var onPress: ((inout State, inout Tx) -> Void)?

    public init(label: String, checked: Bool) {
        self.labelText = label
        self.checked = checked
    }

    public func surface(_ s: RadioSurface) -> Self { var c = self; c.surfaceValue = s; return c }
    public func description(_ d: String) -> Self { var c = self; c.descriptionText = d; return c }
    public func state(_ s: ControlVisualState) -> Self { var c = self; c.visualState = s; return c }
    public func disabled(_ d: Bool) -> Self {
        var c = self
        if d { c.visualState = .disabled }
        return c
    }
    public func onSelect(_ f: @escaping (inout State) -> Void) -> Self {
        var c = self
        c.onPress = { st, _ in f(&st) }
        return c
    }
    public func onSelectTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self
        c.onPress = f
        return c
    }

    public func build(_ k: Kit, key: String = "radio-item") -> El<State> {
        let c = k.c
        let disabled = visualState == .disabled
        let hover = visualState == .hover
        // Only a selected control has the top light; an unselected one is flat on its surface
        // (or danger background when invalid, with a ring in danger foreground; radio.css).
        let (base, sheen): (Color, Color) = if checked {
            (c.bgAccent, k.lightOn(0.2, backdrop: c.bgAccent))
        } else if isInvalid {
            (c.danger.bg, k.light(0.0))
        } else {
            ((surfaceValue == .layer1) ? c.layer01 : c.bgBase, k.light(0.0))
        }
        let overlay = checked ? k.on(c.contrastHover, backdrop: c.bgAccent) : c.hover
        let ring = (isInvalid && !checked) ? c.danger.fg : c.borderStrong
        var control: El<State> = k.hoverSurface(
            el()
                .key("\(key)-control")
                .size(16, 16)
                .absolute(x: 0, y: 2)
                .rounded(8)
                .linearGradient(top: sheen, bottom: k.light(0.0))
                .shadows([Shadow(x: 0, y: 0, blur: 0, spread: 0.5, color: ring, inset: true)])
                .animate(k.motion.control),
            base: base,
            hover: overlay,
            forcedHover: hover,
            liveHover: visualState == .rest && !checked
        )
        control = k.focusRingState(control, 2.0, 2.0, visualState == .focus)
        if checked {
            let dot = c.knobOn
            let dotShadows = [Shadow(x: 0, y: 0, blur: 0, spread: 0.5, color: c.iconContrast, inset: true)]
                + k.shadowLayers(k.elevation.elements)
            control = control.child(
                el()
                    .key("\(key)-dot")
                    .size(6, 6)
                    .absolute(x: 5, y: 5)
                    .rounded(3)
                    .bg(dot)
                    .linearGradient(top: k.on(c.depthTop, backdrop: dot), bottom: k.on(c.depthBottom, backdrop: dot))
                    .shadows(dotShadows)
            )
        }
        control = k.disabledDim(control, disabled)

        let labelColor = disabled ? c.textMuted : c.textBase
        var words: El<State> = col()
            .key("\(key)-text")
            .gap(6)
            .shrink(1)
            .child(text(labelText).key("\(key)-label").font(k.ty.ui.lh(20)).color(labelColor))
        if let descriptionText {
            let descColor = disabled ? c.textFaint : c.textMuted
            words = words.child(
                text(descriptionText)
                    .key("\(key)-description")
                    .font(k.ty.small.lh(11))
                    .color(descColor)
                    .wrapText()
            )
        }

        var root: El<State> = row()
            .key(key)
            .role(.radio)
            .label(labelText)
            .checked(checked)
            .focusSelected(checked)
            .gap(8)
            .itemsStart()
            .child(el().key("\(key)-stack").size(16, 20).child(control).a11yHidden())
            .child(words.a11yHidden())
            .focusable(!disabled)
            .disabled(disabled)
        if let descriptionText {
            root = root.description(descriptionText)
        }
        if !disabled, let onPress {
            root = root.onClick(onPress)
        }
        return root
    }
}

/// Fluent radio group matching `rune_kit::RadioGroup`.
public struct RadioGroup<State> {
    private var labelText: String?
    private var descriptionText: String?
    private var radioItems: [RadioItem<State>] = []
    private var isDisabled: Bool = false
    private var isInvalid: Bool = false
    private var surfaceValue: RadioSurface = .base

    public init() {}

    public func label(_ l: String) -> Self { var c = self; c.labelText = l; return c }
    public func description(_ d: String) -> Self { var c = self; c.descriptionText = d; return c }
    public func item(_ i: RadioItem<State>) -> Self { var c = self; c.radioItems.append(i); return c }
    public func items(_ list: [RadioItem<State>]) -> Self { var c = self; c.radioItems.append(contentsOf: list); return c }
    public func disabled(_ d: Bool) -> Self { var c = self; c.isDisabled = d; return c }
    public func invalid(_ i: Bool) -> Self { var c = self; c.isInvalid = i; return c }
    public func surface(_ s: RadioSurface) -> Self { var c = self; c.surfaceValue = s; return c }

    public func build(_ k: Kit, key: String = "radio-group") -> El<State> {
        let c = k.c
        var root: El<State> = col()
            .key(key)
            .role(.radiogroup)
            .focusGroup(true)
            .gap(8)
            .disabled(isDisabled)
        if let labelText {
            root = root
                .label(labelText)
                .child(text(labelText).key("\(key)-label").font(k.ty.small.lh(11)).color(c.textFaint).a11yHidden())
        }
        if let descriptionText {
            root = root
                .description(descriptionText)
                .child(
                    text(descriptionText)
                        .key("\(key)-description")
                        .font(k.ty.small.lh(13.2))
                        .color(c.textFaint)
                        .wrapText()
                        .a11yHidden()
                )
        }
        var itemsCol: El<State> = col().key("\(key)-items").gap(12)
        for (idx, var item) in radioItems.enumerated() {
            if isDisabled { item = item.disabled(true) }
            item.isInvalid = isInvalid
            item.surfaceValue = surfaceValue
            itemsCol = itemsCol.child(item.build(k, key: "\(key)-item\(idx)").positionInSet(idx + 1, size: radioItems.count))
        }
        return root.child(itemsCol)
    }
}

/// Fluent segmented control matching `rune_kit::SegmentedControl`.
public struct SegmentedControl<State> {
    private enum WidthMode: Equatable {
        case points(Float)
        case fill
        case fit
    }

    private struct SegmentExtras {
        var icon: SVGIcon? = nil
        var trailing: El<State>? = nil
        var help: String? = nil
        var shortcut: String? = nil
        var description: String? = nil
        var controls: String? = nil
    }

    private var labels: [String]
    private var selectedIndex: Int?
    private var widthMode: WidthMode = .points(232)
    private var states: [ControlVisualState] = []
    private var extras: [SegmentExtras] = []
    private var isTabs: Bool = false
    private var labelText: String?
    private var onPickHandler: ((inout State, Int, inout Tx) -> Void)?

    public init(labels: [String], selected: Int?) {
        self.labels = labels
        self.selectedIndex = selected
    }

    private mutating func ensureExtras(_ index: Int) -> Bool {
        guard index >= 0 && index < labels.count else { return false }
        if extras.count <= index {
            extras.append(contentsOf: repeatElement(SegmentExtras(), count: index + 1 - extras.count))
        }
        return true
    }

    public func label(_ l: String) -> Self { var c = self; c.labelText = l; return c }
    public func width(_ w: Float?) -> Self {
        var c = self
        c.widthMode = w.map { .points($0) } ?? .fill
        return c
    }
    public func fit() -> Self { var c = self; c.widthMode = .fit; return c }
    public func segmentState(_ index: Int, _ s: ControlVisualState) -> Self {
        var c = self
        guard index >= 0 && index < labels.count else { return self }
        if c.states.count <= index {
            c.states.append(contentsOf: repeatElement(.rest, count: index + 1 - c.states.count))
        }
        c.states[index] = s
        return c
    }
    /// Leading 14 pt icon for segment `index`, tinted to match the segment's ink and hover colour.
    public func icon(_ index: Int, _ svg: SVGIcon) -> Self {
        var c = self
        if c.ensureExtras(index) { c.extras[index].icon = svg }
        return c
    }
    /// Leading 14 pt icons for segments in order (`nil` leaves a segment without an icon).
    public func icons(_ list: [SVGIcon?]) -> Self {
        var c = self
        let count = min(list.count, labels.count)
        if count > 0, c.extras.count < count {
            c.extras.append(contentsOf: repeatElement(SegmentExtras(), count: count - c.extras.count))
        }
        for idx in 0..<c.extras.count {
            c.extras[idx].icon = idx < list.count ? list[idx] : nil
        }
        return c
    }
    /// Trailing element rendered after segment `index`'s label, separated by a 6 pt gap.
    public func trailing(_ index: Int, _ el: El<State>) -> Self {
        var c = self
        if c.ensureExtras(index) { c.extras[index].trailing = el }
        return c
    }
    /// Tooltip text (`El.help`) for segment `index`.
    public func help(_ index: Int, _ text: String) -> Self {
        var c = self
        if c.ensureExtras(index) { c.extras[index].help = text }
        return c
    }
    /// Keyboard shortcut hint for segment `index`.
    public func shortcut(_ index: Int, _ s: String) -> Self {
        var c = self
        if c.ensureExtras(index) { c.extras[index].shortcut = s }
        return c
    }
    /// Accessible description for segment `index` (`aria-description`).
    public func description(_ index: Int, _ text: String) -> Self {
        var c = self
        if c.ensureExtras(index) { c.extras[index].description = text }
        return c
    }
    /// Wires segment `index`'s `aria-controls` relation to `key`.
    public func controls(_ index: Int, _ key: String) -> Self {
        var c = self
        if c.ensureExtras(index) { c.extras[index].controls = key }
        return c
    }
    /// Switches accessibility roles from `radiogroup`/`radio` to `tablist` (horizontal) / `tab` (`SegmentedControl::as_tabs`).
    public func asTabs(_ on: Bool = true) -> Self {
        var c = self
        c.isTabs = on
        return c
    }
    public func onPick(_ f: @escaping (inout State, Int, inout Tx) -> Void) -> Self {
        var c = self
        c.onPickHandler = f
        return c
    }

    private static func labelFont(_ k: Kit) -> TextStyle {
        k.ty.ui.lh(13)
    }

    /// Whether every label reads whole at this width, in equal or label-sized segments
    /// (`SegmentedControl::labels_fit`); when not, labels truncate with an ellipsis. Always true
    /// for `.fit`, for `.fill` (`width(nil)`), and when any segment has a trailing element.
    public func labelsFit(_ k: Kit) -> Bool {
        switch widthMode {
        case .points(let w):
            guard let need = needs(k) else { return true }
            let avail = room(k, width: w)
            if k.segmentsFitLabels {
                return need.reduce(0.0, +) <= avail + 0.01
            } else {
                let share = avail / Float(max(1, labels.count))
                return need.allSatisfy { $0 <= share + 0.01 }
            }
        case .fill, .fit:
            return true
        }
    }

    /// The room a width in points leaves the segments, inside the groove and between the gaps.
    private func room(_ k: Kit, width w: Float) -> Float {
        let m = k.segmentedMetrics()
        return max(0.0, w - 2.0 * m.inset - m.gap * Float(max(1, labels.count) - 1))
    }

    /// The width each segment needs for its icon and label, or `nil` when one has a trailing element.
    private func needs(_ k: Kit) -> [Float]? {
        if extras.contains(where: { $0.trailing != nil }) {
            return nil
        }
        let m = k.segmentedMetrics()
        let font = Self.labelFont(k)
        return labels.enumerated().map { i, l in
            let glyph = i < extras.count && extras[i].icon != nil
            let labelW: Float = l.isEmpty ? 0.0 : TextMeasure.measure(l, style: font).x
            return 2.0 * m.paddingX + (glyph ? 14.0 : 0.0) + (glyph && !l.isEmpty ? 6.0 : 0.0) + labelW
        }
    }

    /// Label-sized segments for a width in points, when `k.segmentsFitLabels` is on, an equal share
    /// would cut a label, and the labels together still fit; `nil` for equal segments.
    private func sized(_ k: Kit, width w: Float) -> [Float]? {
        guard k.segmentsFitLabels else { return nil }
        let avail = room(k, width: w)
        let n = Float(max(1, labels.count))
        guard let need = needs(k) else { return nil }
        let total = need.reduce(0.0, +)
        if need.allSatisfy({ $0 <= avail / n }) || total > avail + 0.01 {
            return nil
        }
        let extra = (avail - total) / n
        return need.map { $0 + extra }
    }

    public func build(_ k: Kit, key: String = "segmented") -> El<State> {
        let sized: [Float]? = if case .points(let w) = widthMode { self.sized(k, width: w) } else { nil }
        let c = k.c
        let m = k.segmentedMetrics()
        let (height, radius, paddingX) = (m.height, m.radius, m.paddingX)
        let (inset, gap) = (m.inset, m.gap)
        let innerH = height - 2.0 * inset
        let innerR = max(0.0, radius - inset)
        let n = max(1, labels.count)
        let font = Self.labelFont(k)
        var root: El<State> = row()
            .key(key)
            .role(isTabs ? .tabList : .radiogroup)
            .focusGroup(true)
            .h(height)
            .itemsCenter()
            .rounded(radius)
            .bg(c.layer01)
            .p(inset)
            .gap(gap)
            .shadows([Shadow(x: 0, y: 0, blur: 0, spread: 0.5, color: c.borderBase)])

        if isTabs {
            root = root.orientation(.horizontal)
        }
        if let labelText {
            root = root.label(labelText)
        }
        switch widthMode {
        case .points(let w): root = root.w(w)
        case .fill: root = root.wFull()
        case .fit: root = root.equalColumns(n)
        }

        let indicator: El<State> = el()
            .key("\(key)-indicator")
            .h(innerH)
            .rounded(innerR)
            .bg(c.bgBase)
            .shadows([Shadow(x: 0, y: 0, blur: 0, spread: 0.5, color: c.borderStrong)])
            .animateLayout(k.motion.control)
            .a11yHidden()

        if let sel = selectedIndex {
            switch widthMode {
            case .points(let w):
                let (x, seg): (Float, Float)
                if let ws = sized, sel >= 0, sel < ws.count {
                    let prefix = ws[..<sel].reduce(0.0, +)
                    x = inset + prefix + gap * Float(sel)
                    seg = ws[sel]
                } else {
                    let s = max(0.0, (w - 2.0 * inset - gap * Float(n - 1)) / Float(n))
                    x = inset + (s + gap) * Float(sel)
                    seg = s
                }
                root = root.child(indicator.w(seg).absolute(x: x, y: inset))
            case .fit:
                root = root.child(indicator.gridCell(column: sel))
            case .fill:
                break
            }
        }

        for (i, l) in labels.enumerated() {
            let extra = i < extras.count ? extras[i] : SegmentExtras()
            let st = i < states.count ? states[i] : .rest
            let on = selectedIndex == i
            let ink = (on || st == .hover) ? c.textBase : c.textMuted
            let hovers = (st == .rest && !on && onPickHandler != nil)
            let trimmedLabel = l.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasLabel = !trimmedLabel.isEmpty
            let helpText = extra.help.flatMap { $0.isEmpty ? nil : $0 }
            let shortcutRaw = extra.shortcut.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            let (tip, formattedShortcut) = composeActionHelp(
                help: helpText,
                label: hasLabel ? l : "",
                shortcut: shortcutRaw
            )
            let a11yName: String? = hasLabel ? l : helpText

            var seg: El<State> = row()
                .key("\(key)-segment\(i)")
                .role(isTabs ? .tab : .radio)
                .focusable(st != .disabled)
                .focusSelected(on)
                .positionInSet(i + 1, size: n)
                .disabled(st == .disabled)
                .shrink(1)
                .h(innerH)
                .px(paddingX)
                .gap(6.0)
                .center()
                .rounded(innerR)
            if let ws = sized {
                seg = seg.w(ws[i])
            } else {
                seg = seg.grow(1)
            }
            seg = isTabs ? seg.itemSelected(on) : seg.checked(on)

            if let a11yName {
                seg = seg.label(a11yName)
            }
            if let tip {
                seg = seg.help(tip)
            }
            if let explicitDesc = extra.description {
                seg = seg.description(explicitDesc)
            } else if let h = helpText {
                if hasLabel && h.trimmingCharacters(in: .whitespacesAndNewlines) != trimmedLabel {
                    seg = seg.description(h)
                } else {
                    seg = seg.description("")
                }
            } else if !formattedShortcut.isEmpty {
                seg = seg.description("")
            }
            if !formattedShortcut.isEmpty {
                seg = seg.shortcutHint(formattedShortcut)
            }
            if let ctrl = extra.controls, !ctrl.isEmpty {
                seg = seg.controls(ctrl)
            }
            if let svg = extra.icon {
                var glyph: El<State> = Rune.icon(svg, size: 14.0).key("\(key)-icon\(i)").color(ink).a11yHidden()
                if hovers { glyph = glyph.groupColor(c.textBase) }
                seg = seg.child(glyph)
            }
            if !l.isEmpty {
                var labelEl: El<State> = text(l)
                    .key("\(key)-label\(i)")
                    .font(font)
                    .color(ink)
                    .ellipsis()
                    .a11yHidden()
                if hovers { labelEl = labelEl.groupColor(c.textBase) }
                seg = seg.child(labelEl)
            }
            if let trailingEl = extra.trailing {
                seg = seg.child(trailingEl)
            }

            seg = k.focusRingState(seg, 2.0, -2.0, st == .focus)
            if widthMode == .fit {
                seg = seg.gridCell(column: i)
            }
            if widthMode == .fill && on {
                seg = seg
                    .bg(c.bgBase)
                    .shadows([Shadow(x: 0, y: 0, blur: 0, spread: 0.5, color: c.borderStrong)])
            }
            switch st {
            case .disabled: seg = seg.layerOpacity(0.45)
            case .hover where !on: seg = seg.bg(c.hover)
            default: break
            }
            if hovers {
                seg = k.interactive(seg)
            }
            if st != .disabled, let pick = onPickHandler {
                seg = seg.onClick { state, tx in pick(&state, i, &tx) }
            }
            root = root.child(seg)
        }
        return root
    }
}

public enum ButtonVariant: Sendable, Hashable {
    case primary
    case accent
    case neutral
    case ghost
    case ghostMuted
    case danger
    case warning
    case outline
    case ghostFaint
    case loading

    public static var contrast: Self { .primary }
    public static var submit: Self { .accent }
}

extension Kit {
    /// Interactive button (`Kit::button`).
    public func button<State>(
        key: String,
        _ labelText: String,
        variant: ButtonVariant = .neutral,
        size: ControlSize = .regular,
        leadingIcon: SVGIcon? = nil,
        trailingIcon: SVGIcon? = nil,
        disabled: Bool = false,
        visualState: ControlVisualState = .rest,
        onClick: @escaping (inout State, inout Tx) -> Void
    ) -> El<State> {
        actionButton(
            key: key, label: .text(labelText), variant: variant, size: size,
            leadingIcon: leadingIcon, trailingIcon: trailingIcon, disabled: disabled,
            visualState: visualState, onClick: onClick
        )
    }

    /// Compact square icon button (`Kit::icon_button`).
    public func iconButton<State>(
        key: String,
        svg: SVGIcon,
        label labelText: String,
        size: ControlSize = .regular,
        variant: ButtonVariant = .neutral,
        disabled: Bool = false,
        visualState: ControlVisualState = .rest,
        expanded: Bool? = nil,
        pressed: Bool? = nil,
        omitHelp: Bool = false,
        onClick: ((inout State, inout Tx) -> Void)?
    ) -> El<State> {
        let state: ControlVisualState = disabled ? .disabled : visualState
        var skin = buttonSkin(variant == .primary ? .accent : variant)
        if variant == .primary || variant == .accent {
            skin.icon = c.submitIcon
        } else if variant == .ghostMuted && (state == .pressed || expanded == true || pressed == true) {
            skin.icon = c.iconBase
        }
        if (expanded == true || pressed == true) && variant.isGhost {
            skin.fill = skin.pressed
        }

        let (side, cornerRadius, glyphSize): (Float, Float, Float) = {
            if metrics.iconButton != nil {
                let m = iconButtonMetrics(size)
                return (m.size, m.radius, m.icon)
            }
            switch size {
            case .mini, .small, .regular, .large, .extraLarge:
                let m = iconButtonMetrics(size)
                return (m.size, m.radius, m.icon)
            case .sm:
                return (size.height, radius.sm, 16)
            case .md, .lg:
                return (size.height, radius.md, 16)
            }
        }()

        var node: El<State> = row()
            .key(key)
            .role(.button)
            .label(labelText)
        if !omitHelp {
            node = node.help(labelText)
        }
        if let expanded {
            node = node.expanded(expanded)
        }
        if let pressed {
            node = node.checked(pressed)
        }
        node = node
            .square(side)
            .center()
            .rounded(cornerRadius)
            .child(icon(svg, size: glyphSize).key("icon").color(skin.icon).a11yHidden())
        return paintButton(node, skin: skin, state: state, variant: variant, onClick: onClick)
    }

    /// Animated toggle switch (`Kit::switch`).
    public func switchControl<State>(
        key: String,
        isOn: Bool,
        label labelText: String? = nil,
        disabled: Bool = false,
        onToggle: @escaping (inout State, Bool) -> Void
    ) -> El<State> {
        let trackW: Float = 38
        let trackH: Float = 22
        let knobSize: Float = 18
        let pad: Float = 2

        let trackFill = isOn ? c.bgAccent : c.layer03
        let knobX = isOn ? (trackW - knobSize - pad) : pad

        let knob: El<State> = el()
            .key("\(key)-knob")
            .square(knobSize)
            .pill()
            .bg(isOn ? c.knobOn : c.knob)
            .shadows(elevation.knob)
            .absolute(x: knobX, y: pad)
            .animateLayout(motion.control)

        var track: El<State> = el()
            .key(key)
            .role(.switchControl)
            .checked(isOn)
            .size(trackW, trackH)
            .pill()
            .bg(trackFill)
            .animate(motion.control)
            .child(knob.a11yHidden())

        if let labelText {
            track = track.label(labelText)
        }
        if disabled {
            return track.opacity(0.45).disabled()
        }
        return track
            .pressScale(0.96)
            .focusRing(c.borderFocus)
            .onClick { state, _ in onToggle(&state, !isOn) }
    }

    /// Animated checkbox (`Kit::checkbox`).
    public func checkbox<State>(
        key: String,
        checked: Bool,
        indeterminate: Bool = false,
        label labelText: String? = nil,
        disabled: Bool = false,
        onToggle: @escaping (inout State, Bool) -> Void
    ) -> El<State> {
        let active = checked || indeterminate
        let boxFill = active ? c.bgAccent : c.surfaceWeak
        let boxBorder = active ? c.bgAccent : c.borderStrong

        var box: El<State> = row()
            .key("\(key)-box")
            .square(18)
            .center()
            .rounded(radius.sm)
            .bg(boxFill)
            .border(1.0, boxBorder)
            .animate(motion.control)

        if checked {
            box = box.child(
                icon(KitIcons.check, size: 12)
                    .key("\(key)-mark")
                    .color(c.submitFg)
                    .transition(Transition.scale(0.6).kitRules(small: true).spring(motion.control))
            )
        } else if indeterminate {
            box = box.child(
                icon(KitIcons.minus, size: 12)
                    .key("\(key)-indeterminate")
                    .color(c.submitFg)
                    .transition(Transition.scale(0.6).kitRules(small: true).spring(motion.control))
            )
        }

        var wrapper: El<State> = row()
            .key(key)
            .role(.checkbox)
            .itemsCenter()
            .gap(8)
            .child(box.a11yHidden())
        wrapper = indeterminate ? wrapper.checkedMixed() : wrapper.checked(checked)

        if let labelText {
            wrapper = wrapper
                .label(labelText)
                .child(text(labelText).font(ty.ui).color(c.textBase).a11yHidden())
        }

        if disabled {
            return wrapper.opacity(0.45).disabled()
        }
        return wrapper
            .focusRing(c.borderFocus)
            .onClick { state, _ in onToggle(&state, !checked) }
    }

    /// Roving radio group (`Kit::radio_group`).
    public func radioGroup<State, ID: Hashable & CustomStringConvertible>(
        key: String,
        options: [(id: ID, label: String)],
        selected: ID,
        onSelect: @escaping (inout State, ID) -> Void
    ) -> El<State> {
        var container: El<State> = col()
            .key(key)
            .role(.radiogroup)
            .gap(8)
            .focusGroup(true)

        for (index, opt) in options.enumerated() {
            let isSel = (opt.id == selected)
            var circle: El<State> = row()
                .square(18)
                .center()
                .pill()
                .bg(isSel ? c.bgAccent : c.surfaceWeak)
                .border(1.0, isSel ? c.bgAccent : c.borderStrong)
                .animate(motion.control)

            if isSel {
                circle = circle.child(
                    el()
                        .key("\(key)-\(opt.id)-dot")
                        .square(8)
                        .pill()
                        .bg(c.submitFg)
                        .transition(Transition.scale(0.5).kitRules(small: true))
                )
            }

            let item: El<State> = row()
                .key("\(key)-\(opt.id)")
                .role(.radio)
                .label(opt.label)
                .focusSelected(isSel)
                .checked(isSel)
                .positionInSet(index + 1, size: options.count)
                .itemsCenter()
                .gap(8)
                .child(circle.a11yHidden())
                .child(text(opt.label).font(ty.ui).color(c.textBase).a11yHidden())
                .focusable(true)
                .focusRing(c.borderFocus)
                .onClick { state, _ in onSelect(&state, opt.id) }

            container = container.child(item)
        }
        return container
    }

    /// Segmented control / pill tab bar with shared-element sliding indicator (`Travel.screen`)!
    public func segmentedControl<State, ID: Hashable & CustomStringConvertible>(
        key: String,
        options: [(id: ID, label: String)],
        selected: ID,
        onSelect: @escaping (inout State, ID) -> Void
    ) -> El<State> {
        var bar: El<State> = row()
            .key(key)
            .role(.radiogroup)
            .p(3)
            .gap(2)
            .rounded(radius.lg)
            .bg(c.layer02)
            .border(1.0, c.borderMuted)
            .focusGroup(true)

        for (index, opt) in options.enumerated() {
            let isSel = (opt.id == selected)
            var seg: El<State> = row()
                .key("\(key)-\(opt.id)")
                .role(.radio)
                .label(opt.label)
                .focusSelected(isSel)
                .checked(isSel)
                .positionInSet(index + 1, size: options.count)
                .grow(1)
                .h(26)
                .px(12)
                .center()
                .rounded(radius.md)

            if isSel {
                // Shared-element active pill travelling smoothly across segments via `Travel.screen`!
                seg = seg.child(
                    el()
                        .key("\(key)-active-pill")
                        .a11yHidden()
                        .pin(top: 0, right: 0, bottom: 0, left: 0)
                        .rounded(radius.md)
                        .bg(c.surfaceRaised)
                        .shadows(shadowLayers(elevation.raised))
                        .animateLayout(LayoutAnim(spring: Tok.Motion.MORPH, travel: .screen))
                )
            }

            seg = seg
                .child(
                    text(opt.label)
                        .font(isSel ? ty.uiMedium : ty.ui)
                        .color(isSel ? c.textBase : c.textMuted)
                        .noWrap()
                        .z(1).a11yHidden()
                )
                .focusRing(c.borderFocus, offset: -2.0)
                .onClick { state, _ in onSelect(&state, opt.id) }

            bar = bar.child(seg)
        }
        return bar
    }

    /// Continuous draggable slider (`Kit::slider`) supporting click-to-jump and `Escape` drag cancel.
    public func slider<State>(
        key: String,
        value: Float,
        range: ClosedRange<Float> = 0...1,
        width: Float? = nil,
        onChange: @escaping (inout State, Float) -> Void
    ) -> El<State> {
        let span = max(1e-5, range.upperBound - range.lowerBound)
        let frac = ((value - range.lowerBound) / span).clamped(to: 0...1)
        let trackH: Float = 6
        let knobD: Float = 16

        var root: El<State> = row()
            .key(key)
            .role(.slider)
            .selected(String(format: "%.2f", value))
            .h(24)
            .itemsCenter()
            .focusRing(c.borderFocus)
            .onDrag { state, drag, _ in
                let usable = max(1.0, drag.size.x - knobD)
                let f = ((drag.local.x - knobD * 0.5) / usable).clamped(to: 0...1)
                let newVal = range.lowerBound + f * span
                onChange(&state, newVal)
            }
            .onKey { state, ev, _ in
                let step = span * 0.05
                if ev.key == .arrowLeft || ev.key == .arrowDown {
                    onChange(&state, (value - step).clamped(to: range))
                    return true
                } else if ev.key == .arrowRight || ev.key == .arrowUp {
                    onChange(&state, (value + step).clamped(to: range))
                    return true
                }
                return false
            }

        if let width {
            root = root.w(width)
        } else {
            root = root.wFull()
        }

        let track: El<State> = row()
            .key("\(key)-track")
            .wFull()
            .h(trackH)
            .pill()
            .bg(c.layer03)
            .itemsCenter()
            .child(
                el()
                    .key("\(key)-fill")
                    .wFrac(frac)
                    .hFull()
                    .pill()
                    .bg(c.bgAccent)
            )

        var knob: El<State> = el()
            .key("\(key)-knob")
            .square(knobD)
            .pill()
            .bg(c.knob)
            .border(0.5, c.borderBase)
            .shadows(shadowLayers(elevation.knob))
            .animateLayout(motion.control)

        if let width {
            knob = knob.absolute(x: frac * max(0, width - knobD), y: (24 - knobD) * 0.5)
            return root.child(track).child(knob)
        }
        return root.child(track).child(knob.ml(-knobD * 0.5))
    }
}
