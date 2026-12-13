// rune-kit-core/src/shell/navigation_stack_tests.rs
import Foundation
import Testing
@testable import Rune
import RuneKit

@MainActor
@Suite("Navigation focus and live announcements")
struct NavigationFocusTests {
    private enum Route: Equatable {
        case home, item(Int), settings, form, hidden, mid, top
    }

    private struct App {
        var nav = NavigationStackState(Route.home)
        var override = false
        var initial: String?
        var midReturn: String?
        var disableTargets = false
        var hideBar = false
    }

    private typealias Stack = NavigationStack<App, Route>

    private final class Driver {
        let rt: Runtime<App>
        var now = 0.0

        init(reduced: Bool = false) {
            var app = App()
            app.nav.setReducedMotion(reduced)
            rt = Runtime(state: app, viewport: Vec2(400, 700)) { app, cx in
                let k = Kit.neutral(dark: true)
                func button(_ key: String, disabled: Bool = false) -> El<App> {
                    Button<App>(key: key, key).disabled(disabled).onPress { _ in }.build(k)
                }
                return Stack("nav", app.nav).withCx(cx).page { route in
                    switch route {
                    case .home:
                        let form = Button<App>(key: "open-form", "Open form").onPress { app, tx in
                            Stack.push(&app.nav, id: .form, tx: &tx)
                        }.build(k)
                        let content: El<App> = col().wFull().children([
                            button("home-add"), form, button("root-alt"),
                            button("open-mid", disabled: app.disableTargets),
                            button("root-init", disabled: app.disableTargets)
                        ])
                        var page = NavigationPage("home", "Home", content).hideBar(app.hideBar)
                        if let initial = app.initial { page = page.initialFocus(initial) }
                        return page
                    case .item(let n):
                        return NavigationPage("item-\(n)", "Item \(n)", text("Detail view"))
                    case .settings:
                        return NavigationPage("settings", "Settings", text("Preferences"))
                    case .form:
                        return NavigationPage("form", "Form", button("form-submit"))
                            .initialFocus("form-submit").focusReturn("open-form")
                    case .hidden:
                        return NavigationPage("hidden", "Full Screen", text("Immersive view")).hideBar()
                    case .mid:
                        var page = NavigationPage("mid", "Middle", button("open-top"))
                        if let target = app.midReturn { page = page.focusReturn(target) }
                        return page
                    case .top:
                        return NavigationPage("top", "Top", button("top-btn")).focusReturn("open-top")
                    }
                }
                .bind(\App.nav)
                .onPop { state, _, tx in
                    if state.override { tx.focus("root-alt", ring: true) }
                }
                .build(k)
            }
            frame()
        }

        func frame(_ count: Int = 1) {
            for _ in 0..<count {
                now += 1.0 / 60
                rt.frame(at: now)
            }
        }
        func update(_ f: (inout App, inout Tx) -> Void) {
            rt.update(at: now, f)
            frame()
        }
        func press(_ key: Key) {
            _ = rt.keyDown(.init(key: key, mods: .none), at: now)
            frame()
        }
        func click(_ key: String) throws {
            let rect = try #require(rt.presented(key)).rect
            let p = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
            rt.pointerDown(at: p, at: now)
            rt.pointerUp(at: p, at: now)
            frame()
        }
        func swipe(_ end: Float, id: UInt64) {
            rt.touchDown(id: id, at: Vec2(5, 320), time: now)
            now += 0.4
            rt.touchMove(id: id, at: Vec2(end, 320), time: now)
            rt.frame(at: now)
            now += 0.2
            rt.touchUp(id: id, at: Vec2(end, 320), time: now)
            rt.frame(at: now)
        }
        var announcements: [String] {
            var all: [String] = []
            func collect(_ node: AccessibilityNode) {
                if node.liveRegion == .polite, let label = node.label { all.append(label) }
                for child in node.children { collect(child) }
            }
            collect(rt.accessibilityTree())
            return all
        }
        var latest: String? {
            announcements.first?.trimmingCharacters(in: CharacterSet(charactersIn: "\u{200B}"))
        }
        func check(_ key: String, _ scope: String, ring: Bool? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let actual = rt.presentedFocusKey()
            #expect(actual == key, "Focused \(actual ?? "<nothing>"), expected \(key)", sourceLocation: sourceLocation)
            let focused = try #require(rt.elements().first { $0.focused && !$0.exiting }, sourceLocation: sourceLocation)
            #expect(focused.path.contains("nav-page-\(scope)"), sourceLocation: sourceLocation)
            #expect(!focused.inert, sourceLocation: sourceLocation)
            if let ring { #expect(focused.focusVisible == ring, sourceLocation: sourceLocation) }
        }
    }

    @Test func activePageAnnouncesOnceAndSteadyFramesKeepUserFocus() throws {
        let d = Driver()
        #expect(d.announcements.isEmpty)
        d.update { _, tx in tx.focus("home-add", ring: true) }
        try d.check("home-add", "home", ring: true)
        d.update { app, tx in app.nav.pushAt(.item(42), now: tx.clock) }
        try d.check("nav-title", "item-42", ring: true)
        #expect(d.latest == "Item 42")
        let after = d.announcements
        d.update { _, tx in tx.focus("nav-back", ring: true) }
        d.update { app, _ in _ = app.nav.poll(10) }
        d.rt.settleAll()
        d.frame(3)
        try d.check("nav-back", "item-42", ring: true)
        #expect(d.announcements == after)
        try d.click("nav-back")
        #expect(d.rt.state.nav.entries == [.home])
        try d.check("nav-title", "home")
        #expect(d.latest == "Home")
    }

    @Test func keyboardAndSwipePopsRestorePageFocus() throws {
        let d = Driver(reduced: true)
        d.update { app, tx in
            Stack.push(&app.nav, id: .item(1), tx: &tx)
            Stack.push(&app.nav, id: .settings, tx: &tx)
        }
        try d.check("nav-title", "settings")
        #expect(d.latest == "Settings")
        d.press(.escape)
        try d.check("nav-title", "item-1", ring: true)
        #expect(d.latest == "Item 1")
        d.press(.browserBack)
        try d.check("nav-title", "home", ring: true)
        #expect(d.latest == "Home")
        d.update { app, tx in Stack.push(&app.nav, id: .item(7), tx: &tx) }
        #expect(d.latest == "Item 7")
        d.update { _, tx in tx.focus("nav-back", ring: true) }
        let before = d.announcements
        d.swipe(40, id: 1)
        try d.check("nav-back", "item-7")
        #expect(d.announcements == before)
        d.swipe(210, id: 2)
        #expect(d.rt.state.nav.entries == [.home])
        try d.check("nav-title", "home")
        #expect(d.latest == "Home")
    }

    @Test func initialFocusOpenerHiddenBarAndExplicitPopFocus() throws {
        let d = Driver(reduced: true)
        try d.click("open-form")
        try d.check("form-submit", "form")
        #expect(d.latest == "Form")
        d.press(.escape)
        try d.check("open-form", "home")
        #expect(d.latest == "Home")
        d.update { app, tx in Stack.push(&app.nav, id: .hidden, tx: &tx) }
        try d.check("nav-page-hidden", "hidden")
        #expect(d.latest == "Full Screen")
        d.update { app, tx in
            let removed = Stack.pop(&app.nav, tx: &tx)
            #expect(removed == .hidden)
        }
        try d.check("nav-title", "home")
        #expect(d.latest == "Home")
        d.update { app, tx in
            app.override = true
            Stack.push(&app.nav, id: .form, tx: &tx)
        }
        try d.check("form-submit", "form")
        d.press(.escape)
        try d.check("root-alt", "home", ring: true)
        #expect(d.latest == "Home")
    }

    @Test func twoPopsBeforeCommitUseNearestOpenerAndKeepRingAcrossFallbacks() throws {
        let d = Driver(reduced: true)
        func doublePop(_ target: String?, disabled: Bool = false, hidden: Bool = false) {
            d.update { app, tx in
                app.initial = "root-init"
                app.midReturn = target
                app.disableTargets = disabled
                app.hideBar = hidden
                app.nav.pushAt(.mid, now: tx.clock)
            }
            d.update { app, tx in app.nav.pushAt(.top, now: tx.clock) }
            d.update { _, tx in tx.focus("top-btn", ring: true) }
            d.update { app, tx in
                app.nav.popAt(tx.clock)
                app.nav.popAt(tx.clock)
            }
            d.frame(4)
        }

        doublePop("open-mid")
        try d.check("open-mid", "home", ring: true)
        #expect(d.latest == "Home")
        doublePop(nil)
        try d.check("root-init", "home", ring: true)
        doublePop("open-mid", disabled: true)
        try d.check("nav-title", "home", ring: true)
        #expect(d.latest == "Home")
        doublePop("open-mid", disabled: true, hidden: true)
        try d.check("nav-page-home", "home", ring: true)
        #expect(d.latest == "Home")
    }
}
