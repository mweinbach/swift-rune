import Testing
@testable import Rune

#if canImport(CRuneOffscreenGL) || canImport(Metal)
@Suite("GPU instance storage after high-water frames")
struct RendererUploadCooldownTests {
    private func frame(_ count: Int, _ color: SIMD4<Float>) -> RenderFrame {
        var instances = [RenderInstance](repeating:
            RenderInstance(rect: SIMD4(-64, -64, 1, 1), fill: SIMD4(repeating: 1)), count: count)
        instances[0] = RenderInstance(rect: SIMD4(0, 0, 32, 32), fill: color)
        return RenderFrame(width: 32, height: 32, instances: instances)
    }

    private func trim(_ gpu: OffscreenGPURenderer) {
        #if canImport(Metal)
        gpu.metal.trimUnused()
        #else
        gpu.gl.trimUnused()
        #endif
    }

    @Test func burstReleaseDoesNotReuseStalePixelsOrInstanceReceipts() throws {
        let gpu: OffscreenGPURenderer
        do { gpu = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let large = frame(4096, SIMD4(1, 0, 0, 1))
        let small = frame(32, SIMD4(0, 1, 0, 1))
        let red = try gpu.renderOffscreen(large)
        let green = try gpu.renderOffscreen(small)
        let held = gpu.gpuResourceUsage().bytes(.instanceBuffers)
        #expect(held >= 4096 * 128)
        trim(gpu)
        let trimmed = gpu.gpuResourceUsage().bytes(.instanceBuffers)
        #expect(trimmed < held)
        #expect(gpu.windowResidency().owner(.instanceBuffers).allocatedBytes >= trimmed)
        #expect(try gpu.renderOffscreen(small).rgba == green.rgba)
        #expect(try gpu.renderOffscreen(large).rgba == red.rgba)
        #expect(red.rgba != green.rgba)
    }

    @Test func liveTwofoldShrinkDefersUntilNextUploadAndResetsAfterABurst() throws {
        let gpu: OffscreenGPURenderer
        do { gpu = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let large = frame(4096, SIMD4(0, 0, 1, 1))
        let medium = frame(1800, SIMD4(1, 0, 0, 1))
        _ = try gpu.renderOffscreen(large)
        let first = try gpu.renderOffscreen(medium)
        let held = gpu.gpuResourceUsage().bytes(.instanceBuffers)
        for _ in 0..<3 { trim(gpu) }
        #expect(gpu.gpuResourceUsage().bytes(.instanceBuffers) == held)
        _ = try gpu.renderOffscreen(large)
        _ = try gpu.renderOffscreen(medium)
        let afterBurst = gpu.gpuResourceUsage().bytes(.instanceBuffers)
        for _ in 0..<4 { trim(gpu) }
        #expect(gpu.gpuResourceUsage().bytes(.instanceBuffers) == afterBurst)
        let again = try gpu.renderOffscreen(medium)
        #expect(again.rgba == first.rgba)
        #expect(gpu.gpuResourceUsage().bytes(.instanceBuffers) < afterBurst)
        let third = try gpu.renderOffscreen(frame(1800, SIMD4(0, 1, 0, 1)))
        #expect(third.rgba != again.rgba)
    }
}
#endif
