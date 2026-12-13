// crates/rune/src/runtime/input/physical_tests.rs and window/host/events/window/keys.rs
import Testing
@testable import Rune
#if os(Linux)
import CRuneLinux
#endif

@Suite("Physical and logical key fallback")
struct KeyFallbackTests {
    private struct State {
        var stages: [String] = []
        var pending: [KeyFallback?] = []
        var physical: [PhysicalInput] = []
        var bases: [Character?] = []
        var consume: String?
        mutating func see(_ stage: String, _ tx: Tx) -> Bool {
            stages.append(stage)
            pending.append(tx.keyFallback())
            bases.append(tx.keyBase())
            return consume == stage
        }
    }

    private let mods = Mods(ctrl: true)
    private var logical: KeyEvent { KeyEvent(key: .command("w"), mods: mods) }
    private func input(_ pressed: Bool = true, repeating: Bool = false) -> PhysicalInput {
        .key(key: .keyW, mods: mods, pressed: pressed, repeat: repeating)
    }

    private func make(_ consume: String? = nil) -> Runtime<State> {
        let rt = Runtime<State>(state: State(consume: consume), viewport: Vec2(140, 100)) { _, _ in
            el().size(120, 80).focusable().autofocus()
                .onPhysicalInput { s, ev, tx in
                    guard case .key = ev else { return false }
                    s.physical.append(ev)
                    return s.see("physical", tx)
                }
                .onKeyPreview { s, _, tx in s.see("preview", tx) }
                .onKey { s, _, tx in s.see("key", tx) }
                .onKeyUp { s, _, tx in s.see("up", tx) }
        }
        rt.onKeyCapture = { s, _, tx in s.see("capture", tx) }
        rt.globalOnKey = { s, _, tx in s.see("app", tx) }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func pendingActionReachesAllHandlersThenExpires() {
        #expect(Tx().keyFallback() == nil)
        let rt = make()
        #expect(rt.physicalKeyInputWithFallback(input(), key: logical, base: "w", fallback: .close, at: 0.1))
        #expect(rt.state.stages == ["physical", "capture", "preview", "key", "app"])
        #expect(rt.state.pending == Array(repeating: KeyFallback.close, count: 5))
        #expect(rt.state.bases == Array(repeating: Character("w"), count: 5))
        #expect(rt.takeUserCloseRequest())
        #expect(!rt.takeUserCloseRequest())
        rt.physicalKeyInputWithFallback(input(false), key: logical, fallback: .close, at: 0.2)
        #expect(rt.state.stages.suffix(2) == ["physical", "up"])
        #expect(rt.state.pending.suffix(2).allSatisfy { $0 == nil })
        rt.physicalKeyInput(input(), key: logical, at: 0.3)
        #expect(rt.state.pending.suffix(5).allSatisfy { $0 == nil })
        #expect(!rt.takeUserCloseRequest())
    }

    @Test func everyStageCanSuppressTheHostAction() {
        for stage in ["physical", "capture", "preview", "key", "app"] {
            let rt = make(stage)
            #expect(rt.physicalKeyInputWithFallback(input(), key: logical, fallback: .close, at: 0.1))
            #expect(rt.state.stages.last == stage)
            #expect(rt.state.pending.allSatisfy { $0 == .close })
            #expect(!rt.takeUserCloseRequest())
        }
        let rt = make("physical")
        var ran = 0
        rt.physicalThen(input(), fallbackKey: logical, unhandled: .menu { ran += 1 })
        rt.physicalThen(input(), fallbackKey: logical, unhandled: .windowMenu)
        rt.physicalThen(input(), fallbackKey: logical, unhandled: .minimize)
        #expect(rt.state.pending == [.menu, .windowMenu, .minimize])
        #expect(ran == 0)
        #expect(rt.takeWindowMenu() == nil)
        #expect(!rt.minimizeStep(.taken))
    }

    @Test func onlyMenuAcceleratorsRepeat() {
        for pending in [KeyFallback.close, .minimize, .windowMenu] {
            let rt = make()
            rt.physicalKeyInputWithFallback(input(), key: logical, fallback: pending, at: 0.1)
            #expect(rt.takeUserCloseRequest() == (pending == .close))
            #expect(rt.minimizeStep(.taken) == (pending == .minimize))
            #expect(rt.takeWindowMenu() == (pending == .windowMenu ? .keyboard : nil))
            rt.physicalKeyInputWithFallback(input(repeating: true), key: logical, fallback: pending, at: 0.2)
            #expect(rt.state.pending.suffix(5).allSatisfy { $0 == nil })
            #expect(!rt.takeUserCloseRequest())
            #expect(!rt.minimizeStep(.taken))
            #expect(rt.takeWindowMenu() == nil)
        }
        let rt = make()
        var ran = 0
        for (index, ev) in [input(), input(repeating: true), input(false)].enumerated() {
            rt.physicalThen(ev, fallbackKey: logical, unhandled: .menu { ran += 1 }, at: Double(index) / 10)
        }
        #expect(ran == 2)
        #expect(rt.state.pending.prefix(10).allSatisfy { $0 == .menu })
        #expect(rt.state.pending.suffix(2).allSatisfy { $0 == nil })
        #expect(rt.state.physical == [input(), input(repeating: true), input(false)])
    }

    @Test func scriptPairsOnlyMissingPressText() {
        let consumed = Mods(shift: true)
        func press(_ text: String?, _ down: Bool = true) -> PhysicalInput {
            .key(key: .keyA, mods: consumed, pressed: down, repeat: false, text: text, consumedMods: consumed)
        }
        let text = KeyEvent(key: .text("a"))
        #expect(press(nil).pairingText(from: text) == press("a"))
        #expect(press("å").pairingText(from: text) == press("å"))
        #expect(press(nil, false).pairingText(from: text) == press(nil, false))
        #expect(press(nil).pairingText(from: logical) == press(nil))
        #expect(press(nil).pairingText(from: nil) == press(nil))
        let rt = make("physical")
        rt.physicalKeyInput(physical: .keyA, key: .text("a"), at: 0.1)
        rt.physicalKeyInput(physical: .keyA, key: .text("a"), pressed: false, at: 0.2)
        #expect(rt.state.physical == [
            .key(key: .keyA, mods: .none, pressed: true, repeat: false, text: "a"),
            .key(key: .keyA, mods: .none, pressed: false, repeat: false)
        ])
        #expect(rt.state.stages == ["physical", "physical"])
    }

    @Test func nativeWindowChordsRequireThePlatformAndCapabilities() {
        let alt = Mods(alt: true)
        func pending(_ key: Key, _ platform: KeyPlatform, _ mods: Mods, enabled: Bool = true) -> KeyFallback? {
            .resolve(KeyEvent(key: key, mods: mods), on: platform, closable: enabled, hasWindowMenu: enabled)
        }
        #expect(pending(.f(4), .windows, alt) == .close)
        #expect(pending(.f(4), .linux, alt) == nil)
        #expect(pending(.f(4), .windows, alt, enabled: false) == nil)
        for platform in [KeyPlatform.mac, .windows, .linux] {
            #expect(pending(.space, platform, alt) == (platform == .mac ? nil : .windowMenu))
            #expect(pending(.text(" "), platform, alt) == (platform == .mac ? nil : .windowMenu))
            #expect(pending(.space, platform, alt, enabled: false) == nil)
            for extra in [Mods(shift: true, alt: true), Mods(ctrl: true, alt: true),
                          Mods(alt: true, cmd: true), Mods(alt: true, logo: true)] {
                #expect(pending(.space, platform, extra) == nil)
                #expect(pending(.f(4), platform, extra) == nil)
            }
        }
    }

    @Test @MainActor func win32WindowFallbackOffersInitialPressOnly() {
        let rt = make("physical")
        let keyboard = Win32Keyboard()
        let alt = Mods(alt: true)
        func send(_ vk: UInt32, _ scan: UInt32, repeat repeating: Bool = false, allowed: Bool = true) {
            _ = keyboard.key(vk: vk, scan: scan, down: true, repeated: repeating, mods: alt, altGr: false,
                             closable: allowed, hasWindowMenu: allowed, to: rt, at: 0.1)
        }
        send(0x73, 0x3e)
        send(0x73, 0x3e, repeat: true)
        send(0x73, 0x3e, allowed: false)
        send(0x20, 0x39)
        send(0x20, 0x39, allowed: false)
        #expect(rt.state.pending == [.close, nil, nil, .windowMenu, nil])
        #expect(!rt.takeUserCloseRequest())
    }

    #if os(Linux)
    @Test func sdlOffersKeysFirstAndWindowMenuToPhysicalHandlers() {
        let rt = make("physical")
        var event = RuneLinuxEvent()
        event.kind = RuneLinuxKey
        event.code = 32
        event.scan = 44
        event.active = true
        func send(_ accelerator: Bool) {
            _ = LinuxDesktopKey.dispatch(event, logical: .space, mods: Mods(alt: true), hasAccelerator: accelerator,
                                         hasWindowMenu: true, runtime: rt, at: 0.1)
        }
        send(false)
        event.repeated = true
        send(false)
        send(true)
        event.repeated = false
        event.active = false
        send(false)
        #expect(rt.state.pending == [.windowMenu, nil, .menu, nil])
    }
    #endif
}
