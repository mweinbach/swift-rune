import Foundation
import Testing
@testable import Rune

@Suite struct ScriptModifierModesTests {
    @Test func primaryShortcutIsDistinctFromPhysicalControl() throws {
        let json = #"""
        [
          {"type":"key", "name":"s", "cmd":true},
          {"type":"key-up", "name":"s", "cmd":true},
          {"type":"key", "name":"s", "ctrl":true}
        ]
        """#
        let steps = try HeadlessRunner.parseScript(jsonData: Data(json.utf8))
        try #require(steps.count == 3)
        guard case .keyDown(let primary) = steps[0].action,
              case .keyUp(let released) = steps[1].action,
              case .keyDown(let control) = steps[2].action else {
            Issue.record("Expected matching key-down, key-up and physical Control press")
            return
        }
        #expect(primary.mods == released.mods)
        #expect(primary.mods.cmd && primary.key == .command("s"))
        #if os(macOS) || os(iOS)
        #expect(primary.mods.logo && !primary.mods.ctrl)
        #else
        #expect(!primary.mods.logo && primary.mods.ctrl)
        #endif
        #expect(control.mods.ctrl && !control.mods.cmd && !control.mods.logo)
    }
}
