import Testing
@testable import Rune

@Suite("KeyboardEvent.code positions")
struct PhysicalKeyCodeParityTests {
    @Test func allPhysicalCodesRoundTripUniquely() throws {
        var names = Set<String>()
        for code in PhysicalKeyCode.allCases {
            if code == .meta {
                #expect(domCode(code) == nil)
                continue
            }
            let name = try #require(domCode(code))
            #expect(names.insert(name).inserted)
            #expect(physicalKeyFromDom(name) == code)
            #expect(PhysicalKeyCode(domCode: name) == code)
            #expect(WebKeyMap.physical(name) == code)
        }
        #expect(names.count == 193)
        #expect(domCode(.superLeft) == "MetaLeft")
        #expect(PhysicalKeyCode.superRight.domCode == "MetaRight")
        #expect(domCode(.f35) == "F35")
        #expect(domCode(.intlYen) == "IntlYen")
        #expect(domCode(.numpadMemoryStore) == "NumpadMemoryStore")
        #expect(domCode(.browserBack) == "BrowserBack")
        #expect(domCode(.mediaPlayPause) == "MediaPlayPause")
        for unknown in ["", "Meta", "SuperLeft", "OSRight", "keyA", "Keya", "numpad0", "F0", "F36", "F+1", "F01"] {
            #expect(physicalKeyFromDom(unknown) == nil)
        }
        #expect(WebKeyMap.physical("OSLeft") == .superLeft)
        #expect(WebKeyMap.physical("OSRight") == .superRight)
    }

    @Test func logicalKeysStayIndependentOfSwitchPositions() throws {
        #expect(physicalKeyFromDom("F35") == .f35)
        #expect(keyFromDom("F35") == nil)
        #expect(physicalKeyFromDom("KeyA") == .keyA)
        #expect(keyFromDom("KeyA") == nil)
        #expect(keyFromDom("a") == .text("a"))
        #expect(keyFromDom("é") == .text("é"))
        #expect(keyFromDom("🌌") == .text("🌌"))
        #expect(keyFromDom("e\u{301}") == nil)
        #expect(keyFromDom("🧑‍💻") == nil)
        #expect(keyFromDom("MediaNext") == nil)
        #expect(keyFromDom("MediaTrackNext") == .media(.next))
        #expect(domKey(.media(.pause)) == "MediaPause")
        for row in DomKeyNames.named {
            #expect(domKey(row.key) == row.dom)
            #expect(keyFromDom(row.dom) == row.key)
        }
        for name in ["BrowserBack", "BrowserForward"] {
            let key = try #require(keyFromDom(name))
            let chord = try Chord.parse(name)
            #expect(chord.canonicalString == name.lowercased())
            #expect(chord.key == key)
            #expect(WebKeyMap.translate(code: name) == key)
            #expect(PhysicalKeyCode.from(key) == physicalKeyFromDom(name))
        }
    }

    @Test @MainActor func desktopMediaAndNavigationPositionsMatchW3C() {
        let table: [(Int32, UInt32, PhysicalKeyCode)] = [
            (100, 0x56, .intlBackslash), (135, 0x73, .intlRo), (137, 0x7d, .intlYen),
            (115, 0x76, .f24), (258, 0x119, .mediaTrackNext), (259, 0x110, .mediaTrackPrevious),
            (260, 0x124, .mediaStop), (261, 0x122, .mediaPlayPause), (262, 0x120, .audioVolumeMute),
            (270, 0x16a, .browserBack), (271, 0x169, .browserForward), (274, 0x166, .browserFavorites)
        ]
        for (sdl, win, position) in table {
            #expect(LinuxDesktopKey.physical(sdl) == position)
            #expect(Win32Keyboard.physicalKey(scan: win) == position)
        }
        #expect(Win32KeyMap.translate(virtualKey: 0xa6) == .browserBack)
        #expect(Win32KeyMap.translate(virtualKey: 0xa7) == .browserForward)
        #expect(LinuxDesktopKey.logical(0x4000010e, mods: .none) == .browserBack)
        #expect(LinuxDesktopKey.logical(0x4000010f, mods: .none) == .browserForward)
        #expect(LinuxKeyMap.namedKeysym(0x1008ff26) == .browserBack)
        #expect(LinuxKeyMap.namedKeysym(0x1008ff27) == .browserForward)
    }
}
