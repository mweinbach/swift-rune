import Testing
@testable import Rune

@Suite
@MainActor
struct DisabledCursorTests {
    private struct Model {
        var disabled = false
        var canvasPresses = 0
        var buttonPresses = 0
        var edit = TextEdit("value")
    }

    private func draw(_ rt: Runtime<Model>, native: Bool, at time: Double = 0) {
        if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
    }

    private func cursor(_ rt: Runtime<Model>, at key: String, time: Double = 0.01) throws -> Cursor {
        let point = try #require(rt.find(key), "No visible point for \(key)")
        rt.pointerMove(to: point, at: time)
        return rt.currentCursor()
    }

    @Test(arguments: [false, true])
    func optInPreservesHoverPickingAndPressTarget(_ native: Bool) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(360, 120)) { state, cx in
            if state.disabled { cx.disabledCursor(.notAllowed) }
            return row().key("canvas").size(360, 120).gap(10).p(10)
                .cursor(.crosshair).onClick { $0.canvasPresses += 1 }
                .child(el().key("undo").role(.button).size(80, 32).disabled())
                .child(el().key("redo").role(.button).size(80, 32).disabled().cursor(.notAllowed))
                .child(el().key("ok").role(.button).size(80, 32).onClick { $0.buttonPresses += 1 })
        }
        draw(rt, native: native)
        #expect(try cursor(rt, at: "undo") == .crosshair)
        #expect(try cursor(rt, at: "redo") == .notAllowed)
        #expect(try cursor(rt, at: "ok") == .crosshair)
        rt.update(at: 0.03) { state, _ in state.disabled = true }
        draw(rt, native: native, at: 0.04)
        #expect(try cursor(rt, at: "undo", time: 0.05) == .notAllowed)
        let point = try #require(rt.find("undo"))
        #expect(rt.elementAtWith(point.x, point.y, pick: Pick(interactive: true))?.key == "canvas")
        #expect(rt.hoveredPath?.hasSuffix("@canvas") == true)
        rt.pointerDown(at: point, at: 0.06)
        rt.pointerUp(at: point, at: 0.07)
        #expect(rt.state.canvasPresses == 1)
        #expect(rt.state.buttonPresses == 0)
        rt.update(at: 0.08) { state, _ in state.disabled = false }
        draw(rt, native: native, at: 0.09)
        #expect(try cursor(rt, at: "undo", time: 0.1) == .crosshair)
    }

    @Test func controlsNeverConvertDisabledContainerGapsToTargets() throws {
        let roles: [ElementRole] = [
            .button, .checkbox, .combobox, .gridCell, .link, .menuItem, .menuItemCheckbox,
            .menuItemRadio, .option, .radio, .searchbox, .slider, .spinbutton, .switchControl,
            .tab, .textInput, .treeItem,
        ]
        let rt = Runtime(state: Model(), viewport: Vec2(750, 350)) { _, cx in
            cx.disabledCursor(.notAllowed)
            var rowOfControls: El<Model> = row().gap(4)
            for role in roles {
                rowOfControls = rowOfControls.child(
                    el().key(role.rawValue).role(role).size(30, 30).disabled()
                )
            }
            return col().sizeFull().cursor(.crosshair).onClick { _ in }
                .child(rowOfControls)
                .child(row().role(.radiogroup).disabled().gap(40)
                    .child(el().key("one").size(30, 40).role(.radio))
                    .child(el().key("two").size(30, 40).role(.radio)))
                .child(row().gap(10)
                    .child(el().key("group").role(.group).size(40, 30).disabled())
                    .child(el().key("click").size(40, 30).disabled().onClick { _ in })
                    .child(el().key("aria").role(.button).size(40, 30).ariaDisabled())
                    .child(textInput(key: "field", \Model.edit).size(110, 30).disabled()))
        }
        draw(rt, native: true)
        for key in roles.map(\.rawValue) + ["one", "two", "click", "aria", "field"] {
            #expect(try cursor(rt, at: key) == .notAllowed, "Control \(key)")
        }
        let a = try #require(rt.find("one"))
        let b = try #require(rt.find("two"))
        rt.pointerMove(to: Vec2((a.x + b.x) * 0.5, a.y), at: 0.02)
        #expect(rt.currentCursor() == .crosshair)
        #expect(try cursor(rt, at: "group", time: 0.03) == .crosshair)
    }

    @Test func nearestDisabledControlOverridesWhileOptOutReachesEnabledAncestor() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(460, 260)) { _, cx in
            cx.disabledCursor(.notAllowed)
            cx.pressCursor(.pointer)
            let options: El<Model> = row().gap(5).onClick { _ in }
                .child(el().key("disabled").role(.checkbox).size(30, 30).disabled())
                .child(el().key("out").role(.checkbox).size(30, 30).disabled().noDisabledCursor())
                .child(el().key("hit").role(.button).size(30, 30).hit().disabled().noDisabledCursor())
                .child(el().key("aria").role(.button).size(30, 30).ariaDisabled().noDisabledCursor())
                .child(el().key("explicit").role(.checkbox).size(30, 30).disabled().cursor(.help))
                .child(el().key("enabled").size(30, 30).onClick { _ in })
            let wrapper: El<Model> = row().cursor(.crosshair).onClick { _ in }
                .child(el().role(.textInput).cursor(.help)
                    .child(col().child(textInput(key: "field-a", \Model.edit).size(140, 30).disabled())))
                .child(el().role(.textInput).noDisabledCursor()
                    .child(col().child(textInput(key: "field-b", \Model.edit).size(140, 30).disabled())))
            return col().sizeFull().child(options).child(wrapper)
                .child(el().key("standalone").role(.button).size(50, 30)
                    .disabled().noDisabledCursor().onClick { _ in })
        }
        draw(rt, native: false)
        #expect(try cursor(rt, at: "disabled") == .notAllowed)
        for key in ["out", "hit", "aria", "enabled"] {
            #expect(try cursor(rt, at: key) == .pointer, "Inherited cursor over \(key)")
        }
        #expect(try cursor(rt, at: "explicit") == .help)
        #expect(try cursor(rt, at: "standalone") == .default)
        #expect(try cursor(rt, at: "field-a") == .help)
        #expect(try cursor(rt, at: "field-b") == .crosshair)
    }

    @Test(arguments: [false, true])
    func stackedAndCapturedTargetsUsePaintOrder(_ native: Bool) {
        let rt = Runtime(state: Model(), viewport: Vec2(320, 260)) { state, cx in
            cx.disabledCursor(.notAllowed)
            cx.pressCursor(.pointer)
            var stack: El<Model> = el().sizeFull()
                .child(el().sizeFull().pin(top: 0, left: 0).cursor(.crosshair).onClick { _ in })
                .child(el().role(.button).size(100, 40).pin(top: 20, left: 20).disabled())
                .child(el().size(80, 40).pin(top: 20, left: 70).onClick { _ in })
                .child(el().role(.button).size(50, 30).pin(top: 70, left: 20).disabled().inert())
                .child(el().role(.button).size(50, 30).pin(top: 70, left: 80).disabled().opacity(0))
                .child(el().size(40, 30).pin(top: 120, left: 20).cursor(.zoomIn))
            if state.disabled {
                stack = stack.child(row().size(100, 50).pin(top: 140, left: 170)
                    .modal(clickOutside: false) { _ in }
                    .child(el().size(50, 40).role(.menuItem).disabled()))
            }
            return stack
        }
        draw(rt, native: native)
        func cursor(_ x: Float, _ y: Float, _ t: Double = 0.02) -> Cursor {
            rt.pointerMove(to: Vec2(x, y), at: t)
            return rt.currentCursor()
        }
        #expect(cursor(40, 40) == .notAllowed)
        #expect(cursor(100, 40) == .pointer)
        #expect(cursor(50, 90) == .crosshair)
        #expect(cursor(95, 90) == .crosshair)
        #expect(cursor(40, 135) == .zoomIn)
        rt.pointerDown(at: Vec2(250, 30), at: 0.04)
        #expect(cursor(40, 40, 0.06) == .crosshair)
        rt.pointerUp(at: Vec2(40, 40), at: 0.07)
        #expect(rt.currentCursor() == .notAllowed)
        rt.update(at: 0.08) { state, _ in state.disabled = true }
        draw(rt, native: native, at: 0.09)
        #expect(cursor(40, 40, 0.1) == .default)
        #expect(cursor(180, 155, 0.11) == .notAllowed)
    }
}
