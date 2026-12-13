// crates/rune/src/window/keys_tests.rs and input/window_event_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Native key text, modifiers and window geometry")
struct WindowEventMappingTests {
    @Test func consumedModifiers() {
        func used(_ windows: Bool, _ mods: Mods, _ output: String?, _ base: String?) -> Mods {
            RawKeyEvent.consumedModifiers(windows: windows, mods: mods, text: output, unmodified: base)
        }
        let shift = Mods(shift: true)
        let alt = Mods(alt: true)
        let altGr = Mods(ctrl: true, alt: true, cmd: true)
        let shiftedAltGr = Mods(shift: true, ctrl: true, alt: true, cmd: true)
        for windows in [true, false] {
            #expect(used(windows, shift, "A", "a") == shift)
            #expect(used(windows, Mods(shift: true, ctrl: true), "A", "a") == .none)
            #expect(used(windows, alt, "∂", "d") == alt)
            #expect(used(windows, alt, "f", "f") == .none)
            #expect(used(windows, alt, "[", nil) == alt)
            #expect(used(windows, Mods(shift: true, alt: true, logo: true), "Å", "a") == Mods(shift: true, alt: true))
            #expect(used(windows, shiftedAltGr, nil, "a") == .none)
            #expect(used(windows, alt, "\r", nil) == .none)
            #expect(used(windows, shift, "\t", nil) == .none)
            #expect(used(windows, shiftedAltGr, "\u{8}", nil) == .none)
        }
        #expect(used(true, altGr, "@", "q") == altGr)
        #expect(used(true, shiftedAltGr, "Ω", "ω") == shiftedAltGr)
        #expect(used(false, shiftedAltGr, "Ω", "ω") == alt)
    }

    @Test @MainActor func win32ScanAndLayoutAreIndependent() {
        let a = WindowsWindowEvent.rawKey(vk: 0x41, scan: 0x1e, layout: 65, shortcut: 65,
                                         pressed: true, isRepeat: true, mods: Mods(shift: true), altGr: false)
        #expect(a.logicalKey == .character("A"))
        #expect(a.keyWithoutModifiers == .character("a"))
        #expect(a.physicalInput == .key(key: .keyA, mods: Mods(shift: true), pressed: true, repeat: true,
                                         text: "A", consumedMods: Mods(shift: true)))
        let ctrl = WindowsWindowEvent.rawKey(vk: 0xA3, scan: 0x11d, layout: 0, shortcut: 0,
                                             pressed: false, isRepeat: false, mods: .none, altGr: false)
        #expect(ctrl.location == .right && ctrl.physicalKey == .code(.controlRight))
        #expect(ctrl.logicalKey == .named("Control") && ctrl.text == nil)
        let dead = WindowsWindowEvent.rawKey(vk: 0xDE, scan: 0x28, layout: 0x8000_00B4, shortcut: 0,
                                             pressed: true, isRepeat: false, mods: .none, altGr: false)
        #expect(dead.logicalKey == .dead("´") && dead.text == nil)
        let altGr = Mods(ctrl: true, alt: true, cmd: true)
        let at = WindowsWindowEvent.rawKey(vk: 0x51, scan: 0x10, layout: 81, shortcut: 64,
                                           pressed: true, isRepeat: false, mods: altGr, altGr: true)
        #expect(at.physicalKey == .code(.keyQ) && at.baseCharacter == "q")
        #expect(at.text == "@" && at.consumedMods == altGr)
        let right = WindowsWindowEvent.rawKey(vk: 0xA5, scan: 0x138, layout: 0, shortcut: 0,
                                              pressed: true, isRepeat: false, mods: altGr, altGr: true)
        #expect(right.logicalKey == .named("AltGraph") && right.location == .right)
        let chord = WindowsWindowEvent.rawKey(vk: 0x43, scan: 0x2e, layout: 67, shortcut: 99,
                                              pressed: true, isRepeat: false, mods: Mods(ctrl: true, cmd: true), altGr: false)
        #expect(chord.text == "c" && chord.consumedMods == .none)
    }

    @Test func appKitLayoutAndIME() {
        let alt = Mods(alt: true)
        let option = MacWindowEvent.rawKey(code: 2, key: .text("∂"), characters: "∂", unmodified: "d",
                                           pressed: true, isRepeat: false, mods: alt)
        #expect(option.physicalKey == .code(.keyD) && option.logicalKey == .character("∂"))
        #expect(option.baseCharacter == "d" && option.text == "∂" && option.consumedMods == alt)
        let space = MacWindowEvent.rawKey(code: 49, key: .space, characters: "\u{a0}", unmodified: " ",
                                          pressed: true, isRepeat: false, mods: alt)
        #expect(space.logicalKey == .named("Space") && space.text == "\u{a0}" && space.consumedMods == alt)
        let dead = MacWindowEvent.rawKey(code: 14, key: nil, characters: "", unmodified: "e",
                                         pressed: true, isRepeat: false, mods: alt)
        #expect(dead.logicalKey == .dead(nil) && dead.text == nil && dead.consumedMods == .none)
        let enter = MacWindowEvent.rawKey(code: 76, key: .enter, characters: "\r", unmodified: "\r",
                                          pressed: false, isRepeat: false, mods: .none)
        #expect(enter.location == .numpad && enter.physicalKey == .code(.numpadEnter))
        #expect(enter.logicalKey == .named("Enter") && enter.text == nil)
        let unknown = MacWindowEvent.rawKey(code: 0xABCD, key: nil, characters: nil, unmodified: nil,
                                            pressed: true, isRepeat: false, mods: .none)
        #expect(unknown.physicalKey == .unidentified(.macOS(0xABCD)))
        #expect(unknown.physicalInput == nil)
        #expect(MacWindowEvent.ime(.preedit("あ", cursorUTF8: 3..<3, clauses: []))
                == .ime(.preedit(ImePreedit(text: "あ", cursorUTF8: 3..<3))))
        #expect(MacWindowEvent.ime(.select(0..<3)) == .ime(.select(0..<3)))
    }

    @Test func resizePreservesTheOppositeEdge() {
        let frame = CGRect(x: 30, y: 40, width: 500, height: 300)
        func resize(_ edge: ResizeEdge) -> CGRect {
            MacWindowEvent.resize(frame, edge: edge, delta: CGPoint(x: 125, y: 220),
                                  minSize: CGSize(width: 400, height: 250), maxSize: CGSize(width: 550, height: 400))
        }
        #expect(resize(.northEast) == CGRect(x: 30, y: 40, width: 550, height: 400))
        #expect(resize(.southWest) == CGRect(x: 130, y: 90, width: 400, height: 250))
        #expect(resize(.west) == CGRect(x: 130, y: 40, width: 400, height: 300))
        #expect(resize(.south) == CGRect(x: 30, y: 90, width: 500, height: 250))
        let directions: [ResizeEdge] = [.west, .east, .north, .northWest, .northEast, .south, .southWest, .southEast]
        #expect(directions.map(\.win32ResizeHit) == Array(Int32(10)...17))
        #if os(Linux)
        #expect(directions.map(\.linuxMoveResizeDirection) == [7, 3, 1, 0, 2, 5, 6, 4])
        #endif
    }

    @Test func observedWindowFrameChangesOnly() {
        let rt = Runtime(state: [WindowEvent](), viewport: Vec2(300, 200)) { _, _ in el() }
        rt.onWindowEvent = { log, event, _ in log.append(event); return false }
        let watch = WindowPlacementDelivery()
        var saved = WindowPlacement(position: (1, 2), contentSize: (300, 200), scale: 1)
        func read() {
            watch.report(runtime: rt, onPlacement: nil, onGeometry: nil, observeNativeEvents: true) { saved }
        }
        read()
        read()
        #expect(rt.state.isEmpty)
        saved.scale = 2
        saved.position = (-1200, 500)
        saved.contentSize = (600, 400)
        read()
        read()
        #expect(rt.state == [.scaleFactorChanged(scaleFactor: 2), .moved(x: -1200, y: 500),
                             .resized(width: 600, height: 400)])
    }
}
