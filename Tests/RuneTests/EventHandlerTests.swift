import Testing
@testable import Rune

@Suite("Reusable event handlers, chained dispatch and state-owned editors")
struct EventHandlerTests {
    struct App {
        var events: [String] = []
        var edit = TextEdit("initial")
        var optional: TextEdit? = TextEdit("present")
    }
    struct Panel { var hits = 0 }

    @Test func stateIndependentAndSecondarySlotCalls() {
        var tx = Tx()
        var app = App()
        var panel = Panel()
        let add = StepHandler.new { (panel: inout Panel, delta: Int, _: inout Tx) in panel.hits += delta }
        let copy = add
        #expect(add.ptrEq(copy))
        #expect(!add.ptrEq(.any { _, _ in }))
        let mixed = LinkSecondaryHandler.fromErased { access, id, press, _ in
            access.downcast(App.self) { $0.events.append(id) }
            access.downcast(Panel.self) { $0.hits += press.clicks }
        }
        let point = PointerPress(window: .zero, local: .zero, elementSize: .zero, clicks: 2)
        StateAccess.two(&app, &panel) { access in
            add.call(&access, 3, &tx)
            mixed.call(&access, "id", point, &tx)
        }
        #expect(panel.hits == 5)
        #expect(app.events == ["id"])
        let key = KeyHandler.any { event, _ in event.key == .escape }
        #expect(key.call(&app, KeyEvent(key: .escape), &tx))
        #expect(!key.call(&panel, KeyEvent(key: .enter), &tx))
        let physical = PhysicalInputHandler.new { (_: inout App, _: PhysicalInput, _: inout Tx) in true }
        #expect(!physical.call(&panel, .focusLost, &tx))
        #expect(physical.call(&app, .focusLost, &tx))
    }

    @Test func editingUsesFallibleLensAndSkipsNonInputs() {
        let lens = EditLens.newOpt(\App.optional)
        var app = App()
        StateAccess.one(&app) { access in
            #expect(lens.call(&access).text == "present")
            lens.call(&access) { $0 = TextEdit("replacement") }
        }
        #expect(app.optional?.text == "replacement")
        let field = textInput(key: "edit", \App.edit).onEditHandler(lens)
        #expect(field.handlers.editLens?.get(app).text == "replacement")
        app.optional = nil
        field.handlers.editLens?.set(&app, TextEdit("must not resurrect"))
        #expect(app.optional == nil)
        #expect(field.handlers.editIsAvailable?(app) == false)
        StateAccess.one(&app) { access in
            #expect(lens.tryCall(&access) == nil)
            lens.tryCall(&access) { _ in Issue.record("write after optional editor disappeared") }
        }
        let other: El<App> = el().onEditHandler(lens)
            .onInputPasteHandler(.any { _, _ in true })
            .onInputKeyHandler(.any { _, _ in true })
            .chainOnInputSelectionHandler(.any { _ in })
        #expect(other.handlers.editLens == nil)
        #expect(other.handlers.onInputPaste == nil)
        #expect(other.handlers.onInputKey == nil)
        #expect(other.handlers.onInputSelection == nil)
    }

    @Test func bubblingAndPreviewOrderingRetractDeclinedFlags() {
        let key = KeyEvent(key: .enter)
        var tx = Tx()
        var app = App()
        let first = KeyHandler { (app: inout App, _: KeyEvent, tx: inout Tx) in
            app.events.append("first")
            tx.localOnly()
            return false
        }
        let next = KeyHandler { (app: inout App, _: KeyEvent, tx: inout Tx) in
            app.events.append(tx.staysLocal ? "unexpected" : "next")
            return true
        }
        let node: El<App> = el().onKeyHandler(first).chainOnKeyHandler(next)
            .onKeyPreviewHandler(first).chainOnKeyPreviewHandler(next)
        #expect(node.handlers.onKey?(&app, key, &tx) == true)
        #expect(node.handlers.onKeyPreview?(&app, key, &tx) == true)
        #expect(app.events == ["first", "next", "next"])
        let wheel: El<App> = el().onWheelHandler(.any { _, tx in tx.localOnly(); return false })
            .chainOnWheelHandler(.any { _, tx in tx.liveOnly(); return false })
        #expect(wheel.handlers.onWheel?(&app, WheelEvent(), &tx) == false)
        #expect(!tx.staysLocal && !tx.liveOnlyRequested)
    }

    @Test func notificationChainsCombineFlagsAndPreserveCoordinates() {
        var app = App()
        var tx = Tx()
        let node: El<App> = el().onPointerMoveLocalHandler(.any { _, tx in tx.liveOnly() })
            .chainOnPointerMoveLocalHandler(PointerHandler { (app: inout App, event: PointerEvent, tx: inout Tx) in
                app.events.append("\(event.x),\(event.windowY),\(event.w)")
                tx.localOnly()
            })
        let press = PointerPress(window: Vec2(12, 13), local: Vec2(1, 2), elementSize: Vec2(48, 24))
        node.handlers.onPointerMove?(&app, press, &tx)
        #expect(app.events == ["1.0,13.0,48.0"])
        #expect(tx.staysLocal && !tx.liveOnlyRequested)
        let ordinary: El<App> = node.chainOnPointerMoveLocalHandler(.any { _, _ in })
        ordinary.handlers.onPointerMove?(&app, press, &tx)
        #expect(!tx.staysLocal && !tx.liveOnlyRequested)
    }

    @Test func customActionsReplaceByIDAndDelegateOnlyUntilConsumed() {
        var app = App()
        var tx = Tx()
        let node: El<App> = el()
            .a11yActionHandler("save", label: "Save", .any { _ in Issue.record("superseded handler") })
            .a11yActionHandler("save", label: "Save now", TxHandler { (app: inout App) in app.events.append("save") })
            .a11yActionHandler("", label: "Invalid", .any { _ in })
            .onA11yActionHandler(.any { _, _, tx in tx.localOnly(); return false })
            .chainOnA11yActionHandler(.any { key, action, tx in key == "target" && action == .focus && !tx.staysLocal })
            .chainOnA11yActionHandler(.any { _, _, _ in Issue.record("already consumed"); return false })
        #expect(node.handlers.onA11yActions.count == 1)
        #expect(node.handlers.onA11yActions.first?.label == "Save now")
        node.handlers.onA11yActions.first?.handler(&app, &tx)
        #expect(app.events == ["save"])
        #expect(node.a11yActionDelegate?.handle(&app, "target", .focus, &tx) == true)
    }
}
