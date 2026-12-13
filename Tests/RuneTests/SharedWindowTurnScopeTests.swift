// crates/rune/src/runtime/shared_state/turn_scope_tests.rs
import Testing
@testable import Rune

@Suite("Per-window model scopes", .serialized)
struct SharedWindowTurnScopeTests {
    private struct UI {
        let key: String
        var presses = 0
        var keys = 0
        var polls = 0
        var events: [String] = []
    }

    private struct Model {
        var active: UI?
        var windows: [String: UI] = [:]
        var trace: [String] = []
        var deferClose = false
        var openAux = false

        mutating func enter(_ key: String?) {
            #expect(active == nil)
            let name = key ?? "nil"
            trace.append(">\(name)")
            active = windows.removeValue(forKey: name) ?? UI(key: name)
        }

        mutating func leave(_ key: String?) {
            let name = key ?? "nil"
            #expect(active?.key == name)
            trace.append("<\(name)")
            windows[name] = active
            active = nil
        }
    }

    private static func view(_ state: Model, _ cx: inout Cx<Model>) -> El<Model> {
        guard let ui = state.active else {
            Issue.record("Rendered without entering the scope")
            return el()
        }
        #expect(ui.key == (cx.windowKey ?? "nil"))
        return col().sizeFull().child(
            el().key("\(ui.key)-\(ui.presses)").size(100, 48)
                .onPress { state in state.active?.presses += 1 }
        )
    }

    private static func press(_ state: inout Model, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
        #expect(state.active?.key == tx.windowKey)
        state.active?.keys += 1
        return true
    }

    private static func primary() -> App<Model> {
        App(title: "Primary", size: Vec2(200, 120), state: Model(), view: view)
            .turnScopeWithKey(enter: { $0.enter($1) }, leave: { $0.leave($1) })
            .poll { state, _, tx in
                #expect(state.active?.key == (tx.windowKey ?? "nil"))
                state.active?.polls += 1
                if state.openAux {
                    state.openAux = false
                    tx.openSharedWindow(secondary("aux"))
                }
                return false
            }
            .onKey(press)
            .onFocus { state, focused, _ in state.active?.events.append("focus \(focused)") }
            .onVisibility { state, visible, _ in state.active?.events.append("visible \(visible)") }
    }

    private static func secondary(_ key: String) -> SharedWindowSpec<Model> {
        SharedWindowSpec(key, title: key, size: Vec2(200, 120), view: view)
            .onKey(press)
            .onCloseRequest { state, _ in
                state.active?.events.append("request")
                return state.deferClose ? .defer : .close
            }
            .onClose { state, _ in state.active?.events.append("close") }
    }

    private func exercise(_ rt: Runtime<Model>, _ name: String) throws {
        #expect(rt.state.active == nil)
        rt.frame(at: 0)
        #expect(rt.state.active == nil)
        let point = try #require(rt.find("\(name)-0"))
        rt.pointerDown(at: point, at: 0.01)
        #expect(rt.state.active == nil)
        rt.pointerUp(at: point, at: 0.02)
        #expect(rt.state.active == nil)
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0.03)
        rt.frame(at: 0.04)
        #expect(rt.state.active == nil)
        #expect(rt.find("\(name)-1") != nil)
        #expect(rt.state.windows[name]?.presses == 1)
        #expect(rt.state.windows[name]?.keys == 1)
    }

    @Test func primarySecondaryAndDeferredOpenAndClose() throws {
        var app = Self.primary()
        app.sharedWindow(Self.secondary("inspector"))
        let rt = app.headlessRuntime()
        try exercise(rt, "main")
        rt.windowFocus(true)
        rt.setLiveVisible(false)
        _ = rt.contentHeight()
        rt.update { state, tx in
            #expect(tx.windowKey == "main")
            state.active?.presses += 10
        }
        #expect(rt.state.active == nil)
        #expect(rt.state.windows["main"]?.presses == 11)
        #expect(rt.state.windows["main"]?.events == ["focus true", "visible false"])
        try rt.withWindow("inspector") { try exercise($0, "inspector") }
        #expect(rt.state.windows["inspector"]?.presses == 1)
        #expect(rt.state.windows["main"]?.presses == 11)
        rt.state.openAux = true
        rt.frame(at: 0.05)
        #expect(rt.sharedWindowKeys() == ["inspector", "aux"])
        rt.withWindow("aux") { window in
            window.frame(at: 0)
            #expect(window.find("aux-0") != nil)
            #expect(window.state.active == nil)
        }
        rt.state.deferClose = true
        #expect(!rt.requestCloseWindow("inspector"))
        rt.state.deferClose = false
        #expect(rt.requestCloseWindow("inspector"))
        #expect(rt.state.windows["inspector"]?.events == ["request", "request", "close"])
        rt.withWindow("aux") { window in
            window.update { _, tx in tx.closeWindow() }
            #expect(window.state.active == nil)
        }
        #expect(rt.sharedWindowKeys().isEmpty)
        #expect(rt.state.windows["aux"]?.events.last == "close")
        rt.state.trace.removeAll()
        rt.setWindowKey(nil)
        rt.frame(at: 0.06)
        #expect(rt.state.trace == [">nil", "<nil"])
        #expect(rt.state.active == nil)
    }

    @Test func onePairPerFrameForSimpleAndKeyedScopes() {
        var app = Self.primary()
        app.sharedWindow(Self.secondary("child"))
        let rt = app.headlessRuntime()
        rt.frame(at: 0)
        #expect(rt.state.windows["main"]?.polls == 1)
        rt.withWindow("child") { window in
            #expect(!window.isSharedStale)
            window.frame(at: 0)
            #expect(window.state.active == nil)
        }
        #expect(rt.state.trace == [">main", "<main", ">child", "<child"])
        #expect(!rt.isSharedStale)
        var simple = App(title: "Plain", state: Model()) { model, _ in
            #expect(model.active?.key == "plain")
            return el().sizeFull()
        }.turnScope(enter: { $0.enter("plain") }, leave: { $0.leave("plain") })
        simple.sharedWindow(SharedWindowSpec("sub", title: "Sub", size: Vec2(200, 120), view: simple.view))
        let plain = simple.headlessRuntime()
        plain.frame(at: 0)
        plain.withWindow("sub") { child in
            child.frame(at: 0)
            #expect(child.state.active == nil)
        }
        #expect(plain.state.trace == [">plain", "<plain", ">plain", "<plain"])
    }

    @Test func payloadDragBorrowsTheSourceThenTheTarget() throws {
        AppDragSessionStore.current.resetForTest()
        defer { AppDragSessionStore.current.resetForTest() }
        var app = App(title: "Source", size: Vec2(200, 120), state: Model()) { model, cx in
            #expect(model.active?.key == cx.windowKey)
            let card: El<Model> = el().key("card").size(80, 40)
                .onDragPayload { $0.active?.key == "main" ? DragPayload(42) : nil }
                .onPayloadDragStart { state, payload, _ in
                    state.active?.events.append("start \(payload.downcastRef(Int.self) ?? 0)")
                }
                .onPayloadDragEnd { state, outcome, _ in
                    state.active?.events.append(outcome == .dropped ? "dropped" : "cancelled")
                }
            return col().sizeFull().child(card)
        }.turnScopeWithKey(enter: { $0.enter($1) }, leave: { $0.leave($1) })
        let target = SharedWindowSpec<Model>("inspector", title: "Target", size: Vec2(200, 120)) { model, cx in
            #expect(model.active?.key == cx.windowKey)
            let zone: El<Model> = el().key("zone").size(160, 100)
                .acceptsPayload { state, _ in state.active?.key == "inspector" }
                .onPayloadHover { state, event, _ in
                    if event.entered() { state.active?.events.append("enter") }
                    if event.left() { state.active?.events.append("leave") }
                }
                .onPayloadDropAs(Int.self) { state, value, _, _ in
                    state.active?.events.append("drop \(value)")
                }
            return col().sizeFull().child(zone)
        }
        app.sharedWindow(target)
        let rt = app.headlessRuntime()
        rt.windowFocus(true)
        rt.frame(at: 0)
        rt.withWindow("inspector") { child in _ = child.frame(at: 0) }
        let card = try #require(rt.find("card"))
        rt.pointerDown(at: card, at: 0.01)
        rt.pointerMove(to: Vec2(card.x + 20, card.y), at: 0.02)
        rt.frame(at: 0.03)
        #expect(rt.state.active == nil)
        #expect(rt.isAppDragging())
        #expect(rt.state.windows["main"]?.events == ["start 42"])
        try rt.withWindow("inspector") { child in
            let point = try #require(child.find("zone"))
            child.pointerMove(to: point, at: 0.04)
            #expect(child.state.active == nil)
            child.frame(at: 0.05)
            child.pointerUp(at: point, at: 0.06)
            #expect(child.state.active == nil)
            child.frame(at: 0.07)
        }
        rt.frame(at: 0.08)
        #expect(rt.state.active == nil)
        #expect(rt.state.windows["main"]?.events == ["start 42", "dropped"])
        #expect(rt.state.windows["inspector"]?.events == ["enter", "drop 42", "leave"])
    }

    @Test func failureRecoveryAndThrowingCallbacksBalanceTheScope() {
        let rt = Self.primary().poll { state, _, _ in
            #expect(state.active?.key == "main")
            runePanic("failed poll")
            return true
        }.headlessRuntime()
        rt.recoverPanics(true)
        rt.onPanic { state, report, _ in
            state.active?.events.append(report.message)
        }
        rt.frame(at: 0)
        #expect(rt.state.active == nil)
        #expect(rt.state.windows["main"]?.events == ["failed poll"])
        #expect(rt.state.trace == [">main", "<main"])
        enum Failure: Error { case stop }
        #expect(throws: Failure.self) {
            try rt.withTurnRead { model in
                #expect(model.active?.key == "main")
                rt.setWindowKey("new-key")
                throw Failure.stop
            }
        }
        #expect(rt.state.active == nil)
        #expect(rt.state.trace.suffix(2) == [">main", "<main"])
    }

    @Test func specOverridesAppAndLegacyWrapperStillRuns() {
        var legacyCalls = 0
        let app = App(title: "Spec", size: Vec2(80, 40), state: Model(), view: Self.view)
            .turnScope { model, body in
                legacyCalls += 1
                body(&model)
            }
        let rt = app.makeRuntime()
        rt.update { _, _ in }
        #expect(legacyCalls == 1)
        let spec = AppWindowSpec(app: app, key: "spec")
            .turnScopeWithKey(enter: { $0.enter($1) }, leave: { $0.leave($1) })
        let host = Runtime(state: Model(), viewport: spec.appSpec.size, view: spec.appSpec.view)
        host.setWindowKey(spec.key)
        spec.configureRuntime?(host)
        host.update { model, _ in
            #expect(model.active?.key == "spec")
        }
        #expect(host.state.trace == [">spec", "<spec"])
        #expect(legacyCalls == 1)
    }
}
