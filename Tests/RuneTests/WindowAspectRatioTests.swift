import RuneMotion
import Testing
@testable import Rune
#if os(macOS)
import AppKit
#endif

@Suite("Content aspect ratios")
struct WindowAspectRatioTests {
    @Test func appWindowAndSharedWindowKeepTheSameRatioAcrossOptionChanges() {
        let app = App<Void>(title: "parent", size: Vec2(800, 450), state: ()) { _, _ in el() }
        let initial = app.aspectRatio(16, 9).windowOptions(WindowOptions(alwaysOnTop: true))
        #expect(initial.contentAspectRatioValue?.0 == 16)
        #expect(initial.windowOptionsValue.aspectRatio?.1 == 9)
        let direct = app.windowOptions(WindowOptions(aspectRatio: (18, 9)))
        #expect(direct.contentAspectRatioValue?.0 == 18)
        let overridden = AppWindowSpec(app: initial, options: WindowOptions(position: (120, 110)))
            .configuredOptions(WindowOptions(aspectRatio: (3, 2)).macos { $0.shadow(true) })
        #expect(overridden.options.aspectRatio?.0 == 3)
        #expect(overridden.windowApp().contentAspectRatioValue?.1 == 2)
        let shared = SharedWindowSpec<Void>("child", title: "child", size: Vec2(100, 120)) { _, _ in el() }
            .aspectRatio((9, 19.5)).options(WindowOptions(position: (300, 80)))
        #expect(shared.options.aspectRatio?.1 == 19.5)
        let changed = shared.options(WindowOptions(aspectRatio: (1, 1)))
        #expect(changed.aspectRatio?.0 == 1)
        #expect(changed.aspectRatio?.1 == 1)
        for invalid in [Float.infinity, -.infinity, .nan, 0, -1] {
            #expect(initial.aspectRatio(invalid, 9).contentAspectRatioValue == nil)
            #expect(shared.aspectRatio((9, invalid)).aspectRatio == nil)
            #expect(overridden.aspectRatio(16, invalid).options.aspectRatio == nil)
        }
    }

    @Test func x11UsesReducedIntegerHintsAndCapsExtremeComponents() {
        let cases: [(Float, Float, Int32, Int32)] = [
            (1920, 1080, 16, 9), (9, 19.5, 6, 13), (2.39, 1, 239, 100), (1, 1, 1, 1),
            (1e9, 1, 10_000, 1), (1, 1e9, 1, 10_000)
        ]
        for (w, h, x, y) in cases {
            let encoded = X11AspectRatio.encode((w, h))
            #expect(encoded?.0 == x && encoded?.1 == y)
        }
        for invalid in [Float.infinity, -.infinity, .nan, 0, -1] {
            #expect(X11AspectRatio.encode((invalid, 1)) == nil)
            #expect(X11AspectRatio.encode((1, invalid)) == nil)
        }
    }

    #if os(macOS)
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func liveResizeReappliesTheLatestTransactionUntilCleared() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let watch = MacOSAspectRatio(window: window)
        let driver = MacOSWindowFrameDriver()
        driver.aspectRatio = watch
        let runtime = Runtime(state: (), viewport: Vec2(400, 300), pixelScale: 1) { _, _ in el() }
        watch.set((4, 3))
        runtime.update { _, tx in tx.setWindowAspectRatio((16, 9)) }
        driver.syncOptions(window: window, from: runtime) { _ in }
        for name in [NSWindow.willStartLiveResizeNotification, NSWindow.didEndLiveResizeNotification] {
            window.contentResizeIncrements = NSSize(width: 1, height: 1)
            NotificationCenter.default.post(name: name, object: window)
            let size = window.contentAspectRatio
            #expect(size.height > 0 && abs(size.width / size.height - 16.0 / 9.0) < 0.0001)
        }
        runtime.update { _, tx in tx.setWindowAspectRatio(nil) }
        driver.syncOptions(window: window, from: runtime) { _ in }
        window.contentResizeIncrements = NSSize(width: 3, height: 3)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        #expect(window.contentResizeIncrements == NSSize(width: 3, height: 3))
    }
    #endif
}
