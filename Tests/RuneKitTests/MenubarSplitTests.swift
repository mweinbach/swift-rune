import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Split menu overlays and keyboard focus return")
struct MenubarSplitTests {
    private final class Counter { var value = 0 }
    private struct State {
        var open: String?
        var share = false
        var barReturn = "editor"
        var editReturn = ""
        var captured: String?
        var capture = false
        var keyboardOnly = false
        var nonBlocking = false
        var standalone = false
        var overlayFirst = false
        var split = true
        var extras = 0
        var editor = TextEdit()
        var picked: [String] = []
        var outsideCount = 0
        let builds = Counter()
    }

    private static func menu(_ state: State) -> Menu<State> {
        Menu<State>("file")
            .item(MenuItem("New").key("new").onSelect { app in app.open = nil; app.picked.append("new") })
            .item(MenuItem("Share").key("share")
                .submenu([.item(MenuItem("Mail").key("mail").onSelect { app in
                    app.open = nil
                    app.picked.append("mail")
                })], open: state.share)
                .onSubmenu { $0.share = $1 })
    }

    private static func bar(_ state: State) -> Menubar<State> {
        let edit = Menu<State>("edit").focusReturn(state.editReturn)
            .item(MenuItem("Undo").key("undo").onSelect { app in app.open = nil; app.picked.append("undo") })
            .item(MenuItem("Redo").key("redo"))
        return Menubar<State>("main-bar").open(state.open)
            .label("Application").focusReturn(state.barReturn).altActivation()
            .nonBlockingDismiss(state.nonBlocking)
            .onOpenChangeTx { app, key, tx in
                if app.open == nil, key != nil {
                    app.captured = tx.focused()
                    if app.capture { app.barReturn = tx.focused() ?? "" }
                }
                app.open = key
            }
            .menu(MenubarMenu("File", menu(state)).accessKey("f"))
            .menu(.placeholder("locked", label: "Unavailable"))
            .menu(MenubarMenu("Edit", edit).accessKey("e"))
    }

    private static func render(_ state: State, _ cx: inout Cx<State>) -> El<State> {
        if state.keyboardOnly { cx.keyboardFocusOnly() }
        let kit = Kit.neutral(dark: true)
        var layer: [El<State>] = []
        let triggers: El<State>
        if state.standalone {
            let button = Button<State>("File").pressOnReturn().onPress { app in app.open = app.open == nil ? "file" : nil }
                .build(kit).key("file-button")
            triggers = menu(state).trigger(button).open(state.open != nil).onClose { $0.open = nil }
                .focusReturn(state.barReturn).build(kit: kit, layer: &layer, cx: cx)
        } else if state.split {
            if state.overlayFirst { bar(state).buildOverlay(kit: kit, layer: &layer, cx: cx) }
            triggers = memo("main-bar", state.open) {
                state.builds.value += 1
                var triggerState = state
                triggerState.share = false
                return bar(triggerState).buildTriggers(kit: kit)
            }
            if !state.overlayFirst { bar(state).buildOverlay(kit: kit, layer: &layer, cx: cx) }
        } else {
            triggers = bar(state).build(kit: kit, layer: &layer, cx: cx)
        }
        var body: El<State> = col().sizeFull()
            .child(row().wFull().h(40).px(12).itemsCenter().clipSoft(0).child(triggers))
            .child(textInput(key: "editor", \State.editor).label("Editor").singleLine().size(160, 28))
            .child(Button<State>("Other").build(kit).key("other"))
            .child(el().key("outside").label("Background").size(80, 32).absolute(x: 470, y: 300)
                .onPress { $0.outsideCount += 1 })
        for index in 0..<state.extras {
            let extra = Menubar<State>("extra-\(index)").onOpenChange { _, _ in }
                .menu(MenubarMenu("Other", Menu<State>("slot-\(index)").item(MenuItem("Command"))))
                .buildTriggers(kit: kit)
            body = body.child(extra.absolute(x: 0, y: 500))
        }
        return RuneKit.root(body, layer)
    }

    @MainActor private final class Driver {
        let rt: Runtime<State>
        var now: Double = 0
        init(_ state: State) {
            rt = Runtime(state: state, viewport: Vec2(640, 400)) { app, cx in
                MenubarSplitTests.render(app, &cx)
            }
            rt.setFullKeyboardAccess(true)
            rt.setSystemReducedMotion(true)
            rt.setKeyboardCues(false)
            settle()
        }
        func settle() {
            now += 1.0 / 60
            rt.frame(at: now)
            rt.settleAll()
            now += 1.0 / 60
            rt.frame(at: now)
        }
        func update(_ action: (inout State, inout Tx) -> Void) {
            rt.update(at: now, action)
            settle()
        }
        var focused: String? { rt.elements().first { $0.focused && !$0.exiting }?.key }
        func info(_ key: String) -> ElementInfo? { rt.elements().first { $0.key == key && !$0.exiting } }
        func center(_ key: String) throws -> Vec2 {
            let rect = try #require(info(key)?.rect, "missing \(key)")
            return Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
        }
        func click(_ key: String) throws {
            let point = try center(key)
            rt.pointerDown(at: point, button: .primary, at: now)
            rt.pointerUp(at: point, button: .primary, at: now + 0.005)
            settle()
        }
        func press(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: now)
            settle()
        }
    }

    @Test(arguments: [true, false])
    func standaloneSubmenusAndBlankFallback(chooseSubmenu: Bool) throws {
        let d = Driver(State(standalone: true))
        d.update { _, tx in tx.focus("editor", ring: true) }
        try d.click("file-trigger")
        try #require(d.focused == "new")
        d.press(.escape)
        #expect(d.focused == "editor")
        #expect(d.rt.state.editor.focused)
        try d.click("file-trigger")
        if chooseSubmenu {
            // A pointer-opened popup starts with the roving highlight hidden.
            #expect(!d.rt.focusVisible)
            d.press(.arrowDown)
            #expect(d.focused == "new")
            #expect(d.rt.focusVisible)
            d.press(.arrowDown)
            #expect(d.focused == "share")
            d.press(.arrowRight)
            try #require(d.focused == "mail")
            d.press(.enter)
        } else {
            try d.click("new")
        }
        #expect(d.rt.state.picked == [chooseSubmenu ? "mail" : "new"])
        #expect(d.focused == "editor")
        #expect(d.rt.state.editor.focused)
        d.update { app, _ in app.barReturn = "  " }
        try d.click("file-trigger")
        d.press(.escape)
        #expect(d.focused == "file-button")
    }

    @Test func keyboardSubmenuReturnAndOutsideDismissal() throws {
        let d = Driver(State(standalone: true))
        for ending in ["escape", "mail", "outside"] {
            d.update { _, tx in tx.focus("file-button", ring: true) }
            d.press(.enter)
            try #require(d.focused == "new")
            d.press(.arrowDown)
            try #require(d.focused == "share")
            d.press(.arrowRight)
            try #require(d.focused == "mail")
            if ending == "escape" {
                d.press(.escape)
                #expect(d.focused == "share")
                #expect(!d.rt.state.share && d.rt.state.open != nil)
                d.press(.escape)
            } else {
                try d.click(ending)
            }
            #expect(!d.rt.state.share)
            #expect(d.rt.state.open == nil)
            #expect(d.focused == "editor")
            #expect(d.rt.state.editor.focused)
        }
        #expect(d.rt.state.picked == ["mail"])
    }

    @Test(arguments: [false, true], [false, true])
    func focusesCurrentEditorAfterEscapeActionToggleAndDismissal(split: Bool, keyboardOnly: Bool) throws {
        let d = Driver(State(barReturn: "", capture: true, keyboardOnly: keyboardOnly, split: split))
        d.update { _, tx in tx.focus("editor", ring: true) }
        for ending in ["undo", "escape", "edit-trigger", "outside", "non-blocking"] {
            if ending == "non-blocking" { d.update { app, _ in app.nonBlocking = true } }
            try d.click("edit-trigger")
            #expect(d.rt.state.captured == "editor")
            try #require(d.rt.state.open == "edit" && d.focused == "undo")
            if ending == "escape" { d.press(.escape) }
            else { try d.click(ending == "non-blocking" ? "edit-trigger" : ending) }
            #expect(d.rt.state.open == nil, "dismissal \(ending)")
            #expect(d.focused == "editor", "dismissal \(ending)")
            #expect(d.rt.state.editor.focused)
        }
        #expect(d.rt.state.picked == ["undo"])
        #expect(d.rt.state.outsideCount == 0)
    }

    @Test(arguments: [false, true])
    func clippedTriggersAndOverlayKeepMenusInSync(overlayFirst: Bool) throws {
        let d = Driver(State(editReturn: "other", overlayFirst: overlayFirst))
        d.update { _, tx in tx.focus("editor", ring: true) }
        try d.click("file-trigger")
        try #require(d.focused == "new")
        let builds = d.rt.state.builds.value
        let row = try #require(d.info("share"))
        #expect(row.rect[1] > 40)
        d.press(.arrowDown)
        d.press(.arrowRight)
        try #require(d.focused == "mail")
        #expect(d.rt.state.share)
        #expect(d.rt.state.builds.value == builds)
        d.rt.pointerMove(to: try d.center("edit-trigger"), at: d.now)
        d.settle()
        #expect(d.rt.state.open == "edit")
        #expect(!d.rt.state.share)
        #expect(d.info("mail") == nil)
        d.press(.escape)
        #expect(d.focused == "other")
        d.press(.text("f"), Mods(alt: true))
        try #require(d.focused == "new")
        d.press(.arrowRight)
        #expect(d.focused == "undo")
        d.press(.arrowLeft)
        #expect(d.focused == "new")
        d.press(.escape)
        #expect(d.focused == "editor")
    }

    @Test func blankReturnFallsBackToTriggerAndNonBlockingPressFallsThrough() throws {
        let d = Driver(State(barReturn: "  ", editReturn: "", nonBlocking: true))
        d.update { _, tx in tx.focus("file-trigger", ring: true) }
        d.press(.enter)
        try #require(d.focused == "new")
        d.press(.escape)
        #expect(d.focused == "file-button")
        #expect(d.rt.focusVisible)
        try d.click("edit-trigger")
        try #require(d.focused == "undo")
        try d.click("outside")
        #expect(d.rt.state.open == nil && d.rt.state.outsideCount == 1)
    }

    @Test func memoizedTriggerBindingsSurviveManyOtherLiveBars() throws {
        let d = Driver(State(extras: 72))
        try d.click("file-trigger")
        let builds = d.rt.state.builds.value
        d.press(.arrowDown)
        d.press(.arrowRight)
        try #require(d.focused == "mail")
        #expect(d.rt.state.builds.value == builds)
        d.rt.pointerMove(to: try d.center("edit-trigger"), at: d.now)
        d.settle()
        #expect(!d.rt.state.share)
        #expect(d.rt.state.open == "edit")
        #expect(d.info("mail") == nil)
    }
}
