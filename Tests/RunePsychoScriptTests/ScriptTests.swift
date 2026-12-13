#if !RunePsychoScriptRuntimeOnly
import Rune
import Testing
@testable import RunePsychoScript

func exported(_ script: Script, _ name: String) throws -> JsFn {
    let object = try #require(script.module)
    return try #require(script.withCtx { object.getFn($0, name) } ?? nil)
}

@Suite("PsychoScript host lifecycle and routing")
struct ScriptTests {
    @Test func reloadIsAtomicPreservesStateAndInvalidatesHandles() throws {
        let before = Sources.single("""
            let n = 1;
            module.exports = {
                inc(x) { n += x; }, state() { return n; },
                saveHotState() { return { n }; }
            };
            """)
        let script = Script("plugin", before)
        #expect(script.error == nil)
        let inc = try exported(script, "inc")
        let oldID = script.vmId
        let oldVersion = script.version
        try script.spawnFn(inc, [4])
        #expect(try script.query("state") == 5)
        #expect(script.version > oldVersion)
        #expect(throws: ScriptError.self) { try script.reload(.single("throw Error('entry failed')")) }
        #expect(script.vmId == oldID)
        #expect(script.error == nil)
        #expect(script.sources.entryPath == before.entryPath)
        try script.spawnFnWith(inc) { _ in [.num(2)] }
        #expect(try script.query("state") == 7)
        script.prewarm()
        let warmed = script.spare?.id
        try script.reload(.single("""
            let value = -1;
            module.exports = { loadHotState({n}) { value = 2*n; }, state: () => value };
            """))
        #expect(script.vmId == warmed && script.vmId != oldID)
        #expect(try script.query("state") == 14)
        #expect(script.metrics.reloads == 1 && script.metrics.lastReload != nil)
        #expect(throws: Script.wrongVM) { try script.spawnFn(inc) }
        #expect(throws: Script.wrongVM) { try script.evalFn(inc) }
    }

    @Test func failedStartupCanRecoverAndSynchronousEntryIsGuarded() throws {
        let script = Script("bad", .single("const a = ;"))
        #expect(script.error?.kind == .syntax)
        #expect(script.vmId == nil)
        try script.reload(.single("module.exports = { answer: () => 42 };"))
        #expect(script.error == nil)
        let f = try exported(script, "answer")
        let version = script.version
        #expect(try script.evalFn(f) == 42)
        #expect(version == script.version)
        script.withSession { _ in
            #expect(script.isEntered)
            #expect(script.withCtx { _ in true } == nil)
            #expect(throws: Script.reentry) { try script.evalFn(f) }
            #expect(throws: Script.reentry) { try script.call("answer") }
            #expect(!script.poll(123))
        }
        #expect(!script.isEntered)
    }

    @Test func evalSchedulesDefersAndClockAdvancesDuringIdle() throws {
        let script = Script("clock", .single("""
            let n = 0;
            module.exports = {
                schedule() { task.defer(() => n++); setTimeout(() => n += 10, 100); },
                get: () => n
            };
            """))
        let schedule = try exported(script, "schedule")
        let get = try exported(script, "get")
        script.poll(42)
        _ = try script.evalFn(schedule)
        #expect(script.nextDeadline == 42)
        #expect(try script.evalFn(get) == 0)
        #expect(script.poll(42.05))
        #expect(try script.evalFn(get) == 1)
        let deadline = try #require(script.nextDeadline)
        #expect(deadline >= 42.1)
        #expect(script.poll(deadline + 1))
        #expect(try script.evalFn(get) == 11)
        #expect(script.nextDeadline == nil)
    }

    @Test func hotReloadDisposesSpareAndDropsOldResults() throws {
        var aborted = 0
        let options = ScriptOptions().setup { host in
            let ctx = host.ctx
            let abort = ctx.newLocalFn("abort") { _, _ in
                aborted += 1
                return .undefined
            }
            let add = try ctx.required(host.disposeSignal, "addEventListener")
            _ = try ctx.callFnVal(add, this: host.disposeSignal, args: [ctx.newStr("abort"), abort])
        }
        var script: Script? = Script("spare", .single("module.exports = {};"), options: options)
        weak let weakScript = script
        #expect(script?.error == nil)
        script?.prewarm()
        #expect(script?.spare != nil)
        #expect(aborted == 0)
        script?.collectGarbage()
        #expect(script?.spare == nil && aborted == 1)
        script = nil
        #expect(aborted == 2 && weakScript == nil)
    }

    @Test func routingIsOneShotAndGenerationSafe() throws {
        let script = Script("tag", .single("""
            let events = [];
            module.exports = { emit: (e) => events.push(e), read: () => events };
            """))
        let callback = try exported(script, "emit")
        let read = try exported(script, "read")
        var held: RoutedEvent?
        script.setEventRouter { tag, event, tx in
            #expect(tag == event.tag)
            #expect(tx == nil)
            held = event
            return true
        }
        let handler = script.withEventTag(2) {
            #expect(throws: ScriptError.self) {
                try script.withEventTag(3) { throw ScriptError.runtime("stop") }
            }
            return Handler(script, callback, tag: script.currentEventTag)
        }
        #expect(handler.tag == 2 && script.currentEventTag == nil)
        var tx: Tx?
        #expect(handler.handle("hover", "box", fields: ["entered": true], tx: &tx))
        #expect(try script.evalFn(read) == [])
        #expect(held?.run() == true && held?.run() == false)
        #expect(try script.evalFn(read) == [["key": "box", "kind": "hover", "entered": true]])
        #expect(handler.handle("press", nil, fields: [:], tx: &tx))
        try script.reload(.single("module.exports = {};"))
        #expect(held?.run() == false)
        #expect(!handler.handle("press", nil, fields: [:], tx: &tx))
    }

    @Test func scrollingCoalescesCancelsAndTracksBoundedPaths() throws {
        let script = Script("scroll", .single("""
            let events = [];
            module.exports = { emit: (e) => events.push(e), read: () => events };
            """))
        let handler = Handler(script, try exported(script, "emit"), tag: nil)
        let read = try exported(script, "read")
        func queue(_ y: Float) {
            script.queueScroll("path", handler, "list", ScrollPos(offset: Vec2(2, y), max: Vec2(4, 10)))
        }
        queue(1)
        queue(5)
        queue(5)
        #expect(script.poll(1))
        #expect(try script.evalFn(read) == [[
            "kind": "scroll", "key": "list", "x": 2, "y": 5, "maxX": 4, "maxY": 10, "fy": 0.5
        ]])
        queue(4)
        queue(5)
        #expect(!script.poll(2))
        for i in 0...ScriptScroll.trackCap { script.queueScroll("p\(i)", handler, nil, ScrollPos()) }
        #expect(script.scroll.pending.count == ScriptScroll.trackCap)
        #expect(script.scroll.pending["p0"] == nil)
        try script.reload(.single("module.exports = {};"))
        #expect(script.scroll.pending.isEmpty && script.scroll.last.isEmpty)
    }
}
#endif
