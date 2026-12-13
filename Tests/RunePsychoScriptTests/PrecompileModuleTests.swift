import Foundation
import Testing
@testable import RunePsychoScript

@Suite("Portable PSBC compiler")
struct PrecompileModuleTests {
    #if RunePsychoScriptRuntimeOnly
    @Test func noSourceCompilerInRuntimeBuild() {
        #expect(throws: ScriptError.self) { try precompileModuleStripped("init.ts", "return 1") }
    }
    #else
    // Run both forms. The full image uses its checked source, while the
    // stripped image only has the emitted instructions available.
    private func compare(_ source: String, _ expected: ScriptData, name: String = "init.js") throws {
        for strip in [false, true] {
            let bytes = try strip ? precompileModuleStripped(name, source) : precompileModule(name, source)
            let ctx = try Session().context
            let bundle = try Sources().withPSBC(name, bytes).entry(name).compile()
            #expect(ScriptData.fromVal(ctx, try ctx.evalEntry(bundle)) == expected, "strip = \(strip)")
        }
    }

    @Test func sourceStrippingAndPortableHeader() throws {
        let source = """
            // Comment deliberately excluded from program data.
            function plus(x: number) { return x + 8 }
            export default { value: () => plus(34), text: () => plus.toString() };
            """
        let stripped = try precompileModuleStripped("./init.ts", source)
        let full = try precompileModule("init.ts", source)
        #expect(stripped == (try precompileModuleStripped("init.ts", source)))
        #expect(stripped.count < full.count)
        let format: [UInt8] = [80, 83, 66, 67, 3, 0, 0, 0, 0x9b, 0x69, 0x08, 0x61, 0xe1, 0x67, 0x03, 0xdc]
        for bytes in [stripped, full] {
            #expect(bytes.starts(with: format))
            let script = Script("cache", Sources().withPSBC("init.ts", bytes), options: ScriptOptions().withUI(false))
            #expect(script.error == nil)
            #expect(try script.query("value") == 42)
            let text = try #require(try script.query("text").asStr)
            #expect(text.contains("[native code]") == (bytes == stripped))
            #expect(String(decoding: bytes, as: UTF8.self).contains("return x + 8") == (bytes == full))
        }
    }

    @Test func strippedImportAndSourceFreeDiagnostic() throws {
        let helper = try precompileModuleStripped("./lib\\math.ts", """
            export function sum(a: number, b: number) { return a + b; }
            export function fail() { throw Error("expected"); }
            """)
        let main = try precompileModuleStripped("init.tsx", """
            import {sum, fail} from "./lib/math";
            try { fail() } catch (err) { return {value: sum(19,23), trace: String((err as Error).stack)}; }
            """)
        let sources = Sources().withPSBC("init.tsx", main).withPSBC("lib/math.ts", helper)
        let bundle = try sources.compileLazy()
        let ctx = try Session().context
        let result = ScriptData.fromVal(ctx, try ctx.evalEntry(bundle))
        #expect(result["value"] == 42)
        let trace = try #require(result["trace"].asStr)
        #expect(trace.contains("fail (lib/math.ts:1:1)"))
        #expect(trace.contains("init.tsx:1:1"))
    }

    @Test func classMethodsCapturesIteratorsAndNumericLiterals() throws {
        try compare("""
            let inc = 0, fns = [];
            for (let i = 0; i < 4; i++) fns.push(() => i + inc++);
            const a = fns.map(f => f());
            const {x:first, y=8, ...z} = {x:a[0], b:3};
            let [,v,...r] = a;
            let count = 0;
            for (const [name,k] of Object.entries({a:1,b:3,c:4})) {
                if (name === 'c') break;
                count += k;
            }
            function sum(a,...args) { return [arguments.length, args.reduce((p,c) => p + c, 0)] }
            function* steps() { yield 5; yield* [2,3]; return 7 }
            class A { x = 5; constructor(x) { this.x = x } foo() { return this.x } }
            class B extends A { y = 7; static z = 8; foo() { return super.foo() + this.y + B.z } }
            function bar() { try { throw Error('hey') } catch(e) { return e.message } finally { count++ } }
            return [a, first, y, z, v, r, count, sum(1,2,3), [...steps()], new B(12).foo(), bar(), count,
                    String(98237598237598273598237958n), /a/i.test('A')];
            """, [[0,2,4,6],0,8,["b":3],2,[4,6],4,[3,5],[5,2,3],27,"hey",5,"98237598237598273598237958",true])
    }

    @Test func taggedTemplatesReceiverAndComputedWrites() throws {
        try compare("""
            let effects = 0;
            const name = "value";
            const o = {
                x: 1,
                get [name]() { return this.x },
                set [name](v) { this.x = v },
                sum(...args) { return args.reduce((p,n) => p+n, this.x) },
                tag(str,n) { return this.x + str.raw[0] + n }
            };
            const a = o[(effects++, name)]++;
            o[name] += 3;
            const missing = null;
            const skip = missing?.add(++effects) ?? 0;
            return [a, o?.[name], o.sum?.(...[3,4]), o.tag`天🌳${1}`, o.tag`☃${3}`, effects, skip,
                    `café ${o.x}`, typeof absentName, delete missing?.value];
            """, [1,5,12,"5天🌳1","5☃3",1,0,"café 5","undefined",true], name: "café.js")
    }

    @Test func sparseArraysAndSeparateParameterScope() throws {
        try compare("""
            function defaults(x = 1, original = () => x) {
                var x;
                const before = x;
                x = 2;
                return [before, original(), x];
            }
            const array = [, 4, , ...[5]];
            return [array.length, 0 in array, 2 in array, Object.keys(array), defaults()];
            """, [4, false, false, ["1", "3"], [1, 1, 2]])
    }

    @Test func scopeExitAndAbruptIteration() throws {
        try compare("""
            let events = [];
            function* values() { try { yield 1; yield 2 } finally { events.push("closed") } }
            outer: for (let i = 0; i < 2; i++) {
                for (const v of values()) {
                    try {
                        switch (i) {
                            case 0: continue outer;
                            default: break outer;
                        }
                    } finally { events.push(i + v) }
                }
            }
            try { typeof later; let later } catch (e) { events.push(e.name) }
            try { const a = 1; a = 0 } catch (e) { events.push(e.name) }
            function f(x = 2) { return function() { return () => x++ } }
            const bump = f()();
            return [events, bump(), bump()];
            """, [[1,"closed",2,"closed","ReferenceError","TypeError"],2,3])
    }

    @Test func strippedAsyncIterationAndPromiseJobs() throws {
        let bytes = try precompileModuleStripped("init.js", """
            let answer = 0;
            async function* items() { yield 18; yield* [24] }
            async function run() { for await (const v of items()) answer += await Promise.resolve(v) }
            run();
            return {answer: () => answer};
            """)
        let script = Script("jobs", Sources().withPSBC("init.js", bytes), options: ScriptOptions().withUI(false))
        _ = script.poll(0.125)
        #expect(try script.query("answer") == 42)
    }

    @Test func compilingNeverRunsModuleAndErrorsDoNotPoisonParser() throws {
        _ = try precompileModuleStripped("init.js", "throw new Error('never executed')")
        #expect(throws: ScriptError.self) { try precompileModuleStripped("init.js", "function {") }
        #expect(throws: ScriptError.self) { try precompileModuleStripped("data.json", "{}") }
        #expect(throws: ScriptError.self) {
            try precompileModuleStripped("init.js", String(repeating: " ", count: maxModuleBytes + 1))
        }
        try compare("return 42", 42)
    }
    #endif
}
