#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Android surface probing and Choreographer pacing")
struct AndroidSurfaceSelectionTests {
    private final class Resource {
        let backend: GpuBackend
        init(_ backend: GpuBackend) { self.backend = backend }
    }

    @Test func cachesEachBackendInstanceSeparately() {
        let cache = AndroidBackendInstances<Resource>()
        let vulkan = cache.instance(.vulkan, make: Resource.init)
        let gl = cache.instance(.gl, make: Resource.init)
        #expect(vulkan !== gl)
        #expect(cache.instance(.vulkan, make: Resource.init) === vulkan)
        #expect(cache.instance(.gl, make: Resource.init) === gl)
    }

    @Test func healthyFirstChoiceNeverProbesGL() throws {
        var probed: [GpuBackend] = []
        let result: AndroidAcquiredSurface<GpuBackend, GpuBackend, Bool> = try AndroidSurfaceGuard.select(
            backends: [[.vulkan], [.gl]], instance: { probed.append($0); return $0 },
            makeSurface: { source, _ in source },
            makeGPU: { source, _, backend in (source, backend, true) },
            configure: { gpu, surface in gpu == surface }
        )
        #expect(probed == [.vulkan])
        #expect(result.gpu == .vulkan)
        #expect(result.configured)
    }

    @Test func dropsFailedSurfaceBeforeFallback() throws {
        for failure in 0..<5 {
            weak var vulkanSurface: Resource?
            let result: AndroidAcquiredSurface<GpuBackend, Resource, GpuBackend> = try AndroidSurfaceGuard.select(
                backends: [[.vulkan], [.gl]], instance: { $0 },
                makeSurface: { _, backend in
                    if backend == .vulkan {
                        if failure == 0 { throw AndroidSurfaceError("window refused") }
                        let result = Resource(.vulkan)
                        vulkanSurface = result
                        return result
                    }
                    #expect(vulkanSurface == nil)
                    return Resource(.gl)
                },
                makeGPU: { source, _, _ in
                    if source == .vulkan {
                        if failure == 1 { throw AndroidSurfaceError("adapter creation failed") }
                        if failure == 2 { return (source, GpuBackend.gl, true) }
                        if failure == 3 { return (source, source, false) }
                    }
                    return (source, source, true)
                },
                configure: { gpu, _ in
                    if gpu == .vulkan { throw AndroidSurfaceError("swapchain allocation failed") }
                    return gpu
                }
            )
            #expect(result.configured == .gl)
            #expect(result.surface.backend == .gl)
        }
    }

    @Test func reportsAllFailuresAndInvalidMasks() {
        do {
            _ = try AndroidSurfaceGuard.select(
                backends: [[], [.gl, .vulkan], [.vulkan], [.gl]],
                instance: { $0 },
                makeSurface: { _, backend in backend },
                makeGPU: { _, _, backend in (backend, backend, true) },
                configure: { (gpu, _) -> Int in throw AndroidSurfaceError("cannot configure \(gpu)") }
            )
            Issue.record("unusable adapters must fail")
        } catch {
            #expect(error.message.components(separatedBy: "expected a single backend mask").count == 3)
            #expect(error.message.contains("cannot configure vulkan"))
            #expect(error.message.contains("cannot configure gl"))
        }
    }

    @Test func recoversFailedAndLostCachedDevices() throws {
        for mode in 0...6 {
            var stored: [GpuBackend] = []
            var discarded = 0
            var probes: [GpuBackend] = []
            let prewarm = mode == 1 || mode == 2
            let origin: AndroidCachedGPUOrigin = prewarm ? .prewarm : .verified(hasPresented: mode != 3)
            let result = try AndroidSurfaceGuard.acquireConfigured(
                cached: (GpuBackend.vulkan, origin),
                backendOf: { $0 },
                isLost: { _ in mode == 3 || mode == 4 },
                surfaceForCachedGPU: { _ in
                    if mode == 5 { throw AndroidSurfaceError("window replaced") }
                    return true
                },
                isSupported: { _, _ in mode != 2 && mode != 6 },
                discardCached: { discarded += 1 },
                instance: { probes.append($0); return $0 },
                makeSurface: { _, _ in false },
                makeGPU: { _, _, backend in (backend, backend, true) },
                configure: { gpu, cached in
                    if cached, mode == 1 { throw AndroidSurfaceError("out of memory") }
                    return gpu
                },
                storeVerified: { stored.append($0) }
            )
            let expected: GpuBackend = [0, 2, 4].contains(mode) ? .vulkan : .gl
            #expect(result.gpu == expected)
            #expect(result.configured == expected)
            #expect(result.replacedGPU == (mode != 0))
            #expect(discarded == (mode != 0 ? 1 : 0))
            #expect(probes == (mode == 0 ? [] : [expected]))
            #expect(stored == [expected])
        }
    }

    @Test func choreographerClockRejectsStaleSamplesAndNeverGoesBackwards() throws {
        #expect(AndroidSurfaceGuard.frameTarget(now: 10, lagNanos: 100_000_000) == 9.9)
        #expect(AndroidSurfaceGuard.frameTarget(now: 10, lagNanos: -50_000_000) == 10.05)
        for lag: Int64 in [0, .min, .max, -50_000_001, 100_000_001] {
            #expect(AndroidSurfaceGuard.frameTarget(now: 10, lagNanos: lag) == nil)
        }
        #expect(AndroidSurfaceGuard.frameTarget(now: 0, lagNanos: 1) == nil)
        var clock = AndroidFrameTargetClock()
        #expect(clock.advance(now: 4, scale: 2, lagNanos: 10_000_000) == 3.98)
        #expect(clock.advance(now: 4.01, scale: 2, lagNanos: 20_000_000) == 3.98)
        #expect(clock.advance(now: 4.02, scale: 2, lagNanos: 0) == 4.02)
        #expect(clock.advance(now: 4.02, scale: 0, lagNanos: -20_000_000) == 4.02)
    }

    @Test func pacedPresentationPrefersMailboxAndAvoidsTearing() {
        #expect(AndroidSurfaceGuard.presentMode([.fifo, .mailbox]) == .mailbox)
        #expect(AndroidSurfaceGuard.presentMode([.immediate, .fifo]) == .autoVsync)
        #expect(AndroidSurfaceGuard.presentMode([]) == .autoVsync)
        for backend: GpuBackend in [.vulkan, .gl, .metal] {
            for plain in [true, false] {
                for lost in [true, false] {
                    #expect(AndroidSurfaceGuard.canOffloadPresent(
                        backend: backend, submitsPlainly: plain, gpuLost: lost
                    ) == (backend == .vulkan && plain && !lost))
                }
            }
        }
    }
}
#endif
