import Testing
import RuneRef
@testable import Rune

@Suite("Caller-owned image atlas publications")
struct ImagePageUploadTests {
    private func pixels(_ color: [UInt8], width: UInt32 = 1, height: UInt32 = 1) -> Pixels {
        .fromRGBA(width: width, height: height,
                  rgba: Array(repeating: color, count: Int(width * height)).flatMap { $0 })
    }

    #if DEBUG && !os(WASI)
    @Test func dirtyEpochsLimitUploadsToChangedPages() throws {
        let red = pixels([255, 0, 0, 255])
        let green = pixels([0, 255, 0, 255])
        let blue = pixels([0, 0, 255, 255])
        defer { withExtendedLifetime((red, green, blue)) {} }
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let pages = ImagePageUploads()
        var prepared = [Int]()
        func visits(limit: Int = 4096) throws -> UInt64 {
            _ = takeImageUploadThreadCounters()
            prepared.removeAll(keepingCapacity: true)
            _ = try pages.upload(&atlas, limit: limit, retainingCPU: false, resize: { _ in },
                prepare: { i, _, action in prepared.append(i); return action == .keep },
                write: { _, _, _ in })
            return takeImageUploadThreadCounters().uploadPagesVisited
        }
        let placement = atlas.place(red, drawnSize: [1, 1])
        _ = try #require(placement)
        #expect(try visits() == 1)
        let slots = atlas.slotVisits
        for _ in 0..<8 {
            #expect(try visits() == 0)
            #expect(prepared.isEmpty)
        }
        #expect(atlas.slotVisits == slots)
        let g = atlas.place(green, drawnSize: [1, 1])
        let first = try #require(g)
        let b = atlas.place(blue, drawnSize: [1, 1])
        let second = try #require(b)
        #expect(first.page == second.page)
        #expect(try visits() == 1)
        #expect(prepared == [first.page])
        #expect(try visits() == 0)
        #expect(try visits(limit: 32) == 1)
        #expect(try visits() == 1)
    }
    #endif

    @Test func failedTransactionReplaysSlotsAndRejectsNestedChanges() throws {
        enum WriteError: Error { case failure }
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let source = pixels([247, 56, 32, 255])
        defer { withExtendedLifetime(source) {} }
        let placement = atlas.place(source, drawnSize: SIMD2(repeating: 1))
        try #require(placement != nil)
        let pages = ImagePageUploads()
        var writes: [[UInt8]] = []
        func publish(fail: Bool = false, limit: Int = 4096) throws -> UploadedImages {
            try pages.upload(&atlas, limit: limit, retainingCPU: false, resize: { _ in },
                             prepare: { _, _, action in action == .keep },
                             write: { _, _, bytes in
                if fail { throw WriteError.failure }
                writes.append(bytes)
            })
        }
        #expect(throws: WriteError.self) { try publish(fail: true) }
        #expect(!pages.populated && pages.current == nil)
        let restored = try publish()
        #expect(restored.uploadedBytes == 4 && restored.regions == 1)
        #expect(writes == [[247, 56, 32, 255]])
        try pages.withBinding(restored) {
            #expect(throws: ImageUploadError.activeDraw) { try publish() }
            #expect(throws: ImageUploadError.activeDraw) { try pages.withBinding(restored) {} }
        }
        let inactive = try publish(limit: 32)
        #expect(inactive.textureCount == 0 && inactive.uploadedBytes == 0 && pages.pages == [nil])
        #expect(throws: ImageUploadError.stalePublication) { try pages.withBinding(restored) {} }
        #expect(try publish().uploadedBytes == 4)
        #expect(writes.count == 2)
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    private func image(_ placement: PlacedImage, x: Float = 0) -> RenderInstance {
        RenderInstance(rect: SIMD4(x, 0, 8, 8), fill: SIMD4(repeating: 1),
                       params: SIMD4(Float(placement.page), KIND_IMAGE, 0, 0),
                       uv: SIMD4<Float>(placement.rect))
    }

    private func cached(_ key: UInt64, x: Float = 0) -> RenderInstance {
        var layer = RenderInstance.beginLayer(bounds: SIMD4(x, 0, 8, 8), clip: NO_CLIP)
        layer.params.w = 1
        layer.radii = packU64ToFloat4(key)
        layer.uv = packU64ToFloat4(19)
        return layer
    }

    @Test func parentInheritsElidedChildPagesWithoutInvalidatingUnrelatedLayers() {
        var tracking = LayerImageDependencies()
        let pixels = RenderInstance(rect: SIMD4(0, 0, 8, 8), params: SIMD4(2, KIND_IMAGE, 0, 0))
        let child = RenderFrame(width: 8, height: 8,
                                instances: [cached(7), pixels, .endLayer()])
        tracking.record(child, direct: true, resident: [7: 19])
        let parent = RenderFrame(width: 8, height: 8,
                                 instances: [cached(8), cached(7), .endLayer(), .endLayer(),
                                             cached(9), .endLayer()])
        tracking.record(parent, direct: true, resident: [7: 19, 8: 19, 9: 19])
        #expect(tracking.affected(by: [1]).isEmpty)
        #expect(tracking.affected(by: [2]) == [7: 19, 8: 19])
        tracking.trim(retaining: [8: 19, 9: 19])
        #expect(tracking.affected(by: nil) == [8: 19])
    }

    @MainActor @Test func onlyCachesSamplingModifiedPagesAreEvicted() throws {
        let renderer = try OffscreenGPURenderer()
        let palette = SharedPixelBytes(Array(repeating: [UInt8](arrayLiteral: 255, 0, 0, 255), count: 1025).flatMap { $0 })
        let left = Pixels.fromShared(width: 1025, height: 1, palette)
        let right = pixels([0, 255, 0, 255], width: 1025)
        defer { withExtendedLifetime((left, right)) {} }
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let a = atlas.place(left, drawnSize: SIMD2(1025, 1))
        let b = atlas.place(right, drawnSize: SIMD2(1025, 1))
        let leftItem = image(try #require(a))
        let rightItem = image(try #require(b), x: 8)
        atlas.endFrame()
        let frame = RenderFrame(width: 16, height: 8, instances: [
            cached(31), leftItem, .endLayer(), cached(32, x: 8), rightItem, .endLayer()
        ])
        let first = try renderer.renderOffscreen(frame, images: &atlas)
        #expect(first.pixel(x: 4, y: 4) == SIMD4(255, 0, 0, 255))
        #expect(renderer.layerStats().cachedLayers == 2 && atlas.cpuBytes() == 0)
        left.set(width: 1025, height: 1, rgba: pixels([0, 0, 255, 255], width: 1025).rgbaBytes())
        let changes = atlas.tryRefreshShownInPlace()
        #expect(changes?.count == 1)
        let updated = try renderer.uploadImages(&atlas)
        #expect(updated.uploadedBytes == 4100 && updated.regions == 1)
        #expect(renderer.layerStats().cachedLayers == 1)
        let next = try renderer.renderOffscreen(frame, images: updated)
        #expect(next.pixel(x: 4, y: 4) == SIMD4(0, 0, 255, 255))
        #expect(next.pixel(x: 12, y: 4) == first.pixel(x: 12, y: 4))
        #expect(renderer.layerStats().hits == 1)
        #expect(palette.bytes[0] == 255 && palette.bytes[2] == 0)
    }

    @MainActor @Test func manualPagesCanChangeWithoutARevisionBump() throws {
        let renderer = try OffscreenGPURenderer()
        let item = RenderInstance(rect: SIMD4(0, 0, 8, 8), fill: SIMD4(repeating: 1),
                                  params: SIMD4(0, KIND_IMAGE, 0, 0), uv: SIMD4(0, 0, 1, 1))
        var frame = RenderFrame(width: 8, height: 8,
                                imagePages: [RGBA8Atlas(width: 1, height: 1, texels: [255, 0, 0, 255])],
                                instances: [cached(1), item, .endLayer()])
        #expect(try renderer.renderOffscreen(frame).pixel(x: 3, y: 3) == SIMD4(255, 0, 0, 255))
        frame.imagePages[0].texels = [0, 0, 255, 255]
        #expect(try renderer.renderOffscreen(frame).pixel(x: 3, y: 3) == SIMD4(0, 0, 255, 255))
    }

    @MainActor @Test func dirtyImageMovesThroughTheActualBlurReadRegion() throws {
        let renderer = try OffscreenGPURenderer()
        var atlas = ImageAtlas()
        let near = pixels([255, 0, 0, 255], width: 16, height: 16)
        let far = pixels([0, 0, 255, 255], width: 16, height: 16)
        let left = atlas.place(near, drawnSize: SIMD2(repeating: 24))
        let right = atlas.place(far, drawnSize: SIMD2(repeating: 24))
        atlas.endFrame()
        var a = image(try #require(left))
        a.rect = SIMD4(28, 28, 16, 16)
        var b = image(try #require(right))
        b.rect = SIMD4(180, 40, 24, 24)
        let blur = RenderInstance(rect: SIMD4(48, 20, 40, 40), fill: SIMD4(0, 0, 0, 1),
                                  params: SIMD4(8, KIND_BACKDROP_BLUR, 0, 1))
        let frame = RenderFrame(width: 256, height: 128, instances: [a, blur, b])
        func damage() -> [SIMD4<UInt32>]? {
            #if canImport(Metal)
            return renderer.metal.presentedDamageRects()
            #else
            return renderer.gl.presentedDamageRects()
            #endif
        }
        func change(_ target: Pixels, _ color: [UInt8]) throws -> UploadedImages {
            target.set(width: 16, height: 16, rgba: Array(repeating: color, count: 256).flatMap { $0 })
            let changed = atlas.tryRefreshShownInPlace()
            #expect(changed?.count == 1)
            #expect(atlas.dirtyImages.asRects.count == 1)
            return try renderer.uploadImages(&atlas)
        }
        let initial = try renderer.uploadImages(&atlas)
        let first = try renderer.renderOffscreen(frame, images: initial)
        _ = try renderer.renderOffscreen(frame, images: initial)
        #expect(first.pixel(x: 192, y: 52) == SIMD4(0, 0, 255, 255))
        _ = try change(far, [0, 255, 0, 255])
        // A repeated publication with no new writes retains the proof of the edit.
        let farUpdate = try renderer.uploadImages(&atlas)
        #expect(farUpdate.uploadedBytes == 0)
        let second = try renderer.renderOffscreen(frame, images: farUpdate)
        if !FrameDamage.wholeFrames {
            let partial = try #require(damage())
            #expect(partial.count == 1 && partial[0].x > 160 && partial[0].z < 40)
        }
        #expect(second.pixel(x: 192, y: 52) == SIMD4(0, 255, 0, 255))
        #expect(second.pixel(x: 49, y: 36) == first.pixel(x: 49, y: 36))
        let nearUpdate = try change(near, [0, 255, 255, 255])
        let third = try renderer.renderOffscreen(frame, images: nearUpdate)
        #expect(damage() == nil)
        #expect(third.pixel(x: 30, y: 36) == SIMD4(0, 255, 255, 255))
        #expect(third.pixel(x: 49, y: 36) != first.pixel(x: 49, y: 36))
        // Missing a revision makes the next receipt insufficient on its own.
        _ = try change(near, [230, 100, 0, 255])
        let skipped = try change(far, [255, 255, 255, 255])
        let fourth = try renderer.renderOffscreen(frame, images: skipped)
        #expect(damage() == nil)
        #expect(fourth.pixel(x: 30, y: 36).x >= 229)
        #expect(fourth.pixel(x: 192, y: 52) == SIMD4(255, 255, 255, 255))
    }

    #if canImport(CRuneOffscreenGL) && !canImport(Metal)
    @MainActor @Test(arguments: [false, true])
    func cachedImageDamageClipsRootBlendsAndSkipsTheSubtree(nested: Bool) throws {
        guard !FrameDamage.wholeFrames else { return }
        let device = try OffscreenGPURenderer()
        var atlas = ImageAtlas()
        let source = pixels([255, 0, 0, 255], width: 8, height: 8)
        defer { withExtendedLifetime(source) {} }
        let slot = atlas.place(source, drawnSize: SIMD2(repeating: 8))
        var sample = image(try #require(slot))
        let bounds = SIMD4<Float>(0, 0, 192, 96)
        sample.rect = bounds
        var layer = cached(91)
        layer.rect = bounds
        layer.fill.w = 0.5
        let receipt = try device.uploadImages(&atlas)

        func scene(_ green: Float) -> RenderFrame {
            var draws = [RenderInstance(rect: bounds, fill: SIMD4(0, 0, 1, 1))]
            if nested {
                var parent = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP)
                parent.fill.w = 0.75
                draws.append(parent)
            }
            draws += [layer, sample, .endLayer()]
            if nested { draws.append(.endLayer()) }
            draws.append(RenderInstance(rect: SIMD4(72, 24, 12, 12), fill: SIMD4(0, green, 0, 1)))
            return RenderFrame(width: 192, height: 96, instances: draws)
        }

        let initial = try device.renderOffscreen(scene(1), images: receipt)
        let before = device.layerStats()
        #expect(before.cachedLayers == 1)
        let partial = try device.renderOffscreen(scene(0), images: receipt)
        let damage = try #require(device.gl.presentedDamageRects())
        #expect(damage.count == 1 && damage[0].z < 40 && damage[0].w < 40)
        let hit = device.layerStats()
        #expect(hit.hits == before.hits + 1 && hit.misses == before.misses)
        #expect(hit.allocations == before.allocations)
        #expect(partial.pixel(x: 76, y: 28) != initial.pixel(x: 76, y: 28))
        // A second composite outside the scissor would change the red/blue blend.
        let outside = initial.pixel(x: 16, y: 40)
        #expect(outside.x > 0 && outside.z > 0)
        #expect(partial.pixel(x: 16, y: 40) == outside)
        device.gl.invalidateCompositorDamage()
        let whole = try device.renderOffscreen(scene(0), images: receipt)
        #expect(partial == whole)
    }
    #endif

    @MainActor @Test func cpuHandoffAndSingleTexelPatchInvalidateCachedLayer() throws {
        let device = try OffscreenGPURenderer()
        var atlas = ImageAtlas()
        let source = pixels([255, 0, 0, 255], width: 8, height: 8)
        let placementSlot = atlas.place(source, drawnSize: SIMD2(repeating: 8))
        let placement = try #require(placementSlot)
        let layer = cached(71)
        let frame = RenderFrame(width: 8, height: 8, instances: [layer, image(placement), .endLayer()])
        let initial = try device.uploadImagesRetainingCPU(&atlas)
        #expect(initial.textureCount == 1 && initial.textureBytes == initial.uploadedBytes)
        #expect(atlas.cpuBytes() > 0 && atlas.backing == .cpu)
        let first = try device.renderOffscreen(frame, images: initial)
        #expect(first.pixel(x: 3, y: 2) == SIMD4(255, 0, 0, 255))
        let second = try device.uploadImages(&atlas)
        #expect(second.uploadedBytes == 0 && second.regions == 0)
        #expect(atlas.cpuBytes() == 0 && atlas.backing == .gpu)
        #expect(try device.renderOffscreen(frame, images: second) == first)
        #expect(device.layerStats().hits > 0)
        var edited = try #require(source.toRGBA()).rgba
        let start = (2 * 8 + 3) * 4
        edited.replaceSubrange(start..<start + 4, with: [0, 255, 0, 255])
        source.updateRects(width: 8, height: 8, src: edited, rects: [SIMD4(3, 2, 1, 1)])
        #expect(atlas.place(source, drawnSize: SIMD2(repeating: 8))?.rect == placement.rect)
        let third = try device.uploadImages(&atlas)
        #expect(third.uploadedBytes == 4 && third.regions == 1)
        #expect(throws: ImageUploadError.stalePublication) { try device.renderOffscreen(frame, images: second) }
        let update = try device.renderOffscreen(frame, images: third)
        #expect(update.pixel(x: 3, y: 2) == SIMD4(0, 255, 0, 255))
        #expect(update.pixel(x: 4, y: 2) == SIMD4(255, 0, 0, 255))
        #expect(device.imageTextureBytes == initial.textureBytes)
        #expect(try device.clearImages())
        #expect(!device.hasImages && device.imageTextureBytes == 0)
        #expect(try !device.clearImages())
        #expect(throws: ImageUploadError.stalePublication) { try device.renderOffscreen(frame, images: third) }
        #expect(try device.renderOffscreen(frame, images: &atlas) == update)
    }

    #if DEBUG && !os(WASI)
    @MainActor @Test func fullRestResetsDrawsWhilePruningBudgetedImages() throws {
        try ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            let renderer = try OffscreenGPURenderer()
            ImageCache.setGpuBudget(.init(resident: 16 << 20))
            defer { ImageCache.setGpuBudget(nil) }
            let source = pixels([204, 33, 64, 255], width: 8, height: 8)
            defer { withExtendedLifetime(source) {} }
            var atlas = ImageAtlas()
            let position = atlas.place(source, drawnSize: SIMD2(repeating: 8))
            let placed = try #require(position)
            let receipt = try renderer.uploadImages(&atlas)
            var instances = [RenderInstance](repeating: .zero, count: 4096)
            instances.append(image(placed))
            let frame = RenderFrame(width: 8, height: 8, instances: instances)
            let sample = try renderer.renderOffscreen(frame, images: receipt)
            let drawnBytes = renderer.gpuResourceUsage().bytes(.instanceBuffers)
            #expect(drawnBytes > 0)
            try renderer.giveBack(all: true, images: atlas)
            #expect(renderer.gpuResourceUsage().bytes(.instanceBuffers) < drawnBytes)
            #expect(renderer.imageTextureBytes == receipt.textureBytes)
            #expect(try renderer.renderOffscreen(frame, images: receipt) == sample)
            ImageCache.setGpuBudget(nil)
            try renderer.giveBack(all: true, images: atlas)
            #expect(!renderer.hasImages && renderer.imageTextureBytes == 0)
        }
    }
    #endif

    @MainActor @Test func fullRestRetiresImageStorageAndTheNextUploadRestoresIt() throws {
        let renderer = try OffscreenGPURenderer()
        var atlas = ImageAtlas()
        let source = pixels([244, 57, 27, 255], width: 8, height: 8)
        defer { withExtendedLifetime(source) {} }
        let placement = atlas.place(source, drawnSize: SIMD2(repeating: 8))
        let placed = try #require(placement)
        let upload = try renderer.uploadImages(&atlas)
        let frame = RenderFrame(width: 8, height: 8, instances: [image(placed)])
        let original = try renderer.renderOffscreen(frame, images: upload)
        let allocated = renderer.gpuResourceUsage().bytes(.imageAtlas)
        try renderer.giveBack(images: atlas)
        #expect(try renderer.renderOffscreen(frame, images: upload) == original)
        try renderer.giveBack(all: true)
        #expect(!renderer.hasImages && renderer.imageTextureBytes == 0)
        #expect(renderer.gpuResourceUsage().bytes(.imageAtlas) < allocated)
        #expect(throws: ImageUploadError.stalePublication) { try renderer.renderOffscreen(frame, images: upload) }
        #expect(try renderer.renderOffscreen(frame, images: &atlas) == original)
    }

    @MainActor @Test func growthKeepsRowsAndCrossDeviceReplayRecoversBothColors() throws {
        let renderer = try OffscreenGPURenderer()
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let w: UInt32 = IMAGE_ATLAS_SIZE, h: UInt32 = IMAGE_PAGE_START_ROWS
        let size = SIMD2(Float(w), Float(h))
        let left = pixels([56, 159, 213, 255], width: w, height: h)
        let right = pixels([233, 16, 71, 255], width: w, height: h)
        defer { withExtendedLifetime((left, right)) {} }
        let aSlot = atlas.place(left, drawnSize: size)
        let a = try #require(aSlot)
        let start = try renderer.uploadImages(&atlas)
        let bSlot = atlas.place(right, drawnSize: size)
        let b = try #require(bSlot)
        #expect(a.page == b.page && b.rect.y == h && atlas.canCopyRowsOnGrow(at: a.page))
        let frame = RenderFrame(width: 16, height: 8, instances: [image(a), image(b, x: 8)])
        let grown = try renderer.uploadImages(&atlas)
        #expect(grown.textureBytes == start.textureBytes * 2)
        #expect(grown.uploadedBytes + grown.copiedBytes == grown.textureBytes)
        #if !canImport(Metal)
        #expect(grown.copiedBytes == start.textureBytes)
        #endif
        let first = try renderer.renderOffscreen(frame, images: grown)
        #expect(first.pixel(x: 4, y: 4) == SIMD4(56, 159, 213, 255))
        #expect(first.pixel(x: 12, y: 4) == SIMD4(233, 16, 71, 255))
        let second = try OffscreenGPURenderer()
        #expect(throws: ImageUploadError.stalePublication) { try second.renderOffscreen(frame, images: grown) }
        #expect(try second.renderOffscreen(frame, images: &atlas) == first)
        let replacement = try renderer.uploadImages(&atlas)
        #expect(replacement.uploadedBytes == replacement.textureBytes && replacement.copiedBytes == 0)
        #expect(try renderer.renderOffscreen(frame, images: replacement) == first)
        _ = try renderer.renderOffscreen(frame)
        #expect(!renderer.hasImages)
        #expect(throws: ImageUploadError.stalePublication) { try renderer.renderOffscreen(frame, images: replacement) }
        #expect(try renderer.renderOffscreen(frame, images: &atlas) == first)
    }

    @MainActor @Test func pruningAHoleDoesNotMoveLaterPages() throws {
        let renderer = try OffscreenGPURenderer()
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let a = pixels([255, 0, 0, 255], width: 1025)
        let b = pixels([0, 255, 0, 255], width: 1025)
        defer { withExtendedLifetime((a, b)) {} }
        let leftSlot = atlas.place(a, drawnSize: SIMD2(1025, 1))
        let left = try #require(leftSlot)
        let rightSlot = atlas.place(b, drawnSize: SIMD2(1025, 1))
        let right = try #require(rightSlot)
        #expect(left.page == 0 && right.page == 1)
        let frame = RenderFrame(width: 16, height: 8, instances: [image(left), image(right, x: 8)])
        let first = try renderer.uploadImages(&atlas)
        #expect(renderer.imageTextureCount == 2)
        #expect(try renderer.renderOffscreen(frame, images: first).pixel(x: 3, y: 4) == SIMD4(255, 0, 0, 255))
        atlas.endFrame()
        _ = atlas.place(b, drawnSize: SIMD2(1025, 1))
        atlas.endFrame()
        atlas.rest()
        try #require(atlas.pages.count == 2 && !atlas.pages[0].isActive && atlas.pages[1].isActive)
        #expect(try renderer.pruneImages(atlas))
        #expect(renderer.imageTextureCount == 1)
        let second = try renderer.uploadImages(&atlas)
        #expect(second.uploadedBytes == 0 && second.textureBytes == 1025 * 4)
        let result = try renderer.renderOffscreen(frame, images: second)
        #expect(result.pixel(x: 3, y: 4) == SIMD4(0, 0, 0, 255))
        #expect(result.pixel(x: 13, y: 4) == SIMD4(0, 255, 0, 255))
    }
    #endif
}
