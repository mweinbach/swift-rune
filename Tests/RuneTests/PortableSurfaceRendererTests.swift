#if canImport(CRuneOffscreenGL) && canImport(CRuneGL) && !canImport(Metal)
import Dispatch
import Foundation
import RuneRef
import Testing
@testable import Rune

@MainActor
@Suite("Standalone OpenGL surface pass")
struct PortableSurfaceRendererTests {
    private func render(_ context: OffscreenGLContext, width: Int, height: Int,
                        _ draw: () throws -> Void) throws -> Frame {
        typealias Viewport = @convention(c) (Int32, Int32, Int32, Int32) -> Void
        typealias ClearColor = @convention(c) (Float, Float, Float, Float) -> Void
        typealias Clear = @convention(c) (UInt32) -> Void
        let viewport = try testGLFunction("glViewport", as: Viewport.self)
        let color = try testGLFunction("glClearColor", as: ClearColor.self)
        let clear = try testGLFunction("glClear", as: Clear.self)
        return try context.withFramebuffer(width: width, height: height) {
            viewport(0, 0, Int32(width), Int32(height))
            color(0, 0, 1, 1)
            clear(0x4000)
            try draw()
        }
    }

    private func source() throws -> NativeSurface {
        let surface = NativeSurface()
        let bytes = try ByteFrame(width: 2, height: 1, format: .bgra, color: .srgb,
                                  planes: [Data([0, 0, 255, 255, 0, 255, 0, 255])])
        try surface.pushBytes(bytes, frameId: 17)
        return surface
    }

    @Test func byteRingPreservesTwoFramesOfPatchesAndNeverOverwritesAnExportedView() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let renderer = try SurfaceRenderer(glResolver: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        defer { renderer.clear() }
        let surface = NativeSurface()
        let draw = SurfaceDraw(surface: surface, fit: .stretch, rect: [0, 0, 64, 64])
        var plane = Data(repeating: 0, count: 64 * 64 * 4)
        for offset in stride(from: 3, to: plane.count, by: 4) { plane[offset] = 255 }
        func patch(_ x: Int, _ y: Int, _ color: [UInt8]) {
            for v in y..<y + 4 {
                for u in x..<x + 4 {
                    let start = (v * 64 + u) * 4
                    plane.replaceSubrange(start..<start + 4, with: color)
                }
            }
        }
        func show(_ id: UInt64, pred: UInt64, rect: SIMD4<UInt32>) throws -> Frame {
            let bytes = try ByteFrame(width: 64, height: 64, format: .bgra, color: .srgb, planes: [plane])
            try surface.pushDirtyBytes(bytes.withPredecessorFrameId(pred).withDirtyRects([rect]), frameId: id)
            try renderer.prepare(draws: [draw], viewport: (64, 64))
            let picture = try render(context, width: 64, height: 64) {
                try renderer.drawMain(index: 0)
                renderer.submit()
            }
            let timeout = ContinuousClock.now.advanced(by: .seconds(3))
            while renderer.pollCompletions() && ContinuousClock.now < timeout {
                Thread.sleep(forTimeInterval: 0.001)
            }
            #expect(!renderer.hasPendingCompletions)
            return picture
        }
        let black = try show(1, pred: 0, rect: [0, 0, 64, 64])
        #expect(black.pixel(x: 0, y: 0) == [0, 0, 0, 255])
        patch(4, 4, [255, 0, 0, 255])
        let blue = try show(2, pred: 1, rect: [4, 4, 4, 4])
        #expect(blue.pixel(x: 5, y: 5) == [0, 0, 255, 255])
        #expect(renderer.activeDamageRects == [[3, 3, 9, 9]])
        for id in 3...10 {
            let x = (id - 2) * 4 + 4
            patch(x, 8, [0, 0, 255, 255])
            let picture = try show(UInt64(id), pred: UInt64(id - 1), rect: [UInt32(x), 8, 4, 4])
            #expect(picture.pixel(x: 5, y: 5) == [0, 0, 255, 255])
            for prior in stride(from: 8, through: x, by: 4) {
                #expect(picture.pixel(x: prior, y: 10) == [255, 0, 0, 255])
            }
            #expect(picture.pixel(x: x + 4, y: 10) == [0, 0, 0, 255])
        }
        #expect(renderer.residency().allocations == 2)
        patch(21, 21, [0, 255, 255, 255])
        let skipped = try show(12, pred: 11, rect: [0, 0, 1, 1])
        #expect(skipped.pixel(x: 23, y: 23) == [255, 255, 0, 255])
        #expect(renderer.activeDamageRects == [[0, 0, 64, 64]])
        try renderer.prepare(draws: [draw], viewport: (64, 64))
        #expect(renderer.activeDamageRects.isEmpty)
        renderer.trimUnused()
        #expect(renderer.residency().allocations == 1)
        let saved = try #require(try renderer.surfaceTexture(for: surface)?.glTextures)
        let original = saved.names
        for id in 13...17 {
            patch(21, 21, [0, 255, 0, 255])
            _ = try show(UInt64(id), pred: UInt64(id - 1), rect: [21, 21, 4, 4])
            let latest = try #require(try renderer.surfaceTexture(for: surface)?.glTextures)
            #expect(latest.names != original)
        }
        #expect(original == saved.names && original.count == 1)
    }

    @Test func compositionUnderlayOnlyPunchesTheCoveredPixelsInPainterOrder() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let renderer = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        defer { renderer.close() }
        let surface = try source()
        let draw = SurfaceDraw(surface: surface, fit: .stretch, rect: [2, 2, 24, 16],
                               radii: [7, 7, 7, 7], clip: [2, 2, 23, 18])
        let caption = RenderInstance(rect: [12, 8, 6, 4], fill: [0, 1, 0, 1])
        var frame = RenderFrame(width: 28, height: 20, clearColor: [0, 0, 1, 1], instances: [caption], surfaces: [draw])
        func capture() throws -> Frame {
            try context.withFramebuffer(width: frame.width, height: frame.height) { try renderer.draw(frame) }
        }
        #expect(renderer.supportsSurfacePunch)
        renderer.punchedSurfaces = [surface.key]
        let underlay = try capture()
        #expect(underlay.pixel(x: 8, y: 10) == .zero)
        #expect(underlay.pixel(x: 2, y: 2) == [0, 0, 255, 255])
        #expect(underlay.pixel(x: 24, y: 10) == [0, 0, 255, 255])
        #expect(underlay.pixel(x: 14, y: 10) == [0, 255, 0, 255])
        frame.surfaces[0].opacity = 0.5
        let blended = try capture()
        #expect((126...129).contains(blended.pixel(x: 8, y: 10).w))
        frame.surfaces[0].opacity = 1
        renderer.punchedSurfaces.removeAll()
        let ordinary = try capture()
        #expect(ordinary.pixel(x: 8, y: 10).w == 255)
        #expect(ordinary.pixel(x: 8, y: 10).x > 220)
        renderer.punchedSurfaces.insert(surface.key)
        #expect(try capture().pixel(x: 8, y: 10) == .zero)
    }

    @Test func adoptAndAgeDirectImports() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let surface = try source()
        let importer = try SurfaceImporter(glResolver: OffscreenGLContext.resolve)
        let first = try #require(try importer.import(surface)?.glTextures)
        let renderer = try SurfaceRenderer(glResolver: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        #expect(throws: NativeSurfaceError.self) { try renderer.adoptImporter(SurfaceImporter()) }
        try renderer.adoptImporter(importer)
        #expect(renderer.isEmpty && !renderer.drawsNothing)
        #expect(try renderer.surfaceTexture(for: surface)?.glTextures === first)
        #expect(renderer.residency().inFlightBytes == 8)
        renderer.submit()
        #expect(renderer.drawsNothing)
        #expect(renderer.residency().evictableBytes == 8)
        try renderer.prepare(draws: [], viewport: (2, 1))
        #expect(renderer.residency().allocatedBytes == 8)
        renderer.noteFrameSubmitted()
        try renderer.prepare(draws: [], viewport: (2, 1))
        #expect(renderer.residency() == ImportResidency())
        renderer.clear()
        #expect(!renderer.hasPendingCompletions)
        withExtendedLifetime(first) {}
    }

    @Test func placementsShareImmutablePixelsAndReportOnlyDrawnFrames() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let renderer = try SurfaceRenderer(glResolver: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        let surface = try source()
        let done = DispatchSemaphore(value: 0)
        surface.setObserver { timing in
            if timing.completedAt != nil && timing.frameId == 17 { done.signal() }
        }
        let left = SurfaceDraw(surface: surface, beforeInstance: 3, rect: [0, 0, 2, 1])
        let right = SurfaceDraw(surface: surface, beforeInstance: 4, rect: [2, 0, 2, 1])
        try renderer.prepare(draws: [left, right], viewport: (4, 1))
        #expect(renderer.count == 2 && renderer.beforeInstance(at: 1) == 4)
        #expect(renderer.residency().allocations == 1 && renderer.residency().pinnedBytes == 8)
        surface.clear()
        let image = try render(context, width: 4, height: 1) {
            try renderer.drawMain(index: 1)
            renderer.submit()
        }
        #expect(image.pixel(x: 0, y: 0) == [0, 0, 255, 255])
        #expect(image.pixel(x: 2, y: 0) == [255, 0, 0, 255])
        #expect(image.pixel(x: 3, y: 0) == [0, 255, 0, 255])
        renderer.pollCompletions()
        #expect(done.wait(timeout: .now() + 3) == .success)
        #expect(surface.counts() == (1, 1))
        try renderer.prepare(draws: [], viewport: (4, 1))
        #expect(renderer.drawsNothing && renderer.residency() == ImportResidency())
    }

    @Test func timingSlotsStayLeasedUntilFenceDelivery() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        guard let timer = OpenGLSurfaceTimer(resolve: OffscreenGLContext.resolve) else { return }
        defer { timer.close() }
        let entry = try #require("glFinish".withCString(OffscreenGLContext.resolve))
        let finish = unsafeBitCast(entry, to: (@convention(c) () -> Void).self)
        var samples: [OpenGLSurfaceTimer.Sample] = []
        timer.begin(observed: false)
        #expect(timer.end() == nil)
        for _ in 0..<SurfaceTimingBufferPool<Int>.maxSlots {
            timer.begin(observed: true)
            timer.begin(observed: true) // unsubmitted preparation is replaceable
            samples.append(try #require(timer.end()))
        }
        timer.begin(observed: true)
        #expect(timer.end() == nil)
        finish()
        var previous: Double = 0
        for sample in samples {
            let pair = try #require(sample.interval())
            #expect(pair.start >= previous && pair.end >= pair.start && pair.end > 0)
            previous = pair.end
        }
        samples.removeLast()
        timer.begin(observed: true)
        let next = try #require(timer.end())
        finish()
        let pair = try #require(next.interval())
        #expect(pair.start >= previous)
        timer.close()
        #expect(next.interval() == nil)
    }

    @Test func observersReceivePairedHardwareTimestampsWhenAvailable() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let probe = OpenGLSurfaceTimer(resolve: OffscreenGLContext.resolve)
        let supported = probe != nil
        probe?.close()
        let renderer = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        defer { renderer.close() }
        let surface = try source()
        let draw = SurfaceDraw(surface: surface, rect: [0, 0, 2, 1])
        let frame = RenderFrame(width: 2, height: 1, instances: [], surfaces: [draw])
        let done = DispatchSemaphore(value: 0)
        surface.setObserver { timing in
            if timing.completedAt != nil { done.signal() }
        }
        _ = try context.withFramebuffer(width: 2, height: 1) { try renderer.draw(frame) }
        #if os(Linux)
        _ = renderer.pollSurfaceCompletions()
        #endif
        #expect(done.wait(timeout: .now() + 3) == .success)
        let timing = try #require(surface.timing())
        #expect(timing.frameId == 17 && timing.completedAt != nil)
        if supported {
            let start = try #require(timing.gpuStartSeconds)
            let end = try #require(timing.gpuEndSeconds)
            #expect(start >= 0 && end >= start && end > 0)
        } else {
            #expect(timing.gpuStartSeconds == nil && timing.gpuEndSeconds == nil)
        }
    }

    @Test func unchangedUniformsAndViewportRoundTrip() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let renderer = try SurfaceRenderer(glResolver: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        let surface = try source()
        let draw = SurfaceDraw(surface: surface.filtered(.nearest), fit: .stretch, rect: [0, 0, 4, 2])
        func show() throws -> Frame {
            try renderer.prepare(draws: [draw], viewport: (4, 2))
            return try render(context, width: 4, height: 2) {
                try renderer.draw(index: 0)
                renderer.submit()
            }
        }
        let first = try show()
        #expect(first.pixel(x: 1, y: 0) == [255, 0, 0, 255])
        #expect(first.pixel(x: 2, y: 0) == [0, 255, 0, 255])
        #expect(try show().rgba == first.rgba)
        #expect(renderer.uniformWrites == 1)
        renderer.target(index: 0, bounds: [2, 0, 2, 2])
        let right = try render(context, width: 2, height: 2) {
            try renderer.drawIsolated(index: 0)
            renderer.submit()
        }
        #expect(right.pixel(x: 0, y: 0) == [0, 255, 0, 255])
        #expect(renderer.drewIsolated(surface.key) == true)
        #expect(renderer.uniformWrites == 2)
        #expect(try show().rgba == first.rgba)
        #expect(renderer.uniformWrites == 3)
        surface.setMirrored(true)
        #expect(try show().pixel(x: 1, y: 0) == [0, 255, 0, 255])
        #expect(renderer.uniformWrites == 4)
        renderer.clear()
    }

    @Test func clearCoverageIsWindowOnlyAndAdditiveKeepsBackground() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let renderer = try SurfaceRenderer(glResolver: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        let surface = try source()
        let draw = SurfaceDraw(surface: surface, rect: [0, 0, 2, 1])
        renderer.setPunched([surface.key])
        try renderer.prepare(draws: [draw], viewport: (2, 1))
        let transparent = try render(context, width: 2, height: 1) {
            try renderer.drawMain(index: 0)
            renderer.submit()
        }
        #expect(transparent.pixel(x: 0, y: 0) == .zero)
        #expect(renderer.drewIsolated(surface.key) == false)
        let additive = try render(context, width: 2, height: 1) {
            try renderer.drawIsolated(index: 0, blend: .plusLighter)
            renderer.submit()
        }
        #expect(additive.pixel(x: 0, y: 0) == [255, 0, 255, 255])
        #expect(additive.pixel(x: 1, y: 0) == [0, 255, 255, 255])
        renderer.clear()
    }
}
#endif
