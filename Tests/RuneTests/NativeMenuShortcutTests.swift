import Testing
@testable import Rune

@Suite("Physical menu shortcuts")
struct NativeMenuShortcutTests {
    @Test func menuDisplayAndChordShareTheSameShortcut() throws {
        for platform: KeyPlatform in [.linux, .windows, .mac] {
            let save = try Shortcut.parseOn("mod+shift+s", platform: platform)
            let chord = try #require(save.toChord(on: platform))
            #expect(chord.chordKey == .char("s"))
            #expect(save.menuDisplay(on: platform) == save.menuKeycaps(on: platform).joined(separator: platform == .mac ? "" : "+"))
            let mods = Mods(shift: true, ctrl: platform != .mac, cmd: true, logo: platform == .mac)
            #expect(chord.matches(KeyEvent(key: .command("s"), mods: mods), on: platform))
            let item = NativeMenuItem<Int>(title: "Save") { state, _ in state += 1 }.keyEquivalent(save)
            #expect(item.keyEquivalentShortcut == save)
        }
        #expect(Shortcut(mods: 0, keyName: "unknown key").toChord() == nil)
    }

    @Test func everySupportedPhysicalKeyConvertsToAChord() throws {
        var count = 0
        for key in PhysicalKeyCode.allCases {
            guard let shortcut = try? Shortcut.fromPhysicalKey(key, mods: .init(ctrl: true), platform: .linux) else { continue }
            let chord = try #require(shortcut.toChord(on: .linux))
            #expect(chord.mods(on: .linux).contains(.primary))
            #expect(!shortcut.menuDisplay(on: .linux).isEmpty)
            #expect(shortcut.physicalKey == key)
            count += 1
        }
        #expect(count > 80)
    }
}
