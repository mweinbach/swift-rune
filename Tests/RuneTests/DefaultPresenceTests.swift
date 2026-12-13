import Testing
import RuneMotion
@testable import Rune

@Suite("Default presence follows the transaction that changes the tree")
struct DefaultPresenceTests {
    enum Cause: CaseIterable { case key, button, update }

    @Test(arguments: Cause.allCases)
    func insertionAndRemovalAcrossInputSources(_ cause: Cause) throws {
        let rt = Runtime(state: false, viewport: Vec2(200, 180), pixelScale: 1, onKey: { state, event, _ in
            guard event.key == .escape else { return false }
            state.toggle()
            return true
        }) { shown, _ in
            var node: El<Bool> = col().size(200, 180)
                .child(el().key("button").size(100, 32).onPress { state, _ in state.toggle() })
            if shown { node = node.child(el().key("child").size(130, 40).bg(.white)) }
            return node
        }
        func toggle() {
            switch cause {
            case .update: rt.update(at: rt.currentTime) { state, _ in state.toggle() }
            case .button:
                rt.pointerDown(at: Vec2(50, 10), at: rt.currentTime)
                rt.pointerUp(at: Vec2(50, 10), at: rt.currentTime)
            case .key: _ = rt.keyDown(KeyEvent(key: .escape), at: rt.currentTime)
            }
        }
        rt.frameStep(dt: 0)
        toggle()
        let entering = rt.frameStep(dt: 1 / 60)
        let first = try #require(rt.elements().first { $0.key == "child" })
        #expect(entering)
        #expect(first.opacity > 0 && first.opacity < 1)
        rt.frameStep(dt: 1)
        #expect(rt.element(byKey: "child")?.opacity == 1)
        toggle()
        let leaving = rt.frameStep(dt: 1 / 60)
        let old = try #require(rt.elements().first { $0.key == "child" })
        #expect(leaving)
        #expect(old.exiting && old.opacity > 0 && old.opacity < 1)
        #expect(rt.find("child") == nil)
        #expect(rt.element(byKey: "child") == nil)
        rt.frameStep(dt: 1)
        #expect(rt.elements().allSatisfy { $0.key != "child" })
    }

    @Test(arguments: [false, true])
    func omissionUsesThisTransactionEvenAfterAnInstantMount(_ instant: Bool) {
        let rt = Runtime(state: false, viewport: Vec2(200, 100), pixelScale: 1) { shown, _ in
            var node: El<Bool> = col().sizeFull()
            if shown { node = node.child(el().size(60, 28).key("row").bg(.white)) }
            return node
        }
        rt.frameStep(dt: 0)
        rt.update(at: rt.currentTime) { shown, tx in shown = true; tx.instant() }
        rt.frameStep(dt: 1 / 60)
        #expect(rt.element(byKey: "row")?.opacity == 1)
        rt.update(at: rt.currentTime) { shown, tx in
            shown = false
            if instant { tx.instant() }
        }
        rt.frameStep(dt: 1 / 60)
        #expect(rt.elements().contains { $0.key == "row" && $0.exiting } == !instant)
    }

    @Test func identityHasNoEntranceButExitStillFadesAndSettleSnaps() {
        let rt = Runtime(state: false, viewport: Vec2(200, 100), pixelScale: 1) { shown, _ in
            var node: El<Bool> = col().sizeFull()
            if shown { node = node.child(el().size(60, 28).key("row").bg(.white).transition(.identity)) }
            return node
        }
        rt.frameStep(dt: 0)
        rt.update(at: 0) { shown, _ in shown = true }
        rt.frameStep(dt: 1 / 60)
        #expect(rt.element(byKey: "row")?.opacity == 1)
        rt.update(at: rt.currentTime) { shown, _ in shown = false }
        rt.frameStep(dt: 1 / 60)
        // Effect.kit_rules(true) forces opacity to zero for every removal.
        #expect(rt.elements().contains { $0.key == "row" && $0.exiting && $0.opacity > 0 && $0.opacity < 1 })
        rt.update(at: rt.currentTime) { shown, tx in shown = true; tx.settle() }
        rt.frameStep(dt: 1 / 60)
        #expect(rt.element(byKey: "row")?.opacity == 1)
    }

    @Test(arguments: [false, true])
    func currentParentControlsTheOmissionNotTheMount(_ instantWhenRemoved: Bool) {
        struct Model { var shown = true; var quiet: Bool }
        let rt = Runtime(state: Model(quiet: !instantWhenRemoved),
                         viewport: Vec2(200, 180), pixelScale: 1) { model, _ in
            var box: El<Model> = col().sizeFull()
            if model.quiet { box = box.instantChanges() }
            if model.shown {
                box = box.child(el().key("default").size(80, 30).bg(.white))
                    .child(el().key("authored").size(80, 30).bg(.white).transition(.opacity))
                    .child(el().key("island").size(80, 30).bg(.white).animatedChanges())
            }
            return box
        }
        rt.frameStep(dt: 0)
        rt.update(at: rt.currentTime) { model, _ in
            model.shown = false
            model.quiet = instantWhenRemoved
        }
        rt.frameStep(dt: 1 / 60)
        let exits = rt.elements().filter(\.exiting)
        #expect(exits.contains { $0.key == "default" } == !instantWhenRemoved)
        #expect(exits.contains { $0.key == "authored" } == !instantWhenRemoved)
        #expect(exits.contains { $0.key == "island" })
        #expect(rt.element(byKey: "default") == nil)
        #expect((rt.element(byKey: "authored")?.exiting == true) == !instantWhenRemoved)
    }

    @Test(arguments: [false, true])
    func removedEditorNeverCallsItsStaleModelLens(_ native: Bool) throws {
        struct Model { var rows = [TextEdit("row")] }
        let rt = Runtime(state: Model(), viewport: Vec2(300, 100), pixelScale: 1) { model, _ in
            var column: El<Model> = col().sizeFull()
            for index in model.rows.indices {
                let field = textInput(key: "input", \Model.rows[index]).size(200, 32)
                column = column.child(col().key("row").size(240, 40).child(field))
            }
            return column
        }
        func paint(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        rt.update(at: 0) { _, tx in tx.focus("input") }
        paint(0)
        #expect(rt.focusedKey == "input")
        rt.update(at: 0) { model, _ in model.rows.removeAll() }
        paint(1 / 60)
        #expect(rt.focusedKey != "input")
        #expect(rt.element(byKey: "input") == nil)
        #expect(rt.elements().contains { $0.key == "row" && $0.exiting })
        let departed = try #require(rt.exitingSnapshots.values.first { $0.key == "input" })
        #expect(!departed.el.hasEditAccess)
        paint(2 / 60)
        paint(1)
        #expect(rt.elements().allSatisfy { $0.key != "input" })
    }
}
