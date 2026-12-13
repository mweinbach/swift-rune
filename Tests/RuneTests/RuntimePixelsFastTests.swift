// crates/rune/src/runtime/frame/pixels_fast_tests.rs
import Foundation
import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("In-place refresh of window image slots")
struct RuntimePixelsFastTests {
    private typealias Rect = SIMD4<UInt32>
    private let red: [UInt8] = [255, 0, 0, 255]
    private let green: [UInt8] = [0, 255, 0, 255]
    private let blue: [UInt8] = [0, 0, 255, 255]
    private let orange: [UInt8] = [240, 120, 30, 255]
    private let clear = SIMD4<Float>(0.1, 0.12, 0.16, 1)

    private func solid(_ color: [UInt8], count: Int = 256) -> [UInt8] {
        Array(repeating: color, count: count).flatMap { $0 }
    }

    private func pixels(_ color: [UInt8]) -> Pixels {
        Pixels.fromRGBA(width: 16, height: 16, rgba: solid(color))
    }

    private func make(_ stream: Pixels, _ steady: Pixels, wrapped: Pixels? = nil) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(400, 300), pixelScale: 1) { _, _ in
            var list: El<Void> = col().key("root").sizeFull().bg(.black)
                .child(el().key("stream").absolute(x: 40, y: 50).size(32, 32).pixels(stream))
                .child(el().key("steady").absolute(x: 200, y: 150).size(32, 32).pixels(steady))
            if let wrapped {
                list = list.child(el().key("wrapped").absolute(x: 300, y: 40).size(64, 64)
                    .pixelsWrap(wrapped, rect: [0, 0, 16, 16], .repeat))
            }
            return list
        }
    }

    private func patch(_ target: Pixels, _ rect: Rect) {
        var pixels = target.rgbaBytes()
        for row in Int(rect.y)..<Int(rect.y + rect.w) {
            let start = (row * 16 + Int(rect.x)) * 4
            let end = start + Int(rect.z) * 4
            pixels.replaceSubrange(start..<end, with: solid(orange, count: Int(rect.z)))
        }
        target.updateRects(width: 16, height: 16, src: pixels, rects: [rect])
    }

    private func slot(_ frame: RenderFrame, at x: Float) throws -> DirtyAtlasRect {
        let item = try #require(frame.instances.first { $0.params.y == KIND_IMAGE && $0.rect.x == x })
        let bounds = Rect(item.uv)
        return DirtyAtlasRect(page: Int(item.params.x), rect: bounds, slot: bounds)
    }

    private func expectRefresh(_ rt: Runtime<Void>, _ frame: inout RenderFrame,
                               at source: SourceLocation = #_sourceLocation) throws {
        let copied = rt.tryRefreshShownPixels(in: &frame)
        try #require(copied, sourceLocation: source)
        #expect(rt.allShownPixelsCurrent, sourceLocation: source)
        #expect(rt.imagePacker.dirtyImages == .none, sourceLocation: source)
    }

    @Test func fixedPlacementRefreshesDenseCPUPixelsAndSparseGPUUploads() throws {
        let stream = pixels(red)
        let runtime = make(stream, pixels(blue))
        runtime.imagePacker.setBacking(.cpu)
        let first = runtime.renderFrame(at: 0)
        let before = try #require(SettledWindowFrame(first, scale: 1))
        let full = try slot(first, at: 40)
        var frame = first
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
        stream.set(width: 16, height: 16, rgba: solid(green))
        #expect(!runtime.allShownPixelsCurrent)
        try expectRefresh(runtime, &frame)
        #expect(frame.imageDamage == .rects([full]))
        #expect(frame.imagePagePatches[full.page]?.fromRevision == first.imagePageRevisions[full.page])
        #expect(frame.instances == first.instances)
        #expect(try #require(SettledWindowFrame(frame, scale: 1)) != before)
        let updated = try painter.paint(CpuBootScene(frame: frame), into: &target)
        #expect(updated.dirtyTiles > 0)
        let cpu = target.toRGBA8Tight()
        let start = (60 * frame.width + 52) * 4
        #expect(cpu[start..<(start + 4)].elementsEqual(green))
        let offset = (Int(full.slot.y) * first.images.width + Int(full.slot.x)) * 4
        #expect(first.images.texels[offset..<(offset + 4)].elementsEqual(red))

        runtime.imagePacker.setBacking(.gpu)
        patch(stream, Rect(4, 6, 4, 3))
        let fullFrame = frame
        try expectRefresh(runtime, &frame)
        var partial = full
        partial.rect = Rect(full.slot.x + 4, full.slot.y + 6, 4, 3)
        #expect(frame.imageDamage == .rects([partial]))
        #expect(frame.imagePagePatches[full.page]?.fromRevision == fullFrame.imagePageRevisions[full.page])
        let patchSource = try #require(frame.images.sparseImages)
        try #require(patchSource.pending.count == 1)
        let upload = patchSource.pending[0]
        #expect(upload.rect == partial.rect && upload.slot == full.slot)
        #expect(upload.bytes == solid(orange, count: 12))
        #expect(frame.images.materializedByteCount == nil)
        #expect(runtime.imagePacker.cpuBytes == 0)

        for n in 1...4 {
            let bytes = solid([UInt8(10 * n), 90, 200, 255])
            stream.setShared(width: 16, height: 16, SharedPixelBytes(bytes))
            try expectRefresh(runtime, &frame)
            let source = try #require(frame.images.sparseImages)
            try #require(source.pending.count == 1)
            #expect(source.pending[0].rect == full.rect)
            #expect(source.pending[0].bytes == bytes)
            #expect(frame.instances == first.instances)
            #expect(frame.imageDamage == .rects([full]))
        }
        #expect(patchSource.pending[0].bytes == solid(orange, count: 12))
        #expect(runtime.imagePacker.dirtyImages == .none)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && (canImport(CRuneOffscreenGL) || canImport(Metal))
    @MainActor @Test func persistentGPUTexturePatchesOnlyTheStreamWhileOldSnapshotsStayReplayable() throws {
        let stream = pixels(red)
        let runtime = make(stream, pixels(blue))
        let initial = runtime.renderFrame(at: 0)
        var next = initial
        patch(stream, Rect(4, 6, 4, 3))
        try expectRefresh(runtime, &next)
        let gpu = try OffscreenGPURenderer()
        for (scene, expected) in [(initial, red), (next, orange), (initial, red), (next, orange)] {
            let output = try gpu.renderOffscreen(scene)
            let pixel = output.pixel(x: 52, y: 65)
            #expect([pixel.x, pixel.y, pixel.z, pixel.w] == expected)
            #expect(output.pixel(x: 42, y: 52) == SIMD4<UInt8>(255, 0, 0, 255))
            #expect(output.pixel(x: 210, y: 160) == SIMD4<UInt8>(0, 0, 255, 255))
        }
    }
    #endif

    @Test func incompatibleUpdatesRejectTheWholeBatchBeforeCopying() throws {
        let first = pixels(red), second = pixels(blue)
        let runtime = make(first, second)
        let initial = runtime.renderFrame(at: 0)
        var current = initial
        first.set(width: 16, height: 16, rgba: solid(green))
        func reject(at source: SourceLocation = #_sourceLocation) {
            let refreshed = runtime.tryRefreshShownPixels(in: &current)
            #expect(!refreshed, sourceLocation: source)
            #expect(!runtime.allShownPixelsCurrent, sourceLocation: source)
            #expect(runtime.imagePacker.revision == initial.imageRevision, sourceLocation: source)
            #expect(runtime.imagePacker.dirtyImages == .none, sourceLocation: source)
            #expect(current.imagePageRevisions == initial.imagePageRevisions, sourceLocation: source)
        }
        second.set(width: 32, height: 32, rgba: solid(blue, count: 1024))
        reject()
        second.setGamut(width: 16, height: 16, rgba: solid(blue), gamut: .displayP3)
        reject()
        second.set(width: 0, height: 0, rgba: [])
        reject()
        second.set(width: 16, height: 16, rgba: solid(red))
        try expectRefresh(runtime, &current)
        #expect(current.imageDamage.asRects.count == 2)
        // A stale frame cannot describe uploads relative to the current revision.
        var previous = initial
        first.set(width: 16, height: 16, rgba: solid(blue))
        let stale = runtime.tryRefreshShownPixels(in: &previous)
        #expect(!stale)
        #expect(!runtime.allShownPixelsCurrent)
        try expectRefresh(runtime, &current)
        #expect(current.imageDamage == .rects([try slot(initial, at: 40)]))
    }

    @Test func refreshedAtlasDamageTracksTheVisibleQuadAndScaledPatch() throws {
        let stream = pixels(red), wrapped = pixels(green)
        let runtime = make(stream, pixels(blue), wrapped: wrapped)
        var frame = runtime.renderFrame(at: 0)
        let size: (UInt32, UInt32) = (400, 300)
        var damage = FrameDamage()
        _ = damage.plan(instances: frame.instances, size: size, clear: clear, swap: 1, forceWholeFrames: false)
        func planned(_ frame: RenderFrame) -> FrameImageDamagePlan {
            damage.planWithImages(instances: frame.instances, size: size, clear: clear, swap: 1,
                                  forceWholeFrames: false, dirtyImages: frame.imageDamage.asRects,
                                  skipPrefix: frame.instances.count)
        }
        let streamIndex = try #require(frame.instances.firstIndex { $0.params.y == KIND_IMAGE && $0.rect.x == 40 })
        stream.set(width: 16, height: 16, rgba: solid(green))
        try expectRefresh(runtime, &frame)
        let whole = planned(frame)
        #expect(whole.firstDirtyImage == streamIndex)
        // The Rust runtime's quad includes its shader fringe. The damage
        // planner then expands it by one more pixel for the draw scissor.
        #expect(frame.instances[streamIndex].damageQuadBounds() == SIMD4(39, 49, 73, 83))
        #expect(whole.plan == .part(draw: [Rect(38, 48, 36, 36)], present: [SIMD4(38, 48, 74, 84)]))

        patch(stream, Rect(6, 8, 2, 2))
        try expectRefresh(runtime, &frame)
        let region = planned(frame)
        #expect(region.plan == .part(draw: [Rect(49, 63, 10, 10)], present: [SIMD4(49, 63, 59, 73)]))
        guard case let .part(draw, _) = region.plan else {
            Issue.record("The 2 × 2 texel patch should only damage the filtered subrectangle")
            return
        }
        try #require(draw.count == 1)
        let rect = draw[0]
        #expect(rect.x >= 40 && rect.y >= 50 && rect.x + rect.z <= 72 && rect.y + rect.w <= 82)
        #expect(rect.z < 32 && rect.w < 32)
        #expect(rect.x <= 52 && rect.x + rect.z >= 56 && rect.y <= 66 && rect.y + rect.w >= 70)

        patch(wrapped, Rect(1, 1, 1, 1))
        try expectRefresh(runtime, &frame)
        let tiles = planned(frame)
        let wrappedIndex = try #require(tiles.firstDirtyImage)
        #expect(frame.instances[wrappedIndex].damageQuadBounds() == SIMD4(299, 39, 365, 105))
        #expect(tiles.plan == .part(draw: [Rect(298, 38, 68, 68)], present: [SIMD4(298, 38, 366, 106)]))
    }

    @Test func layerCacheRotationAndBlurRejectLocalDamageButOpacityClipsIt() {
        let size: (UInt32, UInt32) = (200, 160)
        let patch = DirtyAtlasRect(page: 0, rect: Rect(0, 0, 16, 16), slot: Rect(0, 0, 16, 16))
        let background = RenderInstance(rect: SIMD4(0, 0, 200, 160), fill: clear, params: SIMD4(0, KIND_RECT, 0, 1))
        let image = RenderInstance(rect: SIMD4(20, 20, 32, 32), fill: .one,
                                   params: SIMD4(0, KIND_IMAGE, 0, 1), uv: SIMD4(0, 0, 16, 16))
        let box = SIMD4<Float>(10, 10, 60, 60)
        func plan(_ layer: RenderInstance) -> FrameDamagePlan {
            let items = [background, layer, image, RenderInstance.endLayer()]
            var damage = FrameDamage()
            _ = damage.plan(instances: items, size: size, clear: clear, swap: 1, forceWholeFrames: false)
            return damage.planWithImages(instances: items, size: size, clear: clear, swap: 1,
                                         forceWholeFrames: false, dirtyImages: [patch]).plan
        }
        var cached = RenderInstance.beginLayer(bounds: box, clip: NO_CLIP)
        cached.params.w = 1
        cached.radii = packU64ToFloat4(1)
        cached.uv = packU64ToFloat4(42)
        #expect(plan(cached) == .all("image"))
        #expect(plan(.beginLayer(bounds: box, clip: NO_CLIP, spec: LayerSpec(blur: 6))) == .all("image"))
        var turned = RenderInstance.beginLayer(bounds: box, clip: NO_CLIP)
        turned.border = SIMD4(0.7, 0.7, 36, 36)
        #expect(plan(turned) == .all("image"))
        let plain = RenderInstance.beginLayer(bounds: box, clip: SIMD4(24, 24, 48, 48), spec: LayerSpec(opacity: 0.75))
        #expect(plan(plain) == .part(draw: [Rect(23, 23, 26, 26)], present: [SIMD4(23, 23, 49, 49)]))
    }
}
