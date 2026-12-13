import Testing
@testable import Rune

@Suite("Layout-aware shortcuts for multi-scalar keys")
struct MultiScalarChordTests {
    @Test func nonLatinTextUsesLayoutThenPhysicalKey() throws {
        for platform: KeyPlatform in [.mac, .windows, .linux] {
            let chord = try Chord.parse("shift+t", platform: platform)
            for text in ["क्ष", "لا", "نْ", "가", "тт"] {
                let event = KeyEvent(key: .text(text), mods: .init(shift: true))
                func hit(_ base: Character?, _ physical: PhysicalKeyCode?) -> Bool {
                    chord.matches(event, base: base, physical: physical, keyModifierState: .init(), on: platform)
                }
                #expect(hit(nil, .keyT))
                #expect(hit("т", .keyT))
                #expect(hit("T", .keyA))
                #expect(!hit("a", .keyT))
                #expect(!hit(nil, .keyA))
                #expect(!hit(nil, nil))
            }
            for text in ["", "a", "tt", "a\u{0301}", "\u{0301}a", "éa", "aé", "لا "] {
                let event = KeyEvent(key: .text(text), mods: .init(shift: true))
                let bases: [Character?] = text == "a" ? [nil] : [nil, "t", "т"]
                for base in bases {
                    #expect(!chord.matches(event, base: base, physical: .keyT, keyModifierState: .init(), on: platform))
                }
            }
        }
    }

    @Test func exactModifierAndMetaChecks() throws {
        let packet = KeyEvent(key: .text("क्ष"), mods: .init(shift: true))
        func hit(_ name: String, _ modifier: KeyModifierState = .init()) throws -> Bool {
            try Chord.parse(name).matches(packet, physical: .keyT, keyModifierState: modifier, on: .linux)
        }
        #expect(try hit("shift+t"))
        #expect(try !hit("t"))
        #expect(try !hit("ctrl+shift+t"))
        #expect(try hit("shift+hyper+t", .init().withHyper(true)))
        #expect(try !hit("shift+t", .init().withHyper(true)))
        #expect(try !hit("shift+t", .init().withXkbMeta(true)))

        for platform: KeyPlatform in [.mac, .windows, .linux] {
            let chord = try Chord.parse("mod+t", platform: platform)
            for command in [true, false] {
                let mods = Mods(ctrl: !command, cmd: platform == .mac ? command : !command, logo: command)
                let event = KeyEvent(key: .text("क्ष"), mods: mods)
                let hit = chord.matches(event, physical: .keyT, keyModifierState: .init(), on: platform)
                #expect(hit == (command == (platform == .mac)))
            }
        }
    }

    @Test func dispatchPassesPhysicalContextOnlyForTheCurrentKey() throws {
        let chord = try Chord.parse("shift+t")
        let binding = Keybind<Void>.new("shift+t")
        let runtime = Runtime(state: [Bool](), viewport: Vec2(40, 40), onKey: { state, event, tx in
            state.append(chord.matchesTx(event, tx, on: .linux))
            state.append(binding.matchesTx(event, tx, on: .linux))
            return true
        }) { _, _ in el().size(40, 40) }
        _ = runtime.frame(at: 0)
        let packet = KeyEvent(key: .text("क्ष"), mods: .init(shift: true))
        _ = runtime.keyWith(packet, physical: .keyT)
        _ = runtime.keyWith(packet, physical: nil)
        _ = runtime.frame(at: 0.02)
        #expect(runtime.state == [true, true, false, false])
    }
}
