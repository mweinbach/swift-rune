#if ExrImages && !os(WASI)
import Foundation

extension OpenEXR {
    private struct MSBBits {
        let bytes: ArraySlice<UInt8>
        var at: Int
        var available = 0
        var bits: UInt32 = 0
        var left: Int

        init(_ bytes: ArraySlice<UInt8>, length: Int) throws {
            guard length >= 0, length / 8 + (length % 8 == 0 ? 0 : 1) <= bytes.count else {
                throw invalid("Huffman bit count exceeds input")
            }
            self.bytes = bytes
            at = bytes.startIndex
            left = length
        }

        mutating func read(_ count: Int) throws -> Int {
            guard count <= left else { throw invalid("incomplete Huffman code") }
            while available < count {
                bits = (bits << 8) | UInt32(bytes[at])
                at += 1
                available += 8
            }
            available -= count
            left -= count
            return Int((bits >> available) & ((1 << count) - 1))
        }
    }

    /// The EXR Huffman stream is shared by PIZ wavelets and DWA AC coefficients.
    /// Its canonical codes start at zero for the longest symbols. The last
    /// symbol denotes a run of the previous 16-bit output word.
    static func huffman(_ compressed: ArraySlice<UInt8>, expected: Int) throws -> [UInt16] {
        var reader = Reader(compressed)
        let first = try reader.count(), last = try reader.count()
        let tableBytes = try reader.count(), bitCount = try reader.count()
        _ = try reader.take(4)
        guard first <= last, last <= 65536, tableBytes <= 65537 * 2 else {
            throw invalid("invalid Huffman table bounds")
        }
        var table = try MSBBits(reader.take(tableBytes), length: tableBytes * 8)
        var byLength = [[Int]](repeating: [], count: 59)
        var symbol = first
        while symbol <= last {
            let width = try table.read(6)
            if width >= 59 {
                let skip = width == 63 ? try table.read(8) + 6 : width - 57
                guard skip <= last + 1 - symbol else { throw invalid("invalid Huffman zero span") }
                symbol += skip
            } else {
                if width > 0 { byLength[width].append(symbol) }
                symbol += 1
            }
        }
        guard table.left < 8 else { throw invalid("trailing Huffman table data") }
        var starts = [UInt64](repeating: 0, count: 59)
        var code: UInt64 = 0
        for width in stride(from: 58, through: 1, by: -1) {
            starts[width] = code
            code += UInt64(byLength[width].count)
            guard code <= UInt64(1) << width else { throw invalid("oversubscribed Huffman tree") }
            code >>= 1
        }
        let widths = byLength.indices.filter { !byLength[$0].isEmpty }
        var data = try MSBBits(reader.take(reader.remaining), length: bitCount)
        var words: [UInt16] = []
        words.reserveCapacity(min(expected, 8192))
        while data.left > 0 {
            code = 0
            var consumed = 0
            var found: Int?
            for width in widths {
                while consumed < width {
                    let step = min(16, width - consumed)
                    code = (code << step) | UInt64(try data.read(step))
                    consumed += step
                }
                let offset = code &- starts[width]
                if offset < UInt64(byLength[width].count) {
                    found = byLength[width][Int(offset)]
                    break
                }
            }
            guard let found else { throw invalid("invalid Huffman code") }
            if found == last {
                let count = try data.read(8)
                guard let previous = words.last, count <= expected - words.count else {
                    throw invalid("Huffman run outside output")
                }
                words.append(contentsOf: repeatElement(previous, count: count))
            } else {
                guard words.count < expected else { throw invalid("Huffman stream exceeds output") }
                words.append(UInt16(found))
            }
        }
        guard words.count == expected else { throw invalid("truncated Huffman output") }
        return words
    }

    private static func waveletPair(_ data: inout [UInt16], _ a: Int, _ b: Int, wide: Bool) {
        if wide {
            let delta = data[b]
            data[b] = data[a] &- (delta >> 1)
            data[a] = data[b] &+ delta &- 0x8000
        } else {
            let delta = Int(Int16(bitPattern: data[b]))
            let high = Int(data[a]) + ((delta + 1) >> 1)
            data[a] = UInt16(truncatingIfNeeded: high)
            data[b] = UInt16(truncatingIfNeeded: high - delta)
        }
    }

    /// Undo the 2D Haar pyramid in coarse-to-fine order. A non-power-of-two
    /// section can have an extra row or column at any resolution.
    private static func unfilter(
        _ words: inout [UInt16], start: Int, width: Int, height: Int, step: Int, wide: Bool
    ) {
        var side = 1
        while side <= min(width, height) / 2 { side *= 2 }
        while side > 1 {
            let half = side / 2
            let line = step * width
            for y in stride(from: 0, through: height - side, by: side) {
                for x in stride(from: 0, through: width - half, by: half) {
                    let index = start + line * y + x * step
                    waveletPair(&words, index, index + half * line, wide: wide)
                }
            }
            for y in stride(from: 0, through: height - half, by: half) {
                for x in stride(from: 0, through: width - side, by: side) {
                    let index = start + line * y + x * step
                    waveletPair(&words, index, index + half * step, wide: wide)
                }
            }
            side = half
        }
    }

    static func piz(
        _ bytes: ArraySlice<UInt8>, width: Int, height: Int, channels: [Channel], expected: Int
    ) throws -> [UInt8] {
        var reader = Reader(bytes)
        let low = Int(try reader.little(UInt16.self)), high = Int(try reader.little(UInt16.self))
        guard high < 8192, low < 8192 else { throw invalid("invalid PIZ bitmap") }
        var values: [UInt16] = [0]
        if low <= high {
            for group in low...high {
                let mask = try reader.byte()
                for bit in 0..<8 where mask & (1 << bit) != 0 {
                    if group != 0 || bit != 0 { values.append(UInt16(group * 8 + bit)) }
                }
            }
        }
        let length = try reader.count()
        var words = try huffman(reader.take(length), expected: expected / 2)
        let wide = values.count > 1 << 14
        var start = 0
        var output = [UInt8](repeating: 0, count: expected)
        let line = expected / height
        for channel in channels {
            let n = channel.bytes / 2
            for lane in 0..<n {
                unfilter(&words, start: start + lane, width: width, height: height, step: n, wide: wide)
            }
            for y in 0..<height {
                var dst = y * line + 2 * (start / height)
                for x in 0..<(width * n) {
                    let index = Int(words[start + y * width * n + x])
                    guard index < values.count else { throw invalid("invalid PIZ sample index") }
                    let sample = values[index]
                    output[dst] = UInt8(truncatingIfNeeded: sample)
                    output[dst + 1] = UInt8(sample >> 8)
                    dst += 2
                }
            }
            start += width * height * n
        }
        return output
    }
}
#endif
