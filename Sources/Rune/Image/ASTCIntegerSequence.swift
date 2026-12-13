/// ASTC's bounded integer sequence encoding (BISE), Khronos Data Format Specification §23.
/// The extra digits are interleaved with the low bits. A trit group has five elements and a
/// quint group has three. At the end of a stream the omitted high bits are zero.
enum ASTCIntegerSequence {
    private enum Digits { case binary, trits, quints }

    private static let ranges: [(digits: Digits, bits: Int)] = [
        (.binary, 1), (.trits, 0), (.binary, 2), (.quints, 0), (.trits, 1), (.binary, 3),
        (.quints, 1), (.trits, 2), (.binary, 4), (.quints, 2), (.trits, 3), (.binary, 5),
        (.quints, 3), (.trits, 4), (.binary, 6), (.quints, 4), (.trits, 5), (.binary, 7),
        (.quints, 5), (.trits, 6), (.binary, 8),
    ]

    static func bitCount(_ count: Int, _ range: Int) -> Int {
        let (kind, bits) = ranges[range]
        switch kind {
        case .binary: return count * bits
        case .trits: return count * bits + (count * 8 + 4) / 5
        case .quints: return count * bits + (count * 7 + 2) / 3
        }
    }

    private static func trits(_ value: Int) -> SIMD8<UInt8> {
        let c: Int, t4: Int, t3: Int
        if (value >> 2) & 7 == 7 {
            c = ((value >> 5) << 2) | (value & 3)
            t4 = 2
            t3 = 2
        } else {
            c = value & 31
            let pair = (value >> 5) & 3
            t4 = pair == 3 ? 2 : value >> 7
            t3 = pair == 3 ? value >> 7 : pair
        }
        let t2: Int, t1: Int, t0: Int
        if c & 3 == 3 {
            t2 = 2
            t1 = c >> 4
            t0 = c & 8 == 0 ? (c >> 2) & 1 : 2
        } else if (c >> 2) & 3 == 3 {
            t2 = 2
            t1 = 2
            t0 = c & 3
        } else {
            t2 = c >> 4
            t1 = (c >> 2) & 3
            t0 = c & 3
        }
        return SIMD8(UInt8(t0), UInt8(t1), UInt8(t2), UInt8(t3), UInt8(t4), 0, 0, 0)
    }

    private static func quints(_ value: Int) -> SIMD8<UInt8> {
        let c: Int, q2: Int
        if (value >> 1) & 3 == 3 {
            if value >> 5 == 0 {
                return SIMD8(4, 4, value & 1 == 0 ? UInt8((value >> 3) & 3) : 4, 0, 0, 0, 0, 0)
            }
            q2 = 4
            c = (((value >> 3) & 3) << 3) | ((~(value >> 5) & 3) << 1) | (value & 1)
        } else {
            q2 = value >> 5
            c = value & 31
        }
        let q1 = c & 7 == 5 ? 4 : c >> 3
        let q0 = c & 7 == 5 ? c >> 3 : c & 7
        return SIMD8(UInt8(q0), UInt8(q1), UInt8(q2), 0, 0, 0, 0, 0)
    }

    private static let tritDigits = (0..<256).map(trits)
    private static let quintDigits = (0..<128).map(quints)

    static func decode(_ block: TextureBlock, start: Int, count: Int, range: Int, into out: inout [UInt8]) {
        let (kind, bits) = ranges[range]
        var position = start
        if kind == .binary {
            for i in 0..<count {
                out[i] = UInt8(block.bits(position, bits))
                position += bits
            }
            return
        }
        let widths: SIMD8<Int> = kind == .trits ? SIMD8(2, 2, 1, 2, 1, 0, 0, 0) : SIMD8(3, 2, 2, 0, 0, 0, 0, 0)
        let group = kind == .trits ? 5 : 3
        for base in stride(from: 0, to: count, by: group) {
            let n = min(group, count - base)
            var extra = 0
            var shift = 0
            for i in 0..<n {
                out[base + i] = UInt8(block.bits(position, bits))
                position += bits
                extra |= block.bits(position, widths[i]) << shift
                position += widths[i]
                shift += widths[i]
            }
            let digits = kind == .trits ? tritDigits[extra] : quintDigits[extra]
            for i in 0..<n { out[base + i] |= digits[i] << bits }
        }
    }

    static func weight(_ range: Int, _ value: UInt8) -> Int {
        let v = Int(value), a = v & 1 == 0 ? 0 : 127
        let b1 = (v >> 1) & 1, b2 = (v >> 2) & 1
        func expand(_ t: Int) -> Int { (a & 32) | ((t ^ a) >> 2) }
        let u: Int
        switch range {
        case 0: return v * 64
        case 1: return v * 32
        case 2: u = v * 21
        case 3: return v * 16
        case 4: u = expand((v >> 1) * 50)
        case 5: u = v * 9
        case 6: u = expand((v >> 1) * 28)
        case 7: u = expand((v >> 2) * 23 + b1 * 69)
        case 8: u = (v << 2) | (v >> 2)
        case 9: u = expand((v >> 2) * 13 + b1 * 66)
        case 10: u = expand((v >> 3) * 11 + b2 * 66 + b1 * 33)
        default: u = (v << 1) | (v >> 4)
        }
        return u > 32 ? u + 1 : u
    }

    static func color(_ range: Int, _ value: UInt8) -> Int {
        let v = Int(value)
        switch range {
        case 5: return (v << 5) | (v << 2) | (v >> 1)
        case 8: return v * 17
        case 11: return (v << 3) | (v >> 2)
        case 14: return (v << 2) | (v >> 4)
        case 17: return (v << 1) | (v >> 6)
        case 20: return v
        default: break
        }
        let a = v & 1 == 0 ? 0 : 511
        let b1 = (v >> 1) & 1, b2 = (v >> 2) & 1, b3 = (v >> 3) & 1, b4 = (v >> 4) & 1
        let b: Int, c: Int, d: Int
        switch range {
        case 4: (b, c, d) = (0, 204, v >> 1)
        case 6: (b, c, d) = (0, 113, v >> 1)
        case 7: (b, c, d) = (b1 * 278, 93, v >> 2)
        case 9: (b, c, d) = (b1 * 268, 54, v >> 2)
        case 10: (b, c, d) = (b2 * 266 + b1 * 133, 44, v >> 3)
        case 12: (b, c, d) = (b2 * 261 + b1 * 130, 26, v >> 3)
        case 13: (b, c, d) = (((v >> 1) & 7) * 65, 22, v >> 4)
        case 15: (b, c, d) = (b3 * 258 + b2 * 129 + b1 * 64, 13, v >> 4)
        case 16: (b, c, d) = (((v >> 1) & 15) * 32 + b4 * 2 + b3, 11, v >> 5)
        case 18: (b, c, d) = (((v >> 1) & 15) * 32 + b4, 6, v >> 5)
        default: (b, c, d) = (((v >> 1) & 31) * 16 + ((v >> 5) & 1), 5, v >> 6)
        }
        return (a & 128) | (((d * c + b) ^ a) >> 2)
    }
}
