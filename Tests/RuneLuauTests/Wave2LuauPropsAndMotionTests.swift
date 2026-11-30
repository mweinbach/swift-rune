import Foundation
import Testing
@testable import Rune
@testable import RuneLuau
import RuneMotion

private final class PropsLogBox: @unchecked Sendable {
    var entries: [(LogLevel, String)] = []
}

private final class DragLogBox: @unchecked Sendable {
    var entries: [(DragPhase, Float, Bool)] = []
}

private func makePropsRuntime(
    _ src: String,
    viewport: Vec2 = Vec2(300, 200)
) -> (Runtime<Script>, PropsLogBox) {
    let logs = PropsLogBox()
    let options = ScriptOptions().onLog { level, msg in
        logs.entries.append((level, msg))
    }
    let script = Script(name: "props_test", sources: Sources.single(src), options: options)
    #expect(script.error == nil, "start error: \(String(describing: script.error))")
    let rt = Runtime<Script>(state: script, viewport: viewport, pixelScale: 1.0, systemDark: true) { s, cx in
        s.view(cx)
    }
    rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
    _ = rt.frame(at: 0.0)
    return (rt, logs)
}

private func propsRenderErrors(_ src: String) -> [String] {
    let (_, logs) = makePropsRuntime(src)
    return logs.entries.filter { $0.0 == .error }.map(\.1)
}

private func rectOf(_ rt: Runtime<Script>, _ key: String) throws -> [Float] {
    try #require(rt.presented(key), "missing element \(key)").rect
}

@Suite("Wave 2 Luau Props & Motion Tests")
struct Wave2LuauPropsAndMotionTests {

    // MARK: - ui/motion_tests.rs

    private func animatedPresence(_ s: String, exit: Bool) throws -> (TransitionEffect, Spring?) {
        let parsed = try LuauMotion.parse(s, exit: exit)
        guard case .animated(let effect, let spring) = parsed else {
            Issue.record("\(s) parsed as none")
            return (.identity, nil)
        }
        return (effect, spring)
    }

    @Test("Motion parts combine with their amounts and directions")
    func motionPartsCombineWithTheirAmounts() throws {
        let (eff1, sp1) = try animatedPresence("fade slide-up:24", exit: false)
        #expect(eff1.zeroOpacity == 0.0)
        #expect(eff1.pointOffset == Vec2(0.0, 24.0))
        #expect(sp1 == nil)

        let (eff2, _) = try animatedPresence("slide-up:24", exit: true)
        #expect(eff2.pointOffset == Vec2(0.0, -24.0))

        let (eff3, _) = try animatedPresence("slide-right", exit: false)
        #expect(eff3.pointOffset == Vec2(-8.0, 0.0))

        let (eff4, _) = try animatedPresence("scale:0.9 fade:0.5 blur", exit: false)
        #expect(eff4.zeroScale == Vec2(0.9, 0.9))
        #expect(eff4.zeroOpacity == 0.5)
        #expect(eff4.zeroBlur == 1.5)
    }

    @Test("Motion spring times each side and parses standalone none")
    func motionSpringTimesTheSide() throws {
        #expect(try animatedPresence("fade spring:0.2", exit: false).1 == Spring(duration: 0.2, bounce: 0.0))
        #expect(try animatedPresence("spring:0.4:0.3 scale", exit: true).1 == Spring(duration: 0.4, bounce: 0.3))
        #expect(try LuauMotion.parse(" none ", exit: false) == .none)
    }

    @Test("Bad motion strings report specific diagnostics")
    func motionBadStringsSayWhatIsWrong() {
        let cases: [(String, String)] = [
            ("", "at least one part"),
            ("wobble", "unknown part"),
            ("slide-up:far", "takes a number"),
            ("fade:1:2", "one amount"),
            ("spring", "spring:<secs>"),
            ("spring:0", "spring:<secs>"),
            ("spring:0.3:1", "spring:<secs>"),
            ("spring:0.3:0.1:2", "spring:<secs>"),
            ("scale:-0.5", "scale must be above 0"),
            ("scale:0", "scale must be above 0"),
            ("fade none", "none can't be combined"),
            ("none spring:0.3", "none can't be combined"),
            ("spring:0.3 none", "none can't be combined"),
        ]
        for (input, wanted) in cases {
            do {
                _ = try LuauMotion.parse(input, exit: false)
                Issue.record("expected error for \(input)")
            } catch let err as LuauRuntimeError {
                let msg = err.value.displayString
                #expect(msg.hasPrefix("enter") && msg.contains(wanted), "\(input): \(msg)")
            } catch {
                Issue.record("unexpected error type for \(input): \(error)")
            }
        }
    }

    // MARK: - ui/props_tests.rs

    @Test("maxLines clamps wrapped text, 0 disables clamping, and invalid values error")
    func maxLinesClampsWrappedTextAndValidates() throws {
        let src = """
        local ui = require("@rune/ui")
        local body = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen"
        local CLAMPED = table.freeze({ w = 120, maxLines = 2 })
        return {
            render = function()
                return ui.col({ w = 200, gap = 8 }, {
                    ui.text(body, { key = "unclamped", w = 120, wrap = true }),
                    ui.text(body, { key = "clamped", w = 120, maxLines = 2 }),
                    ui.text(body, { key = "zero", w = 120, maxLines = 0 }),
                    ui.text(body, CLAMPED, { key = "override_zero", maxLines = 0 }),
                    ui.text("مرحبا بكم في عالم التصميم الحديث للنصوص العربية الطويلة جدا هنا", { key = "rtl_full", w = 100, dir = "rtl", wrap = true }),
                    ui.text("مرحبا بكم في عالم التصميم الحديث للنصوص العربية الطويلة جدا هنا", { key = "rtl_clamped", w = 100, dir = "rtl", maxLines = 1 }),
                })
            end,
        }
        """
        let (rt, logs) = makePropsRuntime(src, viewport: Vec2(240, 400))
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")

        let hUnclamped = try rectOf(rt, "unclamped")[3]
        let hClamped = try rectOf(rt, "clamped")[3]
        let hZero = try rectOf(rt, "zero")[3]
        let hOverride = try rectOf(rt, "override_zero")[3]
        #expect(hClamped > 0 && hClamped < hUnclamped)
        #expect(abs(hZero - hUnclamped) < 0.5)
        #expect(abs(hOverride - hUnclamped) < 0.5)

        let hRtlFull = try rectOf(rt, "rtl_full")[3]
        let hRtlClamped = try rectOf(rt, "rtl_clamped")[3]
        #expect(hRtlClamped > 0 && hRtlClamped < hRtlFull)

        for expr in ["-1", "1.5", "0/0", "math.huge", "\"2\"", "true"] {
            let badSrc = "local ui = require(\"@rune/ui\")\nreturn { render = function() return ui.text(\"hi\", { maxLines = \(expr) }) end }"
            let errs = propsRenderErrors(badSrc)
            #expect(errs.contains { $0.contains("maxLines") }, "expected maxLines error for \(expr), got \(errs)")
        }
    }

    @Test("matched flies between parents while unmatched jumps and reduced motion lands immediately")
    func matchedFliesAndReducedMotionLandsAtOnce() throws {
        let src = """
        local ui = require("@rune/ui")
        local right = false
        return {
            render = function()
                local matched_card = ui.box({ key = "m", matched = "card-1", w = 60, h = 40, fill = "indicator" })
                local plain_card = ui.box({ key = "u", w = 60, h = 40, fill = "control-off" })
                return ui.col({ w = 300, h = 160, gap = 8 }, {
                    ui.row({ key = "toggle", w = 80, h = 24, onPress = function() right = not right end }, { "Move" }),
                    ui.row({ w = 300, h = 50, justify = "between" }, {
                        ui.box({ key = "m_left", w = 60, h = 40 }, { not right and matched_card }),
                        ui.box({ key = "m_right", w = 60, h = 40 }, { right and matched_card }),
                    }),
                    ui.row({ w = 300, h = 50, justify = "between" }, {
                        ui.box({ key = "u_left", w = 60, h = 40 }, { not right and plain_card }),
                        ui.box({ key = "u_right", w = 60, h = 40 }, { right and plain_card }),
                    }),
                })
            end,
        }
        """
        let (rt, logs) = makePropsRuntime(src, viewport: Vec2(320, 200))
        #expect(logs.entries.isEmpty)
        let startX = try rectOf(rt, "m")[0]
        let destX = try rectOf(rt, "m_right")[0]
        #expect(destX - startX > 100.0)

        let btn = try #require(rt.find("toggle"))
        var t = 0.016
        rt.pointerDown(at: btn, at: t)
        rt.pointerUp(at: btn, at: t)
        _ = rt.frame(at: t)
        #expect(!rt.matchedHandovers().isEmpty)
        t += 0.05
        _ = rt.frame(at: t)

        let midM = try rectOf(rt, "m")[0]
        let midU = try rectOf(rt, "u")[0]
        #expect(midM > startX + 1.0 && midM < destX - 1.0)
        #expect(abs(midU - destX) < 0.5)

        for _ in 0..<120 {
            t += 0.016
            _ = rt.frame(at: t)
            if !rt.isAnimating { break }
        }
        rt.setSystemReducedMotion(true)
        t += 0.016
        rt.pointerDown(at: btn, at: t)
        rt.pointerUp(at: btn, at: t)
        _ = rt.frame(at: t)
        let reducedX = try rectOf(rt, "m")[0]
        #expect(abs(reducedX - startX) < 0.5)
    }

    @Test("matchedCrop pins child unscaled during flight and validates matched/matchedCrop props")
    func matchedCropAndValidation() throws {
        let src = """
        local ui = require("@rune/ui")
        local wide = false
        return {
            render = function()
                local badge = ui.box({ key = "pill", matched = "pill", matchedCrop = true, w = if wide then 200 else 60, h = 40, fill = "indicator" }, {
                    ui.box({ key = "inner", w = 20, h = 20, fill = "bg" }),
                })
                return ui.col({ w = 300, h = 120, gap = 8 }, {
                    ui.row({ key = "go", w = 60, h = 24, onPress = function() wide = true end }, { "Go" }),
                    ui.row({ w = 300, h = 50 }, {
                        ui.box({ key = "slot_a", w = 80, h = 50 }, { not wide and badge }),
                        ui.box({ key = "slot_b", w = 220, h = 50 }, { wide and badge }),
                    }),
                })
            end,
        }
        """
        let (rtCrop, logsCrop) = makePropsRuntime(src, viewport: Vec2(320, 140))
        #expect(logsCrop.entries.isEmpty)
        let goCrop = try #require(rtCrop.find("go"))
        rtCrop.pointerDown(at: goCrop, at: 0.016)
        rtCrop.pointerUp(at: goCrop, at: 0.016)
        _ = rtCrop.frame(at: 0.016)
        _ = rtCrop.frame(at: 0.056)
        let elsCrop = rtCrop.elements()
        let pillCrop = try #require(elsCrop.first { $0.key == "pill" })
        let innerCrop = try #require(elsCrop.first { $0.key == "inner" })
        #expect(abs(innerCrop.rect[0] - pillCrop.rect[0]) < 0.5 && abs(innerCrop.rect[2] - 20.0) < 0.5)

        let srcCover = src.replacingOccurrences(of: "matchedCrop = true, ", with: "")
        let (rtCover, logsCover) = makePropsRuntime(srcCover, viewport: Vec2(320, 140))
        #expect(logsCover.entries.isEmpty)
        let goCover = try #require(rtCover.find("go"))
        rtCover.pointerDown(at: goCover, at: 0.016)
        rtCover.pointerUp(at: goCover, at: 0.016)
        _ = rtCover.frame(at: 0.016)
        _ = rtCover.frame(at: 0.056)
        let elsCover = rtCover.elements()
        let pillCover = try #require(elsCover.first { $0.key == "pill" })
        let innerCover = try #require(elsCover.first { $0.key == "inner" })
        #expect(innerCover.rect[0] < pillCover.rect[0] - 10.0)

        for bad in [#"matched = """#, "matched = 42", #"matchedCrop = "yes""#] {
            let badSrc = "local ui = require(\"@rune/ui\")\nreturn { render = function() return ui.box({ \(bad) }) end }"
            #expect(!propsRenderErrors(badSrc).isEmpty, "expected error for \(bad)")
        }
    }

    @Test("Percentage sizes, equal columns (cols), and aspect ratio layout")
    func percentageSizesColsAndAspect() throws {
        let src = """
        local ui = require("@rune/ui")
        local CELL = table.freeze({ w = "50%", h = 20 })
        return {
            render = function()
                return ui.col({ w = 300, h = 300, gap = 0 }, {
                    ui.box({ key = "parent", w = 200, h = 100 }, {
                        ui.box({ key = "pct", w = "40%", h = "60%" }),
                    }),
                    ui.box({ key = "zero_wrap", w = 200, h = 50 }, {
                        ui.box({ key = "zero_pct", w = "0%", h = "100%" }),
                    }),
                    ui.box({ key = "frozen_wrap", w = 200, h = 20 }, {
                        ui.box(CELL, { key = "frozen_pct" }),
                    }),
                    ui.box({ key = "grid", w = 300, cols = 3 }, {
                        ui.box({ key = "c1", h = 20 }),
                        ui.box({ key = "c2", h = 20 }),
                        ui.box({ key = "c3", h = 20 }),
                    }),
                    ui.box({ key = "ratio", w = 100, aspect = 2 }),
                })
            end,
        }
        """
        let (rt, logs) = makePropsRuntime(src, viewport: Vec2(320, 320))
        #expect(logs.entries.isEmpty)

        let pct = try rectOf(rt, "pct")
        #expect(abs(pct[2] - 80.0) < 0.5 && abs(pct[3] - 60.0) < 0.5)
        let z = try rectOf(rt, "zero_pct")
        #expect(abs(z[2]) < 0.5 && abs(z[3] - 50.0) < 0.5)
        let fz = try rectOf(rt, "frozen_pct")
        #expect(abs(fz[2] - 100.0) < 0.5)

        let c1 = try rectOf(rt, "c1")
        let c2 = try rectOf(rt, "c2")
        let c3 = try rectOf(rt, "c3")
        #expect(abs(c1[2] - 100.0) < 0.5 && abs(c2[2] - 100.0) < 0.5 && abs(c3[2] - 100.0) < 0.5)
        #expect(abs(c2[0] - 100.0) < 0.5 && abs(c3[0] - 200.0) < 0.5)

        let ratio = try rectOf(rt, "ratio")
        #expect(abs(ratio[2] - 100.0) < 0.5 && abs(ratio[3] - 50.0) < 0.5)
    }

    @Test("Transforms, pressScale, outline, raise, and clip props")
    func transformsPressScaleOutlineRaiseAndClip() throws {
        let src = """
        local ui = require("@rune/ui")
        local STYLE = table.freeze({
            scale = 0.8,
            rotate = 30,
            origin = { x = 0, y = 0 },
            offset = { x = 10, y = 20 },
            outline = "indicator",
            outlineWidth = 2,
            clip = 12,
            raise = true,
        })
        return {
            render = function()
                return ui.col({ w = 300, h = 300 }, {
                    ui.box({
                        key = "xform",
                        w = 100,
                        h = 40,
                        scale = 0.5,
                        rotate = 90,
                        origin = { x = 0, y = 1 },
                        offset = { x = 15, y = -10 },
                        outline = ui.hex("#009fff"),
                        outlineWidth = 2,
                    }),
                    ui.box(STYLE, {
                        key = "overridden",
                        w = 40,
                        h = 40,
                        scale = 1.25,
                        rotate = -45,
                        origin = { x = 1 },
                        offset = { y = 5 },
                        outlineWidth = 3,
                        clip = false,
                        raise = false,
                    }),
                    ui.row({ key = "press_btn", w = 80, h = 40, pressScale = 0.9, onPress = function() end }, { "Press" }),
                    ui.box({ key = "clip_round", w = 40, h = 40, clip = 12 }, {
                        ui.box({ key = "clip_round_child", w = 120, h = 120 }),
                    }),
                    ui.box({ key = "clip_bool", w = 40, h = 40, clip = true }, {
                        ui.box({ key = "clip_bool_child", w = 120, h = 120 }),
                    }),
                    ui.box({ key = "clip_zero", w = 40, h = 40, clip = 0, origin = {}, offset = {} }),
                    ui.row({ key = "offset_row", w = 120, h = 40 }, {
                        ui.box({ key = "base_box", w = 40, h = 40 }),
                        ui.box({ key = "shifted_box", w = 40, h = 40, offset = { x = 15, y = -10 }, hoverTransition = "instant" }),
                    }),
                    ui.row({ key = "stack", w = 120, h = 40 }, {
                        ui.box({ key = "raised_a", w = 40, h = 40, fill = "indicator", raise = true, offset = { x = 40 } }),
                        ui.box({ key = "plain_b", w = 40, h = 40, fill = "control-off" }),
                    }),
                })
            end,
        }
        """
        let (rt, logs) = makePropsRuntime(src, viewport: Vec2(320, 320))
        #expect(logs.entries.isEmpty)

        let pose = try #require(rt.presentedPose("xform"))
        #expect(abs(pose.scale - 0.5) < 0.01)
        #expect(abs(pose.rotation - (90.0 * .pi / 180.0)) < 0.01)

        let over = try #require(rt.presentedPose("overridden"))
        #expect(abs(over.scale - 1.25) < 0.01)
        #expect(abs(over.rotation - (-45.0 * .pi / 180.0)) < 0.01)

        let pressPt = try #require(rt.find("press_btn"))
        var t = 0.016
        rt.pointerDown(at: pressPt, at: t)
        for _ in 0..<20 {
            t += 0.016
            _ = rt.frame(at: t)
        }
        let heldScale = try #require(rt.presentedPose("press_btn")).scale
        #expect(heldScale < 0.95)
        rt.pointerUp(at: pressPt, at: t)
        for _ in 0..<60 {
            t += 0.016
            _ = rt.frame(at: t)
        }
        let restScale = try #require(rt.presentedPose("press_btn")).scale
        #expect(abs(restScale - 1.0) < 0.02)

        let els = rt.elements()
        let clipRoundChild = try #require(els.first { $0.key == "clip_round_child" })
        let clipBoolChild = try #require(els.first { $0.key == "clip_bool_child" })
        #expect(abs(clipRoundChild.visible[2] - 40.0) < 0.5 && abs(clipRoundChild.visible[3] - 40.0) < 0.5)
        #expect(abs(clipBoolChild.visible[2] - 40.0) < 0.5 && abs(clipBoolChild.visible[3] - 40.0) < 0.5)

        let baseR = try rectOf(rt, "base_box")
        let shiftedR = try rectOf(rt, "shifted_box")
        #expect(abs(shiftedR[0] - (baseR[0] + 40.0 + 15.0)) < 0.5)
        #expect(abs(shiftedR[1] - (baseR[1] - 10.0)) < 0.5)

        let bRect = try rectOf(rt, "plain_b")
        let hit = try #require(rt.elementAt(bRect[0] + 20.0, bRect[1] + 20.0))
        #expect(hit.key == "raised_a")
    }

    @Test("New props validate types and ranges with descriptive errors")
    func newPropsValidateTypesAndRanges() {
        let cases: [(String, String)] = [
            ("pressScale = 0", "pressScale"),
            ("pressScale = -0.5", "pressScale"),
            (#"pressScale = "0.9""#, "pressScale"),
            ("scale = -1", "scale"),
            ("scale = 0/0", "scale"),
            ("rotate = math.huge", "rotate"),
            (#"rotate = "45deg""#, "rotate"),
            ("origin = 0.5", "origin"),
            (#"origin = { x = "left" }"#, "origin.x"),
            ("origin = { y = 0/0 }", "origin.y"),
            (#"offset = "10px""#, "offset"),
            ("offset = { x = math.huge }", "offset.x"),
            ("outline = 123", "outline"),
            ("outlineWidth = -2", "outlineWidth"),
            (#"raise = "yes""#, "raise"),
            ("clip = -4", "clip"),
            ("clip = 0/0", "clip"),
            (#"clip = "round""#, "clip"),
            ("cols = 0", "cols"),
            ("cols = -2", "cols"),
            ("cols = 1.5", "cols"),
            ("aspect = 0", "aspect"),
            ("aspect = -1.5", "aspect"),
            (#"w = "-10%""#, "w"),
            (#"w = "abc%""#, "w"),
            (#"w = "%""#, "w"),
            (#"h = "NaN%""#, "h"),
        ]
        for (prop, expected) in cases {
            let src = "local ui = require(\"@rune/ui\")\nreturn { render = function() return ui.box({ \(prop) }) end }"
            let errs = propsRenderErrors(src)
            #expect(errs.contains { $0.contains(expected) }, "prop \(prop) should error naming \(expected), got \(errs)")
        }
    }

    @Test("cursor prop names pointer shapes including wait, all-scroll, one-way resize, alias, copy and rejects unknown")
    func cursorPropNamesAndRejectsUnknown() throws {
        let src = """
        local ui = require("@rune/ui")
        return {
            render = function()
                return ui.col({ w = 200, h = 400 }, {
                    ui.row({ key = "field", w = 200, h = 20, cursor = "text", onPress = function() end }, { "Field" }),
                    ui.row({ key = "busy", w = 200, h = 20, cursor = "wait", onPress = function() end }, { "Busy" }),
                    ui.row({ key = "pan", w = 200, h = 20, cursor = "all-scroll", onPress = function() end }, { "Pan" }),
                    ui.row({ key = "rn", w = 200, h = 20, cursor = "n-resize" }, {}),
                    ui.row({ key = "re", w = 200, h = 20, cursor = "e-resize" }, {}),
                    ui.row({ key = "rs", w = 200, h = 20, cursor = "s-resize" }, {}),
                    ui.row({ key = "rw", w = 200, h = 20, cursor = "w-resize" }, {}),
                    ui.row({ key = "al", w = 200, h = 20, cursor = "alias" }, {}),
                    ui.row({ key = "cp", w = 200, h = 20, cursor = "copy" }, {}),
                    ui.row({ key = "button", w = 200, h = 20, onPress = function() end }, { "Button" }),
                })
            end,
        }
        """
        let (rt, logs) = makePropsRuntime(src, viewport: Vec2(300, 400))
        #expect(!logs.entries.contains { $0.0 == .error }, "\(logs.entries)")

        let expected: [(String, Cursor)] = [
            ("field", .text),
            ("busy", .wait),
            ("pan", .allScroll),
            ("rn", .resizeN),
            ("re", .resizeE),
            ("rs", .resizeS),
            ("rw", .resizeW),
            ("al", .alias),
            ("cp", .copy),
            ("button", .default),
        ]
        var t = 0.016
        for (key, cursor) in expected {
            let r = try rectOf(rt, key)
            rt.pointerMove(to: Vec2(r[0] + r[2] / 2.0, r[1] + r[3] / 2.0), at: t)
            t += 0.016
            #expect(rt.currentCursor() == cursor, "cursor for \(key)")
        }

        let errors = propsRenderErrors("""
        local ui = require("@rune/ui")
        return { render = function() return ui.row({ cursor = "hand" }, { "x" }) end }
        """)
        #expect(errors.contains { $0.contains("unknown cursor hand") })
    }

    @Test("helpOpen holds tooltip open via El.helpOpen(true)")
    func helpOpenPropApplies() throws {
        let script = Script(
            name: "help_open",
            sources: Sources.single("""
            local ui = require("@rune/ui")
            return {
                render = function()
                    return ui.col({}, {
                        ui.box({ key = "copied", help = "Copied", helpOpen = true, w = 40, h = 20 }),
                        ui.box({ key = "plain", help = "Copy", helpOpen = false, w = 40, h = 20 }),
                    })
                end,
            }
            """)
        )
        #expect(script.error == nil)
        let el: El<Void> = script.renderUncached(name: "render", dark: true)
        #expect(script.log.isEmpty)
        let copied = el.children.first { $0.keyId == "copied" }
        let plain = el.children.first { $0.keyId == "plain" }
        #expect(copied?.a11yHelp == "Copied")
        #expect(copied?._cold?.helpOpen == true)
        #expect(plain?._cold?.helpOpen != true)
    }

    @Test("enter, exit, and layout decode and bad strings report errors")
    func enterExitLayoutDecodeAndErrors() {
        let src = """
        local ui = require("@rune/ui")
        local STYLE = table.freeze({ enter = "fade slide-up:24 spring:0.25:0.1", exit = "fade scale" })
        return {
            render = function()
                return ui.col({ layout = true }, {
                    ui.box({ key = "a", enter = "slide-left:12", exit = "none" }),
                    ui.box(STYLE, { key = "b" }),
                    ui.text("c", { enter = "fade spring:0.2" }),
                })
            end,
        }
        """
        let (_, logs) = makePropsRuntime(src)
        #expect(logs.entries.isEmpty)

        for (props, wanted) in [
            (#"enter = "wobble""#, "enter"),
            (#"exit = "spring:0""#, "exit"),
            ("enter = 3", "enter"),
            ("layout = 1", "layout"),
        ] {
            let badSrc = "local ui = require(\"@rune/ui\")\nreturn { render = function() return ui.box({ \(props) }) end }"
            let errs = propsRenderErrors(badSrc)
            #expect(errs.contains { $0.contains(wanted) }, "expected \(wanted) for \(props), got \(errs)")
        }
    }

    @Test("enter and exit animate and reduced motion drops all except none")
    func enterAndExitPlayAndReducedMotionKeepsOnlyNone() throws {
        let src = """
        local ui = require("@rune/ui")
        local shown = false
        return {
            render = function()
                return ui.col({ w = 300, h = 200, gap = 8 }, {
                    ui.row({ key = "toggle", w = 80, h = 24, onPress = function() shown = not shown end }, { "Toggle" }),
                    ui.box({ key = "s_slot", w = 60, h = 40 }, {
                        shown and ui.box({ key = "s", w = 60, h = 40, fill = "indicator", enter = "slide-up:24 spring:0.4", exit = "slide-up:24 spring:0.4" }),
                    }),
                    ui.box({ key = "n_slot", w = 60, h = 40 }, {
                        shown and ui.box({ key = "n", w = 60, h = 40, fill = "indicator", enter = "none", exit = "none" }),
                    }),
                })
            end,
        }
        """
        let (rt, logs) = makePropsRuntime(src, viewport: Vec2(320, 220))
        #expect(logs.entries.isEmpty)
        let rest = try rectOf(rt, "s_slot")[1]
        let btn = try #require(rt.find("toggle"))
        var now = 0.0
        func toggle() {
            now += 0.016
            rt.pointerDown(at: btn, at: now)
            rt.pointerUp(at: btn, at: now)
            _ = rt.frame(at: now)
            now += 0.05
            _ = rt.frame(at: now)
        }
        func settle() {
            for _ in 0..<200 {
                now += 0.016
                _ = rt.frame(at: now)
                if !rt.isAnimating { break }
            }
        }
        func shows(_ key: String) -> Bool {
            (rt.presented(key)?.opacity ?? 0.0) > 0.0
        }

        toggle()
        let yEnter = try rectOf(rt, "s")[1]
        #expect(yEnter > rest + 1.0 && yEnter <= rest + 24.0)
        #expect(rt.presented("n")?.opacity == 1.0)
        settle()
        #expect(abs(try rectOf(rt, "s")[1] - rest) < 0.5)

        toggle()
        let yExit = try rectOf(rt, "s")[1]
        #expect(yExit < rest - 1.0)
        #expect(!shows("n"))
        settle()

        rt.setSystemReducedMotion(true)
        toggle()
        let yEnterRM = try rectOf(rt, "s")[1]
        #expect(abs(yEnterRM - rest) < 0.5)
        let opacity = rt.presented("s")?.opacity ?? 0.0
        #expect(opacity < 1.0)
        #expect(rt.presented("n")?.opacity == 1.0)
        settle()
        toggle()
        if let sExit = rt.presented("s") {
            #expect(abs(sExit.rect[1] - rest) < 0.5)
        }
        #expect(!shows("n"))
    }

    @Test("shrink, truncate, and fadeOut preserve explicit minW regardless of prop order")
    func shrinkAndTruncatePreserveExplicitMinW() throws {
        let src = """
        local ui = require("@rune/ui")
        local LONG = "A very long single-line label that exceeds three hundred points when laid out at default size"
        local BASE = table.freeze({ w = 300, minW = 160, shrink = true })
        return {
            render = function()
                return ui.col({ w = 400, h = 400 }, {
                    ui.row({ w = 100 }, { ui.box({ key = "shrink_min", w = 300, h = 20, minW = 160, shrink = true }) }),
                    ui.row({ w = 200 }, { ui.box({ key = "shrink_mid", w = 300, h = 20, minW = 160, shrink = true }) }),
                    ui.row({ w = 100 }, { ui.box({ key = "shrink_auto", w = 300, h = 20, shrink = true }) }),
                    ui.row({ w = 100 }, { ui.box(BASE, { key = "shrink_zero", h = 20, minW = 0 }) }),
                    ui.row({ w = 100 }, { ui.text(LONG, { key = "trunc_min", minW = 160, truncate = true }) }),
                    ui.row({ w = 100 }, { ui.text(LONG, { key = "fade_min", minW = 160, fadeOut = true }) }),
                    ui.row({ w = 100 }, { ui.text(LONG, { key = "trunc_auto", truncate = true }) }),
                })
            end,
        }
        """
        let (rt, logs) = makePropsRuntime(src, viewport: Vec2(400, 400))
        #expect(logs.entries.isEmpty)
        #expect(try rectOf(rt, "shrink_min")[2] == 160.0)
        #expect(try rectOf(rt, "shrink_mid")[2] == 200.0)
        #expect(try rectOf(rt, "shrink_auto")[2] == 100.0)
        #expect(try rectOf(rt, "shrink_zero")[2] == 100.0)
        #expect(try rectOf(rt, "trunc_min")[2] == 160.0)
        #expect(try rectOf(rt, "fade_min")[2] == 160.0)
        #expect(try rectOf(rt, "trunc_auto")[2] == 100.0)
    }

    @Test("ui.text out-of-range placeholders error without integer overflow")
    func textPlaceholdersOutOfRangeNeverOverflow() {
        for (template, shown) in [
            ("{2147483647}", "{2147483647}"),
            ("{99999999999}", "{99999999999}"),
            ("{0}", "{0}"),
            ("{2}", "{2}"),
        ] {
            let src = "local ui = require(\"@rune/ui\")\nreturn { render = function() return ui.text(\"\(template)\", \"x\") end }"
            let errs = propsRenderErrors(src)
            let want = "ui.text: \(shown) has no value"
            #expect(errs.contains { $0.contains(want) }, "expected \(want) for \(template), got \(errs)")
        }

        let src = """
        local ui = require("@rune/ui")
        return {
            render = function()
                return ui.col({}, {
                    ui.text("{1} and {2}", { key = "filled" }, "a", 3),
                    ui.text("{-1} {} {x", { key = "literal" }, "a"),
                    ui.text("{01}!", "b"),
                })
            end,
        }
        """
        let (rt, logs) = makePropsRuntime(src)
        #expect(logs.entries.isEmpty)
        let tree = rt.accessibilityJSON()
        for words in ["a and 3", "{-1} {} {x", "b!"] {
            #expect(tree.contains(words), "expected \(words) in accessibility tree")
        }
    }

    @Test("dragAxis prop constrains touch drag and rejects invalid values")
    func dragAxisPropConstrainsTouchDragAndRejectsInvalid() throws {
        let drags = DragLogBox()
        let node = HostNode(name: "swipeRow") { (_: NodeArgs) -> El<Script> in
            Rune.el().onDrag { (_: inout Script, d: Drag, _) in
                drags.entries.append((d.phase, d.delta.x, d.isCancelled))
            }
        }
        let logs = PropsLogBox()
        let src = """
        local ui = require("@rune/ui")
        return {
            render = function()
                local rows = {}
                for i = 1, 15 do
                    rows[i] = ui.swipeRow({ key = "r" .. tostring(i), w = 200, h = 40, dragAxis = "x" })
                end
                return ui.col({ key = "list", w = 200, h = 160, scrollY = true }, rows)
            end,
        }
        """
        let options = ScriptOptions()
            .node(node)
            .onLog { level, msg in logs.entries.append((level, msg)) }
        let script = Script(name: "drag_axis_test", sources: Sources.single(src), options: options)
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(200, 160), pixelScale: 1.0, systemDark: true) { s, cx in
            s.view(cx)
        }
        _ = rt.frame(at: 0.0)
        #expect(logs.entries.isEmpty)

        let y0 = try rectOf(rt, "r1")[1]

        // Horizontal swipe drags swipeRow and leaves vertical list unmoved.
        rt.touch(id: 1, phase: .started, at: Vec2(100, 20), time: 0.0)
        rt.touch(id: 1, phase: .moved, at: Vec2(140, 22), time: 0.01)
        rt.touch(id: 1, phase: .ended, at: Vec2(140, 22), time: 0.02)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(drags.entries.contains { $0.0 == .move && $0.1 == 40.0 && !$0.2 })
        #expect(abs(try rectOf(rt, "r1")[1] - y0) < 0.5)

        // Vertical swipe pans the vertical list and cancels the drag.
        drags.entries.removeAll()
        rt.touch(id: 2, phase: .started, at: Vec2(100, 100), time: 0.1)
        rt.touch(id: 2, phase: .moved, at: Vec2(102, 40), time: 0.12)
        rt.touch(id: 2, phase: .ended, at: Vec2(102, 40), time: 0.14)
        _ = rt.frame(at: 0.16)
        #expect(y0 - (try rectOf(rt, "r1")[1]) >= 50.0)
        #expect(!drags.entries.contains { $0.0 == .move })
        let lastDrag = try #require(drags.entries.last)
        #expect(lastDrag.0 == .up)
        #expect(lastDrag.2 == true)

        // Valid "y" and nil succeed; invalid values report dragAxis error.
        #expect(propsRenderErrors(#"local ui = require("@rune/ui") return { render = function() return ui.box({ w = 20, h = 20, dragAxis = "y" }) end }"#).isEmpty)
        #expect(propsRenderErrors(#"local ui = require("@rune/ui") return { render = function() return ui.box({ w = 20, h = 20, dragAxis = nil }) end }"#).isEmpty)
        for bad in [#""z""#, #""horizontal""#, "123", "true"] {
            let badSrc = "local ui = require(\"@rune/ui\") return { render = function() return ui.box({ w = 20, h = 20, dragAxis = \(bad) }) end }"
            let errs = propsRenderErrors(badSrc)
            #expect(errs.contains { $0.contains("dragAxis") }, "expected dragAxis error for \(bad), got \(errs)")
        }
    }

    @Test("prop_key_with_interior_nul_reports_unknown_prop_instead_of_truncating")
    func propKeyWithInteriorNulReportsUnknownPropInsteadOfTruncating() {
        #if DEBUG
        let expectedLevel = LogLevel.error
        #else
        let expectedLevel = LogLevel.warn
        #endif
        for val in [##""#ff0000""##, "123"] {
            let src = "local ui = require(\"@rune/ui\")\nreturn { render = function() return ui.col({ [\"fill\\0x\"] = \(val) }) end }"
            let (_, logs) = makePropsRuntime(src, viewport: Vec2(200, 100))
            #expect(
                logs.entries.contains { $0.0 == expectedLevel && $0.1.contains("unknown prop `fill\\0x`") },
                "expected unknown prop diagnostic for `\(val)`, got \(logs.entries)"
            )
        }
    }
}
