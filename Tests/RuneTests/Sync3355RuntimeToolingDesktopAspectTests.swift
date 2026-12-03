import Foundation
import Testing
@testable import Rune

/// Upstream 2a85fdc73 virtual_desktop/tests.rs
/// `virtual_desktop_resize_window_preserves_same_turn_aspect_ratio_inside_display`.
@Suite("Sync3355 runtime tooling: virtual desktop aspect clamp")
struct Sync3355RuntimeToolingDesktopAspectTests {
    @Test("virtual desktop resize_window preserves same-turn aspect ratio inside display")
    func resizeWindowPreservesSameTurnAspectRatioInsideDisplay() throws {
        let desktop = try VirtualDesktop.fromScript(jsonData: nil, scale: 1.0)
        let display = desktop.primaryDisplay.frame.map(Float.init)
        let app = App(title: "device", size: Vec2(360, 780), minSize: Vec2(200, 200), state: 0) { _, _ in el() }
        let win = DesktopWindow(key: "device", app: app, scale: 1.0)
        win.start(desktop: desktop)
        win.advance(dt: 0)
        win.runtime.update { _, tx in
            tx.setWindowAspectRatio((9.0, 19.5))
            tx.resizeWindowInstant((900.0, 1950.0))
        }
        win.advance(dt: 1.0 / 60.0)
        win.advance(dt: 1.0 / 60.0)
        let frame = win.frame
        #expect(frame[3] == display[3])
        let expectedW = Float((Double(display[3]) * 9.0 / 19.5).rounded())
        #expect(abs(frame[2] - expectedW) <= 1.0, "expected width ~\(expectedW), got \(frame)")
        #expect(abs(frame[2] / frame[3] - 9.0 / 19.5) < 2e-3)
    }
}
