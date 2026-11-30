import Foundation

/// Bounded streaming gzip (RFC 1952) and DEFLATE (RFC 1951) decompression for SVGZ inputs
/// (`crates/rune-image/src/gzip.rs`).
///
/// Stops inflating as soon as the uncompressed output would exceed `maxBytes` and caps buffer
/// reservations to `maxBytes`, so a compressed bomb cannot allocate past the limit.
public enum ImageGzip: Sendable {
    private static let maxBits = 15
    private static let codeLenOrder: [Int] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    private static let lenBase: [UInt16] = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]
    private static let lenExtra: [UInt8] = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
    ]
    private static let distBase: [UInt16] = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
        257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
    ]
    private static let distExtra: [UInt8] = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
    ]

    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? ((c >> 1) ^ 0xedb8_8320) : (c >> 1)
            }
            table[i] = c
        }
        return table
    }()

    public static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var crc: UInt32 = ~0
        for b in bytes {
            crc = crcTable[Int((crc ^ UInt32(b)) & 0xff)] ^ (crc >> 8)
        }
        return ~crc
    }

    private static func malformed() -> ImageLoadError {
        ImageLoadError("SVG: provided data has a malformed GZip content")
    }

    private static func tooLarge() -> ImageLoadError {
        ImageLoadError("SVG is too large")
    }

    /// Decompresses one or more concatenated gzip members into a buffer capped at `maxBytes`.
    public static func decompress(_ data: Data, maxBytes: Int) throws -> Data {
        let bytes = Array(data)
        let out = try decompress(bytes, maxBytes: maxBytes)
        return Data(out)
    }

    /// Decompresses one or more concatenated gzip members into a `[UInt8]` capped at `maxBytes`.
    public static func decompress(_ bytes: [UInt8], maxBytes: Int) throws -> [UInt8] {
        guard maxBytes >= 0 else { throw tooLarge() }
        let initCap = min(min(bytes.count.saturatingMul2, maxBytes), 64 * 1024)
        var out: [UInt8] = []
        out.reserveCapacity(initCap)
        var pos = 0
        while true {
            pos = try decompressMember(bytes, start: pos, out: &out, maxBytes: maxBytes)
            if pos >= bytes.count { break }
            if pos + 2 > bytes.count || bytes[pos] != 0x1f || bytes[pos + 1] != 0x8b {
                break
            }
        }
        return out
    }

    private static func decompressMember(_ bytes: [UInt8], start: Int, out: inout [UInt8], maxBytes: Int) throws -> Int {
        guard start + 10 <= bytes.count else { throw malformed() }
        if bytes[start] != 0x1f || bytes[start + 1] != 0x8b || bytes[start + 2] != 8 || (bytes[start + 3] & 0xe0) != 0 {
            throw malformed()
        }
        let flg = bytes[start + 3]
        var pos = start + 10
        if (flg & 0x04) != 0 {
            guard pos + 2 <= bytes.count else { throw malformed() }
            let xlen = Int(UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8))
            pos += 2 + xlen
            guard pos <= bytes.count else { throw malformed() }
        }
        if (flg & 0x08) != 0 {
            pos = try skipNul(bytes, pos: pos)
        }
        if (flg & 0x10) != 0 {
            pos = try skipNul(bytes, pos: pos)
        }
        if (flg & 0x02) != 0 {
            pos += 2
            guard pos <= bytes.count else { throw malformed() }
        }

        let memberOutStart = out.count
        let afterPos = try inflateRawDeflate(bytes, start: pos, out: &out, maxBytes: maxBytes)
        guard afterPos + 8 <= bytes.count else { throw malformed() }
        let t = afterPos
        let wantCRC = UInt32(bytes[t])
            | (UInt32(bytes[t + 1]) << 8)
            | (UInt32(bytes[t + 2]) << 16)
            | (UInt32(bytes[t + 3]) << 24)
        let wantSize = UInt32(bytes[t + 4])
            | (UInt32(bytes[t + 5]) << 8)
            | (UInt32(bytes[t + 6]) << 16)
            | (UInt32(bytes[t + 7]) << 24)
        let memberSlice = out[memberOutStart..<out.count]
        if crc32(memberSlice) != wantCRC || UInt32(truncatingIfNeeded: memberSlice.count) != wantSize {
            throw malformed()
        }
        return afterPos + 8
    }

    /// Inflates a raw RFC 1951 DEFLATE stream starting at `start` into `out`, enforcing `maxBytes`,
    /// oversubscribed Huffman tree rejection (`left < 0`), and `lens[256] != 0`. Returns the byte
    /// offset immediately after the final block's byte-aligned end.
    internal static func inflateRawDeflate(
        _ bytes: [UInt8],
        start: Int = 0,
        out: inout [UInt8],
        maxBytes: Int
    ) throws -> Int {
        guard maxBytes >= 0, start >= 0, start <= bytes.count else { throw malformed() }
        var bits = BitReader(data: bytes, pos: start)
        while true {
            let bfinal = try bits.readBits(1)
            let btype = try bits.readBits(2)
            switch btype {
            case 0:
                try inflateStored(&bits, out: &out, maxBytes: maxBytes)
            case 1:
                let (lit, dist) = try fixedTables()
                try inflateHuffman(&bits, lit: lit, distTable: dist, out: &out, maxBytes: maxBytes)
            case 2:
                let (lit, dist) = try readDynamicTables(&bits)
                try inflateHuffman(&bits, lit: lit, distTable: dist, out: &out, maxBytes: maxBytes)
            default:
                throw malformed()
            }
            if bfinal != 0 { break }
        }
        bits.alignByte()
        return bits.pos
    }

    private static func skipNul(_ bytes: [UInt8], pos: Int) throws -> Int {
        var i = pos
        while i < bytes.count {
            if bytes[i] == 0 { return i + 1 }
            i += 1
        }
        throw malformed()
    }

    private struct BitReader {
        let data: [UInt8]
        var pos: Int
        var buf: UInt64 = 0
        var len: UInt32 = 0

        @inline(__always)
        mutating func readBit() throws -> UInt32 {
            if len == 0 {
                guard pos < data.count else { throw ImageGzip.malformed() }
                buf = UInt64(data[pos])
                pos += 1
                len = 8
            }
            let bit = UInt32(buf & 1)
            buf >>= 1
            len -= 1
            return bit
        }

        @inline(__always)
        mutating func readBits(_ n: UInt32) throws -> UInt32 {
            if n == 0 { return 0 }
            while len < n {
                guard pos < data.count else { throw ImageGzip.malformed() }
                buf |= UInt64(data[pos]) << UInt64(len)
                pos += 1
                len += 8
            }
            let val = UInt32(buf & ((UInt64(1) << UInt64(n)) - 1))
            buf >>= UInt64(n)
            len -= n
            return val
        }

        mutating func alignByte() {
            let discard = len % 8
            buf >>= UInt64(discard)
            len -= discard
            let whole = Int(len / 8)
            pos -= whole
            buf = 0
            len = 0
        }
    }

    private struct Huffman {
        var counts: [UInt16]
        var symbols: [UInt16]
        var maxBits: Int

        static func build(lengths: [UInt8], maxBits: Int) throws -> Huffman {
            var counts = [UInt16](repeating: 0, count: maxBits + 1)
            var top = 0
            for rawLen in lengths {
                let l = Int(rawLen)
                if l > maxBits { throw ImageGzip.malformed() }
                if l > 0 {
                    counts[l] += 1
                    if l > top { top = l }
                }
            }
            var left: Int32 = 1
            for l in 1...maxBits {
                left = (left << 1) - Int32(counts[l])
                if left < 0 { throw ImageGzip.malformed() }
            }
            var offsets = [Int](repeating: 0, count: maxBits + 1)
            var total = 0
            if top >= 1 {
                for l in 1...top {
                    offsets[l] = total
                    total += Int(counts[l])
                }
            }
            var symbols = [UInt16](repeating: 0, count: total)
            for (sym, rawLen) in lengths.enumerated() {
                let l = Int(rawLen)
                if l > 0 {
                    symbols[offsets[l]] = UInt16(sym)
                    offsets[l] += 1
                }
            }
            return Huffman(counts: counts, symbols: symbols, maxBits: top)
        }

        @inline(__always)
        func decode(_ bits: inout BitReader) throws -> UInt16 {
            guard maxBits > 0 else { throw ImageGzip.malformed() }
            var code: Int32 = 0
            var first: Int32 = 0
            var index = 0
            for l in 1...maxBits {
                code |= Int32(try bits.readBit())
                let count = Int32(counts[l])
                if code - count < first {
                    return symbols[index + Int(code - first)]
                }
                index += Int(count)
                first = (first + count) << 1
                code <<= 1
            }
            throw ImageGzip.malformed()
        }
    }

    private static func fixedTables() throws -> (Huffman, Huffman) {
        var litLens = [UInt8](repeating: 0, count: 288)
        for i in 0..<144 { litLens[i] = 8 }
        for i in 144..<256 { litLens[i] = 9 }
        for i in 256..<280 { litLens[i] = 7 }
        for i in 280..<288 { litLens[i] = 8 }
        let distLens = [UInt8](repeating: 5, count: 32)
        return (try Huffman.build(lengths: litLens, maxBits: maxBits), try Huffman.build(lengths: distLens, maxBits: maxBits))
    }

    private static func readDynamicTables(_ bits: inout BitReader) throws -> (Huffman, Huffman) {
        let hlit = Int(try bits.readBits(5)) + 257
        let hdist = Int(try bits.readBits(5)) + 1
        let hclen = Int(try bits.readBits(4)) + 4
        guard hlit <= 286 && hdist <= 32 else { throw malformed() }
        var clLens = [UInt8](repeating: 0, count: 19)
        for idx in 0..<hclen {
            clLens[codeLenOrder[idx]] = UInt8(try bits.readBits(3))
        }
        let clTable = try Huffman.build(lengths: clLens, maxBits: 7)
        let total = hlit + hdist
        var lens: [UInt8] = []
        lens.reserveCapacity(total)
        while lens.count < total {
            let sym = try clTable.decode(&bits)
            switch sym {
            case 0...15:
                lens.append(UInt8(sym))
            case 16:
                guard let prev = lens.last else { throw malformed() }
                let rep = Int(try bits.readBits(2)) + 3
                guard lens.count + rep <= total else { throw malformed() }
                for _ in 0..<rep { lens.append(prev) }
            case 17:
                let rep = Int(try bits.readBits(3)) + 3
                guard lens.count + rep <= total else { throw malformed() }
                for _ in 0..<rep { lens.append(0) }
            case 18:
                let rep = Int(try bits.readBits(7)) + 11
                guard lens.count + rep <= total else { throw malformed() }
                for _ in 0..<rep { lens.append(0) }
            default:
                throw malformed()
            }
        }
        guard lens[256] != 0 else { throw malformed() }
        let lit = try Huffman.build(lengths: Array(lens[0..<hlit]), maxBits: maxBits)
        let dist = try Huffman.build(lengths: Array(lens[hlit..<total]), maxBits: maxBits)
        return (lit, dist)
    }

    @inline(__always)
    private static func reserveCapped(_ out: inout [UInt8], add: Int, maxBytes: Int) throws {
        let (need, overflow) = out.count.addingReportingOverflow(add)
        guard !overflow && need <= maxBytes else { throw tooLarge() }
        if need > out.capacity {
            let target = min(max(max(out.capacity.saturatingMul2, need), 4096), maxBytes)
            out.reserveCapacity(target)
        }
    }

    private static func inflateStored(_ bits: inout BitReader, out: inout [UInt8], maxBytes: Int) throws {
        bits.alignByte()
        guard bits.pos + 4 <= bits.data.count else { throw malformed() }
        let len = UInt16(bits.data[bits.pos]) | (UInt16(bits.data[bits.pos + 1]) << 8)
        let nlen = UInt16(bits.data[bits.pos + 2]) | (UInt16(bits.data[bits.pos + 3]) << 8)
        guard len == ~nlen else { throw malformed() }
        bits.pos += 4
        let count = Int(len)
        guard bits.pos + count <= bits.data.count else { throw malformed() }
        try reserveCapped(&out, add: count, maxBytes: maxBytes)
        out.append(contentsOf: bits.data[bits.pos..<(bits.pos + count)])
        bits.pos += count
    }

    private static func inflateHuffman(
        _ bits: inout BitReader,
        lit: Huffman,
        distTable: Huffman,
        out: inout [UInt8],
        maxBytes: Int
    ) throws {
        while true {
            let sym = try lit.decode(&bits)
            if sym < 256 {
                try reserveCapped(&out, add: 1, maxBytes: maxBytes)
                out.append(UInt8(sym))
            } else if sym == 256 {
                return
            } else if sym <= 285 {
                let idx = Int(sym - 257)
                let length = Int(lenBase[idx]) + Int(try bits.readBits(UInt32(lenExtra[idx])))
                let dsym = try distTable.decode(&bits)
                guard dsym < 30 else { throw malformed() }
                let didx = Int(dsym)
                let dist = Int(distBase[didx]) + Int(try bits.readBits(UInt32(distExtra[didx])))
                guard dist > 0 && dist <= out.count else { throw malformed() }
                try reserveCapped(&out, add: length, maxBytes: maxBytes)
                let start = out.count - dist
                if dist >= length {
                    out.append(contentsOf: out[start..<(start + length)])
                } else {
                    for i in 0..<length {
                        out.append(out[start + i])
                    }
                }
            } else {
                throw malformed()
            }
        }
    }
}

private extension Int {
    var saturatingMul2: Int {
        let (val, overflow) = self.multipliedReportingOverflow(by: 2)
        return overflow ? Int.max : val
    }
}
