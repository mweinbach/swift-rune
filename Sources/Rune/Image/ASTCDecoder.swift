/// 2D ASTC LDR. Invalid encodings produce the ASTC error color. Weight and
/// endpoint buffers are bounded by the specification and reused across blocks.
struct ASTCDecoder {
    private typealias Color = SIMD4<UInt8>
    private typealias Sequence = ASTCIntegerSequence
    private static let error = Color(255, 0, 255, 255)
    private var colors = [UInt8](repeating: 0, count: 18)
    private var weights = [UInt8](repeating: 0, count: 64)
    private var endpoints = [(Color, Color)](repeating: (.zero, .zero), count: 4)

    private struct Mode {
        let width: Int
        let height: Int
        let range: Int
        let planes: Int

        init?(_ bits: Int) {
            guard bits & 15 != 0 else { return nil }
            let a = (bits >> 5) & 3
            let b = (bits >> 7) & 3
            var high = bits & 512 != 0
            var dual = bits & 1024 != 0
            let r: Int
            if bits & 3 == 0 {
                r = ((bits >> 2) & 3) * 2 + ((bits >> 4) & 1)
                switch b {
                case 0: (width, height) = (12, a + 2)
                case 1: (width, height) = (a + 2, 12)
                case 2:
                    (width, height) = (a + 6, ((bits >> 9) & 3) + 6)
                    high = false
                    dual = false
                default:
                    guard a <= 1 else { return nil }
                    (width, height) = a == 0 ? (6, 10) : (10, 6)
                }
            } else {
                r = (bits & 3) * 2 + ((bits >> 4) & 1)
                switch (bits >> 2) & 3 {
                case 0: (width, height) = (b + 4, a + 2)
                case 1: (width, height) = (b + 8, a + 2)
                case 2: (width, height) = (a + 2, b + 8)
                default: (width, height) = b < 2 ? (a + 2, b + 6) : (b, a + 2)
                }
            }
            range = r - 2 + (high ? 6 : 0)
            planes = dual ? 2 : 1
        }
    }

    /// Select the highest-scoring partition, keeping the first on a tie.
    private struct Partitions {
        let count: Int
        private var offset = SIMD4<Int>()
        private var stepX = SIMD4<Int>()
        private var stepY = SIMD4<Int>()

        init(_ seed: Int, count: Int, small: Bool) {
            self.count = count
            guard count > 1 else { return }
            let s = seed + 1024 * (count - 1)
            var p = UInt32(s)
            p ^= p >> 15
            p &-= p << 17
            p &+= p << 7
            p &+= p << 4
            p ^= p >> 5
            p &+= p << 16
            p ^= p >> 7
            p ^= p >> 3
            p ^= p << 6
            p ^= p >> 17
            let u = s & 2 == 0 ? 5 : 4
            let v = count == 3 ? 6 : 5
            let scale = small ? 2 : 1
            for i in 0..<count {
                let x = Int((p >> (8 * i)) & 15)
                let y = Int((p >> (8 * i + 4)) & 15)
                stepX[i] = ((x * x) >> (s & 1 == 0 ? v : u)) * scale
                stepY[i] = ((y * y) >> (s & 1 == 0 ? u : v)) * scale
                offset[i] = Int((p >> (14 - i * 4)) & 63)
            }
        }

        func select(x: Int, y: Int) -> Int {
            guard count > 1 else { return 0 }
            var index = 0, score = -1
            for i in 0..<count {
                let n = (stepX[i] * x + stepY[i] * y + offset[i]) & 63
                if n > score { index = i; score = n }
            }
            return index
        }
    }

    private func endpointPair(_ mode: Int, _ start: Int) -> (Color, Color) {
        func value(_ i: Int) -> Int { Int(colors[start + i]) }
        func rgba(_ r: Int, _ g: Int, _ b: Int, _ a: Int = 255) -> Color {
            Color(UInt8(clamping: r), UInt8(clamping: g), UInt8(clamping: b), UInt8(clamping: a))
        }
        func gray(_ l: Int, _ a: Int = 255) -> Color { rgba(l, l, l, a) }
        // Signed delta endpoint packing moves bit 7 to the base, then sign-extends bit 5.
        func signed(_ index: Int) -> (Int, Int) {
            let a = value(index + 1)
            let base = (value(index) >> 1) | (a & 128)
            let delta = ((a >> 1) & 63) - (a & 64)
            return (base, base + delta)
        }
        func blue(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> Color {
            rgba((r + b) >> 1, (g + b) >> 1, b, a)
        }
        switch mode {
        case 0: return (gray(value(0)), gray(value(1)))
        case 1:
            let l = (value(0) >> 2) | (value(1) & 192)
            return (gray(l), gray(l + (value(1) & 63)))
        case 4: return (gray(value(0), value(2)), gray(value(1), value(3)))
        case 5:
            let (l0, l1) = signed(0), (a0, a1) = signed(2)
            return (gray(l0, a0), gray(l1, a1))
        case 6, 10:
            let r = value(0), g = value(1), b = value(2), scale = value(3)
            let a0 = mode == 10 ? value(4) : 255
            let a1 = mode == 10 ? value(5) : 255
            return (rgba((r * scale) >> 8, (g * scale) >> 8, (b * scale) >> 8, a0), rgba(r, g, b, a1))
        case 8, 9, 12, 13:
            func pair(_ i: Int) -> (Int, Int) {
                mode & 1 != 0 ? signed(i) : (value(i), value(i + 1))
            }
            let (r0, r1) = pair(0), (g0, g1) = pair(2), (b0, b1) = pair(4)
            let (a0, a1) = mode >= 12 ? pair(6) : (255, 255)
            if r1 + g1 + b1 < r0 + g0 + b0 {
                return (blue(r1, g1, b1, a1), blue(r0, g0, b0, a0))
            }
            return (rgba(r0, g0, b0, a0), rgba(r1, g1, b1, a1))
        default: return (Self.error, Self.error)
        }
    }

    private static func interpolate(_ a: UInt8, _ b: UInt8, _ w: Int, srgb: Bool) -> UInt8 {
        let lo = Int(a) * 256 + (srgb ? 128 : Int(a))
        let hi = Int(b) * 256 + (srgb ? 128 : Int(b))
        let v = (lo * (64 - w) + hi * w + 32) >> 6
        return UInt8(srgb ? v >> 8 : (v * 255 + 32768) >> 16)
    }

    private static func solid(_ block: TextureBlock, srgb: Bool) -> Color {
        guard block.bits(9, 3) == 6 else { return error }
        if block.low >> 12 != UInt64.max >> 12 {
            guard block.bits(12, 13) < block.bits(25, 13),
                  block.bits(38, 13) < block.bits(51, 13) else { return error }
        }
        var color = Color()
        for channel in 0..<4 {
            let n = block.bits(64 + 16 * channel, 16)
            color[channel] = UInt8(srgb && channel < 3 ? n >> 8 : (n * 255 + 32768) >> 16)
        }
        return color
    }

    /// Bilinear infill in the spec's 4.4 fixed-point grid coordinates.
    private func sampleWeights(_ mode: Mode, s: Int, t: Int) -> (Int, Int) {
        let js = min(mode.width - 1, s >> 4), jt = min(mode.height - 1, t >> 4)
        let right = min(js + 1, mode.width - 1)
        let bottom = min(jt + 1, mode.height - 1)
        let fs = s & 15, ft = t & 15
        let w11 = (fs * ft + 8) >> 4
        let w10 = ft - w11, w01 = fs - w11, w00 = 16 + w11 - fs - ft
        func value(_ x: Int, _ y: Int, _ plane: Int) -> Int {
            Int(weights[(y * mode.width + x) * mode.planes + plane])
        }
        func sample(_ p: Int) -> Int {
            let topSum = w00 * value(js, jt, p) + w01 * value(right, jt, p)
            let bottomSum = w10 * value(js, bottom, p) + w11 * value(right, bottom, p)
            return (topSum + bottomSum + 8) >> 4
        }
        let a = sample(0)
        return (a, mode.planes == 2 ? sample(1) : a)
    }

    mutating func decode(_ block: TextureBlock, width: Int, height: Int, srgb: Bool, into out: inout [SIMD4<UInt8>]) {
        if block.bits(0, 9) == 0x1fc {
            let color = Self.solid(block, srgb: srgb)
            for i in out.indices { out[i] = color }
            return
        }
        guard let mode = Mode(block.bits(0, 11)), mode.width <= width, mode.height <= height,
              decodeGrid(block, width: width, height: height, mode: mode, srgb: srgb, into: &out) else {
            for i in out.indices { out[i] = Self.error }
            return
        }
    }

    private mutating func decodeGrid(_ block: TextureBlock, width: Int, height: Int, mode: Mode,
                                     srgb: Bool, into out: inout [Color]) -> Bool {
        let count = mode.width * mode.height * mode.planes
        let weightBits = Sequence.bitCount(count, mode.range)
        let partitions = block.bits(11, 2) + 1
        guard count <= 64, (24...96).contains(weightBits),
              partitions < 4 || mode.planes == 1 else { return false }

        var colorModes = SIMD4<Int>()
        var end = 128 - weightBits
        let start = partitions == 1 ? 17 : 29
        if partitions == 1 {
            colorModes[0] = block.bits(13, 4)
        } else {
            let header = block.bits(23, 6)
            if header & 3 == 0 {
                colorModes = .init(repeating: header >> 2)
            } else {
                let base = (header & 3) - 1
                let extra = partitions * 3 - 4
                end -= extra
                let combined = (header >> 2) | (block.bits(end, extra) << 4)
                for i in 0..<partitions {
                    let group = base + ((combined >> i) & 1)
                    colorModes[i] = (group << 2) | ((combined >> (partitions + i * 2)) & 3)
                }
            }
        }
        if mode.planes == 2 { end -= 2 }
        let secondChannel = mode.planes == 2 ? block.bits(end, 2) : -1
        func n(_ i: Int) -> Int { 2 * ((colorModes[i] >> 2) + 1) }
        var colorCount = 0
        for i in 0..<partitions { colorCount += n(i) }
        guard colorCount <= colors.count, end > start,
              let range = (4...20).last(where: { Sequence.bitCount(colorCount, $0) <= end - start }) else {
            return false
        }
        Sequence.decode(block, start: start, count: colorCount, range: range, into: &colors)
        for i in 0..<colorCount { colors[i] = UInt8(Sequence.color(range, colors[i])) }
        var offset = 0
        for i in 0..<partitions {
            endpoints[i] = endpointPair(colorModes[i], offset)
            offset += n(i)
        }
        Sequence.decode(block.reversed, start: 0, count: count, range: mode.range, into: &weights)
        for i in 0..<count { weights[i] = UInt8(Sequence.weight(mode.range, weights[i])) }
        let grid = Partitions(block.bits(13, 10), count: partitions, small: width * height < 31)
        let ds = (1024 + width / 2) / (width - 1)
        let dt = (1024 + height / 2) / (height - 1)
        for y in 0..<height {
            for x in 0..<width {
                let w0: Int, w1: Int
                if width == mode.width && height == mode.height {
                    let i = (y * width + x) * mode.planes
                    w0 = Int(weights[i])
                    w1 = mode.planes == 1 ? w0 : Int(weights[i + 1])
                } else {
                    let s = (ds * x * (mode.width - 1) + 32) >> 6
                    let t = (dt * y * (mode.height - 1) + 32) >> 6
                    (w0, w1) = sampleWeights(mode, s: s, t: t)
                }
                let (a, b) = endpoints[grid.select(x: x, y: y)]
                var color = Color()
                for c in 0..<4 {
                    color[c] = Self.interpolate(a[c], b[c], c == secondChannel ? w1 : w0, srgb: srgb && c < 3)
                }
                out[y * width + x] = color
            }
        }
        return true
    }
}
