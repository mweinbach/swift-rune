import Foundation

/// Pure-Swift bounded RFC 1951 raw-DEFLATE inflater for `RuneKit` math assets
/// (`ratex-math.wasm.deflate` and `katex-fonts.pack.deflate`).
///
/// Enforces a hard `maxBytes` decompression bomb cap before every reservation/write,
/// rejects oversubscribed Huffman trees, and has zero external or platform-specific dependencies.
internal enum MathDeflate: Sendable {
    internal enum InflateError: Error, Sendable, Equatable {
        case malformed
        case tooLarge
    }

    private static let maxBits = 15
    private static let lutBits = 9
    private static let lutMask: UInt64 = (1 << 9) - 1
    private static let codeLenOrder: [Int] = [
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
    ]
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

    private static let fixedLitDist: (Huffman, Huffman) = {
        var litLens = [UInt8](repeating: 0, count: 288)
        for i in 0..<144 { litLens[i] = 8 }
        for i in 144..<256 { litLens[i] = 9 }
        for i in 256..<280 { litLens[i] = 7 }
        for i in 280..<288 { litLens[i] = 8 }
        let distLens = [UInt8](repeating: 5, count: 32)
        // Fixed RFC 1951 tables are always valid.
        let lit = try! Huffman.build(lengths: litLens, maxBits: maxBits)
        let dist = try! Huffman.build(lengths: distLens, maxBits: maxBits)
        return (lit, dist)
    }()

    /// Inflates a raw RFC 1951 DEFLATE stream, returning `nil` on corruption or if output exceeds `maxBytes`.
    internal static func inflateRawDeflate(_ bytes: [UInt8], maxBytes: Int) -> [UInt8]? {
        try? inflateRawDeflateThrowing(bytes, maxBytes: maxBytes)
    }

    /// Inflates a raw RFC 1951 DEFLATE `Data`, returning `nil` on corruption or if output exceeds `maxBytes`.
    internal static func inflateRawDeflate(_ data: Data, maxBytes: Int) -> [UInt8]? {
        try? inflateRawDeflateThrowing(Array(data), maxBytes: maxBytes)
    }

    /// Inflates a raw RFC 1951 DEFLATE stream, throwing `InflateError` on error or bomb cap breach.
    internal static func inflateRawDeflateThrowing(_ bytes: [UInt8], maxBytes: Int) throws -> [UInt8] {
        guard maxBytes >= 0 else { throw InflateError.tooLarge }
        var out: [UInt8] = []
        let initialCap = min(min(bytes.count.saturatingDouble, maxBytes), 64 * 1024)
        out.reserveCapacity(initialCap)
        try bytes.withUnsafeBufferPointer { buf in
            var bits = BitReader(base: buf.baseAddress, count: buf.count)
            while true {
                let bfinal = try bits.readBits(1)
                let btype = try bits.readBits(2)
                switch btype {
                case 0:
                    try inflateStored(&bits, out: &out, maxBytes: maxBytes)
                case 1:
                    let (lit, dist) = fixedLitDist
                    try inflateHuffman(&bits, lit: lit, distTable: dist, out: &out, maxBytes: maxBytes)
                case 2:
                    let (lit, dist) = try readDynamicTables(&bits)
                    try inflateHuffman(&bits, lit: lit, distTable: dist, out: &out, maxBytes: maxBytes)
                default:
                    throw InflateError.malformed
                }
                if bfinal != 0 { break }
            }
        }
        return out
    }

    private struct BitReader {
        let base: UnsafePointer<UInt8>?
        let count: Int
        var pos: Int = 0
        var buf: UInt64 = 0
        var len: UInt32 = 0

        @inline(__always)
        mutating func refill() {
            guard let base else { return }
            while len <= 56 && pos < count {
                buf |= UInt64(base[pos]) << UInt64(len)
                pos += 1
                len += 8
            }
        }

        @inline(__always)
        mutating func readBit() throws -> UInt32 {
            if len == 0 {
                guard let base, pos < count else { throw InflateError.malformed }
                buf = UInt64(base[pos])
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
            if len < n {
                refill()
                guard len >= n else { throw InflateError.malformed }
            }
            let val = UInt32(buf & ((UInt64(1) << UInt64(n)) - 1))
            buf >>= UInt64(n)
            len -= n
            return val
        }

        @inline(__always)
        mutating func alignByte() {
            let discard = len & 7
            buf >>= UInt64(discard)
            len -= discard
            let whole = Int(len >> 3)
            pos -= whole
            buf = 0
            len = 0
        }
    }

    private struct Huffman: Sendable {
        /// Packed 9-bit fast LUT: low 12 bits = symbol, bits 12..15 = code length (0 = slow path / invalid).
        var lut: [UInt16]
        var counts: [UInt16]
        var symbols: [UInt16]
        var maxBits: Int

        static func build(lengths: [UInt8], maxBits: Int) throws -> Huffman {
            var counts = [UInt16](repeating: 0, count: maxBits + 1)
            var top = 0
            for rawLen in lengths {
                let l = Int(rawLen)
                if l > maxBits { throw InflateError.malformed }
                if l > 0 {
                    counts[l] += 1
                    if l > top { top = l }
                }
            }
            var left: Int32 = 1
            if maxBits >= 1 {
                for l in 1...maxBits {
                    left = (left << 1) - Int32(counts[l])
                    if left < 0 { throw InflateError.malformed }
                }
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

            // Build 9-bit reversed-bit fast lookup table for codes of length 1...min(top, lutBits).
            let lutSize = 1 << MathDeflate.lutBits
            var lut = [UInt16](repeating: 0, count: lutSize)
            if top >= 1 {
                var code = 0
                var symIdx = 0
                let limit = min(top, MathDeflate.lutBits)
                for l in 1...limit {
                    let c = Int(counts[l])
                    let step = 1 << l
                    for _ in 0..<c {
                        let sym = symbols[symIdx]
                        symIdx += 1
                        // Reverse `l` bits of `code` for LSB-first DEFLATE bit stream.
                        var rev = 0
                        var tmp = code
                        for _ in 0..<l {
                            rev = (rev << 1) | (tmp & 1)
                            tmp >>= 1
                        }
                        let entry = (UInt16(l) << 12) | (sym & 0x0FFF)
                        var idx = rev
                        while idx < lutSize {
                            lut[idx] = entry
                            idx += step
                        }
                        code += 1
                    }
                    code <<= 1
                }
            }
            return Huffman(lut: lut, counts: counts, symbols: symbols, maxBits: top)
        }

        @inline(__always)
        func decode(_ bits: inout BitReader) throws -> UInt16 {
            guard maxBits > 0 else { throw InflateError.malformed }
            if bits.len < 15 {
                bits.refill()
            }
            // Fast path: 9-bit LUT hit.
            let peek = Int(bits.buf & MathDeflate.lutMask)
            let entry = lut[peek]
            let entryLen = UInt32(entry >> 12)
            if entryLen != 0 && entryLen <= bits.len {
                bits.buf >>= UInt64(entryLen)
                bits.len -= entryLen
                return entry & 0x0FFF
            }
            // Slow path: canonical bit-by-bit decode (also handles EOF tail < 9 bits cleanly).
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
            throw InflateError.malformed
        }
    }

    private static func readDynamicTables(_ bits: inout BitReader) throws -> (Huffman, Huffman) {
        let hlit = Int(try bits.readBits(5)) + 257
        let hdist = Int(try bits.readBits(5)) + 1
        let hclen = Int(try bits.readBits(4)) + 4
        guard hlit <= 286 && hdist <= 32 else { throw InflateError.malformed }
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
                guard let prev = lens.last else { throw InflateError.malformed }
                let rep = Int(try bits.readBits(2)) + 3
                guard lens.count + rep <= total else { throw InflateError.malformed }
                for _ in 0..<rep { lens.append(prev) }
            case 17:
                let rep = Int(try bits.readBits(3)) + 3
                guard lens.count + rep <= total else { throw InflateError.malformed }
                for _ in 0..<rep { lens.append(0) }
            case 18:
                let rep = Int(try bits.readBits(7)) + 11
                guard lens.count + rep <= total else { throw InflateError.malformed }
                for _ in 0..<rep { lens.append(0) }
            default:
                throw InflateError.malformed
            }
        }
        guard lens[256] != 0 else { throw InflateError.malformed }
        let lit = try Huffman.build(lengths: Array(lens[0..<hlit]), maxBits: maxBits)
        let dist = try Huffman.build(lengths: Array(lens[hlit..<total]), maxBits: maxBits)
        return (lit, dist)
    }

    @inline(__always)
    private static func reserveCapped(_ out: inout [UInt8], add: Int, maxBytes: Int) throws {
        let (need, overflow) = out.count.addingReportingOverflow(add)
        guard !overflow && need <= maxBytes else { throw InflateError.tooLarge }
        if need > out.capacity {
            let target = min(max(max(out.capacity.saturatingDouble, need), 4096), maxBytes)
            out.reserveCapacity(target)
        }
    }

    private static func inflateStored(_ bits: inout BitReader, out: inout [UInt8], maxBytes: Int) throws {
        bits.alignByte()
        guard let base = bits.base, bits.pos + 4 <= bits.count else { throw InflateError.malformed }
        let len = UInt16(base[bits.pos]) | (UInt16(base[bits.pos + 1]) << 8)
        let nlen = UInt16(base[bits.pos + 2]) | (UInt16(base[bits.pos + 3]) << 8)
        guard len == ~nlen else { throw InflateError.malformed }
        bits.pos += 4
        let count = Int(len)
        guard bits.pos + count <= bits.count else { throw InflateError.malformed }
        try reserveCapped(&out, add: count, maxBytes: maxBytes)
        let slice = UnsafeBufferPointer(start: base.advanced(by: bits.pos), count: count)
        out.append(contentsOf: slice)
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
                guard dsym < 30 else { throw InflateError.malformed }
                let didx = Int(dsym)
                let dist = Int(distBase[didx]) + Int(try bits.readBits(UInt32(distExtra[didx])))
                guard dist > 0 && dist <= out.count else { throw InflateError.malformed }
                try reserveCapped(&out, add: length, maxBytes: maxBytes)
                let start = out.count - dist
                // A slice of out would keep its backing buffer alive while
                // appending and copy the entire prefix for every match.
                // Reading one byte at a time also handles overlaps (RFC 1951).
                for i in 0..<length {
                    out.append(out[start + i])
                }
            } else {
                throw InflateError.malformed
            }
        }
    }
}

private extension Int {
    var saturatingDouble: Int {
        let (val, overflow) = self.multipliedReportingOverflow(by: 2)
        return overflow ? Int.max : val
    }
}
