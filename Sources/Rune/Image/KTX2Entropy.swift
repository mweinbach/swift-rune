// RFC 8878, sections 4.1–4.2. Sequence symbols and Huffman weights use
// finite-state entropy (FSE), with the coded bits consumed backwards.
extension KTX2Zstd {
    static let predefinedLiteralLengths = [
        4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
        -1, -1, -1, -1,
    ]

    static let predefinedMatchLengths = [
        1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1,
    ]

    static let predefinedOffsets = [
        1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1,
    ]

    static let literalBase = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 40, 48, 64,
        128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536,
    ]

    static let literalBits = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11,
        12, 13, 14, 15, 16,
    ]

    static let matchBase = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27,
        28, 29, 30, 31, 32, 33, 34, 35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027,
        2051, 4099, 8195, 16387, 32771, 65539,
    ]

    static let matchBits = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
    ]

    /// All bit readers operate on at most one 128 KiB block.
    private static func extract(_ bytes: ArraySlice<UInt8>, position: Int, count: Int) -> Int {
        let first = bytes.startIndex + (position >> 3)
        let shift = position & 7
        let end = min(bytes.endIndex, first + ((shift + count + 7) >> 3))
        var word: UInt64 = 0
        for index in first..<end {
            word |= UInt64(bytes[index]) << ((index - first) * 8)
        }
        return Int((word >> shift) & ((1 << count) - 1))
    }

    struct ReverseBits {
        let data: ArraySlice<UInt8>
        private(set) var remaining: Int

        init(_ data: ArraySlice<UInt8>) throws {
            guard let last = data.last else { throw error("empty backwards bitstream") }
            guard last != 0 else { throw error("backwards bitstream missing sentinel bit") }
            self.data = data
            remaining = data.count * 8 - 1 - last.leadingZeroBitCount
        }

        mutating func read(_ count: Int) throws -> Int {
            if count == 0 { return 0 }
            guard count <= remaining else { throw error("bitstream underflow") }
            remaining -= count
            return extract(data, position: remaining, count: count)
        }

        func padded(_ count: Int) -> Int {
            let available = min(remaining, count)
            let raw = extract(data, position: remaining - available, count: available)
            return raw << (count - available)
        }

        mutating func advance(_ count: Int) { remaining -= count }
    }

    struct Entry {
        let symbol: Int
        let bits: Int
        let baseline: Int

        func next(_ stream: inout ReverseBits) throws -> Int {
            try baseline + stream.read(bits)
        }
    }

    struct FSE {
        let precision: Int
        let entries: [Entry]

        init(repeating symbol: Int) {
            precision = 0
            entries = [Entry(symbol: symbol, bits: 0, baseline: 0)]
        }

        init(_ probabilities: [Int], precision: Int) throws {
            let size = 1 << precision
            let mask = size - 1
            let step = (size >> 1) + (size >> 3) + 3
            var symbols = [Int](repeating: 0, count: size)
            var nextState = probabilities.map(abs)
            guard nextState.reduce(0, +) == size else { throw error("FSE probability sum mismatch") }

            // Reserve the high states for low probability symbols before
            // distributing positive counts across the remaining states.
            var high = size
            for (symbol, count) in probabilities.enumerated() where count == -1 {
                high -= 1
                symbols[high] = symbol
            }
            var position = 0
            for (symbol, count) in probabilities.enumerated() where count > 0 {
                for _ in 0..<count {
                    while position >= high { position = (position + step) & mask }
                    symbols[position] = symbol
                    position = (position + step) & mask
                }
            }
            self.precision = precision
            entries = try symbols.map { symbol in
                let state = nextState[symbol]
                guard state > 0 else { throw error("corrupt FSE symbol state") }
                nextState[symbol] += 1
                let floorLog = Int.bitWidth - 1 - state.leadingZeroBitCount
                let count = precision - floorLog
                return Entry(symbol: symbol, bits: count, baseline: (state << count) - size)
            }
        }

        init(_ input: inout Input, maxSymbol: Int, maxPrecision: Int) throws {
            let data = input.bytes
            let bitCount = data.count * 8
            guard bitCount >= 4 else { throw error("truncated FSE header") }
            let precision = extract(data, position: 0, count: 4) + 5
            guard precision <= maxPrecision else { throw error("FSE accuracy log out of range") }
            var position = 4
            var threshold = 1 << precision
            var remaining = threshold + 1
            var bits = precision + 1
            var probabilities: [Int] = []
            probabilities.reserveCapacity(maxSymbol + 1)
            while remaining > 1 && probabilities.count <= maxSymbol {
                if probabilities.last == 0 {
                    while true {
                        guard position + 2 <= bitCount else { throw error("truncated FSE zero repeat") }
                        let zeros = extract(data, position: position, count: 2)
                        position += 2
                        guard probabilities.count + zeros <= maxSymbol + 1 else {
                            throw error("incomplete FSE probability table")
                        }
                        probabilities.append(contentsOf: repeatElement(0, count: zeros))
                        if zeros < 3 { break }
                    }
                    if probabilities.count > maxSymbol { break }
                }
                let cutoff = 2 * threshold - 1 - remaining
                var value = extract(data, position: position, count: bits - 1)
                if value < cutoff {
                    position += bits - 1
                } else {
                    value = extract(data, position: position, count: bits)
                    position += bits
                    if value >= threshold { value -= cutoff }
                }
                guard position <= bitCount else { throw error("truncated FSE probability table") }
                let probability = value - 1
                remaining -= abs(probability)
                guard remaining >= 1 else { throw error("FSE probability underflow") }
                probabilities.append(probability)
                while remaining < threshold && bits > 1 {
                    bits -= 1
                    threshold >>= 1
                }
            }
            guard remaining == 1 else { throw error("incomplete FSE probability table") }
            input.bytes = data.dropFirst((position + 7) >> 3)
            try self.init(probabilities, precision: precision)
        }

        func entry(_ state: Int) throws -> Entry {
            guard entries.indices.contains(state) else { throw error("FSE state out of bounds") }
            return entries[state]
        }
    }

    struct Huffman {
        struct Code {
            let symbol: UInt8
            let bits: UInt8
        }

        let precision: Int
        let codes: [Code]

        private static func readWeights(_ input: inout Input) throws -> [Int] {
            let header = try input.byte("empty Huffman header")
            if header >= 128 {
                let count = header - 127
                let raw = try input.take((count + 1) / 2, "truncated direct Huffman weights")
                return (0..<count).map { index in
                    let pair = raw[raw.startIndex + (index >> 1)]
                    return Int(index.isMultiple(of: 2) ? pair >> 4 : pair & 15)
                }
            }
            var compressed = try Input(input.take(header, "truncated FSE Huffman weights"))
            let table = try FSE(&compressed, maxSymbol: 12, maxPrecision: 6)
            var stream = try ReverseBits(compressed.bytes)
            var a = try stream.read(table.precision)
            var b = try stream.read(table.precision)
            var weights: [Int] = []
            weights.reserveCapacity(255)
            // Two interleaved states terminate when either would consume a
            // bit past the end. The other state still contributes its symbol.
            while weights.count < 255 {
                let entry = try table.entry(a)
                weights.append(entry.symbol)
                if stream.remaining < entry.bits {
                    weights.append(try table.entry(b).symbol)
                    return weights
                }
                a = try entry.next(&stream)
                swap(&a, &b)
            }
            throw error("too many Huffman weights")
        }

        init(_ input: inout Input) throws {
            var weights = try Self.readWeights(&input)
            guard (1...255).contains(weights.count) else { throw error("invalid Huffman weight count") }
            var sum = 0
            for weight in weights where weight != 0 {
                guard weight <= 11 else { throw error("Huffman weight exceeds 11") }
                sum += 1 << (weight - 1)
            }
            guard sum != 0 else { throw error("empty Huffman table") }
            precision = Int.bitWidth - sum.leadingZeroBitCount
            guard precision <= 11 else { throw error("Huffman max_bits out of range") }
            let size = 1 << precision
            let remainder = size - sum
            guard remainder.nonzeroBitCount == 1 else { throw error("non-power-of-two final Huffman weight") }
            weights.append(remainder.trailingZeroBitCount + 1)

            var codes: [Code] = []
            codes.reserveCapacity(size)
            for weight in 1...precision {
                let length = 1 << (weight - 1)
                let bits = UInt8(precision + 1 - weight)
                for (symbol, w) in weights.enumerated() where w == weight {
                    let code = Code(symbol: UInt8(symbol), bits: bits)
                    codes.append(contentsOf: repeatElement(code, count: length))
                }
            }
            guard codes.count == size else { throw error("Huffman canonical table size mismatch") }
            self.codes = codes
        }

        func decode(_ data: ArraySlice<UInt8>, to output: inout [UInt8], count: Int) throws {
            var stream = try ReverseBits(data)
            let end = output.count + count
            while stream.remaining > 0 {
                guard output.count < end else { throw error("Huffman stream exceeded regenerated size") }
                let code = codes[stream.padded(precision)]
                guard code.bits <= stream.remaining else { throw error("invalid Huffman code") }
                stream.advance(Int(code.bits))
                output.append(code.symbol)
            }
            guard output.count == end else { throw error("Huffman stream size mismatch") }
        }
    }
}
