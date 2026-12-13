import Rune

/// Color overrides are independent of the existing Swift geometry options.
/// An unresolved look inherits any unspecified paints from the host Kit.
enum DiffSlot: Hashable, Sendable, CaseIterable {
    case background, text, muted, faint, border, header, hover
    case addLine, addGutter, addWord, addNumber, addBar, addCount
    case removeLine, removeGutter, removeWord, removeNumber, removeBar, removeCount
    case gap, separator, empty, selected, selectedGutter, selection, accent, onAccent
}

struct DiffPaints: Hashable, Sendable {
    let colors: [DiffSlot: Color]

    init(_ kit: Kit, overrides: [DiffSlot: Color] = [:]) {
        let c = kit.c
        let dark = kit.dark
        let bg = c.bgBase
        let info = c.info.icon
        let add = kit.roleColor(.added)
        let remove = kit.roleColor(.removed)

        func tint(_ base: Color, _ hue: Color, _ t: Float) -> Color {
            let a = base.toOKLab()
            let b = hue.toOKLab()
            return .fromOKLab([a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t,
                               a[2] + (b[2] - a[2]) * t, base.a])
        }

        func change(_ hue: Color, _ amount: Float) -> Color {
            // Swift themes can layer a translucent diff on an application
            // surface. Preserve its authored alpha in regular contrast.
            if !kit.isIncreasedContrast() && (bg.a < 1 || hue.a < 1) { return tint(bg, hue, amount) }
            return kit.changeTint(bg, hue, amount)
        }

        func number(_ hue: Color, _ gutter: Color) -> Color {
            let raw = tint(c.textMuted, hue, 0.7)
            return kit.isIncreasedContrast() ? legible(raw, gutter, min: kit.textFloor()) : raw
        }

        let addedGutter = change(add, dark ? 0.20 : 0.17)
        let removedGutter = change(remove, dark ? 0.20 : 0.17)
        var resolved: [DiffSlot: Color] = [
            .background: bg, .text: c.textBase, .muted: c.textMuted, .faint: c.textFaint,
            .border: c.borderWeak, .header: c.layer01,
            .hover: kit.alpha(c.textBase, dark ? 0.06 : 0.035),
            .addLine: change(add, dark ? 0.13 : 0.10),
            .addGutter: addedGutter, .addWord: change(add, dark ? 0.32 : 0.27),
            .addNumber: number(add, addedGutter), .addBar: add, .addCount: kit.roles.added ?? c.success.fg,
            .removeLine: change(remove, dark ? 0.13 : 0.10),
            .removeGutter: removedGutter, .removeWord: change(remove, dark ? 0.32 : 0.27),
            .removeNumber: number(remove, removedGutter), .removeBar: remove,
            .removeCount: kit.roles.removed ?? c.danger.fg,
            .gap: tint(bg, info, dark ? 0.10 : 0.06),
            .separator: tint(bg, dark ? c.white : .black, dark ? 0.05 : 0.02),
            .empty: tint(bg, c.textBase, dark ? 0.03 : 0.025),
            .selected: change(info, dark ? 0.20 : 0.14),
            .selectedGutter: change(info, dark ? 0.32 : 0.26),
            .selection: kit.selection(), .accent: info, .onAccent: c.white,
        ]
        resolved.merge(overrides, uniquingKeysWith: { _, chosen in chosen })
        colors = resolved
    }

    subscript(_ slot: DiffSlot) -> Color { colors[slot]! }
}

extension DiffLook {
    /// Freeze the current Kit colors, including role and contrast adjustments.
    public static func fromKit(_ kit: Kit) -> Self {
        var look = Self()
        look.swatches = DiffPaints(kit).colors
        return look
    }

    public static func neutral(dark: Bool) -> Self { fromKit(.neutral(dark: dark)) }

    private func setting(_ slot: DiffSlot, _ color: Color) -> Self {
        var copy = self
        copy.swatches[slot] = color
        return copy
    }

    public func bg(_ color: Color) -> Self { setting(.background, color) }
    public func text(_ color: Color) -> Self { setting(.text, color) }
    public func muted(_ color: Color) -> Self { setting(.muted, color) }
    public func faint(_ color: Color) -> Self { setting(.faint, color) }
    public func border(_ color: Color) -> Self { setting(.border, color) }
    public func header(_ background: Color) -> Self { setting(.header, background) }
    public func hover(_ color: Color) -> Self { setting(.hover, color) }

    public func added(_ line: Color, _ gutter: Color, _ word: Color) -> Self {
        setting(.addLine, line).setting(.addGutter, gutter).setting(.addWord, word)
    }
    public func addedBar(_ color: Color) -> Self { setting(.addBar, color) }
    public func addedNumber(_ color: Color) -> Self { setting(.addNumber, color) }
    public func addedCount(_ color: Color) -> Self { setting(.addCount, color) }

    public func removed(_ line: Color, _ gutter: Color, _ word: Color) -> Self {
        setting(.removeLine, line).setting(.removeGutter, gutter).setting(.removeWord, word)
    }
    public func removedBar(_ color: Color) -> Self { setting(.removeBar, color) }
    public func removedNumber(_ color: Color) -> Self { setting(.removeNumber, color) }
    public func removedCount(_ color: Color) -> Self { setting(.removeCount, color) }

    public func gap(_ background: Color) -> Self { setting(.gap, background) }
    public func separator(_ background: Color) -> Self { setting(.separator, background) }
    public func empty(_ background: Color) -> Self { setting(.empty, background) }
    public func selected(_ line: Color, _ gutter: Color) -> Self {
        setting(.selected, line).setting(.selectedGutter, gutter)
    }
    public func selection(_ color: Color) -> Self { setting(.selection, color) }
    public func accent(_ background: Color, _ icon: Color) -> Self {
        setting(.accent, background).setting(.onAccent, icon)
    }
}
