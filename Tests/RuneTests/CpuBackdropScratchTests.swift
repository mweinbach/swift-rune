import RuneRef
import Testing
@testable import Rune

@Suite("Retained CPU backdrop buffers")
struct CpuBackdropScratchTests {
    private typealias Blur = BackdropPyramid
    private typealias Quad = SIMD4<Float>
    private let viewport: (UInt32, UInt32) = (637, 521)
    private let panel: Quad = [56, 31, 80, 71]

    private func draw(_ scratch: Blur.Scratch?, rect: Quad, sigma: Float, seed: UInt32,
                      nearestEven: Bool = true) throws -> Blur.Blurred {
        let record = try #require(Blur.plan(rect: rect, sigma: sigma, viewport: viewport))
        let window: @Sendable (UInt32, UInt32) -> Quad = { x, y in
            let r = Float((x &* 131 ^ seed) & 255) / 255
            let g = Float((y &* 113 ^ seed) & 255) / 255
            return [r, g, (r + g) / 2, 1]
        }
        if let scratch {
            let workers = CpuBootSpawnExec(3)
            return Blur.blur(record: record, viewport: viewport, nearestEven: nearestEven,
                             scratch: scratch, threads: workers.threads, run: workers.run, window: window)
        }
        return Blur.blur(record: record, viewport: viewport, nearestEven: nearestEven,
                         run: { $0() }, window: window)
    }

    @Test func retainedOutputsAndClippedRegionsMatchFreshStorage() throws {
        let scratch = Blur.Scratch()
        let first = try draw(scratch, rect: panel, sigma: 6, seed: 15)
        let point: SIMD2<Float> = [79.5, 62.5]
        let expected = first.sample(at: point)
        for i: UInt32 in 0...3 {
            let rect: Quad = i.isMultiple(of: 2) ? [586, 477, 80, 76] : panel
            let sigma: Float = i < 2 ? 9.7 : 1.9
            let even = i != 3
            let fresh = try draw(nil, rect: rect, sigma: sigma, seed: i, nearestEven: even)
            let pooled = try draw(scratch, rect: rect, sigma: sigma, seed: i, nearestEven: even)
            for y in stride(from: 0, to: 79, by: 5) {
                for x in stride(from: 0, to: 88, by: 5) {
                    let p = SIMD2<Float>(rect.x + Float(x) + 0.25, rect.y + Float(y) + 0.5)
                    #expect(pooled.sample(at: p) == fresh.sample(at: p))
                }
            }
            #expect(first.sample(at: point) == expected)
        }
        #expect(scratch.stats.reuses > 0)
        scratch.releaseAll()
        #expect(first.sample(at: point) == expected)
        #expect(scratch.stats.retainedBytes == 0)
    }

    @Test func warmedStorageIsReusedTrimmedAndReleased() throws {
        let scratch = Blur.Scratch()
        _ = try draw(scratch, rect: panel, sigma: 8, seed: 11)
        let warm = scratch.stats
        _ = try draw(scratch, rect: panel, sigma: 8, seed: 15)
        #expect(warm.retainedBytes > 0)
        #expect(scratch.stats.retainedBytes == warm.retainedBytes)
        #expect(scratch.stats.allocations == warm.allocations)
        #expect(scratch.stats.reuses > warm.reuses)

        // The full window buffer alone exceeds the 4 MiB retention ceiling.
        _ = try draw(scratch, rect: [0, 0, 637, 521], sigma: 6, seed: 1)
        #expect(scratch.stats.largestBuffer <= 4 * 1024 * 1024)
        scratch.trimUnused()
        let burst = scratch.stats.retainedBytes
        #expect(burst > warm.retainedBytes)
        _ = try draw(scratch, rect: panel, sigma: 6, seed: 2)
        scratch.trimUnused()
        #expect(scratch.stats.retainedBytes > 0)
        #expect(scratch.stats.retainedBytes < burst)
        scratch.trimUnused()
        #expect(scratch.stats.retainedBytes == 0)

        var output: Blur.Blurred? = try draw(scratch, rect: panel, sigma: 1.6, seed: 3)
        scratch.releaseAll()
        #expect(output != nil)
        output = nil
        #expect(scratch.stats.retainedBytes == 0)
    }
}
