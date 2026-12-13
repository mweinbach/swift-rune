import Foundation
import Testing
@testable import Rune

@Suite("Linux rest heap reclamation", .serialized)
struct WindowHeapProbeTests {
    private typealias Sample = WindowHeapSample
    private typealias Probe = WindowHeapProbe

    @Test func completionArmsOneCooldownAndNoPeriodicTimer() {
        var state = HeapTrimState.idle(lastDone: nil)
        #expect(stepHeapTrim(state: &state, event: .rested(now: 1)) == [.trim])
        #expect(stepHeapTrim(state: &state, event: .rested(now: 90)).isEmpty)
        #expect(stepHeapTrim(state: &state, event: .finished(now: 100)).isEmpty)
        #expect(stepHeapTrim(state: &state, event: .finished(now: 101)).isEmpty)
        #expect(stepHeapTrim(state: &state, event: .rested(now: 97)).isEmpty)
        #expect(stepHeapTrim(state: &state, event: .rested(now: 129.999)).isEmpty)
        #expect(stepHeapTrim(state: &state, event: .rested(now: 130)) == [.trim])
    }

    @Test func explicitEnvironmentOptOutIsCaseInsensitive() {
        for disabled in [" 0 ", "NO", "off", "FaLsE\n"] { #expect(!envAllowsHeapTrim(disabled)) }
        for enabled in ["", "1", "yes", "never", "true"] { #expect(envAllowsHeapTrim(enabled)) }
        #expect(envAllowsHeapTrim(nil))
        #expect(!HeapTrimSettings.isTrimEnabled(env: ["RUNE_MALLOC_TRIM": "0"]))
    }

    private func scripted(_ measurements: [Sample], mask: UInt64 = .max) -> Probe {
        var offset = 0
        return Probe.sampleTier(size: 32_768, minimum: 32_768, mask: mask, sample: {
            defer { offset += 1 }
            return measurements[offset % measurements.count]
        }, allocate: { _ in true }, release: {}, retry: { _, _ in })
    }

    @Test func allocatorDeltasWrapAndKeepChannelsIndependent() {
        let zero = Sample(arena: 0)
        #expect(scripted([zero, Sample(arena: 32_768), zero]) == .confirmed)
        #expect(scripted([Sample(arena: 32_768), Sample(arena: 0, mapped: 32_768), Sample(arena: 32_768)]) == .confirmed)
        let wrap = Sample(arena: UInt64(UInt32.max) - 20)
        #expect(scripted([wrap, Sample(arena: 32_747), wrap], mask: UInt64(UInt32.max)) == .confirmed)
        #expect(scripted([wrap, Sample(arena: 32_747), wrap]) == .inconclusive)
        #expect(scripted([zero, Sample(arena: 1 << 30), zero]) == .inconclusive)
        #expect(scripted([zero]) == .foreign)
        #expect(scripted([zero, Sample(arena: 32_768), Sample(arena: 32_768)]) == .inconclusive)
        // Growth in one channel followed by a drop in a different one is not proof.
        #expect(scripted([Sample(arena: 0, mapped: 32_768), Sample(arena: 32_768, mapped: 32_768),
                          Sample(arena: 32_768)]) == .inconclusive)
    }

    @Test func noiseAndSingleHitRemainRetryable() {
        var iteration = 0
        var released = 0
        var noisy = [Bool]()
        let result = Probe.sampleTier(size: 10, minimum: 10, mask: .max, sample: {
            defer { iteration += 1 }
            return Sample(arena: iteration == 1 ? 10 : (iteration == 4 ? 1 : 0))
        }, allocate: { _ in true }, release: { released += 1 }, retry: { _, noise in noisy.append(noise) })
        #expect(result == .inconclusive)
        #expect(released == 8)
        #expect(noisy == [false, true, true, true, true, true, true])
        var cache = Probe.Cache.unknown
        #expect(!cache.resolve { .inconclusive })
        #expect(!cache.resolve { .allocationFailed })
        #expect(cache.resolve { .confirmed })
        #expect(cache.resolve { Issue.record("confirmed allocator was probed again"); return nil })
        cache = .unknown
        #expect(!cache.resolve { .foreign })
        #expect(!cache.resolve { Issue.record("foreign allocator was probed again"); return .confirmed })
    }

    @Test func mappedFallbackIsReservedForFailedAllocations() {
        var held = 0
        var attempts: [Int] = []
        let result = Probe.probe(sizes: .init(primary: 16, mapped: 128, lowMemory: 64), mask: .max,
            sample: { Sample(arena: 10, mapped: UInt64(held)) },
            allocate: { size in
                attempts.append(size)
                if size == 128 { return false }
                held = size == 16 ? 0 : 32
                return true
            }, release: { held = 0 }, retry: { _, _ in })
        #expect(result == .confirmed)
        #expect(attempts == [16, 16] + Array(repeating: 128, count: 8) + [64, 64])
        let failed = Probe.probe(mask: .max, sample: { Sample(arena: 0) },
                                 allocate: { _ in false },
                                 release: { Issue.record("released failed allocation") }, retry: { _, _ in })
        #expect(failed == .inconclusive)
    }

    @Test func startupTrimRetriesOnlyFailedStarts() {
        var startup = PostCompileTrim.pending
        #expect(startup.start() == true)
        #expect(startup.start() == false)
        startup.finish(completed: false)
        #expect(startup.start() == true)
        startup.finish(completed: true)
        startup.finish(completed: false)
        #expect(startup.start() == false)
        #expect(startup == .done)
    }

    #if os(Linux) && canImport(Glibc) && canImport(Dispatch)
    @Test func liveWorkerCoalescesConcurrentWindows() {
        guard HeapTrimSettings.isTrimEnabled() else { return }
        let coordinator = WindowHeapTrim()
        coordinator.postCompile()
        coordinator.postCompile()
        coordinator.waitIdle()
        #expect(coordinator.trimCalls == 0)
        let recognized = coordinator.usesGlibcAllocator()
        DispatchQueue.concurrentPerform(iterations: 24) { _ in
            coordinator.schedule(forceCHeap: !recognized)
        }
        coordinator.waitIdle()
        #expect(coordinator.trimCalls == 1)
        #expect(coordinator.lastDuration >= 0)
        coordinator.schedule(forceCHeap: true)
        coordinator.waitIdle()
        #expect(coordinator.trimCalls == 1)
    }
    #endif
}
