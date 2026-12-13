#if os(Linux) && canImport(CRuneLinux)
import Testing
import CRuneLinux
@testable import Rune

@Suite("Layer-shell keyboard and input method")
struct LinuxOverlayInputTests {
    @Test
    func touchPressureAndGdkTabletAxesStayDeviceSpecific() {
        var touch = RuneLinuxEvent()
        touch.fingerID = -2
        touch.touchPressure = 1.2
        #expect(LinuxDesktopKey.touchSample(touch) == .touch(UInt64.max - 1, .init(pressure: 1)))
        touch.nativeTouch = true
        #expect(LinuxDesktopKey.touchSample(touch) == .touch(UInt64.max - 1))
        var e = RuneOverlayEvent()
        e.contact = 1
        e.pointer_id = 7
        #expect(LinuxOverlayInput.sample(e) == .touch(7))
        e.has_pressure = 1
        #expect(LinuxOverlayInput.sample(e) == .touch(7, .init(pressure: 0)))
        e.pressure = 0.4
        e.contact = 3
        e.tilt_x = -0.5
        e.tilt_y = 2
        e.twist = -15
        e.has_slider = 1
        e.slider = -0.7
        e.barrel = 1
        #expect(LinuxOverlayInput.sample(e) == .pen(7, .init(
            pressure: 0.4, tiltX: -45, tiltY: 90, twist: 345,
            tangentialPressure: -0.7, eraser: true, barrel: true)))
        e.contact = 0
        #expect(LinuxOverlayInput.sample(e) == .mouse)
    }

    private func key(scan: Int32, base: Int32, symbol: Int32, unicode: UInt32,
                     repeated: Bool = false) -> RuneOverlayEvent {
        var event = RuneOverlayEvent()
        event.kind = RuneOverlayKey
        event.active = 1
        event.scan = scan
        event.code = symbol
        event.keycode = base
        event.unicode = unicode
        event.repeated = repeated ? 1 : 0
        return event
    }

    private func text<S>(_ value: String, cursor: Int32? = nil, runtime: Runtime<S>, at now: Double) -> Bool {
        value.withCString {
            var event = RuneOverlayEvent()
            event.kind = cursor != nil ? RuneOverlayPreedit : RuneOverlayText
            event.start = cursor ?? 0
            event.text = $0
            return LinuxOverlayInput.text(event, mods: .none, runtime: runtime, at: now)
        }
    }

    @Test @MainActor
    func independentScancodeRepeatAndLogicalKey() {
        struct State {
            var physical: [PhysicalKeyCode] = []
            var repeated: [Bool] = []
            var logical: [Key] = []
        }
        let rt = Runtime(state: State(), viewport: Vec2(200, 100)) { _, _ in
            el().key("keys").sizeFull().focusable().autofocus().onPhysicalInput { state, event, _ in
                guard case .key(let code, _, true, let repeated, _, _) = event else { return false }
                state.physical.append(code)
                state.repeated.append(repeated)
                return code == .keyQ
            }.onKey { state, event, _ in
                state.logical.append(event.key)
                return true
            }
        }
        _ = rt.frame(at: 0)
        // An AZERTY Q-position accelerator consumes the key before GTK can
        // commit the layout's character.
        let first = key(scan: 20, base: 97, symbol: 97, unicode: 97)
        let repeatKey = key(scan: 20, base: 97, symbol: 97, unicode: 97, repeated: true)
        #expect(LinuxOverlayInput.key(first, mods: .none, runtime: rt, at: 0.01))
        #expect(LinuxOverlayInput.key(repeatKey, mods: .none, runtime: rt, at: 0.02))
        #expect(rt.state.physical == [.keyQ, .keyQ])
        #expect(rt.state.repeated == [false, true])
        #expect(rt.state.logical.isEmpty)
        let keyA = key(scan: 4, base: 113, symbol: 113, unicode: 113)
        #expect(!LinuxOverlayInput.key(keyA, mods: .none, runtime: rt, at: 0.03))
        #expect(text("q", runtime: rt, at: 0.031))
        #expect(rt.state.logical == [.text("q")])
        let media = key(scan: 261, base: 0x40000105, symbol: 0x1008ff14, unicode: 0)
        #expect(!LinuxOverlayInput.key(media, mods: .none, runtime: rt, at: 0.04))
        rt.setMediaKeys(true)
        #expect(LinuxOverlayInput.key(media, mods: .none, runtime: rt, at: 0.05))
        #expect(rt.state.logical == [.text("q"), .media(.play)])
    }

    @Test @MainActor
    func preeditUsesUTF8AndOnlyOrdinaryFieldsExposeComposition() throws {
        struct State {
            var field = TextEdit()
            var secret = TextEdit()
        }
        let rt = Runtime(state: State(), viewport: Vec2(260, 160)) { _, _ in
            El<State>(direction: .column)
                .child(textInput(key: "field", \State.field).w(240).h(52))
                .child(textInput(key: "secret", \State.secret).w(240).h(52).secure())
        }
        _ = rt.frame(at: 0)
        let field = try #require(rt.find("field"))
        rt.pointerDown(at: field, button: .primary, mods: .none, at: 0.01)
        rt.pointerUp(at: field, button: .primary, mods: .none, at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(text("é界😄", cursor: 2, runtime: rt, at: 0.04))
        #expect(rt.state.field.preedit?.cursor == 5..<5)
        #expect(text("世界", runtime: rt, at: 0.05))
        #expect(rt.state.field.text == "世界")
        #expect(rt.state.field.preedit == nil)
        let secret = try #require(rt.find("secret"))
        rt.pointerDown(at: secret, button: .primary, mods: .none, at: 0.06)
        rt.pointerUp(at: secret, button: .primary, mods: .none, at: 0.07)
        _ = rt.frame(at: 0.08)
        #expect(rt.hasSecureFocus)
        #expect(!text("private", cursor: 2, runtime: rt, at: 0.09))
        #expect(rt.state.secret.preedit == nil)
        #expect(text("k", runtime: rt, at: 0.10))
        #expect(rt.state.secret.text == "k")
    }
}
#endif
