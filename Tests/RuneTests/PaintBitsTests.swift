import Testing
@testable import Rune

@Suite("Packed paint flags")
struct PaintBitsTests {
    @Test func boundariesTailsAndSparseIteration() {
        var bits = PaintBits()
        #expect(bits.isEmpty && bits.heapBytes == 0)
        bits.reset(count: 129)
        #expect(bits.heapBytes >= 3 * MemoryLayout<UInt64>.stride)
        let boundaries = [0, 1, 63, 64, 65, 127, 128]
        for i in boundaries { bits[i] = true }
        var set: [Int] = []
        bits.forEachSetBit { set.append($0) }
        #expect(set == boundaries)
        bits[64] = false
        #expect(bits[63] && !bits[64] && bits[65])
        #expect(PaintBits(Array(bits)) == bits)
        let reserved = bits.heapBytes
        bits.reset(count: 65)
        #expect(bits.heapBytes == reserved)
        #expect(!bits.contains(true))
        bits[64] = true
        set.removeAll()
        bits.forEachSetBit { set.append($0) }
        #expect(set == [64])
        bits.reset()
        #expect(bits.isEmpty)
    }

    @Test func alignedAndShiftedCopiesKeepNeighboringFlags() {
        let source = (0..<257).map { (($0 &* 71) ^ ($0 >> 1)) % 11 < 6 }
        let destination = (0..<261).map { $0.isMultiple(of: 3) }
        let original = PaintBits(source)
        for offset in [0, 1, 7, 60, 62, 63, 64, 65, 128] {
            for target in [0, 1, 10, 62, 63, 64, 65, 128] {
                for count in [0, 1, 5, 7, 60, 63, 64, 65, 66, 69, 127, 128, 129] {
                    var actual = PaintBits(destination)
                    actual.copy(from: original, range: offset..<(offset + count), to: target)
                    var expected = destination
                    expected.replaceSubrange(target..<(target + count), with: source[offset..<(offset + count)])
                    #expect(actual == PaintBits(expected))
                }
            }
        }
        for length in [1, 63, 64, 65, 70, 129] {
            var tail = PaintBits(count: length)
            tail.copy(from: original, range: 62..<(62 + length), to: 0)
            #expect(tail == PaintBits(Array(source[62..<(62 + length)])))
        }
    }

    @Test func restReleasesPeakCapacityWithoutLosingLiveEntries() {
        var bits = PaintBits(count: 128 * 1024)
        let peak = bits.heapBytes
        bits.reset(count: 65)
        bits[64] = true
        bits.trim()
        #expect(bits.heapBytes < peak && bits[64])
        bits.reset()
        bits.trim(minimumBits: 0)
        #expect(bits.heapBytes == 0)

        var array = [3, 2, 1]
        var dict: [Int: Int?] = [1: 20, 2: nil]
        var set: Set<Int> = [1, 2, 3]
        array.reserveCapacity(65_536)
        dict.reserveCapacity(65_536)
        set.reserveCapacity(65_536)
        PaintKeep.shrinkArray(&array)
        PaintKeep.shrinkDict(&dict)
        PaintKeep.shrinkSet(&set)
        #expect(array == [3, 2, 1])
        #expect(dict == [1: 20, 2: nil])
        #expect(set == [1, 2, 3])
        #expect(array.capacity < 256 && dict.capacity < 128 && set.capacity < 128)
    }
}
