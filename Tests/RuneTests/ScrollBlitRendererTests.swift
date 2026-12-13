// crates/rune/src/render/damaged/scroll_blit_tests.rs
import Testing
import RuneRef
@testable import Rune
#if canImport(Metal) && canImport(QuartzCore)
import Metal
#endif

@MainActor
@Suite("Scrolled retained images match whole-frame rendering")
struct ScrollBlitRendererTests {
    typealias F = SIMD4<Float>
    typealias R = SIMD4<UInt32>
    let clear = F(0.07, 0.08, 0.10, 1)

    func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ radius: Float, _ color: F,
              _ clip: F = NO_CLIP, border: F = .zero) -> RenderInstance {
        RenderInstance(rect: F(x,y,w,h), radii: F(repeating: radius), fill: color, border: border,
                       params: F(border.w, KIND_RECT, 0, 1), clip: clip)
    }

    func tracked(_ width: Int, _ list: [RenderInstance], height: Int = 240, gamma: Bool = false) -> RenderFrame {
        var frame = RenderFrame(width: width, height: height, srgbBlend: gamma, clearColor: clear, instances: list)
        frame.glyphPageRevisions = [1]
        frame.imagePageRevisions = [1]
        frame.imageDamage = .none
        frame.instanceStream = InstanceStream(paint: 1, generation: UploadSerial.next(), scaleBits: Float(1).bitPattern,
                                             viewportBits: SIMD2(Float(width).bitPattern, Float(height).bitPattern),
                                             textEmitKey: 0, glyphResets: 0)
        return frame
    }

    func vertical(_ offset: Float, gamma: Bool = false) -> RenderFrame {
        let clip = F(0, 24, 320, 220)
        var q = [
            rect(0,0,320,24,0,F(0.11,0.13,0.17,1)),
            rect(8,6,40,12,4,F(0.85,0.45,0.25,1)),
            rect(0,24,320,196,0,clear)
        ]
        for i in 0..<24 {
            let y = Float(24+i*16) - offset
            if y+16 <= 24 || y >= 220 { continue }
            let r: Float = 0.14 + Float(i*37 % 100) * 0.005
            let g: Float = 0.18 + Float(i*53 % 100) * 0.005
            let b: Float = 0.24 + Float(i*71 % 100) * 0.005
            q.append(rect(8,y+1,296,14,3,F(r,g,b,1),clip,border: F(0.35,0.4,0.5,1)))
            for j in 0..<4 {
                q.append(rect(Float(16+j*64+(i%3)*4),y+4,28,8,2,F(min(1,b*1.1),r,g*0.9,1),clip))
            }
        }
        q.append(rect(0,220,320,20,0,F(0.1,0.11,0.14,1)))
        q.append(rect(272,226,36,8,2,F(0.3,0.75,0.5,1)))
        return tracked(320, q, gamma: gamma)
    }

    func horizontal(_ width: Float, gamma: Bool = false) -> RenderFrame {
        let clip = F(width,16,392,224)
        var q = [
            rect(0,0,400,240,0,clear),
            rect(0,16,width,208,0,F(0.09,0.1,0.13,1)),
            rect(width,16,392-width,208,10,F(0.14,0.15,0.19,1))
        ]
        for i in 0..<9 {
            for j in 0..<3 {
                let r: Float = 0.22 + Float((i*17+j*29) % 70) * 0.01
                let g: Float = 0.30 + Float((i*23+j*11) % 60) * 0.01
                let b: Float = 0.40 + Float((i*13+j*31) % 50) * 0.01
                q.append(rect(width+Float(8+j*94),Float(20+i*22),86,16,4,F(r,g,b,1),clip))
            }
        }
        return tracked(400, q, gamma: gamma)
    }

    @Test func cullsOnlyDrawStripsWhileReportingTheCopiedRegion() throws {
        guard !FrameDamage.wholeFrames else { return }
        var hardware = HardwareFrameDamage()
        let first = vertical(0), next = vertical(16)
        _ = hardware.plan(first, previous: nil, flat: true, skipPrefix: 0, swap: 1, allowScroll: true)
        let planned = hardware.plan(next, previous: first.instances, flat: true, skipPrefix: 0,
                                    swap: 1, allowScroll: true)
        let submission = try #require(planned)
        guard case let .scrollBlit(blit, draw, present) = submission.plan else {
            Issue.record("Expected a scroll copy, got \(submission.plan)")
            return
        }
        #expect(blit.delta() == (0,-16))
        let runs = try #require(submission.runs)
        #expect(runs.runs.count == draw.count)
        #expect(runs.runs.flatMap { $0 }.reduce(0) { $0 + $1.count } < next.instances.count)
        #expect(blit.presentationRects(drawing: draw).map(DamageCull.edges) == present)
    }

    typealias Output = (image: Frame, reference: Frame, copy: ScrollBlit?, presented: [R]?, bytes: UInt64?)

    /// A texture upload can change pixels inside the copied rectangle
    /// without changing a single image instance. Exercise the real atlas
    /// publication, upload, culling and final readback on both GPU backends.
    private func exercisePhotoGrid(_ render: (RenderFrame) throws -> Output) throws {
        let tiles = (0..<48).map { i in
            let rgba: [UInt8] = [UInt8(truncatingIfNeeded: 40 + i * 29),
                                 UInt8(truncatingIfNeeded: 60 + i * 47),
                                 UInt8(truncatingIfNeeded: 80 + i * 61), 255]
            return Pixels.fromRGBA(width: 16, height: 16, rgba: Array(repeating: rgba, count: 256).flatMap { $0 })
        }
        var atlas = WindowImageAtlas.Packer(backing: .gpu)
        atlas.beginPaint()
        let placements = try tiles.map { pixels in
            let sample = try #require(PixelsPresentation.staticRGBA(pixels))
            return atlas.insert(sample, for: pixels.id, drawnSize: [72, 40], source: pixels)
        }
        atlas.finishPixelPaint()
        let visible = Set(tiles.map(\.id))
        for step in 0...4 {
            if step == 4 {
                let yellow: [UInt8] = [250, 240, 20, 255]
                tiles[13].set(width: 16, height: 16, rgba: Array(repeating: yellow, count: 256).flatMap { $0 })
                let refreshed = atlas.tryRefreshShownInPlace(visible)
                let changed = try #require(refreshed)
                #expect(changed.map(\.id) == [tiles[13].id])
            }
            var list: [RenderInstance] = []
            for (i, slot) in placements.enumerated() {
                let y = Float((i / 4) * 44 - step * 16)
                if y + 44 <= 0 || y >= 240 { continue }
                let uv = slot.edges
                list.append(RenderInstance(
                    rect: F(Float(8 + i % 4 * 78), y + 2, 72, 40), fill: F(repeating: 1),
                    params: F(Float(slot.page), KIND_IMAGE, 0, 0),
                    uv: F(uv.x, uv.y, uv.z - uv.x, uv.w - uv.y), clip: F(0, 0, 320, 240)
                ))
            }
            var frame = tracked(320, list)
            frame.images = atlas.atlas
            frame.imageRevision = atlas.revision
            atlas.publish(into: &frame)
            let output = try render(frame)
            let equal = output.image.rgba == output.reference.rgba
            #expect(equal, "Photo grid at step \(step)")
            guard step == 4 else { continue }
            #expect(frame.imageDamage.asRects.count == 1)
            #expect(output.image.pixel(x: 122, y: 90) == [250, 240, 20, 255])
            if FrameDamage.wholeFrames { #expect(output.copy == nil); continue }
            let b = try #require(output.copy)
            #expect(b.delta() == (0, -16))
            #expect(b.dstX <= 86 && b.dstY <= 70 && b.dstX + b.width >= 158 && b.dstY + b.height >= 110)
        }
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    @Test func aClearedAtlasInvalidatesExactlyOnceEvenBeforeItsFirstUpload() throws {
        let renderer = try OffscreenGPURenderer()
        var images = ImageAtlas()
        images.invalidate()
        #expect(images.dirtyImages.isNone)
        _ = try renderer.uploadImages(&images)
        #expect(images.dirtyImages.isNone)

        let bytes: [UInt8] = Array(repeating: [255, 64, 32, 255], count: 256).flatMap { $0 }
        let pixels = Pixels.fromRGBA(width: 16, height: 16, rgba: bytes)
        let placement = images.place(pixels, drawnSize: [16, 16])
        try #require(placement != nil)
        let cleared = images.clear()
        #expect(cleared && images.dirtyImages.isWhole)
        _ = try renderer.uploadImages(&images)
        #expect(images.dirtyImages.isNone)
        withExtendedLifetime(pixels) {}
    }
    #endif

    /// In-place atlas updates may leave every draw byte unchanged. Damage
    /// before a blur must still include its sampling halo. An edit outside
    /// that halo can reuse the backdrop and redraw the changed patch alone.
    private func exerciseBlurPatches(_ render: ((RenderFrame) throws -> Output)? = nil) throws {
        func rgba(_ c: [UInt8]) -> [UInt8] { Array(repeating: c, count: 256).flatMap { $0 } }
        let near = Pixels.fromRGBA(width: 16, height: 16, rgba: rgba([255, 0, 0, 255]))
        let far = Pixels.fromRGBA(width: 16, height: 16, rgba: rgba([0, 0, 255, 255]))
        var atlas = WindowImageAtlas.Packer(backing: .gpu)
        atlas.beginPaint()
        func image(_ pixels: Pixels, _ target: F) throws -> RenderInstance {
            let sample = try #require(PixelsPresentation.staticRGBA(pixels))
            let slot = atlas.insert(sample, for: pixels.id, drawnSize: [24, 24], source: pixels)
            let u = slot.edges
            return RenderInstance(
                rect: target, fill: F(repeating: 1), params: F(Float(slot.page), KIND_IMAGE, 0, 0),
                uv: F(u.x, u.y, u.z - u.x, u.w - u.y), clip: NO_CLIP)
        }
        let list = [
            rect(0, 0, 240, 120, 0, clear),
            try image(near, F(28, 28, 16, 16)),
            RenderInstance(rect: F(48, 20, 40, 40), fill: F(0, 0, 0, 1),
                           params: F(8, KIND_BACKDROP_BLUR, 0, 1), clip: NO_CLIP),
            try image(far, F(180, 40, 24, 24))
        ]
        atlas.finishPixelPaint()
        var hardware = HardwareFrameDamage()
        for step in 0..<4 {
            // Prime the target before changing a texel. Some tiled GPUs
            // require two completed draws before admitting a partial pass.
            if step >= 2 {
                let changed = step == 2 ? far : near
                changed.set(width: 16, height: 16, rgba: rgba([0, 255, 0, 255]))
                let ids = atlas.tryRefreshShownInPlace([near.id, far.id])?.map(\.id)
                #expect(ids == [changed.id])
            }
            var frame = tracked(240, list, height: 120)
            frame.images = atlas.atlas
            frame.imageRevision = atlas.revision
            atlas.publish(into: &frame)
            let submitted = hardware.plan(frame, previous: step == 0 ? nil : list, flat: false,
                skipPrefix: step == 0 ? 0 : list.count, swap: 5, spatial: true)
            if !FrameDamage.wholeFrames && step >= 2 {
                let plan = try #require(submitted).plan
                if step == 2 {
                    guard case let .part(draw, _) = plan else {
                        Issue.record("Disjoint image update must remain partial, got \(plan)")
                        return
                    }
                    #expect(draw.count == 1 && draw[0].x > 112)
                } else {
                    #expect(plan == .all("backdrop blur"))
                }
            }
            guard let output = try render?(frame) else { continue }
            let matches = output.image.rgba == output.reference.rgba
            #expect(matches, "Blurred image patch step \(step)")
            if step == 2 {
                #expect(output.image.pixel(x: 192, y: 52) == [0, 255, 0, 255])
                if !FrameDamage.wholeFrames {
                    let dirty = try #require(output.presented)
                    #expect(dirty.count == 1 && dirty[0].x > 112)
                }
            } else if step == 3 {
                #expect(output.image.pixel(x: 36, y: 36) == [0, 255, 0, 255])
                #expect(output.presented == nil)
            }
        }
    }

    @Test func aDirtyImageBeforeABlurChecksTheSamplingHalo() throws {
        try exerciseBlurPatches()
    }

    private func exercise(_ render: (RenderFrame) throws -> Output) throws {
        for gamma in [false, true] {
            for (i, y) in [Float(0),16,32,48,64,80,64,48].enumerated() {
                let frame = vertical(y, gamma: gamma)
                let result = try render(frame)
                let equal = result.image.rgba == result.reference.rgba
                #expect(equal, "Vertical step \(i) gamma=\(gamma)")
                if FrameDamage.wholeFrames {
                    #expect(result.copy == nil)
                } else if i >= 3 {
                    let b = try #require(result.copy)
                    let dy: Int32 = i <= 5 ? -16 : 16
                    #expect(b.delta() == (0,dy))
                    #expect(result.bytes == 2 * 320 * 240 * 4)
                    let p = try #require(result.presented)
                    #expect(ScrollBlit.stripCoveredByDirty(b.dstXYWH(), p))
                }
            }
            for (i, width) in [Float(96),84,72,60,48,36].enumerated() {
                let frame = horizontal(width, gamma: gamma)
                let result = try render(frame)
                let equal = result.image.rgba == result.reference.rgba
                #expect(equal, "Horizontal step \(i) gamma=\(gamma)")
                if FrameDamage.wholeFrames {
                    #expect(result.copy == nil)
                } else if i >= 3 {
                    let b = try #require(result.copy)
                    #expect(b.delta() == (-12,0))
                    #expect(result.bytes == 2 * 400 * 240 * 4)
                    let p = try #require(result.presented)
                    #expect(ScrollBlit.stripCoveredByDirty(b.dstXYWH(), p))
                }
            }
        }
        guard !FrameDamage.wholeFrames else { return }
        // Ordinary small dirty frames should keep one backing after the grace period.
        for i in 1...SCROLL_BACK_IDLE_FRAMES {
            var list = horizontal(36).instances
            list[1].fill.x = i.isMultiple(of: 2) ? 0.18 : 0.08
            let result = try render(tracked(400, list, gamma: true))
            let equal = result.image.rgba == result.reference.rgba
            #expect(equal)
            #expect(result.copy == nil)
            let count: UInt64 = i < SCROLL_BACK_IDLE_FRAMES ? 2 : 1
            #expect(result.bytes == count * 400 * 240 * 4)
        }
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func openGLScrollMatchesWholeRenderAndReleasesSecondTexture() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let kept = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                          bundledShaderAssets: true, shaderSource: PortableGLRenderer.bundledShader)
        defer { kept.close() }
        let whole = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                           shaderSource: PortableGLRenderer.bundledShader)
        defer { whole.close() }
        func render(_ frame: RenderFrame) throws -> Output {
            let a = try context.withFramebuffer(width: frame.width, height: frame.height) { try kept.draw(frame) }
            let b = try context.withFramebuffer(width: frame.width, height: frame.height) { try whole.draw(frame) }
            return (a, b, kept.lastScrollBlit, kept.presentedDamageRects(), kept.retainedDamageResidency()?.bytes)
        }
        try exercise(render)
        try exercisePhotoGrid(render)
        try exerciseBlurPatches(render)
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @Test func metalScrollMatchesWholeRenderAndReleasesSecondTexture() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let kept = try MetalRenderer(device: device)
        let whole = try MetalRenderer(device: device)
        func render(_ frame: RenderFrame) throws -> Output {
            let a = try kept.renderEngine.renderOffscreen(frame, commandQueue: kept.commandQueue) { target, commands in
                try kept.encodeUI(frame: frame, into: target, commandBuffer: commands, automaticDamage: true).get()
            }
            let b = try whole.renderOffscreen(frame)
            return (a, b, kept.lastScrollBlit, kept.presentedDamageRects(), kept.retainedDamageResidency()?.bytes)
        }
        try exercise(render)
        try exercisePhotoGrid(render)
        try exerciseBlurPatches(render)
    }
    #endif
}
