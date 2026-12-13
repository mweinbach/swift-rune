import Testing
@testable import Rune

@Suite struct UnseenWindowRestTests {
    private final class Observations {
        weak var pixel: Pixels?
        var builds = 0
        var rests = 0
    }

    #if DEBUG
    @Test func unseenRestKeepsHandlesWhileExplicitReleaseDropsThem() {
        ImageResidency.$testCoordinator.withValue(ImageBudgetCoordinator()) {
            ImageCache.setGpuBudget(.init(resident: 2_000_000))
            exerciseBudgetedRest()
        }
    }

    private func exerciseBudgetedRest() {
        let seen = Observations()
        // Decoded images exercise budgeted mip levels. A mutable raw
        // Pixels buffer has no tail and releases its entire transient shelf.
        let rt = Runtime(state: (), viewport: Vec2(256, 256)) { _, _ in
            let image = ImageCache().rgba(width: 256, height: 256, data: [UInt8](repeating: 164, count: 256 * 256 * 4))
            _ = image.wait(timeout: 10)
            let pixel = image.pixels
            seen.pixel = pixel
            seen.builds += 1
            return el().key("thumbnail").size(256, 256).pixels(pixel)
        }
        rt.imagePacker.gpuDeviceKey = 177
        rt.onRest = { _, _ in seen.rests += 1; return false }
        _ = rt.frame(at: 0)
        let before = rt.imagePacker.pageCount
        let builds = seen.builds
        ImageResidency.unpinAtlasAfterSubmit(rt.imagePacker.atlasID)
        #expect(seen.pixel != nil && before >= 2)
        rt.restUnseen(at: 1)
        #expect(seen.rests == 1)
        #expect(seen.pixel != nil)
        #expect(rt.imagePacker.pageCount == 1)
        #expect(rt.imagePacker.atlas.tailMeta == .rgba8)
        #expect(!rt.hasPendingCommit)
        rt.onMemoryPressure(critical: false, unseen: true)
        rt.onMemoryPressure(critical: true, unseen: true)
        #expect(seen.pixel != nil && seen.builds == builds)
        _ = rt.frame(at: 2)
        #expect(seen.builds == builds)
        rt.dropImages()
        #expect(seen.pixel == nil && rt.imagePacker.pageCount == 0)
        _ = rt.frame(at: 3)
        #expect(seen.builds > builds && seen.pixel != nil)
    }

    #endif

    @Test func launcherKeepsItsImageUponGiveBackAllAndMemoryWarnings() {
        let seen = Observations()
        let rt = Runtime(state: (), viewport: Vec2(100, 100)) { _, _ in
            let pixel = Pixels.fromRGBA(width: 1, height: 1, rgba: [255, 0, 0, 255])
            seen.pixel = pixel
            return el().size(48, 48).pixels(pixel)
        }
        _ = rt.frame(at: 0)
        _ = rt.trimForWindowRest(.giveBackAll, at: 1, launcher: true)
        #expect(seen.pixel != nil)
        _ = rt.memoryWarning(all: true, launcher: true, at: 2)
        #expect(seen.pixel != nil)
    }
}
