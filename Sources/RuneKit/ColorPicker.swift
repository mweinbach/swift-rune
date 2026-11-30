import Foundation
import Rune
import RuneMotion

// MARK: - Hsv (`controls/color_picker/hsv.rs`)

private func hsvUnit(_ x: Float) -> Float {
    x.isNaN ? 0.0 : x.clamped(to: 0.0...1.0)
}

private func hsvClampHue(_ h: Float) -> Float {
    h.isNaN ? 0.0 : h.clamped(to: 0.0...360.0)
}

private func remEuclid(_ a: Double, _ b: Double) -> Double {
    let r = a.truncatingRemainder(dividingBy: b)
    return r < 0 ? r + b : r
}

private func remEuclidFloat(_ a: Float, _ b: Float) -> Float {
    let r = a.truncatingRemainder(dividingBy: b)
    return r < 0 ? r + b : r
}

/// A color as hue (`0.0...360.0` degrees), saturation (`0.0...1.0`), and value (`0.0...1.0`)
/// of its sRGB-encoded channels, with exact `#rrggbb` round-trips (`rune_kit::Hsv`).
public struct Hsv: Sendable, Equatable, Hashable {
    /// Hue in degrees: `0.0` red, `120.0` green, `240.0` blue, `360.0` red again.
    public var h: Float
    /// Saturation, `0.0` (gray) to `1.0` (the pure hue).
    public var s: Float
    /// Value (brightness), `0.0` (black) to `1.0`.
    public var v: Float

    /// `h` wraps into `0.0..<360.0`; `s` and `v` clamp to `0.0...1.0`. NaN becomes `0.0`.
    public init(h: Float = 0.0, s: Float = 0.0, v: Float = 0.0) {
        self.h = h.isFinite ? remEuclidFloat(h, 360.0) : 0.0
        self.s = hsvUnit(s)
        self.v = hsvUnit(v)
    }

    public init(_ h: Float, _ s: Float, _ v: Float) {
        self.init(h: h, s: s, v: v)
    }

    /// Raw initializer preserving `h == 360.0` for picker drag boundaries (matching Rust struct literal `Hsv { h, s, v }`).
    internal init(rawH: Float, s: Float, v: Float) {
        self.h = hsvClampHue(rawH)
        self.s = hsvUnit(s)
        self.v = hsvUnit(v)
    }

    /// From sRGB-encoded channels in `0.0...1.0`. Gray gets hue `0.0`, black gets saturation `0.0`.
    public static func fromSRGB(_ rgb: (Float, Float, Float)) -> Hsv {
        let r = Double(hsvUnit(rgb.0))
        let g = Double(hsvUnit(rgb.1))
        let b = Double(hsvUnit(rgb.2))
        let maxC = Swift.max(r, Swift.max(g, b))
        let minC = Swift.min(r, Swift.min(g, b))
        let d = maxC - minC
        let s = maxC > 0.0 ? d / maxC : 0.0
        let h: Double
        if d <= 0.0 {
            h = 0.0
        } else if maxC == r {
            h = 60.0 * remEuclid((g - b) / d, 6.0)
        } else if maxC == g {
            h = 60.0 * ((b - r) / d + 2.0)
        } else {
            h = 60.0 * ((r - g) / d + 4.0)
        }
        return Hsv(rawH: Float(h), s: Float(s), v: Float(maxC))
    }

    public static func fromSRGB(_ rgb: [Float]) -> Hsv {
        let r = rgb.count > 0 ? rgb[0] : 0.0
        let g = rgb.count > 1 ? rgb[1] : 0.0
        let b = rgb.count > 2 ? rgb[2] : 0.0
        return fromSRGB((r, g, b))
    }

    /// The sRGB-encoded channels in `0.0...1.0`.
    public func toSRGB() -> (Float, Float, Float) {
        let hSec = h.isFinite ? remEuclid(Double(h), 360.0) / 60.0 : 0.0
        let s64 = Double(hsvUnit(s))
        let v64 = Double(hsvUnit(v))
        let c = v64 * s64
        let x = c * (1.0 - abs(remEuclid(hSec, 2.0) - 1.0))
        let m = v64 - c
        let (r, g, b): (Double, Double, Double)
        switch UInt32(hSec) {
        case 0: (r, g, b) = (c, x, 0.0)
        case 1: (r, g, b) = (x, c, 0.0)
        case 2: (r, g, b) = (0.0, c, x)
        case 3: (r, g, b) = (0.0, x, c)
        case 4: (r, g, b) = (x, 0.0, c)
        default: (r, g, b) = (c, 0.0, x)
        }
        return (
            Float((r + m).clamped(to: 0.0...1.0)),
            Float((g + m).clamped(to: 0.0...1.0)),
            Float((b + m).clamped(to: 0.0...1.0))
        )
    }

    /// From 8-bit sRGB channels.
    public static func fromSRGB8(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Hsv {
        fromSRGB((Float(r) / 255.0, Float(g) / 255.0, Float(b) / 255.0))
    }

    public static func fromSRGB8(_ rgb: (UInt8, UInt8, UInt8)) -> Hsv {
        fromSRGB8(rgb.0, rgb.1, rgb.2)
    }

    /// Nearest 8-bit sRGB channels. Exact for an `Hsv` made by `fromSRGB8`.
    public func toSRGB8() -> (UInt8, UInt8, UInt8) {
        let (r, g, b) = toSRGB()
        return (
            UInt8((r * 255.0).rounded().clamped(to: 0.0...255.0)),
            UInt8((g * 255.0).rounded().clamped(to: 0.0...255.0)),
            UInt8((b * 255.0).rounded().clamped(to: 0.0...255.0))
        )
    }

    /// Parses `#rgb` or `#rrggbb` (`#` optional, case-insensitive, surrounding whitespace ignored).
    /// Returns `nil` for anything else (including alpha pairs).
    public static func fromHex(_ code: String) -> Hsv? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        let bytes = Array(stripped.utf8)
        guard bytes.count == 3 || bytes.count == 6 else { return nil }
        func hexVal(_ b: UInt8) -> UInt8? {
            switch b {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): return b - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): return b - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): return b - UInt8(ascii: "A") + 10
            default: return nil
            }
        }
        if bytes.count == 3 {
            guard let d0 = hexVal(bytes[0]), let d1 = hexVal(bytes[1]), let d2 = hexVal(bytes[2]) else {
                return nil
            }
            return fromSRGB8(d0 * 17, d1 * 17, d2 * 17)
        }
        guard let a0 = hexVal(bytes[0]), let a1 = hexVal(bytes[1]),
              let b0 = hexVal(bytes[2]), let b1 = hexVal(bytes[3]),
              let c0 = hexVal(bytes[4]), let c1 = hexVal(bytes[5]) else {
            return nil
        }
        return fromSRGB8((a0 << 4) | a1, (b0 << 4) | b1, (c0 << 4) | c1)
    }

    /// Lowercase `#rrggbb` code.
    public func hex() -> String {
        let (r, g, b) = toSRGB8()
        return String(format: "#%02x%02x%02x", r, g, b)
    }

    /// From a linear `Color`; alpha is dropped.
    public static func fromColor(_ c: Color) -> Hsv {
        fromSRGB((
            MotionColor.srgbEncode(hsvUnit(c.r)),
            MotionColor.srgbEncode(hsvUnit(c.g)),
            MotionColor.srgbEncode(hsvUnit(c.b))
        ))
    }

    /// Opaque linear `Color`.
    public func toColor() -> Color {
        let (r, g, b) = toSRGB()
        return Color(
            r: MotionColor.srgbDecode(r),
            g: MotionColor.srgbDecode(g),
            b: MotionColor.srgbDecode(b),
            a: 1.0
        )
    }

    /// Preserves `from`'s hue when `self` is gray or black, and `from`'s saturation when black.
    public func keepHue(from: Hsv) -> Hsv {
        var out = self
        if s <= 0.0 || v <= 0.0 {
            out.h = from.h
        }
        if v <= 0.0 {
            out.s = from.s
        }
        return out
    }
}

// MARK: - Drag Scratch Store (WASI-safe execution-local)

private struct ColorPickerDragKey: Hashable {
    let runtimeId: UInt64
    let path: String
}

private final class ColorPickerDragStore {
    var squareStarts: [ColorPickerDragKey: (Float, Float)] = [:]
    var hueStarts: [ColorPickerDragKey: Float] = [:]
}

private func colorPickerDragStore() -> ColorPickerDragStore {
    runeExecutionLocal(forKey: "RuneKit.ColorPickerDragStore") { ColorPickerDragStore() }
}

private final class PickerBox<T> {
    var value: T
    init(_ value: T) {
        self.value = value
    }
}

// MARK: - ColorPicker (`rune_kit::ColorPicker`)

private let pickerStep: Float = 0.01
private let pickerStripH: Float = 12.0
private let pickerThumb: Float = 14.0
private let pickerSwatch: Float = 20.0
private let pickerRowH: Float = 28.0

private func pickerPct(_ x: Float) -> Int {
    Int((x * 100.0).rounded())
}

private func pickerSnap(_ x: Float) -> Float {
    hsvUnit((x / pickerStep).rounded() * pickerStep)
}

/// Saturation/brightness square, hue strip, optional hex field, suggested swatches,
/// and optional eyedropper toggle working in `Hsv` (`controls/color_picker/mod.rs`).
public struct ColorPicker<State> {
    public var key: String?
    public var hsv: Hsv
    public var labelText: String?
    public var widthValue: Float = 240.0
    public var heightValue: Float = 150.0
    public var swatchesList: [Hsv] = []
    public var isDisabled: Bool = false
    public var onChangeHandler: ((inout State, Hsv, inout Tx) -> Void)?
    public var hexEditKeyPath: WritableKeyPath<State, TextEdit>?
    public var eyedropperConfig: (active: Bool, onPress: (inout State, inout Tx) -> Void)?

    /// A picker showing `hsv`, 240pt wide with a 150pt square.
    public init(_ hsv: Hsv) {
        self.hsv = hsv
    }

    public func key(_ k: String) -> ColorPicker<State> {
        var copy = self; copy.key = k; return copy
    }

    /// Visible label over the picker and accessible name of its group.
    public func label(_ label: String) -> ColorPicker<State> {
        var copy = self; copy.labelText = label; return copy
    }

    /// Picker width and square height in points (at least 48 each).
    public func size(width: Float, height: Float) -> ColorPicker<State> {
        var copy = self
        copy.widthValue = width.isFinite ? max(width, 48.0) : 240.0
        copy.heightValue = height.isFinite ? max(height, 48.0) : 150.0
        return copy
    }

    public func size(_ width: Float, _ height: Float) -> ColorPicker<State> {
        size(width: width, height: height)
    }

    /// Suggested colors drawn as a swatch radio group under the hex field.
    public func swatches(_ swatches: [Hsv]) -> ColorPicker<State> {
        var copy = self; copy.swatchesList = swatches; return copy
    }

    /// Dims the picker and strips its handlers.
    public func disabled(_ d: Bool = true) -> ColorPicker<State> {
        var copy = self; copy.isDisabled = d; return copy
    }

    /// Called whenever the user changes the color from square, hue strip, hex field, or swatch.
    public func onChange(_ f: @escaping (inout State, Hsv, inout Tx) -> Void) -> ColorPicker<State> {
        var copy = self; copy.onChangeHandler = f; return copy
    }

    public func onChange(_ f: @escaping (inout State, Hsv) -> Void) -> ColorPicker<State> {
        onChange { s, hsv, _ in f(&s, hsv) }
    }

    /// Hex code field editing `editKeyPath`.
    public func hexField(_ editKeyPath: WritableKeyPath<State, TextEdit>) -> ColorPicker<State> {
        var copy = self; copy.hexEditKeyPath = editKeyPath; return copy
    }

    /// Eyedropper toggle button beside the hex field, shown pressed while `active`.
    public func eyedropper(active: Bool, _ f: @escaping (inout State, inout Tx) -> Void) -> ColorPicker<State> {
        var copy = self; copy.eyedropperConfig = (active, f); return copy
    }

    public func eyedropper(active: Bool, _ f: @escaping (inout State) -> Void) -> ColorPicker<State> {
        eyedropper(active: active) { s, _ in f(&s) }
    }

    /// Writes `hsv`'s `#rrggbb` code into `edit`, unless it already holds a hex code for that color.
    public static func syncHex(_ edit: inout TextEdit, _ hsv: Hsv) {
        if Hsv.fromHex(edit.text)?.hex() != hsv.hex() {
            edit.replaceText(hsv.hex())
        }
    }

    /// Builds the picker with the kit's tokens.
    public func build(_ k: Kit, cx: Cx<State>? = nil) -> El<State> {
        let c = k.c
        let w = widthValue
        let h = heightValue
        let hsv = Hsv(rawH: hsvClampHue(self.hsv.h), s: hsvUnit(self.hsv.s), v: hsvUnit(self.hsv.v))
        let hasLive = !isDisabled && (onChangeHandler != nil || hexEditKeyPath != nil)

        let liveHsv = PickerBox<Hsv>(hsv)
        let onChangeCb = onChangeHandler
        let hexKp = hexEditKeyPath

        let emit: (inout State, Hsv, inout Tx) -> Void = { s, next, tx in
            liveHsv.value = next
            if let hexKp {
                ColorPicker.syncHex(&s[keyPath: hexKp], next)
            }
            onChangeCb?(&s, next, &tx)
        }

        func makeThumb(key: String, x: Float, y: Float, fill: Color) -> El<State> {
            el()
                .key(key)
                .size(pickerThumb, pickerThumb)
                .absolute(x: x - pickerThumb * 0.5, y: y - pickerThumb * 0.5)
                .rounded(pickerThumb * 0.5)
                .bg(fill)
                .border(2.0, .white)
                .shadow(Shadow(x: 0, y: 0, blur: 2.0, spread: 0, color: Color.black.alpha(0.45), inset: false))
                .a11yHidden()
        }

        func makeLayer(key: String) -> El<State> {
            el().key(key).size(w, h).absolute(x: 0.0, y: 0.0).rounded(k.radius.sm).a11yHidden()
        }

        let pure = Hsv(rawH: hsv.h, s: 1.0, v: 1.0).toColor()
        var square: El<State> = el()
            .key("square")
            .role(.slider)
            .label("Saturation and brightness")
            .rangeValue(Double(pickerPct(hsv.s)), min: 0.0, max: 100.0)
            .rangeStep(1.0)
            .a11yValue("Saturation \(pickerPct(hsv.s))%, brightness \(pickerPct(hsv.v))%")
            .size(w, h)
            .rounded(k.radius.sm)
            .bg(pure)
            .child(
                makeLayer(key: "whites").linearGradient(
                    angle: .pi * 0.5,
                    stops: [
                        GradientStop(color: .white, offset: 0.0),
                        GradientStop(color: Color.white.alpha(0.0), offset: 1.0),
                    ]
                )
            )
            .child(makeLayer(key: "blacks").gradient(Color.black.alpha(0.0), .black))
            .child(makeThumb(key: "square-thumb", x: hsv.s * w, y: (1.0 - hsv.v) * h, fill: hsv.toColor()))
        square = k.focusRing(square, 2.0, 2.0)

        let hueStops: [GradientStop] = (0...6).map { i in
            GradientStop(
                color: Hsv(rawH: Float(i) * 60.0, s: 1.0, v: 1.0).toColor(),
                offset: Float(i) / 6.0
            )
        }
        var hue: El<State> = el()
            .key("hue")
            .role(.slider)
            .label("Hue")
            .rangeValue(Double(hsv.h.rounded()), min: 0.0, max: 360.0)
            .rangeStep(1.0)
            .a11yValue("\(Int(hsv.h.rounded()))°")
            .size(w, pickerStripH)
            .rounded(pickerStripH * 0.5)
            .linearGradient(angle: .pi * 0.5, stops: hueStops)
            .child(makeThumb(key: "hue-thumb", x: (hsv.h / 360.0) * w, y: pickerStripH * 0.5, fill: pure))
        hue = k.focusRing(hue, 2.0, 2.0)

        if hasLive {
            let squarePathBox = PickerBox<String>("square")
            func squareAt(_ d: Drag, base: Hsv) -> Hsv {
                let sVal: Float = d.size.x > 0.0 ? hsvUnit(d.local.x / d.size.x) : 0.0
                let vVal: Float = d.size.y > 0.0 ? (1.0 - hsvUnit(d.local.y / d.size.y)) : 0.0
                return Hsv(rawH: base.h, s: sVal, v: vVal)
            }
            square = square
                .focusable(true)
                .disabled(false)
                .bindPath { path, _ in squarePathBox.value = path }
                .onDrag { s, d, tx in
                    let base = liveHsv.value
                    let dragKey = ColorPickerDragKey(runtimeId: currentRuntimeId() ?? 0, path: squarePathBox.value)
                    let store = colorPickerDragStore()
                    switch d.phase {
                    case .down:
                        store.squareStarts[dragKey] = (base.s, base.v)
                        emit(&s, squareAt(d, base: base), &tx)
                    case .move:
                        tx.instant()
                        emit(&s, squareAt(d, base: base), &tx)
                    case .up:
                        let saved = store.squareStarts.removeValue(forKey: dragKey)
                        if d.isCancelled, let (sat, val) = saved {
                            emit(&s, Hsv(rawH: base.h, s: sat, v: val), &tx)
                        } else {
                            emit(&s, squareAt(d, base: base), &tx)
                        }
                    }
                }
                .onKey { s, ev, tx in
                    if ev.mods.cmd || ev.mods.ctrl || ev.mods.alt {
                        return false
                    }
                    let step = ev.mods.shift ? (pickerStep * 10.0) : pickerStep
                    let (ds, dv): (Float, Float)
                    switch ev.key {
                    case .arrowLeft: (ds, dv) = (-step, 0.0)
                    case .arrowRight: (ds, dv) = (step, 0.0)
                    case .arrowUp: (ds, dv) = (0.0, step)
                    case .arrowDown: (ds, dv) = (0.0, -step)
                    case .pageUp: (ds, dv) = (0.0, pickerStep * 10.0)
                    case .pageDown: (ds, dv) = (0.0, -pickerStep * 10.0)
                    default: return false
                    }
                    let cur = liveHsv.value
                    emit(&s, Hsv(rawH: cur.h, s: pickerSnap(cur.s + ds), v: pickerSnap(cur.v + dv)), &tx)
                    return true
                }
                .onStep { s, delta, tx in
                    let cur = liveHsv.value
                    emit(&s, Hsv(rawH: cur.h, s: pickerSnap(cur.s + Float(delta) * pickerStep), v: cur.v), &tx)
                }
                .onStepLimit { s, toMax, tx in
                    let cur = liveHsv.value
                    emit(&s, Hsv(rawH: cur.h, s: toMax ? 1.0 : 0.0, v: cur.v), &tx)
                }
                .onSetValue { s, target, tx in
                    let cur = liveHsv.value
                    emit(&s, Hsv(rawH: cur.h, s: hsvUnit(Float(target) / 100.0), v: cur.v), &tx)
                }

            let huePathBox = PickerBox<String>("hue")
            func hueAt(_ d: Drag, base: Hsv) -> Hsv {
                let hVal: Float = d.size.x > 0.0 ? (hsvUnit(d.local.x / d.size.x) * 360.0) : 0.0
                return Hsv(rawH: hVal, s: base.s, v: base.v)
            }
            hue = hue
                .focusable(true)
                .disabled(false)
                .bindPath { path, _ in huePathBox.value = path }
                .onDrag { s, d, tx in
                    let base = liveHsv.value
                    let dragKey = ColorPickerDragKey(runtimeId: currentRuntimeId() ?? 0, path: huePathBox.value)
                    let store = colorPickerDragStore()
                    switch d.phase {
                    case .down:
                        store.hueStarts[dragKey] = base.h
                        emit(&s, hueAt(d, base: base), &tx)
                    case .move:
                        tx.instant()
                        emit(&s, hueAt(d, base: base), &tx)
                    case .up:
                        let saved = store.hueStarts.removeValue(forKey: dragKey)
                        if d.isCancelled, let savedH = saved {
                            emit(&s, Hsv(rawH: savedH, s: base.s, v: base.v), &tx)
                        } else {
                            emit(&s, hueAt(d, base: base), &tx)
                        }
                    }
                }
                .onStep { s, delta, tx in
                    let cur = liveHsv.value
                    emit(&s, Hsv(rawH: hsvClampHue(cur.h.rounded() + Float(delta)), s: cur.s, v: cur.v), &tx)
                }
                .onStepLimit { s, toMax, tx in
                    let cur = liveHsv.value
                    emit(&s, Hsv(rawH: toMax ? 360.0 : 0.0, s: cur.s, v: cur.v), &tx)
                }
                .onSetValue { s, target, tx in
                    let cur = liveHsv.value
                    emit(&s, Hsv(rawH: hsvClampHue(Float(target)), s: cur.s, v: cur.v), &tx)
                }
        } else {
            square = square.focusable(!isDisabled).disabled(isDisabled)
            hue = hue.focusable(!isDisabled).disabled(isDisabled)
        }

        var root: El<State> = col().role(.group).gap(10.0).w(w).itemsStart()
        if let key {
            root = root.key(key)
        }
        if let labelText {
            var labelStyle = k.ty.small
            labelStyle.lineHeight = 16.0
            root = root.label(labelText).child(
                text(labelText)
                    .key("label")
                    .font(labelStyle)
                    .color(isDisabled ? c.textMuted : c.textBase)
                    .a11yHidden()
            )
        }
        root = root
            .child(square)
            .child(el().key("hue-pad").w(w).py((pickerThumb - pickerStripH) * 0.5).child(hue))

        if hexEditKeyPath != nil || eyedropperConfig != nil {
            var tools: El<State> = row().key("tools").w(w).h(pickerRowH).gap(8.0).centerY().child(
                el()
                    .key("preview")
                    .size(pickerRowH, pickerRowH)
                    .rounded(k.radius.sm)
                    .bg(hsv.toColor())
                    .border(1.0, c.borderWeak)
                    .a11yHidden()
            )
            let buttonW: Float = eyedropperConfig != nil ? (pickerRowH + 8.0) : 0.0
            if let hexKp = hexEditKeyPath {
                var field = TextInput<State>(key: "hex", hexKp)
                    .label("Hex")
                    .placeholder("#rrggbb")
                    .height(pickerRowH)
                    .width(max(w - pickerRowH - 8.0 - buttonW, 48.0))
                    .disabled(isDisabled)
                if hasLive {
                    field = field
                        .onChange { s, _, tx in
                            guard let parsed = Hsv.fromHex(s[keyPath: hexKp].text) else { return }
                            let next = parsed.keepHue(from: hsv)
                            if next.hex() != hsv.hex() {
                                onChangeCb?(&s, next, &tx)
                            }
                        }
                        .onSubmit { s, _, tx in
                            if let parsed = Hsv.fromHex(s[keyPath: hexKp].text) {
                                let next = parsed.keepHue(from: hsv)
                                s[keyPath: hexKp].replaceText(next.hex())
                                if next.hex() != hsv.hex() {
                                    onChangeCb?(&s, next, &tx)
                                }
                            } else {
                                s[keyPath: hexKp].replaceText(hsv.hex())
                            }
                        }
                }
                tools = tools.child(field.build(k, cx: cx))
            }
            if let (active, onPress) = eyedropperConfig {
                var btn = IconButton<State>(key: "eyedropper", svg: KitIcons.eyedropper)
                    .variant(.ghost)
                    .controlSize(.large)
                    .label("Eyedropper")
                    .help("Pick a color")
                if active && !isDisabled {
                    btn = btn.state(.pressed)
                }
                btn = btn.disabled(isDisabled)
                if !isDisabled {
                    btn = btn.onPress(onPress)
                }
                tools = tools.child(btn.build(k).key("eyedropper").checked(active))
            }
            root = root.child(tools)
        }

        if !swatchesList.isEmpty {
            let n = swatchesList.count
            let currentHex = hsv.hex()
            var group: El<State> = row()
                .key("swatches")
                .role(.radiogroup)
                .label("Suggested colors")
                .focusGroup(true)
                .gap(6.0)
                .w(w)
                .flexWrap(true)
            for (i, sw) in swatchesList.enumerated() {
                let code = sw.hex()
                let chosen = code == currentHex
                var swEl: El<State> = el()
                    .key("swatch\(i)")
                    .role(.radio)
                    .label(code)
                    .size(pickerSwatch, pickerSwatch)
                    .rounded(k.radius.sm)
                    .bg(sw.toColor())
                    .border(1.0, c.borderWeak)
                    .positionInSet(i + 1, size: n)
                    .focusable(!isDisabled)
                    .focusSelected(chosen)
                    .checked(chosen)
                    .disabled(isDisabled)
                if chosen {
                    swEl = swEl.outline(width: 2.0, offset: 2.0, color: c.borderStrong)
                }
                swEl = k.focusRing(swEl, 2.0, 2.0)
                if hasLive {
                    let target = sw.keepHue(from: hsv)
                    swEl = swEl.onClick { s, tx in
                        emit(&s, target, &tx)
                    }
                }
                group = group.child(swEl)
            }
            root = root.child(group)
        }

        return k.disabledDim(root.disabled(isDisabled), isDisabled)
    }
}
