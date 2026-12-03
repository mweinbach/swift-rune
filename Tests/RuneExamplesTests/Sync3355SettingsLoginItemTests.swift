import Foundation
import Testing
@testable import Rune
@testable import RuneSettings

/// Ports `examples/settings` `launch_at_login_toggle_updates_state_and_shows_approval_hint`
/// (upstream 0a3441c31). Needs the login-item API from the S3 services branch.
@Suite("Sync3355 Settings launch at login")
struct Sync3355SettingsLoginItemTests {
    @Test("launch-at-login toggle updates state and shows the approval hint")
    func launchAtLoginToggle() throws {
        let rt = Runtime(
            state: SettingsState(),
            viewport: Vec2(620, 640),
            pixelScale: 1.0,
            systemDark: true,
            view: settingsView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.state.launchAtLogin)
        let p = try #require(rt.find("login"))
        rt.pointerDown(at: p, at: 0.01)
        rt.pointerUp(at: p, at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(!rt.state.launchAtLogin)

        rt.update(at: 0.03) { s, _ in s.loginItemStatus = .requiresApproval }
        _ = rt.frame(at: 0.04)
        let row = rt.elements().first { $0.key == "login" && $0.role == .switchControl }
        #expect(row?.label == "Launch at login (needs approval in System Settings)")
    }
}
