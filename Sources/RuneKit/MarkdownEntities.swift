/// CommonMark accepts only terminated character references. Keep the names
/// compressed in the binary and index their starting offsets once per process.
enum MarkdownEntities {
    private static let offsets: [UInt16] = MarkdownEntityNames.rows.withUTF8Buffer { bytes in
        var offsets: [UInt16] = [0]
        for i in bytes.indices where bytes[i] == 0x0A { offsets.append(UInt16(i + 1)) }
        return offsets
    }

    static func decode(_ bytes: [UInt8], at start: Int, limit: Int) -> (String, Int)? {
        // The longest named reference has 31 ASCII characters.
        guard start + 2 < limit,
              let end = bytes[(start + 1)..<min(limit, start + 33)].firstIndex(of: 0x3B),
              end > start + 1 else { return nil }
        let name = bytes[(start + 1)..<end]
        if name.first == 0x23 {
            let hex = name.count >= 2 && (bytes[start + 2] | 0x20) == 0x78
            let digits = name.dropFirst(hex ? 2 : 1)
            guard !digits.isEmpty, digits.count <= (hex ? 6 : 7) else { return nil }
            var value: UInt32 = 0
            for byte in digits {
                value *= hex ? 16 : 10
                if (48...57).contains(byte) {
                    value += UInt32(byte - 48)
                } else if hex && (97...102).contains(byte | 0x20) {
                    value += UInt32((byte | 0x20) - 87)
                } else {
                    return nil
                }
            }
            let scalar = value == 0 ? nil : Unicode.Scalar(value)
            return (String(scalar ?? "\u{FFFD}"), end + 1)
        }
        guard let value = named(name) else { return nil }
        return (value, end + 1)
    }

    private static func named(_ name: ArraySlice<UInt8>) -> String? {
        MarkdownEntityNames.rows.withUTF8Buffer { rows in
            var lo = 0, hi = offsets.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                var i = Int(offsets[mid])
                var j = name.startIndex
                while j < name.endIndex && rows[i] != 0x20 && rows[i] == name[j] {
                    i += 1
                    j += 1
                }
                if j == name.endIndex && rows[i] == 0x20 {
                    // A reference may expand to two Unicode scalars.
                    var value = ""
                    while i < rows.count && rows[i] == 0x20 {
                        i += 1
                        var code: UInt32 = 0
                        while i < rows.count && rows[i] > 0x20 {
                            let byte = rows[i]
                            code = (code << 4) | UInt32(byte <= 57 ? byte - 48 : byte - 55)
                            i += 1
                        }
                        guard let scalar = Unicode.Scalar(code) else { return nil }
                        value.unicodeScalars.append(scalar)
                    }
                    return value
                }
                if j == name.endIndex || (rows[i] != 0x20 && rows[i] > name[j]) {
                    hi = mid
                } else {
                    lo = mid + 1
                }
            }
            return nil
        }
    }
}
