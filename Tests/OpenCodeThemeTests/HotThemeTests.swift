import Foundation
import Testing
@testable import Rune
@testable import RuneKit
@testable import OpenCodeTheme

@Suite("Phase 2 Hot Theme & Kit Builders", .serialized)
struct HotThemeTests {
    @Test("Kit.fromJsonTheme and OpenCodeTheme.kit(fromJSON:) build live re-themed Kits from JSON")
    func liveKitFromJsonTheme() throws {
        let json = """
        {
          "dark": {
            "bg": "#101218",
            "fg": "#eef2ff",
            "accent": "#ff4433",
            "v2-background-bg-base": "#101218",
            "v2-background-bg-accent": "#ff4433",
            "v2-text-text-base": "#eef2ff"
          },
          "light": {
            "bg": "#fafafa",
            "fg": "#111115",
            "accent": "#2255ee"
          },
          "numbers": {
            "radius-md": 12
          }
        }
        """
        let theme = try JsonTheme.fromJSON(json, dark: true)
        let kit = Kit.fromJsonTheme(theme, dark: true)
        #expect(kit.radius.md == 12)
        #expect(kit.c.bgBase.r < 0.15)

        let ocKit = try OpenCodeTheme.kit(fromJSON: Data(json.utf8), dark: true)
        #expect(ocKit.c.bgAccent.r > 0.85)
    }
}
