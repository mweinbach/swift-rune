// rune-kit-core/shell/navigation_stack/fit_content_tests.rs and
// rune-kit/tests/integration/navigation_stack.rs
import Rune
import RuneKit
import Testing

@Suite("Navigation stack intrinsic sizing")
@MainActor
struct NavigationSizingTests {
    private enum Host { case bounded, card, dialog, popover }

    private struct App {
        var nav = NavigationStackState("confirm")
    }

    private final class Driver {
        let runtime: Runtime<App>
        var time = 0.0

        init(
            _ host: Host, short: Float = 80, tall: Float = 240, sizing: NavigationSizing? = nil,
            systemReduced: Bool = false, stackReduced: Bool = false,
            hideBar: Bool = false, safe: [Float]? = nil, padBottom: Bool = true
        ) {
            runtime = Runtime(state: App(), viewport: Vec2(800, 700), reducedMotion: systemReduced) { app, cx in
                let kit = Kit.neutral(dark: true)
                var nav = NavigationStack<App, String>("nav", app.nav)
                    .withCx(cx).bind(\App.nav).padBottomSafeArea(padBottom)
                if let safe { nav = nav.safeArea(safe) }
                if stackReduced { nav = nav.reducedMotion() }
                if let sizing { nav = nav.sizing(sizing) }
                else if host != .bounded { nav = nav.fitContent() }
                nav = nav.page { id in
                    let content: El<App>
                    if id == "confirm" {
                        let button = Button<App>(key: "wizard-next", "Continue")
                            .onPress { app, tx in app.nav.pushAt("details", now: tx.clock) }
                            .build(kit)
                        content = col().key("confirm-content").wFull().h(short).child(button)
                    } else {
                        content = col().key("details-content").wFull().h(tall).child(text("Extended form"))
                    }
                    return NavigationPage(id, id == "confirm" ? "Confirm" : "Details", content).hideBar(hideBar)
                }
                let stack = nav.build(kit)
                var layer: [El<App>] = []
                switch host {
                case .bounded:
                    return col().size(420, 480).child(stack)
                case .card:
                    return col().sizeFull().child(col().key("card").w(320).child(stack))
                case .dialog:
                    Dialog<App>("wizard", "Setup").open().width(420).fit().child(stack)
                        .build(kit: kit, layer: &layer)
                    return root(col().sizeFull(), layer)
                case .popover:
                    let trigger = Button<App>(key: "pop-open", "Open").build(kit)
                    let anchored = Popover<App>("pop").trigger(trigger).open(true).width(300)
                        .padding(0).child(stack).build(kit: kit, layer: &layer, cx: cx)
                    return root(col().sizeFull().p(16).child(anchored), layer)
                }
            }
            settle()
        }

        func settle() {
            for _ in 0..<2 {
                runtime.frame(at: time)
                runtime.settleAll()
                time += 1.0 / 60
            }
            runtime.frame(at: time)
        }

        func step(_ amount: Double = 1.0 / 60) {
            time += amount
            runtime.frame(at: time)
        }

        func click(_ key: String) throws {
            let rect = try #require(runtime.presented(key)).rect
            let pt = Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
            runtime.pointerDown(at: pt, at: time)
            runtime.pointerUp(at: pt, at: time)
        }

        func height(_ key: String) throws -> Float {
            let rect = try #require(runtime.presented(key), "Missing \(key)").rect
            return rect[3]
        }

        func finish() {
            runtime.update(at: time) { app, tx in
                let expired = app.nav.poll(tx.clock + 10)
                #expect(expired)
            }
            settle()
        }

        func push() { runtime.update(at: time) { app, tx in app.nav.pushAt("details", now: tx.clock) } }
        func pop() { runtime.update(at: time) { app, tx in app.nav.popAt(tx.clock) } }
    }

    @Test func defaultAndExplicitFillBoundedParent() throws {
        for sizing: NavigationSizing? in [nil, .fill] {
            let d = Driver(.bounded, short: 60, sizing: sizing)
            let height = try d.height("nav")
            #expect(abs(height - 480) < 0.5)
        }
    }

    @Test func fitContentRespectsHiddenBarAndBottomSafeArea() throws {
        for pad in [true, false] {
            let d = Driver(.card, short: 90, sizing: .fitContent, hideBar: true, safe: [12, 0, 20, 0],
                           padBottom: pad)
            let height = try d.height("nav")
            #expect(abs(height - (pad ? 110 : 90)) < 0.5)
            #expect(d.runtime.presented("nav-bar") == nil)
        }
    }

    @Test(arguments: [false, true])
    func cardAndFitDialogAnimateInStep(dialog: Bool) throws {
        let tall: Float = dialog ? 260 : 240
        let d = Driver(dialog ? .dialog : .card, tall: tall)
        let card = dialog ? "wizard-dialog" : "card"
        let header = dialog ? try d.height("header") : 0
        let bar = try d.height("nav-bar")
        let shortHeight = bar + 80, tallHeight = bar + tall
        func checkHeight(_ expected: Float) throws {
            let nav = try d.height("nav"), panel = try d.height(card)
            #expect(nav > 0)
            #expect(abs(nav - expected) < 0.5)
            #expect(abs(panel - header - expected) < 0.5)
        }
        func checkTransition() throws {
            let nav = try d.height("nav"), panel = try d.height(card)
            #expect(nav > shortHeight + 5 && nav < tallHeight - 5)
            #expect(panel > header + shortHeight + 5 && panel < header + tallHeight - 5)
            #expect(abs(panel - header - nav) < 1)
        }
        try checkHeight(shortHeight)
        try d.click("wizard-next")
        d.step(0.05)
        #expect(d.runtime.state.nav.top == "details")
        try checkTransition()
        #expect(d.runtime.presented("nav-underlay-page-confirm") != nil)
        #expect(d.runtime.presented("nav-scrim") != nil)
        d.finish()
        try checkHeight(tallHeight)
        try d.click("nav-back")
        d.step(0.05)
        #expect(d.runtime.state.nav.top == "confirm")
        try checkTransition()
        #expect(d.runtime.presented("nav-departing-page-details") != nil)
        d.finish()
        try checkHeight(shortHeight)
    }

    @Test func reducedMotionDropsTransitionLayersEvenDuringAppOwnedPhases() throws {
        for host: Host in [.bounded, .card] {
            for system in [false, true] {
                let d = Driver(host, short: 70, tall: 230, systemReduced: system, stackReduced: !system)
                let bar = try d.height("nav-bar")
                d.push()
                d.step()
                guard case .pushing = d.runtime.state.nav.phase else {
                    Issue.record("Expected pending app push")
                    return
                }
                let pushed = try d.height("nav")
                #expect(abs(pushed - (host == .card ? bar + 230 : 480)) < 0.5)
                #expect(d.runtime.presented("nav-page-details") != nil)
                #expect(d.runtime.presented("nav-underlay-page-confirm") == nil)
                #expect(d.runtime.presented("nav-scrim") == nil)
                d.finish()
                d.pop()
                d.step()
                guard case .popping = d.runtime.state.nav.phase else {
                    Issue.record("Expected pending app pop")
                    return
                }
                let popped = try d.height("nav")
                #expect(abs(popped - (host == .card ? bar + 70 : 480)) < 0.5)
                #expect(d.runtime.presented("nav-page-confirm") != nil)
                #expect(d.runtime.presented("nav-departing-page-details") == nil)
                #expect(d.runtime.presented("nav-scrim") == nil)
            }
        }
    }

    @Test func dialogReducedMotionLandsInOneCommit() throws {
        let d = Driver(.dialog, tall: 260, systemReduced: true)
        let chrome = try d.height("header") + d.height("nav-bar")
        try d.click("wizard-next")
        d.step()
        let afterPush = try d.height("wizard-dialog")
        #expect(abs(afterPush - chrome - 260) < 0.5)
        #expect(d.runtime.state.nav.entries == ["confirm", "details"])
        try d.click("nav-back")
        d.step()
        let afterPop = try d.height("wizard-dialog")
        #expect(abs(afterPop - chrome - 80) < 0.5)
        #expect(d.runtime.state.nav.entries == ["confirm"])
        #expect(d.runtime.state.nav.phase.isIdle)
    }

    @Test func popoverMeasuresOnlyActivePage() throws {
        let d = Driver(.popover, short: 72, tall: 200)
        let bar = try d.height("nav-bar")
        let first = try d.height("pop-content")
        #expect(abs(first - bar - 72) < 0.5)
        d.push()
        d.finish()
        let pushed = try d.height("pop-content")
        #expect(abs(pushed - bar - 200) < 0.5)
        d.pop()
        d.finish()
        let popped = try d.height("pop-content")
        #expect(abs(popped - bar - 72) < 0.5)
    }
}
