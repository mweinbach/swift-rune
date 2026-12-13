import Testing
@testable import Rune

@Suite("In-window popup menu ownership")
@MainActor
struct PopupFallbackLifecycleTests {
    private final class Probes {
        var reads = [0, 0, 0]
        var windowOpen = false
        var menuOpen = false
        var hookOpen = false
    }

    private struct Model {
        var observations = Probes()
        var anchor = true
        var modal = false
        var closeInHook = false
        var captureNext = true
        var generation = 0
        var tracked: PopupMenuRequest?
        var delivered: [PopupMenuRequest] = []
        var picks: [String?] = []
        var field = TextEdit("sample")
        var fields = 0
    }

    private static func view(_ model: Model, _ cx: inout Cx<Model>) -> El<Model> {
        let probe = model.observations
        var root: El<Model> = col().size(300, 200)
            .child(memo("window", 0) {
                probe.reads[0] += 1
                probe.windowOpen = cx.popupMenuFallbackOpen()
                return text(probe.windowOpen ? "presenting" : "closed")
            })
            .child(memo("request", model.generation) {
                probe.reads[1] += 1
                probe.menuOpen = model.tracked?.isOpen() ?? false
                return text(probe.menuOpen ? "open" : "idle")
            })
            .child(memo("constant", 0) {
                probe.reads[2] += 1
                return text("constant")
            })
        if model.anchor { root = root.child(el().key("anchor").absolute(x: 20, y: 20).size(80, 24)) }
        if model.modal && cx.popupMenuFallbackOpen(), model.delivered.last?.isOpen() == true {
            root = root.child(col().key("surface").role(.menu).absolute(x: 10, y: 10).size(120, 80).modal(true)
                .child(el().key("pick").size(120, 28).focusable(true).onClick { _, tx in
                    tx.resolvePopupMenu("ok")
                }))
        }
        return root
    }

    private func runtime(modal: Bool = false) -> Runtime<Model> {
        let app = App(title: "Menus", size: Vec2(300, 200), state: Model(modal: modal), view: Self.view)
            .inWindowPopupMenus()
            .onPopupMenu { model, request, tx in
                model.observations.hookOpen = request.isOpen()
                model.delivered.append(request)
                if model.captureNext {
                    model.tracked = request
                    model.generation += 1
                    model.captureNext = false
                }
                if model.closeInHook { tx.resolvePopupMenu(nil) }
            }
        let rt = app.headlessRuntime()
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        return rt
    }

    private static func queue(_ tx: inout Tx, _ anchor: PopupAnchor = .point(2, 3)) {
        let menu = PopupMenu().item("ok", "OK").item("off", "Off", enabled: false)
        tx.popupMenu(menu, at: anchor) { (model: inout Model, pick, _) in model.picks.append(pick) }
    }

    private func fieldApp() -> App<Model> {
        App(title: "Fields", size: Vec2(400, 240), state: Model()) { model, _ in
            var root: El<Model> = col().size(400, 240).gap(12)
                .child(text("Selectable line").key("sel").selectable(true))
                .child(textInput(key: "field", \Model.field).size(200, 32))
            if let request = model.delivered.last, request.isOpen() {
                var menu: El<Model> = col().key("menu").role(.menu).absolute(x: 20, y: 10)
                    .size(120, 200).modal(true)
                for id in ["copy", "cut", "paste"] {
                    if request.menu.findItem(id: id)?.enabled == true {
                        menu = menu.child(el().key("pick-" + id).size(120, 28).focusable(true)
                            .onClick { _, tx in tx.resolvePopupMenu(id) })
                    }
                }
                root = root.child(menu)
            }
            return root
        }.inWindowPopupMenus().onPopupMenu { model, request, _ in
            model.delivered.append(request)
        }
    }

    @Test func selectionAndFieldPicksTargetTheRestoredContent() throws {
        let rt = fieldApp().headlessRuntime()
        let clipboard = Clipboard(kind: .memory)
        rt.useClipboard(clipboard)
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        func point(_ key: String) throws -> Vec2 {
            let rect = try #require(rt.element(byKey: key)).rect
            return Vec2(rect[0] + 8, rect[1] + 9)
        }
        func pick(_ id: String, at time: Double) throws {
            let p = try point("pick-" + id)
            rt.pointerDown(at: p, at: time)
            rt.pointerUp(at: p, at: time + 0.01)
            #expect(rt.state.delivered.last?.isOpen() == false)
            _ = rt.frame(at: time + 0.02)
            #expect(rt.element(byKey: "menu") == nil)
        }
        rt.update { _, tx in tx.selectText("sel", range: 0..<10) }
        _ = rt.frame(at: 0.1)
        let p = try point("sel")
        rt.secondaryDown(at: p, at: 0.12)
        rt.secondaryUp(at: p, mods: .none, at: 0.13)
        _ = rt.frame(at: 0.14)
        #expect(rt.state.delivered.count == 1)
        try pick("copy", at: 0.2)
        #expect(clipboard.readRich(sanitizeUntrustedHTML: false).content.text == "Selectable")

        rt.update { model, tx in
            model.field.setSelection(anchor: 0, focus: 3)
            tx.focus("field")
        }
        _ = rt.frame(at: 0.3)
        _ = rt.keyDown(KeyEvent(key: .contextMenu), at: 0.31)
        _ = rt.frame(at: 0.32)
        #expect(rt.state.delivered.count == 2)
        try pick("cut", at: 0.4)
        #expect(clipboard.readRich(sanitizeUntrustedHTML: false).content.text == "sam")
        #expect(rt.state.field.text == "ple")
        _ = rt.keyDown(KeyEvent(key: .contextMenu), at: 0.5)
        _ = rt.frame(at: 0.51)
        #expect(rt.state.delivered.count == 3)
        try pick("paste", at: 0.6)
        #expect(rt.state.field.text == "sample")
    }

    @Test func fieldHandlerTakesPrecedenceWhenBothAreInstalled() {
        let rt = fieldApp().onFieldMenu { state, _, _ in state.fields += 1 }.headlessRuntime()
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0.1)
        _ = rt.keyDown(KeyEvent(key: .contextMenu), at: 0.2)
        _ = rt.frame(at: 0.21)
        #expect(rt.state.fields == 1)
        #expect(rt.state.delivered.isEmpty)
        #expect(!rt.hasPopup)
    }

    @Test func submenuPathsBelongToTheRequestAndNotItsKey() throws {
        let first = runtime(), second = runtime()
        for rt in [first, second] {
            rt.update { _, tx in Self.queue(&tx, .key("anchor")) }
            _ = rt.frame(at: 0.1)
        }
        let a = try #require(first.state.delivered.first)
        let b = try #require(second.state.delivered.first)
        let copy = a
        #expect(a == b)
        a.updateSubmenu(true, at: [2, 3])
        #expect(copy.submenuOpenPath == [2, 3])
        #expect(b.submenuOpenPath.isEmpty)
        copy.updateSubmenu(false, at: [1])
        #expect(a.submenuOpenPath == [2, 3])
        copy.updateSubmenu(nil, at: [2, 3])
        #expect(a.submenuOpenPath == [2])
        copy.submenuOpenPath = []
        #expect(a.submenuOpenPath.isEmpty)
        let taken = copy.intoMenu()
        #expect(taken == b.menu)
    }

    @Test func erasedPopupRequestsAreOneShotAcrossCopiesAndMissingAnchors() throws {
        let rt = runtime()
        let menu = PopupMenu().item("ok", "OK")
        func make(_ key: String) -> Tx {
            var tx = Tx()
            tx.popupMenuErased(menu, at: key) { state, pick, _ in
                let wrong = state.cast(String.self) { _ in true }
                #expect(wrong == nil)
                state.cast(Model.self) { $0.picks.append(pick) }
            }
            return tx
        }
        let request = make("anchor")
        rt.update { _, tx in tx.merge(request) }
        rt.update { _, tx in tx.merge(request) }
        _ = rt.frame(at: 0.1)
        #expect(rt.state.delivered.count == 1)
        try rt.resolvePopup("ok")
        _ = rt.frame(at: 0.2)
        #expect(rt.state.picks == ["ok"])
        #expect(!rt.hasPopup)
        rt.update { _, tx in tx.merge(make("anchor")) }
        _ = rt.frame(at: 0.3)
        rt.cancelPopups()
        rt.update { _, tx in tx.merge(make("missing")) }
        _ = rt.frame(at: 0.4)
        #expect(rt.state.delivered.count == 2)
        #expect(rt.state.picks == ["ok", nil, nil])
    }

    @Test func eventOrderingAndDeferredCancellation() {
        var state = PopupFallbackState.idle
        var serial: UInt64 = .max
        let start = PopupFallbackEvent.open(anchorKey: "a", fieldPath: "f", queuedBehind: 2)
        #expect(!state.isActive && !state.isOpen)
        #expect(state.step(.resolve(nil, deferred: false), sequence: &serial) == nil)
        #expect(state.step(start, sequence: &serial) == .deliver)
        #expect(state == .open(token: 0, anchorKey: "a", fieldPath: "f", queuedBehind: 2))
        #expect(state.step(start, sequence: &serial) == nil && serial == 0)
        #expect(state.step(.postCommit, sequence: &serial) == nil && state.isOpen)
        #expect(state.step(.resolve("ok", deferred: true), sequence: &serial) == nil)
        #expect(state.isActive && !state.isOpen)
        #expect(state.step(.resolve("again", deferred: false), sequence: &serial) == nil)
        #expect(state.step(.postCommit, sequence: &serial) == .resolve("ok"))
        #expect(state == .idle)
        for end in [PopupFallbackEvent.supersede, .dismiss, .resolve(nil, deferred: false)] {
            #expect(state.step(start, sequence: &serial) == .deliver)
            #expect(state.step(.resolve("pick", deferred: true), sequence: &serial) == nil)
            #expect(state.step(end, sequence: &serial) == .resolve(nil))
            #expect(state.step(.postCommit, sequence: &serial) == nil)
            #expect(!state.isActive)
        }
    }

    @Test func keyAnchoredMenuSurvivesItsOwnModalShield() throws {
        let rt = runtime(modal: true)
        rt.update { _, tx in Self.queue(&tx, .key("anchor")) }
        _ = rt.frame(at: 0.1)
        let request = try #require(rt.state.delivered.first)
        _ = rt.frame(at: 0.2)
        let trigger = try #require(rt.flatNodes.first { $0.key == "anchor" })
        #expect(trigger.effectiveInert)
        #expect(request.isOpen() && rt.popupIsOpen)
        #expect(rt.state.picks.isEmpty && rt.state.delivered.count == 1)
        rt.update { _, tx in tx.resolvePopupMenu("ok") }
        _ = rt.frame(at: 0.3)
        #expect(!request.isOpen() && !rt.hasPopup)
        #expect(rt.state.picks == ["ok"])
    }

    @Test func anchorRequiresDrawnExtentInAtLeastOneAxis() {
        let rt = App(title: "Anchor bounds", size: Vec2(300, 200), state: ()) { _, _ in
            col().child(el().key("point").size(0, 0))
                 .child(el().key("line").size(0, 8))
        }.headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.anchorRect(forKey: "point") == nil)
        #expect(rt.anchorRect(forKey: "line")?.height == 8)
    }

    @Test func missingAnchorAndInvalidPicksNeverReviveARequest() throws {
        let rt = runtime()
        #expect(rt.inWindowPopupMenus())
        rt.update { _, tx in Self.queue(&tx, .key("anchor")) }
        _ = rt.frame(at: 0.1)
        let request = try #require(rt.state.delivered.first)
        #expect(request.anchorRect == [20, 20, 80, 24])
        #expect(request.isOpen() && rt.popupIsOpen)
        #expect(rt.takePopup() == nil)
        for invalid in ["missing", "off"] {
            rt.update { _, tx in tx.resolvePopupMenu(invalid) }
            _ = rt.frame(at: 0.2)
            #expect(request.isOpen())
            #expect(rt.state.picks.isEmpty && rt.state.delivered.count == 1)
        }
        rt.update { model, _ in model.anchor = false }
        _ = rt.frame(at: 0.3)
        #expect(!request.isOpen() && !rt.hasPopup)
        #expect(rt.state.picks == [nil])
        rt.update { _, tx in tx.resolvePopupMenu("ok") }
        _ = rt.frame(at: 0.4)
        #expect(rt.state.picks == [nil])
    }

    @Test func scopedReadDependenciesCloseAndInvalidateIndependently() throws {
        let rt = runtime()
        let monitor = rt.state.observations
        #expect(monitor.reads == [1, 1, 1])
        rt.update { _, tx in Self.queue(&tx) }
        _ = rt.frame(at: 0.1)
        let request = try #require(rt.state.tracked)
        #expect(monitor.hookOpen && monitor.windowOpen && monitor.menuOpen)
        #expect(request.isOpen())
        #expect(monitor.reads == [2, 2, 1])
        rt.dispatchFocus(false, at: 0.2)
        _ = rt.frame(at: 0.2)
        #expect(monitor.reads == [3, 3, 1])
        #expect(!monitor.windowOpen && !monitor.menuOpen && !request.isOpen())
        rt.dispatchFocus(true, at: 0.3)
        rt.update { model, tx in model.captureNext = true; Self.queue(&tx) }
        _ = rt.frame(at: 0.3)
        let old = try #require(rt.state.tracked)
        #expect(old.isOpen())
        let oldBuilds = monitor.reads[1]
        rt.update { _, tx in Self.queue(&tx) }
        _ = rt.frame(at: 0.4)
        #expect(monitor.reads[1] == oldBuilds + 1 && monitor.reads[2] == 1)
        #expect(monitor.windowOpen && !monitor.menuOpen && !old.isOpen())
        let active = try #require(rt.state.delivered.last)
        #expect(active.isOpen())
        try rt.resolvePopup("ok")
        #expect(!active.isOpen())
        _ = rt.frame(at: 0.5)
        #expect(!monitor.windowOpen)
        #expect(rt.state.picks == [nil, nil, "ok"])
    }

    @Test func orderedBatchAndCancellation() throws {
        let rt = runtime()
        rt.update { _, tx in Self.queue(&tx); Self.queue(&tx) }
        _ = rt.frame(at: 0.1)
        #expect(rt.state.delivered.count == 1 && rt.state.picks.isEmpty)
        let a = try #require(rt.state.delivered.first)
        rt.update { _, tx in tx.resolvePopupMenu("ok") }
        _ = rt.frame(at: 0.2)
        #expect(!a.isOpen())
        #expect(rt.state.delivered.count == 2 && rt.state.picks == ["ok"])
        let b = try #require(rt.state.delivered.last)
        rt.update { _, tx in Self.queue(&tx) }
        _ = rt.frame(at: 0.3)
        #expect(!b.isOpen())
        #expect(rt.state.delivered.count == 3 && rt.state.picks == ["ok", nil])
        rt.cancelPopups()
        rt.cancelPopups()
        #expect(rt.state.picks == ["ok", nil, nil])
        #expect(rt.state.delivered.allSatisfy { !$0.isOpen() })
        #expect(!rt.hasPopup)
    }

    @Test func modalPickClosesBeforeCommitAndSupportsSynchronousDismissal() throws {
        let rt = runtime(modal: true)
        rt.update { _, tx in Self.queue(&tx) }
        _ = rt.frame(at: 0.1)
        let request = try #require(rt.state.delivered.last)
        let item = try #require(rt.element(byKey: "pick"))
        let p = Vec2(item.rect[0] + 8, item.rect[1] + 8)
        rt.pointerDown(at: p, at: 0.2)
        _ = rt.frame(at: 0.21)
        rt.pointerUp(at: p, at: 0.22)
        #expect(!request.isOpen() && rt.state.picks.isEmpty)
        _ = rt.frame(at: 0.23)
        #expect(rt.state.picks == ["ok"])
        #expect(rt.element(byKey: "pick") == nil)
        rt.update { model, tx in model.closeInHook = true; Self.queue(&tx) }
        _ = rt.frame(at: 0.3)
        #expect(rt.state.observations.hookOpen)
        #expect(rt.state.delivered.last?.isOpen() == false)
        #expect(rt.element(byKey: "surface") == nil)
        #expect(rt.state.picks == ["ok", nil])
    }
}
