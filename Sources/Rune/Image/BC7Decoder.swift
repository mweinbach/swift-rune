/// BC7/BPTC, Khronos Data Format Specification §17. The subset tables pack each
/// texel's selector into one bit for mode 1/3/7 and two bits for mode 0/2.
struct BC7Decoder {
    private static let weights2: [UInt16] = [0, 21, 43, 64]
    private static let weights3: [UInt16] = [0, 9, 18, 27, 37, 46, 55, 64]
    private static let weights4: [UInt16] = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64]
    private static let partition2: [UInt16] = [
        0xCCCC, 0x8888, 0xEEEE, 0xECC8, 0xC880, 0xFEEC, 0xFEC8, 0xEC80,
        0xC800, 0xFFEC, 0xFE80, 0xE800, 0xFFE8, 0xFF00, 0xFFF0, 0xF000,
        0xF710, 0x008E, 0x7100, 0x08CE, 0x008C, 0x7310, 0x3100, 0x8CCE,
        0x088C, 0x3110, 0x6666, 0x366C, 0x17E8, 0x0FF0, 0x718E, 0x399C,
        0xAAAA, 0xF0F0, 0x5A5A, 0x33CC, 0x3C3C, 0x55AA, 0x9696, 0xA55A,
        0x73CE, 0x13C8, 0x324C, 0x3BDC, 0x6996, 0xC33C, 0x9966, 0x0660,
        0x0272, 0x04E4, 0x4E40, 0x2720, 0xC936, 0x936C, 0x39C6, 0x639C,
        0x9336, 0x9CC6, 0x817E, 0xE718, 0xCCF0, 0x0FCC, 0x7744, 0xEE22,
    ]
    private static let partition3: [UInt32] = [
        0xAA68_5050, 0x6A5A_5040, 0x5A5A_4200, 0x5450_A0A8,
        0xA5A5_0000, 0xA0A0_5050, 0x5555_A0A0, 0x5A5A_5050,
        0xAA55_0000, 0xAA55_5500, 0xAAAA_5500, 0x9090_9090,
        0x9494_9494, 0xA4A4_A4A4, 0xA9A5_9450, 0x2A0A_4250,
        0xA594_5040, 0x0A42_5054, 0xA5A5_A500, 0x55A0_A0A0,
        0xA8A8_5454, 0x6A6A_4040, 0xA4A4_5000, 0x1A1A_0500,
        0x0050_A4A4, 0xAAA5_9090, 0x1469_6914, 0x6969_1400,
        0xA085_85A0, 0xAA82_1414, 0x50A4_A450, 0x6A5A_0200,
        0xA9A5_8000, 0x5090_A0A8, 0xA8A0_9050, 0x2424_2424,
        0x00AA_5500, 0x2492_4924, 0x2449_9224, 0x50A5_0A50,
        0x500A_A550, 0xAAAA_4444, 0x6666_0000, 0xA5A0_A5A0,
        0x50A0_50A0, 0x6928_6928, 0x44AA_AA44, 0x6666_6600,
        0xAA44_4444, 0x54A8_54A8, 0x9580_9580, 0x9696_9600,
        0xA854_54A8, 0x8095_9580, 0xAA14_1414, 0x9696_0000,
        0xAAAA_1414, 0xA050_50A0, 0xA0A5_A5A0, 0x9600_0000,
        0x4080_4080, 0xA9A8_A9A8, 0xAAAA_AA44, 0x2A4A_5254,
    ]
    private static let anchor2: [UInt8] = [
        15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15,
        15,  2,  8,  2,  2,  8,  8, 15,  2,  8,  2,  2,  8,  8,  2,  2,
        15, 15,  6,  8,  2,  8, 15, 15,  2,  8,  2,  2,  2, 15, 15,  6,
         6,  2,  6,  8, 15, 15,  2,  2, 15, 15, 15, 15, 15,  2,  2, 15,
    ]
    private static let anchor3a: [UInt8] = [
         3,  3, 15, 15,  8,  3, 15, 15,  8,  8,  6,  6,  6,  5,  3,  3,
         3,  3,  8, 15,  3,  3,  6, 10,  5,  8,  8,  6,  8,  5, 15, 15,
         8, 15,  3,  5,  6, 10,  8, 15, 15,  3, 15,  5, 15, 15, 15, 15,
         3, 15,  5,  5,  5,  8,  5, 10,  5, 10,  8, 13, 15, 12,  3,  3,
    ]
    private static let anchor3b: [UInt8] = [
        15,  8,  8,  3, 15, 15,  3,  8, 15, 15, 15, 15, 15, 15, 15,  8,
        15,  8, 15,  3, 15,  8, 15,  8,  3, 15,  6, 10, 15, 15, 10,  8,
        15,  3, 15, 10, 10,  8,  9, 10,  6, 15,  8, 15,  3,  6,  6,  8,
        15,  3, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15,  3, 15, 15,  8,
    ]

    private enum PBits {
        case none, endpoint, subset
    }

    private struct Mode {
        let subsets: Int
        let partition: Int
        let rotation: Int
        let hasSelector: Bool
        let rgb: Int
        let alpha: Int
        let pbits: PBits
        let primary: Int
        let secondary: Int

        init(_ ns: Int, _ pb: Int, _ rb: Int, _ hasSelector: Bool, _ rgb: Int,
             _ alpha: Int, _ pbits: PBits, _ primary: Int, _ secondary: Int) {
            self.subsets = ns
            self.partition = pb
            self.rotation = rb
            self.hasSelector = hasSelector
            self.rgb = rgb
            self.alpha = alpha
            self.pbits = pbits
            self.primary = primary
            self.secondary = secondary
        }
    }

    private static let modes: [Mode] = [
        Mode(3, 4, 0, false, 4, 0, .endpoint, 3, 0),
        Mode(2, 6, 0, false, 6, 0, .subset,   3, 0),
        Mode(3, 6, 0, false, 5, 0, .none,     2, 0),
        Mode(2, 6, 0, false, 7, 0, .endpoint, 2, 0),
        Mode(1, 0, 2, true,  5, 6, .none,     2, 3),
        Mode(1, 0, 2, false, 7, 8, .none,     2, 2),
        Mode(1, 0, 0, false, 7, 7, .endpoint, 4, 0),
        Mode(2, 6, 0, false, 5, 5, .endpoint, 2, 0),
    ]

    private static func subset(_ count: Int, _ partition: Int, _ i: Int) -> Int {
        switch count {
        case 2: return Int((partition2[partition] >> i) & 1)
        case 3: return Int((partition3[partition] >> (2 * i)) & 3)
        default: return 0
        }
    }

    private static func anchor(_ count: Int, _ partition: Int, _ i: Int) -> Bool {
        if i == 0 { return true }
        switch count {
        case 2: return i == Int(anchor2[partition])
        case 3: return i == Int(anchor3a[partition]) || i == Int(anchor3b[partition])
        default: return false
        }
    }

    private static func weight(_ count: Int, _ i: Int) -> UInt16 {
        switch count {
        case 2: return weights2[i]
        case 3: return weights3[i]
        default: return weights4[i]
        }
    }

    private var endpoints = [SIMD4<UInt16>](repeating: .zero, count: 6)

    mutating func decode(_ block: TextureBlock, into out: inout [SIMD4<UInt8>]) {
        let modeIndex = block.low.trailingZeroBitCount
        guard modeIndex < 8 else {
            for i in 0..<16 { out[i] = .zero }
            return
        }
        let mode = Self.modes[modeIndex]
        var bit = modeIndex + 1
        func read(_ count: Int) -> Int {
            defer { bit += count }
            return block.bits(bit, count)
        }
        let partition = read(mode.partition)
        let rotation = read(mode.rotation)
        let swap = mode.hasSelector && read(1) == 1
        let channels = mode.alpha == 0 ? 3 : 4
        let endpointCount = mode.subsets * 2
        for c in 0..<channels {
            for i in 0..<endpointCount { endpoints[i][c] = UInt16(read(c == 3 ? mode.alpha : mode.rgb)) }
        }
        var p: UInt16 = 0
        for i in 0..<endpointCount {
            if mode.pbits == .endpoint || (mode.pbits == .subset && i.isMultiple(of: 2)) {
                p = UInt16(read(1))
            }
            for c in 0..<channels {
                var v = endpoints[i][c]
                let bits = (c == 3 ? mode.alpha : mode.rgb) + (mode.pbits == .none ? 0 : 1)
                if mode.pbits != .none { v = (v << 1) | p }
                let shift = 8 - bits
                endpoints[i][c] = (v << shift) | (v >> (bits - shift))
            }
            if channels == 3 { endpoints[i][3] = 255 }
        }
        var weights = SIMD16<UInt16>()
        for i in 0..<16 {
            let count = mode.primary - (Self.anchor(mode.subsets, partition, i) ? 1 : 0)
            weights[i] = Self.weight(mode.primary, read(count))
        }
        for i in 0..<16 {
            let subset = Self.subset(mode.subsets, partition, i)
            let a = endpoints[2 * subset], b = endpoints[2 * subset + 1]
            let first = weights[i]
            let second = mode.secondary == 0 ? first : Self.weight(mode.secondary, read(mode.secondary - (i == 0 ? 1 : 0)))
            var color = SIMD4<UInt8>()
            for c in 0..<4 {
                let w = (c == 3) == swap ? first : second
                let value = (64 - w) * a[c] + w * b[c] + 32
                color[c] = UInt8(value >> 6)
            }
            if rotation > 0 {
                let channel = color[rotation - 1]
                color[rotation - 1] = color.w
                color.w = channel
            }
            out[i] = color
        }
    }
}
