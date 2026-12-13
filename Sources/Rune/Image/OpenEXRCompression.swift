#if ExrImages && !os(WASI)
import Foundation

extension OpenEXR {
    static func unpack(
        method: UInt8, bytes: ArraySlice<UInt8>, width: Int, height: Int,
        channels: [Channel], expected: Int
    ) throws -> [UInt8] {
        switch method {
        case 0: throw invalid("incorrect uncompressed chunk size")
        case 1: return try unshuffle(unpackRLE(bytes, expected: expected))
        case 2, 3: return try unshuffle(inflate(bytes, expected: expected))
        case 4: return try piz(bytes, width: width, height: height, channels: channels, expected: expected)
        case 5: return try pxr24(bytes, width: width, height: height, channels: channels, expected: expected)
        case 6, 7: return try b44(bytes, width: width, height: height, channels: channels, expected: expected)
        case 8, 9: return try dwa(bytes, width: width, height: height, channels: channels, expected: expected)
        default: throw invalid("unsupported compression method")
        }
    }

    static func unpackRLE(_ bytes: ArraySlice<UInt8>, expected: Int) throws -> [UInt8] {
        var reader = Reader(bytes)
        var result: [UInt8] = []
        result.reserveCapacity(min(16_384, expected))
        while reader.remaining != 0 {
            let control = Int(Int8(bitPattern: try reader.byte()))
            let n = control < 0 ? -control : control + 1
            guard n <= expected - result.count else { throw invalid("RLE expansion exceeds chunk") }
            if control < 0 {
                result.append(contentsOf: try reader.take(n))
            } else {
                result.append(contentsOf: repeatElement(try reader.byte(), count: n))
            }
        }
        guard result.count == expected else { throw invalid("incomplete RLE data") }
        return result
    }

    static func inflate(_ bytes: ArraySlice<UInt8>, expected: Int) throws -> [UInt8] {
        guard bytes.count >= 6 else { throw invalid("truncated zlib data") }
        let cm = bytes[bytes.startIndex], flags = bytes[bytes.startIndex + 1]
        guard cm & 15 == 8, cm >> 4 <= 7, flags & 0x20 == 0,
              ((Int(cm) << 8) | Int(flags)) % 31 == 0 else { throw invalid("invalid zlib header") }
        var result: [UInt8] = []
        do {
            let deflated = Array(bytes.dropFirst(2).dropLast(4))
            let end = try ImageGzip.inflateRawDeflate(deflated, out: &result, maxBytes: expected)
            guard result.count == expected, end == deflated.count else { throw invalid("invalid compressed length") }
        } catch {
            throw invalid("malformed zlib stream")
        }
        let checksum = bytes.suffix(4).reduce(UInt32(0)) { ($0 << 8) + UInt32($1) }
        var a: UInt32 = 1, b: UInt32 = 0
        for start in stride(from: 0, to: result.count, by: 5552) {
            for v in result[start..<min(result.count, start + 5552)] {
                a += UInt32(v)
                b += a
            }
            a %= 65521
            b %= 65521
        }
        guard checksum == b << 16 | a else { throw invalid("zlib checksum mismatch") }
        return result
    }

    /// Restore the EXR byte predictor while interleaving the even and odd lanes.
    static func unshuffle(_ data: [UInt8]) -> [UInt8] {
        let middle = data.count / 2 + data.count % 2
        return [UInt8](unsafeUninitializedCapacity: data.count) { buffer, initialized in
            var previous: UInt8 = 128
            for (i, delta) in data.enumerated() {
                previous = previous &+ delta &- 128
                buffer[i < middle ? 2 * i : 2 * (i - middle) + 1] = previous
            }
            initialized = data.count
        }
    }

    private static func pxr24(
        _ bytes: ArraySlice<UInt8>, width: Int, height: Int, channels: [Channel], expected: Int
    ) throws -> [UInt8] {
        // Each scanline is differenced and separated into big-endian byte planes.
        // Floats omit the low byte of their mantissa, HALF and UINT are lossless.
        let count = expected - width * height * channels.filter { $0.type == 2 }.count
        let planes = try inflate(bytes, expected: count)
        var output = [UInt8]()
        output.reserveCapacity(expected)
        var start = 0
        for _ in 0..<height {
            for channel in channels {
                let n = channel.type == 2 ? 3 : channel.bytes
                var total: UInt32 = 0
                for x in 0..<width {
                    var delta: UInt32 = 0
                    for i in 0..<n { delta = (delta << 8) | UInt32(planes[start + x + width * i]) }
                    total &+= n == 3 ? delta << 8 : delta
                    for i in 0..<channel.bytes { output.append(UInt8(truncatingIfNeeded: total >> (8 * i))) }
                }
                start += n * width
            }
        }
        return output
    }

    private static func b44(
        _ bytes: ArraySlice<UInt8>, width: Int, height: Int, channels: [Channel], expected: Int
    ) throws -> [UInt8] {
        let rowBytes = expected / height
        var output = [UInt8](repeating: 0, count: expected)
        var reader = Reader(bytes)
        var channelStart = 0
        for channel in channels {
            let line = width * channel.bytes
            defer { channelStart += line }
            if channel.type != 1 {
                for y in 0..<height {
                    let start = channelStart + y * rowBytes
                    output.replaceSubrange(start..<(start + line), with: try reader.take(line))
                }
                continue
            }
            // The first value is exact. The remaining 15 six-bit deltas run
            // down the first column, then left to right by column.
            for top in stride(from: 0, to: height, by: 4) {
                for left in stride(from: 0, to: width, by: 4) {
                    let base = try UInt16(reader.byte()) << 8 | UInt16(reader.byte())
                    let control = try reader.byte()
                    var block = SIMD16<UInt16>(repeating: base)
                    let shift = Int(control >> 2)
                    if shift < 13 {
                        var word = Int(control & 3), available = 2
                        for i in 1..<16 {
                            if available < 6 {
                                word = (word << 8) | Int(try reader.byte())
                                available += 8
                            }
                            available -= 6
                            let delta = ((word >> available) & 63) - 32
                            word &= (1 << available) - 1
                            block[i] = block[i < 4 ? i - 1 : i - 4] &+ UInt16(truncatingIfNeeded: delta << shift)
                        }
                    }
                    for dx in 0..<min(4, width - left) {
                        for dy in 0..<min(4, height - top) {
                            let signed = block[dx * 4 + dy]
                            var value = signed & 0x8000 != 0 ? signed & 0x7fff : ~signed
                            if channel.linear {
                                let x = f16BitsToF32(value)
                                value = x.isFinite && x >= 0 ? f32ToF16Bits(8 * log(x)) : 0
                            }
                            let dest = channelStart + rowBytes * (top + dy) + 2 * (left + dx)
                            output[dest] = UInt8(truncatingIfNeeded: value)
                            output[dest + 1] = UInt8(value >> 8)
                        }
                    }
                }
            }
        }
        guard reader.remaining == 0 else { throw invalid("trailing B44 data") }
        return output
    }
}
#endif
