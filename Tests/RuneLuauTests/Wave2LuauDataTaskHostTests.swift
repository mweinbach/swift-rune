import Foundation
import Testing
@testable import Rune
@testable import RuneLuau

private final class DataBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

private func countDataNodes(_ data: LuauData) -> Int {
    switch data {
    case .list(let items):
        return 1 + items.reduce(0) { $0 + countDataNodes($1) }
    case .map(let fields):
        return 1 + fields.values.reduce(0) { $0 + countDataNodes($1) }
    default:
        return 1
    }
}

private func chainDepth(_ data: LuauData) -> Int {
    switch data {
    case .map(let fields):
        return 1 + (fields["a"].map(chainDepth) ?? 0)
    case .list(let items):
        return 1 + (items.first.map(chainDepth) ?? 0)
    default:
        return 0
    }
}

@Suite("Wave 2 Luau Data, Task, Host, Press & Watchdog Tests")
struct Wave2LuauDataTaskHostTests {

    // MARK: - data_tests.rs

    @Test("Wide legitimate tables convert intact across query and host node props")
    func wideLegitimateTablesConvertIntact() throws {
        let seen = DataBox<LuauData?>(nil)
        let logged = DataBox<[(LogLevel, String)]>([])
        let node = HostNode(name: "probe") { (args: NodeArgs) -> El<Void> in
            seen.value = args.data("payload")
            return Rune.el()
        }
        let src = """
        local ui = require("@rune/ui")
        local rows = {}
        for i = 1, 500 do
            rows[i] = { id = i, label = "item-" .. i, active = (i % 2 == 0), ratio = i + 0.5 }
        end
        return {
            render = function()
                return ui.probe({ payload = rows })
            end,
            fetch = function()
                return rows
            end,
            echo = function(v)
                return v
            end,
        }
        """
        let options = ScriptOptions()
            .node(node)
            .onLog { level, message in logged.value.append((level, message)) }
        let script = Script(name: "data_wide", sources: Sources.single(src), options: options)
        #expect(script.error == nil)

        let _: El<Void> = script.renderUncached(name: "render", dark: true)
        #expect(logged.value.isEmpty)
        let fromProps = try #require(seen.value)
        let fromQuery = try script.query("fetch")
        #expect(fromProps == fromQuery)
        #expect(countDataNodes(fromQuery) == 1 + 500 * 5)

        guard case .list(let items) = fromQuery else {
            Issue.record("expected .list, got \(fromQuery)")
            return
        }
        #expect(items.count == 500)
        #expect(items[0].get("id").asInt64 == 1)
        #expect(items[0].get("label").asString == "item-1")
        #expect(items[0].get("active") == .bool(false))
        #expect(items[0].get("ratio").asDouble == 1.5)
        #expect(items[499].get("id").asInt64 == 500)
        #expect(items[499].get("active") == .bool(true))

        let echoed = try script.query("echo", args: [fromQuery])
        #expect(echoed == fromQuery)
    }

    @Test("Cyclic and exponential DAG tables stop at MAX_VALUES budget in both props and query")
    func cyclicAndDagTablesStopAtBudget() throws {
        let cases: [(String, String)] = [
            ("cyclic_list", "local t = {}\nt[1] = t\nt[2] = t"),
            ("cyclic_map", "local t = {}\nt.a = t\nt.b = t"),
            ("diamond_dag", "local t = { 1 }\nfor _ = 1, 60 do t = { t, t } end"),
            ("table_keys", "local t = {}\nfor i = 1, 100000 do t[{}] = i end"),
        ]
        for (name, setup) in cases {
            let seen = DataBox<LuauData?>(nil)
            let logged = DataBox<[(LogLevel, String)]>([])
            let node = HostNode(name: "probe") { (args: NodeArgs) -> El<Void> in
                seen.value = args.data("tree")
                return Rune.el()
            }
            let src = """
            local ui = require("@rune/ui")
            \(setup)
            return {
                render = function()
                    return ui.probe({ tree = t, extra = t })
                end,
                fetch = function()
                    return t
                end,
            }
            """
            var options = ScriptOptions()
                .node(node)
                .onLog { level, message in logged.value.append((level, message)) }
            #if DEBUG
            // Pure-Swift Luau VM in -Onone debug builds needs >250ms to allocate 100,000 table keys.
            options = options.timeLimit(.seconds(5))
            #endif
            let script = Script(name: name, sources: Sources.single(src), options: options)
            #expect(script.error == nil, "\(name): \(String(describing: script.error))")

            let _: El<Void> = script.renderUncached(name: "render", dark: true)
            #expect(!logged.value.contains { $0.0 == .error }, "\(name): \(logged.value)")
            let fromProps = try #require(seen.value, "\(name): missing tree prop")
            #expect(countDataNodes(fromProps) <= LuauData.maxValues, "\(name) props exceeded budget")

            let fromQuery = try script.query("fetch")
            #expect(countDataNodes(fromQuery) <= LuauData.maxValues, "\(name) query exceeded budget")
        }
    }

    // MARK: - task_tests.rs

    @Test("Timer order tie-breaking and task.spawn cancelling delayed thread")
    func timerOrderTieBreakingAndSpawnCancelsDelay() throws {
        let src = """
        local order = {}
        local spawnedRuns = 0
        return {
            start = function()
                task.delay(0.2, function() table.insert(order, "b1") end)
                task.delay(0.1, function() table.insert(order, "a1") end)
                task.delay(0.1, function() table.insert(order, "a2") end)
                task.delay(0.2, function() table.insert(order, "b2") end)
                local early = coroutine.create(function()
                    spawnedRuns += 1
                end)
                task.delay(0.15, early)
                task.spawn(early)
            end,
            state = function()
                return { order = order, spawnedRuns = spawnedRuns }
            end,
        }
        """
        let script = Script(name: "task_order", sources: Sources.single(src))
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in Rune.el() }
        rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rt.frame(at: 0.0)
        try rt.state.call("start")
        _ = rt.frame(at: 0.12)
        _ = rt.frame(at: 0.24)
        let st = try rt.state.query("state")
        #expect(st.get("spawnedRuns").asInt64 == 1)
        #expect(st.get("order") == .list([.string("a1"), .string("a2"), .string("b1"), .string("b2")]))
        #expect(rt.state.log.isEmpty)
    }

    @Test("Re-parking one thread 5000 times compacts stale timers and keeps heap bounded")
    func reparkingOneThread5000TimesKeepsTimerHeapBounded() throws {
        let src = """
        local fires = 0
        local others = {}
        return {
            churn = function()
                for k = 1, 10 do
                    task.delay(0.15 + k * 0.01, function()
                        table.insert(others, k)
                    end)
                end
                local th = coroutine.create(function()
                    fires += 1
                end)
                for i = 1, 5000 do
                    task.delay(100 + i, th)
                end
                task.delay(0.3, th)
            end,
            state = function()
                return { fires = fires, others = others }
            end,
        }
        """
        let script = Script(name: "task_repark_compact", sources: Sources.single(src))
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in Rune.el() }
        rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rt.frame(at: 0.0)
        try rt.state.call("churn")

        let stats = try #require(rt.state.schedulerStats)
        #expect(stats.parked == 11)
        #expect(stats.timerHeap <= stats.parked * 2 + 64)

        _ = rt.frame(at: 0.28)
        let mid = try rt.state.query("state")
        #expect(mid.get("fires").asInt64 == 0)
        #expect(mid.get("others") == .list((1...10).map { .integer(Int64($0)) }))

        // Allow margin for wall-clock elapsed while running 5000 Luau iterations in -Onone debug.
        _ = rt.frame(at: 0.60)
        let done = try rt.state.query("state")
        #expect(done.get("fires").asInt64 == 1)
        let after = try #require(rt.state.schedulerStats)
        #expect(after.parked == 0)
        #expect(after.timerHeap == 0)
        #expect(rt.state.log.isEmpty)
    }

    @Test("Cancelling 5000 far-future timers behind a live timer compacts heap")
    func cancelling5000FarFutureTimersKeepsTimerHeapBounded() throws {
        let src = """
        local cancelledFires = 0
        local liveFires = 0
        return {
            churn = function()
                task.delay(0.2, function()
                    liveFires += 1
                end)
                for i = 1, 5000 do
                    local th = task.delay(1000 + i, function()
                        cancelledFires += 1
                    end)
                    task.cancel(th)
                end
            end,
            state = function()
                return { cancelled = cancelledFires, live = liveFires }
            end,
        }
        """
        var options = ScriptOptions()
        #if DEBUG
        // Pure-Swift Luau VM in -Onone debug builds needs >250ms to create & cancel 5000 coroutines.
        options = options.timeLimit(.seconds(5))
        #endif
        let script = Script(name: "task_cancel_compact", sources: Sources.single(src), options: options)
        #expect(script.error == nil)
        let rt = Runtime<Script>(state: script, viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in Rune.el() }
        rt.poll = { s, now, tx in s.poll(now: now, tx: &tx) }
        _ = rt.frame(at: 0.0)
        try rt.state.call("churn")

        let stats = try #require(rt.state.schedulerStats)
        #expect(stats.parked == 1)
        #expect(stats.timerHeap <= stats.parked * 2 + 64)

        _ = rt.frame(at: 0.25)
        let st = try rt.state.query("state")
        #expect(st.get("live").asInt64 == 1)
        #expect(st.get("cancelled").asInt64 == 0)
        let after = try #require(rt.state.schedulerStats)
        #expect(after.parked == 0)
        #expect(after.timerHeap == 0)
        #expect(rt.state.log.isEmpty)
    }

    // MARK: - ui/host_tests.rs

    private func renderProbe(_ propsLua: String) -> [(LogLevel, String)] {
        let logged = DataBox<[(LogLevel, String)]>([])
        let node = HostNode(name: "probe") { (args: NodeArgs) -> El<Void> in
            Rune.text(args.string("text") ?? "")
        }.props { $0 == "text" }
        let options = ScriptOptions()
            .node(node)
            .onLog { level, message in logged.value.append((level, message)) }
        let src = """
        local ui = require("@rune/ui")
        local M = {}
        function M.render(view)
            return ui.probe(\(propsLua))
        end
        return M
        """
        let script = Script(name: "probe", sources: Sources.single(src), options: options)
        #expect(script.error == nil)
        let _: El<Void> = script.renderUncached(name: "render", dark: false)
        return logged.value
    }

    @Test("Unlisted prop on an app-defined HostNode with .props(...) errors in debug and warns in release")
    func unlistedPropOnAppDefinedNode() {
        let logged = renderProbe(#"{ text = "a", autofocus = true }"#)
        #if DEBUG
        let level: LogLevel = .error
        #else
        let level: LogLevel = .warn
        #endif
        #expect(logged.contains { $0.0 == level && $0.1.contains("ui.probe: unknown prop `autofocus`") })

        // Unlisted handler prop is also caught when HostNode lists its props.
        let loggedHandler = renderProbe(#"{ text = "a", onPress = function() end }"#)
        #expect(loggedHandler.contains { $0.0 == level && $0.1.contains("ui.probe: unknown prop `onPress`") })
    }

    @Test("Listed prop and standard props on app-defined HostNode are accepted")
    func listedAndStandardPropsOnAppDefinedNode() {
        let logged = renderProbe(#"{ text = "a", key = "probe" }"#)
        #expect(!logged.contains { $0.0 == .error || $0.1.contains("unknown prop") })

        let names = propNames()
        for expected in [
            "maxLines", "matched", "matchedCrop", "pressScale", "scale", "rotate",
            "origin", "offset", "outline", "outlineWidth", "raise", "cols", "aspect",
            "onScroll", "dragAxis", "cursor", "helpOpen", "enter", "exit", "layout",
        ] {
            #expect(names.contains(expected), "propNames() missing \(expected)")
        }

        let loggedStd = renderProbe(
            #"{ text = "a", key = "probe", w = "50%", h = "40%", matched = "m1", matchedCrop = true, pressScale = 0.96, scale = 1.0, rotate = 15, origin = { x = 0.5, y = 0.5 }, offset = { x = 2, y = -2 }, outline = "indicator", outlineWidth = 2, raise = true, clip = 8, cols = 2, aspect = 1.5, role = "progressbar", dragAxis = "x" }"#
        )
        #expect(!loggedStd.contains { $0.0 == .error || $0.1.contains("unknown prop") }, "got \(loggedStd)")
    }

    @Test("Nested and cyclic table props read up to depth limit 64 cleanly")
    func nestedAndCyclicTablePropsReadUpToDepthLimit() throws {
        func probeTree(setup: String, expr: String) -> (LuauData?, [(LogLevel, String)]) {
            let logged = DataBox<[(LogLevel, String)]>([])
            let seen = DataBox<LuauData?>(nil)
            let node = HostNode(name: "probe") { (args: NodeArgs) -> El<Void> in
                seen.value = args.data("tree")
                return Rune.el()
            }
            let options = ScriptOptions()
                .node(node)
                .onLog { level, message in logged.value.append((level, message)) }
            let src = """
            local ui = require("@rune/ui")
            \(setup)
            local M = {}
            function M.render(view)
                return ui.probe({ tree = \(expr) })
            end
            return M
            """
            let script = Script(name: "probe_tree", sources: Sources.single(src), options: options)
            #expect(script.error == nil)
            let _: El<Void> = script.renderUncached(name: "render", dark: false)
            return (seen.value, logged.value)
        }

        func nest(_ depth: Int, _ open: String, _ close: String) -> String {
            String(repeating: open, count: depth) + "1" + String(repeating: close, count: depth)
        }

        let cases: [(String, String, Int)] = [
            ("", nest(30, "{ a = ", " }"), 30),
            ("", nest(63, "{ a = ", " }"), 63),
            ("", nest(70, "{ a = ", " }"), 64),
            ("", nest(70, "{ ", " }"), 64),
            ("local t = {}\nt.a = t", "t", 64),
            ("local t = {}\nt[1] = t", "t", 64),
        ]
        for (setup, expr, expectedDepth) in cases {
            let (treeOpt, logged) = probeTree(setup: setup, expr: expr)
            #expect(!logged.contains { $0.0 == .error }, "\(setup) \(expr): \(logged)")
            let tree = try #require(treeOpt)
            #expect(chainDepth(tree) == expectedDepth)
        }

        let (leafTree, _) = probeTree(setup: "", expr: #"{ a = { b = { c = "leaf" } }, n = 2 }"#)
        let tree = try #require(leafTree)
        #expect(tree.get("a").get("b").get("c").asString == "leaf")
        #expect(tree.get("n").asInt64 == 2)
    }

    // MARK: - Press.run (#1378)

    @Test("Press.run invokes host node press handler directly with Tx mods and extra fields")
    func pressRunInvokesHandlerWithModsAndFields() throws {
        struct HostState {}
        let captured = DataBox<Press?>(nil)
        let node = HostNode(name: "keyTarget") { (args: NodeArgs) -> El<HostState> in
            captured.value = args.pressLater("onPress")
            return Rune.el()
        }
        let src = """
        local ui = require("@rune/ui")
        local last = nil
        return {
            render = function()
                return ui.keyTarget({
                    key = "editor",
                    onPress = function(ev)
                        last = ev
                    end,
                })
            end,
            last = function() return last end,
        }
        """
        let script = Script(name: "press_run", sources: Sources.single(src), options: ScriptOptions().node(node))
        #expect(script.error == nil)
        let _: El<HostState> = script.renderUncached(name: "render", dark: false)

        let press = try #require(captured.value)
        var state = HostState()
        var tx = Tx()
        #if os(macOS)
        tx.mods = Mods(shift: true, ctrl: false, alt: true, cmd: true)
        #else
        tx.mods = Mods(shift: true, ctrl: true, alt: true, cmd: false)
        #endif
        press.run(&state, tx: &tx, fields: [("action", .string("submit")), ("code", .integer(13))])

        let ev = try script.query("last")
        #expect(ev.get("kind").asString == "press")
        #expect(ev.get("key").asString == "editor")
        #expect(ev.get("shift").asBool == true)
        #expect(ev.get("alt").asBool == true)
        #expect(ev.get("mod").asBool == true)
        #expect(ev.get("action").asString == "submit")
        #expect(ev.get("code").asInt64 == 13)
    }

    // MARK: - CPU-time Watchdog (#1340)

    @Test("Watchdog charges thread CPU time, ignores wall wait until 20x backstop, and logs backstop once")
    func watchdogCpuTimeAndWallBackstop() throws {
        let start = ContinuousClock.now
        var wall = start
        var cpuNs: Double = 0.0
        var backstopLogs: [String] = []

        let watchdog = LuauWatchdog(
            now: { wall },
            cpuMark: { ThreadCpuMark(nanoseconds: 1_000) },
            cpuSince: { _ in cpuNs },
            onBackstop: { backstopLogs.append($0) }
        )

        let limit = Duration.milliseconds(100)
        let armed = watchdog.arm(timeLimit: limit)
        defer { armed.disarm() }

        // Wall time passes 5x budget (500 ms), but thread CPU is only 10 ms: must NOT stop.
        wall = start + .milliseconds(500)
        cpuNs = 10_000_000.0
        for _ in 0..<256 {
            try watchdog.tick(location: { "plugin.luau:42" })
        }
        #expect(backstopLogs.isEmpty)

        // Wall time passes 20x budget (2000 ms) with CPU still under budget: backstop stops and logs once.
        wall = start + .milliseconds(2000)
        for _ in 0..<255 {
            try watchdog.tick(location: { "plugin.luau:42" })
        }
        do {
            try watchdog.tick(location: { "plugin.luau:42" })
            Issue.record("expected wall-clock backstop timeout")
        } catch let err as LuauRuntimeError {
            #expect(err.isTimeout)
        }
        #expect(backstopLogs.count == 1)
        #expect(backstopLogs[0].contains("plugin.luau:42"))
        #expect(backstopLogs[0].contains("starved, not looping"))

        // If script catches with pcall, next safepoint stops again without duplicating the stderr line.
        for _ in 0..<255 {
            try watchdog.tick(location: { "plugin.luau:42" })
        }
        do {
            try watchdog.tick(location: { "plugin.luau:42" })
            Issue.record("expected repeated stop after pcall")
        } catch let err as LuauRuntimeError {
            #expect(err.isTimeout)
        }
        #expect(backstopLogs.count == 1)
    }

    @Test("Watchdog stops immediately once thread CPU budget is spent, and handles huge limits safely")
    func watchdogCpuBudgetAndHugeLimit() throws {
        let start = ContinuousClock.now
        let wall = start
        var cpuNs: Double = 0.0
        var backstopLogs: [String] = []

        let watchdog = LuauWatchdog(
            now: { wall },
            cpuMark: { ThreadCpuMark(nanoseconds: 500) },
            cpuSince: { _ in cpuNs },
            onBackstop: { backstopLogs.append($0) }
        )

        let armed = watchdog.arm(timeLimit: .milliseconds(50))
        cpuNs = 50_000_000.0
        for _ in 0..<255 {
            try watchdog.tick()
        }
        do {
            try watchdog.tick()
            Issue.record("expected CPU budget timeout")
        } catch let err as LuauRuntimeError {
            #expect(err.isTimeout)
        }
        #expect(backstopLogs.isEmpty, "CPU budget stop must not log backstop warning")
        armed.disarm()

        // Huge duration must not overflow or trap when computing budget / 20x backstop.
        let hugeArmed = watchdog.arm(timeLimit: .seconds(Int64.max / 2))
        cpuNs = 0.0
        for _ in 0..<256 {
            try watchdog.tick()
        }
        hugeArmed.disarm()
    }
}
