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

// MARK: - ColorPicker

private let pickerStripH: Float = 12.0
private let pickerThumb: Float = 14.0
private let pickerSwatch: Float = 20.0
private let pickerRowH: Float = 28.0

/// Saturation, brightness and hue controls, with optional text or numeric
/// fields, swatches, an eyedropper button and custom footer rows.
public struct ColorPicker<State> {
    public var key: String?
    public var hsv: Hsv
    public var labelText: String?
    public var widthValue: Float = 240.0
    public var heightValue: Float = 150.0
    public var swatchesList: [Hsv] = []
    public var isDisabled: Bool = false
    public var onChangeHandler: ((inout State, Hsv, inout Tx) -> Void)?
    public var onCommitHandler: ((inout State, Hsv, inout Tx) -> Void)?
    public var onCancelHandler: ((inout State, Hsv, inout Tx) -> Void)?
    private var names: ColorLabelsFn?
    private var footerRows: [El<State>] = []
    private var inputsField: (state: ColorInputState, lens: Headless.Lens<ColorInputState>)?
    private var hexSnapshot: (edit: TextEdit, lens: EditLens)?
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

    /// Called once when a drag ends, a key or swatch is used, or a field commits.
    public func onCommit(_ f: @escaping (inout State, Hsv, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onCommitHandler = f
        return copy
    }

    public func onCommit(_ f: @escaping (inout State, Hsv) -> Void) -> Self {
        onCommit { state, color, _ in f(&state, color) }
    }

    /// Called after restoring a cancelled gesture's starting color.
    public func onCancel(_ f: @escaping (inout State, Hsv, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onCancelHandler = f
        return copy
    }

    public func onCancel(_ f: @escaping (inout State, Hsv) -> Void) -> Self {
        onCancel { state, color, _ in f(&state, color) }
    }

    public func labels(_ names: @escaping ColorLabelsFn) -> Self {
        var copy = self
        copy.names = names
        return copy
    }

    public func footer(_ row: El<State>) -> Self {
        var copy = self
        copy.footerRows.append(row)
        return copy
    }

    /// Use a standalone hex editor with a stable Swift input key.
    public func hexField(_ path: WritableKeyPath<State, TextEdit>) -> Self {
        var copy = self
        copy.inputsField = nil
        copy.hexSnapshot = nil
        copy.hexEditKeyPath = path
        return copy
    }

    public func hexField(_ edit: TextEdit, _ path: WritableKeyPath<State, TextEdit>) -> Self {
        hexField(edit, lens: EditLens(path))
    }

    public func hexField(_ edit: TextEdit, lens: EditLens) -> Self {
        var copy = self
        copy.inputsField = nil
        copy.hexEditKeyPath = nil
        copy.hexSnapshot = (edit, lens)
        return copy
    }

    /// Bind both text and numeric fields and display a format switch.
    public func inputs(_ state: ColorInputState, _ path: WritableKeyPath<State, ColorInputState>) -> Self {
        inputs(state, lens: Headless.Lens(path))
    }

    public func inputs(_ state: ColorInputState, lens: Headless.Lens<ColorInputState>) -> Self {
        var copy = self
        copy.hexEditKeyPath = nil
        copy.hexSnapshot = nil
        copy.inputsField = (state, lens)
        return copy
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
        RuneKit.syncHex(&edit, hsv)
    }

    /// Builds the picker with the kit's tokens.
    public func build(_ k: Kit, cx: Cx<State>? = nil) -> El<State> {
        let c = k.c
        let w = widthValue
        let h = heightValue
        var picker = Headless.ColorPicker<State>(hsv).disabled(isDisabled).labelsRc(names)
        let hsv = picker.hsv
        let lens = hexSnapshot?.lens ?? hexEditKeyPath.map { EditLens($0) }
        var wiring: ColorPickerWiring?
        if !isDisabled && (onChangeHandler != nil || onCommitHandler != nil || onCancelHandler != nil
                           || inputsField != nil || lens != nil) {
            let wire = ColorPickerWiring(
                live: picker.liveHsv,
                change: onChangeHandler.map { .init($0) },
                commit: onCommitHandler.map { .init($0) },
                cancel: onCancelHandler.map { .init($0) },
                hex: lens, inputs: inputsField?.lens
            )
            wiring = wire
            picker = picker.onHsvEvent(wire.emit)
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
        let surface: El<State> = el()
            .key("square")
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
        let square = picker.wirePlane(k.focusRing(surface, 2, 2))

        let hueStops: [GradientStop] = (0...6).map { i in
            GradientStop(
                color: Hsv(rawH: Float(i) * 60.0, s: 1.0, v: 1.0).toColor(),
                offset: Float(i) / 6.0
            )
        }
        let strip: El<State> = el()
            .key("hue")
            .size(w, pickerStripH)
            .rounded(pickerStripH * 0.5)
            .linearGradient(angle: .pi * 0.5, stops: hueStops)
            .child(makeThumb(key: "hue-thumb", x: (hsv.h / 360.0) * w, y: pickerStripH * 0.5, fill: pure))
        let hue = picker.wireHue(k.focusRing(strip, 2, 2))
        var root = picker.wireGroup(col().gap(10).w(w).itemsStart(), label: labelText)
        if let key {
            root = root.key(key)
        }
        if let labelText {
            var labelStyle = k.ty.small
            labelStyle.lineHeight = k.textSize(16)
            root = root.child(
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

        if let tools = buildTools(k, cx: cx, hsv: hsv, wiring: wiring) {
            root = root.child(tools)
        }
        if !swatchesList.isEmpty {
            let current = hsv.hex()
            var group = picker.wireSwatchGroup(row().key("swatches").gap(6).w(w).flexWrap(true))
            for (index, color) in swatchesList.enumerated() {
                var swatch: El<State> = el().key("swatch\(index)").size(pickerSwatch, pickerSwatch)
                    .rounded(k.radius.sm).bg(color.toColor()).border(1, c.borderWeak)
                if color.hex() == current {
                    swatch = swatch.outline(width: 2, offset: 2, color: c.borderStrong)
                }
                let content = k.focusRing(swatch, 2, 2)
                group = group.child(picker.wireSwatch(content, color, index: index, count: swatchesList.count))
            }
            root = root.child(group)
        }
        if !footerRows.isEmpty {
            root = root.child(col().key("footer").w(w).gap(8).itemsStart().children(footerRows))
        }
        return k.disabledDim(root, isDisabled)
    }

    private func name(_ label: ColorPickerLabel) -> String { resolveLabel(names, label) }

    private func buildTools(_ k: Kit, cx: Cx<State>?, hsv: Hsv, wiring: ColorPickerWiring?) -> El<State>? {
        guard inputsField != nil || hexSnapshot != nil || hexEditKeyPath != nil || eyedropperConfig != nil
        else { return nil }
        var tools: El<State> = row().key("tools").w(widthValue).child(
            el().key("preview").size(pickerRowH, pickerRowH)
                .rounded(k.radius.sm).bg(hsv.toColor()).border(1, k.c.borderWeak).a11yHidden()
        )
        func hexEditor(_ field: TextInput<State>, width: Float?) -> El<State> {
            let styled = field.label(name(.hex)).placeholder(name(.hexPlaceholder))
                .height(pickerRowH).width(width).disabled(isDisabled)
            return (wiring?.wireHex(styled) ?? styled).build(k, cx: cx).key("hex")
        }
        if let (state, lens) = inputsField {
            tools = tools.gap(6).itemsStart()
            switch state.format {
            case .hex:
                tools = tools.child(hexEditor(TextInput(state.hex), width: nil).grow(1).minW(0))
            case .rgb:
                tools = tools.child(rgbEditors(k, cx: cx, state: state, lens: lens, wiring: wiring))
            }
            let title = name(.format(state.format))
            let action = name(.switchFormat(state.format.toggle()))
            let font = k.ty.smallMedium
            var toggle = Button<State>(key: "format", action).variant(.ghost).controlSize(.large)
                .labelWith { _, ink in text(title).key("format-text").font(font).color(ink) }
                .disabled(isDisabled)
            if let wiring { toggle = wiring.formatToggle(toggle, lens) }
            tools = tools.child(toggle.build(k).px(6).h(pickerRowH).help(action))
        } else {
            tools = tools.h(pickerRowH).gap(8).centerY()
            let buttonWidth = eyedropperConfig == nil ? 0 : pickerRowH + 8
            let width = max(48, widthValue - pickerRowH - 8 - buttonWidth)
            if let (edit, _) = hexSnapshot {
                tools = tools.child(hexEditor(TextInput(edit), width: width))
            } else if let path = hexEditKeyPath {
                tools = tools.child(hexEditor(TextInput(key: "hex", path), width: width))
            }
        }
        if let (active, onPress) = eyedropperConfig {
            var button = IconButton<State>(key: "eyedropper", svg: KitIcons.eyedropper)
                .variant(.ghost).controlSize(.large)
                .label(name(.eyedropper)).help(name(.eyedropperHelp))
            if active && !isDisabled { button = button.state(.pressed) }
            if !isDisabled { button = button.onPress(onPress) }
            tools = tools.child(button.disabled(isDisabled).build(k).checked(active))
        }
        return tools
    }

    private func rgbEditors(
        _ k: Kit, cx: Cx<State>?, state: ColorInputState,
        lens: Headless.Lens<ColorInputState>, wiring: ColorPickerWiring?
    ) -> El<State> {
        let channels: [(String, ColorPickerLabel, ColorPickerLabel)] = [
            ("rgb-r", .red, .redShort), ("rgb-g", .green, .greenShort), ("rgb-b", .blue, .blueShort),
        ]
        var editors: El<State> = row().key("rgb").grow(1).minW(0).gap(4).itemsStart()
        var font = k.ty.small
        font.lineHeight = 12
        for (index, channel) in channels.enumerated() {
            let (key, label, short) = channel
            var field = NumberField<State>(state.rgb[index]).label(name(label))
                .range(0...255).step(1).pageStep(10).integer().allowEmpty(false)
                .height(pickerRowH).width(nil).disabled(isDisabled)
            if let wiring { field = wiring.wireRGB(field, lens, index) }
            let caption: El<State> = text(name(short)).key("\(key)-label").font(font)
                .color(isDisabled ? k.c.textFaint : k.c.textMuted).a11yHidden()
            editors = editors.child(col().key(key).grow(1).minW(0).gap(2).itemsCenter()
                .child(field.build(k, cx: cx).key("\(key)-field")).child(caption))
        }
        return editors
    }
}
