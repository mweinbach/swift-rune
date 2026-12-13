import Foundation

/// Packed straight-alpha RGBA8 tuple used by `MathWire` and `MathRaster`.
internal struct MathRGBA8: Sendable, Equatable, Hashable {
    var r: UInt8
    var g: UInt8
    var b: UInt8
    var a: UInt8

    static let opaqueBlack = MathRGBA8(r: 0, g: 0, b: 0, a: 255)

    static func channel(_ component: Float) -> UInt8 {
        guard !component.isNaN else { return 0 }
        return UInt8((min(max(component, 0), 1) * 255).rounded())
    }
}

/// Strict, zero-trust host decoder for the `RM01` binary display list emitted by the sandboxed
/// `ratex-math.wasm` guest (`crates/rune-kit/src/math/wire.rs`).
///
/// Every byte, length, offset, font name, coordinate, scale, and command count from the guest is
/// treated as untrusted input and validated against hard host bounds before rasterisation.
internal enum MathWire: Sendable {
    internal static let maxWireBytes = 1024 * 1024
    internal static let maxItems = 4096
    internal static let maxPathCommands = 16_384
    internal static let maxFontNameLen = 64
    internal static let maxCoordEm: Float = 16_384.0
    internal static let maxGlyphScale: Float = 100.0
    internal static let minGlyphScale: Float = 0.01

    internal struct DisplayList: Sendable, Equatable {
        var width: Float
        var height: Float
        var depth: Float
        var items: [DisplayItem]
    }

    internal enum DisplayItem: Sendable, Equatable {
        case glyph(
            x: Float,
            y: Float,
            scale: Float,
            charCode: UInt32,
            color: MathRGBA8,
            font: String
        )
        case line(
            x: Float,
            y: Float,
            width: Float,
            thickness: Float,
            color: MathRGBA8,
            dashed: Bool
        )
        case rect(
            x: Float,
            y: Float,
            width: Float,
            height: Float,
            color: MathRGBA8
        )
        case path(
            x: Float,
            y: Float,
            fill: Bool,
            color: MathRGBA8,
            commands: [PathCmd]
        )
    }

    internal enum PathCmd: Sendable, Equatable {
        case moveTo(Float, Float)
        case lineTo(Float, Float)
        case quadTo(Float, Float, Float, Float)
        case cubicTo(Float, Float, Float, Float, Float, Float)
        case close
    }

    private struct Cursor {
        let bytes: [UInt8]
        var pos: Int = 0

        mutating func take(_ n: Int) -> ArraySlice<UInt8>? {
            guard n >= 0 else { return nil }
            let (end, overflow) = pos.addingReportingOverflow(n)
            guard !overflow && end <= bytes.count else { return nil }
            let slice = bytes[pos..<end]
            pos = end
            return slice
        }

        mutating func u8() -> UInt8? {
            guard pos < bytes.count else { return nil }
            let v = bytes[pos]
            pos += 1
            return v
        }

        mutating func u32() -> UInt32? {
            guard pos + 4 <= bytes.count else { return nil }
            let b0 = UInt32(bytes[pos])
            let b1 = UInt32(bytes[pos + 1]) << 8
            let b2 = UInt32(bytes[pos + 2]) << 16
            let b3 = UInt32(bytes[pos + 3]) << 24
            pos += 4
            return b0 | b1 | b2 | b3
        }

        mutating func f32() -> Float? {
            guard let bits = u32() else { return nil }
            let v = Float(bitPattern: bits)
            return v.isFinite ? v : nil
        }

        mutating func coord() -> Float? {
            guard let v = f32() else { return nil }
            return abs(v) <= MathWire.maxCoordEm ? v : nil
        }

        mutating func nonNegCoord() -> Float? {
            guard let v = coord() else { return nil }
            return v >= 0.0 ? v : nil
        }

        mutating func rgba() -> MathRGBA8? {
            guard pos + 4 <= bytes.count else { return nil }
            let c = MathRGBA8(
                r: bytes[pos],
                g: bytes[pos + 1],
                b: bytes[pos + 2],
                a: bytes[pos + 3]
            )
            pos += 4
            return c
        }
    }

    /// Decodes and validates an untrusted `RM01` byte slice from the math guest.
    /// Returns `nil` on any framing error, trailing garbage, out-of-range coordinate, or cap breach.
    internal static func decode(_ bytes: [UInt8]) -> DisplayList? {
        guard bytes.count >= 20 && bytes.count <= maxWireBytes else {
            return nil
        }
        var c = Cursor(bytes: bytes)
        // Magic "RM01" = [0x52, 0x4D, 0x30, 0x31]
        guard let magic = c.take(4),
              magic[magic.startIndex] == 0x52,
              magic[magic.startIndex + 1] == 0x4D,
              magic[magic.startIndex + 2] == 0x30,
              magic[magic.startIndex + 3] == 0x31
        else {
            return nil
        }
        guard let width = c.nonNegCoord(),
              let height = c.nonNegCoord(),
              let depth = c.nonNegCoord()
        else {
            return nil
        }
        if width <= 0.0 && (height + depth) <= 0.0 {
            return nil
        }
        guard let rawCount = c.u32() else { return nil }
        let count = Int(rawCount)
        guard count > 0 && count <= maxItems else {
            return nil
        }

        var items: [DisplayItem] = []
        items.reserveCapacity(min(count, 256))
        var totalCmds = 0

        for _ in 0..<count {
            guard let tag = c.u8() else { return nil }
            switch tag {
            case 0:
                guard let x = c.coord(),
                      let y = c.coord(),
                      let scale = c.f32(),
                      scale >= minGlyphScale && scale <= maxGlyphScale,
                      let charCode = c.u32(),
                      Unicode.Scalar(charCode) != nil,
                      let color = c.rgba(),
                      let rawNameLen = c.u8()
                else {
                    return nil
                }
                let nameLen = Int(rawNameLen)
                guard nameLen > 0 && nameLen <= maxFontNameLen,
                      let nameBytes = c.take(nameLen)
                else {
                    return nil
                }
                for b in nameBytes {
                    // Rust u8::is_ascii_graphic(): 0x21 ('!') ..= 0x7E ('~')
                    if b < 0x21 || b > 0x7E {
                        return nil
                    }
                }
                let font = String(decoding: nameBytes, as: UTF8.self)
                items.append(.glyph(x: x, y: y, scale: scale, charCode: charCode, color: color, font: font))

            case 1:
                guard let x = c.coord(),
                      let y = c.coord(),
                      let w = c.nonNegCoord(),
                      let thickness = c.nonNegCoord(),
                      let color = c.rgba(),
                      let dashedByte = c.u8()
                else {
                    return nil
                }
                let dashed: Bool
                switch dashedByte {
                case 0: dashed = false
                case 1: dashed = true
                default: return nil
                }
                items.append(.line(x: x, y: y, width: w, thickness: thickness, color: color, dashed: dashed))

            case 2:
                guard let x = c.coord(),
                      let y = c.coord(),
                      let w = c.nonNegCoord(),
                      let h = c.nonNegCoord(),
                      let color = c.rgba()
                else {
                    return nil
                }
                items.append(.rect(x: x, y: y, width: w, height: h, color: color))

            case 3:
                guard let x = c.coord(),
                      let y = c.coord(),
                      let fillByte = c.u8()
                else {
                    return nil
                }
                let fill: Bool
                switch fillByte {
                case 0: fill = false
                case 1: fill = true
                default: return nil
                }
                guard let color = c.rgba(),
                      let rawCmdCount = c.u32()
                else {
                    return nil
                }
                let cmdCount = Int(rawCmdCount)
                let (nextTotal, overflow) = totalCmds.addingReportingOverflow(cmdCount)
                guard !overflow && nextTotal <= maxPathCommands else {
                    return nil
                }
                totalCmds = nextTotal
                var commands: [PathCmd] = []
                commands.reserveCapacity(min(cmdCount, 256))
                for _ in 0..<cmdCount {
                    guard let cmdTag = c.u8() else { return nil }
                    switch cmdTag {
                    case 0:
                        guard let px = c.coord(), let py = c.coord() else { return nil }
                        commands.append(.moveTo(px, py))
                    case 1:
                        guard let px = c.coord(), let py = c.coord() else { return nil }
                        commands.append(.lineTo(px, py))
                    case 2:
                        guard let x1 = c.coord(), let y1 = c.coord(),
                              let px = c.coord(), let py = c.coord()
                        else { return nil }
                        commands.append(.quadTo(x1, y1, px, py))
                    case 3:
                        guard let x1 = c.coord(), let y1 = c.coord(),
                              let x2 = c.coord(), let y2 = c.coord(),
                              let px = c.coord(), let py = c.coord()
                        else { return nil }
                        commands.append(.cubicTo(x1, y1, x2, y2, px, py))
                    case 4:
                        commands.append(.close)
                    default:
                        return nil
                    }
                }
                items.append(.path(x: x, y: y, fill: fill, color: color, commands: commands))

            default:
                return nil
            }
        }

        guard c.pos == bytes.count else {
            return nil
        }
        return DisplayList(width: width, height: height, depth: depth, items: items)
    }
}
