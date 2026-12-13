import Rune

/// Supported range for applying text scaling to a kit. A valid OS preference is preserved
/// separately in KitEnv, so the theme can decide how to apply it.
public let textScales: ClosedRange<Float> = 0.5...3

private func clampedTextScale(_ scale: Float) -> Float {
    guard scale.isFinite && scale > 0 else { return 1 }
    return min(textScales.upperBound, max(textScales.lowerBound, scale))
}

private func scaleBy(_ value: Float, _ from: Float, _ to: Float) -> Float {
    value == 0 || from == to ? value : Float(Double(value) * Double(to) / Double(from))
}

internal extension TextStyle {
    func kitScaled(from: Float, to: Float) -> Self {
        guard from != to else { return self }
        var copy = self
        copy.size = scaleBy(size, from, to)
        copy.lineHeight = lineHeight.map { scaleBy($0, from, to) }
        copy.letterSpacing = scaleBy(letterSpacing, from, to)
        return copy
    }
}

private extension BySize {
    mutating func update(_ modify: (inout T) -> Void) {
        modify(&mini)
        modify(&small)
        modify(&regular)
        modify(&large)
        modify(&extraLarge)
    }
}

public extension Kit {
    func textScale() -> Float { metrics.textScale.map(clampedTextScale) ?? 1 }

    /// Apply an absolute scale. Reapplying the same value is a no-op, and changing the
    /// scale retains custom typography, radii, gaps, icon padding and control metrics.
    func withTextScale(_ scale: Float) -> Kit {
        let to = clampedTextScale(scale)
        let from = textScale()
        guard abs(to - from) >= 0.000001 else { return self }
        func points(_ value: Float) -> Float { scaleBy(value, from, to) }
        func scaled(_ style: TextStyle) -> TextStyle { style.kitScaled(from: from, to: to) }
        var type = ty
        type.ui = scaled(type.ui)
        type.uiMedium = scaled(type.uiMedium)
        type.uiCompact = scaled(type.uiCompact)
        type.small = scaled(type.small)
        type.smallMedium = scaled(type.smallMedium)
        type.body = scaled(type.body)
        type.bodyMedium = scaled(type.bodyMedium)
        type.textSmall = scaled(type.textSmall)
        type.textSmallMedium = scaled(type.textSmallMedium)
        type.textXsmall = scaled(type.textXsmall)
        type.textXsmallMedium = scaled(type.textXsmallMedium)
        type.customMono = type.customMono.map(scaled)
        type.appliedScale = to

        var m = metrics
        var button = m.button ?? ButtonMetrics.kit(self)
        button.update { b in
            b.height = points(b.height)
            b.icon = points(b.icon)
        }
        m.button = button
        var iconButton = m.iconButton ?? IconButtonMetrics.kit(self)
        iconButton.update { b in
            let oldIcon = kitNonNeg(b.icon)
            b.icon = points(oldIcon)
            b.size = kitNonNeg(Float(Double(kitNonNeg(b.size)) + (Double(b.icon) - Double(oldIcon))))
        }
        m.iconButton = iconButton
        var field = fieldMetrics()
        field.height = points(field.height)
        field.largeHeight = points(field.largeHeight)
        m.field = field
        var area = textAreaMetrics()
        area.style = scaled(area.style)
        m.textArea = area
        m.textAreaMinHeight = points(textAreaMinHeight())
        var segmented = segmentedMetrics()
        segmented.height = points(segmented.height)
        m.segmented = segmented
        m.disclosureHeaderHeight = points(disclosureHeaderHeight())
        var badge = badgeMetrics()
        badge.height = points(badge.height)
        m.badge = badge
        var keybind = keybindMetrics()
        keybind.height = points(keybind.height)
        keybind.label = scaled(keybind.label)
        m.keybind = keybind
        var dialog = dialogMetrics()
        dialog.title = dialog.title.map(scaled)
        m.dialog = dialog
        var popup = popupRowMetrics()
        popup.height = points(popup.height)
        m.popupRow = popup
        var select = selectMetrics()
        select.chevron = points(select.chevron)
        select.chevronBox = points(select.chevronBox)
        m.select = select
        var popover = popoverMetrics()
        popover.minWidth = points(popover.minWidth)
        popover.maxWidth = points(popover.maxWidth)
        m.popover = popover
        m.textScale = to == 1 ? nil : to
        var copy = self
        copy.ty = type
        copy.metrics = m
        return copy
    }

    func caption() -> TextStyle { ty.small.lh(textSize(16)) }
    func text(_ style: TextStyle) -> TextStyle { style.kitScaled(from: 1, to: textScale()) }
    func textSize(_ points: Float) -> Float { points * textScale() }

    internal func iconSlot(_ size: ControlSize, _ points: Float) -> Float {
        let scale = textScale()
        guard scale != 1 else { return points }
        return Float(Double(points) + Double(iconButtonMetrics(size).icon) * (1 - 1 / Double(scale)))
    }
}
