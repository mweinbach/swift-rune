import Rune
@testable import RuneKit
import Testing

@MainActor
@Suite("Split pane minimums and responsive drawers")
struct SplitPaneOverlayTests {
    private struct Model {
        var ratio: Float = 0.1
        var width: Float = 601
        var divider: Float = 1
        var policy: MinApplies = .layoutAndChanges
        var breakpoint: Float = 0
        var minSecond: Float = 160
        var help = "Move divider"
        var scrim = false
        var dismiss: Int?
        var firstPress = 0
        var secondPress = 0
    }

    private final class Rig {
        let rt: Runtime<Model>
        var t = 0.0
        init(_ model: Model = Model()) {
            let k = Kit.neutral(dark: true)
            rt = Runtime(state: model, viewport: Vec2(800, 300)) { s, _ in
                let first: El<Model> = el().key("main").onPress { $0.firstPress += 1 }
                let second: El<Model> = el().key("detail").focusable(true).onPress { $0.secondPress += 1 }
                var split = SplitPane.horizontal(s.ratio, first, second)
                    .key("pane").dividerWidth(s.divider).minSizes(160, s.minSecond)
                    .minApplies(s.policy).tabStop().onChange { s, next in s.ratio = next }
                    .help(s.help).overlayBelow(s.breakpoint)
                if s.scrim { split = split.overlayScrim(k.c.bgBase) }
                if s.dismiss != nil {
                    split = split.onOverlayDismissTx { s, tx in s.dismiss? += 1; tx.instant() }
                }
                return col().size(800, 300).child(split.build(k).size(s.width, 300))
            }
            rt.nativeHelp = true
            settle()
        }
        func tick() -> Double { t += 1 / 60; return t }
        func frame() { _ = rt.frame(at: tick()) }
        func settle() { frame(); frame(); frame() }
        func update(_ fn: (inout Model) -> Void) {
            rt.update(at: tick()) { s, tx in fn(&s); tx.instant() }
            settle()
        }
        func rect(_ key: String) throws -> [Float] { try #require(rt.presented(key)?.rect, "Missing \(key)") }
        func width(_ key: String) throws -> Float { try rect(key)[2] }
        func focus(_ key: String) {
            #expect(rt.accessibilityAction(key, .focus, at: tick()))
            frame()
        }
        func press(_ key: Key) {
            _ = rt.keyDown(KeyEvent(key: key, mods: .none), at: tick())
            frame()
        }
        func click(_ x: Float, right: Bool = false) {
            let point = Vec2(x, 100)
            rt.pointerDown(at: point, button: right ? .secondary : .primary, at: tick())
            rt.pointerUp(at: point, button: right ? .secondary : .primary, at: tick())
            frame()
        }
    }

    @Test func overlayBreakpointAndDrawPolicy() {
        for span: Float in [0, -10, 200, 350, .infinity, -.infinity, .nan] {
            #expect(!isSplitOverlaySpan(span, below: 200))
        }
        for boundary: Float? in [nil, -1, 0, .nan, .infinity] {
            #expect(!isSplitOverlaySpan(100, below: boundary))
        }
        #expect(isSplitOverlaySpan(199.9, below: 200))
        #expect(splitDrawnRatio(.nan, available: 100, minFirst: 60, minSecond: 20, minApplies: .changes) == 0.5)
        #expect(splitDrawnRatio(-1, available: 100, minFirst: 60, minSecond: 20, minApplies: .changes) == 0)
        #expect(splitDrawnRatio(0, available: 100, minFirst: 60, minSecond: 20, minApplies: .layoutAndChanges) == 0.6)
    }

    @Test func uniqueLiveAxisOnlyLendsCachedSpan() {
        let runtime: UInt64 = 135019
        func lookup(_ axis: SplitAxis = .horizontal) -> Float? {
            splitPaneCachedSpan(runtimeId: runtime, key: "a", axis: axis)
        }
        let one = splitPaneKept(runtimeId: runtime, path: "/one/a", axis: .horizontal)
        one.key = "a"
        one.span = 320
        withExtendedLifetime(one) {
            #expect(lookup() == 320)
            #expect(lookup(.vertical) == nil)
            do {
                let two = splitPaneKept(runtimeId: runtime, path: "/two/a", axis: .horizontal)
                two.key = "a"
                two.span = 201
                withExtendedLifetime(two) { #expect(lookup() == nil) }
            }
            #expect(lookup() == 320)
            one.span = .infinity
            #expect(lookup() == nil)
            let same = splitPaneKept(runtimeId: runtime, path: "/one/a", axis: .vertical)
            #expect(same === one && same.span == 0)
            #expect(lookup(.vertical) == nil)
        }
    }

    @Test func minimumsTrackStageAndCollapseProportionally() throws {
        let app = Rig()
        #expect(abs(try app.width("main") - 160) < 0.5)
        app.update { $0.ratio = 0.3; $0.width = 401 }
        #expect(abs(try app.width("main") - 160) < 0.5)
        #expect(abs(try app.width("detail") - 240) < 0.5)
        app.update { $0.width = 251 }
        #expect(abs(try app.width("main") - 125) < 0.5)
        #expect(abs(try app.width("detail") - 125) < 0.5)
        for width: Float in [0, 4] {
            app.update { $0.width = width; $0.divider = 6 }
            let a = try app.width("main"), b = try app.width("detail")
            #expect(a.isFinite && b.isFinite && a >= 0 && b >= 0)
        }
    }

    @Test func changesOnlyDrawsGivenRatiosAndClampsAdjustments() throws {
        let app = Rig(Model(ratio: 0.3, width: 250, divider: 6, policy: .changes))
        #expect(abs(try app.width("main") - 73.2) < 0.5)
        #expect(abs(try app.width("detail") - 170.8) < 0.5)
        app.update { $0.width = 606; $0.ratio = 0.1 }
        #expect(abs(try app.width("main") - 60) < 0.5)
        app.focus("pane-handle")
        app.press(.arrowRight)
        let minimum: Float = 160 / 600
        #expect(abs(app.rt.state.ratio - minimum) < 0.001)
        #expect(app.rt.accessibilityAction("pane-handle", .setValue, value: .number(1), at: app.tick()))
        app.frame()
        #expect(abs(app.rt.state.ratio - (1 - minimum)) < 0.001)
        app.update { $0.ratio = 0.1 }
        let start = try #require(app.rt.find("pane-handle"))
        app.rt.pointerDown(at: start, at: app.tick())
        let moved = Vec2(start.x + 12, start.y)
        app.rt.pointerMove(to: moved, at: app.tick())
        app.frame()
        #expect(abs(app.rt.state.ratio - minimum) < 0.001)
        app.press(.escape)
        #expect(abs(app.rt.state.ratio - 0.1) < 0.001)
    }

    @Test func responsiveOverlayKeepsOnlyTheDrawerMinimum() throws {
        let app = Rig(Model(ratio: 0.2, width: 401, breakpoint: 500))
        #expect(try app.width("main") == 401)
        #expect(abs(try app.width("detail") - 320) < 0.5)
        #expect(app.rt.presented("pane-scrim") == nil)
        app.click(20)
        #expect(app.rt.state.firstPress == 1)
        app.update { $0.ratio = 0.9 }
        #expect(abs(try app.width("detail") - 160) < 0.5)
        app.update { $0.policy = .changes }
        #expect(abs(try app.width("detail") - 40) < 0.5)
        app.update { $0.width = 500 }
        #expect(abs(try app.width("main") - 449.1) < 0.5)
        #expect(app.rt.presented("split-overlay-spacer") == nil)
    }

    @Test func scrimAbsorbsBothButtonsAndEscapeDismissesInsideDrawer() throws {
        let app = Rig(Model(ratio: 0.5, width: 401, breakpoint: 500, scrim: true))
        #expect(try app.width("pane-scrim") == 401)
        app.click(40)
        #expect(app.rt.state.firstPress == 0)
        app.click(320)
        #expect(app.rt.state.secondPress == 1)
        app.update { $0.dismiss = 0; $0.scrim = false }
        app.click(40)
        app.click(60, right: true)
        #expect(app.rt.state.dismiss == 2)
        #expect(app.rt.state.firstPress == 0)
        app.focus("detail")
        app.press(.escape)
        #expect(app.rt.state.dismiss == 3)
        app.update { $0.width = 650 }
        #expect(app.rt.presented("pane-scrim") == nil)
        app.click(40)
        #expect(app.rt.state.firstPress == 1)
    }

    @Test func handleHelpDiscardsBlankText() {
        let app = Rig()
        #expect(app.rt.helpRegions().contains { $0.text == "Move divider" })
        app.update { $0.help = " \t\n " }
        #expect(app.rt.helpRegions().isEmpty)
    }
}
