import Foundation
import Testing
@testable import Rune

@Suite("Thumbnail layout, GOP planning and cache")
struct ThumbnailPlanningTests {
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func cleanApertureRotationAndSampleAspect() throws {
        let crop = CropRect(width: 1_920, height: 1_080)
        let geometry = try DisplayGeometry(codedSize: (1_920, 1_088), crop: crop)
        let layout = try resolveThumbnailLayout(geometry, spec: .fitSquare(320))
        #expect(layout.outputSize == [320, 180])
        #expect(layout.estimatedRGBABytes == 320 * 180 * 4)
        #expect(abs(layout.displayAspect - 16 / 9) < 1e-6)
        #expect(abs(layout.scaleFactor - 320 / 1_920) < 1e-6)
        let portrait = try DisplayGeometry(codedSize: (1_920, 1_080), orient: .rotate90CW)
        let flipped = try DisplayGeometry(codedSize: (1_920, 1_080), orient: .rotate270CW)
        let upright = try resolveThumbnailLayout(portrait, spec: .fitSquare(320))
        #expect(upright.outputSize == [180, 320])
        #expect(abs(upright.displayAspect - 9 / 16) < 1e-6)
        #expect(try resolveThumbnailLayout(flipped, spec: .fixedHeight(160, maxWidth: 320)).outputSize == [90, 160])
        let hdv = try DisplayGeometry(codedSize: (1_440, 1_080), sampleAspect: SampleAspect(4, 3)!)
        let dv = try DisplayGeometry(codedSize: (720, 480), sampleAspect: SampleAspect(8, 9)!)
        #expect(try resolveThumbnailLayout(hdv, spec: .fixedHeight(90, maxWidth: 320)).outputSize == [160, 90])
        #expect(try resolveThumbnailLayout(dv, spec: .fixedWidth(160, maxHeight: 320)).outputSize == [160, 120])
        let scope = try DisplayGeometry(codedSize: (3_840, 1_600))
        #expect(try resolveThumbnailLayout(scope, spec: .fixedHeight(120, maxWidth: 200)).outputSize == [200, 83])
        #expect(try resolveThumbnailLayout(portrait, spec: .fixedWidth(180, maxHeight: 200)).outputSize == [113, 200])
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func noUpscaleByDefaultEvenSizesAndValidation() throws {
        let small = try DisplayGeometry(codedSize: (160, 90))
        #expect(try resolveThumbnailLayout(small, spec: .fitSquare(320)).outputSize == [160, 90])
        let up = ThumbnailSizeSpec.fitSquare(320).withAllowUpscale(true)
        #expect(try resolveThumbnailLayout(small, spec: up).outputSize == [320, 180])
        let large = try DisplayGeometry(codedSize: (1_920, 1_080))
        let even = try resolveThumbnailLayout(large, spec: .fitBox(201, 201).withEvenDimensions(true))
        #expect(even.outputSize == [200, 112])
        #expect(try resolveThumbnailLayout(small, spec: .fitSquare(1).withEvenDimensions(true)).outputSize == [1, 1])
        #expect(throws: ThumbnailStripError.invalidTargetSize([0, 0])) {
            try resolveThumbnailLayout(small, spec: .fitSquare(0))
        }
        #expect(throws: ThumbnailStripError.invalidTargetSize([8_193, 100])) {
            try resolveThumbnailLayout(small, spec: .fitBox(MAX_THUMBNAIL_DIMENSION + 1, 100))
        }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func keyframeBoundariesAndFractionalRate() {
        let key = KeyframeEntry(RationalTime(2, 1)!).withByteOffset(451)
        let index = GopIndex.fromEntries([
            .init(RationalTime(6, 1)!), .init(RationalTime(-2, 1)!), .init(.zero), key,
            .init(RationalTime(4, 2)!), .init(RationalTime(4, 1)!)
        ])
        #expect(index.count == 4)
        #expect(index.keyframes[1].byteOffset == 451)
        #expect(index.gop(for: RationalTime(1_999, 1_000)!)?.gopIndex == 0)
        #expect(index.gop(for: RationalTime(2, 1)!)?.gopIndex == 1)
        #expect(index.gop(for: RationalTime(15, 1)!)?.nextKeyframePts == nil)
        #expect(GopIndex.unknown.gop(for: .zero) == nil)
        let ntsc = GopIndex.fromFrameRate(.ntsc23_976, gopFrames: 48, totalFrames: 144)
        #expect(ntsc.keyframes.map(\.frameIndex) == [0, 48, 96])
        #expect(ntsc.keyframes[1].pts == RationalTime(1_001, 500))
        #expect(GopIndex.uniform(gopDuration: .zero, mediaDuration: RationalTime(5, 1)!).isEmpty)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func plansCoalesceDuplicatesRetainSlotsAndPrioritizeViewport() {
        let index = GopIndex.uniform(gopDuration: RationalTime(2, 1)!, mediaDuration: RationalTime(10, 1)!)
        let times = ThumbnailStripRequest(1).timestampsSecs([4.5, 0.5, 1.2, 4, 0.5, -0.25, 4.9]).timestamps
        let plan = planGopBatches(times, index: index)
        #expect(plan.totalSlots == 7 && plan.uniqueTimestamps == 5)
        #expect(plan.invalidSlots == [5])
        #expect(plan.totalSeeks == 2 && plan.seeksSaved == 3)
        #expect(plan.batches[0].slotCount == 3)
        #expect(plan.batches[0].targets.map(\.slots) == [[1, 4], [2]])
        #expect(plan.batches[1].gopIndex == 2 && plan.batches[1].targets.first?.isKeyframe == true)
        #expect(plan.batches[1].targets.map(\.slots) == [[3], [0], [6]])
        #expect(plan.batches[1].nextKeyframePts == RationalTime(6, 1))
        let unindexed = ThumbnailStripRequest(1).timestampsSecs([0.2, 0.9, 1.8, 4.1, 4.9, 9.0]).timestamps
        let groups = planGopBatches(unindexed, index: .unknown)
        #expect(groups.batches.map(\.targetCount) == [3, 2, 1])
        #expect(groups.batchOrder(forViewport: RationalTime(9, 2)!) == [1, 0, 2])
        #expect(planGopBatches(unindexed, index: .unknown, fallbackGopWindow: .zero).totalSeeks == 6)
    }

    private final class Release: @unchecked Sendable {
        private let lock = NSLock()
        private var released = false
        func record() { lock.withLock { released = true } }
        var seen: Bool { lock.withLock { released } }
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    private func sample(_ key: ThumbnailCacheKey, _ memory: FrameMemory,
                        release: (@Sendable () -> Void)? = nil) throws -> ThumbnailSample {
        let pixels = try ByteFrame(width: 1, height: 1, format: .rgba, color: .srgb, planes: [Data([0, 0, 0, 255])])
        let frame = try VideoFrame(bytes: pixels, frameId: key.assetId.rawValue, residentMemory: memory, onRelease: release)
        let layout = try resolveThumbnailLayout(frame.display, spec: key.sizeSpec)
        return .init(assetId: key.assetId, requestedPts: key.pts, actualPts: key.pts, frame: frame,
                     layout: layout, quality: key.quality)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func lruEnforcesCountAndIndependentByteLimits() throws {
        let cache = ThumbnailStripCache(budget: .init(maxEntries: 2, maxBytes: 250, maxGPUBytes: 180, maxCPUBytes: 200))
        let a = ThumbnailCacheKey.exact(1, .zero, .init())
        let b = ThumbnailCacheKey.exact(2, .zero, .init())
        let c = ThumbnailCacheKey.exact(3, .zero, .init())
        #expect(cache.insert(a, sample: try sample(a, .cpu(100))) == .cached(evicted: 0))
        #expect(cache.insert(b, sample: try sample(b, .cpu(100))) == .cached(evicted: 0))
        #expect(cache.get(a) != nil)
        #expect(cache.insert(c, sample: try sample(c, .gpu(125))) == .cached(evicted: 1))
        #expect(cache.get(b) == nil)
        #expect(cache.peek(a) != nil)
        #expect(cache.stats.residentMemory == FrameMemory(cpuBytes: 100, gpuBytes: 125))
        #expect(cache.insert(c, sample: try sample(c, .gpu(181))) == .rejectedOverBudget)
        #expect(cache.setBudget(.init(maxEntries: 2, maxBytes: 130)) == 1)
        #expect(cache.contains(c) && !cache.contains(a))
        #expect(cache.stats.hits == 1 && cache.stats.misses == 1)
        #expect(cache.stats.evictions == 2 && cache.stats.rejectedOverBudget == 1)
        #expect(cache.evictAsset(3) == 1)
        #expect(cache.stats.residentMemory == .zero)
        #expect(cache.stats.evictions == 3)
        #expect(cache.setBudget(.init(maxEntries: 0, maxBytes: 0)) == 0)
        #expect(cache.insert(b, sample: try sample(b, .cpu(1))) == .rejectedOverBudget)
    }

    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    @Test func previewReplacementReleasesFramesAfterUnlock() throws {
        let cache = ThumbnailStripCache()
        let asset = ThumbnailAssetId.fromStringHash("hello")
        #expect(asset.rawValue == 0xa430_d846_80aa_bd0b)
        let preview = ThumbnailCacheKey.preview(asset, .zero, .init())
        let exact = ThumbnailCacheKey.exact(asset, .zero, .init())
        let release = Release()
        cache.insert(preview, sample: try sample(preview, .cpu(64)) { [weak cache] in
            _ = cache?.stats
            release.record()
        })
        #expect(cache.getBest(asset, pts: .zero, sizeSpec: .init(), allowPreview: false) == nil)
        #expect(cache.getBest(asset, pts: .zero, sizeSpec: .init(), allowPreview: true)?.quality == .keyframePreview)
        cache.insert(exact, sample: try sample(exact, .cpu(128)))
        #expect(release.seen)
        #expect(!cache.contains(preview) && cache.contains(exact))
        #expect(cache.stats.residentEntries == 1 && cache.stats.residentMemory.totalBytes == 128)
        #expect(cache.stats.previewHits == 1 && cache.stats.evictions == 0)
        #expect(cache.clear() == 1)
        #expect(cache.stats.residentEntries == 0)
    }
}
