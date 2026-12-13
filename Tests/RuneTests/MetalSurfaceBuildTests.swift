import Testing
@testable import Rune

@Suite("Surface pipeline formats")
struct SurfaceFormatPlanTests {
    @Test func secondaryTargetsKeepTheirFirstOccurrenceAndOmitThePrimary() {
        #expect(surfaceExtraFormats(primary: 1, requested: []).isEmpty)
        #expect(surfaceExtraFormats(primary: 1, requested: [1, 1]).isEmpty)
        #expect(surfaceExtraFormats(primary: 1, requested: [1, 2, 1, 3, 2, 4, 3]) == [2, 3, 4])
    }
}

#if canImport(Metal) && canImport(QuartzCore)
import Dispatch
@preconcurrency import Metal

@MainActor
@Suite("Lazy native surface pipeline preparation")
struct MetalSurfaceBuildTests {
    @Test func multipleFormatsBuildOnceAndDrawOnPrimaryExtraAndLateTargets() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let primary = MTLPixelFormat.bgra8Unorm_srgb
        let extra = MTLPixelFormat.rgba16Float
        let other = MTLPixelFormat.bgra8Unorm
        let late = MTLPixelFormat.rgba8Unorm
        let ready = DispatchSemaphore(value: 0)
        let building = SurfaceRenderer.build(device: device, pixelFormat: primary,
                                             extraFormats: [primary, extra, other, extra]) { ready.signal() }
        try #require(ready.wait(timeout: .now() + 30) == .success)
        let renderer = try #require(try SurfaceRenderer.finish(building))
        #expect(try SurfaceRenderer.finish(building) == nil)
        #expect(renderer.extraFormats == [extra, other])
        for format in [primary, extra, other] {
            #expect(renderer.hasFormat(format))
            #expect(try renderer.addFormat(format) == false)
        }
        #expect(!renderer.hasFormat(late))
        #expect(try renderer.addFormat(late))
        #expect(try renderer.addFormat(late) == false)
        #expect(renderer.extraFormats == [extra, other, late])

        let surface = NativeSurface()
        try surface.pushBytes(ByteFrame.synthetic(width: 4, height: 4, index: 0), frameId: 1)
        let draw = SurfaceDraw(surface: surface, beforeInstance: 0, rect: [0, 0, 4, 4])
        for format in [primary, extra, late] {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 4, height: 4, mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.renderTarget]
            let target = try #require(device.makeTexture(descriptor: desc))
            let command = try #require(queue.makeCommandBuffer())
            try renderer.prepare(draws: [draw], viewport: (4, 4), commandBuffer: command).get()
            try #require(renderer.count == 1)
            renderer.encodeWaits(on: command)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
            renderer.draw(encoder: encoder, index: 0, pixelFormat: format)
            encoder.endEncoding()
            renderer.submit(command)
            command.waitUntilCompleted()
            #expect(command.status == .completed)
        }
    }

    @Test func adoptionOnlyCompilesTargetsRegisteredAfterTheWorkerStarted() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        let draws = [SurfaceDraw(surface: NativeSurface(), beforeInstance: 0, rect: [0, 0, 8, 8])]
        renderer.addFormat(.rgba16Float)
        renderer.addFormat(.rgba16Float)
        let ready = DispatchSemaphore(value: 0)
        renderer.buildSurfaces(draws, pixelFormat: .bgra8Unorm_srgb) { ready.signal() }
        try #require(ready.wait(timeout: .now() + 30) == .success)
        renderer.addFormat(.rgba8Unorm)
        try #require(renderer.pollSurfaceBuild())
        let surface = try #require(renderer.activeSurfaceRenderer)
        #expect(surface.extraFormats == [.rgba16Float, .rgba8Unorm])
        #expect(renderer.surfaceFormatCompiles == 1)
    }

    @Test func liveFramesBuildOnceOnDemandAndWakeForAdoption() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        let draws = [SurfaceDraw(surface: NativeSurface(), beforeInstance: 0, rect: [0, 0, 8, 8])]
        let ready = DispatchSemaphore(value: 0)
        renderer.setFrameWake(Waker { ready.signal() })
        #expect(renderer.acquireSurfaceRenderer([], pixelFormat: .bgra8Unorm) == nil)
        #expect(!renderer.surfacesPending)
        #expect(renderer.acquireSurfaceRenderer(draws, pixelFormat: .bgra8Unorm) == nil)
        #expect(renderer.surfacesPending)
        #expect(renderer.asyncPipelinesPending)
        renderer.buildSurfaces(draws, pixelFormat: .bgra8Unorm) { ready.signal() }
        try #require(ready.wait(timeout: .now() + 30) == .success)
        #expect(renderer.takeAsyncPipelineRefresh())
        #expect(!renderer.takeAsyncPipelineRefresh())
        #expect(!renderer.surfacesPending)
        let built = try #require(renderer.activeSurfaceRenderer)
        #expect(built.extraFormats.isEmpty)
        #expect(renderer.surfaceFormatCompiles == 0)
        #expect(renderer.acquireSurfaceRenderer(draws, pixelFormat: .bgra8Unorm) === built)
        // The consumer still needs to prepare([]) on the release frame.
        #expect(renderer.acquireSurfaceRenderer([], pixelFormat: .bgra8Unorm) === built)
        #expect(ready.wait(timeout: .now()) == .timedOut)
    }

    @Test func captureAdoptsAnInFlightBuildBeforeReturning() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        let draws = [SurfaceDraw(surface: NativeSurface(), beforeInstance: 0, rect: [0, 0, 8, 8])]
        renderer.setFrameWake(Waker {})
        renderer.buildSurfaces(draws, pixelFormat: .bgra8Unorm_srgb) {}
        #expect(renderer.surfacesPending)
        let surfaceRenderer = try renderer.withSyncElementShaders {
            try #require(renderer.acquireSurfaceRenderer(draws, pixelFormat: .bgra8Unorm_srgb))
        }
        #expect(!renderer.surfacesPending)
        #expect(renderer.activeSurfaceRenderer === surfaceRenderer)
        #expect(!renderer.takeAsyncPipelineRefresh())
    }
}
#endif
