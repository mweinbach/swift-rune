#if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
import Foundation
import Dispatch
import RuneRef
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("OpenGL native surface readback")
struct PortableGLSurfaceTests {
    #if DEBUG
    @Test func managedByteUploadsReplayBothPatchesAndTrimOnlyTheStandby() throws {
        let surface = NativeSurface()
        let scene = RefScene(width: 32, height: 16)
        let draws = [SurfaceDraw(surface: surface, rect: [0, 0, 32, 16])]
        var bgra = Data(repeating: 0, count: 32 * 16 * 4)
        for a in stride(from: 3, to: bgra.count, by: 4) { bgra[a] = 255 }
        try withTestGLTarget { renderer, target in
            func render() throws -> Frame {
                try target(32, 16) { try renderer.draw(scene, surfaces: draws) }
            }
            for id in 1...10 {
                let x = id * 2
                let offset = 4 * (32 * 5 + x)
                bgra[offset + 2] = 255
                let frame = try ByteFrame(width: 32, height: 16, format: .bgra, color: .srgb, planes: [bgra])
                let patch = frame.withPredecessorFrameId(UInt64(id - 1)).withDirtyRects([[UInt32(x), 5, 1, 1]])
                try surface.pushDirtyBytes(patch, frameId: UInt64(id))
                let output = try render()
                for prior in 1...id {
                    #expect(output.pixel(x: prior * 2, y: 5) == [255, 0, 0, 255])
                }
                #expect(output.pixel(x: x + 2, y: 5) == [0, 0, 0, 255])
            }
            let pool = try #require(renderer.byteSurfacePool)
            #expect(pool.slotCount(for: surface.key) == 2)
            #expect(pool.allocatedTextures == 2 && pool.fullUploads == 2)
            #expect(pool.subrectUploads == 8 && pool.uploadedLumaTexels == 2 * 32 * 16 + 8 * 2)
            renderer.trimUnusedSurfaces()
            #expect(pool.slotCount(for: surface.key) == 2)
            _ = try render()
            renderer.trimUnusedSurfaces()
            #expect(pool.slotCount(for: surface.key) == 1)
            let unchanged = try render()
            #expect(unchanged.pixel(x: 20, y: 5) == [255, 0, 0, 255])
            #expect(pool.fullUploads == 2 && pool.subrectUploads == 8)

            // A reused external frame id with new bytes cannot borrow the last delta.
            bgra[0] = 255
            let duplicate = try ByteFrame(width: 32, height: 16, format: .bgra, color: .srgb, planes: [bgra])
            try surface.pushDirtyBytes(duplicate.withPredecessorFrameId(10).withDirtyRects([]), frameId: 10)
            let changed = try render()
            #expect(changed.pixel(x: 0, y: 0) == [0, 0, 255, 255])
            #expect(pool.fullUploads == 3)

            // The standby slot still holds the *first* publication of ID 10.
            // Advancing from its replacement must retain that new blue pixel.
            bgra[5] = 255
            let next = try ByteFrame(width: 32, height: 16, format: .bgra, color: .srgb, planes: [bgra])
            try surface.pushDirtyBytes(next.withPredecessorFrameId(10).withDirtyRects([[1, 0, 1, 1]]), frameId: 11)
            let advanced = try render()
            #expect(advanced.pixel(x: 0, y: 0) == [0, 0, 255, 255])
            #expect(advanced.pixel(x: 1, y: 0) == [0, 255, 0, 255])
            #expect(pool.fullUploads == 4)
        }
    }

    @Test func failedPreparationReleasesOnlyUncommittedByteSurfaces() throws {
        let bytes = try ByteFrame(width: 1, height: 1, format: .bgra, color: .srgb,
                                  planes: [Data([0, 0, 255, 255])])
        let valid = NativeSurface(), invalid = NativeSurface()
        try valid.pushBytes(bytes, frameId: 1)
        // A decoder can report an extent that disagrees with its byte planes.
        invalid.replaceFrame(.init(id: 1, size: (2, 1), format: .bgra, color: .srgb,
                                   orient: .up, source: .bytes(bytes)))
        let scene = RefScene(width: 1, height: 1)
        try withTestGLTarget { renderer, target in
            func render(_ surfaces: [NativeSurface]) throws -> Frame {
                try target(1, 1) {
                    try renderer.draw(scene, surfaces: surfaces.map { SurfaceDraw(surface: $0, rect: [0, 0, 1, 1]) })
                }
            }
            _ = try render([valid])
            let pool = try #require(renderer.byteSurfacePool)
            let bytesBefore = renderer.gpuResourceUsage().bytes(.nativeSurfaces)
            #expect(bytesBefore > 0)
            for _ in 0..<4 {
                let transient = NativeSurface()
                try transient.pushBytes(bytes, frameId: 1)
                do {
                    _ = try render([transient, invalid])
                    Issue.record("Mismatched decoder data unexpectedly reached the framebuffer")
                } catch NativeSurfaceError.importFailed {}
                #expect(pool.slotCount(for: valid.key) == 1)
                #expect(pool.slotCount(for: transient.key) == 0)
                #expect(renderer.gpuResourceUsage().bytes(.nativeSurfaces) == bytesBefore)
            }
            let retry = try render([valid])
            #expect(retry.pixel(x: 0, y: 0) == [255, 0, 0, 255])
        }
    }

    @Test func managedNV12OddDamageUpdatesBothChromaAndLuma() throws {
        let surface = NativeSurface()
        let scene = RefScene(width: 24, height: 8)
        let draw = SurfaceDraw(surface: surface, rect: [0, 0, 24, 8])
        var y = Data(repeating: 80, count: 24 * 8)
        var uv = Data(repeating: 128, count: 24 * 4)
        try withTestGLTarget { renderer, target in
            for id in 1...5 {
                let x = id * 4 - 1
                y[24 * 3 + x] = 145
                uv[24 + x - 1] = 98
                uv[24 + x] = 170
                let bytes = try ByteFrame(width: 24, height: 8, format: .nv12Video,
                                          color: SurfaceColorInfo(matrix: .bt709, transfer: .bt709), planes: [y, uv])
                let patch = bytes.withPredecessorFrameId(UInt64(id - 1)).withDirtyRects([[UInt32(x), 3, 1, 1]])
                try surface.pushDirtyBytes(patch, frameId: UInt64(id))
                let output = try target(24, 8) { try renderer.draw(scene, surfaces: [draw]) }
                let capture = try NativeSurfaceReference.capture([draw], srgbBlend: scene.srgbBlend)
                let expected = try RuneRef.render(scene, surfaces: capture)
                #expect(RuneRef.compare(scene: scene, expected: expected, actual: output, channelTolerance: 2).passed)
            }
            let pool = try #require(renderer.byteSurfacePool)
            #expect(pool.allocatedTextures == 4 && pool.fullUploads == 2)
            #expect(pool.subrectUploads == 3 && pool.uploadedLumaTexels == 2 * 24 * 8 + 3 * 2 * 4)
        }
    }
    #endif

    @Test func completedGLTimersWaitForPresentationAndDiscardAbortedFrames() throws {
        try withTestGLTarget { renderer, capture in
            var accepted = Set<UInt64>()
            var observed = Set<UInt64>()
            let scene = RefScene(width: 16, height: 8)
            // Timestamp queries are optional on GLES and older desktop drivers.
            guard renderer.beginGpuTimer(frameSeq: 0) else { return }
            renderer.abortGpuTimer()
            for sequence in UInt64(1)...UInt64(GPU_TIMER_SLOTS * 3) {
                try #require(renderer.beginGpuTimer(frameSeq: sequence))
                let timer = try #require(renderer.windowGpuTimer)
                timer.holdForWindowSubmit()
                _ = try capture(16, 8) {
                    try renderer.draw(scene)
                    renderer.resolveGpuTimer()
                }
                // Readback finishes the draw but the window has yet to submit.
                for sample in renderer.pollGpuTimer() {
                    #expect(accepted.contains(sample.frameSeq))
                    #expect(observed.insert(sample.frameSeq).inserted)
                }
                if sequence.isMultiple(of: 2) {
                    accepted.insert(sequence)
                    timer.finishWindowSubmit()
                } else {
                    renderer.abortGpuTimer()
                }
                for sample in renderer.pollGpuTimer() {
                    #expect(accepted.contains(sample.frameSeq))
                    #expect(observed.insert(sample.frameSeq).inserted)
                }
            }
            #expect(!observed.isEmpty)
            renderer.releaseTimerIfUnobserved(true)
            #expect(renderer.hasGpuTimer)
            renderer.releaseTimerIfUnobserved(false)
            #expect(!renderer.hasGpuTimer)
        }
    }

    @Test("Smart Invert is local to each draw and preserves coverage")
    func invertedAndOriginalShareAnUploadedSurface() throws {
        let surface = NativeSurface()
        let colors = Data([192, 128, 32, 255, 255, 0, 0, 128])
        try surface.pushBytes(ByteFrame(width: 2, height: 1, format: .bgra, color: .srgb, planes: [colors]), frameId: 7)
        let plain = SurfaceDraw(surface: surface, rect: [0, 0, 2, 1])
        let inverse = SurfaceDraw(surface: surface, rect: [0, 1, 2, 1], opacity: 0.75).withInvertColors(true)
        let draws = [plain, inverse]
        try withTestGLTarget { renderer, target in
            for blend in [true, false] {
                let scene = RefScene(width: 2, height: 2, srgbBlend: blend, clearColor: SIMD4(0, 0, 0, 1))
                let gpu = try target(2, 2) { try renderer.draw(scene, surfaces: draws) }
                let capture = try NativeSurfaceReference.capture(draws, srgbBlend: blend)
                let cpu = try RuneRef.render(scene, surfaces: capture)
                let diff = RuneRef.compare(scene: scene, expected: cpu, actual: gpu, channelTolerance: 2)
                #expect(diff.passed)
                #expect(gpu.pixel(x: 0, y: 0) == SIMD4(32, 128, 192, 255))
                let yellow = gpu.pixel(x: 1, y: 1)
                #expect(yellow.x > 90 && yellow.x == yellow.y && yellow.z == 0)
            }
        }
    }

    @Test("Production runtime draws a native surface between its background, border and children")
    func productionFrame() throws {
        let surface = NativeSurface()
        let bytes = try ByteFrame(width: 1, height: 1, format: .rgba, color: .srgb, planes: [Data([255,0,0,255])])
        try surface.pushBytes(bytes, frameId: 5)
        let ui = Runtime(state: false, viewport: Vec2(20, 20), pixelScale: 1) { _, _ in
            nativeSurface(surface, .stretch).size(20, 20)
                .bg(Color(r: 0, g: 0, b: 1, a: 1))
                .border(2, Color(r: 0, g: 1, b: 0, a: 1))
                .child(el().size(6, 6).bg(Color(r: 1, g: 1, b: 1, a: 1)))
        }
        let frame = ui.renderFrame(at: 0)
        try #require(frame.surfaces.count == 1)
        try withTestGLTarget { renderer, target in
            let image = try target(20, 20) { try renderer.draw(frame) }
            #expect(image.pixel(x: 10, y: 10) == SIMD4(255,0,0,255))
            #expect(image.pixel(x: 19, y: 10) == SIMD4(0,255,0,255))
            #expect(image.pixel(x: 3, y: 3) == SIMD4(255,255,255,255))
        }
    }

    @Test("Surface keeps painter order inside a translucent layer, with mirrored BGRA and an atlas draw on top")
    func orderAndPlacement() throws {
        let surface = NativeSurface()
        let colors = Data([0, 0, 255, 255, 0, 255, 0, 255])
        try surface.pushBytes(ByteFrame(width: 2, height: 1, format: .bgra, color: .srgb, planes: [colors]), frameId: 7)
        surface.setMirrored(true)
        let completion = DispatchSemaphore(value: 0)
        surface.setObserver { timing in
            if timing.completedAt != nil { completion.signal() }
        }
        let rect = SIMD4<Float>(0, 0, 6, 6)
        let draw = SurfaceDraw(surface: surface.placed(SurfacePlace(anchor: (.center, .center), unscaled: true)),
                               fit: .fit, beforeInstance: 1, rect: rect, clip: rect)
        let scene = RefScene(width: 6, height: 6, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                             images: RGBA8Atlas(texels: [0,0,255,255]), primitives: [
            .layerBegin(rect: rect, opacity: 0.5, clip: rect), .layerEnd(clip: rect),
            .image(rect: SIMD4(3, 3, 1, 1), uv: SIMD4(0, 0, 1, 1), clip: rect)
        ])
        try withTestGLTarget { renderer, target in
            let frame = try target(6, 6) { try renderer.draw(scene, surfaces: [draw]) }
            let capture = try NativeSurfaceReference.capture([draw], srgbBlend: scene.srgbBlend)
            let reference = try RuneRef.render(scene, surfaces: capture)
            let difference = RuneRef.compare(scene: scene, expected: reference, actual: frame, channelTolerance: 1)
            #expect(difference.passed)
            let green = frame.pixel(x: 2, y: 3)
            #expect(abs(Int(green.y) - 128) <= 1 && green.x == 0 && green.z == 0)
            #expect(frame.pixel(x: 3, y: 3) == SIMD4(0,0,255,255))
            #expect(frame.pixel(x: 2, y: 2) == SIMD4(0,0,0,255))
            #expect(completion.wait(timeout: .now() + 5) == .success)
            #expect(surface.counts().0 == 1 && surface.counts().1 == 1)
            #expect(surface.timing()?.frameId == 7 && surface.timing()?.completedAt != nil)
        }
    }

    @Test("Two draws sharing an upload retain their own placement, filter, clip and opacity")
    func twoDrawsOneUpload() throws {
        let surface = NativeSurface()
        let bytes = try ByteFrame(width: 2, height: 1, format: .rgba, color: .srgb,
                                  planes: [Data([255, 0, 0, 255, 0, 255, 0, 255])])
        try surface.pushBytes(bytes, frameId: 3)
        let left = SurfaceDraw(surface: surface.filtered(.nearest), fit: .fit, rect: [0, 0, 8, 8])
            .withPlace(SurfacePlace(anchor: (.start, .end)))
        let right = SurfaceDraw(surface: surface, fit: .fill, rect: [8, 0, 8, 8],
                                clip: [9, 0, 16, 7], opacity: 0.5)
            .withPlace(SurfacePlace(anchor: (.end, .start)))
        let scene = RefScene(width: 16, height: 8, srgbBlend: true, clearColor: [0, 0, 0, 1])
        let draws = [left, right]
        let capture = try NativeSurfaceReference.capture(draws, srgbBlend: true)
        let expected = try RuneRef.render(scene, surfaces: capture)
        try withTestGLTarget { renderer, target in
            let actual = try target(16, 8) { try renderer.draw(scene, surfaces: draws) }
            let diff = RuneRef.compare(scene: scene, expected: expected, actual: actual, channelTolerance: 2)
            #expect(diff.passed)
            #expect(actual.pixel(x: 2, y: 2) == SIMD4(0, 0, 0, 255))
            #expect(actual.pixel(x: 2, y: 6) == SIMD4(255, 0, 0, 255))
            #expect(actual.pixel(x: 6, y: 6) == SIMD4(0, 255, 0, 255))
            #expect(actual.pixel(x: 8, y: 6) == SIMD4(0, 0, 0, 255))
            #expect(abs(Int(actual.pixel(x: 15, y: 6).y) - 128) <= 1)
            #expect(actual.pixel(x: 15, y: 7) == SIMD4(0, 0, 0, 255))
        }
    }

    #if os(Linux)
    @Test("DMA-BUF row padding, fallback upload and recycling work across placements")
    func linearDmabufReadback() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("rune-gl-dma-\(UUID().uuidString)")
        let pixels = Data([0, 0, 255, 0, 0, 255, 0, 0, 99, 99, 99, 99])
        try pixels.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let fd = try FileHandle(forReadingFrom: path)
        defer { try? fd.close() }
        let buffer = try DmabufBuffer(plane: DmabufPlane(fd: fd.fileDescriptor, stride: 12),
                                       size: (2, 1), fourcc: Dmabuf.formatXRGB8888)
        let released = DispatchSemaphore(value: 0)
        let surface = NativeSurface()
        try surface.pushGPUFrame(.fromDmabuf(Dmabuf(buffer: buffer)).onRelease { released.signal() }, frameId: 4)
        let draws = [SurfaceDraw(surface: surface, rect: [0, 0, 2, 1]),
                     SurfaceDraw(surface: surface, rect: [0, 1, 2, 1])]
        let scene = RefScene(width: 2, height: 2)
        try withTestGLTarget { renderer, target in
            let pixels = try target(2, 2) { try renderer.draw(scene, surfaces: draws) }
            #expect(pixels.pixel(x: 0, y: 0) == SIMD4(255, 0, 0, 255))
            #expect(pixels.pixel(x: 1, y: 1) == SIMD4(0, 255, 0, 255))
            #expect(surface.lastError == nil)
            surface.clear()
            _ = try target(2, 2) { try renderer.draw(scene, surfaces: draws) }
            #expect(released.wait(timeout: .now() + 2) == .success)
            #expect(released.wait(timeout: .now()) == .timedOut)
            let supported = Dmabuf.importFormats()
            #expect(Set(supported).count == supported.count)
            #expect(supported.allSatisfy { DmabufFormat(rawValue: $0.fourcc) != nil && $0.modifier != Dmabuf.modifierInvalid })
        }
    }
    #endif

    @Test("Both NV12 ranges use matrix and transfer metadata and replace texture bytes when frame IDs repeat")
    func nv12RevisionAndConversion() throws {
        let surface = NativeSurface()
        let bounds = SIMD4<Float>(0, 0, 2, 2)
        let draw = SurfaceDraw(surface: surface, fit: .stretch, beforeInstance: 0, rect: bounds, clip: bounds)
        let scene = RefScene(width: 2, height: 2)
        try withTestGLTarget { renderer, target in
            for (format, matrix, transfer) in [(SurfacePixelFormat.nv12Video, SurfaceMatrix.bt601, SurfaceTransfer.bt709), (.nv12Full, .bt709, .srgb)] {
                let bytes = try ByteFrame(width: 2, height: 2, format: format, color: SurfaceColorInfo(matrix: matrix, transfer: transfer),
                                          planes: [Data([100, 100, 100, 100]), Data([90, 180])])
                try surface.pushBytes(bytes, frameId: 1)
                let frame = try target(2, 2) { try renderer.draw(scene, surfaces: [draw]) }
                let capture = try NativeSurfaceReference.capture([draw], srgbBlend: scene.srgbBlend)
                let reference = try RuneRef.render(scene, surfaces: capture)
                let difference = RuneRef.compare(scene: scene, expected: reference, actual: frame, channelTolerance: 2)
                #expect(difference.passed)
                let expected = ByteFrame.nv12Reference(y: 100, cb: 90, cr: 180, fullRange: format == .nv12Full, matrix: matrix, transfer: transfer)
                let actual = frame.pixel(x: 1, y: 1)
                for channel in 0..<3 {
                    #expect(abs(Int(actual[channel]) - Int((RefShader.linearToSRGB(expected[channel]) * 255).rounded())) <= 2)
                }
            }
            surface.clear()
            let cleared = try target(2, 2) { try renderer.draw(scene, surfaces: [draw]) }
            #expect(cleared.pixel(x: 1, y: 1) == SIMD4(0,0,0,255))
        }
    }

    @Test("A scaled, rotated translucent surface matches the reference through soft and rounded clips")
    func maskedOrientedSurface() throws {
        let surface = NativeSurface()
        var colors = Data()
        for y in 0..<3 {
            for x in 0..<5 {
                colors.append(contentsOf: [UInt8(30 + 40 * x), UInt8(50 + 65 * y), 160, UInt8(70 + 20 * (x + y))])
            }
        }
        let source = try ByteFrame(width: 5, height: 3, format: .rgba, color: .srgb, planes: [colors])
        try surface.pushBytesOriented(source, orient: Orient(m00: 0, m01: 1, m10: -1, m11: 0), frameId: 1)
        let clip = SIMD4<Float>(3, 1, 11, 8)
        var edges = packFade(width: SIMD4(-3, 0, 2, 0), origin: SIMD4(2, 1, 11, 8), clip: clip)
        edges.w = packClipRadii(clip: clip, radii: SIMD4(2, -2, 2, 0))
        let draw = SurfaceDraw(surface: surface, fit: .stretch, beforeInstance: 0,
                               rect: SIMD4(2, 1, 9, 7), radii: SIMD4(0, 2, 2, 0), clip: clip,
                               fade: SIMD4(0, 1, 0.2, 0.25), fadeOrigin: SIMD2(0, 1), clipFade: edges)
        let scene = RefScene(width: 12, height: 9, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1))
        let capture = try NativeSurfaceReference.capture([draw], srgbBlend: scene.srgbBlend)
        let reference = try RuneRef.render(scene, surfaces: capture)
        #expect(reference.pixel(x: 6, y: 5).x > 10)
        try withTestGLTarget { renderer, target in
            let image = try target(12, 9) { try renderer.draw(scene, surfaces: [draw]) }
            let difference = RuneRef.compare(scene: scene, expected: reference, actual: image, channelTolerance: 2)
            #expect(difference.passed)
        }
    }

    @Test("An offset production layer preserves source UV and clip coordinates")
    func croppedLayer() throws {
        let surface = NativeSurface()
        let columns = Data([255,0,0,255, 0,255,0,255])
        try surface.pushBytes(ByteFrame(width: 2, height: 1, format: .rgba, color: .srgb, planes: [columns]), frameId: 1)
        let rect = SIMD4<Float>(19, 7, 2, 1)
        let clip = SIMD4<Float>(20, 7, 21, 8)
        let frame = RenderFrame(
            width: 32, height: 20, srgbBlend: true, clearColor: SIMD4(0,0,0,1),
            instances: [.beginLayer(bounds: rect, clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)), .endLayer()],
            surfaces: [SurfaceDraw(surface: surface, fit: .stretch, beforeInstance: 1, rect: rect, clip: clip)]
        )
        try withTestGLTarget { renderer, target in
            let image = try target(32, 20) { try renderer.draw(frame) }
            #expect(image.pixel(x: 19, y: 7) == SIMD4(0,0,0,255))
            let green = image.pixel(x: 20, y: 7)
            #expect(green.x == 0 && abs(Int(green.y) - 128) <= 1 && green.z == 0)
        }
    }
}
#endif
