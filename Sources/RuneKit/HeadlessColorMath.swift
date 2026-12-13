import Foundation
import Rune

public let COLOR_STEP: Float = 0.01

public func clampUnit(_ value: Float) -> Float { value.isNaN ? 0 : min(1, max(0, value)) }
public func clampHue(_ value: Float) -> Float { value.isNaN ? 0 : min(360, max(0, value)) }
public func snapUnit(_ value: Float) -> Float { clampUnit((value / COLOR_STEP).rounded() * COLOR_STEP) }
public func percentU8(_ value: Float) -> UInt8 { UInt8((clampUnit(value) * 100).rounded()) }
public func hueDegrees(_ hue: Float) -> UInt16 { UInt16(clampHue(hue).rounded()) }
public func clampChannelU8(_ value: Double) -> UInt8 { value.isFinite ? UInt8(min(255, max(0, value.rounded()))) : 0 }

/// Two 12-bit fractions fit exactly in the 24-bit significand of Drag.data.
public func packSV(_ s: Float, _ v: Float) -> Float {
    (clampUnit(s) * 4095).rounded() * 4096 + (clampUnit(v) * 4095).rounded()
}

public func unpackSV(_ data: Float) -> (s: Float, v: Float) {
    let bits = UInt32(min(Double(UInt32.max), max(0, Double(data))))
    return (Float(bits / 4096) / 4095, Float(bits % 4096) / 4095)
}

public extension Hsv {
    func withAlpha(_ alpha: Float) -> Hsva { Hsva.fromHsv(self, alpha) }
}

/// Hue in degrees, saturation, brightness and alpha. Like Hsv, conversion to
/// Color accounts for the difference between sRGB and linear light.
public struct Hsva: Sendable, Hashable {
    public var h: Float
    public var s: Float
    public var v: Float
    public var a: Float

    public init(h: Float = 0, s: Float = 0, v: Float = 0, a: Float = 1) {
        self = Self.fromHsv(Hsv(h, s, v), a)
    }

    public init(_ h: Float, _ s: Float, _ v: Float, _ a: Float) {
        self.init(h: h, s: s, v: v, a: a)
    }

    public init(_ color: Hsv, alpha: Float = 1) {
        h = clampHue(color.h)
        s = clampUnit(color.s)
        v = clampUnit(color.v)
        a = clampUnit(alpha)
    }

    public static func fromHsv(_ color: Hsv, _ alpha: Float) -> Self { Self(color, alpha: alpha) }
    public func hsv() -> Hsv { Hsv(rawH: h, s: s, v: v) }

    public static func fromSRGBA(_ color: (Float, Float, Float, Float)) -> Self {
        Self(Hsv.fromSRGB((color.0, color.1, color.2)), alpha: color.3)
    }
    public static func fromSRGBA(_ color: [Float]) -> Self {
        guard color.count == 4 else { return Self() }
        return fromSRGBA((color[0], color[1], color[2], color[3]))
    }
    public func toSRGBA() -> (Float, Float, Float, Float) {
        let (r, g, b) = hsv().toSRGB()
        return (r, g, b, clampUnit(a))
    }
    public static func fromSRGBA8(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8) -> Self {
        Self(Hsv.fromSRGB8(r, g, b), alpha: Float(a) / 255)
    }
    public static func fromSRGBA8(_ color: (UInt8, UInt8, UInt8, UInt8)) -> Self {
        fromSRGBA8(color.0, color.1, color.2, color.3)
    }
    public static func fromSRGBA8(_ color: [UInt8]) -> Self {
        guard color.count == 4 else { return Self() }
        return fromSRGBA8(color[0], color[1], color[2], color[3])
    }
    public func toSRGBA8() -> (UInt8, UInt8, UInt8, UInt8) {
        let (r, g, b) = hsv().toSRGB8()
        return (r, g, b, UInt8((clampUnit(a) * 255).rounded()))
    }
    public static func fromHex(_ code: String) -> Self? {
        var digits = code.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        if digits.first == "#" { digits = digits.dropFirst() }
        guard digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        let alpha: UInt8
        switch digits.utf8.count {
        case 3, 6: alpha = 255
        case 4:
            guard let nibble = UInt8(digits.suffix(1), radix: 16) else { return nil }
            alpha = nibble * 17
            digits = digits.dropLast()
        case 8:
            guard let byte = UInt8(digits.suffix(2), radix: 16) else { return nil }
            alpha = byte
            digits = digits.dropLast(2)
        default: return nil
        }
        guard let hsv = Hsv.fromHex(String(digits)) else { return nil }
        return Self(hsv, alpha: Float(alpha) / 255)
    }
    public func hex() -> String {
        let (r, g, b, a) = toSRGBA8()
        return String(format: "#%02x%02x%02x%02x", r, g, b, a)
    }
    public func hexRGB() -> String { hsv().hex() }
    public static func fromColor(_ color: Color) -> Self { Self(Hsv.fromColor(color), alpha: color.a) }
    public func toColor() -> Color {
        let color = hsv().toColor()
        return Color(r: color.r, g: color.g, b: color.b, a: clampUnit(a))
    }
    public func keepHue(from other: Self) -> Self { Self(hsv().keepHue(from: other.hsv()), alpha: a) }
}

public enum ColorFormat: Sendable, Hashable {
    case hex, rgb
    public init() { self = .hex }
    public func toggle() -> Self { self == .hex ? .rgb : .hex }
}

public enum ColorPickerLabel: Sendable, Hashable {
    case square, squareValue(saturation: UInt8, brightness: UInt8)
    case hue, hueValue(degrees: UInt16)
    case alpha, alphaValue(alpha: UInt8)
    case hex, hexPlaceholder, format(ColorFormat), switchFormat(ColorFormat)
    case red, green, blue, redShort, greenShort, blueShort
    case eyedropper, eyedropperHelp, swatches
}

public typealias ColorLabelsFn = (ColorPickerLabel) -> String?

public func defaultLabel(_ label: ColorPickerLabel) -> String {
    switch label {
    case .square: return "Saturation and brightness"
    case .squareValue(let saturation, let brightness): return "Saturation \(saturation)%, brightness \(brightness)%"
    case .hue: return "Hue"
    case .hueValue(let degrees): return "\(degrees)°"
    case .alpha: return "Alpha"
    case .alphaValue(let alpha): return "\(alpha)%"
    case .hex, .format(.hex): return "Hex"
    case .hexPlaceholder: return "#rrggbb"
    case .format(.rgb): return "RGB"
    case .switchFormat(.hex): return "Switch to Hex"
    case .switchFormat(.rgb): return "Switch to RGB"
    case .red: return "Red"
    case .green: return "Green"
    case .blue: return "Blue"
    case .redShort: return "R"
    case .greenShort: return "G"
    case .blueShort: return "B"
    case .eyedropper: return "Eyedropper"
    case .eyedropperHelp: return "Pick a color"
    case .swatches: return "Suggested colors"
    }
}

public func resolveLabel(_ namer: ColorLabelsFn?, _ label: ColorPickerLabel) -> String {
    namer?(label).flatMap(kitNonblank) ?? defaultLabel(label)
}

public enum HexDraft: Sendable, Hashable {
    case synced, editing
    public init() { self = .synced }
}
public enum HexEvent: Sendable, Hashable { case edited, commitAsked(force: Bool), settled }
public enum HexEffect: Sendable, Hashable { case commit }

@discardableResult
public func stepHex(_ state: inout HexDraft, _ event: HexEvent) -> Effects<HexEffect> {
    switch event {
    case .edited: state = .editing
    case .settled: state = .synced
    case .commitAsked(let force):
        if force || state == .editing { return .one(.commit) }
    }
    return .none
}

public func syncHex(_ edit: inout TextEdit, _ hsv: Hsv) {
    if Hsv.fromHex(edit.text)?.hex() != hsv.hex() { edit.replaceText(hsv.hex()) }
}

public enum ColorOutcome: Sendable, Hashable { case live, commit, cancel }

public func planeAt(_ drag: Drag, _ base: Hsv) -> Hsv {
    Hsv(rawH: base.h, s: drag.size.x > 0 ? clampUnit(drag.local.x / drag.size.x) : 0,
        v: drag.size.y > 0 ? 1 - clampUnit(drag.local.y / drag.size.y) : 0)
}

public func stepPlaneDrag(_ drag: inout Drag, _ base: Hsv) -> (Hsv, ColorOutcome) {
    switch drag.phase {
    case .down:
        drag.data = packSV(base.s, base.v)
        return (planeAt(drag, base), .live)
    case .move: return (planeAt(drag, base), .live)
    case .up where drag.isCancelled:
        let (s, v) = unpackSV(drag.data)
        return (Hsv(rawH: base.h, s: s, v: v), .cancel)
    case .up: return (planeAt(drag, base), .commit)
    }
}

public func stepPlaneKey(_ event: KeyEvent, _ current: Hsv) -> Hsv? {
    guard !event.mods.cmd, !event.mods.ctrl, !event.mods.alt else { return nil }
    let step = event.mods.shift ? COLOR_STEP * 10 : COLOR_STEP
    var s = current.s, v = current.v
    switch event.key {
    case .arrowLeft: s -= step
    case .arrowRight: s += step
    case .arrowUp: v += step
    case .arrowDown: v -= step
    case .pageUp: v += COLOR_STEP * 10
    case .pageDown: v -= COLOR_STEP * 10
    default: return nil
    }
    return Hsv(rawH: current.h, s: snapUnit(s), v: snapUnit(v))
}

public func stepPlaneSaturation(_ current: Hsv, _ delta: Int) -> Hsv {
    Hsv(rawH: current.h, s: snapUnit(current.s + Float(delta) * COLOR_STEP), v: current.v)
}
public func planeSaturationLimit(_ current: Hsv, _ maximum: Bool) -> Hsv {
    Hsv(rawH: current.h, s: maximum ? 1 : 0, v: current.v)
}
public func planeSaturationPercent(_ current: Hsv, _ percent: Double) -> Hsv {
    Hsv(rawH: current.h, s: Float(percent) / 100, v: current.v)
}

public func hueAt(_ drag: Drag, _ base: Hsv) -> Hsv {
    let hue = drag.size.x > 0 ? clampUnit(drag.local.x / drag.size.x) * 360 : 0
    return Hsv(rawH: hue, s: base.s, v: base.v)
}
public func stepHueDrag(_ drag: inout Drag, _ base: Hsv) -> (Hsv, ColorOutcome) {
    switch drag.phase {
    case .down:
        drag.data = base.h
        return (hueAt(drag, base), .live)
    case .move: return (hueAt(drag, base), .live)
    case .up where drag.isCancelled: return (Hsv(rawH: drag.data, s: base.s, v: base.v), .cancel)
    case .up: return (hueAt(drag, base), .commit)
    }
}
public func stepHue(_ current: Hsv, _ delta: Int) -> Hsv {
    Hsv(rawH: current.h.rounded() + Float(delta), s: current.s, v: current.v)
}
public func hueLimit(_ current: Hsv, _ maximum: Bool) -> Hsv {
    Hsv(rawH: maximum ? 360 : 0, s: current.s, v: current.v)
}
public func hueSet(_ current: Hsv, _ degrees: Double) -> Hsv {
    Hsv(rawH: Float(degrees), s: current.s, v: current.v)
}

public func alphaAt(_ drag: Drag) -> Float { drag.size.x > 0 ? clampUnit(drag.local.x / drag.size.x) : 0 }
public func stepAlphaDrag(_ drag: inout Drag, _ base: Float) -> (Float, ColorOutcome) {
    switch drag.phase {
    case .down:
        drag.data = clampUnit(base)
        return (alphaAt(drag), .live)
    case .move: return (alphaAt(drag), .live)
    case .up where drag.isCancelled: return (clampUnit(drag.data), .cancel)
    case .up: return (alphaAt(drag), .commit)
    }
}
public func stepAlphaKey(_ event: KeyEvent, _ current: Float) -> Float? {
    guard !event.mods.cmd, !event.mods.ctrl, !event.mods.alt else { return nil }
    let step = event.mods.shift ? COLOR_STEP * 10 : COLOR_STEP
    switch event.key {
    case .arrowLeft, .arrowDown: return snapUnit(current - step)
    case .arrowRight, .arrowUp: return snapUnit(current + step)
    case .pageUp: return snapUnit(current + COLOR_STEP * 10)
    case .pageDown: return snapUnit(current - COLOR_STEP * 10)
    case .home: return 0
    case .end: return 1
    default: return nil
    }
}
public func stepAlpha(_ current: Float, _ delta: Int) -> Float { snapUnit(current + Float(delta) * COLOR_STEP) }
public func alphaLimit(_ maximum: Bool) -> Float { maximum ? 1 : 0 }
public func alphaPercent(_ percent: Double) -> Float { clampUnit(Float(percent) / 100) }
