import Foundation
import Rune
import RuneKit
import Testing

@MainActor
@Suite("Navigation stack live rendering and routing")
struct NavigationStackRuntimeTests {
    private enum Page: Equatable {
        case home, detail(Int), settings
    }

    private struct App {
        var nav = NavigationStackState(Page.home)
        var popped: [Page] = []
        var direction = Direction.ltr
        var trailingTaps = 0
        var reduced = false
        var hideBar = false
        var manual = false
        var manualBacks = 0
        var pointerSwipe = false
        var escapePops = true
        var edge: SwipeEdge?
    }

    private final class Driver {
        let rt: Runtime<App>
        var now = 0.0

        init(_ page: Page = .home, configure: (inout App) -> Void = { _ in }) {
            var model = App()
            if page != .home {
                model.nav.push(page)
                model.nav.settle()
            }
            configure(&model)
            rt = Runtime(state: model, viewport: Vec2(400, 700), pixelScale: 1, systemDark: true) { s, cx in
                let kit = Kit.neutral(dark: true)
                var stack = NavigationStack("nav", s.nav).withCx(cx).label("App navigation")
                    .direction(s.direction).pointerEdgeSwipe(s.pointerSwipe).escapePops(s.escapePops)
                    .page { id in
                        switch id {
                        case .home:
                            return NavigationPage("home", "Home", col().key("home-content").child(text("Welcome home")))
                                .trailing(Button<App>(key: "home-add", "Add")
                                    .onPress { $0.trailingTaps += 1 }.build(kit))
                        case let .detail(n):
                            return NavigationPage("detail-\(n)", "Item \(n)",
                                                  col().key("detail-\(n)-content").child(text("Detail body \(n)")))
                                .backLabel("Home").hideBar(s.hideBar)
                        case .settings:
                            return NavigationPage("settings", "Settings",
                                                  col().key("settings-content").child(text("Preferences")))
                        }
                    }
                if s.reduced { stack = stack.reducedMotion() }
                if let edge = s.edge { stack = stack.swipeEdge(edge) }
                if s.manual {
                    stack = stack.onBack { app, _ in
                        if app.nav.pop() != nil { app.manualBacks += 1 }
                    }
                } else {
                    stack = stack.bind(\App.nav).onPop { app, removed, _ in app.popped.append(removed) }
                }
                return stack.build(kit)
            }
            rt.checkLiveOnly(false)
            rt.frame(at: 0)
            rt.settleAll()
            step()
        }

        func step(_ amount: Double = 1.0 / 60.0) {
            now += amount
            rt.frame(at: now)
        }

        func push(_ pages: [Page]) {
            rt.update(at: now) { app, tx in
                for page in pages { app.nav.pushAt(page, now: tx.clock) }
            }
            step()
        }

        func touch(_ x: Float) { rt.touchDown(id: 1, at: Vec2(x, 300), time: now) }
        func move(_ x: Float, after dt: Double) {
            now += dt
            rt.touchMove(id: 1, at: Vec2(x, 300), time: now)
            rt.frame(at: now)
        }
        func end(_ x: Float, after dt: Double, cancelled: Bool = false) {
            now += dt
            rt.touchUp(id: 1, at: Vec2(x, 300), time: now, cancelled: cancelled)
            rt.frame(at: now)
        }
        func tap(_ key: String) throws {
            let r = try #require(rt.presented(key)).rect
            let p = Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
            rt.pointerDown(at: p, at: now)
            rt.pointerUp(at: p, at: now)
            step()
        }
        func key(_ key: Key, mods: Mods = .none) {
            _ = rt.keyDown(.init(key: key, mods: mods), at: now)
            step()
        }

        func a11y(_ key: String) throws -> [String: Any]? {
            let data = Data(rt.accessibilityJSON(pretty: false).utf8)
            let raw = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            func find(_ node: [String: Any]) -> [String: Any]? {
                if node["key"] as? String == key { return node }
                for child in node["children"] as? [[String: Any]] ?? [] {
                    if let match = find(child) { return match }
                }
                return nil
            }
            return find(raw)
        }
    }

    @Test func pushAndBackWithSafeAreaAndOnlyActivePageInAccessibility() throws {
        let d = Driver()
        d.rt.setSafeArea(top: 59, right: 12, bottom: 34, left: 16)
        d.step()
        d.rt.settleAll()
        d.step()
        let root = try #require(try d.a11y("nav"))
        #expect(root["role"] as? String == "navigation")
        #expect(root["name"] as? String == "App navigation")
        let title = try #require(try d.a11y("nav-title"))
        #expect(title["role"] as? String == "heading" && title["name"] as? String == "Home")
        #expect(try d.a11y("nav-back") == nil)
        #expect(try d.a11y("home-add") != nil)
        let rect = try #require(d.rt.presented("nav-bar")).rect
        #expect(rect[3] >= 59 + navBarHeight - 0.5)
        try d.tap("home-add")
        #expect(d.rt.state.trailingTaps == 1)
        d.push([.detail(42)])
        #expect(try d.a11y("nav-title")?["name"] as? String == "Item 42")
        let back = try #require(try d.a11y("nav-back"))
        #expect(back["role"] as? String == "button" && back["name"] as? String == "Home")
        #expect(try d.a11y("nav-underlay-title") == nil)
        d.rt.update(at: d.now) { app, _ in app.nav.poll(10) }
        d.step(1)
        d.rt.settleAll()
        d.step()
        try d.tap("nav-back")
        #expect(d.rt.state.nav.entries == [.home])
        #expect(d.rt.state.popped == [.detail(42)])
        #expect(try d.a11y("nav-title")?["name"] as? String == "Home")
        #expect(try d.a11y("nav-back") == nil)
    }

    @Test func escapeAndBrowserBackRouteThroughCorrectPage() {
        let d = Driver { $0.nav.setReducedMotion(true) }
        d.key(.escape)
        #expect(d.rt.state.popped.isEmpty)
        d.push([.detail(1), .settings])
        #expect(d.rt.state.nav.depth == 3)
        d.key(.escape)
        #expect(d.rt.state.nav.entries == [.home, .detail(1)])
        #expect(d.rt.state.popped == [.settings])
        d.rt.update(at: d.now) { _, tx in tx.focus("nav-back") }
        d.step()
        d.key(.browserBack, mods: Mods(shift: true))
        #expect(d.rt.state.nav.depth == 2)
        d.key(.browserBack)
        #expect(d.rt.state.nav.entries == [.home])
        #expect(d.rt.state.popped == [.settings, .detail(1)])
    }

    @Test func partialSlowSwipeMovesOnlyLiveOffsetsAndCancels() throws {
        let d = Driver(.detail(9))
        d.touch(6)
        d.move(30, after: 0.2)
        try #require(d.rt.state.nav.isSwiping)
        let commits = d.rt.commitCount
        d.move(56, after: 0.2)
        d.move(86, after: 0.2)
        #expect(d.rt.commitCount == commits)
        #expect(abs(d.rt.state.nav.swipeProgress - 0.2) < 0.02)
        let front = try #require(d.rt.presented("nav-page-detail-9")).rect
        #expect(abs(front[0] - 80) < 1)
        #expect(d.rt.liveOnlyWarnings.isEmpty)
        #expect(try d.a11y("nav-underlay-title") == nil)
        d.end(86, after: 0.2)
        #expect(d.rt.state.nav.entries == [.home, .detail(9)])
        #expect(d.rt.state.popped.isEmpty)
        guard case .cancellingSwipe = d.rt.state.nav.phase else {
            Issue.record("A short, slow gesture must settle back")
            return
        }
        d.rt.update(at: d.now) { app, _ in app.nav.poll(10) }
        #expect(d.rt.state.nav.phase.isIdle)
    }

    @Test func thresholdAndFlickCommitPopAndHideDepartingPage() throws {
        for fast in [true, false] {
            let page: Page = fast ? .settings : .detail(5)
            let d = Driver(page)
            d.touch(4)
            d.move(fast ? 24 : 104, after: fast ? 0.016 : 0.4)
            d.move(fast ? 84 : 204, after: fast ? 0.016 : 0.4)
            d.end(fast ? 84 : 204, after: fast ? 0.016 : 0.2)
            #expect(d.rt.state.nav.entries == [.home])
            #expect(d.rt.state.popped == [page])
            #expect(try d.a11y("nav-title")?["name"] as? String == "Home")
            #expect(try d.a11y("nav-departing-title") == nil)
        }
    }

    @Test func rootDragAndCancelledSwipeAreHarmless() {
        for page in [Page.home, .settings] {
            let d = Driver(page)
            d.touch(4)
            d.move(220, after: 0.05)
            #expect(d.rt.state.nav.isSwiping == (page == .settings))
            d.end(220, after: 0.05, cancelled: true)
            #expect(d.rt.state.nav.top == page)
            #expect(d.rt.state.popped.isEmpty)
        }
    }

    @Test func rtlSwipesFromRightAndReducedMotionSuppressesTransition() throws {
        let d = Driver(.settings) { $0.direction = .rtl; $0.reduced = true }
        d.touch(395)
        d.move(300, after: 0.2)
        #expect(d.rt.state.nav.isSwiping)
        d.move(180, after: 0.2)
        let x = try #require(d.rt.presented("nav-page-settings")).rect[0]
        #expect(abs(x + 215) < 1)
        d.end(180, after: 0.1)
        #expect(d.rt.state.nav.entries == [.home])
        #expect(d.rt.state.nav.phase.isIdle)
    }

    @Test func manualCallbackHandlesButtonAndSwipeWithoutBinding() throws {
        let d = Driver(.detail(1)) { $0.manual = true; $0.nav.setReducedMotion(true) }
        try d.tap("nav-back")
        #expect(d.rt.state.manualBacks == 1)
        #expect(d.rt.state.nav.top == .home)
        d.push([.settings])
        d.touch(4)
        d.move(185, after: 0.3)
        d.end(185, after: 0.1)
        #expect(d.rt.state.manualBacks == 2)
        #expect(d.rt.state.nav.top == .home)
    }

    @Test func hiddenBarAndCustomEdgeStillSupportSwipe() throws {
        let d = Driver(.detail(1)) { $0.hideBar = true; $0.edge = .right; $0.escapePops = false }
        #expect(try d.a11y("nav-bar") == nil)
        #expect(try d.a11y("nav-back") == nil)
        d.key(.escape)
        #expect(d.rt.state.nav.top == .detail(1))
        d.touch(396)
        d.move(200, after: 0.3)
        d.end(200, after: 0.1)
        #expect(d.rt.state.nav.entries == [.home])
    }

    @Test func pointerStripUsesFullViewportTravel() throws {
        let d = Driver(.settings) { $0.pointerSwipe = true }
        let width = try #require(d.rt.presented("nav-edge-strip")).rect[2]
        #expect(abs(width - 24) < 0.5)
        d.rt.pointerDown(at: Vec2(5, 300), at: d.now)
        d.step()
        d.rt.pointerMove(to: Vec2(85, 300), at: d.now + 0.4)
        d.step(0.4)
        #expect(abs(d.rt.state.nav.swipeProgress - 0.2) < 0.001)
        d.rt.pointerUp(at: Vec2(85, 300), at: d.now + 0.2)
        d.step(0.2)
        #expect(d.rt.state.nav.top == .settings)
        #expect(d.rt.state.popped.isEmpty)
    }
}
