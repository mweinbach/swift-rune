#if ExrImages && !os(WASI)
import Foundation

extension OpenEXR {
    private struct Rule {
        let suffix: String
        let type: UInt32
        let scheme: UInt8
        let component: Int?
        let insensitive: Bool
    }

    private static func dwaRules(_ reader: inout Reader) throws -> [Rule] {
        let count = Int(try reader.little(UInt16.self))
        var body = try Reader(reader.take(count - 2))
        var result: [Rule] = []
        while body.remaining > 0 {
            let name = try body.string(upTo: 128)
            let flags = try body.byte()
            let type = try body.byte()
            let csc = Int(flags >> 4)
            let scheme = (flags >> 2) & 3
            guard type <= 2, csc <= 3, scheme < 3 else { throw invalid("invalid DWA channel rule") }
            result.append(Rule(suffix: name, type: UInt32(type), scheme: scheme,
                               component: csc == 0 ? nil : csc - 1, insensitive: flags & 1 != 0))
        }
        return result
    }

    /// DWAA and DWAB share a stream layout. The section either declares
    /// per-channel rules or uses the pre-version-2 suffix conventions.
    private struct DWALayout {
        var groups: [[Int]] = []
        var rules: [UInt8] = []
        var starts: [Int] = []
        var rowSize = 0
        var rawSize = 0
        var rleSize = 0
        var dctCount = 0

        init(channels: [Channel], pixels: Int, width: Int, rules custom: [Rule]?) throws {
            var prefixes: [String] = []
            var colors: [[Int]] = []
            for (i, channel) in channels.enumerated() {
                let split = channel.name.lastIndex(of: ".").map { channel.name.index(after: $0) }
                let end = split ?? channel.name.startIndex
                let prefix = String(channel.name[..<end])
                let suffix = String(channel.name[end...])
                let lower = suffix.lowercased()
                if !prefixes.contains(prefix) {
                    prefixes.append(prefix)
                    colors.append([-1, -1, -1])
                }
                var method: UInt8 = 0
                var component: Int?
                if let custom {
                    for rule in custom where rule.type == channel.type {
                        let matches = rule.insensitive ? lower == rule.suffix.lowercased() : suffix == rule.suffix
                        if matches {
                            method = rule.scheme
                            if let c = rule.component { component = c }
                        }
                    }
                } else if lower == "a" {
                    method = 2
                } else if channel.type != 0 {
                    switch lower {
                    case "r", "red": method = 1; component = 0
                    case "g", "grn", "green": method = 1; component = 1
                    case "b", "blu", "blue": method = 1; component = 2
                    case "y", "by", "ry": method = 1
                    default: break
                    }
                }
                switch method {
                case 1:
                    guard channel.type != 0 else { throw invalid("integer DWA cosine channel") }
                    dctCount += 1
                    if let component, let index = prefixes.firstIndex(of: prefix) { colors[index][component] = i }
                case 2: rleSize += channel.bytes * pixels
                default: rawSize += channel.bytes * pixels
                }
                rules.append(method)
                starts.append(rowSize)
                rowSize += width * channel.bytes
            }
            var seen = Set<Int>()
            for group in colors where !group.contains(-1) {
                groups.append(group)
                seen.formUnion(group)
            }
            for i in channels.indices where rules[i] == 1 && !seen.contains(i) { groups.append([i]) }
        }
    }

    static func dwa(
        _ bytes: ArraySlice<UInt8>, width: Int, height: Int, channels: [Channel], expected: Int
    ) throws -> [UInt8] {
        var reader = Reader(bytes)
        func size() throws -> Int {
            guard let value = Int(exactly: try reader.little(UInt64.self)) else {
                throw invalid("DWA section length overflow")
            }
            return value
        }
        let version = try size()
        let rawSize = try size(), rawBytes = try size()
        let acBytes = try size(), dcBytes = try size(), rleBytes = try size()
        let rleTokens = try size(), rleSize = try size()
        let acCount = try size(), dcCount = try size(), acCompression = try size()
        let rules = version < 2 ? nil : try dwaRules(&reader)
        let pixels = width * height
        let layout = try DWALayout(channels: channels, pixels: pixels, width: width, rules: rules)
        let columns = 1 + (width - 1) / 8, rows = 1 + (height - 1) / 8
        let blocks = columns * rows
        guard acCompression <= 1, dcCount == blocks * layout.dctCount, acCount >= dcCount,
              acCount <= (try product(dcCount, 63)), rawSize == layout.rawSize,
              rleSize == layout.rleSize, rleTokens <= (try product(rleSize, 2)),
              acCount <= Int.max / 2, rleTokens <= Int.max / 2 else {
            throw invalid("DWA section sizes disagree with channel layout")
        }
        let rawSection = try reader.take(rawBytes)
        let acSection = try reader.take(acBytes)
        let dcSection = try reader.take(dcBytes)
        let rleSection = try reader.take(rleBytes)
        func words(_ bytes: [UInt8]) -> [UInt16] {
            bytes.withUnsafeBytes { $0.bindMemory(to: UInt16.self).map { UInt16(littleEndian: $0) } }
        }
        let unknown = rawSize == 0 ? [] : try inflate(rawSection, expected: rawSize)
        let ac: [UInt16]
        if acCount == 0 {
            ac = []
        } else if acCompression == 0 {
            ac = try huffman(acSection, expected: acCount)
        } else {
            ac = try words(inflate(acSection, expected: acCount * 2))
        }
        let dc = dcCount == 0 ? [] : try words(unshuffle(inflate(dcSection, expected: dcCount * 2)))
        let plane = rleSize == 0 ? [] : try unpackRLE(inflate(rleSection, expected: rleTokens)[...], expected: rleSize)
        var output = [UInt8](repeating: 0, count: expected)
        // Non-DCT data is channel-major. RLE also separates sample byte planes.
        var unknownPos = 0, rlePos = 0
        for (index, channel) in channels.enumerated() where layout.rules[index] != 1 {
            let rle = layout.rules[index] == 2
            for y in 0..<height {
                var dst = layout.starts[index] + y * layout.rowSize
                for x in 0..<width {
                    let sample = y * width + x
                    for lane in 0..<channel.bytes {
                        output[dst] = rle ? plane[rlePos + lane * pixels + sample]
                            : unknown[unknownPos + sample * channel.bytes + lane]
                        dst += 1
                    }
                }
            }
            if rle { rlePos += pixels * channel.bytes } else { unknownPos += pixels * channel.bytes }
        }
        var acPos = 0, dcPos = 0
        for group in layout.groups {
            let linked = group.count == 3
            var block = [[Float]](repeating: [], count: group.count)
            for n in 0..<blocks {
                // DC is planar, AC is interleaved by 8×8 block. Decode directly
                // into the final section so scratch stays bounded per block.
                for component in group.indices {
                    block[component] = try inverseDCT(dc[dcPos + blocks * component + n], ac: ac, at: &acPos)
                }
                let left = (n % columns) * 8, top = (n / columns) * 8
                for y in 0..<min(8, height - top) {
                    for x in 0..<min(8, width - left) {
                        let k = y * 8 + x
                        let luma = block[0][k]
                        let u = linked ? block[1][k] : 0
                        let v = linked ? block[2][k] : 0
                        let rgb = SIMD3(luma + 1.5747 * v, luma - 0.1873 * u - 0.4682 * v, luma + 1.8556 * u)
                        for (c, index) in group.enumerated() {
                            let channel = channels[index]
                            let dest = layout.starts[index] + layout.rowSize * (top + y) + channel.bytes * (left + x)
                            var sample = f32ToF16Bits(rgb[c])
                            if linked || !channel.linear { sample = linearHalf(sample) }
                            let bits = channel.type == 1 ? UInt32(sample) : f16BitsToF32(sample).bitPattern
                            for i in 0..<channel.bytes {
                                output[dest + i] = UInt8(truncatingIfNeeded: bits >> (8 * i))
                            }
                        }
                    }
                }
            }
            dcPos += blocks * group.count
        }
        guard acPos == ac.count else { throw invalid("unconsumed DWA AC words") }
        return output
    }

    private static func linearHalf(_ sample: UInt16) -> UInt16 {
        let signed = f16BitsToF32(sample)
        guard signed.isFinite else { return 0 }
        let x = abs(signed)
        let value: Float = x <= 1 ? pow(x, 2.2) : pow(9.0250133, x - 1)
        return f32ToF16Bits(signed < 0 ? -value : value)
    }

    private static let zigzag = (0...14).flatMap { diagonal -> [Int] in
        let columns = max(0, diagonal - 7)...min(7, diagonal)
        let cells = columns.map { (diagonal - $0) * 8 + $0 }
        return diagonal % 2 == 0 ? cells : cells.reversed()
    }

    private static func inverseDCT(_ dc: UInt16, ac: [UInt16], at index: inout Int) throws -> [Float] {
        var values = [Float](repeating: 0, count: 64)
        values[0] = f16BitsToF32(dc)
        var k = 1, constant = true
        while k < 64 {
            guard index < ac.count else { throw invalid("truncated DWA coefficient run") }
            let word = ac[index]
            index += 1
            if word & 0xff00 == 0xff00 {
                let skip = Int(word & 255)
                k += skip == 0 ? 64 : skip
            } else {
                values[zigzag[k]] = f16BitsToF32(word)
                constant = false
                k += 1
            }
        }
        if constant { return [Float](repeating: values[0] * 0.3535536 * 0.3535536, count: 64) }
        for step in [1, 8] {
            for line in 0..<8 {
                let start = line * (step == 1 ? 8 : 1)
                var a = SIMD8<Float>()
                for i in 0..<8 { a[i] = values[start + step * i] }
                // Split even and odd harmonics. The halves share the even
                // contribution and mirror the odd frequencies around x=3.5.
                let c = cosine
                let e0 = c[4] * (a[0] + a[4])
                let e1 = c[4] * (a[0] - a[4])
                let e2 = c[2] * a[2] + c[6] * a[6]
                let e3 = c[6] * a[2] - c[2] * a[6]
                let even = SIMD4(e0 + e2, e1 + e3, e1 - e3, e0 - e2)
                var odd = SIMD4<Float>()
                odd[0] = c[1] * a[1] + c[3] * a[3] + c[5] * a[5] + c[7] * a[7]
                odd[1] = c[3] * a[1] - c[7] * a[3] - c[1] * a[5] - c[5] * a[7]
                odd[2] = c[5] * a[1] - c[1] * a[3] + c[7] * a[5] + c[3] * a[7]
                odd[3] = c[7] * a[1] - c[5] * a[3] + c[3] * a[5] - c[1] * a[7]
                for i in 0..<4 {
                    values[start + i * step] = even[i] + odd[i]
                    values[start + (7 - i) * step] = even[i] - odd[i]
                }
            }
        }
        return values
    }

    // DWA uses the historical five-decimal value of π in its basis.
    private static let cosine: [Float] = (0..<8).map { 0.5 * cos(Float($0) * 3.14159 / 16) }
}
#endif
