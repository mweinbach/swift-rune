import Testing
@testable import Rune

@Suite("Inline link focus notifications")
struct LinkFocusNotificationTests {
    private struct Event {
        var owner: String
        var link: String?
        var rect: [Float]?
        var txRect: [Float]?
        var focused: String?
        var visible: Bool
    }

    private struct Model {
        var events = [Event]()
        var activation: [Float]?
        var mode = 0
        var revision = "v1"
        var handler = true
        var live = false
    }

    private static func view(_ state: Model, _ cx: inout Cx<Model>) -> El<Model> {
        cx.noFocusRescue()
        let name = state.revision
        var root: El<Model> = col().p(6).size(320, 240)
        if state.mode != 1 {
            var label: El<Model> = text("Alpha Beta Gamma").key("first").size(224, 30)
                .disabled(state.mode == 2).inert(state.mode == 3)
                .onLink { model, _, tx in model.activation = tx.linkRect() }
            if state.mode != 4 {
                label = label.link(TextLink(0..<5, id: "alpha"))
                    .link(TextLink(6..<10, id: "beta"))
                    .link(TextLink(11..<16, id: "gamma"))
            }
            if state.handler {
                label = label.onLinkFocus { model, link, rect, tx in
                    model.events.append(Event(owner: name, link: link, rect: rect, txRect: tx.linkRect(),
                                              focused: tx.focused(), visible: tx.focusVisible()))
                    if model.live { tx.liveOnly() }
                }
            }
            root = root.child(label)
        }
        let erased = LinkFocusHandler { (model: inout Model, link: String?, rect: [Float]?, tx: inout Tx) in
            model.events.append(Event(owner: "second", link: link, rect: rect, txRect: tx.linkRect(),
                                      focused: tx.focused(), visible: tx.focusVisible()))
        }
        return root.child(text("A second link with many words").key("second").size(82, 160)
            .wrap(.wrap).link(TextLink(0..<29, id: "wrapped")).onLink { _, _ in }
            .onLinkFocusHandler(erased))
            .child(el().focusable().key("end").size(40, 24))
    }

    private func make(_ model: Model = Model(), native: Bool = false) -> Runtime<Model> {
        let rt = Runtime(state: model, viewport: Vec2(320, 240), pixelScale: 2, view: Self.view)
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        return rt
    }

    private func commit(_ rt: Runtime<Model>, _ change: (inout Model, inout Tx) -> Void) {
        let now = rt.currentTime + 0.01
        rt.update(at: now) { model, tx in tx.instant(); change(&model, &tx) }
        _ = rt.frame(at: now)
    }

    @Test(arguments: [false, true])
    func consecutiveLinksStayInsideOneOwner(_ native: Bool) throws {
        let rt = make(native: native)
        func press(_ key: Key, backward: Bool = false) {
            let now = rt.currentTime + 0.02
            _ = rt.keyDown(KeyEvent(key: key, mods: Mods(shift: backward)), at: now)
            if native { _ = rt.renderFrame(at: now) } else { _ = rt.frame(at: now) }
        }
        #expect(rt.state.events.isEmpty)
        press(.tab)
        let first = try #require(rt.state.events.first)
        #expect(first.link == "alpha")
        #expect(first.visible && first.txRect == nil && first.focused == first.link)
        #expect(first.rect != nil)
        press(.enter)
        #expect(rt.state.activation == first.rect)
        press(.tab)
        press(.tab)
        press(.tab)
        #expect(rt.state.events.map(\.link) == ["alpha", "beta", "gamma", nil, "wrapped"])
        let path = try #require(rt.focusedPath)
        let rects = try #require(rt.linkBoxesByPath[path]?.first?.windowRects)
        try #require(rects.count > 1)
        let line = rects[0]
        #expect(rt.state.events.last?.rect == [line.x, line.y, line.z, line.w])
        #expect(rt.state.events[3].owner == "v1" && rt.state.events[3].rect == nil)
        #expect(rt.state.events[3].focused == "wrapped")
        press(.tab, backward: true)
        #expect(rt.state.events.suffix(2).map(\.link) == [nil, "gamma"])
        press(.tab, backward: true)
        #expect(rt.state.events.last?.link == "beta")
    }

    @Test func explicitAndReaderFocus() {
        let rt = make()
        commit(rt) { _, tx in tx.focus("beta", ring: true) }
        commit(rt) { _, tx in tx.focus("gamma", ring: false) }
        commit(rt) { _, tx in tx.focus("gamma", ring: true) }
        commit(rt) { _, tx in tx.blur() }
        #expect(rt.state.events.map(\.link) == ["beta", "gamma", nil])
        #expect(rt.state.events.map(\.visible).prefix(2) == [true, false])
        #expect(rt.accessibilityAction("beta", .focus, at: 0.1))
        #expect(rt.accessibilityAction("gamma", .focus, at: 0.11))
        #expect(rt.state.events.map(\.link) == ["beta", "gamma", nil, "beta", "gamma"])
    }

    @Test(arguments: [1, 2, 3, 4])
    func leaveUsesTheLatestInstalledHandler(_ mode: Int) {
        let rt = make()
        commit(rt) { _, tx in tx.focus("beta") }
        commit(rt) { model, _ in model.revision = "v2" }
        commit(rt) { model, _ in model.mode = mode }
        commit(rt) { _, _ in }
        #expect(rt.state.events.map(\.link) == ["beta", nil])
        #expect(rt.state.events.map(\.owner) == ["v1", "v2"])
    }

    @Test func focusAtMountAndLiveOnly() throws {
        let rt = make(Model(mode: 1, live: true))
        let commits = rt.viewCommitCount
        commit(rt) { model, tx in model.mode = 0; tx.focus("beta") }
        let event = try #require(rt.state.events.first)
        let path = try #require(rt.focusedPath)
        #expect(event.link == "beta")
        let line = try #require(rt.firstLinkLineRect(atPath: path, linkIndex: 1))
        let rect = try #require(event.rect)
        #expect(zip(rect, line).allSatisfy { abs($0 - $1) < 0.6 })
        #expect(rt.viewCommitCount == commits + 1)
        let silent = make(Model(handler: false))
        _ = silent.keyDown(KeyEvent(key: .tab), at: 0.01)
        _ = silent.keyDown(KeyEvent(key: .tab), at: 0.02)
        #expect(silent.sync2921.reportedLinkFocus == nil)
    }
}
