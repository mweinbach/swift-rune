import Foundation
import Testing
import RuneRef
#if canImport(Dispatch)
import Dispatch
#endif
#if canImport(Metal)
@preconcurrency import Metal
#endif
@testable import Rune
@testable import RuneGpuCompute

@Suite("GpuComputeExampleTests", .serialized)
struct GpuComputeExampleTests {
    @Test("Uniform layout, workgroup counts, cache path, and CPU pattern reference match upstream gpu-compute")
    func layoutWorkgroupsAndReferenceColor() {
        #expect(MemoryLayout<GpuComputeParams>.stride == 16)
        #expect(MemoryLayout<GpuComputePlace>.stride == 32)
        #expect(MemoryLayout<GpuComputePlace>.alignment == 16)
        #expect(MemoryLayout<GpuComputeDispatchCounts>.stride == 12)

        #expect(GpuComputeGfx.slot == 1)
        #expect(GpuComputeGfx.width == 320.0)
        #expect(GpuComputeGfx.height == 200.0)
        #expect(GpuComputeGfx.textureSize == SIMD2<UInt32>(640, 400))
        #expect(GpuComputeGfx.expectedWorkgroups() == GpuComputeDispatchCounts(x: 80, y: 50, z: 1))
        #expect(GpuComputeGfx.expectedWorkgroups(for: SIMD2<UInt32>(9, 17)) == GpuComputeDispatchCounts(x: 2, y: 3, z: 1))

        let cacheURL = GpuComputeGfx.cacheFile(environment: ["RUNE_DIRS_ROOT": "/tmp/rune-gpu-compute-root"])
        #expect(cacheURL.lastPathComponent == "pipelines.bin")
        #expect(cacheURL.path.contains("gpu-compute"))

        let c0 = GpuComputeGfx.samplePatternColor(x: 320, y: 200, time: 0.0)
        let c1 = GpuComputeGfx.samplePatternColor(x: 320, y: 200, time: 0.5)
        #expect(c0.w == 1.0 && c1.w == 1.0)
        #expect(c0 != c1)
    }

    #if canImport(Metal) && canImport(QuartzCore)
    @Test("RuneGpuCompute PatternCompositor paints the effect slot, moves across frames, and persists pipeline cache")
    func computeRendererPaintsSlotMovesAndCachesPipelines() throws {
        guard let renderer = try? MetalRenderer() else { return }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gpu-compute-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheURL = dir.appendingPathComponent("pipelines.bin")

        let w = 400
        let h = 300
        let app = RuneGpuComputeApp.makeApp(cacheFile: cacheURL, preferAsyncBuild: false)
        let runtime = app.makeRuntime(viewport: Vec2(Float(w), Float(h)), pixelScale: 1.0, systemDark: true)

        let targetDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        targetDesc.usage = [.renderTarget, .shaderRead]
        targetDesc.storageMode = .shared
        let target = try #require(renderer.device.makeTexture(descriptor: targetDesc))

        let pattern = PatternCompositor(cacheFile: cacheURL, preferAsyncBuild: false)
        #expect(pattern.isAnimating)
        #expect(pattern.features.contains(.requiresMetal))

        func drawFrame(at time: Double, dt: Float) throws -> [UInt8] {
            let rf = runtime.renderFrame(at: time)
            let cb = try #require(renderer.commandQueue.makeCommandBuffer())
            _ = try renderer.encodeCompositor(
                AnyCompositor(pattern),
                frame: rf,
                into: target,
                commandBuffer: cb,
                runtime: runtime,
                dt: dt,
                updateMilliseconds: 0
            )
            cb.commit()
            cb.waitUntilCompleted()
            var px = [UInt8](repeating: 0, count: w * h * 4)
            target.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return px
        }

        let shown = try drawFrame(at: 0.0, dt: 0.0)
        #expect(pattern.hasEngine)
        #expect(pattern.dispatchCount == 1)
        #expect(pattern.paintCount == 1)
        #expect(pattern.lastObservedCounts == GpuComputeDispatchCounts(x: 80, y: 50, z: 1))

        let rect = try #require(runtime.presented("pattern")?.rect)
        #expect(rect[2] == GpuComputeGfx.width)
        #expect(rect[3] == GpuComputeGfx.height)

        func pixel(_ px: [UInt8], x: Int, y: Int) -> [UInt8] {
            let i = (y * w + x) * 4
            return Array(px[i..<(i + 4)])
        }
        let cx = Int(rect[0] + rect[2] / 2.0)
        let cy = Int(rect[1] + rect[3] / 2.0)
        let bg = pixel(shown, x: 0, y: 0)
        let firstCenter = pixel(shown, x: cx, y: cy)
        #expect(firstCenter != bg, "the slot shows the compute shader's output")

        let later = try drawFrame(at: 0.5, dt: 0.5)
        let laterCenter = pixel(later, x: cx, y: cy)
        #expect(laterCenter != firstCenter, "the compute pattern moves over time")

        // Verify binary archive persistence and warm reload when supported on this device.
        if pattern.savedBinaryArchive {
            #expect(FileManager.default.fileExists(atPath: cacheURL.path))
            let reloaded = try GpuComputeEngine(
                device: renderer.device,
                key: renderer.deviceKey,
                cacheFile: cacheURL
            )
            #expect(reloaded.key == renderer.deviceKey)
        }

        // releaseGpu drops the engine and key cleanly.
        pattern.releaseGpu()
        #expect(!pattern.hasEngine)
        #expect(pattern.key == nil)
    }

    @Test("PatternCompositor builds pipelines asynchronously via CompositorFrame.gpuHandle() and adopts on next frame")
    func asyncWorkerBuildViaGpuHandleAndHeadlessSnapshot() throws {
        guard let renderer = try? MetalRenderer() else { return }

        let w = 400
        let h = 300
        let runtime = RuneGpuComputeApp.makeApp(cacheFile: nil, preferAsyncBuild: true)
            .makeRuntime(viewport: Vec2(Float(w), Float(h)), pixelScale: 1.0, systemDark: true)

        let targetDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        targetDesc.usage = [.renderTarget, .shaderRead]
        targetDesc.storageMode = .shared
        let target = try #require(renderer.device.makeTexture(descriptor: targetDesc))

        let pattern = PatternCompositor(cacheFile: nil, preferAsyncBuild: true)
        func step(at time: Double, dt: Float) throws {
            let rf = runtime.renderFrame(at: time)
            let cb = try #require(renderer.commandQueue.makeCommandBuffer())
            _ = try renderer.encodeCompositor(
                AnyCompositor(pattern),
                frame: rf,
                into: target,
                commandBuffer: cb,
                runtime: runtime,
                dt: dt,
                updateMilliseconds: 0
            )
            cb.commit()
            cb.waitUntilCompleted()
        }

        // Frame 1 kicks off the worker thread via frame.gpuHandle() while drawing UI.
        try step(at: 0.0, dt: 0.0)
        let deadline = Date().addingTimeInterval(10.0)
        while !pattern.hasEngine && !pattern.hasPendingWorkerEngine && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        // Frame 2 adopts the worker-built engine and dispatches compute + blit.
        try step(at: 0.016, dt: 0.016)
        #expect(pattern.hasEngine)
        #expect(pattern.dispatchCount >= 1)
        #expect(pattern.paintCount >= 1)

        // End-to-end HeadlessRunner GPU snapshot smoke test.
        let snapApp = RuneGpuComputeApp.makeApp(cacheFile: nil, preferAsyncBuild: false)
        var args = ToolingArgs()
        args.pixelScale = 1.0
        args.requireGPU = true
        let output = try HeadlessRunner.run(snapApp, args: args)
        let bgPx = output.finalFrame.pixel(x: 2, y: 2)
        let centerPx = output.finalFrame.pixel(x: 200, y: 165)
        #expect(centerPx != bgPx)
    }
    #endif
}
