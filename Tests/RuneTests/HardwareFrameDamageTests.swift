import Testing
import RuneRef
@testable import Rune

#if canImport(Metal) && canImport(QuartzCore)
import Metal
#endif

@MainActor
@Suite("GPU damage follows the uploaded stream and atlas receipts")
struct HardwareFrameDamageTests {
    private func grid() -> Runtime<Bool> {
        Runtime(state: false, viewport: Vec2(512, 256), pixelScale: 1) { alternate, _ in
            let tiles: [El<Bool>] = (0..<8).map { i in
                el().key("tile-\(i)").absolute(x: 12 + Float(i % 4) * 124, y: 12 + Float(i / 4) * 120)
                    .size(16, 16).bg(alternate ? Color(r: 0.3, g: 0.2, b: 0.8) : Color(r: 0.6, g: 0.7, b: 0.4))
            }
            return el().sizeFull().bg(.black).children(tiles)
        }
    }

    private func imageRuntime(_ pixels: Pixels) -> Runtime<Bool> {
        Runtime(state: false, viewport: Vec2(512, 256), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black).child(el().key("patch").absolute(x: 100, y: 50).size(64, 64).pixels(pixels))
        }
    }

    private func imageFrames() -> (RenderFrame, RenderFrame, RenderFrame) {
        var bytes = Array(repeating: UInt8(255), count: 64 * 64 * 4)
        let pixels = Pixels.fromRGBA(width: 64, height: 64, rgba: bytes)
        let runtime = imageRuntime(pixels)
        let initial = runtime.renderFrame(at: 0)
        func edit(_ x: Int, _ channel: Int) -> RenderFrame {
            for row in 18..<26 {
                for column in x..<(x + 8) { bytes[(row * 64 + column) * 4 + channel] = 0 }
            }
            pixels.updateRects(width: 64, height: 64, src: bytes, rects: [SIMD4(UInt32(x), 18, 8, 8)])
            return runtime.renderFrame(at: Double(x) / 60)
        }
        let one = edit(10, 0)
        let two = edit(40, 2)
        return (initial, one, two)
    }

    @Test func runtimePublishesSlotRelativeChangesAndRejectsSkippedReceipts() throws {
        let (first, second, third) = imageFrames()
        let one = HardwareFrameDamage.imageChanges(second, previous: first.imagePageRevisions)
        let two = HardwareFrameDamage.imageChanges(third, previous: second.imagePageRevisions)
        let skipped = HardwareFrameDamage.imageChanges(third, previous: first.imagePageRevisions)
        #expect(skipped.isWhole)
        let patch = try #require(one.asRects.first)
        #expect(one.asRects.count == 1 && two.asRects.count == 1)
        #expect(patch.slot.z == 64 && patch.slot.w == 64)
        #expect(patch.rect == SIMD4(patch.slot.x + 10, patch.slot.y + 18, 8, 8))
        let clean = HardwareFrameDamage.imageChanges(third, previous: third.imagePageRevisions)
        #expect(clean.isNone)
        var manual = third
        manual.images.texels[0] = 1
        #expect(manual.imageDamage.isWhole)
        #expect(manual.imagePageRevisions.isEmpty)
        if !FrameDamage.wholeFrames {
            var tracker = HardwareFrameDamage()
            _ = tracker.plan(first, previous: nil, flat: true, skipPrefix: 0, swap: 7)
            let next = tracker.plan(second, previous: first.instances, flat: true,
                                    skipPrefix: first.instances.count, swap: 7)
            let submitted = try #require(next)
            #expect(submitted.verifiedImagePatches)
            #expect(submitted.plan == .part(draw: [SIMD4(108, 66, 12, 12)], present: [SIMD4(108, 66, 120, 78)]))
            let missing = tracker.plan(third, previous: nil, flat: true, skipPrefix: 0, swap: 7)
            let demoted = try #require(missing)
            #expect(demoted.plan == .all("no previous frame"))
        }
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func openGLReplaysEightScissorsAndImagePatchesAgainstWholeDraws() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let partial = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                             bundledShaderAssets: true, shaderSource: PortableGLRenderer.bundledShader)
        defer { partial.close() }
        let full = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                          shaderSource: PortableGLRenderer.bundledShader)
        defer { full.close() }
        try exerciseGPU { frame in
            let a = try context.withFramebuffer(width: frame.width, height: frame.height) { try partial.draw(frame) }
            let b = try context.withFramebuffer(width: frame.width, height: frame.height) { try full.draw(frame) }
            #expect(a.rgba == b.rgba)
            return (a, partial.presentedDamageRects())
        }
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @Test func metalReplaysEightScissorsAndImagePatchesAgainstWholeDraws() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let partial = try MetalRenderer(device: device)
        let full = try MetalRenderer(device: device)
        try exerciseGPU { frame in
            let a = try partial.renderEngine.renderOffscreen(frame, commandQueue: partial.commandQueue) { target, commands in
                try partial.encodeUI(frame: frame, into: target, commandBuffer: commands, automaticDamage: true).get()
            }
            let b = try full.renderOffscreen(frame)
            #expect(a.rgba == b.rgba)
            return (a, partial.presentedDamageRects())
        }
    }
    #endif

    private func exerciseGPU(_ draw: (RenderFrame) throws -> (Frame, [SIMD4<UInt32>]?)) throws {
        let grid = grid()
        let first = grid.renderFrame(at: 0)
        let (before, initialDamage) = try draw(first)
        #expect(initialDamage == nil)
        grid.update(at: 0.1) { alternate, _ in alternate = true }
        // The first sample starts the fill spring at its previous color.
        // Compare that frame too before checking the visibly moving tiles.
        _ = try draw(grid.renderFrame(at: 0.1))
        let (after, changed) = try draw(grid.renderFrame(at: 0.16))
        #expect(before.rgba != after.rgba)
        if FrameDamage.wholeFrames { #expect(changed == nil) }
        else { #expect(changed?.count == 8) }

        let (original, edited, latest) = imageFrames()
        let (initial, _) = try draw(original)
        let (patched, patch) = try draw(edited)
        #expect(initial.rgba != patched.rgba)
        if FrameDamage.wholeFrames { #expect(patch == nil) }
        else { #expect(patch == [SIMD4(108, 66, 12, 12)]) }

        _ = try draw(original)
        let (stale, fallback) = try draw(latest)
        #expect(stale.rgba != patched.rgba)
        #expect(fallback == nil)
    }
}

extension HardwareFrameDamageTests {
    @Test func firstCompleteImagePageCanFollowAPrimedEmptyAtlas() throws {
        let pixels = Pixels.fromRGBA(width: 32, height: 32,
                                     rgba: [UInt8](repeating: 255, count: 32 * 32 * 4))
        let runtime = Runtime<Bool>(state: false, viewport: Vec2(512, 256),
                                    pixelScale: 1, reducedMotion: true) { visible, _ in
            let root: El<Bool> = el().sizeFull().bg(.black)
            return visible ? root.child(el().absolute(x: 120, y: 30).size(32, 32).pixels(pixels)) : root
        }
        let empty = runtime.renderFrame(at: 0)
        try #require(empty.imagePageRevisions.isEmpty)
        runtime.update(at: 0.1) { visible, _ in visible = true }
        // Entering content starts at zero opacity. The upload occurs on
        // the first frame in which the image is actually painted.
        let entering = runtime.renderFrame(at: 0.1)
        let first = entering.imagePageRevisions.isEmpty ? runtime.renderFrame(at: 0.22) : entering
        try #require(first.imagePageRevisions.count == 1)
        let change = HardwareFrameDamage.imageChanges(first, previous: empty.imagePageRevisions)
        let page = try #require(change.asRects.first)
        #expect(page.page == 0 && change.asRects.count == 1)
        #expect(page.slot == page.rect)
        #expect(page.rect == SIMD4<UInt32>(0, 0, UInt32(first.images.width), UInt32(first.images.height)))

        var invalid = first
        let patch = SIMD4<UInt32>(0, 0, 2, 2)
        invalid.imageDamage = .rects([DirtyAtlasRect(page: 0, rect: patch, slot: page.slot)])
        #expect(HardwareFrameDamage.imageChanges(invalid, previous: []).isWhole)
        if !FrameDamage.wholeFrames {
            var tracker = HardwareFrameDamage()
            let coldResult = tracker.plan(first, previous: nil, flat: true, skipPrefix: 0, swap: 7)
            let cold = try #require(coldResult)
            #expect(!cold.verifiedImagePatches)
            tracker.reset()
            _ = tracker.plan(empty, previous: nil, flat: true, skipPrefix: 0, swap: 7)
            let warmResult = tracker.plan(first, previous: empty.instances, flat: true, skipPrefix: 0, swap: 7)
            let warm = try #require(warmResult)
            #expect(warm.verifiedImagePatches)
            guard case let .part(_, present) = warm.plan else {
                Issue.record("A new page on an empty atlas should redraw only the newly visible image")
                return
            }
            try #require(present.count == 1)
            #expect(present[0].x <= 120 && present[0].z >= 152)
            #expect(present[0].y <= 30 && present[0].w >= 62)
        }
    }
}
