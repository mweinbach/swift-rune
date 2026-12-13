import RuneRef
import Testing
@testable import Rune

@Suite("Sparse R8 mask uploads")
struct SparseGlyphMaskTests {
    private let side = 32
    private func slot(_ x: Int, _ y: Int, padding: Int = 1) throws -> SparseMaskSlot {
        try #require(SparseMaskSlot(x: x, y: y, w: 4, h: 3, padding: padding))
    }

    private func apply(
        _ page: SparseMaskSnapshot, after previous: SparseMaskStamp?, pixels: inout [UInt8]
    ) -> [SIMD4<Int>] {
        var rectangles: [SIMD4<Int>] = []
        var scratch: [UInt8] = []
        page.upload(since: previous, scratch: &scratch) { rect, bytes in
            #expect(bytes.count == rect.z * rect.w)
            rectangles.append(rect)
            for y in 0..<rect.w {
                let start = (rect.y + y) * side + rect.x
                let src = y * rect.z
                pixels.replaceSubrange(start..<(start + rect.z), with: bytes[src..<(src + rect.z)])
            }
        }
        return rectangles
    }

    @Test func staleAndOutOfOrderReceiptsCannotLoseNewerPixels() throws {
        let page = SparseMaskPage()
        let a = try slot(1, 1)
        let b = try slot(10, 4, padding: 2)
        let first = (1...12).map(UInt8.init)
        var pixels = [UInt8](repeating: 0, count: side * side)
        page.write(a, bytes: first)
        let initial = page.snapshot(width: side, height: side)
        #expect(apply(initial, after: nil, pixels: &pixels) == [SIMD4(0, 0, 6, 5)])
        page.write(b, bytes: first)
        page.write(b, bytes: first.reversed())
        initial.stamp.acknowledge()
        #expect(!page.acceptUploads())
        let changed = page.snapshot(width: side, height: side)
        #expect(apply(changed, after: initial.stamp, pixels: &pixels) == [SIMD4(8, 2, 8, 7)])
        #expect(pixels == changed.makeTexels())
        changed.stamp.acknowledge()
        #expect(page.acceptUploads())
        #expect(!page.pendingWork)
        #expect(changed.maskCount == 2)
        page.write(a, bytes: [UInt8](repeating: 222, count: 12))
        let later = page.snapshot(width: side, height: side)
        let one = apply(later, after: changed.stamp, pixels: &pixels)
        #expect(one == [SIMD4(0, 0, 6, 5)])
        #expect(pixels == later.makeTexels())
        var lagging = initial.makeTexels()
        #expect(apply(later, after: initial.stamp, pixels: &lagging).count == 2)
        #expect(lagging == pixels)
        page.evict()
        page.write(a, bytes: first)
        later.stamp.acknowledge()
        #expect(!page.acceptUploads())
        #expect(page.pendingWork)
        let next = page.snapshot(width: side, height: side)
        #expect(next.needsReset(since: later.stamp))
        #expect(initial.makeTexels() == next.makeTexels())
    }

    @Test func cpuMigrationPreservesReservedExternalRowsAndDoubleGutters() throws {
        let page = SparseMaskPage()
        let a = try slot(3, 3, padding: 2)
        page.recordCPU(a)
        var pixels = [UInt8](repeating: 0, count: side * side)
        for row in 3...5 { for col in 3...6 { pixels[row * side + col] = UInt8(row + col) } }
        page.migrateCPU(pixels, stride: side)
        #expect(page.hasMasks)
        #expect(page.requiredRows == 8)
        let snapshot = page.snapshot(width: side, height: side)
        #expect(snapshot.makeTexels() == pixels)
        let dense = R8Atlas(width: side, height: side, source: snapshot)
        #expect(dense.materializedByteCount == nil)
        #expect(dense.sparseMasks === snapshot)
        var merged = [UInt8](repeating: 222, count: side * side)
        #expect(page.mergeCPU(into: &merged, stride: side, skipping: 4..<5) == 1..<8)
        #expect(!page.hasMasks && !page.pendingWork)
        #expect(merged[3 * side + 3] == 6)
        #expect(merged[4 * side + 3] == 222)
        #expect(merged[side + 1] == 0)
        #expect(merged[7 * side + 8] == 0)
        #expect(merged[7 * side + 9] == 222)
        #expect(dense.texels == pixels)
    }

    @Test func resendAndEvictionAreIndependentOfEarlierSnapshots() throws {
        let page = SparseMaskPage()
        let a = try slot(1, 1)
        page.write(a, bytes: Array(1...12))
        let old = page.snapshot(width: side, height: side)
        old.stamp.acknowledge()
        page.acceptUploads()
        page.trimUnused()
        #expect(page.residency().checkInvariants())
        page.resend()
        let fresh = page.snapshot(width: side, height: side)
        #expect(fresh.needsReset(since: old.stamp))
        var pixels = [UInt8](repeating: 0, count: side * side)
        #expect(apply(fresh, after: old.stamp, pixels: &pixels).count == 1)
        #expect(pixels == old.makeTexels())
        page.evict()
        page.trimUnused()
        #expect(page.heapBytes == 0)
        #expect(old.makeTexels() == pixels)
    }
}
