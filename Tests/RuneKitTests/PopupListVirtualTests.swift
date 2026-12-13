import Rune
import RuneKit
import Testing

@MainActor
@Suite("Virtual popup lists and hover delivery")
struct PopupListVirtualTests {
    private final class Counts {
        var views = 0
        var rows = 0
        var active: [Int] = []
        var hovered: [Int?] = []
    }
    private struct App {
        var active: Int?
        var count = 2_000
        var open = true
        var keyed = false
        var embedded = false
        var observe = false
        var quiet = false
        var pass = false
        var conditional = false
        var caller = false
        var swap = 0
        var actions: [String] = []
    }

    private final class Driver {
        let rt: Runtime<App>
        let counts: Counts
        var time = 0.0
        init(_ configure: (inout App) -> Void = { _ in }) {
            let counts = Counts()
            self.counts = counts
            var app = App()
            configure(&app)
            rt = Runtime(state: app, viewport: Vec2(460, 420)) { s, cx in
                counts.views += 1
                let kit = Kit.neutral(dark: true)
                let item: (Int) -> PopupItem<App> = { index in
                    counts.rows += 1
                    return PopupItem("entity-\(index)", "Entity \(index)").disabled(index == 1)
                }
                var list = PopupList<App>("pick", anchor: "anchor")
                    .side(.bottom).align(.start).width(200).open(s.open)
                    .item(PopupItem("old", "Old"))
                list = s.keyed
                    ? list.fromCountKeyed(s.count, id: { "k-\($0)" }, item)
                    : list.fromCount(s.count, item)
                if s.swap == 1 { list = list.items([PopupItem("eager", "Eager")]) }
                if s.swap == 2 { list = list.item(PopupItem("single", "Single")) }
                if s.observe {
                    let quiet = s.quiet
                    list = list.onActiveTx { _, index, tx in
                        counts.active.append(index)
                        if quiet { tx.liveOnly() }
                    }.onHoverChangeTx { _, index, tx in
                        counts.hovered.append(index)
                        if quiet { tx.liveOnly() }
                    }
                }
                list = list.label("Suggestions").active(s.active)
                    .onChoose { state, id, _ in state.actions.append(id) }
                    .nonBlockingDismiss(s.pass)
                    .onOutsidePress { state, button, point, _ in
                        state.actions.append(button == .primary ? "primary" : "other")
                        if state.conditional && point.windowY > 300 { state.open = false }
                    }
                if !s.conditional {
                    list = list.onClose { state in
                        state.open = false
                        state.actions.append("close")
                    }
                }
                var layer: [El<App>] = []
                if s.embedded { return col().sizeFull().p(20).child(list.buildList(kit: kit, cx: cx)) }
                list.build(kit: kit, layer: &layer, cx: cx)
                if s.caller && !layer.isEmpty {
                    layer[layer.count - 1] = layer[layer.count - 1].onAnyPress { app, _, p, _ in
                        app.actions.append(p.x >= 0 && p.x <= p.w && p.y >= 0 && p.y <= p.h ? "inside" : "outside")
                    }
                }
                let body: El<App> = col().sizeFull()
                    .child(el().key("anchor").absolute(x: 20, y: 20).size(80, 24))
                    .child(row().key("toolbar").label("Toolbar").absolute(x: 300, y: 40).size(80, 30)
                        .onClick { $0.actions.append("toolbar") })
                return root(body, layer)
            }
            settle()
        }
        func settle() {
            // Let scheduled work settle naturally. Runtime.settleAll requests
            // a fresh view commit, which would mask extra builds on hover.
            for _ in 0..<14 {
                rt.frame(at: time)
                time += 1 / 60
            }
        }
        func update(_ change: (inout App) -> Void) {
            rt.update(at: time) { app, _ in change(&app) }
            settle()
        }
        func element(_ key: String) -> ElementInfo? {
            rt.elements().first { $0.key == key && !$0.exiting }
        }
        func get(_ key: String) throws -> ElementInfo {
            try #require(element(key), "Missing \(key)")
        }
        func center(_ key: String) throws -> Vec2 {
            let r = try get(key).rect
            return Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
        }
        func click(_ point: Vec2, button: PointerButton = .primary) {
            rt.pointerDown(at: point, button: button, at: time)
            rt.pointerUp(at: point, button: button, at: time)
            settle()
        }
        func click(_ key: String) throws { click(try center(key)) }
        func move(_ point: Vec2) {
            rt.pointerMove(to: point, at: time)
            settle()
        }
        func move(_ row: Int) throws { move(try center("pick-option-\(row)")) }
        func wheel(_ point: Vec2) {
            rt.wheel(WheelEvent(dx: 0, dy: -140), at: point, now: time)
            settle()
        }
    }

    @Test func indexKeysDeliverOriginalIDsAndDistantActivationSeeksWithoutFullBuild() throws {
        for keyed in [false, true] {
            let d = Driver { $0.keyed = keyed }
            let prefix = keyed ? "pick-option-k-" : "pick-option-"
            d.counts.rows = 0
            d.update { $0.active = nil }
            #expect((1...27).contains(d.counts.rows))
            #expect(try d.get(prefix + "0").label == "Entity 0")
            #expect(d.element("pick-option-old") == nil)
            try d.click(prefix + "2")
            #expect(d.rt.state.actions == ["entity-2"])
            d.update { $0.active = 1 }
            #expect(try d.get(prefix + "1").itemSelected == false)
            d.counts.rows = 0
            d.update { $0.active = 800 }
            let far = try d.get(prefix + "800")
            #expect(far.itemSelected && far.visible[3] == far.rect[3])
            #expect(far.label == "Entity 800")
            #expect(d.counts.rows < 250)
            d.counts.rows = 0
            d.update { $0.count = 0 }
            #expect(d.counts.rows == 0)
            #expect(try d.get("empty").opacity == 1)
        }
    }

    @Test func itemAndItemsReplaceAnIndexedSource() throws {
        let d = Driver { $0.count = 3 }
        _ = try d.get("pick-option-0")
        d.update { $0.swap = 1 }
        _ = try d.get("pick-option-eager")
        #expect(d.element("pick-option-0") == nil)
        d.update { $0.swap = 2 }
        _ = try d.get("pick-option-single")
        #expect(d.element("pick-option-0") == nil)
    }

    @Test func movingBetweenDisabledAndEnabledRowsDeliversOrderedChanges() throws {
        for embedded in [false, true] {
            let d = Driver { $0.count = 4; $0.observe = true; $0.embedded = embedded }
            try d.move(0)
            try d.move(2)
            try d.move(1)
            try d.move(3)
            d.move(Vec2(450, 390))
            #expect(d.counts.active == [0, 2, 3])
            #expect(d.counts.hovered == [0, 2, nil, 3, nil])
            if !embedded {
                d.counts.hovered = []
                try d.move(0)
                d.update { $0.open = false }
                #expect(d.counts.hovered == [0, nil])
            }
        }
    }

    @Test func scrollingUnderThePointerDoesNotChangeOwnerSelection() throws {
        let d = Driver { $0.count = 100; $0.observe = true }
        d.rt.checkLiveOnly(false)
        let point = try d.center("pick-option-0")
        d.move(point)
        #expect(d.counts.active == [0] && d.counts.hovered == [0])
        let moved = Vec2(point.x + 1, point.y)
        d.move(moved)
        let built = d.counts.views
        let skipped = d.rt.liveOnlyEvents
        d.wheel(moved)
        #expect(d.rt.scrollOffset(forKey: "pick-viewport").y > 0)
        #expect(d.counts.active == [0] && d.counts.hovered == [0])
        #expect(d.rt.liveOnlyEvents > skipped)
        #expect(d.counts.views == built)
        try d.move(7)
        #expect(d.counts.active == [0, 7])
        d.move(Vec2(450, 390))
        #expect(d.counts.hovered == [0, 7, nil])
    }

    @Test func defaultHoverAndWheelStayWithinThePaintPass() throws {
        let d = Driver { $0.count = 40; $0.active = 0 }
        let built = d.counts.views
        d.rt.checkLiveOnly(false)
        for index in [0, 1, 2, 3, 4, 5, 1, 0] {
            d.rt.pointerMove(to: try d.center("pick-option-\(index)"), at: d.time)
            d.rt.frame(at: d.time)
            d.time += 1 / 60
        }
        d.rt.pointerMove(to: Vec2(400, 390), at: d.time)
        d.rt.frame(at: d.time)
        #expect(d.counts.views == built)
        let point = try d.center("pick-option-1")
        d.rt.pointerMove(to: point, at: d.time)
        d.wheel(point)
        #expect(d.rt.scrollOffset(forKey: "pick-viewport").y > 10)
        #expect(d.counts.views == built)
    }

    @Test func defaultAndLiveOnlyHoverAvoidNewViewBuilds() throws {
        for observe in [false, true] {
            let d = Driver { $0.count = 100; $0.observe = observe; $0.quiet = true; $0.active = 3 }
            // Verify callback-driven commits separately from the debug-only
            // stale-view probe, which intentionally requests a rebuild.
            d.rt.checkLiveOnly(false)
            let built = d.counts.views
            try d.move(0)
            try d.move(3)
            try d.move(1)
            d.move(Vec2(450, 390))
            try d.move(0)
            #expect(d.counts.views == built)
            if observe {
                #expect(d.counts.active == [0, 3, 0])
                #expect(d.counts.hovered == [0, 3, nil, nil, 0])
            }
            d.rt.checkLiveOnly(true)
            try d.move(2)
            try d.move(4)
            #expect(d.rt.liveOnlyWarnings.isEmpty)
            let active = try d.get("pick-option-3")
            #expect(active.itemSelected)
        }
    }

    @Test func outsideObservationRespectsCallerAndChoiceOrder() throws {
        let blocking = Driver { $0.count = 3 }
        _ = try blocking.get("pick-scrim")
        try blocking.click("toolbar")
        #expect(blocking.rt.state.actions == ["close"])
        let d = Driver { $0.count = 3; $0.pass = true; $0.caller = true }
        #expect(d.element("pick-scrim") == nil)
        let content = try d.get("pick-content").rect
        #expect(try d.get("dismiss-observer").rect == content)
        try d.click("pick-option-0")
        #expect(d.rt.state.actions == ["inside", "entity-0"])
        #expect(d.rt.state.open)
        d.update { $0.actions = [] }
        try d.click("toolbar")
        #expect(d.rt.state.actions == ["outside", "primary", "close", "toolbar"])
        #expect(!d.rt.state.open)
        let conditional = Driver { $0.count = 3; $0.pass = true; $0.conditional = true }
        try conditional.click("toolbar")
        #expect(conditional.rt.state.open)
        #expect(conditional.rt.state.actions == ["primary", "toolbar"])
        conditional.click(Vec2(410, 350), button: .secondary)
        #expect(!conditional.rt.state.open)
        #expect(conditional.rt.state.actions == ["primary", "toolbar", "other"])
    }

    @Test func namedBoundaryFlipsAtPaneEdge() throws {
        struct Model { var pane: String? }
        let rt = Runtime(state: Model(), viewport: Vec2(800, 600)) { state, cx in
            let kit = Kit.neutral(dark: true)
            let pane: El<Model> = el().key("pane").absolute(x: 100, y: 0).size(400, 600)
                .child(el().key("anchor").absolute(x: 300, y: 100).size(80, 30))
            var list = PopupList<Model>("pick", anchor: "anchor")
                .side(.right).align(.start).gutter(8).width(220)
                .items([PopupItem("a", "Alpha"), PopupItem("b", "Beta")])
            if let key = state.pane { list = list.boundary("pane").boundary(key) }
            var layer: [El<Model>] = []
            list.build(kit: kit, layer: &layer, cx: cx)
            return root(col().sizeFull().child(pane), layer)
        }
        var time = 0.0
        func rect(_ pane: String?) throws -> [Float] {
            rt.update(at: time) { state, _ in state.pane = pane }
            for _ in 0..<4 {
                time += 1 / 60
                rt.frame(at: time)
                rt.settleAll()
            }
            return try #require(rt.elements().first { $0.key == "pick-content" && !$0.exiting }).rect
        }
        #expect(try rect(nil)[0] >= 480)
        let left = try rect("pane")
        #expect(left[0] >= 107.5 && left[0] + left[2] <= 400)
        #expect(try rect("")[0] >= 480)
        #expect(try rect("missing")[0] >= 480)
    }
}
