import Testing
@testable import Rune

@Suite("Modifier snapshots at dispatch barriers")
struct QueuedModifierTests {
    private struct Model {
        var field = TextEdit("")
        var keys = [Key]()
        var modifiers = [KeyModifierState]()
        var flags = [Mods]()
        var motions = [Vec2]()
    }

    private func make(field: Bool = false) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(220, 80), onKey: { state, event, tx in
            state.keys.append(event.key)
            state.modifiers.append(tx.keyModifierState())
            state.flags.append(tx.mods)
            return true
        }, view: { _, _ in
            if field {
                return textInput(key: "editor", \Model.field).singleLine().autofocus().size(200, 36)
            }
            return el().key("target").sizeFull().pointerLock { state, motion, tx in
                state.motions.append(motion)
                state.modifiers.append(tx.keyModifierState())
            }
        })
        rt.setKeyPlatform(.linux)
        rt.clipboardRouting.hostAnswersRequests = true
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func bufferedHyperChordDoesNotBecomeTypedTextOnRelease() throws {
        let rt = make(field: true)
        let hyper = KeyModifierState().withHyper(true)
        _ = rt.keyDown(KeyEvent(key: .command("v"), mods: Mods(ctrl: true, cmd: true)), at: 0.01)
        let req = try #require(rt.takePasteRequests().first)
        rt.setKeyModifierState(hyper)
        _ = rt.keyDown(KeyEvent(key: .text("k")), at: 0.02)
        rt.setKeyModifierState(KeyModifierState())
        #expect(rt.keyModifierState() == KeyModifierState())
        #expect(rt.completePaste(req.id, ClipboardContent("hi")))
        _ = rt.frame(at: 0.03)
        #expect(rt.state.field.text == "hi")
        #expect(rt.state.keys == [.text("k")])
        #expect(rt.state.modifiers == [hyper])
        #expect(rt.keyModifierState() == KeyModifierState())
    }

    @Test func eachDelayedKeyRetainsTheModifiersHeldAtItsOwnArrival() throws {
        let rt = make()
        let caps = KeyModifierState().withCapsLock(true)
        let hyper = caps.withHyper(true)
        let meta = caps.withXkbMeta(true)
        let shift = Mods(shift: true)
        let ctrl = Mods(ctrl: true)
        let pending = try #require(rt.queuePasteRequest(nil))
        rt.setKeyModifierState(caps)
        _ = rt.keyDown(KeyEvent(key: .text("a")), at: 0.01)
        _ = rt.physicalInput(.modifiers(shift), at: 0.02)
        rt.setKeyModifierState(hyper)
        _ = rt.keyDown(KeyEvent(key: .text("b"), mods: shift), at: 0.03)
        _ = rt.physicalInput(.modifiers(ctrl), at: 0.04)
        rt.setKeyModifierState(meta)
        _ = rt.keyDown(KeyEvent(key: .text("c"), mods: ctrl), at: 0.05)
        _ = rt.physicalInput(.modifiers(.none), at: 0.06)
        rt.setKeyModifierState(caps)
        #expect(rt.state.keys.isEmpty)
        #expect(rt.completePaste(pending.id, nil))
        _ = rt.frame(at: 0.07)
        #expect(rt.state.keys == [.text("a"), .text("b"), .text("c")])
        #expect(rt.state.modifiers == [caps, hyper, meta])
        #expect(rt.state.flags == [.none, shift, ctrl])
        #expect(rt.inputMachines.currentMods == .none)
        #expect(rt.keyModifierState() == caps)
    }

    @Test func sentKeysKeepTheirOriginatingFlagAcrossAFrame() {
        let rt = make()
        let meta = KeyModifierState().withXkbMeta(true)
        rt.setKeyModifierState(meta)
        rt.update(at: 0.01) { _, tx in tx.sendKey(KeyEvent(key: .text("a"))) }
        rt.setKeyModifierState(KeyModifierState())
        _ = rt.frame(at: 0.02)
        #expect(rt.state.modifiers == [meta])
        #expect(rt.keyModifierState() == KeyModifierState())
    }

    @Test func relativeMotionRetainsEveryStateBoundary() {
        let rt = make()
        rt.pointerDown(at: Vec2(40, 20), at: 0.01)
        rt.pointerUp(at: Vec2(40, 20), at: 0.02)
        _ = rt.frame(at: 0.02)
        let flags = [KeyModifierState(), KeyModifierState().withHyper(true), KeyModifierState()]
        for (index, value) in flags.enumerated() {
            rt.setKeyModifierState(value)
            rt.pointerMotion(dx: Float(index + 1), dy: 1, at: 0.03)
        }
        _ = rt.frame(at: 0.04)
        #expect(rt.state.motions == [Vec2(1, 1), Vec2(2, 1), Vec2(3, 1)])
        #expect(rt.state.modifiers == flags)
    }
}
