import Foundation
import Testing
@testable import Rune

@Suite struct WebCPUCanvasTests {
    @MainActor
    @Test func explicitlyChosenCPUReplaysByteSurfacesInPainterOrder() throws {
        let surface = NativeSurface()
        func show(_ bgra: [UInt8], _ id: UInt64) throws {
            try surface.pushBytes(ByteFrame(width: 1, height: 1, format: .bgra, color: .srgb,
                                            planes: [Data(bgra)]), frameId: id)
        }
        try show([0, 0, 255, 255], 1)
        let spec = AppSpec(size: Vec2(32, 24), state: surface,
                           setupState: { state, waker in state.setWaker { waker.wake() } }) { state, _ in
            el().sizeFull().bg(.black).nativeSurface(state, .stretch)
                .child(el().size(8, 24).bg(.white))
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        host.runtime.waker.setCallback(host.appWakeGate.makeCallback { true })
        func read(at time: Double, force: Bool) throws -> [UInt8] {
            let canvas = try #require(try session.cpuFrame(at: time, force: force, referenceSurfaces: true))
            #expect(!canvas.blockedOnGPU)
            #expect(canvas.rects == [[0, 0, 32, 24]])
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 8)
            defer { bytes.deallocate() }
            let length = canvas.copyRGBA(rect: 0, row: 12, count: 1) { $0 <= 128 ? bytes : nil }
            try #require(length == 128)
            let row = Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: length))
            #expect(Array(row[12..<16]) == [255, 255, 255, 255])
            return Array(row[64..<68])
        }
        let first = try read(at: 0, force: true)
        #expect(first == [255, 0, 0, 255])
        try show([0, 255, 0, 255], 2)
        #expect(host.appWakeGate.isPending)
        let second = try read(at: 0.1, force: false)
        #expect(second == [0, 255, 0, 255])
        surface.clear()
        #expect(host.appWakeGate.isPending)
        let cleared = try read(at: 0.2, force: false)
        #expect(cleared == [0, 0, 0, 255])
    }

    @Test func dirtyStripsRecolorResizeAndDeferNativeSurfaces() throws {
        let canvas = WebCPUCanvas()
        let pixelRect = RenderInstance(rect: SIMD4(12, 10, 8, 6), fill: SIMD4(1, 0, 0, 1),
                                       params: SIMD4(0, KIND_RECT, 0, 1), clip: NO_CLIP)
        var scene = RenderFrame(width: 320, height: 180, srgbBlend: true, instances: [pixelRect])
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: 65_536, alignment: 8)
        defer { bytes.deallocate() }
        func draw(_ force: Bool = false) throws {
            try canvas.paint(scene, smoothing: .classic, compositor: false, force: force)
        }
        func readRow(_ row: Int) -> [UInt8] {
            let length = canvas.copyRGBA(rect: 0, row: row, count: 1) { $0 <= 65_536 ? bytes : nil }
            return Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: length))
        }
        try canvas.paint(scene, smoothing: .classic, compositor: false, force: false, fillNs: 12_500)
        #expect(canvas.rects == [[0, 0, 320, 180]])
        canvas.writeHeader(to: bytes)
        #expect(Double(bitPattern: UInt64(littleEndian: bytes.load(fromByteOffset: canvas.byteCount - 8, as: UInt64.self))) == 12.5)
        #expect(Array(readRow(12)[48..<52]) == [255, 0, 0, 255])
        #expect(canvas.copyRGBA(rect: 0, row: 0, count: 180) { _ in bytes } == 0)
        try draw()
        #expect(canvas.rects.isEmpty)
        scene.instances[0].fill = SIMD4(0, 0, 1, 1)
        try draw()
        #expect(canvas.rects == [[0, 0, 64, 32]])
        #expect(Array(readRow(12)[48..<52]) == [0, 0, 255, 255])
        scene.surfaces = [SurfaceDraw(surface: NativeSurface(), fit: .fit, beforeInstance: 0, rect: SIMD4(0, 0, 8, 8), clip: NO_CLIP)]
        try draw()
        canvas.writeHeader(to: bytes)
        #expect(bytes.load(fromByteOffset: 12, as: UInt32.self) == 1)
        #expect(canvas.rects.isEmpty)
        scene.surfaces = []
        try draw()
        #expect(canvas.rects.isEmpty)
        scene.height = 211
        try draw()
        #expect(canvas.rects == [[0, 0, 320, 211]])
        #expect(Array(readRow(12)[48..<52]) == [0, 0, 255, 255])
    }

    @Test func deferredSurfaceKeepsTheLastPaintedAtlasRevision() throws {
        let image = RenderInstance(rect: SIMD4(0, 0, 8, 8), fill: SIMD4(repeating: 1),
                                   params: SIMD4(0, KIND_IMAGE, 0, 1), uv: SIMD4(0, 0, 1, 1), clip: NO_CLIP)
        var frame = RenderFrame(width: 128, height: 32, srgbBlend: true, instances: [image])
        frame.images = RGBA8Atlas(width: 1, height: 1, texels: [255, 0, 0, 255])
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
        #expect(Array(target.pixels.prefix(4)) == [0, 0, 255, 255])
        frame.images.texels = [0, 255, 0, 255]
        frame.surfaces = [SurfaceDraw(surface: NativeSurface(), fit: .fit, beforeInstance: 0, rect: image.rect, clip: NO_CLIP)]
        #expect(throws: NeedsGpu.nativeSurfaces) { try painter.paint(CpuBootScene(frame: frame), into: &target) }
        #expect(Array(target.pixels.prefix(4)) == [0, 0, 255, 255])
        frame.surfaces = []
        let result = try painter.paint(CpuBootScene(frame: frame), into: &target)
        #expect(result.rects == [[0, 0, 64, 32]])
        #expect(Array(target.pixels.prefix(4)) == [0, 255, 0, 255])
    }

    @Test func aFullRetinaFrameIsOneUploadAndScrolledPixelsStayInDamage() {
        let width = 2560, height = 1600
        let cols = UInt32(width) / CpuBootBin.tileW
        let rows = UInt32(height) / CpuBootBin.tileH
        #expect(CpuBootDamage.rects(dirtyTiles: Array(0..<cols * rows), cols: cols,
                                    size: (width, height), maxRects: 8) == [[0, 0, UInt32(width), UInt32(height)]])
        // Pinned Rust uses the earliest pair on an equal merge cost, including after moving the last rectangle.
        let scattered: [UInt32] = [0, 2, 5, 7, 8, 10, 12, 15, 17, 21, 22, 24, 26, 29, 30, 34]
        #expect(CpuBootDamage.rects(dirtyTiles: scattered, cols: 7, size: (423, 150), maxRects: 3)
                == [[0, 0, 256, 150], [384, 128, 423, 150], [320, 0, 384, 128]])
        var rects = (0..<8).map { i in [UInt32(i * 100), 0, UInt32(i * 100 + 10), 10] }
        CpuBootDamage.add([30, 30, 60, 160], to: &rects, maxRects: 8)
        #expect(rects.count == 8)
        #expect(rects.contains { $0[0] <= 30 && $0[1] <= 30 && $0[2] >= 60 && $0[3] >= 160 })
    }
}

extension WebCPUCanvasTests {
    @Test func browserBootCapBoundsRoundedBuffersWithoutChangingPermanentRendering() {
        for (width, height, dpr): (Int, Int, Float) in [(5120, 2880, 2), (3840, 2160, 1), (2732, 2048, 2),
                                                       (16384, 256, 1.01), (2013, 1988, 1.5)] {
            let viewport = Vec2(Float(width) / dpr, Float(height) / dpr)
            let capped = WebMath.cpuBackingScale(width: width, height: height, native: dpr, viewport: viewport, cap: true)
            #expect(capped > 0 && capped <= min(dpr, 1.25))
            let ratio = capped / dpr
            #expect((Float(width) * ratio).rounded() * (Float(height) * ratio).rounded() <= 2_000_000)
            #expect((viewport.x * capped).rounded() * (viewport.y * capped).rounded() <= 2_000_000)
            #expect(WebMath.cpuBackingScale(width: width, height: height, native: dpr, viewport: viewport, cap: false) == dpr)
        }
    }

    @MainActor
    @Test func onlyTemporaryCPUFramesHaveACappedBackingScale() throws {
        let app = App(size: Vec2(44, 96), state: ()) { _, _ in el().sizeFull().bg(.black) }
            .cpuFirst(.gpu)
        let host = WebAppHost(app: app, devicePixelRatio: 3)
        let session = WebBrowserSession(host)
        defer { session.closeCanvas() }
        try #require(host.drawMode == .cpu(.pendingGpu))
        let preview = try #require(try session.cpuFrame(at: 0, force: true))
        #expect(preview.rects == [[0, 0, 55, 120]])
        #expect(host.runtime.pixelScale == 3)
        #expect(host.runtime.viewport == Vec2(44, 96))
        host.notifyGpuFallback(stage: .`init`, reason: "adapter unavailable")
        #expect(host.drawMode == .cpu(.initFailed))
        let fallback = try #require(try session.cpuFrame(at: 0.1, force: false))
        #expect(fallback.rects == [[0, 0, 132, 288]])
        #expect(host.runtime.pixelScale == 3)
    }
}
