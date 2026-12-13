import Testing
@testable import Rune

@Suite("AppKit live-resize cursor and tooltip synchronization")
struct MacPlatformSyncTests {
    @Test func anImageReassertionCannotSkipThePostResizeRefresh() {
        var sync = MacOSCursorSync.synced
        let initial = sync.sync(inLiveResize: false)
        #expect(initial == .apply)
        let reassert = sync.reassert(inLiveResize: true)
        #expect(reassert == .hold)
        #expect(sync == .deferred)
        let resize = sync.sync(inLiveResize: true)
        #expect(resize == .hold)
        let earlyPoll = sync.postResize(inLiveResize: true)
        #expect(earlyPoll == .hold)
        let stale = sync.reassert(inLiveResize: false)
        #expect(stale == .hold)
        let after = sync.postResize(inLiveResize: false)
        #expect(after == .apply)
        #expect(sync == .synced)
        let repeated = sync.postResize(inLiveResize: false)
        #expect(repeated == .hold)
        let latest = sync.reassert(inLiveResize: false)
        #expect(latest == .apply)
    }

    @Test func normalSyncAndTeardownEachClearADeferredImage() {
        var sync = MacOSCursorSync.deferred
        let applied = sync.sync(inLiveResize: false)
        #expect(applied == .apply)
        let after = sync.postResize(inLiveResize: false)
        #expect(after == .hold)
        _ = sync.sync(inLiveResize: true)
        sync.reset()
        #expect(sync == .synced)
        let stale = sync.postResize(inLiveResize: false)
        #expect(stale == .hold)
    }

    @Test func deferTooltipInstallationOnlyWhileARelevantInteractionIsActive() {
        for mask in 0..<64 {
            let skip = MacOSCursorSync.skipHelp(
                animating: mask & 1 != 0, scrolling: mask & 2 != 0,
                appDragging: mask & 4 != 0, dragOut: mask & 8 != 0,
                pointerGrabbed: mask & 16 != 0, inLiveResize: mask & 32 != 0)
            #expect(skip == (mask >= 3))
        }
    }

    @MainActor
    @Test func nativeRegionsScaleOnceAndDifferentiateEmptyFromHeld() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(280, 180), pixelScale: 1.5) { _, cx in
            cx.zoom(2)
            return el().sizeFull()
        }
        _ = rt.frame(at: 0)
        #expect(rt.windowToolTips(inLiveResize: false)?.isEmpty == true)
        rt.helpState.regions = [(SIMD4<Float>(10, 12, 50, 40), "Tip")]
        let normal = try #require(rt.windowToolTips(inLiveResize: false)?.first)
        #expect(normal.0.left == 20 && normal.0.top == 24)
        #expect(normal.0.right == 100 && normal.0.bottom == 80)
        #expect(normal.1 == "Tip")
        #expect(rt.windowToolTips(inLiveResize: true) == nil)
        rt.activeDragOut = (path: "item", key: nil, onEnd: nil)
        #expect(rt.windowToolTips(inLiveResize: false) == nil)
        rt.activeDragOut = nil
        #expect(rt.windowToolTips(inLiveResize: false)?.count == 1)
    }
}
