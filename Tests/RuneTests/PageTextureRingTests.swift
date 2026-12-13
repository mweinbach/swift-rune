import Testing
@testable import Rune

@Suite("Shared image page rotation")
struct PageTextureRingTests {
    typealias Rect = SIMD4<UInt32>
    typealias Ring = PageTextureRing<Int>

    @Test func aStreamingSlotOverwritesEveryMissedWrite() {
        let ring = Ring(width: 512, height: 512)
        let slot = Rect(0, 0, 512, 512)
        for frame in 0..<600 {
            let old = UInt64(max(0, frame - 3))
            #expect(ring.catchup(from: old, incoming: [slot], usedRows: 512, slotsCovered: true).isEmpty)
            ring.record(slot)
            #expect(ring.writes.count == 1)
        }
    }

    @Test func aReusedTextureCopiesOnlyMissedUncoveredWrites() {
        let ring = Ring(width: 256, height: 256)
        let first = Rect(0, 0, 32, 32), second = Rect(32, 0, 32, 32)
        let third = Rect(64, 0, 32, 32), fourth = Rect(96, 0, 32, 32)
        ring.record(first)
        let afterFirst = ring.sequence
        ring.record(second)
        ring.record(third)
        #expect(ring.catchup(from: afterFirst, incoming: [fourth],
                             usedRows: 32, slotsCovered: false) == [second, third])
        #expect(ring.catchup(from: afterFirst, incoming: [second],
                             usedRows: 32, slotsCovered: false) == [third])
    }

    @Test func fourStripsSurroundTheOverwrittenCenter() {
        let strips = Ring.subtract(Rect(25, 25, 50, 50), from: [Rect(0, 0, 100, 100)])
        #expect(strips.count == 4)
        #expect(strips.reduce(0) { $0 + $1.z * $1.w } == 7_500)
        let pixels = strips.flatMap { coordinates($0, width: 100) }
        #expect(Set(pixels).count == 7_500)
        #expect(!pixels.contains { (25..<75).contains($0 % 100) && (25..<75).contains($0 / 100) })
    }

    @Test func aLongBurstNeverEvictsAnOutstandingReader() {
        let ring = Ring(width: 64, height: 128)
        for texture in 0..<12 {
            ring.park(texture) { _ in false }
            ring.record(Rect(UInt32(texture), 0, 1, 1))
        }
        #expect(ring.spares.count == 12)
        #expect(ring.takeLatest { _ in false } == nil)
        #expect(ring.takeLatest { $0 < 5 }?.texture == 4)
        ring.trimExcess { $0 <= 9 }
        #expect(ring.spares.map(\.texture) == [9, 10, 11])
        #expect(!ring.trimIdle { _ in false })
        #expect(ring.trimIdle { $0 < 11 })
        #expect(ring.spares.map(\.texture) == [11])
    }

    @Test func aSpareOlderThanTheLogRehydratesOnlyTheUsedRows() {
        let ring = Ring(width: 128, height: 256)
        let oldest = ring.sequence
        for column in 0..<128 { ring.record(Rect(UInt32(column), 0, 1, 1)) }
        #expect(ring.writes.count <= Ring.logLimit)
        let pending = Rect(0, 0, 32, 3)
        let copies = ring.catchup(from: oldest, incoming: [pending], usedRows: 3, slotsCovered: false)
        #expect(copies == [Rect(32, 0, 96, 3)])
    }

    private func coordinates(_ rect: Rect, width: Int) -> [Int] {
        var pixels = [Int]()
        for y in rect.y..<(rect.y + rect.w) {
            for x in rect.x..<(rect.x + rect.z) { pixels.append(Int(y) * width + Int(x)) }
        }
        return pixels
    }

    @Test func repeatedSubrectUpdatesMatchAFullCPUPage() {
        let ring = Ring(width: 32, height: 32)
        var pages = Array(repeating: [UInt8](repeating: 0, count: 32 * 32), count: 4)
        var expected = pages[0]
        var current = 0
        for frame in 1...600 {
            let rect = Rect(UInt32((frame * 17) % 26), UInt32((frame * 9) % 26), 7, 7)
            let next = frame % 4
            let idle = ring.takeLatest { $0 == next }
            let copies = ring.catchup(from: idle?.sequence ?? 0, incoming: [rect], usedRows: 32, slotsCovered: false)
            let incoming = coordinates(rect, width: 32)
            let copied = copies.flatMap { coordinates($0, width: 32) }
            #expect(Set(copied).count == copied.count)
            #expect(Set(copied).isDisjoint(with: incoming))
            for px in copied { pages[next][px] = pages[current][px] }
            for px in incoming {
                expected[px] = UInt8(truncatingIfNeeded: frame)
                pages[next][px] = expected[px]
            }
            #expect(pages[next] == expected)
            ring.park(current) { _ in false }
            ring.record(rect)
            current = next
        }
        #expect(ring.spares.count == 3)
    }
}
