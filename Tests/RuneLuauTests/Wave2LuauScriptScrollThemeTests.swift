import Foundation
import Testing
@testable import Rune
@testable import RuneLuau

private final class CellBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

private func evalData(_ script: Script, fn: LuauValue) throws -> LuauData {
    let out = try script.evalFn(fn)
    return LuauData.fromLuau(out.first ?? .nil)
}

private func evalExport(_ script: Script, _ name: String) throws -> LuauData {
    let fn = try #require(script.module?.rawGet(name))
    return try evalData(script, fn: fn)
}

private func rectIn(_ rt: Runtime<Script>, _ key: String) throws -> [Float] {
    try #require(rt.presented(key), "missing element \(key)").rect
}

@Suite("Wave 2 Luau Script, Scroll, Functions, Rows & ReducedMotion Tests")
struct Wave2LuauScriptScrollThemeTests {

    // MARK: - functions_tests.rs

    private static let tryRenderSrc = """
    local ui = require("@rune/ui")
    return {
        render = function()
            return ui.text("main")
        end,
        good = function(view, label)
            return ui.text(label)
        end,
        bad = function(view)
            error("boom")
        end,
    }
    """

    @Test("tryRenderFn returns element on success and throws logged ScriptError on failure")
    func tryRenderFnReturnsElementOrError() throws {
        let script = Script(name: "try_render", sources: Sources.single(Self.tryRenderSrc))
        #expect(script.error == nil)

        let good = try #require(script.module?.rawGet("good"))
        let el: El<Void> = try script.tryRenderFn(dark: false, fn: good, args: [.string("hello")])
        #expect(el.plainText == "hello")

        let bad = try #require(script.module?.rawGet("bad"))
        do {
            let _: El<Void> = try script.tryRenderFn(dark: false, fn: bad)
            Issue.record("expected tryRenderFn to throw")
        } catch let err as ScriptError {
            #expect(err.message.contains("boom"))
            #expect(script.log.contains { $0.message.contains("boom") })
        }
    }

    @Test("tryRenderFn returns stored startup failure without entering VM")
    func tryRenderFnReturnsStoredFailure() throws {
        let good = Script(name: "try_render_good", sources: Sources.single(Self.tryRenderSrc))
        let f = try #require(good.module?.rawGet("good"))

        let failed = Script(name: "try_render_failed", sources: Sources.single(#"error("start failed")"#))
        let stored = try #require(failed.error)
        do {
            let _: El<Void> = try failed.tryRenderFn(dark: false, fn: f, args: [.string("hello")])
            Issue.record("expected stored failure")
        } catch let err as ScriptError {
            #expect(err == stored)
            #expect(failed.metrics.renders == 0)
        }
    }

    @Test("renderFn dark switch invalidates surface, view:Memo, ui.each, and ui.virtualList")
    func renderFnDarkSwitchInvalidatesAllMemos() throws {
        struct Host {
            var script: Script
            var panel: LuauValue
            var dark: Bool
        }
        let memoSeen = CellBox<(Bool, Color)?>(nil)
        let rowSeen = CellBox<(Bool, Color)?>(nil)

        let memoProbe = HostNode(name: "memoProbe") { (args: NodeArgs) -> El<Host> in
            memoSeen.value = (args.dark, args.palette("bg") ?? .transparent)
            return Rune.text(args.dark ? "m-dark" : "m-light")
        }
        let rowProbe = HostNode(name: "rowProbe") { (args: NodeArgs) -> El<Host> in
            rowSeen.value = (args.dark, args.palette("bg") ?? .transparent)
            return Rune.text(args.dark ? "r-dark" : "r-light")
        }

        let src = """
        local ui = require("@rune/ui")
        local renderBuilds = 0
        local memoBuilds = 0
        local eachBuilds = 0
        local rowBuilds = 0
        local lastViewDark = nil
        local lastRowViewDark = nil
        local items = { { id = "x", v = 1 } }
        return {
            panel = function(view)
                renderBuilds += 1
                lastViewDark = view.dark
                return ui.col({ w = 240, h = 240 }, {
                    view:Memo("card", 1, function()
                        memoBuilds += 1
                        return ui.memoProbe({ key = "mprobe" })
                    end),
                    ui.col({}, ui.each(items, "id", "v", function()
                        eachBuilds += 1
                        return ui.text(if view.dark then "e-dark" else "e-light")
                    end)),
                    ui.virtualList({
                        key = "vlist",
                        w = 240,
                        h = 120,
                        count = 2,
                        estimatedRowHeight = 30,
                        version = 1,
                        rowVersions = { 1, 1 },
                        renderRow = function(i)
                            rowBuilds += 1
                            lastRowViewDark = view.dark
                            return ui.row({ w = 240, h = 30 }, { ui.rowProbe({ key = "rprobe-" .. i }) })
                        end,
                    }),
                })
            end,
            stats = function()
                return {
                    renderBuilds = renderBuilds,
                    memoBuilds = memoBuilds,
                    eachBuilds = eachBuilds,
                    rowBuilds = rowBuilds,
                    viewDark = lastViewDark,
                    rowViewDark = lastRowViewDark,
                }
            end,
        }
        """
        let options = ScriptOptions().node(memoProbe).node(rowProbe)
        let script = Script(name: "render_fn_theme", sources: Sources.single(src), options: options)
        #expect(script.error == nil)
        let panel = try #require(script.module?.rawGet("panel"))
        let statsFn = try #require(script.module?.rawGet("stats"))

        let rt = Runtime<Host>(
            state: Host(script: script, panel: panel, dark: false),
            viewport: Vec2(240, 240),
            pixelScale: 1.0,
            systemDark: true
        ) { s, _ in
            s.script.renderFn("panel", version: 1, dark: s.dark, fn: s.panel)
        }
        _ = rt.frame(at: 0.0)
        #expect(rt.state.script.log.isEmpty)

        let lightBg = Tok.theme(dark: false).bg
        let darkBg = Tok.theme(dark: true).bg

        let s0 = try evalData(rt.state.script, fn: statsFn)
        #expect(s0.get("viewDark") == .bool(false))
        #expect(s0.get("rowViewDark") == .bool(false))
        #expect(s0.get("renderBuilds").asInt64 == 1)
        #expect(s0.get("memoBuilds").asInt64 == 1)
        #expect(s0.get("eachBuilds").asInt64 == 1)
        #expect(s0.get("rowBuilds").asInt64 == 2)
        #expect(memoSeen.value?.0 == false && memoSeen.value?.1 == lightBg)
        #expect(rowSeen.value?.0 == false && rowSeen.value?.1 == lightBg)

        let callsLight = rt.state.script.metrics.vmCalls
        rt.invalidate()
        _ = rt.frame(at: 0.016)
        #expect(rt.state.script.metrics.vmCalls == callsLight)

        rt.update(at: 0.032) { s, _ in s.dark = true }
        _ = rt.frame(at: 0.032)
        let s1 = try evalData(rt.state.script, fn: statsFn)
        #expect(s1.get("viewDark") == .bool(true))
        #expect(s1.get("rowViewDark") == .bool(true))
        #expect(s1.get("renderBuilds").asInt64 == 2)
        #expect(s1.get("memoBuilds").asInt64 == 2)
        #expect(s1.get("eachBuilds").asInt64 == 2)
        #expect(s1.get("rowBuilds").asInt64 == 4)
        #expect(memoSeen.value?.0 == true && memoSeen.value?.1 == darkBg)
        #expect(rowSeen.value?.0 == true && rowSeen.value?.1 == darkBg)

        let callsDark = rt.state.script.metrics.vmCalls
        rt.invalidate()
        _ = rt.frame(at: 0.048)
        #expect(rt.state.script.metrics.vmCalls == callsDark)

        rt.update(at: 0.064) { s, _ in s.dark = false }
        _ = rt.frame(at: 0.064)
        let s2 = try evalData(rt.state.script, fn: statsFn)
        #expect(s2.get("viewDark") == .bool(false))
        #expect(s2.get("rowViewDark") == .bool(false))
        #expect(s2.get("renderBuilds").asInt64 == 3)
        #expect(s2.get("memoBuilds").asInt64 == 3)
        #expect(s2.get("eachBuilds").asInt64 == 3)
        #expect(s2.get("rowBuilds").asInt64 == 6)
        #expect(memoSeen.value?.0 == false && memoSeen.value?.1 == lightBg)
        #expect(rowSeen.value?.0 == false && rowSeen.value?.1 == lightBg)
    }

    @Test("Two renderFn surfaces with opposite themes both stay cached without thrashing")
    func renderFnTwoSurfacesOppositeThemesStayCached() throws {
        struct Host {
            var script: Script
            var panel: LuauValue
        }
        let seen = CellBox<[(String, Bool)]>([])
        let probe = HostNode(name: "themeProbe") { (args: NodeArgs) -> El<Host> in
            seen.value.append((args.string("tag") ?? "", args.dark))
            return Rune.el()
        }
        let src = """
        local ui = require("@rune/ui")
        local builds = 0
        return {
            panel = function(view, tag)
                builds += 1
                return ui.col({ w = 200, h = 80 }, {
                    view:Memo("m-" .. tag, 1, function()
                        return ui.themeProbe({ key = "p-" .. tag, tag = tag .. "-memo" })
                    end),
                    ui.virtualList({
                        key = "vl-" .. tag,
                        w = 200,
                        h = 40,
                        count = 1,
                        estimatedRowHeight = 30,
                        version = 1,
                        renderRow = function()
                            return ui.row({ w = 200, h = 30 }, {
                                ui.themeProbe({ key = "r-" .. tag, tag = tag .. "-row" }),
                            })
                        end,
                    }),
                })
            end,
            builds = function() return builds end,
        }
        """
        let script = Script(name: "two_themes", sources: Sources.single(src), options: ScriptOptions().node(probe))
        #expect(script.error == nil)
        let panel = try #require(script.module?.rawGet("panel"))
        let buildsFn = try #require(script.module?.rawGet("builds"))

        let rt = Runtime<Host>(
            state: Host(script: script, panel: panel),
            viewport: Vec2(200, 200),
            pixelScale: 1.0,
            systemDark: true
        ) { s, _ in
            Rune.col().size(200, 200).children([
                s.script.renderFn("dark_pane", version: 1, dark: true, fn: s.panel, args: [.string("dark")]),
                s.script.renderFn("light_pane", version: 1, dark: false, fn: s.panel, args: [.string("light")]),
            ])
        }
        _ = rt.frame(at: 0.0)
        #expect(rt.state.script.log.isEmpty)
        #expect(try evalData(rt.state.script, fn: buildsFn).asInt64 == 2)
        #expect(seen.value.contains { $0.0 == "dark-memo" && $0.1 == true })
        #expect(seen.value.contains { $0.0 == "dark-row" && $0.1 == true })
        #expect(seen.value.contains { $0.0 == "light-memo" && $0.1 == false })
        #expect(seen.value.contains { $0.0 == "light-row" && $0.1 == false })

        let callsBefore = rt.state.script.metrics.vmCalls
        rt.invalidate()
        _ = rt.frame(at: 0.016)
        #expect(rt.state.script.metrics.vmCalls == callsBefore)
    }

    @Test("tryRenderFn dark switch invalidates inner view:Memo, ui.each, and ui.virtualList")
    func tryRenderFnDarkSwitchInvalidatesInnerMemos() throws {
        struct Host {
            var script: Script
            var panel: LuauValue
            var dark: Bool
        }
        let src = """
        local ui = require("@rune/ui")
        local memoBuilds = 0
        local eachBuilds = 0
        local rowBuilds = 0
        local items = { { id = "a", v = 1 } }
        return {
            panel = function(view)
                return ui.col({ w = 200, h = 160 }, {
                    view:Memo("inner", 1, function()
                        memoBuilds += 1
                        return ui.text(if view.dark then "m-dark" else "m-light")
                    end),
                    ui.col({}, ui.each(items, "id", "v", function()
                        eachBuilds += 1
                        return ui.text(if view.dark then "e-dark" else "e-light")
                    end)),
                    ui.virtualList({
                        key = "vl",
                        w = 200,
                        h = 80,
                        count = 2,
                        estimatedRowHeight = 30,
                        version = 1,
                        renderRow = function()
                            rowBuilds += 1
                            return ui.box({ w = 200, h = 30 }, { ui.text(if view.dark then "r-dark" else "r-light") })
                        end,
                    }),
                })
            end,
            counts = function()
                return { memo = memoBuilds, each = eachBuilds, row = rowBuilds }
            end,
        }
        """
        let script = Script(name: "try_render_theme", sources: Sources.single(src))
        #expect(script.error == nil)
        let panel = try #require(script.module?.rawGet("panel"))
        let countsFn = try #require(script.module?.rawGet("counts"))

        let rt = Runtime<Host>(
            state: Host(script: script, panel: panel, dark: false),
            viewport: Vec2(200, 160),
            pixelScale: 1.0,
            systemDark: true
        ) { s, _ in
            (try? s.script.tryRenderFn(dark: s.dark, fn: s.panel)) ?? Rune.el()
        }
        _ = rt.frame(at: 0.0)
        let c0 = try evalData(rt.state.script, fn: countsFn)
        #expect(c0.get("memo").asInt64 == 1)
        #expect(c0.get("each").asInt64 == 1)
        #expect(c0.get("row").asInt64 == 2)

        rt.invalidate()
        _ = rt.frame(at: 0.016)
        let cSteady = try evalData(rt.state.script, fn: countsFn)
        #expect(cSteady.get("memo").asInt64 == 1)
        #expect(cSteady.get("each").asInt64 == 1)
        #expect(cSteady.get("row").asInt64 == 2)

        rt.update(at: 0.032) { s, _ in s.dark = true }
        _ = rt.frame(at: 0.032)
        let c1 = try evalData(rt.state.script, fn: countsFn)
        #expect(c1.get("memo").asInt64 == 2)
        #expect(c1.get("each").asInt64 == 2)
        #expect(c1.get("row").asInt64 == 4)

        rt.update(at: 0.048) { s, _ in s.dark = false }
        _ = rt.frame(at: 0.048)
        let c2 = try evalData(rt.state.script, fn: countsFn)
        #expect(c2.get("memo").asInt64 == 3)
        #expect(c2.get("each").asInt64 == 3)
        #expect(c2.get("row").asInt64 == 6)
    }

    // MARK: - ui/rows_tests.rs

    @Test("ui.virtualList rowVersions rebuilds only changed row and calls rowKey once per row")
    func virtualListRowVersionsAndSingleRowKeyCall() throws {
        let src1 = """
        local ui = require("@rune/ui")
        local builds = { 0, 0, 0, 0 }
        local versions = { 1, 1, 1, 1 }
        return {
            render = function()
                return ui.virtualList({
                    key = "vlist",
                    w = 200,
                    h = 200,
                    count = 4,
                    estimatedRowHeight = 30,
                    version = 1,
                    rowVersions = versions,
                    renderRow = function(i)
                        builds[i] += 1
                        return ui.box({ w = 200, h = 30 }, { ui.text("row-" .. i .. "-v" .. versions[i]) })
                    end,
                })
            end,
            bumpSecond = function()
                versions[2] += 1
            end,
            builds = function() return builds end,
        }
        """
        let script1 = Script(name: "vlist_row_versions", sources: Sources.single(src1))
        #expect(script1.error == nil)
        let rt1 = Runtime<Script>(state: script1, viewport: Vec2(200, 200), pixelScale: 1.0) { s, cx in s.view(cx) }
        _ = rt1.frame(at: 0.0)
        #expect(try evalExport(rt1.state, "builds") == .list([1, 1, 1, 1]))

        let callsBefore = rt1.state.metrics.vmCalls
        rt1.invalidate()
        _ = rt1.frame(at: 0.016)
        #expect(rt1.state.metrics.vmCalls == callsBefore)

        try rt1.state.call("bumpSecond")
        rt1.invalidate()
        _ = rt1.frame(at: 0.032)
        #expect(try evalExport(rt1.state, "builds") == .list([1, 2, 1, 1]))

        // rowKey called once per row per list build (not twice)
        let src2 = """
        local ui = require("@rune/ui")
        local ids = { "a", "b", "c", "d", "e", "f" }
        local listVersion = 1
        local keyCalls = { 0, 0, 0, 0, 0, 0 }
        local rowBuilds = 0
        return {
            render = function()
                return ui.virtualList({
                    key = "vlist",
                    w = 200,
                    h = 300,
                    count = #ids,
                    estimatedRowHeight = 30,
                    version = listVersion,
                    rowKey = function(i)
                        keyCalls[i] += 1
                        return ids[i]
                    end,
                    renderRow = function(i)
                        rowBuilds += 1
                        return ui.box({ w = 200, h = 30 }, { ui.text(ids[i]) })
                    end,
                })
            end,
            reorder = function()
                ids = { "f", "e", "d", "c", "b", "a" }
                listVersion += 1
                for i = 1, #keyCalls do keyCalls[i] = 0 end
            end,
            stats = function()
                return { keyCalls = keyCalls, rowBuilds = rowBuilds }
            end,
        }
        """
        let script2 = Script(name: "vlist_row_key_once", sources: Sources.single(src2))
        #expect(script2.error == nil)
        let rt2 = Runtime<Script>(state: script2, viewport: Vec2(200, 300), pixelScale: 1.0) { s, cx in s.view(cx) }
        _ = rt2.frame(at: 0.0)
        #expect(rt2.state.log.isEmpty)
        let st0 = try evalExport(rt2.state, "stats")
        #expect(st0.get("rowBuilds").asInt64 == 6)
        #expect(st0.get("keyCalls") == .list([1, 1, 1, 1, 1, 1]))

        try rt2.state.call("reorder")
        rt2.invalidate()
        _ = rt2.frame(at: 0.016)
        let st1 = try evalExport(rt2.state, "stats")
        #expect(st1.get("keyCalls") == .list([1, 1, 1, 1, 1, 1]))
    }

    // MARK: - script_tests.rs

    @Test("task.wait and task.delay after idle virtual-clock frames count from press/call frame")
    func taskWaitAndDelayAfterIdleFrames() throws {
        let src = """
        local ui = require("@rune/ui")
        local started = 0
        local finished = 0
        local waited = -1
        return {
            render = function()
                return ui.col({}, {
                    ui.row({
                        key = "btn",
                        w = 100,
                        h = 40,
                        onPress = function()
                            started += 1
                            waited = task.wait(0.2)
                            finished += 1
                        end,
                    }, { ui.text("Go") }),
                })
            end,
            state = function()
                return { started = started, finished = finished, waited = waited }
            end,
        }
        """
        let script = Script(name: "wait_after_idle", sources: Sources.single(src))
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(200, 100), pixelScale: 1.0) { s, cx in s.view(cx) }
        rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rt.frame(at: 0.0)

        let callsBefore = rt.state.metrics.vmCalls
        var t = 0.0
        for _ in 0..<20 {
            t += 0.1
            _ = rt.frame(at: t)
        }
        #expect(rt.state.metrics.vmCalls == callsBefore)

        let btn = try #require(rt.find("btn"))
        t += 0.01
        rt.pointerDown(at: btn, at: t)
        rt.pointerUp(at: btn, at: t)
        _ = rt.frame(at: t)

        let afterPress = try rt.state.query("state")
        #expect(afterPress.get("started").asInt64 == 1)
        #expect(afterPress.get("finished").asInt64 == 0)

        for _ in 0..<3 {
            t += 0.05
            _ = rt.frame(at: t)
        }
        let beforeDue = try rt.state.query("state")
        #expect(beforeDue.get("finished").asInt64 == 0)

        t += 0.06
        _ = rt.frame(at: t)
        let afterDue = try rt.state.query("state")
        #expect(afterDue.get("finished").asInt64 == 1)
        let waited = try #require(afterDue.get("waited").asDouble)
        #expect(waited >= 0.19 && waited <= 0.25)
    }

    @Test("task.delay/wait with huge, NaN, negative, and replaced deadlines never panic")
    func taskDelayWaitEdgeCasesAndReplacement() throws {
        let src = """
        local fired = {}
        local function mark(name) return function() fired[name] = (fired[name] or 0) + 1 end end
        return {
            start = function()
                task.delay(math.huge, mark("huge"))
                task.delay(1e30, mark("big"))
                task.delay(0/0, mark("nan"))
                task.delay(-1, mark("negative"))
                task.delay(0, mark("zero"))
                task.spawn(function()
                    task.wait(math.huge)
                    mark("wait_huge")()
                end)
                task.spawn(function()
                    task.wait(0/0)
                    mark("wait_nan")()
                end)
            end,
            state = function() return fired end,
        }
        """
        let script = Script(name: "non_finite_waits", sources: Sources.single(src))
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in Rune.el() }
        rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rt.frame(at: 0.0)
        try rt.state.call("start")
        for i in 1...5 {
            _ = rt.frame(at: Double(i) * 0.1)
        }
        let fired = try rt.state.query("state")
        for name in ["nan", "negative", "zero", "wait_nan"] {
            #expect(fired.get(name).asInt64 == 1, "\(name) should resume once")
        }
        for name in ["huge", "big", "wait_huge"] {
            #expect(fired.get(name).asInt64 == nil, "\(name) must stay parked")
        }
        #expect(rt.state.log.isEmpty)

        // Replacing a parked thread's delay keeps only latest, and cancel stops it.
        let replaceSrc = """
        local fired = { cancelled = 0, replaced = 0, single = 0 }
        return {
            start = function()
                local cancelled = coroutine.create(function() fired.cancelled += 1 end)
                task.delay(0.1, cancelled)
                task.delay(0.3, cancelled)
                task.cancel(cancelled)
                local twice = coroutine.create(function() fired.replaced += 1 end)
                task.delay(0.1, twice)
                task.delay(0.3, twice)
                task.delay(0.2, function() fired.single += 1 end)
            end,
            state = function() return fired end,
        }
        """
        let script2 = Script(name: "delay_replace", sources: Sources.single(replaceSrc))
        let rt2 = Runtime<Script>(state: script2, viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in Rune.el() }
        rt2.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rt2.frame(at: 0.0)
        try rt2.state.call("start")
        _ = rt2.frame(at: 0.15)
        let early = try rt2.state.query("state")
        #expect(early.get("replaced").asInt64 == 0)
        #expect(early.get("single").asInt64 == 0)
        for i in 1...4 {
            _ = rt2.frame(at: 0.15 + Double(i) * 0.1)
        }
        let done = try rt2.state.query("state")
        #expect(done.get("cancelled").asInt64 == 0)
        #expect(done.get("replaced").asInt64 == 1)
        #expect(done.get("single").asInt64 == 1)
    }

    @Test("Extended WAI-ARIA roles and timer role reach elements & accessibility tree, unknown role errors")
    func extendedAriaRolesAndTimerRole() throws {
        let src = """
        local ui = require("@rune/ui")
        return {
            render = function()
                return ui.col({ w = 300, h = 400 }, {
                    ui.box({ key = "r_slider", role = "slider", label = "Volume", w = 100, h = 20 }),
                    ui.box({ key = "r_spin", role = "spinbutton", label = "Count", w = 100, h = 20 }),
                    ui.box({ key = "r_textbox", role = "textbox", label = "Notes", w = 100, h = 20 }),
                    ui.box({ key = "r_progress", role = "progressbar", label = "Loading", w = 100, h = 20 }),
                    ui.box({ key = "r_dialog", role = "dialog", label = "Confirm", w = 100, h = 20 }),
                    ui.box({ key = "r_tablist", role = "tablist", label = "Sections", w = 100, h = 20 }),
                    ui.box({ key = "r_combobox", role = "combobox", label = "Country", w = 100, h = 20 }),
                    ui.box({ key = "r_tooltip", role = "tooltip", label = "Hint", w = 100, h = 20 }),
                    ui.box({ key = "r_timer", role = "timer", label = "Countdown", w = 100, h = 20 }),
                })
            end,
        }
        """
        let script = Script(name: "roles", sources: Sources.single(src))
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(320, 420), pixelScale: 1.0) { s, cx in s.view(cx) }
        _ = rt.frame(at: 0.0)
        #expect(rt.state.log.isEmpty)

        let elements = rt.elements()
        let expectedRoles: [(String, ElementRole)] = [
            ("r_slider", .slider),
            ("r_spin", .spinbutton),
            ("r_textbox", .textInput),
            ("r_progress", .progress),
            ("r_dialog", .dialog),
            ("r_tablist", .tabList),
            ("r_combobox", .combobox),
            ("r_tooltip", .tooltip),
        ]
        for (key, role) in expectedRoles {
            let el = try #require(elements.first { $0.key == key }, "missing element \(key)")
            #expect(el.role == role)
        }
        // Timer role is accepted without error and preserves raw role on the built El.
        let uncached: El<Void> = script.renderUncached(name: "render", dark: true)
        let timerEl = uncached.children.first { $0.keyId == "r_timer" }
        #expect(timerEl?.a11yRawRole == "timer")

        let bad = Script(
            name: "bad_role",
            sources: Sources.single(#"local ui = require("@rune/ui") return { render = function() return ui.box({ role = "widget" }) end }"#)
        )
        let _: El<Void> = bad.renderUncached(name: "render", dark: true)
        #expect(bad.log.contains { $0.message.contains("unknown role widget") })
    }

    @Test("matched inside view:Memo records and animates shared-element flight")
    func matchedAnimatesInsideViewMemo() throws {
        let src = """
        local ui = require("@rune/ui")
        local side = 0
        return {
            render = function(view)
                return ui.col({ w = 300, h = 120, gap = 8 }, {
                    ui.row({ key = "swap", w = 80, h = 24, onPress = function() side = 1 - side end }, { "Swap" }),
                    view:Memo("pair", side, function()
                        local pill = ui.box({ key = "pill", matched = "memo-pill", w = 50, h = 30, fill = "indicator" })
                        return ui.row({ w = 300, h = 40, justify = "between" }, {
                            ui.box({ key = "left", w = 60, h = 40 }, { side == 0 and pill }),
                            ui.box({ key = "right", w = 60, h = 40 }, { side == 1 and pill }),
                        })
                    end),
                })
            end,
        }
        """
        let script = Script(name: "memo_matched", sources: Sources.single(src))
        let rt = Runtime<Script>(state: script, viewport: Vec2(320, 140), pixelScale: 1.0) { s, cx in s.view(cx) }
        rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rt.frame(at: 0.0)
        let startX = try rectIn(rt, "pill")[0]
        let destX = try rectIn(rt, "right")[0]

        let swap = try #require(rt.find("swap"))
        rt.pointerDown(at: swap, at: 0.016)
        rt.pointerUp(at: swap, at: 0.016)
        _ = rt.frame(at: 0.016)
        #expect(!rt.matchedHandovers().isEmpty)
        _ = rt.frame(at: 0.066)
        let midX = try rectIn(rt, "pill")[0]
        #expect(midX > startX + 1.0 && midX < destX - 1.0)
    }

    @Test("onScroll delivers offsets, deduplicates re-renders, coalesces moves, and clears on reload")
    func onScrollDeliversDeduplicatesCoalescesAndClearsOnReload() throws {
        let src = """
        local ui = require("@rune/ui")
        local calls = 0
        local bumps = 0
        local last = nil
        return {
            render = function()
                local children = {}
                for i = 1, 10 do
                    children[i] = ui.box({ key = `row-{i}`, w = 200, h = 50 })
                end
                return ui.col({ w = 200, h = 140 }, {
                    ui.row({ key = "bump", w = 200, h = 40, onPress = function() bumps += 1 end }, { ui.text(`{bumps}`) }),
                    ui.col({
                        key = "feed",
                        w = 200,
                        h = 100,
                        scrollY = true,
                        onScroll = function(e)
                            calls += 1
                            last = e
                        end,
                    }, children),
                })
            end,
            state = function()
                return { calls = calls, bumps = bumps, last = last }
            end,
        }
        """
        let script = Script(name: "on_scroll_basic", sources: Sources.single(src))
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(200, 140), pixelScale: 1.0) { s, cx in s.view(cx) }
        rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        var now = 0.0
        _ = rt.frame(at: now)
        now += 0.016
        _ = rt.frame(at: now)
        #expect(rt.state.log.isEmpty)

        let s0 = try rt.state.query("state")
        #expect(s0.get("calls").asInt64 == 1)
        #expect(s0.get("last").get("kind").asString == "scroll")
        #expect(s0.get("last").get("key").asString == "feed")
        #expect(s0.get("last").get("x").asDouble == 0.0)
        #expect(s0.get("last").get("y").asDouble == 0.0)
        #expect(s0.get("last").get("maxX").asDouble == 0.0)
        #expect(s0.get("last").get("maxY").asDouble == 400.0)
        #expect(s0.get("last").get("fy").asDouble == 0.0)

        // Idle frames must not re-fire onScroll or enter VM.
        let vmIdle = rt.state.metrics.vmCalls
        for _ in 0..<10 {
            now += 0.016
            _ = rt.frame(at: now)
            #expect(!rt.isAnimating)
        }
        #expect(rt.state.metrics.vmCalls == vmIdle)

        // Unrelated re-render with unchanged offset must not re-fire onScroll.
        let bump = try #require(rt.find("bump"))
        now += 0.016
        rt.pointerDown(at: bump, at: now)
        rt.pointerUp(at: bump, at: now)
        _ = rt.frame(at: now)
        now += 0.016
        _ = rt.frame(at: now)
        let s1 = try rt.state.query("state")
        #expect(s1.get("bumps").asInt64 == 1)
        #expect(s1.get("calls").asInt64 == 1)

        // Scrolling viewport delivers updated y and clamped fy.
        now += 0.016
        rt.update(at: now) { _, tx in tx.scrollToY("feed", 100.0) }
        _ = rt.frame(at: now)
        now += 0.016
        _ = rt.frame(at: now)
        let s2 = try rt.state.query("state")
        #expect(s2.get("calls").asInt64 == 2)
        #expect(s2.get("last").get("y").asDouble == 100.0)
        #expect(s2.get("last").get("maxY").asDouble == 400.0)
        #expect(abs((s2.get("last").get("fy").asDouble ?? -1) - 0.25) < 1e-4)

        // Coalescing, net-zero cancellation, and reload reset (manual poll).
        let coalSrc = """
        local ui = require("@rune/ui")
        local calls = 0
        local lastY = -1
        return {
            render = function()
                local children = {}
                for i = 1, 10 do children[i] = ui.box({ key = `r-{i}`, w = 200, h = 50 }) end
                return ui.col({ w = 200, h = 100 }, {
                    ui.col({
                        key = "scroller",
                        w = 200,
                        h = 100,
                        scrollY = true,
                        onScroll = function(e)
                            calls += 1
                            lastY = e.y
                        end,
                    }, children),
                })
            end,
            state = function() return { calls = calls, lastY = lastY } end,
        }
        """
        let coalScript = Script(name: "on_scroll_coalesce", sources: Sources.single(coalSrc))
        let rt2 = Runtime<Script>(state: coalScript, viewport: Vec2(200, 100), pixelScale: 1.0) { s, cx in s.view(cx) }
        _ = rt2.frame(at: 0.0)
        #expect(rt2.updateIf(at: 0.016) { s, tx in s.poll(now: 0.016, tx: &tx) })
        _ = rt2.frame(at: 0.016)
        #expect(try rt2.state.query("state").get("calls").asInt64 == 1)

        // Two moves before poll coalesce to newest position (180).
        rt2.update(at: 0.032) { _, tx in tx.scrollToY("scroller", 60.0) }
        _ = rt2.frame(at: 0.032)
        rt2.update(at: 0.048) { _, tx in tx.scrollToY("scroller", 180.0) }
        _ = rt2.frame(at: 0.048)
        #expect(rt2.updateIf(at: 0.048) { s, tx in s.poll(now: 0.048, tx: &tx) })
        let c1 = try rt2.state.query("state")
        #expect(c1.get("calls").asInt64 == 2)
        #expect(c1.get("lastY").asDouble == 180.0)

        // Moving away and back to 180 before poll cancels the pending notification.
        rt2.update(at: 0.064) { _, tx in tx.scrollToY("scroller", 240.0) }
        _ = rt2.frame(at: 0.064)
        rt2.update(at: 0.080) { _, tx in tx.scrollToY("scroller", 180.0) }
        _ = rt2.frame(at: 0.080)
        #expect(!rt2.updateIf(at: 0.080) { s, tx in s.poll(now: 0.080, tx: &tx) })
        #expect(try rt2.state.query("state").get("calls").asInt64 == 2)

        // Reload clears scroll tracking so fresh VM receives current scroll state.
        try rt2.state.reload(Sources.single(coalSrc))
        rt2.invalidate()
        _ = rt2.frame(at: 0.096)
        #expect(rt2.updateIf(at: 0.096) { s, tx in s.poll(now: 0.096, tx: &tx) })
        let c3 = try rt2.state.query("state")
        #expect(c3.get("calls").asInt64 == 1)
        #expect(c3.get("lastY").asDouble == 180.0)
    }

    @Test("onScroll zero maxY, keyless scroll, horizontal scrollX, virtualList, type errors, and trackCap")
    func onScrollEdgesVirtualListAndTrackCap() throws {
        let edgeSrc = """
        local ui = require("@rune/ui")
        local flat = nil
        local horiz = nil
        return {
            render = function()
                return ui.col({ w = 200, h = 200 }, {
                    ui.col({
                        w = 200,
                        h = 100,
                        scrollY = true,
                        onScroll = function(e) flat = e end,
                    }, { ui.box({ w = 200, h = 40 }) }),
                    ui.row({
                        key = "strip",
                        w = 200,
                        h = 100,
                        scrollX = true,
                        onScroll = function(e) horiz = e end,
                    }, { ui.box({ w = 500, h = 100 }) }),
                })
            end,
            state = function() return { flat = flat, horiz = horiz } end,
        }
        """
        let edgeScript = Script(name: "on_scroll_edges", sources: Sources.single(edgeSrc))
        let rt = Runtime<Script>(state: edgeScript, viewport: Vec2(200, 200), pixelScale: 1.0) { s, cx in s.view(cx) }
        rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rt.frame(at: 0.0)
        _ = rt.frame(at: 0.016)
        let s0 = try rt.state.query("state")
        #expect(s0.get("flat").get("kind").asString == "scroll")
        #expect(s0.get("flat").get("key") == .nil)
        #expect(s0.get("flat").get("maxY").asDouble == 0.0)
        #expect(s0.get("flat").get("fy").asDouble == 0.0)
        #expect(s0.get("horiz").get("key").asString == "strip")
        #expect(s0.get("horiz").get("maxX").asDouble == 300.0)

        rt.update(at: 0.032) { _, tx in tx.scrollToX("strip", 120.0) }
        _ = rt.frame(at: 0.032)
        _ = rt.frame(at: 0.048)
        let s1 = try rt.state.query("state")
        #expect(s1.get("horiz").get("x").asDouble == 120.0)
        #expect(s1.get("horiz").get("maxX").asDouble == 300.0)
        #expect(s1.get("horiz").get("fy").asDouble == 0.0)

        // virtualList onScroll
        let vlistSrc = """
        local ui = require("@rune/ui")
        local last = nil
        local calls = 0
        return {
            render = function()
                return ui.col({ w = 200, h = 100 }, {
                    ui.virtualList({
                        key = "vlist",
                        w = 200,
                        h = 100,
                        count = 30,
                        estimatedRowHeight = 30,
                        renderRow = function(i)
                            return ui.box({ w = 200, h = 30 }, { ui.text(`row {i}`) })
                        end,
                        onScroll = function(e)
                            calls += 1
                            last = e
                        end,
                    }),
                })
            end,
            state = function() return { calls = calls, last = last } end,
        }
        """
        let vlistScript = Script(name: "on_scroll_vlist", sources: Sources.single(vlistSrc))
        let rtV = Runtime<Script>(state: vlistScript, viewport: Vec2(200, 100), pixelScale: 1.0) { s, cx in s.view(cx) }
        rtV.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rtV.frame(at: 0.0)
        _ = rtV.frame(at: 0.016)
        #expect(rtV.state.log.isEmpty)
        let v0 = try rtV.state.query("state")
        #expect(v0.get("calls").asInt64 == 1)
        #expect(v0.get("last").get("key").asString == "vlist")
        #expect((v0.get("last").get("maxY").asDouble ?? 0) > 0)

        rtV.update(at: 0.032) { _, tx in tx.scrollToY("vlist", 150.0) }
        _ = rtV.frame(at: 0.032)
        _ = rtV.frame(at: 0.048)
        let v1 = try rtV.state.query("state")
        #expect(v1.get("calls").asInt64 == 2)
        #expect(v1.get("last").get("y").asDouble == 150.0)
        #expect((v1.get("last").get("fy").asDouble ?? 0) > 0)

        // Non-function onScroll reports type error on container & virtualList.
        for (name, badSrc) in [
            ("bad_col", #"local ui = require("@rune/ui") return { render = function() return ui.col({ scrollY = true, onScroll = 42 }) end }"#),
            ("bad_vlist", #"local ui = require("@rune/ui") return { render = function() return ui.virtualList({ count = 1, renderRow = function() return ui.box({}) end, onScroll = "nope" }) end }"#),
        ] {
            let bad = Script(name: name, sources: Sources.single(badSrc))
            let _: El<Void> = bad.renderUncached(name: "render", dark: true)
            #expect(bad.log.contains { $0.message.contains("onScroll must be a function") })
        }

        // ScrollState trackCap
        var state = LuauScrollState()
        for i in 0..<(LuauScrollState.trackCap + 32) {
            state.recordLast(path: "root/scroll-\(i)", snap: LuauScrollSnapshot(offset: Vec2(0, Float(i)), max: Vec2(0, 1000)))
        }
        #expect(state.lastCount == LuauScrollState.trackCap)
        #expect(state.pendingCount == 0)
    }

    @Test("surface dark switch and system/cx reduced motion invalidate memos and hit cache when steady")
    func surfaceDarkAndReducedMotionSwitch() throws {
        // System reduced motion + Cx override
        struct OverrideHost {
            var script: Script
            var overrideReduced: Bool
        }
        let seenHost = CellBox<Bool?>(nil)
        let probe = HostNode(name: "motionProbe") { (args: NodeArgs) -> El<OverrideHost> in
            seenHost.value = args.reducedMotion
            return Rune.text("ok")
        }
        let cxSrc = """
        local ui = require("@rune/ui")
        local memoBuilds = 0
        local lastReduced = nil
        return {
            render = function(view)
                lastReduced = view.reducedMotion
                return view:Memo("root", 1, function()
                    memoBuilds += 1
                    return ui.motionProbe({ key = "probe" })
                end)
            end,
            state = function() return { reduced = lastReduced, memoBuilds = memoBuilds } end,
        }
        """
        let cxScript = Script(name: "cx_reduced", sources: Sources.single(cxSrc), options: ScriptOptions().node(probe))
        let rtCx = Runtime<OverrideHost>(
            state: OverrideHost(script: cxScript, overrideReduced: false),
            viewport: Vec2(200, 100),
            pixelScale: 1.0
        ) { s, cx in
            var localCx = cx
            localCx.reducedMotion(s.overrideReduced)
            return s.script.view(localCx)
        }
        _ = rtCx.frame(at: 0.0)
        #expect(try evalExport(rtCx.state.script, "state").get("reduced") == .bool(false))
        #expect(seenHost.value == false)

        rtCx.update(at: 0.016) { s, _ in s.overrideReduced = true }
        _ = rtCx.frame(at: 0.016)
        let cx1 = try evalExport(rtCx.state.script, "state")
        #expect(cx1.get("reduced") == .bool(true))
        #expect(cx1.get("memoBuilds").asInt64 == 2)
        #expect(seenHost.value == true)

        // Surface dark switch light -> dark -> light
        let seenMemo = CellBox<Bool?>(nil)
        let seenRow = CellBox<Bool?>(nil)
        let darkMemo = HostNode(name: "darkMemoProbe") { (args: NodeArgs) -> El<Script> in
            seenMemo.value = args.dark
            return Rune.text(args.dark ? "dark" : "light")
        }
        let darkRow = HostNode(name: "darkRowProbe") { (args: NodeArgs) -> El<Script> in
            seenRow.value = args.dark
            return Rune.text(args.dark ? "row-dark" : "row-light")
        }
        let darkSrc = """
        local ui = require("@rune/ui")
        local memoBuilds = 0
        local eachBuilds = 0
        local rowBuilds = 0
        local lastDark = nil
        local lastRowDark = nil
        local items = { { id = "a", v = 1 } }
        return {
            render = function(view)
                lastDark = view.dark
                return ui.col({ w = 220, h = 220 }, {
                    view:Memo("card", 1, function()
                        memoBuilds += 1
                        return ui.darkMemoProbe({ key = "mprobe" })
                    end),
                    ui.col({}, ui.each(items, "id", "v", function()
                        eachBuilds += 1
                        return ui.text(if view.dark then "each-dark" else "each-light")
                    end)),
                    ui.virtualList({
                        key = "vlist",
                        w = 220,
                        h = 100,
                        count = 2,
                        estimatedRowHeight = 30,
                        version = 1,
                        rowVersions = { 1, 1 },
                        renderRow = function(i)
                            rowBuilds += 1
                            lastRowDark = view.dark
                            return ui.row({ w = 220, h = 30 }, { ui.darkRowProbe({ key = "r-" .. i }) })
                        end,
                    }),
                })
            end,
            state = function()
                return { dark = lastDark, rowDark = lastRowDark, memoBuilds = memoBuilds, eachBuilds = eachBuilds, rowBuilds = rowBuilds }
            end,
        }
        """
        let darkScript = Script(name: "surface_dark", sources: Sources.single(darkSrc), options: ScriptOptions().node(darkMemo).node(darkRow))
        let rtD = Runtime<Script>(state: darkScript, viewport: Vec2(220, 220), pixelScale: 1.0, systemDark: false) { s, cx in s.view(cx) }
        _ = rtD.frame(at: 0.0)
        #expect(rtD.state.log.isEmpty)
        let d0 = try evalExport(rtD.state, "state")
        #expect(d0.get("dark") == .bool(false) && d0.get("rowDark") == .bool(false))
        #expect(d0.get("memoBuilds").asInt64 == 1 && d0.get("eachBuilds").asInt64 == 1 && d0.get("rowBuilds").asInt64 == 2)
        #expect(seenMemo.value == false && seenRow.value == false)

        let callsLight = rtD.state.metrics.vmCalls
        rtD.invalidate()
        _ = rtD.frame(at: 0.016)
        #expect(rtD.state.metrics.vmCalls == callsLight)

        rtD.setSystemDark(true)
        _ = rtD.frame(at: 0.032)
        let d1 = try evalExport(rtD.state, "state")
        #expect(d1.get("dark") == .bool(true) && d1.get("rowDark") == .bool(true))
        #expect(d1.get("memoBuilds").asInt64 == 2 && d1.get("eachBuilds").asInt64 == 2 && d1.get("rowBuilds").asInt64 == 4)
        #expect(seenMemo.value == true && seenRow.value == true)

        let callsDark = rtD.state.metrics.vmCalls
        rtD.invalidate()
        _ = rtD.frame(at: 0.048)
        #expect(rtD.state.metrics.vmCalls == callsDark)

        rtD.setSystemDark(false)
        _ = rtD.frame(at: 0.064)
        let d2 = try evalExport(rtD.state, "state")
        #expect(d2.get("dark") == .bool(false) && d2.get("rowDark") == .bool(false))
        #expect(d2.get("memoBuilds").asInt64 == 3 && d2.get("eachBuilds").asInt64 == 3 && d2.get("rowBuilds").asInt64 == 6)
    }

    // MARK: - reduced_motion_tests.rs

    @Test("setReducedMotion updates view, NodeArgs, memos, ui.each, virtualList, and ignores redundant calls")
    func setReducedMotionUpdatesMemosAndNodes() throws {
        let seenMemo = CellBox<Bool?>(nil)
        let seenRow = CellBox<Bool?>(nil)
        let memoProbe = HostNode(name: "rmMemoProbe") { (args: NodeArgs) -> El<Script> in
            seenMemo.value = args.reducedMotion
            return Rune.text(args.reducedMotion ? "rm" : "full")
        }
        let rowProbe = HostNode(name: "rmRowProbe") { (args: NodeArgs) -> El<Script> in
            seenRow.value = args.reducedMotion
            return Rune.text(args.reducedMotion ? "row-rm" : "row-full")
        }
        let src = """
        local ui = require("@rune/ui")
        local memoBuilds = 0
        local eachBuilds = 0
        local rowBuilds = 0
        local lastReduced = nil
        local lastRowReduced = nil
        local items = { { id = "a", v = 1 } }
        return {
            render = function(view)
                lastReduced = view.reducedMotion
                return ui.col({ w = 220, h = 220 }, {
                    view:Memo("card", 1, function()
                        memoBuilds += 1
                        return ui.rmMemoProbe({ key = "mprobe" })
                    end),
                    ui.col({}, ui.each(items, "id", "v", function()
                        eachBuilds += 1
                        return ui.text(if view.reducedMotion then "each-rm" else "each-full")
                    end)),
                    ui.virtualList({
                        key = "vlist",
                        w = 220,
                        h = 100,
                        count = 2,
                        estimatedRowHeight = 30,
                        version = 1,
                        rowVersions = { 1, 1 },
                        renderRow = function(i)
                            rowBuilds += 1
                            lastRowReduced = view.reducedMotion
                            return ui.row({ w = 220, h = 30 }, { ui.rmRowProbe({ key = "r-" .. i }) })
                        end,
                    }),
                })
            end,
            state = function()
                return {
                    reduced = lastReduced,
                    rowReduced = lastRowReduced,
                    memoBuilds = memoBuilds,
                    eachBuilds = eachBuilds,
                    rowBuilds = rowBuilds,
                }
            end,
        }
        """
        let script = Script(name: "force_rm", sources: Sources.single(src), options: ScriptOptions().node(memoProbe).node(rowProbe))
        #expect(script.error == nil)
        #expect(!script.reducedMotion())

        let rt = Runtime<Script>(state: script, viewport: Vec2(220, 220), pixelScale: 1.0) { s, cx in s.view(cx) }
        _ = rt.frame(at: 0.0)
        #expect(rt.state.log.isEmpty)

        let s0 = try evalExport(rt.state, "state")
        #expect(s0.get("reduced") == .bool(false) && s0.get("rowReduced") == .bool(false))
        #expect(s0.get("memoBuilds").asInt64 == 1 && s0.get("eachBuilds").asInt64 == 1 && s0.get("rowBuilds").asInt64 == 2)
        #expect(seenMemo.value == false && seenRow.value == false)

        let callsOff = rt.state.metrics.vmCalls
        rt.invalidate()
        _ = rt.frame(at: 0.016)
        #expect(rt.state.metrics.vmCalls == callsOff)

        rt.update(at: 0.032) { s, _ in s.setReducedMotion(true) }
        #expect(rt.state.reducedMotion())
        _ = rt.frame(at: 0.032)
        let s1 = try evalExport(rt.state, "state")
        #expect(s1.get("reduced") == .bool(true) && s1.get("rowReduced") == .bool(true))
        #expect(s1.get("memoBuilds").asInt64 == 2 && s1.get("eachBuilds").asInt64 == 2 && s1.get("rowBuilds").asInt64 == 4)
        #expect(seenMemo.value == true && seenRow.value == true)

        let callsOn = rt.state.metrics.vmCalls
        rt.update(at: 0.048) { s, _ in s.setReducedMotion(true) }
        _ = rt.frame(at: 0.048)
        #expect(rt.state.metrics.vmCalls == callsOn)

        rt.update(at: 0.064) { s, _ in s.setReducedMotion(false) }
        #expect(!rt.state.reducedMotion())
        _ = rt.frame(at: 0.064)
        let s2 = try evalExport(rt.state, "state")
        #expect(s2.get("reduced") == .bool(false) && s2.get("rowReduced") == .bool(false))
        #expect(s2.get("memoBuilds").asInt64 == 3 && s2.get("eachBuilds").asInt64 == 3 && s2.get("rowBuilds").asInt64 == 6)
        #expect(seenMemo.value == false && seenRow.value == false)
    }

    @Test("setReducedMotion drops enter, exit, and layout animations and restores them")
    func setReducedMotionDropsAndRestoresAnimations() throws {
        let src = """
        local ui = require("@rune/ui")
        local shown = false
        local shifted = false
        local SLIDE = table.freeze({
            w = 60,
            h = 40,
            fill = "indicator",
            enter = "slide-up:24 spring:0.4",
            exit = "slide-up:24 spring:0.4",
        })
        local LAYOUT_ROW = table.freeze({
            w = 280,
            h = 40,
            layout = true,
        })
        return {
            render = function(view)
                return ui.col({ w = 300, h = 300, gap = 8 }, {
                    ui.row({ key = "toggle_show", w = 80, h = 24, onPress = function() shown = not shown end }, { "Show" }),
                    ui.row({ key = "toggle_shift", w = 80, h = 24, onPress = function() shifted = not shifted end }, { "Shift" }),
                    view:Memo("presence", shown, function()
                        return ui.col({ gap = 8 }, {
                            ui.box({ key = "s_slot", w = 60, h = 40 }, {
                                shown and ui.box(SLIDE, { key = "s" }),
                            }),
                            ui.box({ key = "n_slot", w = 60, h = 40 }, {
                                shown and ui.box({ key = "n", w = 60, h = 40, fill = "indicator", enter = "none", exit = "none" }),
                            }),
                        })
                    end),
                    ui.virtualList({
                        key = "layout_list",
                        w = 280,
                        h = 60,
                        count = 1,
                        estimatedRowHeight = 40,
                        version = shifted,
                        renderRow = function()
                            return ui.row(LAYOUT_ROW, { key = "lrow" }, {
                                ui.box({ key = "spacer", w = if shifted then 120 else 20, h = 30 }),
                                ui.box({ key = "mover", w = 40, h = 30, fill = "indicator" }),
                            })
                        end,
                    }),
                })
            end,
        }
        """
        let script = Script(name: "force_rm_anim", sources: Sources.single(src))
        let rt = Runtime<Script>(state: script, viewport: Vec2(320, 320), pixelScale: 1.0) { s, cx in s.view(cx) }
        var now = 0.0
        _ = rt.frame(at: now)
        #expect(rt.state.log.isEmpty)

        let restS = try rectIn(rt, "s_slot")[1]
        let restMoverLeft = try rectIn(rt, "mover")[0]
        let restMoverRight = restMoverLeft + 100.0
        let showPt = try #require(rt.find("toggle_show"))
        let shiftPt = try #require(rt.find("toggle_shift"))

        func press(_ pt: Vec2) {
            now += 0.016
            rt.pointerDown(at: pt, at: now)
            rt.pointerUp(at: pt, at: now)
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

        // Normal motion: enter/exit slide plays, none is instant, layout animates.
        press(showPt)
        let yEnter = try rectIn(rt, "s")[1]
        #expect(yEnter > restS + 1.0 && yEnter <= restS + 24.0)
        #expect(rt.presented("n")?.opacity == 1.0)
        settle()

        press(showPt)
        let yExit = try rectIn(rt, "s")[1]
        #expect(yExit < restS - 1.0)
        #expect(!shows("n"))
        settle()

        press(shiftPt)
        let midMover = try rectIn(rt, "mover")[0]
        #expect(midMover > restMoverLeft + 1.0 && midMover < restMoverRight - 1.0)
        settle()
        #expect(abs(try rectIn(rt, "mover")[0] - restMoverRight) < 0.5)

        // Force reduced motion on script while window reduced motion stays off.
        now += 0.016
        rt.update(at: now) { s, _ in s.setReducedMotion(true) }
        _ = rt.frame(at: now)

        press(showPt)
        #expect(abs(try rectIn(rt, "s")[1] - restS) < 0.5)
        #expect(rt.presented("n")?.opacity == 1.0)
        settle()

        press(showPt)
        if let sExit = rt.presented("s") {
            #expect(abs(sExit.rect[1] - restS) < 0.5)
        }
        #expect(!shows("n"))
        settle()

        now += 0.016
        rt.pointerDown(at: shiftPt, at: now)
        rt.pointerUp(at: shiftPt, at: now)
        _ = rt.frame(at: now)
        #expect(abs(try rectIn(rt, "mover")[0] - restMoverLeft) < 0.5)
        settle()

        // Restore normal motion.
        now += 0.016
        rt.update(at: now) { s, _ in s.setReducedMotion(false) }
        _ = rt.frame(at: now)

        press(showPt)
        let yRestored = try rectIn(rt, "s")[1]
        #expect(yRestored > restS + 1.0 && yRestored <= restS + 24.0)
        settle()

        press(shiftPt)
        let midRestored = try rectIn(rt, "mover")[0]
        #expect(midRestored > restMoverLeft + 1.0 && midRestored < restMoverRight - 1.0)
    }

    @Test("Window reduced motion wins over force=false, scripts are independent, and renderFn/tryRenderFn/renderUncached honor it")
    func windowReducedMotionIndependenceAndOtherRenderEntrypoints() throws {
        struct TwoScripts {
            var a: Script
            var b: Script
        }
        let src = """
        local ui = require("@rune/ui")
        local builds = 0
        local lastReduced = nil
        return {
            render = function(view)
                lastReduced = view.reducedMotion
                return view:Memo("root", 1, function()
                    builds += 1
                    return ui.text(if view.reducedMotion then "rm" else "full")
                end)
            end,
            panel = function(view)
                builds += 1
                lastReduced = view.reducedMotion
                return ui.text(if view.reducedMotion then "rm" else "full")
            end,
            state = function() return { reduced = lastReduced, builds = builds } end,
        }
        """
        let a = Script(name: "script_a", sources: Sources.single(src))
        let b = Script(name: "script_b", sources: Sources.single(src))
        let rt = Runtime<TwoScripts>(state: TwoScripts(a: a, b: b), viewport: Vec2(200, 100), pixelScale: 1.0) { s, cx in
            Rune.col().child(s.a.view(cx)).child(s.b.view(cx))
        }
        _ = rt.frame(at: 0.0)
        #expect(try evalExport(rt.state.a, "state").get("reduced") == .bool(false))
        #expect(try evalExport(rt.state.b, "state").get("reduced") == .bool(false))

        let bCalls = rt.state.b.metrics.vmCalls
        rt.update(at: 0.016) { s, _ in s.a.setReducedMotion(true) }
        _ = rt.frame(at: 0.016)
        #expect(rt.state.b.metrics.vmCalls == bCalls)
        #expect(try evalExport(rt.state.a, "state").get("reduced") == .bool(true))
        #expect(try evalExport(rt.state.a, "state").get("builds").asInt64 == 2)
        #expect(try evalExport(rt.state.b, "state").get("reduced") == .bool(false))

        rt.setSystemReducedMotion(true)
        _ = rt.frame(at: 0.032)
        #expect(try evalExport(rt.state.a, "state").get("reduced") == .bool(true))
        #expect(try evalExport(rt.state.b, "state").get("reduced") == .bool(true))

        let aBuildsBefore = try evalExport(rt.state.a, "state").get("builds").asInt64
        rt.update(at: 0.048) { s, _ in s.a.setReducedMotion(false) }
        _ = rt.frame(at: 0.048)
        #expect(try evalExport(rt.state.a, "state").get("reduced") == .bool(true))
        #expect(try evalExport(rt.state.a, "state").get("builds").asInt64 == aBuildsBefore)

        rt.update(at: 0.064) { s, _ in s.a.setReducedMotion(true) }
        rt.setSystemReducedMotion(false)
        _ = rt.frame(at: 0.064)
        #expect(try evalExport(rt.state.a, "state").get("reduced") == .bool(true))
        #expect(try evalExport(rt.state.b, "state").get("reduced") == .bool(false))

        // renderFn, tryRenderFn, and renderUncached honor setReducedMotion
        struct FnHost {
            var script: Script
            var panel: LuauValue
        }
        let s3 = Script(name: "render_fn_rm", sources: Sources.single(src))
        let panel = try #require(s3.module?.rawGet("panel"))
        let rt3 = Runtime<FnHost>(state: FnHost(script: s3, panel: panel), viewport: Vec2(200, 80), pixelScale: 1.0) { s, cx in
            s.script.renderFn("panel", version: 1, dark: cx.systemDark, fn: s.panel)
        }
        _ = rt3.frame(at: 0.0)
        #expect(try evalExport(rt3.state.script, "state").get("reduced") == .bool(false))

        rt3.update(at: 0.016) { s, _ in s.script.setReducedMotion(true) }
        _ = rt3.frame(at: 0.016)
        #expect(try evalExport(rt3.state.script, "state").get("reduced") == .bool(true))
        let _: El<FnHost> = try rt3.state.script.tryRenderFn(dark: true, fn: panel)
        #expect(try evalExport(rt3.state.script, "state").get("reduced") == .bool(true))
        let _: El<FnHost> = rt3.state.script.renderUncached(name: "render", dark: true)
        #expect(try evalExport(rt3.state.script, "state").get("reduced") == .bool(true))

        rt3.update(at: 0.032) { s, _ in s.script.setReducedMotion(false) }
        _ = rt3.frame(at: 0.032)
        #expect(try evalExport(rt3.state.script, "state").get("reduced") == .bool(false))
        let _: El<FnHost> = try rt3.state.script.tryRenderFn(dark: true, fn: panel)
        #expect(try evalExport(rt3.state.script, "state").get("reduced") == .bool(false))
        let _: El<FnHost> = rt3.state.script.renderUncached(name: "render", dark: true)
        #expect(try evalExport(rt3.state.script, "state").get("reduced") == .bool(false))
    }

    // MARK: - Upstream Sync 4d1640158 (rows_tests.rs, script_tests.rs)

    @Test("stale_node_handle_is_rejected_after_4096_renders")
    func staleNodeHandleIsRejectedAfter4096Renders() {
        let src = """
        local ui = require("@rune/ui")
        local saved = nil
        local n = 0
        return {
            render = function()
                n += 1
                if n == 1 then
                    saved = ui.box({ key = "stale" })
                    return ui.col({}, {})
                elseif n <= 4096 then
                    return ui.col({}, {})
                else
                    local _fresh = ui.box({ key = "fresh" })
                    return ui.col({}, { saved })
                end
            end,
        }
        """
        let script = Script(name: "gen_wrap_64", sources: Sources.single(src))
        #expect(script.error == nil)
        for _ in 0..<4096 {
            let _: El<Void> = script.renderUncached(name: "render", dark: true)
        }
        #expect(script.log.isEmpty, "renders 1..4096 must succeed: \(script.log)")
        let _: El<Void> = script.renderUncached(name: "render", dark: true)
        #expect(
            script.log.contains { $0.message.contains("elements cannot be saved across renders") },
            "render 4097 must reject cached handle from render 1, got \(script.log)"
        )
    }

    @Test("sparse_boolean_children_cap_initial_vec_capacity")
    func sparseBooleanChildrenCapInitialVecCapacity() throws {
        let seen = CellBox<(Int, Int)?>(nil)
        let probe = HostNode(name: "capProbe") { (args: NodeArgs) -> El<Void> in
            let kids: [El<Void>] = args.children(Void.self)
            seen.value = (kids.count, kids.capacity)
            return Rune.el()
        }
        let src = """
        local ui = require("@rune/ui")
        local holes = table.create(200000, false)
        return {
            render = function()
                holes[1] = ui.box({})
                return ui.capProbe({}, holes)
            end,
        }
        """
        let script = Script(
            name: "sparse_children_cap",
            sources: Sources.single(src),
            options: ScriptOptions().node(probe)
        )
        #expect(script.error == nil)
        let _: El<Void> = script.renderUncached(name: "render", dark: true)
        #expect(script.log.isEmpty, "unexpected logs: \(script.log)")
        let (len, cap) = try #require(seen.value, "probe called")
        #expect(len == 1)
        #expect(cap <= 65, "expected capped capacity <= 65, got \(cap)")
    }

    @Test("virtual_list_scroll_y_false_inside_scroll_col_mounts_cleanly")
    func virtualListScrollYFalseInsideScrollColMountsCleanly() {
        let src = """
        local ui = require("@rune/ui")
        return {
            render = function()
                return ui.col({ key = "outer", w = 200, h = 100, scrollY = true }, {
                    ui.virtualList({
                        key = "inline_list",
                        scrollY = false,
                        count = 3,
                        estimatedRowHeight = 30,
                        rowKey = function(i) return "r" .. i end,
                        renderRow = function(i)
                            return ui.box({ w = 200, h = 30 }, { ui.text("row-" .. i) })
                        end,
                    }),
                })
            end,
        }
        """
        let script = Script(name: "vlist_inline_valid", sources: Sources.single(src))
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { s, cx in
            s.view(cx)
        }
        _ = rt.frame(at: 0.0)
        #expect(rt.state.log.isEmpty, "unexpected logs: \(rt.state.log)")
        #expect(rt.find("r1") != nil && rt.find("r3") != nil)
    }

    @Test("virtual_list_scroll_y_false_at_root_renders_without_panicking")
    func virtualListScrollYFalseAtRootRendersWithoutPanicking() throws {
        let src = """
        local ui = require("@rune/ui")
        local version = 1
        return {
            render = function()
                return ui.virtualList({
                    key = "root_inline",
                    scrollY = false,
                    count = 3,
                    estimatedRowHeight = 30,
                    version = version,
                    rowKey = function(i) return "root_r" .. i end,
                    renderRow = function(i)
                        return ui.box({ w = 200, h = 30 }, { ui.text("row-" .. i) })
                    end,
                })
            end,
            bump = function()
                version += 1
            end,
        }
        """
        let script = Script(name: "vlist_inline_root", sources: Sources.single(src))
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(200, 120), pixelScale: 1.0, systemDark: true) { s, cx in
            s.view(cx)
        }
        _ = rt.frame(at: 0.0)
        #expect(rt.find("root_r1") != nil && rt.find("root_r3") != nil)
        try rt.state.call("bump")
        rt.invalidate()
        _ = rt.frame(at: 0.016)
        #expect(rt.find("root_r2") != nil)
    }

    @Test("virtual_list_rejects_invalid_count_estimated_row_height_and_gap")
    func virtualListRejectsInvalidCountEstimatedRowHeightAndGap() {
        let cases: [(String, String)] = [
            ("count = 1e18", "ui.virtualList count must be 0..1000000"),
            ("count = -1", "ui.virtualList count must be 0..1000000"),
            ("count = 1000001", "ui.virtualList count must be 0..1000000"),
            ("count = 0/0", "ui.virtualList count must be 0..1000000"),
            ("count = math.huge", "ui.virtualList count must be 0..1000000"),
            ("count = 2, estimatedRowHeight = 1/0", "estimatedRowHeight"),
            ("count = 2, estimatedRowHeight = 0/0", "estimatedRowHeight"),
            ("count = 2, estimatedRowHeight = 0", "estimatedRowHeight"),
            ("count = 2, estimatedRowHeight = 100001", "estimatedRowHeight"),
            ("count = 2, gap = 0/0", "gap"),
            ("count = 2, gap = 1/0", "gap"),
            ("count = 2, gap = -1", "gap"),
            ("count = 2, gap = 100001", "gap"),
        ]
        for (props, want) in cases {
            let src = "local ui = require(\"@rune/ui\")\nreturn { render = function() return ui.virtualList({ \(props), renderRow = function() return ui.box({}) end }) end }"
            let script = Script(name: "vlist_bounds", sources: Sources.single(src))
            let start = Date()
            let _: El<Void> = script.renderUncached(name: "render", dark: true)
            let elapsed = Date().timeIntervalSince(start)
            #expect(
                script.log.contains { $0.message.contains(want) },
                "expected `\(want)` for `\(props)`, got \(script.log)"
            )
            #expect(elapsed < 1.0, "`\(props)` took \(elapsed)s")
            let rt = Runtime<Script>(state: script, viewport: Vec2(200, 120), pixelScale: 1.0, systemDark: true) { s, cx in
                s.view(cx)
            }
            _ = rt.frame(at: 0.0)
        }
    }
}
