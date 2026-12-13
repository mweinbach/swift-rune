import Testing
@testable import Rune

@MainActor
@Suite("macOS Control click routing")
struct ControlClickTests {
    private struct Model {
        var primary: [Bool] = []
        var secondary = 0
        var buttons: [PointerButton] = []
        var drags: [Drag] = []
        var optIn = true
        var inert = false
        var trap = false
    }

    private func runtime() -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(300, 160), pixelScale: 1) { state, _ in
            let pad: El<Model> = memo("cached", deps: 1) {
                col().key("area").size(240, 160)
                    .child(el().key("canvas").size(240, 160)
                        .onPressTx { model, tx in model.primary.append(tx.mods.ctrl) }
                        .onSecondaryPress { model, _, _ in model.secondary += 1 }
                        .onDrag { model, drag, _ in model.drags.append(drag) })
            }
            var root: El<Model> = col().key("root").sizeFull()
                .onAnyPress { model, button, _, _ in model.buttons.append(button) }
                .child(pad.controlClickPresses(state.optIn).inert(state.inert))
                .child(el().key("front").absolute(x: 160, y: 20).size(130, 60)
                    .onPressTx { model, tx in model.primary.append(tx.mods.ctrl) }
                    .onSecondaryPress { model, _, _ in model.secondary += 1 })
            if state.trap {
                root = root.child(el().key("dialog").modalTrap().absolute(x: 40, y: 80).size(100, 50))
            }
            return root
        }
    }

    @Test func inheritedPreferenceDoesNotLeakPastAnOverlappingSibling() {
        let rt = runtime()
        _ = rt.frame(at: 0)
        let p = Vec2(90, 15), q = Vec2(180, 40), ctrl = Mods(ctrl: true)
        #expect(rt.controlClickPresses(at: p))
        #expect(!rt.controlClickPresses(at: q))
        rt.hostPointerDown(at: p, button: .primary, mods: ctrl, controlClickIsSecondary: true, at: 0.01)
        #expect(rt.secondaryClaim() == "app")
        rt.hostPointerUp(at: p, button: .primary, mods: ctrl, at: 0.02)
        #expect(rt.state.primary == [true])
        #expect(rt.state.secondary == 0)
        rt.hostPointerDown(at: q, button: .primary, mods: ctrl, controlClickIsSecondary: true, at: 0.1)
        #expect(rt.state.secondary == 0)
        rt.hostPointerUp(at: q, button: .primary, mods: .none, at: 0.12)
        #expect(rt.state.secondary == 1)
        rt.hostPointerDown(at: q, button: .primary, mods: ctrl, controlClickIsSecondary: false, at: 0.2)
        rt.hostPointerUp(at: q, button: .primary, mods: ctrl, at: 0.22)
        #expect(rt.state.primary == [true, true])
        #expect(rt.state.buttons == [.primary, .secondary, .primary])
        #expect(rt.secondaryClaim().isEmpty)
    }

    @Test func dragKeepsItsOriginalButtonAfterModifierAndTargetChanges() {
        let rt = runtime()
        _ = rt.frame(at: 0)
        rt.hostPointerDown(at: Vec2(40, 40), button: .primary, mods: Mods(ctrl: true),
                           controlClickIsSecondary: true, at: 0.01)
        rt.pointerMove(to: Vec2(200, 40), mods: .none, at: 0.05)
        rt.hostPointerUp(at: Vec2(200, 40), button: .primary, mods: .none, at: 0.08)
        #expect(rt.state.drags.first?.phase == .down)
        #expect(rt.state.drags.last?.phase == .up)
        #expect(rt.state.drags.contains { $0.phase == .move })
        #expect(rt.state.drags.allSatisfy { $0.pressMods().ctrl })
        #expect(rt.state.drags.last?.mods.ctrl == false)
        #expect(rt.state.secondary == 0)
        #expect(rt.state.buttons == [.primary])
    }

    @Test func modalInertAndMemoPolicyChangesAreRespected() {
        let rt = runtime(), p = Vec2(40, 40)
        _ = rt.frame(at: 0)
        #expect(rt.controlClickPresses(at: p))
        rt.update { model, _ in model.trap = true }
        _ = rt.frame(at: 0.1)
        #expect(!rt.controlClickPresses(at: Vec2(70, 100)))
        #expect(!rt.controlClickPresses(at: p))
        rt.update { model, _ in model.trap = false; model.inert = true }
        _ = rt.frame(at: 0.2)
        #expect(!rt.controlClickPresses(at: p))
        rt.update { model, _ in model.inert = false; model.optIn = false }
        _ = rt.frame(at: 0.3)
        #expect(!rt.controlClickPresses(at: p))
        rt.update { model, _ in model.optIn = true }
        _ = rt.frame(at: 0.4)
        #expect(rt.controlClickPresses(at: p))
    }
}
