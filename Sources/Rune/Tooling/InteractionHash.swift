/// rustc-hash 2.1's FxHasher::write on a single byte string. The same
/// route, control and action must produce the same collector signature
/// regardless of which implementation emitted an interaction.
enum InteractionHash {
    static func of(_ value: String) -> UInt64 {
        of(value, appendingCaret: nil)
    }

    /// Rust's Hash implementation for (String, usize) terminates the UTF-8
    /// string with 0xff before mixing the caret's unsigned byte offset.
    static func of(_ value: String, appendingCaret caret: Int?) -> UInt64 {
        var string = value
        return string.withUTF8 { buffer in
            let raw = UnsafeRawBufferPointer(buffer)
            let digest = bytes(raw)
            #if _pointerBitWidth(_32)
            let key: UInt32 = 0x93d7_65dd
            let first = UInt32(truncatingIfNeeded: digest) &* key
            var last = (first &+ UInt32(digest >> 32)) &* key
            if let caret {
                last = ((last &+ 0xff) &* key &+ UInt32(truncatingIfNeeded: caret)) &* key
            }
            return UInt64((last << 15) | (last >> 17))
            #else
            let key: UInt64 = 0xf135_7aea_2e62_a9c5
            var last = digest &* key
            if let caret {
                last = ((last &+ 0xff) &* key &+ UInt64(truncatingIfNeeded: caret)) &* key
            }
            return (last << 26) | (last >> 38)
            #endif
        }
    }

    @inline(__always)
    private static func mix(_ x: UInt64, _ y: UInt64) -> UInt64 {
        #if _pointerBitWidth(_32)
        let a = (x & 0xffff_ffff) * (y >> 32)
        let b = (x >> 32) * (y & 0xffff_ffff)
        return a ^ ((b << 32) | (b >> 32))
        #else
        let product = x.multipliedFullWidth(by: y)
        return product.low ^ product.high
        #endif
    }

    private static func bytes(_ raw: UnsafeRawBufferPointer) -> UInt64 {
        @inline(__always) func word(_ offset: Int) -> UInt64 {
            raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
        }
        let n = raw.count
        var a: UInt64 = 0x243f_6a88_85a3_08d3
        var b: UInt64 = 0x1319_8a2e_0370_7344
        switch n {
        case 0: break
        case 1...3:
            a ^= UInt64(raw[0])
            b ^= UInt64(raw[n / 2]) | (UInt64(raw[n - 1]) << 8)
        case 4...7:
            a ^= UInt64(raw.loadUnaligned(as: UInt32.self).littleEndian)
            b ^= UInt64(raw.loadUnaligned(fromByteOffset: n - 4, as: UInt32.self).littleEndian)
        case 8...16:
            a ^= word(0)
            b ^= word(n - 8)
        default:
            var offset = 0
            while n - offset > 16 {
                let next = mix(a ^ word(offset), 0xa409_3822_299f_31d0 ^ word(offset + 8))
                (a, b) = (b, next)
                offset += 16
            }
            a ^= word(n - 16)
            b ^= word(n - 8)
        }
        return mix(a, b) ^ UInt64(n)
    }
}
