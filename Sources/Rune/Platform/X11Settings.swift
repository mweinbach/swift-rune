// SPDX-License-Identifier: MIT
import Foundation

/// Reads the bounded screen properties shared by text scaling and
/// subpixel rasterization. Names on the wire are byte strings.
enum X11Settings {
    static func resourceDPI(_ resources: String) -> Double? {
        for line in resources.split(whereSeparator: \.isNewline).reversed() {
            guard let colon = line.firstIndex(of: ":"),
                  line[..<colon].trimmingCharacters(in: .whitespaces) == "Xft.dpi" else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let dpi = Double(value), dpi.isFinite, dpi > 0 { return dpi }
        }
        return nil
    }

    static func dpi(_ bytes: [UInt8]) -> Double? {
        guard case let .integer(value) = setting("Xft/DPI", kind: 0, in: bytes), value > 0 else { return nil }
        return Double(value) / 1024
    }

    static func string(_ key: String, in bytes: [UInt8]) -> String? {
        guard case let .text(value) = setting(key, kind: 1, in: bytes) else { return nil }
        return value
    }

    private enum Value {
        case integer(Int32)
        case text(String)
    }

    private static func setting(_ key: String, kind expected: UInt8, in bytes: [UInt8]) -> Value? {
        guard bytes.count >= 12, bytes[0] == 0x6c || bytes[0] == 0x42 else { return nil }
        let little = bytes[0] == 0x6c
        var offset = 8
        func read(_ size: Int) -> ArraySlice<UInt8>? {
            guard size >= 0, size <= bytes.count - offset else { return nil }
            defer { offset += size }
            return bytes[offset..<(offset + size)]
        }
        func integer(_ length: Int) -> UInt32? {
            guard let raw = read(length) else { return nil }
            var result: UInt32 = 0
            for (index, byte) in raw.enumerated() {
                result |= UInt32(byte) << ((little ? index : length - 1 - index) * 8)
            }
            return result
        }
        guard let count = integer(4) else { return nil }
        for _ in 0..<min(Int(clamping: count), (bytes.count - offset) / 12) {
            guard let kind = read(2)?.first, let nameLength = integer(2) else { return nil }
            let length = Int(nameLength)
            guard let name = read(length), read(((-length) & 3) + 4) != nil else { return nil }
            let matches = kind == expected && name.elementsEqual(key.utf8)
            switch kind {
            case 0:
                guard let raw = integer(4) else { return nil }
                if matches { return .integer(Int32(bitPattern: raw)) }
            case 1:
                guard let raw = integer(4), let size = Int(exactly: raw), let value = read(size) else { return nil }
                if matches, let text = String(validating: value, as: UTF8.self) { return .text(text) }
                guard read((-size) & 3) != nil else { return nil }
            case 2: guard read(8) != nil else { return nil }
            default: return nil
            }
        }
        return nil
    }
}
