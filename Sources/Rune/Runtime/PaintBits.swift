/// Packed per-node paint flags. Tail bits stay zero, including after a
/// shorter frame or an unaligned copy, so equality and sparse walks agree.
struct PaintBits: RandomAccessCollection, MutableCollection, Equatable, Sendable {
    private var words: [UInt64] = []
    private(set) var endIndex = 0
    var startIndex: Int { 0 }
    var heapBytes: Int { words.capacity * MemoryLayout<UInt64>.stride }

    init(count: Int = 0) {
        reset(count: count)
    }

    init(_ values: [Bool]) {
        self.init(count: values.count)
        for i in values.indices where values[i] { self[i] = true }
    }

    private static func wordCount(_ bits: Int) -> Int {
        precondition(bits >= 0)
        return (bits >> 6) + (bits & 63 == 0 ? 0 : 1)
    }

    mutating func reset(count: Int = 0) {
        endIndex = count
        let size = Self.wordCount(count)
        words.removeAll(keepingCapacity: true)
        if size != 0 { words.append(contentsOf: repeatElement(0, count: size)) }
    }

    subscript(index: Int) -> Bool {
        get {
            precondition(index >= 0 && index < endIndex)
            return words[index >> 6] & (1 &<< index) != 0
        }
        set {
            precondition(index >= 0 && index < endIndex)
            let bit: UInt64 = 1 &<< index
            if newValue { words[index >> 6] |= bit }
            else { words[index >> 6] &= ~bit }
        }
    }

    /// A copied range can change alignment when siblings mount or unmount.
    mutating func copy(from source: Self, range: Range<Int>, to destination: Int) {
        precondition(range.lowerBound >= 0 && range.upperBound <= source.endIndex)
        precondition(destination >= 0 && destination <= endIndex - range.count)
        var src = range.lowerBound
        var dst = destination
        while src < range.upperBound {
            let offset = dst & 63
            let take = Swift.min(64 - offset, range.upperBound - src)
            let shift = src & 63
            var value = source.words[src >> 6] >> shift
            if shift + take > 64 {
                value |= source.words[(src >> 6) + 1] << (64 - shift)
            }
            let mask = (UInt64.max >> (64 - take)) << offset
            words[dst >> 6] = (words[dst >> 6] & ~mask) | ((value << offset) & mask)
            src += take
            dst += take
        }
    }

    func forEachSetBit(_ body: (Int) -> Void) {
        for (index, word) in words.enumerated() where word != 0 {
            var remaining = word
            repeat {
                body((index << 6) + remaining.trailingZeroBitCount)
                remaining &= remaining - 1
            } while remaining != 0
        }
    }

    mutating func trim(minimumBits: Int = 64) {
        let limit = Swift.max(Self.wordCount(minimumBits), words.count + words.count / 2)
        guard words.capacity > limit else { return }
        words = words.map { $0 }
    }
}
