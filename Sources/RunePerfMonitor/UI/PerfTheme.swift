import Rune

public let cardCornerRadius: Float = 8

private func srgb24(_ rgb: UInt32, _ alpha: Float = 1) -> Color {
    Color.srgb(Float((rgb >> 16) & 255) / 255, Float((rgb >> 8) & 255) / 255, Float(rgb & 255) / 255, alpha)
}

/// Linear colors for the performance panel. Both ramps use the same stage
/// order so a slice and its legend always refer to the same color.
public struct PerfTheme: Hashable, Sendable {
    public var dark: Bool
    public var bgBase: Color
    public var surface1: Color
    public var surfaceHover: Color
    public var surfacePress: Color
    public var borderBase: Color
    public var borderWeak: Color
    public var textChrome: Color
    public var textMuted: Color
    public var textFaint: Color
    public var iconWeak: Color
    public var focusRing: Color
    public var ledNeutral: Color
    public var amber: Color
    public var chartOver: Color
    public var chartBudget: Color
    public var chartAlloc: Color
    public var barCalm: Color
    public var barCalmTop: Color
    public var vermilion: Color
    public var vermilionTop: Color
    public var p995: Color
    public var memLine: Color
    public var memHeap: Color
    public var memPeak: Color
    public var memRest: Color
    public var ringTrack: Color
    public var splitHeap: Color
    public var splitOther: Color
    public var ramGradTop: Float
    public var stages: [Color]

    var vermilionSoft: Color { vermilion.alpha(dark ? 0.14 : 0.12) }
    var stagePeak: Color { srgb24(dark ? 0xd6d6d6 : 0x242424) }
    var stageMid: Color { srgb24(dark ? 0x7d7d7d : 0x6e6e6e) }
    var stageLow: Color { srgb24(dark ? 0x555555 : 0x9a9a9a) }
    var hatchStroke: Color { (dark ? Color.white : Color.black).alpha(0.22) }
    var surface2: Color { srgb24(dark ? 0x262626 : 0xeaeaea) }
    var borderStrong: Color { dark ? Color.white.alpha(0.18) : Color.black.alpha(0.22) }

    public static let dark = Self(dark: true)
    public static let light = Self(dark: false)
    public static func forDark(_ dark: Bool) -> Self { dark ? .dark : .light }

    public init(dark: Bool = true) {
        self.dark = dark
        let ink = dark ? Color.white : .black
        bgBase = srgb24(dark ? 0x151515 : 0xffffff)
        surface1 = srgb24(dark ? 0x1c1c1c : 0xf5f5f5)
        surfaceHover = ink.alpha(dark ? 0.06 : 0.05)
        surfacePress = ink.alpha(dark ? 0.11 : 0.10)
        borderBase = ink.alpha(dark ? 0.095 : 0.105)
        borderWeak = ink.alpha(dark ? 0.06 : 0.065)
        textChrome = srgb24(dark ? 0xfafafa : 0x161616)
        textMuted = srgb24(dark ? 0x9e9e9e : 0x5c5c5c)
        textFaint = srgb24(dark ? 0x686868 : 0x8a8a8a)
        iconWeak = ink.alpha(0.45)
        focusRing = ink.alpha(dark ? 0.55 : 0.45)
        ledNeutral = srgb24(dark ? 0x7a7a7a : 0x808080)
        amber = srgb24(dark ? 0xf2cf76 : 0xb48414)
        chartOver = ink.alpha(0.025)
        chartBudget = ink.alpha(dark ? 0.18 : 0.22)
        chartAlloc = ink.alpha(dark ? 0.36 : 0.30)
        barCalm = srgb24(dark ? 0x7a7a7a : 0x707070)
        barCalmTop = srgb24(dark ? 0x9a9a9a : 0x4f4f4f)
        vermilion = srgb24(dark ? 0xf17471 : 0xb82d35)
        vermilionTop = srgb24(dark ? 0xf78e8b : 0xcc424a)
        p995 = srgb24(dark ? 0xe8e8e8 : 0x161616, 0.92)
        memLine = srgb24(dark ? 0xfafafa : 0x161616)
        memHeap = ink.alpha(dark ? 0.26 : 0.24)
        memPeak = ink.alpha(dark ? 0.24 : 0.22)
        memRest = ink.alpha(dark ? 0.52 : 0.46)
        ringTrack = ink.alpha(0.08)
        splitHeap = ink.alpha(dark ? 0.56 : 0.55)
        splitOther = ink.alpha(0.14)
        ramGradTop = dark ? 0.14 : 0.12
        let rgb: [UInt32] = dark
            ? [0x2f2f2f, 0x434343, 0x5a5a5a, 0x787878, 0xa4a4a4, 0xdcdcdc, 0x4e4e4e, 0x393939, 0x262626]
            : [0xdcdcdc, 0xc2c2c2, 0xa0a0a0, 0x767676, 0x4c4c4c, 0x242424, 0xb2b2b2, 0xcfcfcf, 0xe6e6e6]
        stages = rgb.map { srgb24($0) }
    }

    func stageColor(_ index: Int) -> Color {
        stages.indices.contains(index) ? stages[index] : textFaint
    }
}

enum PanelType {
    private static func font(_ size: Float, _ weight: Float, _ height: Float, _ spacing: Float,
                             numeric: Bool = true) -> TextStyle {
        let style = TextStyle(size: size, weight: weight, lineHeight: height, letterSpacing: spacing)
        return numeric ? style.features("'tnum' 1") : style
    }

    // All three section readouts share a baseline, including the pace cluster.
    static let headerLabel = font(12, 400, 16, -0.015, numeric: false)
    static let headerValue = font(12, 500, 16, -0.02)
    static let headerNote = font(12, 400, 16, -0.015)
    static let headerNoteMed = font(12, 500, 16, -0.015)
    static let chip = font(9.5, 500, 12, 0.04, numeric: false)
    static let kpiHero = font(15, 500, 18, -0.04)
    static let kpiTape = font(13, 500, 16, -0.03)
    static let kpiTapeV = font(12.5, 500, 14, -0.03)
    static let ringCenterLg = font(14, 500, 16, -0.04)
    static let ringCenterSm = font(12.5, 500, 14, -0.04)
    static let rowLabel = font(11, 400, 14, -0.02, numeric: false)
    static let rowLabelMed = font(11, 500, 14, -0.02, numeric: false)
    static let rowLabelNarrow = font(10.5, 400, 13, -0.015, numeric: false)
    static let rowLabelNarrowMed = font(10.5, 500, 13, -0.015, numeric: false)
    static let rowValueNarrow = font(10.5, 500, 13, -0.02)
    static let meta = font(11, 400, 14, -0.015)
    static let metaMed = font(11, 500, 14, -0.015)
    static let micro = font(10.5, 400, 13, -0.01)
    static let microMed = font(10.5, 500, 13, -0.01)
    static let axis = font(9.5, 400, 11, -0.01)
    static let tiny = font(9, 400, 10.5, -0.01)
    static let tinyMed = font(9, 500, 11, -0.01)
    static let memTapeV = font(10, 500, 12, -0.02)
}
