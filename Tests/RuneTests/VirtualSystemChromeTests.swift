import Testing
@testable import Rune

@Suite("Virtual desktop system chrome")
struct VirtualSystemChromeTests {
    @Test func wakeAndFrameChangesReachTheHandleAndClearThePendingEdge() {
        let dark = SystemChrome().statusBarStyle(.dark).orientations(.portrait)
        let full = SystemChrome().statusBarHidden(true).orientations(.landscape)
        let app = App<Void>(title: "reader", size: Vec2(240, 360), state: ()) { _, _ in el().sizeFull() }
        let handle = WindowHandle(key: "reader")
        let window = DesktopWindow(app: app, scale: 1)
        window.hostHandle = handle
        window.runtime.attachSystemChromeHandle(handle)
        let desktop = VirtualDesktop.single(scale: 1)
        window.start(desktop: desktop)
        window.advance(dt: 0)

        handle.setSystemChrome(dark)
        _ = window.drain(desktop: desktop, t: 0)
        #expect(window.runtime.systemChrome() == dark)
        #expect(window.runtime.takeSystemChromeChange() == nil)
        window.runtime.update { _, tx in tx.setSystemChrome(full) }
        #expect(handle.systemChrome() == full)
        window.advance(dt: 0.01)
        #expect(window.runtime.takeSystemChromeChange() == nil)
        #expect(handle.systemChrome() == full)
    }
}
