#if !RuneKitCoreOnly || RuneKitAnsiLog
import Foundation
import Rune

/// ANSI SGR colors stay unresolved while a stream is arriving. Changing a
/// palette recolors stored lines without parsing or copying the source again.
public enum AnsiColor: Sendable, Hashable {
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public enum AnsiUnderline: Sendable, Hashable {
    case none, single, double
}

public struct AnsiStyle: Sendable, Hashable {
    public var fg: AnsiColor?
    public var bg: AnsiColor?
    public var underlineColor: AnsiColor?
    public var bold: Bool
    public var dim: Bool
    public var italic: Bool
    public var underline: AnsiUnderline
    public var overline: Bool
    public var strikethrough: Bool
    public var inverse: Bool
    public var hidden: Bool

    public init(
        fg: AnsiColor? = nil, bg: AnsiColor? = nil, underlineColor: AnsiColor? = nil,
        bold: Bool = false, dim: Bool = false, italic: Bool = false, underline: AnsiUnderline = .none,
        overline: Bool = false, strikethrough: Bool = false, inverse: Bool = false, hidden: Bool = false
    ) {
        self.fg = fg
        self.bg = bg
        self.underlineColor = underlineColor
        self.bold = bold
        self.dim = dim
        self.italic = italic
        self.underline = underline
        self.overline = overline
        self.strikethrough = strikethrough
        self.inverse = inverse
        self.hidden = hidden
    }

    public var isDefault: Bool { self == Self() }
}

/// All byte ranges refer to the decoded text after removal of control sequences.
public struct AnsiResolved: Sendable {
    public typealias Decoration = (start: Int, end: Int, color: Color?)
    public var spans: [RichSpan] = []
    public var strikes: [Decoration] = []
    public var overlines: [Decoration] = []
    public var doubleUnderlines: [Decoration] = []
    public init() {}

    public var isEmpty: Bool {
        spans.isEmpty && strikes.isEmpty && overlines.isEmpty && doubleUnderlines.isEmpty
    }
}

public struct AnsiPalette: Sendable, Hashable {
    public private(set) var colors: [Color]
    public var defaultFG: Color
    public var defaultBG: Color
    public var dimAlpha: Float
    public static let defaultBoldWeight: Float = 600
    public static let defaultDimAlpha: Float = 0.62

    public init(colors: [Color], defaultFG: Color, defaultBG: Color, dimAlpha: Float = defaultDimAlpha) {
        precondition(colors.count == 16, "An ANSI palette contains sixteen base colors")
        self.colors = colors
        self.defaultFG = defaultFG
        self.defaultBG = defaultBG
        self.dimAlpha = dimAlpha
    }

    public static func fromKit(_ kit: Kit) -> Self {
        let c = kit.c
        let bg = opaqueOver(c.bgBase, c.page)
        let textL = c.textBase.toOKLab()[0]
        let lightness = kit.dark ? min(0.84, max(0.64, textL - 0.14)) : min(0.54, max(0.40, textL + 0.28))
        let chroma: Float = kit.dark ? 0.13 : 0.14
        let floor = kit.textFloor()
        let surfaces = kit.textSurfaces()
        func readable(_ col: Color) -> Color {
            legibleOnAll(opaqueOver(col, bg), surfaces, min: floor)
        }
        func bright(_ col: Color) -> Color {
            let lab = col.toOKLab()
            let ch = sqrt(lab[1] * lab[1] + lab[2] * lab[2])
            let hue = atan2(lab[2], lab[1]) * 180 / Float.pi
            let l = kit.dark ? min(0.92, max(0.68, lab[0] + 0.08)) : min(0.52, max(0.30, lab[0] - 0.06))
            return readable(oklchMapped(l, min(0.24, ch * 1.18), hue))
        }

        let hues = [
            readable(c.danger.fg), readable(c.success.fg), readable(c.warning.fg), readable(c.info.fg),
            readable(oklch(lightness, chroma, 320)), readable(oklch(lightness, chroma, 195))
        ]
        let black = opaqueOver(kit.dark ? c.bgDeep : c.textStrong, bg)
        let white = opaqueOver(kit.dark ? c.textBase : c.layer03, bg)
        let brightWhite = kit.dark ? opaqueOver(c.textStrong, bg).mix(with: c.white, t: 0.35) : c.white
        var colors = [black]
        colors.append(contentsOf: hues)
        colors.append(white)
        colors.append(opaqueOver(c.textMuted, bg))
        colors.append(contentsOf: hues.map(bright))
        colors.append(brightWhite)
        return .init(colors: colors, defaultFG: kit.roleColor(.code), defaultBG: bg)
    }

    public static func neutral(dark: Bool) -> Self { fromKit(.neutral(dark: dark)) }
    public func withColor(_ index: UInt8, _ color: Color) -> Self {
        var next = self
        if index < 16 { next.colors[Int(index)] = color }
        return next
    }
    public func withColors(_ colors: [Color]) -> Self {
        guard colors.count == 16 else { return self }
        var next = self
        next.colors = colors
        return next
    }
    public func withDefaultFG(_ color: Color) -> Self { var next = self; next.defaultFG = color; return next }
    public func withDefaultBG(_ color: Color) -> Self { var next = self; next.defaultBG = color; return next }
    public func withDimAlpha(_ alpha: Float) -> Self {
        var next = self
        if alpha.isFinite { next.dimAlpha = min(1, max(0, alpha)) }
        return next
    }

    private static func rgb(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Color {
        .srgb(Float(r) / 255, Float(g) / 255, Float(b) / 255)
    }
    public func resolve(_ color: AnsiColor) -> Color {
        switch color {
        case let .indexed(index): resolveIndex(index)
        case let .rgb(r, g, b): Self.rgb(r, g, b)
        }
    }
    public func resolveIndex(_ index: UInt8) -> Color {
        if let (r, g, b) = Self.xtermRGB(index) { return Self.rgb(r, g, b) }
        return colors[Int(index)]
    }

    /// xterm's fixed 6 × 6 × 6 cube and 24-step grey ramp follow the sixteen
    /// theme-dependent colors.
    public static func xtermRGB(_ index: UInt8) -> (UInt8, UInt8, UInt8)? {
        guard index >= 16 else { return nil }
        if index >= 232 {
            let grey = 8 + (index - 232) * 10
            return (grey, grey, grey)
        }
        let channel: [UInt8] = [0, 95, 135, 175, 215, 255]
        let code = Int(index) - 16
        return (channel[code / 36], channel[(code / 6) % 6], channel[code % 6])
    }

    func append(_ run: AnsiRun, offset: Int, weight: Float, to out: inout AnsiResolved) {
        let style = run.style
        guard run.start < run.end, !style.isDefault else { return }
        let start = offset + run.start, end = offset + run.end
        let fg = style.fg.map(resolve), bg = style.bg.map(resolve)
        var ink = style.inverse ? (bg ?? defaultBG) : fg
        let fill = style.inverse ? (fg ?? defaultFG) : bg
        if style.dim {
            let factor = dimAlpha.isFinite ? min(1, max(0, dimAlpha)) : Self.defaultDimAlpha
            let base = ink ?? defaultFG
            ink = base.alpha(base.a * factor)
        }
        if style.hidden { ink = .transparent }
        let line = style.underlineColor.map(resolve) ?? ink
        if style.underline == .double { out.doubleUnderlines.append((start, end, line)) }
        if style.strikethrough { out.strikes.append((start, end, ink)) }
        if style.overline { out.overlines.append((start, end, ink)) }
        if ink != nil || fill != nil || style.bold || style.italic || style.underline == .single {
            var span = RichSpan(start..<end)
            span.color = ink
            span.background = fill
            if style.bold { span.weight = weight }
            if style.italic { span.italic = true }
            if style.underline == .single {
                span.underline = true
                span.underlineColor = line ?? defaultFG
            }
            out.spans.append(span)
        }
    }
}
#endif
