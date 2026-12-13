import Testing
@testable import Rune

@Suite("Opaque coverage in painter order")
struct InstanceOcclusionTests {
    private func rect(_ x: Float = 0, _ y: Float = 0, _ width: Float = 128, _ height: Float = 128) -> RenderInstance {
        RenderInstance(rect: SIMD4(x, y, width, height), fill: SIMD4(0, 1, 0, 1), params: SIMD4(0, KIND_RECT, 0, 1))
    }

    @Test func opaqueCoreAccountsForBordersCornersAndClips() {
        var box = rect()
        #expect(InstanceOcclusion.opaqueBox(box) == SIMD4(1, 1, 127, 127))
        box.params.x = 3
        #expect(InstanceOcclusion.opaqueBox(box) == SIMD4(4, 4, 124, 124))
        box.uv = SIMD4(2, 3, 4, 5)
        #expect(InstanceOcclusion.opaqueBox(box) == SIMD4(6, 3, 124, 123))
        box.clip = SIMD4(10, 10, 100, 100)
        #expect(InstanceOcclusion.opaqueBox(box) == SIMD4(11, 11, 99, 99))
        var sheet = rect(0, 0, 500, 600)
        sheet.radii = SIMD4(24, 24, 0, 0)
        #expect(InstanceOcclusion.opaqueBox(sheet) == SIMD4(1, 25, 499, 599))
        sheet.radii = SIMD4(-8, -8, 0, 0)
        #expect(InstanceOcclusion.opaqueBox(sheet) == SIMD4(1, cornerExtent(-8) + 1, 499, 599))
    }

    @Test func unsafeCoversAreRejected() {
        let changes: [(inout RenderInstance) -> Void] = [
            { $0.params.y = KIND_IMAGE }, { $0.params.z = 1 }, { $0.fill.w = 0.9999 },
            { $0.fade.w = 1 }, { $0.uv.w = -1 }, { $0.uv.z = -1 }, { $0.uv.x = 0.5 },
            { $0.clip.y = .nan }, { $0.radii.x = .infinity }, { $0.rect.x = 1_000_000 },
            { $0.fill.y = .nan }, { $0.border.w = .nan }, { $0.params.w = -.infinity },
            { $0.rect.z = -1 }, { $0.clip.z = 8 },
        ]
        for change in changes {
            var cover = rect()
            change(&cover)
            #expect(InstanceOcclusion.opaqueBox(cover) == nil)
        }
        #expect(InstanceOcclusion.opaqueBox(rect(0, 0, 65, 65)) == nil)
        #expect(InstanceOcclusion.opaqueBox(rect(0, 0, 66, 66)) != nil)
    }

    @Test func stableIndicesRangeEndsAndSurfaceFences() {
        let square = rect(12, 12, 6, 6)
        let outside = rect(150, 0, 8, 8)
        let stream = [square, square, outside, square, rect(), outside]
        var visibility = InstanceOcclusion()
        visibility.rebuild(stream)
        #expect(visibility.culledCount == 3 && visibility.coveringIndex(for: 3) == 4)
        var ranges: [Range<Int>] = []
        visibility.forEachVisible(in: 0..<stream.count, cullEnd: stream.count) { ranges.append($0) }
        #expect(ranges == [2..<3, 4..<6])
        ranges = []
        visibility.forEachVisible(in: 0..<4, cullEnd: 4) { ranges.append($0) }
        #expect(ranges == [0..<4])
        visibility.rebuild(stream, fences: [3, 40, 3, 2])
        #expect(visibility.surfaceFences == [2, 3, 40])
        #expect(visibility.culledCount == 1 && visibility.coveringIndex(for: 3) == 4)
        visibility.giveBack()
        #expect(visibility.heapBytes == 0 && !visibility.isValid)
    }

    @Test func layersAndFiltersPreserveUnusualBlendAndSampleBehavior() {
        var visibility = InstanceOcclusion()
        let inside = rect(12, 12, 16, 16)
        let cover = rect()
        let begin = RenderInstance.beginLayer(bounds: cover.rect, clip: NO_CLIP)
        visibility.rebuild([inside, begin, inside, cover, .endLayer(), cover])
        #expect(visibility.coveringIndex(for: 0) == nil && visibility.coveringIndex(for: 2) == 3)
        var unusual = [begin.withBlendMode(.multiply), begin.withBlendMode(.screen)]
        for tag in [layerShaderParam, layerMaskParam, layerMotionBlurParam, layerScrollFadeBlurParam] {
            var layer = begin
            layer.params.w = tag
            unusual.append(layer)
        }
        var additive = begin
        additive.params.x = 1
        unusual.append(additive)
        for layer in unusual {
            visibility.rebuild([layer, inside, cover, .endLayer()])
            #expect(visibility.isEmpty && visibility.culledCount == 0)
        }
        let effect = RenderInstance(params: SIMD4(0, KIND_EFFECT, 0, 0))
        visibility.rebuild([inside, effect, cover])
        #expect(visibility.isEmpty)
        var blur = RenderInstance(rect: SIMD4(30, 30, 4, 4), params: SIMD4(4, KIND_BACKDROP_BLUR, 0, 0))
        visibility.rebuild([inside, blur, cover])
        #expect(visibility.isEmpty)
        blur.rect.x = 96
        visibility.rebuild([inside, blur, cover])
        #expect(visibility.coveringIndex(for: 0) == 2)
        blur.params.x = .nan
        visibility.rebuild([inside, blur, cover])
        #expect(visibility.isEmpty)
    }

    @Test func streamingDiscardsEmptyMapWhenAnEarlierSlotMovesUnderAnUnchangedCover() {
        let original = [rect(500, 500, 8, 8), rect(500, 500, 10, 10), rect(520, 500, 8, 8), rect()]
        var visibility = InstanceOcclusion()
        visibility.rebuild(original)
        #expect(visibility.isEmpty)
        var next = original
        next[1] = rect(20, 20, 10, 10)
        next.append(rect(600, 600, 10, 10))
        let reused = visibility.tryKeepEmptyTail(previous: original, instances: next, firstChanged: 1)
        #expect(!reused)
        visibility.rebuild(next)
        #expect(visibility.coveringIndex(for: 1) == 3 && visibility.culledCount == 1)
        var prefix = Array(original.prefix(3))
        visibility.rebuild(prefix)
        let oldRebuilds = visibility.rebuilds
        var soft = rect()
        soft.params.z = 5
        let appended = prefix + [soft, rect(0, 0, 10, 10)]
        let keep = visibility.tryKeepEmptyTail(previous: prefix, instances: appended, firstChanged: prefix.count)
        #expect(keep && visibility.rebuilds == oldRebuilds && visibility.builtLength == appended.count)
        prefix.append(.beginLayer(bounds: rect().rect, clip: NO_CLIP))
        let hasLayer = visibility.tryKeepEmptyTail(previous: appended, instances: prefix, firstChanged: 3)
        #expect(!hasLayer)
    }

    @Test func colorOnlyPatchesReuseCoverageButTransparencyRebuildsIt() {
        var tracker = UploadPrefixTracker()
        func plan(_ instances: [RenderInstance], _ old: InstanceUploadBaseline?) -> InstanceUploadBaseline {
            var frame = RenderFrame(width: 128, height: 128, instances: instances)
            tracker.finish(&frame, paint: 4, scale: 1, viewport: SIMD2(128, 128),
                           textEmitKey: 1, glyphResets: 1, eligible: true, strict: false)
            let env = UploadEnvironment(frame, device: 1, bufferGen: 1, bufferSize: 1024)
            return InstanceWritePlan(previous: old, instances: instances, stream: frame.instanceStream,
                                     environment: env).baseline
        }
        var stream = [rect(30, 30, 8, 8), rect()]
        let first = plan(stream, nil)
        stream[1].fill.x = 0.75
        let changed = plan(stream, first)
        #expect(changed.occlusion.culledCount == 1)
        #expect(changed.occlusion.rebuilds == first.occlusion.rebuilds)
        stream[1].fill.w = 0.75
        let revealed = plan(stream, changed)
        #expect(revealed.occlusion.isEmpty && revealed.occlusion.rebuilds == changed.occlusion.rebuilds + 1)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @MainActor
    @Test func readbackShowsOnlyOpaqueCoverageIsRemoved() throws {
        let gpu = try OffscreenGPURenderer()
        var background = rect(12, 12, 64, 64)
        background.fill = SIMD4(1, 0, 0, 1)
        var frame = RenderFrame(width: 128, height: 128, srgbBlend: true, instances: [background, rect()])
        let covered = try gpu.renderOffscreen(frame)
        let offset = (30 * 128 + 30) * 4
        #expect(Array(covered.rgba[offset..<offset + 4]) == [0, 255, 0, 255])
        #if canImport(Metal)
        #expect(gpu.metal.uploader.activeOcclusion.culledCount == 1)
        #else
        #expect(gpu.gl.culledInstanceCount == 1)
        #endif
        frame.instances[1].fill = SIMD4(0, 0.5, 0, 0.5)
        let visible = try gpu.renderOffscreen(frame)
        #expect(visible.rgba[offset] >= 126 && visible.rgba[offset] <= 129)
        #expect(visible.rgba[offset + 1] >= 126 && visible.rgba[offset + 1] <= 129)
        #if canImport(Metal)
        #expect(gpu.metal.uploader.activeOcclusion.isEmpty)
        #else
        #expect(gpu.gl.culledInstanceCount == 0)
        #endif
    }
    #endif
}
