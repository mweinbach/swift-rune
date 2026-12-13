import Testing
@testable import Rune

@Suite("Preserving swapchain copy history")
struct CopyRingTests {
    private typealias Rect = SIMD4<UInt32>
    private let large = (UInt32(600), UInt32(400))
    private let small = (UInt32(200), UInt32(100))
    private let target = CopyRingTarget.preserving(generation: 7, bufferCount: 2)
    private let dot = Rect(10, 10, 5, 7)

    @Test(arguments: [UInt8(2), 3, 4])
    func seedsEachBufferThenReplaysOnlyTheMissedRegions(buffers: UInt8) {
        let target = CopyRingTarget.preserving(generation: 8, bufferCount: buffers)
        var ring = CopyRing()
        var expected: [Rect] = []
        for index in 0..<Int(buffers) + 5 {
            let rect = Rect(3, UInt32(30 * index), 4, 5)
            let plan = ring.planCopy(target, size: large, partial: true, rects: [rect])
            expected.append(rect)
            if index < buffers {
                #expect(plan == .whole)
                #expect(ring.seededFrames == index + 1)
            } else {
                expected.removeFirst()
                #expect(ring.isSeeded)
                #expect(plan == .subRects(expected))
            }
        }
        for _ in 0...buffers { _ = ring.planCopy(target, size: large, partial: true, rects: [dot]) }
        #expect(ring.planCopy(target, size: large, partial: true, rects: [dot]) == .subRects([dot]))
    }

    @Test func resizeReplacementWholeAndUnsupportedTargetsResetTheHistory() {
        var ring = CopyRing()
        ring.noteWhole(target, size: large)
        #expect(ring.seededFrames == 1)
        #expect(ring.planCopy(target, size: large, partial: true, rects: [dot]) == .whole)
        #expect(ring.isSeeded)
        #expect(ring.planCopy(target, size: small, partial: true, rects: [dot]) == .whole)
        #expect(ring.seededFrames == 1)
        _ = ring.planCopy(target, size: small, partial: true, rects: [dot])
        #expect(ring.isSeeded)
        let replacement = CopyRingTarget.preserving(generation: 8, bufferCount: 2)
        #expect(ring.planCopy(replacement, size: small, partial: true, rects: [dot]) == .whole)
        #expect(!ring.isSeeded)
        _ = ring.planCopy(replacement, size: small, partial: true, rects: [dot])
        #expect(ring.planCopy(replacement, size: small, partial: false, rects: [dot]) == .whole)
        #expect(ring.seededFrames == 1)
        for bad in [CopyRingTarget.nonPreserving, .preserving(generation: 0, bufferCount: 2),
                    .preserving(generation: 1, bufferCount: 1), .preserving(generation: 1, bufferCount: 5)] {
            ring.noteWhole(target, size: small)
            #expect(ring.planCopy(bad, size: small, partial: true, rects: [dot]) == .whole)
            #expect(ring.seededFrames == 0 && !ring.isSeeded)
        }
        ring.noteWhole(target, size: (0, 3))
        #expect(ring.seededFrames == 0)
    }

    @Test func sixtyPercentCopiesWholeAndAgesOutWithoutDiscardingTheSeed() {
        var ring = CopyRing()
        ring.noteWhole(target, size: small)
        _ = ring.planCopy(target, size: small, partial: true, rects: [dot])
        let below = Rect(0, 0, 119, 100)
        #expect(ring.planCopy(target, size: small, partial: true, rects: [below]) == .subRects([below]))
        #expect(ring.planCopy(target, size: small, partial: true, rects: [Rect(0, 0, 120, 100)]) == .whole)
        #expect(ring.isSeeded)
        #expect(ring.planCopy(target, size: small, partial: true, rects: [dot]) == .whole)
        #expect(ring.planCopy(target, size: small, partial: true, rects: [dot]) == .subRects([dot]))
        ring.noteWhole(target, size: (.max, .max))
        let half = Rect(0, 0, UInt32.max / 2, .max)
        _ = ring.planCopy(target, size: (.max, .max), partial: true, rects: [half])
        #expect(ring.planCopy(target, size: (.max, .max), partial: true, rects: [dot]) == .subRects([half]))
    }

    @Test func clippedOverlappingAndSparseRectanglesProduceDisjointBoundedCopies() throws {
        var ring = CopyRing()
        ring.noteWhole(target, size: small)
        _ = ring.planCopy(target, size: small, partial: true, rects: [Rect(190, 90, .max, .max)])
        let next = ring.planCopy(target, size: small, partial: true,
                                 rects: [Rect(180, 80, 10, 10), Rect(199, 0, 0, 9)])
        #expect(next == .subRects([Rect(180, 80, 20, 20)]))
        #expect(ring.planCopy(target, size: small, partial: true, rects: [Rect(200, 100, 1, 1)]) == .whole)
        #expect(!ring.isSeeded)
        ring.noteWhole(target, size: large)
        let points = (0..<19).map { Rect(UInt32(20 * $0), 5, 4, 4) }
        _ = ring.planCopy(target, size: large, partial: true, rects: points)
        let plan = ring.planCopy(target, size: large, partial: true, rects: [dot])
        guard case .subRects(let copies) = plan else { Issue.record("Expected sparse subrects"); return }
        #expect(copies.count <= FrameDamage.maxRects)
        for (index, a) in copies.enumerated() {
            for b in copies.dropFirst(index + 1) {
                let separate = a.x + a.z < b.x || b.x + b.z < a.x || a.y + a.w < b.y || b.y + b.w < a.y
                #expect(separate)
            }
        }
        for point in points + [dot] {
            let covered = copies.contains {
                point.x >= $0.x && point.y >= $0.y && point.x + point.z <= $0.x + $0.z && point.y + point.w <= $0.y + $0.w
            }
            #expect(covered)
        }
    }

    @Test func nativeEdgesStayIndependentOfTheCopyListAndFailedPresentsDiscardHistory() {
        var ring = CopyRing()
        var seen: [Int32] = []
        func present(_ x: Int32, _ succeeds: Bool = true) {
            let current = [x, 10, x + 4, 14]
            _ = current.withUnsafeBufferPointer { dirty in
                ring.submit(target, width: 128, height: 128, dirty: dirty.baseAddress, count: 1) { p, n in
                    seen = Array(UnsafeBufferPointer(start: p, count: Int(n) * 4))
                    return succeeds ? 1 : 0
                }
            }
            #expect(current == [x, 10, x + 4, 14])
        }
        present(1)
        #expect(seen.isEmpty)
        present(21)
        #expect(seen.isEmpty && ring.isSeeded)
        present(41, false)
        #expect(seen == [21, 10, 25, 14, 41, 10, 45, 14])
        #expect(!ring.isSeeded && ring.seededFrames == 0)
        present(61)
        #expect(seen.isEmpty)
        present(81)
        #expect(seen.isEmpty)
        present(101)
        #expect(seen == [81, 10, 85, 14, 101, 10, 105, 14])
    }

    @Test(arguments: [2, 3, 4])
    func rotatingBackBuffersMatchTheCompleteRetainedImage(buffers: Int) {
        let width = 96, height = 64
        let target = CopyRingTarget.preserving(generation: 12, bufferCount: UInt8(buffers))
        var ring = CopyRing()
        var retained = [UInt8](repeating: 0, count: width * height)
        var back = Array(repeating: retained, count: buffers)
        for step in 1...160 {
            let index = step % buffers
            let full = step % 23 == 0
            let rect = full ? Rect(0, 0, 96, 64) : Rect(UInt32(step * 37 % 84), UInt32(step * 23 % 52), 12, 12)
            for y in Int(rect.y)..<Int(rect.y + rect.w) {
                let start = width * y + Int(rect.x)
                for i in start..<start + Int(rect.z) { retained[i] = UInt8(step) }
            }
            switch ring.planCopy(target, size: (96, 64), partial: !full, rects: [rect]) {
            case .whole: back[index] = retained
            case .subRects(let copies):
                for r in copies {
                    for y in Int(r.y)..<Int(r.y + r.w) {
                        let start = width * y + Int(r.x)
                        for i in start..<start + Int(r.z) { back[index][i] = retained[i] }
                    }
                }
            }
            #expect(back[index] == retained, "Buffer \(index), frame \(step)")
        }
    }
}
