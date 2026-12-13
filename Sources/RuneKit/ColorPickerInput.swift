import Rune

/// Three independently editable channels. Their fixed positions keep a key
/// path into a mounted NumberField valid throughout a format change.
public struct ColorRGBFields: RandomAccessCollection, MutableCollection, Sendable, Equatable {
    public var red, green, blue: NumberFieldState

    public init(_ hsv: Hsv = Hsv()) {
        let (r, g, b) = hsv.toSRGB8()
        red = NumberFieldState(Double(r))
        green = NumberFieldState(Double(g))
        blue = NumberFieldState(Double(b))
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { 3 }

    public subscript(_ channel: Int) -> NumberFieldState {
        get {
            switch channel {
            case 0: return red
            case 1: return green
            case 2: return blue
            default: preconditionFailure("An RGB field has three channels")
            }
        }
        set {
            switch channel {
            case 0: red = newValue
            case 1: green = newValue
            case 2: blue = newValue
            default: preconditionFailure("An RGB field has three channels")
            }
        }
    }
}

/// The picker keeps both representations while the user switches between
/// them. Call sync(_:) when changing the displayed color programmatically.
public struct ColorInputState: Sendable, Equatable {
    public private(set) var format: ColorFormat = .hex
    public var hex: TextEdit
    public var rgb: ColorRGBFields
    internal var hexDraft = HexDraft()

    public init(_ hsv: Hsv = Hsv()) {
        hex = TextEdit(hsv.hex())
        rgb = ColorRGBFields(hsv)
    }

    public func withFormat(_ format: ColorFormat) -> Self {
        var copy = self
        copy.setFormat(format)
        return copy
    }
    public mutating func setFormat(_ format: ColorFormat) { self.format = format }
    public mutating func toggleFormat() { format = format.toggle() }

    public mutating func sync(_ hsv: Hsv) {
        syncHex(hsv)
        syncRGB(hsv)
    }

    public mutating func syncHex(_ hsv: Hsv) {
        RuneKit.syncHex(&hex, hsv)
        stepHex(&hexDraft, .settled)
    }

    public mutating func syncRGB(_ hsv: Hsv) {
        syncColorFields(&rgb, hsv)
    }
}

private func syncColorFields<Fields: MutableCollection>(_ fields: inout Fields, _ hsv: Hsv)
where Fields.Element == NumberFieldState {
    let (r, g, b) = hsv.toSRGB8()
    for (index, channel) in zip(fields.indices, [r, g, b]) {
        let value = Double(channel)
        let text = String(channel)
        if fields[index].value != value || fields[index].text != text || fields[index].isInvalid {
            fields[index].setValueFormatted(value, text: text)
        }
    }
}

public extension ColorPicker {
    static func syncRGB<Fields: MutableCollection>(_ fields: inout Fields, _ hsv: Hsv)
    where Fields.Element == NumberFieldState {
        syncColorFields(&fields, hsv)
    }

    static func syncInputs(_ inputs: inout ColorInputState, _ hsv: Hsv) {
        inputs.sync(hsv)
    }
}
