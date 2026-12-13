import Testing
@testable import Rune

@Suite("Android secure windows") @MainActor
struct AndroidCaptureExclusionTests {
    private final class Wakes: @unchecked Sendable { var count = 0 }
    private func page(_ key: String) -> AppWindowSpec<Int> {
        .fromApp(key, App(title: key, size: Vec2(160, 120), state: 0) { _, _ in el() })
    }

    @Test func initialFlagAndCreatedOverridesAreAppliedBeforeDraw() {
        let host = AndroidHostCoordinator()
        defer { host.handle(.destroy) }
        host.pages.setInitial([page("public").boxed()])
        #expect(!host.pages.excludeFromCapture)
        let app = App(title: "private", size: Vec2(100, 100), state: 0) { _, _ in el() }
            .excludeFromCapture(true)
        host.pages.setInitial([AppWindowSpec.fromApp("vault", app).boxed()])
        #expect(host.takeExcludeFromCaptureSync() == true)
        #expect(host.takeExcludeFromCaptureSync() == nil)
        host.pages.setInitial([page("created").onCreated { $0.setExcludeFromCapture(true) }.boxed()])
        #expect(host.pages.pump())
        #expect(host.pages.excludeFromCapture)
    }

    @Test func liveToggleWakesOnlyChangesStateOnceAndSurvivesSurfaceLoss() {
        let wakes = Wakes()
        let host = AndroidHostCoordinator(pages: AndroidPageStack(waker: Waker { wakes.count += 1 }))
        defer { host.handle(.destroy) }
        let handle = host.pages.openPage(page("main"))
        _ = host.pages.stepTopFrame()
        let before = wakes.count
        handle.setExcludeFromCapture(true)
        #expect(wakes.count > before)
        #expect(host.pages.pump())
        #expect(host.takeExcludeFromCaptureSync() == true)
        handle.setExcludeFromCapture(true)
        #expect(!host.pages.pump())
        host.handle(.surfaceCreated(widthPx: 160, heightPx: 120, scale: 1, dark: false))
        host.handle(.surfaceDestroyed)
        host.handle(.surfaceCreated(widthPx: 320, heightPx: 240, scale: 2, dark: false))
        #expect(host.pages.excludeFromCapture)
        handle.setExcludeFromCapture(false)
        #expect(host.pages.pump())
        #expect(host.takeExcludeFromCaptureSync() == false)
    }

    @Test func transparentSheetDoesNotRevealUnderlyingContent() {
        let pages = AndroidPageStack()
        defer { pages.shutdown() }
        pages.openPage(page("root"))
        let vault = pages.openPage(page("vault").excludeFromCapture(true).keepRunning())
        pages.openPage(page("sheet"))
        #expect(pages.visibleKeys == ["root", "vault", "sheet"])
        #expect(pages.excludeFromCapture)
        vault.hide()
        #expect(pages.pump())
        #expect(!pages.excludeFromCapture)
        vault.show()
        #expect(pages.pump())
        #expect(pages.excludeFromCapture)
        vault.close()
        #expect(pages.pump())
        #expect(!pages.excludeFromCapture)
        vault.open()
        #expect(pages.pump())
        #expect(pages.excludeFromCapture)
    }
}
