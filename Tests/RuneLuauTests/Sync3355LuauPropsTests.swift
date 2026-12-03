import Foundation
import Testing
@testable import Rune
@testable import RuneLuau
import RuneMotion

// Ports `crates/rune-luau/src/ui/props_tests.rs` and `host_tests.rs` additions from upstream
// 89c85b2aa (gradient, loop, bounce, pressOffset, hoverTransition in seconds).

private final class Sync3355PropsLogBox: @unchecked Sendable {
    var entries: [(LogLevel, String)] = []
}

private func sync3355PropsRuntime(_ src: String, viewport: Vec2) -> (Runtime<Script>, Sync3355PropsLogBox) {
    let logs = Sync3355PropsLogBox()
    let options = ScriptOptions().onLog { level, msg in logs.entries.append((level, msg)) }
    let script = Script(name: "props_test", sources: Sources.single(src), options: options)
    #expect(script.error == nil, "start error: \(String(describing: script.error))")
    let rt = Runtime<Script>(state: script, viewport: viewport, pixelScale: 1.0, systemDark: true) { s, cx in
        s.view(cx)
    }
    rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
    _ = rt.frame(at: 0.0)
    return (rt, logs)
}

private func sync3355PropsErrors(_ src: String) -> [String] {
    let (_, logs) = sync3355PropsRuntime(src, viewport: Vec2(300, 200))
    return logs.entries.filter { $0.0 == .error }.map(\.1)
}

private func sync3355Rect(_ rt: Runtime<Script>, _ key: String) throws -> [Float] {
    try #require(rt.presented(key), "missing element \(key)").rect
}

private func sync3355Info(_ rt: Runtime<Script>, _ key: String) throws -> ElementInfo {
    try #require(rt.elements().first { $0.key == key }, "missing element \(key)")
}

@Suite("Sync3355 Luau props: gradient, loop, bounce, pressOffset, hoverTransition (upstream 89c85b2aa)")
struct Sync3355LuauPropsTests {
    @Test("new standard props are listed (host_tests.rs)")
    func newStandardPropsAreListed() {
        let names = RuneLuauModule.propNames
        for expected in [
            "maxLines", "matched", "matchedCrop", "pressScale", "scale", "rotate",
            "origin", "offset", "outline", "outlineWidth", "raise", "cols", "aspect", "onScroll", "dragAxis",
            "pressOffset", "bounce", "loop", "gradient", "angle", "radial", "cx", "cy", "onDrag", "onLink",
        ] {
            #expect(names.contains(expected), "prop_names() missing \(expected)")
        }
    }

    @Test("pressOffset moves the node while held")
    func pressOffsetMovesTheNodeWhileHeld() throws {
        let src = """
        local ui = require("@rune/ui")
        return {
            render = function()
                return ui.col({ w = 200, h = 100 }, {
                    ui.box({ key = "cap", w = 80, h = 32, fill = "indicator", pressOffset = { y = 3 }, onPress = function() end }),
                })
            end,
        }
        """
        let (rt, logs) = sync3355PropsRuntime(src, viewport: Vec2(200, 100))
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")
        let rest = try sync3355Rect(rt, "cap")
        let p = try #require(rt.find("cap"))
        rt.pointerMove(to: p, at: 0.0)
        rt.pointerDown(at: p, at: 0.0)
        for i in 1...30 {
            _ = rt.frame(at: Double(i) / 120.0)
        }
        let held = try sync3355Rect(rt, "cap")
        #expect(abs(held[1] - rest[1] - 3.0) < 0.5, "pressOffset should sink the node 3pt: \(rest) -> \(held)")
        #expect(abs(held[0] - rest[0]) < 0.5, "pressOffset x defaults to 0: \(rest) -> \(held)")
    }

    @Test("loop spins, slides and blinks on the frame clock")
    func loopSpinsSlidesAndBlinksOnTheFrameClock() throws {
        let src = """
        local ui = require("@rune/ui")
        return {
            render = function()
                return ui.col({ w = 300, gap = 4 }, {
                    ui.box({ key = "spin", w = 40, h = 40, fill = "indicator", loop = "spin:2" }),
                    ui.box({ key = "slide", w = 40, h = 40, fill = "indicator", loop = "slide:2:0.5:0" }),
                    ui.box({ key = "blink", w = 40, h = 40, fill = "indicator", loop = "blink:2:0.2" }),
                    ui.box({ key = "still", w = 40, h = 40, fill = "indicator" }),
                })
            end,
        }
        """
        let (rt, logs) = sync3355PropsRuntime(src, viewport: Vec2(300, 300))
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")
        #expect(try sync3355Info(rt, "still").loopPhase == nil, "a node without loop has no loop track")
        let spin0 = try #require(try sync3355Info(rt, "spin").loopPhase, "spin loop track")
        let slide0 = try sync3355Rect(rt, "slide")[0]
        var minOpacity = Float.greatestFiniteMagnitude
        for i in 1...60 {
            _ = rt.frame(at: Double(i) / 60.0)
            minOpacity = min(minOpacity, try sync3355Info(rt, "blink").opacity)
        }
        let spin1 = try #require(try sync3355Info(rt, "spin").loopPhase, "spin loop track")
        // The loop's turn is drawn by the renderer from its phase, so the phase advancing on a pose
        // that never settles is the turn advancing.
        #expect(abs(spin1 - spin0) > 0.05, "spin's phase should advance: \(spin0) -> \(spin1)")
        #expect(try #require(rt.presentedPose("spin")).moving, "a spinning node keeps moving")
        #expect(!(try #require(rt.presentedPose("still")).moving), "an unlooped node rests")
        #expect(try sync3355Info(rt, "blink").loopPhase != nil, "blink loop track")
        #expect(minOpacity < 0.9, "blink:2:0.2 should dip opacity, lowest \(minOpacity)")
        #expect(abs(try sync3355Info(rt, "still").opacity - 1.0) < 1e-3, "an unlooped node stays opaque")
        #expect(abs(try sync3355Rect(rt, "slide")[0] - slide0) > 1.0, "slide should move the node along x")
    }

    @Test("hoverTransition in seconds tweens, and 0 lands at once")
    func hoverTransitionSecondsTweenAndZeroLandsAtOnce() throws {
        let src = """
        local ui = require("@rune/ui")
        return {
            render = function()
                return ui.row({ w = 300, h = 60 }, {
                    ui.box({ key = "slow", w = 100, h = 60, hover = "control-off", hoverTransition = 0.5 }),
                    ui.box({ key = "instant", w = 100, h = 60, hover = "control-off", hoverTransition = 0 }),
                })
            end,
        }
        """
        let (rt, logs) = sync3355PropsRuntime(src, viewport: Vec2(300, 60))
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")
        func hoverAfter(_ key: String) throws -> Float {
            let p = try #require(rt.find(key))
            rt.pointerMove(to: p, at: 1.0 / 60.0)
            _ = rt.frame(at: 1.0 / 60.0)
            _ = rt.frame(at: 2.0 / 60.0)
            return try sync3355Info(rt, key).hover
        }
        let slow = try hoverAfter("slow")
        #expect(slow > 0.0 && slow < 0.5, "hoverTransition = 0.5 should still be tweening after 2 frames, got \(slow)")
        let instant = try hoverAfter("instant")
        #expect(abs(instant - 1.0) < 1e-3, "hoverTransition = 0 should land at once, got \(instant)")
    }

    @Test("gradient shape props combine in any order and over a frozen style")
    func gradientShapePropsCombineInAnyOrderAndOverAFrozenStyle() throws {
        let src = """
        local ui = require("@rune/ui")
        local RED, BLUE = ui.hex("#ff0000"), ui.hex("#0000ff")
        local STYLE = table.freeze({ w = 40, h = 40, gradient = { RED, BLUE } })
        local ANGLED = table.freeze({ w = 40, h = 40, angle = 45 })
        return {
            render = function()
                return ui.col({ w = 300, gap = 4 }, {
                    ui.box({ w = 40, h = 40, gradient = { RED, BLUE } }),
                    ui.box({ w = 40, h = 40, gradient = { RED, BLUE }, angle = 90 }),
                    ui.box({ w = 40, h = 40, angle = 270, gradient = { RED, BLUE } }),
                    ui.box({ w = 40, h = 40, cy = 0.75, radial = 30, gradient = { RED, ui.hex("#00ff00"), BLUE }, cx = 0.25, angle = 10 }),
                    ui.box(STYLE, { key = "over_style", angle = 30 }),
                    ui.box(ANGLED, { key = "over_angle", gradient = { BLUE, RED } }),
                    ui.box({ w = 40, h = 40, angle = 60, radial = 10, cx = 0.1 }),
                })
            end,
        }
        """
        let recorder = LuauEffects.Recorder()
        let logs = LuauEffects.$recorder.withValue(recorder) {
            sync3355PropsRuntime(src, viewport: Vec2(300, 600)).1
        }
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")
        let applied = recorder.applied
        let red = try #require(Color.hex("#ff0000"))
        let blue = try #require(Color.hex("#0000ff"))
        func has(_ g: LuauEffects.Geometry, _ colors: [Color]) -> Bool {
            applied.contains { ag, ac in
                ag == g && ac.count == colors.count
                    && zip(ac, colors).allSatisfy { abs($0.r - $1.r) < 1e-3 && abs($0.b - $1.b) < 1e-3 }
            }
        }
        #expect(has(.linear(angle: 180.0), [red, blue]), "default angle is 180: \(applied)")
        #expect(has(.linear(angle: 90.0), [red, blue]), "angle after gradient: \(applied)")
        #expect(has(.linear(angle: 270.0), [red, blue]), "angle before gradient: \(applied)")
        #expect(
            applied.contains { $0.0 == .radial(center: (0.25, 0.75), radius: 30.0) && $0.1.count == 3 },
            "radial with cx/cy in any order wins over angle: \(applied)"
        )
        #expect(has(.linear(angle: 30.0), [red, blue]), "angle over a frozen gradient: \(applied)")
        #expect(has(.linear(angle: 45.0), [blue, red]), "gradient over a frozen angle: \(applied)")
        #expect(
            !applied.contains { if case .radial(_, 10.0) = $0.0 { return true } else { return false } },
            "shape props alone paint nothing: \(applied)"
        )
    }

    @Test("gradient, loop, bounce and hover seconds reject bad values")
    func gradientLoopBounceAndHoverSecondsRejectBadValues() {
        let cases: [(String, String)] = [
            ("gradient", ##"{ ui.hex("#ff0000") }"##),
            ("gradient", ##"{ ui.hex("#ff0000"), 3 }"##),
            ("gradient", ##""#ff0000""##),
            ("radial", "0"),
            ("angle", "math.huge"),
            ("loop", #""spin""#),
            ("loop", #""spin:0""#),
            ("loop", #""wobble:1""#),
            ("loop", #""slide:1:x:0""#),
            ("loop", #""blink:1:2""#),
            ("loop", "3"),
            ("bounce", "1"),
            ("bounce", "-0.5"),
            ("bounce", #""yes""#),
            ("hoverTransition", "-1"),
            ("hoverTransition", "61"),
        ]
        for (prop, expr) in cases {
            let src = "local ui = require(\"@rune/ui\")\nreturn { render = function() return ui.box({ \(prop) = \(expr) }) end }"
            let errs = sync3355PropsErrors(src)
            #expect(errs.contains { $0.contains(prop) }, "expected \(prop) error for \(expr), got \(errs)")
        }
    }

    @Test("effects parsers match upstream values")
    func effectsParsersMatchUpstreamValues() throws {
        #expect(try LuauEffects.parseLoop("spin:2") == .rotation(period: 2))
        #expect(try LuauEffects.parseLoop("slide:2:0.5:0") == .slide(period: 2, from: Vec2(0, 0), to: Vec2(0.5, 0)))
        #expect(try LuauEffects.parseLoop("blink:2:0.2") == .opacity(period: 2, delay: 0, low: 0.2, high: 1.0))
        #expect(try LuauEffects.bounce(.bool(true)) == Spring.bouncy)
        #expect(try LuauEffects.bounce(.num(0.25)) == Spring(duration: 0.5, bounce: 0.25))
        #expect(try LuauEffects.bounce(.bool(false)) == nil)
        #expect(try LuauEffects.hoverSeconds(0).isInstant)
        #expect(try LuauEffects.hoverSeconds(0.5) == Anim<Float>.tween(duration: 0.5, easing: .ease))
    }
}
