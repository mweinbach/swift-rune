#if !RunePsychoScriptRuntimeOnly
import Testing
@testable import Rune
@testable import RunePsychoScript

// crates/rune-psychoscript/src/vm_tests.rs
@Suite("PsychoScript VM boundary", .serialized)
struct VMBoundaryTests {
    @Test func malformedUTF16AndNonStrings() throws {
        let session = try Session()
        let ctx = session.context
        let lone = try ctx.evalModule(#"return "a\uD800b\uDC00🚀";"#)
        #expect(ctx.withStr(lone) { $0 } == "a\u{fffd}b\u{fffd}🚀")
        let object = try ctx.evalModule(#"return {"a\uD800": 3};"#)
        var keys = [String]()
        ctx.objForEach(object) { name, _ in keys.append(name) }
        #expect(keys == ["a\u{fffd}"])
        for text in ["hello-ascii", "héllo 🚀", "a\u{0}b"] {
            #expect(ctx.withStr(ctx.newStr(text)) { $0 } == text)
        }
        for value in [Val.null, .undefined, .num(42), .bool(false), object, ctx.newArray()] {
            #expect(ctx.withStr(value) { _ in true } == nil)
        }
    }

    @Test func frozenValuesRejectHostAndStrictJSWrites() throws {
        let session = try Session(), other = try Session()
        let cx = session.context
        let change = try cx.evalModule("""
            Object.freeze = Object.isFrozen = () => { throw Error("replacement") };
            return (o, a) => {
              "use strict";
              let errors = 0;
              try { o.x = 99; } catch (e) { if (e.name === "TypeError") ++errors; }
              try { a.push(3); } catch (e) { if (e.name === "TypeError") ++errors; }
              return errors;
            }
            """)
        for v in [Val.null, .undefined, .bool(false), .num(0), cx.newStr("s"),
                  cx.newBytes([1, 2]), other.context.newObject()] {
            #expect(!cx.objFreeze(v))
            #expect(!cx.objIsFrozen(v))
        }
        let o = cx.newObjectWith([("x", .num(1))])
        let array = cx.newArrayFrom([.num(1), cx.newStr("two")])
        cx.arrayPush(array, o)
        cx.arrayPush(o, .num(9))
        #expect(cx.arrayLen(array) == 3)
        #expect(cx.objGetStr(o, "0") == nil)
        for v in [o, array] {
            #expect(!cx.objIsFrozen(v))
            #expect(cx.objFreeze(v))
            #expect(cx.objIsFrozen(v))
        }
        cx.arrayPush(array, .num(4))
        cx.objSetStr(o, "x", .num(4))
        #expect(try cx.callFnVal(change, args: [o, array]).asI64 == 2)
        #expect(cx.arrayLen(array) == 3)
        #expect(cx.objGetStr(o, "x")?.asI64 == 1)
        #expect(!session.isFatal)
    }

    @Test func requireRethrowsOriginalValuesAndCachesFailuresPerSession() throws {
        let src = Sources().with("bad.js", "++COUNTER.loads; throw undefined;")
            .with("object.js", "++COUNTER.loads; throw COUNTER;")
            .with("init.js", """
                let first = false, object = false, repeats = 0;
                try { require("./bad"); } catch (e) { first = e === undefined; }
                try { require("./object"); } catch (e) { object = e === COUNTER; }
                module.exports = { read() {
                  for (const name of ["./bad", "./object"]) {
                    try { require(name); } catch (e) { ++repeats; }
                  }
                  return [first, object, repeats, COUNTER.loads];
                } };
                """)
        let opts = ScriptOptions().setup { host in
            host.global("COUNTER", host.ctx.newObjectWith([("loads", .num(0))]))
        }
        let script = Script("required", src, options: opts)
        #expect(try script.query("read") == [true, true, 2, 2])
        #expect(try script.query("read") == [true, true, 4, 2])
        #expect(script.withCtx { !$0.isFatal && $0.roots.isEmpty } == true)
        let standalone = try Session()
        let bad = try src.entry("bad.js").compile()
        standalone.context.setGlobal("COUNTER", standalone.context.newObject())
        #expect(throws: ScriptError.self) { try standalone.context.evalEntry(bad) }
        #expect(standalone.context.roots.isEmpty)
    }

    @Test func hugeSparseCollectionsRejectBeforeEnumeration() throws {
        let bodies = [
            ("ui.col({}, a)", "too many children"),
            ("ui.rich(a)", "too many segments"),
            ("ui.col({}, ui.each(a, () => 'k', () => 1, () => ui.box()))", "too many items"),
            ("ui.virtualList({count: 2, estimatedRowHeight: 20, rowVersions: a, renderRow: () => ui.box()})",
             "rowVersions length")
        ]
        for (body, message) in bodies {
            let script = Script("bounds", .single("""
                const ui = require("@rune/ui");
                module.exports = { render() { const a = []; a[0xfffffffe] = 1; return \(body); } };
                """))
            let _: El<Void> = script.renderUncached(dark: true)
            #expect(script.log.contains { $0.message.contains(message) })
            #expect(script.withCtx { $0.isFatal } == false)
        }
    }

    @Test func nestedHostReadsOnceFunctionAndEphemeralCaptureLifetime() throws {
        final class Marker {}
        weak var captured: Marker?
        let opts = ScriptOptions().setup { host in
            let ctx = host.ctx
            ctx.setUserData("data")
            ctx.withUserDataOrDefault([Int]()) { $0.append(1) }
            ctx.withUserDataOrDefault([Int]()) { $0.append(2) }
            let once = ctx.newOnceLocalFn("once") { cx, _ in
                let recursive = try #require(cx.getGlobal("once"))
                let result = try cx.callFnVal(recursive)
                return .bool(result.isUndefined)
            }
            host.global("once", once)
            host.global("make", ctx.newLocalFn("make") { cx, _ in
                let marker = Marker()
                captured = marker
                return cx.newLocalFn("temporary") { cx, _ in
                    withExtendedLifetime(marker) {}
                    let id = cx.vmId
                    return .bool(cx.withUserData(String.self) { value in
                        value == "data" && cx.getUserData([Int].self) == [1, 2] && cx.vmId == id
                    } == true)
                }
            })
        }
        let script = Script("callbacks", .single("""
            let f = make();
            module.exports = { invoke: () => [once(), typeof once(), f()], release() { f = null; } };
            """), options: opts)
        #expect(try script.query("invoke") == [true, "undefined", true])
        script.collectGarbage()
        #expect(captured != nil)
        try script.call("release")
        script.collectGarbage()
        #expect(captured == nil)
    }

    @Test func capturedIntrinsicsProtectJSONStylesTimersAndStackDiagnostics() throws {
        let src = Sources().with("data.json", #"{"ok":true,"n":7}"#)
            .with("init.js", """
                const ui = require("@rune/ui");
                function tampered() { throw Error("tampered"); }
                Map.prototype.get = Map.prototype.set = Map.prototype.delete = tampered;
                Array.prototype[Symbol.iterator] = Object.isFrozen = JSON.parse = tampered;
                JSON = null;
                const loaded = require("@self/data.json");
                const frozen = Object.freeze({pad: 5}), mutable = {pad: 2};
                let n = 0;
                module.exports = {
                  render() { return ui.col([ui.box(frozen), ui.box(mutable)]); },
                  start() {
                    mutable.pad = 11;
                    task.spawn(async () => { await task.wait(0.05); n += loaded.n; });
                  },
                  state() { return [loaded.ok, n]; },
                  fail() { throw Error("sync-boom"); },
                  hostile() { throw {get stack() { tampered(); }, toString() { return "hostile"; }}; }
                };
                """)
        let script = Script("intrinsics", src)
        let before: El<Void> = script.renderUncached(dark: false)
        #expect(before.children.map(\.layout.padding.top) == [5, 2])
        try script.call("start")
        script.poll(0.1)
        let after: El<Void> = script.renderUncached(dark: false)
        #expect(after.children.map(\.layout.padding.top) == [5, 11])
        #expect(try script.query("state") == [true, 7])
        #expect(script.log.isEmpty)
        let session = try #require(script.vm?.session)
        session.gcStep()
        #expect(script.memory > 0 && script.memory == session.measureMemory())
        let _: El<Void> = script.renderUncached("fail", dark: true)
        #expect(script.log.contains { $0.message.contains("sync-boom") && $0.message.contains("init.js:") })
        #expect(throws: ScriptError.self) { try script.query("hostile") }
        #expect(script.log.last?.message.contains("hostile") == true)
        #expect(!session.isFatal)
    }

    @Test func headlessScriptsCanUseHostModulesAndSignals() throws {
        let opts = ScriptOptions().withUI(false).setup { host in
            host.registerModule("@app/headless", host.ctx.newObjectWith([("answer", .num(42))]))
        }
        let script = Script("headless", .single("""
            const api = require("@app/headless"), signal = require("@rune/signal").new();
            let missing = false;
            try { require("@rune/ui"); } catch (_) { missing = true; }
            module.exports = {
              check: () => [api.answer, missing, typeof __rune_jsx, typeof __rune_frag, typeof signal.Fire],
              render: () => null
            };
            """), options: opts)
        #expect(try script.query("check") == [42, true, "undefined", "undefined", "function"])
        let fn = try exported(script, "render")
        #expect(throws: Script.uiDisabled) {
            let _: El<Void>? = try script.tryRenderFn(dark: false, fn)
        }
    }

    @Test func asyncReceiversFailuresCancellationAndDroppedCompletions() throws {
        var gate: Completer?
        let opts = ScriptOptions().setup { host in
            let ctx = host.ctx
            let add = ctx.asyncFn("add") { cx, args, done in
                let tag = cx.objGetStr(args.this, "tag").flatMap(cx.asStr) ?? "none"
                guard let a = args[0].asI64 else { throw JsError.typeError("a must be int") }
                if a < 0 { done.reject("negative") }
                else { done.complete(.string("\(tag):\(a + (args[1].asI64 ?? 0))")) }
            }
            host.global("api", ctx.newObjectWith([("add", add), ("tag", ctx.newStr("api"))]))
            host.global("dropMe", ctx.asyncFn("dropMe") { _, _, _ in })
            host.global("gate", ctx.asyncFn("gate") { _, _, done in gate = done })
        }
        let script = Script("async", .single("""
            delete Array.prototype[Symbol.iterator];
            const results = [];
            let handle, after = false;
            module.exports = {
              run() {
                task.spawn(async () => {
                  results.push(await api.add(20, 22));
                  try { await api.add(-1); } catch (e) { results.push(e.message); }
                  try { await api.add("bad"); } catch (e) { results.push(e.message); }
                  results.push(await sum(), await sum(5), await sum(5,7), await sum(1,2,3,4));
                  results.push((await dropMe()) === null);
                });
                handle = task.spawn(async () => { await gate(); await task.wait(0.1); after = true; });
              },
              stop() { task.cancel(handle); },
              state() { return [results, after]; }
            };
            """), options: opts)
        script.withCtx { ctx in
            ctx.setGlobal("sum", ctx.asyncFn("sum") { _, args, done in
                done.complete(.integer(args.values.reduce(0) { $0 + ($1.asI64 ?? 0) }))
            })
        }
        try script.call("run")
        for step in 1...12 { script.poll(Double(step) / 100) }
        try #require(gate).complete(true)
        script.poll(0.14)
        try script.call("stop")
        script.poll(0.5)
        script.poll(0.6)
        #expect(try script.query("state") == [["api:42", "negative", "a must be int", 0, 5, 12, 10, true], false])
        let scheduler = try #require(script.vm?.scheduler)
        #expect(scheduler.jobs.isEmpty && scheduler.parkedCount == 0)
        #expect(script.log.isEmpty)
    }
}
#endif
