import Testing
@testable import Rune

@Suite("Rewind live delta chunks and clock")
struct RewindRingTests {
    private typealias Ring = RewindDeltaRing
    private typealias Q = RewindTape.Quantized

    @Test func varintAndSignedExtremesAcrossChunkBoundaries() {
        let steps: [Int32] = [.min, .max, 0, 1, -1, 63, -64, 64, -65, 127, -128, 8191, -8193, 65536, -65537]
        #expect(Ring.zigzag(.min) == UInt32.max)
        #expect(Ring.zigzag(.max) == UInt32.max - 1)
        for step in steps { #expect(Ring.unzigzag(Ring.zigzag(step)) == step) }

        var ring = Ring()
        var frames: [Int] = []
        var expected: [(UInt32, UInt32, Q)] = []
        var seed: UInt32 = 17
        for frame in 0..<97 {
            let before = ring.count
            for i in 0..<(128 + frame) {
                seed = seed &* 1664525 &+ 1013904223
                let id = i == 0 ? UInt32.max : seed
                let mask = (seed >> 16) & 31
                var fields = Ring.empty
                for f in 0..<5 where mask & (1 << f) != 0 {
                    RewindTape.setField(&fields, at: f, value: steps[(frame + i * 3 + f) % steps.count])
                }
                expected.append((id, mask, fields))
                ring.append(id: id, mask: mask, deltas: fields)
            }
            frames.append(ring.count - before)
        }
        #expect(ring.chunkCount > 8)
        let frozen = ring
        for draining in [true, false] {
            var cursor = frozen.cursor()
            var index = 0
            var mismatch = false
            func check(_ id: UInt32, _ mask: UInt32, _ fields: Q) {
                guard index < expected.count else { mismatch = true; return }
                let (a, b, c) = expected[index]
                mismatch = mismatch || a != id || b != mask || c != fields
                index += 1
            }
            for length in frames {
                if draining { ring.drain(length: length, check) }
                else { cursor.decode(length: length, check) }
            }
            #expect(index == expected.count)
            #expect(!mismatch)
        }
        #expect(ring.chunkCount == 0 && ring.count == 0)
    }

    @Test func eachChunkRetiresImmediatelyAndRollbackPreservesTheFrontOffset() {
        var ring = Ring()
        func add(_ n: Int) {
            for _ in 0..<n { ring.append(id: 0, mask: 0, deltas: Ring.empty) }
        }
        add(Ring.chunkSize + 5)
        let full = ring.heapBytes
        #expect(ring.chunkCount == 2)
        ring.drain(length: Ring.chunkSize - 1) { _, _, _ in }
        #expect(ring.chunkCount == 2)
        ring.drain(length: 1) { _, _, _ in }
        #expect(ring.heapBytes == full - Ring.chunkSize)
        add(Ring.chunkSize * 2)
        ring.truncate(to: 5)
        #expect(ring.chunkCount == 1 && ring.count == 5)
        var count = 0
        ring.drain(length: 5) { _, _, _ in count += 1 }
        #expect(count == 5 && ring.chunkCount == 0)
    }

    @Test func microsecondMarksUseSparseAnchorsAndMonotoneTime() {
        #expect(MemoryLayout<RewindPackedMark>.stride == 8)
        var clock = RewindFrameClock()
        var frames = RewindDeque<RewindPackedMark>()
        for t in [Double.nan, 0.1234563, 0.1, Double.infinity, 5000, 5001, 10500] {
            frames.append(.init(deltaUS: clock.push(t, empty: frames.isEmpty), byteCount: 0))
        }
        var actual: [Double] = []
        clock.forEachTime(in: frames) { _, t in actual.append(t) }
        #expect(actual == [0, 0.123456, 0.123456, 0.123456, 5000, 5001, 10500])
        #expect(clock.anchorCount == 2 && clock.bytes == 32)
        while frames.count > 3 {
            frames.popFirst(replacingWith: .init(deltaUS: 0, byteCount: 0))
            clock.popFront(next: &frames[0])
        }
        actual.removeAll()
        clock.forEachTime(in: frames) { _, t in actual.append(t) }
        #expect(clock.baseTime == 5000 && clock.anchorCount == 1)
        #expect(actual == [5000, 5001, 10500])
    }
}
