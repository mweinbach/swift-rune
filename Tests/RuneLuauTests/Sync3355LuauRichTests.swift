import Foundation
import Testing
@testable import Rune
@testable import RuneLuau
import RuneMotion

// Ports `crates/rune-luau/src/ui/rich_tests.rs` from upstream 89c85b2aa (`onDrag`, `ui.rich`,
// `onLink`).

private final class Sync3355RichLogBox: @unchecked Sendable {
    var entries: [(LogLevel, String)] = []
}

private final class Sync3355RichSeen: @unchecked Sendable {
    var events: [LuauTable] = []
}

private func sync3355RichRuntime(_ src: String, viewport: Vec2) -> (Runtime<Script>, Sync3355RichLogBox, Sync3355RichSeen) {
    let logs = Sync3355RichLogBox()
    let seen = Sync3355RichSeen()
    let options = ScriptOptions()
        .onLog { level, msg in logs.entries.append((level, msg)) }
        .setup { host in
            let tbl = LuauTable()
            tbl.rawSet("record", value: .nativeFunction(LuauNativeFunction(name: "record") { _, _, args in
                if case .table(let t) = args.first ?? .nil {
                    seen.events.append(t)
                }
                return .values([])
            }))
            host.registerModule("@rune/host", value: .table(tbl))
        }
    let script = Script(name: "rich_drag_test", sources: Sources.single(src), options: options)
    #expect(script.error == nil, "start error: \(String(describing: script.error))")
    let rt = Runtime<Script>(state: script, viewport: viewport, pixelScale: 1.0, systemDark: true) { s, cx in
        s.view(cx)
    }
    rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
    _ = rt.frame(at: 0.0)
    return (rt, logs, seen)
}

private func sync3355RichErrors(_ src: String) -> [String] {
    let (_, logs, _) = sync3355RichRuntime(src, viewport: Vec2(300, 200))
    return logs.entries.filter { $0.0 == .error }.map(\.1)
}

private func sync3355RichRect(_ rt: Runtime<Script>, _ key: String) throws -> [Float] {
    try #require(rt.presented(key), "missing element \(key)").rect
}

private func fnum(_ t: LuauTable, _ field: String) -> Double {
    t.rawGet(field).asNumber ?? .nan
}

private func fstr(_ t: LuauTable, _ field: String) -> String? {
    if case .string(let s) = t.rawGet(field) { return s }
    return nil
}

private func fbool(_ t: LuauTable, _ field: String) -> Bool? {
    if case .bool(let b) = t.rawGet(field) { return b }
    return nil
}

private func describe(_ events: [LuauTable]) -> String {
    events.map { t in
        "{" + t.hashOrder.compactMap { k -> String? in
            guard case .string(let name) = k else { return nil }
            return "\(name)=\(t.rawGet(name))"
        }.joined(separator: ", ") + "}"
    }.joined(separator: " ")
}

@Suite("Sync3355 Luau onDrag, ui.rich and onLink (upstream 89c85b2aa)")
struct Sync3355LuauRichTests {
    @Test("onDrag delivers down/move/up with coords, clamped fractions and deltas")
    func onDragDeliversDownMoveUp() throws {
        let src = """
        local ui = require("@rune/ui")
        local host = require("@rune/host")
        return {
            render = function()
                return ui.col({ w = 300, h = 200, pad = 20 }, {
                    ui.box({
                        key = "pad",
                        w = 100,
                        h = 50,
                        fill = "indicator",
                        onDrag = function(e)
                            host.record(e)
                        end,
                    }),
                })
            end,
        }
        """
        let (rt, logs, seen) = sync3355RichRuntime(src, viewport: Vec2(300, 200))
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")

        let r = try sync3355RichRect(rt, "pad")
        // Press at (25, 10) inside the 100x50 pad -> fx=0.25, fy=0.20, dx=0, dy=0.
        rt.pointerDown(at: Vec2(r[0] + 25.0, r[1] + 10.0), at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)
        // Drag past the right edge (+125, +25) -> x=150, y=35, fx clamps to 1.0, fy=0.70, dx=125, dy=25.
        rt.pointerMove(to: Vec2(r[0] + 150.0, r[1] + 35.0), at: 2.0 / 60.0)
        _ = rt.frame(at: 2.0 / 60.0)
        rt.pointerUp(at: Vec2(r[0] + 150.0, r[1] + 35.0), at: 3.0 / 60.0)
        _ = rt.frame(at: 3.0 / 60.0)

        let events = seen.events
        try #require(events.count == 3, "expected down/move/up, got \(describe(events))")

        let down = events[0]
        #expect(fstr(down, "kind") == "drag")
        #expect(fstr(down, "key") == "pad")
        #expect(fstr(down, "phase") == "down")
        #expect(fbool(down, "cancelled") == false)
        #expect(abs(fnum(down, "x") - 25.0) < 0.5, "down x: \(describe([down]))")
        #expect(abs(fnum(down, "y") - 10.0) < 0.5, "down y: \(describe([down]))")
        #expect(abs(fnum(down, "fx") - 0.25) < 1e-2, "down fx: \(describe([down]))")
        #expect(abs(fnum(down, "fy") - 0.20) < 1e-2, "down fy: \(describe([down]))")
        #expect(abs(fnum(down, "dx")) < 1e-3, "down dx: \(describe([down]))")
        #expect(abs(fnum(down, "dy")) < 1e-3, "down dy: \(describe([down]))")

        let mv = events[1]
        #expect(fstr(mv, "phase") == "move")
        #expect(abs(fnum(mv, "x") - 150.0) < 0.5, "move x: \(describe([mv]))")
        #expect(abs(fnum(mv, "y") - 35.0) < 0.5, "move y: \(describe([mv]))")
        #expect(abs(fnum(mv, "fx") - 1.0) < 1e-3, "move fx clamps to 1: \(describe([mv]))")
        #expect(abs(fnum(mv, "fy") - 0.70) < 1e-2, "move fy: \(describe([mv]))")
        #expect(abs(fnum(mv, "dx") - 125.0) < 0.5, "move dx: \(describe([mv]))")
        #expect(abs(fnum(mv, "dy") - 25.0) < 0.5, "move dy: \(describe([mv]))")

        let up = events[2]
        #expect(fstr(up, "phase") == "up")
        #expect(fbool(up, "cancelled") == false)
    }

    @Test("onDrag reports cancellation, respects disabled and validates its type")
    func onDragReportsCancellationRespectsDisabledAndValidatesType() throws {
        let src = """
        local ui = require("@rune/ui")
        local host = require("@rune/host")
        return {
            render = function()
                return ui.col({ w = 240, h = 200, gap = 8 }, {
                    ui.box({ key = "active", w = 100, h = 40, fill = "indicator", onDrag = function(e) host.record(e) end }),
                    ui.box({ key = "off", w = 100, h = 40, fill = "indicator", disabled = true, onDrag = function(e) host.record(e) end }),
                })
            end,
        }
        """
        let (rt, logs, seen) = sync3355RichRuntime(src, viewport: Vec2(240, 200))
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")

        let a = try #require(rt.find("active"))
        rt.pointerDown(at: a, at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)
        rt.cancelPointer(at: 2.0 / 60.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(seen.events.last.flatMap { fstr($0, "phase") } == "up", "cancel ends with up: \(describe(seen.events))")
        #expect(seen.events.last.flatMap { fbool($0, "cancelled") } == true, "cancel sets cancelled=true: \(describe(seen.events))")

        seen.events.removeAll()
        let o = try #require(rt.find("off"))
        rt.pointerDown(at: o, at: 3.0 / 60.0)
        rt.pointerMove(to: Vec2(o.x + 20.0, o.y), at: 3.0 / 60.0)
        rt.pointerUp(at: Vec2(o.x + 20.0, o.y), at: 3.0 / 60.0)
        _ = rt.frame(at: 3.0 / 60.0)
        #expect(seen.events.isEmpty, "disabled onDrag must not fire: \(describe(seen.events))")

        let errs = sync3355RichErrors(#"local ui = require("@rune/ui") return { render = function() return ui.box({ onDrag = 42 }) end }"#)
        #expect(errs.contains { $0.contains("onDrag") }, "expected onDrag type error, got \(errs)")
    }

    @Test("onDrag works with dragAxis on a touch scroll")
    func onDragWorksWithDragAxisOnTouchScroll() throws {
        let src = """
        local ui = require("@rune/ui")
        local host = require("@rune/host")
        return {
            render = function()
                local rows = {}
                for i = 1, 12 do
                    rows[i] = ui.box({
                        key = "r" .. tostring(i),
                        w = 200,
                        h = 40,
                        dragAxis = "x",
                        onDrag = function(e) host.record(e) end,
                    })
                end
                return ui.col({ key = "list", w = 200, h = 160, scrollY = true }, rows)
            end,
        }
        """
        let (rt, logs, seen) = sync3355RichRuntime(src, viewport: Vec2(200, 160))
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")

        rt.touch(id: 1, phase: .started, at: Vec2(100, 20), time: 0.0)
        rt.touch(id: 1, phase: .moved, at: Vec2(145, 21), time: 0.01)
        rt.touch(id: 1, phase: .ended, at: Vec2(145, 21), time: 0.02)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(
            seen.events.contains { fstr($0, "phase") == "move" && abs(fnum($0, "dx") - 45.0) < 0.5 && fbool($0, "cancelled") == false },
            "expected horizontal touch drag move: \(describe(seen.events))"
        )
    }

    @Test("ui.rich builds spans, strikes, links and shapes sized runs")
    func uiRichBuildsSpansStrikesLinksAndShapesSizedRuns() throws {
        let src = """
        local ui = require("@rune/ui")
        local RED, BLUE = ui.hex("#ff0000"), ui.hex("#0000ff")
        local STYLE = table.freeze({ color = RED })
        return {
            render = function()
                return ui.col({ w = 360, gap = 8 }, {
                    ui.rich({
                        "héllo ",
                        false,
                        nil,
                        { text = "世界", color = BLUE, bold = true, italic = true, underline = true, strike = true },
                        " ",
                        { text = "w600", bold = true, weight = "semibold", mono = true, strike = RED, underline = RED },
                        " ",
                        { text = "docs", href = "https://example.com/docs", underline = true },
                        " ",
                        42,
                    }, STYLE, { key = "mixed" }),
                    ui.rich({ "small" }, { key = "small" }),
                    ui.rich({ { text = "BIG", size = 36 } }, { key = "big" }),
                })
            end,
        }
        """
        let recorder = LuauRich.Recorder()
        let (rt, logs, _) = LuauRich.$recorder.withValue(recorder) {
            sync3355RichRuntime(src, viewport: Vec2(360, 300))
        }
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")

        let mixedInfo = try #require(rt.elements().first { $0.key == "mixed" })
        #expect(mixedInfo.text == "héllo 世界 w600 docs 42", "text: \(String(describing: mixedInfo.text)), applied: \(recorder.applied.map(\.content))")
        let hSmall = try sync3355RichRect(rt, "small")[3]
        let hBig = try sync3355RichRect(rt, "big")[3]
        #expect(hBig > hSmall * 1.8, "size=36 span should grow line height: small=\(hSmall), big=\(hBig)")

        let mixed = try #require(recorder.applied.first { $0.content == "héllo 世界 w600 docs 42" }, "mixed applied")
        let red = try #require(Color.hex("#ff0000"))
        let blue = try #require(Color.hex("#0000ff"))

        // Byte offsets: "héllo " = 7 bytes; "世界" = 6 bytes (7..13); " " = 13..14; "w600" = 14..18; " " = 18..19; "docs" = 19..23.
        try #require(mixed.spans.count == 3, "spans: \(mixed.spans)")
        let s0 = mixed.spans[0]
        #expect((s0.start, s0.end) == (7, 13))
        #expect(s0.color == blue)
        #expect(s0.weight == 700.0)
        #expect(s0.italic)
        #expect(s0.underline == blue, "underline=true inherits segment color")

        let s1 = mixed.spans[1]
        #expect((s1.start, s1.end) == (14, 18))
        #expect(s1.weight == 600.0, "explicit weight wins over bold")
        #expect(s1.mono)
        #expect(s1.underline == red)

        let s2 = mixed.spans[2]
        #expect((s2.start, s2.end) == (19, 23))
        #expect(s2.underline == red, "underline=true without segment color inherits frozen STYLE color")

        #expect(mixed.strikes == [LuauRich.Strike(start: 7, end: 13, color: nil), LuauRich.Strike(start: 14, end: 18, color: red)])
        #expect(mixed.links == [LuauRich.LinkRange(start: 19, end: 23, href: "https://example.com/docs")])
    }

    @Test("ui.rich href fires onLink and respects disabled")
    func uiRichHrefFiresOnLinkAndRespectsDisabled() throws {
        let src = """
        local ui = require("@rune/ui")
        local host = require("@rune/host")
        return {
            render = function()
                return ui.col({ w = 240, h = 120, gap = 8 }, {
                    ui.rich({ { text = "Open Docs", href = "https://example.com/docs", underline = true } }, {
                        key = "lnk",
                        onLink = function(e) host.record(e) end,
                    }),
                    ui.rich({ { text = "Disabled Link", href = "https://example.com/off" } }, {
                        key = "off",
                        disabled = true,
                        onLink = function(e) host.record(e) end,
                    }),
                })
            end,
        }
        """
        let (rt, logs, seen) = sync3355RichRuntime(src, viewport: Vec2(240, 120))
        #expect(logs.entries.isEmpty, "unexpected logs: \(logs.entries)")

        let r = try sync3355RichRect(rt, "lnk")
        let p = Vec2(r[0] + 12.0, r[1] + r[3] * 0.5)
        rt.pointerMove(to: p, at: 1.0 / 60.0)
        rt.pointerDown(at: p, at: 1.0 / 60.0)
        rt.pointerUp(at: p, at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)
        try #require(seen.events.count == 1, "expected 1 link click: \(describe(seen.events))")
        #expect(fstr(seen.events[0], "kind") == "link")
        #expect(fstr(seen.events[0], "key") == "lnk")
        #expect(fstr(seen.events[0], "href") == "https://example.com/docs")

        seen.events.removeAll()
        let ro = try sync3355RichRect(rt, "off")
        let op = Vec2(ro[0] + 12.0, ro[1] + ro[3] * 0.5)
        rt.pointerMove(to: op, at: 2.0 / 60.0)
        rt.pointerDown(at: op, at: 2.0 / 60.0)
        rt.pointerUp(at: op, at: 2.0 / 60.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(seen.events.isEmpty, "disabled onLink must not fire: \(describe(seen.events))")
    }

    @Test("ui.rich rejects bad arguments and unknown segment props")
    func uiRichRejectsBadArgumentsAndUnknownSegmentProps() {
        let cases: [(String, String)] = [
            (#""plain""#, "ui.rich needs a list"),
            (#"{ true }"#, "segment 1"),
            (#"{ { color = "indicator" } }"#, "needs a text string"),
            (#"{ { text = "a", bold = "yes" } }"#, "bold"),
            (#"{ { text = "a", weight = "heavy" } }"#, "weight"),
            (#"{ { text = "a", size = 0 } }"#, "size"),
            (#"{ { text = "a", italic = 1 } }"#, "italic"),
            (#"{ { text = "a", underline = 3 } }"#, "underline"),
            (#"{ { text = "a", strike = 3 } }"#, "strike"),
            (#"{ { text = "a", href = "" } }"#, "href"),
            (#"{ { text = "a", href = 9 } }"#, "href"),
            (#"{ { text = "a", colour = "indicator" } }"#, "unknown prop `colour`"),
        ]
        for (expr, want) in cases {
            let src = "local ui = require(\"@rune/ui\") return { render = function() return ui.rich(\(expr)) end }"
            let errs = sync3355RichErrors(src)
            #expect(errs.contains { $0.contains(want) }, "expected \(want) for \(expr), got \(errs)")
        }
    }
}
