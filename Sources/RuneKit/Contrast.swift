import Rune

/// One text token or semantic role whose lowest contrast misses its requested floor.
public struct TextShortfall: Hashable, Sendable {
    public let name: String
    public let color: Color
    public let lowest: Float
    public let floor: Float
}

public extension Kit {
    func increasedContrast() -> Kit {
        var copy = self
        copy.metrics.increasedContrast = true
        let ink = c.textBase
        copy.c.textMuted = c.textMuted.mix(with: ink, t: 0.5)
        copy.c.textFaint = c.textFaint.mix(with: ink, t: 0.5)
        copy.c.iconMuted = c.iconMuted.mix(with: c.iconBase, t: 0.5)
        copy.c.iconFaint = c.iconFaint.mix(with: c.iconBase, t: 0.5)
        copy.c.borderMuted = c.borderMuted.mix(with: ink, t: 1 / 3)
        copy.c.borderWeak = c.borderWeak.mix(with: ink, t: 1 / 3)
        copy.c.borderBase = c.borderBase.mix(with: ink, t: 1 / 3)
        copy.c.borderStrong = c.borderStrong.mix(with: ink, t: 1 / 3)
        // Text scaling materializes the default keycap metrics. Keep its unused
        // palette rim in sync whichever order contrast and scaling are applied.
        if var cap = metrics.keybind, cap.borderWidth == 0, cap.borderColor == c.borderBase {
            cap.borderColor = copy.c.borderBase
            copy.metrics.keybind = cap
        }
        copy.roles.meta = roles.meta?.mix(with: ink, t: 0.5)
        return copy
    }

    func isIncreasedContrast() -> Bool { metrics.increasedContrast }
    internal func textFloors() -> (body: Float, faint: Float) { isIncreasedContrast() ? (7, 4.5) : (4.5, 3) }
    internal func textFloor() -> Float { textFloors().body }
    func textSurfaces() -> [Color] { [c.bgBase, c.bgDeep, c.layer01] }

    func legibleText() -> Kit { legibleTextOn(textSurfaces()) }
    func legibleTextOn(_ fills: [Color]) -> Kit {
        guard !fills.isEmpty else { return self }
        let (body, faint) = textFloors()
        var copy = self
        copy.c.textStrong = legibleOnAll(c.textStrong, fills, min: body)
        copy.c.textBase = legibleOnAll(c.textBase, fills, min: body)
        copy.c.textWeak = legibleOnAll(c.textWeak, fills, min: body)
        copy.c.textMuted = legibleOnAll(c.textMuted, fills, min: body)
        copy.c.textAccent = legibleOnAll(c.textAccent, fills, min: body)
        copy.c.textFaint = legibleOnAll(c.textFaint, fills, min: faint)
        for role in TextRole.allCases {
            if let color = roles[role] {
                copy.roles[role] = legibleOnAll(color, fills, min: body)
            } else if role == .added || role == .removed || role == .error {
                let resolved = copy.roleColor(role)
                let held = legibleOnAll(resolved, fills, min: body)
                if held != resolved { copy.roles[role] = held }
            }
        }
        return copy
    }

    func textShortOfFloor() -> [TextShortfall] { textShortOfFloorOn(textSurfaces()) }
    func textShortOfFloorOn(_ fills: [Color]) -> [TextShortfall] {
        guard !fills.isEmpty else { return [] }
        let (body, faint) = textFloors()
        let tokens = [
            ("text_strong", c.textStrong, body), ("text_base", c.textBase, body),
            ("text_weak", c.textWeak, body), ("text_muted", c.textMuted, body),
            ("text_accent", c.textAccent, body), ("text_faint", c.textFaint, faint),
        ]
        let all = tokens + TextRole.allCases.map { ($0.name, roleColor($0), body) }
        return all.compactMap { name, color, floor in
            let lowest = worstContrast(color, fills)
            return lowest < floor ? .init(name: name, color: color, lowest: lowest, floor: floor) : nil
        }
    }

    /// In increased contrast, hold the full body floor on both the field and page for
    /// linear and sRGB compositing. Leave a passing translucent token unmodified.
    func fieldPlaceholderColor() -> Color {
        let fg = c.textFaint
        guard isIncreasedContrast() else { return fg }
        let clean = fg.alpha(fg.a.isFinite ? min(1, max(0, fg.a)) : 0)
        let base = c.bgBase.alpha(1)
        let fills = [base, opaqueOver(c.page, base)]
        let floor = textFloor()
        let passes = fills.allSatisfy { fill in
            let blended = JsonTheme.withBlend(true) { over(clean, fill) }
            return blended.contrastRatio(with: fill) >= floor
        }
        if passes && worstContrast(clean, fills) >= floor { return fg }
        let seed = passes ? clean : JsonTheme.withBlend(true) { over(clean, base) }
        return legibleOnAll(seed, fills, min: floor)
    }

    /// Keep diff and change fills on the original side of the light/dark boundary.
    internal func changeTint(_ base: Color, _ hue: Color, _ amount: Float) -> Color {
        let base = opaqueOver(base, c.bgBase.alpha(1))
        let hue = opaqueOver(hue, base)
        let amount = amount.isFinite ? max(0, min(1, amount)) : 0
        let target = isIncreasedContrast() ? min(1, amount * 1.6) : amount
        let needed = textFloor() * 1.02
        let pole: Color = Color.white.contrastRatio(with: base) >= Color.black.contrastRatio(with: base) ? .white : .black
        let a = base.toOKLab(), b = hue.toOKLab()
        func tint(_ t: Float) -> Color {
            .fromOKLab([a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3]])
        }
        let full = tint(target)
        if pole.contrastRatio(with: full) >= needed { return full }
        let current = pole.contrastRatio(with: base)
        if current < needed { return pole.contrastRatio(with: full) >= current ? full : base }
        var low: Float = 0, high = target
        for _ in 0..<24 {
            let mid = (low + high) * 0.5
            if pole.contrastRatio(with: tint(mid)) >= needed { low = mid } else { high = mid }
        }
        return tint(low)
    }
}
