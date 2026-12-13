#if !RunePsychoScriptRuntimeOnly
import Testing
@testable import RunePsychoScript

@Suite("PsychoScript host boundary")
struct SessionTests {
    @Test func nativeFunctionsAndStrings() throws {
        let vm = try Session()
        let cx = vm.context
        let add = cx.newLocalFn("add") { _, args in
            guard let a = args[0].asF64, let b = args[1].asF64 else { throw JsError.typeError("numbers required") }
            #expect(args.len == 2 && args[4].isUndefined)
            return .num(a + b)
        }
        cx.setGlobal("add", add)
        let result = try cx.evalModule("return add(4, 7)")
        #expect(result.asI64 == 11)
        let failure = try cx.evalModule("try { add(1) } catch(e) { return String(e) }")
        #expect(cx.asStr(failure) == "TypeError: numbers required")
        let once = cx.newOnceLocalFn("once") { _, _ in .num(10) }
        #expect(try cx.callFnVal(once).asI64 == 10)
        #expect(try cx.callFnVal(once).isUndefined)
        let text = "hello\u{0}☃ café"
        let record = cx.newObject()
        cx.objSetStr(record, "key\0suffix", cx.newStr(text))
        #expect(cx.objGetStr(record, "key") == nil)
        let content = try #require(cx.objGetStr(record, "key\0suffix"))
        #expect(cx.asStr(content) == text)
        var keys = [String]()
        cx.objForEach(record) { name, _ in keys.append(name) }
        #expect(keys == ["key\0suffix"])
        #expect(cx.objFreeze(record))
        #expect(cx.objIsFrozen(record))
        cx.objSetStr(record, "other", .num(25))
        #expect(cx.objGetStr(record, "other") == nil)
    }

    @Test func typedValuesAndHandlesStayLocal() throws {
        let first = try Session(), second = try Session()
        let ctx = first.context
        let f = try ctx.evalModule("return x => [x, new Uint8Array([0,128,255])]")
        var handle = try #require(JsFn.pin(ctx, f))
        let value = try ctx.callFnVal(handle.val(ctx), args: [.token(17)])
        #expect(ctx.arrayLen(value) == 2)
        #expect(ctx.arrayGet(value, 0)?.asToken == 17)
        let bytes = try #require(ctx.arrayGet(value, 1))
        #expect(ctx.asBytes(bytes) == [0, 128, 255])
        #expect(ctx.asBytes(ctx.newBytes([])) == [])
        #expect(ctx.isArray(value) && !ctx.isPlainObject(value))
        #expect(!second.context.isFn(f) && handle.val(second.context).isUndefined)
        #expect(throws: ScriptError.self) { try second.context.callFnVal(f) }
        first.unpinFn(handle.handle)
        #expect(handle.val(ctx).isUndefined)
        handle = try #require(JsFn.pin(ctx, f))
        #expect(ctx.isFn(handle.val(ctx)))
        let ui = Val.uiHandle(7)
        #expect(!ui.isToken && ui.asUIHandle == 7)
        #expect(Val.tryToken(Val.maxToken + 1) == nil)
        #expect(Val.num(.infinity).asI64 == nil)
        #expect(Val.num(9_007_199_254_740_992).asI64 == nil)
    }

    @Test func promiseJobsAndUnhandledRejections() throws {
        let vm = try Session()
        let ctx = vm.context
        _ = try ctx.evalModule("""
            Promise.resolve(4).then(n => globalThis.answer = n * 3);
            Promise.reject("handled").catch(e => {});
            Promise.reject("lost");
            """)
        #expect(try vm.runPendingJobs() >= 2)
        #expect(ctx.getGlobal("answer")?.asI64 == 12)
        #expect(vm.takeUnhandledRejections() == ["lost"])
        #expect(vm.takeUnhandledRejections().isEmpty)
    }

    @Test func noAmbientIOOrDynamicConstructors() throws {
        let ctx = try Session().context
        let result = try ctx.evalModule("""
            const missing = ["std", "os", "process", "fetch", "eval", "require", "Atomics", "SharedArrayBuffer"];
            for (const name of missing) if (globalThis[name] !== undefined) return name;
            for (const fn of [Function, Object.constructor, (async()=>{}).constructor,
                              (function*(){}).constructor, (async function*(){}).constructor]) {
                try { fn("return 123")(); return "constructor"; } catch (_) {}
            }
            return "ok";
            """)
        #expect(ctx.asStr(result) == "ok")
    }

    @Test func timeLimitStopsLoopsAndGetterReentry() throws {
        let vm = try Session(limits: .init(timeLimit: 0.05))
        #expect(throws: ScriptError.timeout) { try vm.context.evalModule("for (;;) {}") }
        #expect(vm.isFatal)
        let other = try Session(limits: .init(timeLimit: 0.05))
        let obj = try other.context.evalModule("return {get value() { for (;;) {} }}")
        #expect(other.context.objGetStr(obj, "value") == nil)
        #expect(other.isFatal)
    }

    @Test func hardMemoryLimitAndFreshSessions() throws {
        #expect(throws: ScriptError.memory) { try Session(limits: .init(memoryLimit: 1)) }
        let vm = try Session(limits: .init(timeLimit: 2, memoryLimit: 2 * 1024 * 1024))
        #expect(throws: ScriptError.memory) {
            try vm.context.evalModule("const a = []; for (;;) a.push(new Uint8Array(128*1024))")
        }
        #expect(vm.isFatal)
        #expect(vm.memoryBytes <= 2 * 1024 * 1024)
        let other = try Session()
        #expect(try other.context.evalModule("return 20 + 22").asI64 == 42)
    }
}
#endif
