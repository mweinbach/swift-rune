import Testing
@testable import Rune

@Suite @MainActor
struct FieldMenuLifecycleTests {
    private struct Model {
        var body = TextEdit("Alpha")
        var other = TextEdit("Beta")
        var show = false
        var opens: [String] = []
        var picks: [String] = []
        var changes: [String] = []
        var blocked = false
    }

    private func runtime(inWindow: Bool = true, modal: Bool = false) -> Runtime<Model> {
        let app = App(title: "Notes", size: Vec2(320, 180), state: Model()) { state, _ in
            var root: El<Model> = col().sizeFull()
                .child(col().readOnly(state.blocked).child(
                    textInput(key: "body", \Model.body).size(200, 45).autofocus(true)
                        .onChange { state, text, _ in state.changes.append(text) }
                        .fieldMenu({ _, _, menu in
                            menu.item("off", "Unavailable", enabled: false).item("extra", "More")
                        }, onPick: { state, id, _, _ in state.picks.append(id) })
                ))
                .child(textInput(key: "other", \Model.other).size(200, 45))
            if state.show {
                root = root.child(col().key("surface").role(.menu)
                    .absolute(x: 10, y: 10).size(120, 80).modal(true)
                    .child(el().key("choice").size(100, 24).focusable(true).autofocus(true)))
            }
            return root
        }
        .inWindowPopupMenus(inWindow)
        .onFieldMenu { state, request, _ in
            state.opens.append(request.fieldKey ?? "?")
            state.show = modal
        }
        let runtime = app.headlessRuntime()
        runtime.dispatchFocus(true, at: 0)
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func open(_ runtime: Runtime<Model>, _ key: String, at now: Double) throws {
        let node = try #require(runtime.flatNodes.first { $0.key == key })
        #expect(runtime.openFieldMenu(node: node, at: Vec2(15, 15), fromPointer: false, at: now))
    }

    @Test
    func platformPreferenceAndExplicitInterceptor() throws {
        let rt = runtime(inWindow: false)
        try open(rt, "body", at: 0.01)
        if popupMenuSupported() {
            #expect(rt.state.opens.isEmpty)
            #expect(rt.takePopup() != nil)
            try rt.resolvePopup(nil)
        } else {
            #expect(rt.state.opens == ["body"])
            rt.resolveFieldMenu(nil)
        }
        rt.setFieldMenuInterceptor { state, _, _ in state.opens.append("intercepted") }
        try open(rt, "body", at: 0.02)
        #expect(rt.state.opens.last == "intercepted")
        #expect(rt.takePopup() == nil)
        rt.resolveFieldMenu(nil)
        #expect(rt.sync2921.activeFieldMenuIntercept == nil)
    }

    @Test
    func disabledUnknownAndCustomAnswers() throws {
        let rt = runtime()
        try open(rt, "body", at: 0.01)
        let token = try #require(rt.sync2921.activeFieldMenuIntercept?.token)
        #expect(rt.state.opens == ["body"])
        #expect(rt.takePopup() == nil)
        for id in ["off", "unknown", "cut"] {
            rt.resolveFieldMenu(id)
            #expect(rt.sync2921.activeFieldMenuIntercept?.token == token)
            #expect(rt.state.picks.isEmpty)
        }
        rt.resolveFieldMenu("extra")
        #expect(rt.state.picks == ["extra"])
        #expect(rt.sync2921.activeFieldMenuIntercept == nil)
        rt.resolveFieldMenu("extra")
        #expect(rt.state.picks == ["extra"])
    }

    @Test
    func modalClosingCommitRestoresFieldAndDeliversCutOnce() throws {
        let rt = runtime(modal: true)
        #expect(rt.performEditAction(.selectAll, at: 0.01))
        try open(rt, "body", at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.activeModalPath != nil)
        #expect(rt.focusedKey != "body")
        rt.update(at: 0.04) { state, tx in
            state.show = false
            tx.resolveFieldMenu("cut")
            tx.instant()
        }
        #expect(rt.state.body.text == "Alpha")
        _ = rt.frame(at: 0.05)
        #expect(rt.activeModalPath == nil)
        #expect(rt.focusedKey == "body")
        #expect(rt.state.body.text.isEmpty)
        #expect(rt.state.changes == [""])
        #expect(rt.state.picks.isEmpty)
        #expect(rt.sync2921.activeFieldMenuIntercept == nil)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.changes == [""])
    }

    @Test
    func staleAnswerCannotDismissARepostedMenu() throws {
        let rt = runtime()
        try open(rt, "body", at: 0.01)
        var stale = rt.makeTx(at: 0.02)
        stale.resolveFieldMenu(nil)
        try open(rt, "other", at: 0.03)
        let token = try #require(rt.sync2921.activeFieldMenuIntercept?.token)
        #expect(rt.state.opens == ["body", "other"])
        rt.update(at: 0.04) { _, tx in tx.merge(stale) }
        #expect(rt.sync2921.activeFieldMenuIntercept?.token == token)
        rt.resolveFieldMenu("select-all")
        #expect(rt.focusedKey == "other")
        #expect(rt.state.other.selectedText == "Beta")
        #expect(rt.state.body.selectedText.isEmpty)
    }

    @Test
    func interveningReadOnlyAncestorBlocksAnOtherwiseEnabledCut() throws {
        let rt = runtime()
        #expect(rt.performEditAction(.selectAll, at: 0.01))
        try open(rt, "body", at: 0.02)
        #expect(rt.sync2921.activeFieldMenuIntercept?.request.menu.findItem(id: "cut")?.enabled == true)
        rt.update(at: 0.03) { state, _ in state.blocked = true }
        _ = rt.frame(at: 0.04)
        rt.resolveFieldMenu("cut")
        #expect(rt.state.body.text == "Alpha")
        #expect(rt.state.changes.isEmpty)
    }
}
