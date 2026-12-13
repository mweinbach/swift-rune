/// RFC 8878 decoder for KTX2 supercompression scheme 2, including concatenated
/// and skippable frames. The caller supplies the checked compressed texture
/// byte count. A frame's content size is never an allocation request.
enum KTX2Zstd {
    static func error(_ reason: String) -> ImageError { ImageError("KTX2 zstd: " + reason) }

    struct Input {
        var bytes: ArraySlice<UInt8>

        init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }

        mutating func take(_ count: Int, _ reason: String) throws -> ArraySlice<UInt8> {
            guard count >= 0 && count <= bytes.count else { throw error(reason) }
            defer { bytes = bytes.dropFirst(count) }
            return bytes.prefix(count)
        }

        mutating func byte(_ reason: String) throws -> Int {
            guard let value = bytes.popFirst() else { throw error(reason) }
            return Int(value)
        }

        mutating func number(_ size: Int, _ reason: String) throws -> UInt64 {
            var result: UInt64 = 0
            for (index, byte) in try take(size, reason).enumerated() {
                result |= UInt64(byte) << (index * 8)
            }
            return result
        }
    }

    private struct Frame {
        var huffman: Huffman?
        var literalTable: FSE?
        var offsetTable: FSE?
        var matchTable: FSE?
        var recent = (1, 4, 8)

        mutating func literals(_ input: inout Input, limit: Int, into output: inout [UInt8]) throws {
            output.removeAll(keepingCapacity: true)
            let first = try input.byte("empty compressed block")
            let type = first & 3
            let format = (first >> 2) & 3
            if type <= 1 {
                let extra = [0, 1, 0, 2][format]
                let size = try Int(input.number(extra, "truncated literals header"))
                let count = extra == 0 ? first >> 3 : (size << 4) | (first >> 4)
                guard count <= limit else { throw error("literals exceed block limit") }
                if type == 0 {
                    output.append(contentsOf: try input.take(count, "truncated raw literals"))
                } else {
                    let value = try input.byte("truncated RLE literal")
                    output.append(contentsOf: repeatElement(UInt8(value), count: count))
                }
                return
            }

            let width = [10, 10, 14, 18][format]
            let sizes = try input.number([2, 2, 3, 4][format], "truncated compressed literals header")
            let combined = (sizes << 4) | UInt64(first >> 4)
            let count = Int(combined & ((1 << width) - 1))
            let length = Int(combined >> width)
            guard count <= limit else { throw error("compressed literals exceed block limit") }
            var payload = try Input(input.take(length, "truncated compressed literals"))
            if type == 2 { huffman = try Huffman(&payload) }
            guard let table = huffman else { throw error("treeless literals without previous Huffman table") }
            output.reserveCapacity(count)
            if format == 0 {
                try table.decode(payload.bytes, to: &output, count: count)
                return
            }
            let jump = try (0..<3).map { _ in Int(try payload.number(2, "truncated 4-stream jump table")) }
            let chunk = (count + 3) / 4
            guard count >= chunk * 3 else { throw error("invalid 4-stream literal length") }
            for length in jump {
                let stream = try payload.take(length, "4-stream jump table out of bounds")
                try table.decode(stream, to: &output, count: chunk)
            }
            try table.decode(payload.bytes, to: &output, count: count - 3 * chunk)
        }

        private static func table(
            _ input: inout Input, mode: Int, previous: FSE?,
            predefined: [Int], precision: Int, maxSymbol: Int, maxPrecision: Int
        ) throws -> FSE {
            switch mode & 3 {
            case 0:
                return try FSE(predefined, precision: precision)
            case 1:
                let symbol = try input.byte("truncated RLE sequence table")
                guard symbol <= maxSymbol else { throw error("RLE sequence symbol out of range") }
                return FSE(repeating: symbol)
            case 2:
                return try FSE(&input, maxSymbol: maxSymbol, maxPrecision: maxPrecision)
            default:
                guard let previous else { throw error("repeat sequence table without previous table") }
                return previous
            }
        }

        private mutating func offset(_ value: UInt64, literalLength: Int) throws -> Int {
            if value > 3 {
                guard let distance = Int(exactly: value - 3) else { throw error("match offset out of window") }
                recent = (distance, recent.0, recent.1)
            } else {
                switch Int(value) + (literalLength == 0 ? 1 : 0) {
                case 1: break
                case 2: recent = (recent.1, recent.0, recent.2)
                case 3: recent = (recent.2, recent.0, recent.1)
                default:
                    guard recent.0 > 1 else { throw error("zero repeat offset") }
                    recent = (recent.0 - 1, recent.0, recent.1)
                }
            }
            return recent.0
        }

        mutating func sequences(
            _ input: inout Input, literals: [UInt8], frameStart: Int, window: Int,
            limit: Int, into output: inout [UInt8]
        ) throws {
            let header = try input.byte("missing sequences section")
            let count: Int
            switch header {
            case 0...127: count = header
            case 128...254: count = try (header - 128) * 256 + input.byte("truncated sequence count")
            default: count = try 0x7f00 + Int(input.number(2, "truncated sequence count"))
            }
            if count == 0 {
                guard literals.count <= limit - output.count else { throw error("decompressed output exceeds limit") }
                output.append(contentsOf: literals)
                return
            }
            let modes = try input.byte("missing sequence compression modes")
            guard modes & 3 == 0 else { throw error("non-zero reserved sequence mode bits") }
            let ll = try Self.table(&input, mode: modes >> 6, previous: literalTable,
                                    predefined: predefinedLiteralLengths, precision: 6, maxSymbol: 35, maxPrecision: 9)
            let of = try Self.table(&input, mode: modes >> 4, previous: offsetTable,
                                    predefined: predefinedOffsets, precision: 5, maxSymbol: 31, maxPrecision: 8)
            let ml = try Self.table(&input, mode: modes >> 2, previous: matchTable,
                                    predefined: predefinedMatchLengths, precision: 6, maxSymbol: 52, maxPrecision: 9)
            (literalTable, offsetTable, matchTable) = (ll, of, ml)
            var stream = try ReverseBits(input.bytes)
            var llState = try stream.read(ll.precision)
            var ofState = try stream.read(of.precision)
            var mlState = try stream.read(ml.precision)
            var cursor = 0
            for i in 0..<count {
                let lit = try ll.entry(llState)
                let off = try of.entry(ofState)
                let match = try ml.entry(mlState)
                let distanceCode = (UInt64(1) << off.symbol) + UInt64(try stream.read(off.symbol))
                let matchLength = try matchBase[match.symbol] + stream.read(matchBits[match.symbol])
                let literalLength = try literalBase[lit.symbol] + stream.read(literalBits[lit.symbol])
                if i + 1 < count {
                    llState = try lit.next(&stream)
                    mlState = try match.next(&stream)
                    ofState = try off.next(&stream)
                }
                let distance = try offset(distanceCode, literalLength: literalLength)
                guard literalLength <= literals.count - cursor else { throw error("literals exhausted") }
                guard literalLength + matchLength <= limit - output.count else {
                    throw error("decompressed output exceeds limit")
                }
                output.append(contentsOf: literals[cursor..<(cursor + literalLength)])
                cursor += literalLength
                guard distance <= output.count - frameStart && distance <= window else {
                    throw error("match offset out of window")
                }
                // Overlapping copies deliberately refer to bytes already emitted by this match.
                let start = output.count - distance
                for j in 0..<matchLength {
                    let byte = output[start + j]
                    output.append(byte)
                }
            }
            guard stream.remaining == 0 else { throw error("trailing bits in sequence bitstream") }
            guard literals.count - cursor <= limit - output.count else {
                throw error("decompressed output exceeds limit")
            }
            output.append(contentsOf: literals[cursor...])
        }
    }

    static func decompress(_ bytes: [UInt8], maxOutput: Int) throws -> [UInt8] {
        var input = Input(bytes[...])
        var output: [UInt8] = []
        var literals: [UInt8] = []
        var sawFrame = false
        guard maxOutput >= 0 else { throw error("negative output limit") }
        while !input.bytes.isEmpty {
            let magic = try input.number(4, "truncated frame magic")
            if (0x184d_2a50...0x184d_2a5f).contains(magic) {
                let skipped = try input.number(4, "truncated skippable frame")
                guard skipped <= input.bytes.count else { throw error("truncated skippable frame body") }
                input.bytes = input.bytes.dropFirst(Int(skipped))
                continue
            }
            guard magic == 0xfd2f_b528 else { throw error("invalid zstd magic") }
            sawFrame = true
            let descriptor = try input.byte("truncated frame header descriptor")
            guard descriptor & 0x18 == 0 else { throw error("reserved frame header bit set") }
            let single = descriptor & 32 != 0
            var window = 0
            if !single {
                let encoded = try input.byte("truncated window descriptor")
                let base = UInt64(1) << (10 + (encoded >> 3))
                let requested = base + (base >> 3) * UInt64(encoded & 7)
                window = Int(min(requested, 128 * 1024 * 1024))
            }
            let dictionaryBytes = [0, 1, 2, 4][descriptor & 3]
            guard try input.number(dictionaryBytes, "truncated dictionary id") == 0 else {
                throw error("external zstd dictionaries are unsupported")
            }
            let start = output.count
            let length = [single ? 1 : 0, 2, 4, 8][descriptor >> 6]
            var expected: Int?
            if length > 0 {
                let size = try input.number(length, "truncated content size") + (length == 2 ? 256 : 0)
                guard size <= maxOutput - start else { throw error("declared frame content size exceeds limit") }
                expected = Int(size)
                if single { window = max(1, Int(size)) }
                output.reserveCapacity(start + min(Int(size), 64 * 1024))
            }
            let end = expected.map { start + $0 } ?? maxOutput
            let blockCap = min(128 * 1024, window)
            var state = Frame()
            while true {
                let header = Int(try input.number(3, "truncated block header"))
                let size = header >> 3
                guard size <= blockCap else { throw error("block size exceeds RFC 8878 limit") }
                switch (header >> 1) & 3 {
                case 0, 1:
                    guard size <= end - output.count else { throw error("decompressed output exceeds limit") }
                    if header & 2 == 0 {
                        output.append(contentsOf: try input.take(size, "truncated raw block"))
                    } else {
                        let value = try input.byte("truncated RLE block")
                        output.append(contentsOf: repeatElement(UInt8(value), count: size))
                    }
                case 2:
                    var block = try Input(input.take(size, "truncated compressed block"))
                    let available = min(blockCap, end - output.count)
                    try state.literals(&block, limit: available, into: &literals)
                    try state.sequences(&block, literals: literals, frameStart: start, window: window,
                                        limit: output.count + available, into: &output)
                default:
                    throw error("reserved block type")
                }
                if header & 1 != 0 { break }
            }
            if let expected, output.count - start != expected { throw error("decompressed frame size mismatch") }
            if descriptor & 4 != 0 {
                let checksum = try input.number(4, "truncated content checksum")
                guard checksum == xxh64(output[start...]) & 0xffff_ffff else { throw error("content checksum mismatch") }
            }
        }
        guard sawFrame else { throw error("empty zstd stream") }
        return output
    }

    /// XXH64 with seed zero, as required for Zstandard frame checksums.
    static func xxh64(_ data: ArraySlice<UInt8>) -> UInt64 {
        let p1: UInt64 = 0x9e37_79b1_85eb_ca87
        let p2: UInt64 = 0xc2b2_ae3d_27d4_eb4f
        let p3: UInt64 = 0x1656_67b1_9e37_79f9
        let p4: UInt64 = 0x85eb_ca77_c2b2_ae63
        let p5: UInt64 = 0x27d4_eb2f_1656_67c5
        func rotate(_ word: UInt64, _ n: Int) -> UInt64 {
            (word << n) | (word >> (64 - n))
        }
        func round(_ state: UInt64, _ word: UInt64) -> UInt64 {
            rotate(state &+ (word &* p2), 31) &* p1
        }
        return data.withUnsafeBytes { raw in
            func word(_ i: Int) -> UInt64 {
                UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt64.self))
            }
            var i = 0
            var h = p5
            if raw.count >= 32 {
                var a = p1 &+ p2, b = p2, c = UInt64(0), d = UInt64(0) &- p1
                while i <= raw.count - 32 {
                    a = round(a, word(i))
                    b = round(b, word(i + 8))
                    c = round(c, word(i + 16))
                    d = round(d, word(i + 24))
                    i += 32
                }
                h = rotate(a, 1) &+ rotate(b, 7) &+ rotate(c, 12) &+ rotate(d, 18)
                for lane in [a, b, c, d] { h = (h ^ round(0, lane)) &* p1 &+ p4 }
            }
            h &+= UInt64(raw.count)
            while i <= raw.count - 8 {
                h = rotate(h ^ round(0, word(i)), 27) &* p1 &+ p4
                i += 8
            }
            if i <= raw.count - 4 {
                let tail = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self))
                h = rotate(h ^ (UInt64(tail) &* p1), 23) &* p2 &+ p3
                i += 4
            }
            while i < raw.count {
                h = rotate(h ^ (UInt64(raw[i]) &* p5), 11) &* p1
                i += 1
            }
            h = (h ^ (h >> 33)) &* p2
            h = (h ^ (h >> 29)) &* p3
            return h ^ (h >> 32)
        }
    }
}
