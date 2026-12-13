#if !RunePsychoScriptRuntimeOnly
import Foundation
import Testing
@testable import RunePsychoScript

@Suite("Script folders and precompiled modules")
struct SourcesTests {
    @Test func normalizeAndChooseEntries() throws {
        var sources = Sources().with("././first.js", "return 41;").with("/dir\\index.js", "return 42;")
        #expect(sources.paths == ["dir/index.js", "first.js"])
        #expect(throws: ScriptError.self) { try sources.compile() }
        sources.insert("init.jsx", "return 3")
        sources.insert("init.tsx", "return 2")
        sources.insert("init.ts", "return 1")
        #expect(sources.entryPath == "init.ts")
        #expect(sources.entry("./first.js").entryPath == "first.js")
        let result = try Session().context.evalEntry(sources.compile().withEntry("./dir/index.js"))
        #expect(result.asI64 == 42)
        #expect(throws: ScriptError.self) { try Sources.single(String(repeating: " ", count: 2_097_153)).compile() }
    }

    @Test func namedBindingsAndReexports() throws {
        let sources = Sources()
            .with("math.ts", """
                export const factor: number = 10;
                export function add(a: number, b: number): number { return a + b; }
                export class Counter {
                    public n: number = 0;
                    inc(by: number): number { this.n += by; return this.n; }
                }
                const secret = 42;
                export { secret as answer };
                export default function multiply(a: number, b: number): number { return a * b; }
                """)
            .with("barrel/index.ts", """
                export { add, answer as theAnswer } from "../math";
                export * from "../math";
                export * as mathNs from "../math";
                """)
            .with("destr.ts", "export const { alpha, beta: renamed } = {alpha:3,beta:4}; export const [first, second] = [5, 6];")
            .with("flag.ts", "export const state: { ran: boolean } = { ran: false };")
            .with("side.ts", "import { state } from './flag'; state.ran = true;")
            .with("init.ts", """
                import "./side";
                import { state } from "./flag";
                import mul, { add, Counter } from './math.js';
                import { theAnswer, mathNs, factor } from '@self/barrel';
                import { alpha, renamed, first, second } from "./destr";
                return [mul(2, 3), add(3, 4), new Counter().inc(5), theAnswer, mathNs.answer, factor,
                        alpha, renamed, first, second, state.ran];
                """)
        for bundle in try [sources.compile(), sources.compileParallel(), sources.compileLazy()] {
            let ctx = try Session(limits: .init(timeLimit: 4)).context
            let data = ScriptData.fromVal(ctx, try ctx.evalEntry(bundle))
            #expect(data == [6, 7, 5, 42, 42, 10, 3, 4, 5, 6, true])
            #expect(bundle.compiledModuleCount == 6)
        }
    }

    @Test func cyclesEscapesAndBuiltinConfinement() throws {
        let sources = Sources.single("""
            const result = [];
            for (const name of ["./nested/cycle", "@self/../escape", "fs", "./bad", "./bad", 4]) {
              try { require(name); } catch (e) { result.push(e.message); }
            }
            return result.concat(globalThis.times, require('@plugin/value'), require('./config').result);
            """)
            .with("nested/cycle.js", "return require('../init');")
            .with("bad.js", "globalThis.times = (globalThis.times || 0) + 1; throw Error('broken');")
            .with("config.json", #"{"result": "ok"}"#)
        let ctx = try Session().context
        let output = try ctx.evalEntry(sources.compile(), builtins: ["@plugin/value": .bool(true)])
        let data = ScriptData.fromVal(ctx, output)
        guard case let .list(list) = data, list.count == 9 else { Issue.record("missing result"); return }
        #expect(list[0].asStr?.contains("require cycle: init.js -> nested/cycle.js -> init.js") == true)
        #expect(list[1].asStr?.contains("escapes script folder") == true)
        #expect(list[2].asStr?.contains("module not found") == true)
        #expect(list[3] == list[4])
        #expect(list[5].asStr?.contains("string module specifier") == true)
        #expect(Array(list[6...]) == [1, true, "ok"])
    }

    @Test func eagerCompilationReusesUnchangedSlotsAndReportsErrorsInPathOrder() throws {
        var sources = Sources.single("""
            const a = require("./m01"), b = require("./m06"), data = require("./data.json");
            module.exports = {sum: () => a.val + b.val + data.base};
            """).with("data.json", #"{"base":100}"#)
        for i in 1...12 {
            let suffix = i < 10 ? "0\(i)" : "\(i)"
            sources = sources.with("m\(suffix).js", "module.exports = {val: \(10 * i)};")
        }
        let compiled = try sources.compileParallel()
        #expect(compiled.compiledModuleCount == 13)
        let first = Script.withCompiled("first", sources, compiled)
        #expect(try first.query("sum") == 170)
        let updated = sources.with("m06.js", "module.exports = {val: 600};")
        let revised = try updated.compileParallelFrom(compiled)
        #expect(revised.modules["m01.js"] === compiled.modules["m01.js"])
        #expect(revised.modules["m06.js"] !== compiled.modules["m06.js"])
        #expect(try Script.withCompiled("revised", updated, revised).query("sum") == 710)
        #expect(try first.query("sum") == 170)

        let bad = sources.with("b_bad.js", "const b = ;").with("a_bad.js", "const a = ;")
        for run in 0..<4 {
            do {
                _ = try run == 0 ? bad.compile() : bad.compileParallel()
                Issue.record("Expected invalid syntax")
            } catch let error as ScriptError {
                #expect(error.kind == .syntax)
                #expect(error.message.hasPrefix("a_bad.js:"))
            }
        }
    }

    @Test func lazyEntriesShareCodeAndTrackCompilationAcrossLiveScripts() throws {
        let src = Sources.single("""
            const common = require("./shared"), ui = require("./ui-only");
            module.exports = {read: () => common + ui};
            """).with("app.js", "const x = require('./shared'); module.exports = {read: () => x};")
            .with("shared.js", "module.exports = 30;")
            .with("ui-only.js", "module.exports = 12;")
            .with("unused.js", "const bad = ;")
        let shared = try src.entry("app.js").compileLazy()
        #expect(shared.compiledModuleCount == 1)
        let app = Script.withCompiled("app", src, shared)
        #expect(app.sources.entryPath == "app.js")
        #expect(try app.query("read") == 30)
        #expect(shared.compiledModuleCount == 2)
        let windowCode = try shared.withEntry("init.js")
        #expect(shared.compiledModuleCount == 3)
        let window = Script.withCompiled("window", src, windowCode)
        #expect(try window.query("read") == 42)
        #expect(shared.compiledModuleCount == 4)
        #expect(throws: ScriptError.self) { try shared.withEntry("unused.js") }
        #expect(try app.query("read") == 30)
    }

    @Test func lazyCacheIncrementalCompilationAndSessionIsolation() throws {
        let sources = Sources.single("return require('./a')").with("a.js", "module.exports = {v:1}")
            .with("unused.ts", "const bad: = {}")
        let lazy = try sources.compileLazy()
        #expect(lazy.compiledModuleCount == 1)
        #expect(throws: ScriptError.self) { try sources.compileParallelFrom(lazy) }
        let first = try Session().context, second = try Session().context
        let object = try first.evalEntry(lazy)
        first.objSetStr(object, "v", .num(7))
        #expect(ScriptData.fromVal(second, try second.evalEntry(lazy))["v"] == 1)
        #expect(lazy.compiledModuleCount == 2)
        let revised = try sources.with("unused.ts", "return 3").compileFrom(lazy)
        #expect(revised.modules["a.js"] === lazy.modules["a.js"])
        #expect(revised.modules["unused.ts"] !== lazy.modules["unused.ts"])
        #expect(try second.evalEntry(revised.withEntry("unused.ts")).asI64 == 3)
    }

    @Test func serializedModulesValidatePathsChecksumsAndFallbacks() throws {
        let source = "export function sum(a:number,b:number) { return a+b }"
        let math = try precompileModule("./lib\\math.ts", source)
        let initCode = "import {sum} from './lib/math'; return sum(20,22);"
        let entry = try precompileModule("init.ts", initCode)
        let bundle = Sources().withPSBC("lib/math.ts", math).withPSBC("init.ts", entry)
        let compiled = try bundle.compile()
        #expect(compiled.cachedModuleCount == 2 && !compiled.hasSource("init.ts"))
        #expect(try Session().context.evalEntry(compiled).asI64 == 42)
        #expect(compiled.compiledModuleCount == 2 && compiled.cachedModuleCount == 0)
        #expect(try Session().context.evalEntry(compiled).asI64 == 42)
        #expect(throws: ScriptError.self) { try precompileModule("data.json", "{}") }
        #expect(throws: ScriptError.self) { try Sources().withPSBC("init.js", entry).compile() }
        for offset in [0, 4, 8, 16, 24, entry.count - 1] {
            var bad = entry
            bad[offset] ^= 1
            #expect(throws: ScriptError.self) { try Sources().withPSBC("init.ts", bad).compile() }
            let recovered = try Sources().with("init.ts", "return 42").withPSBC("init.ts", bad).compile()
            #expect(try Session().context.evalEntry(recovered).asI64 == 42)
        }
        #expect(bundle.with("init.ts", "return 0;").psbc("init.ts") == nil)
    }

    @Test func stackTracesMatchSourceAndSerializedModules() throws {
        let helper = """
            interface Options {
                value: string
            }
            export function helper() {
                throw new Error("bad");
            }
            """
        let main = """
            import {helper} from './helper';
            try {
                helper();
            } catch (err) { return err.stack }
            """
        let sources = Sources().with("helper.ts", helper).with("init.tsx", main)
        let cached = try sources.withPSBC("helper.ts", precompileModule("helper.ts", helper))
            .withPSBC("init.tsx", precompileModule("init.tsx", main))
        let ctx = try Session().context
        let trace = try #require(ctx.asStr(ctx.evalEntry(sources.compile())))
        #expect(try ctx.asStr(ctx.evalEntry(cached.compile())) == trace)
        #expect(trace.contains("helper.ts:5:") && trace.contains("init.tsx:3:"))
    }

    #if !os(WASI)
    @Test func fromDirectoryFiltersTypesAndHandlesSymlinkCycles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sub = root.appendingPathComponent("sub")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for file in ["sub/index.ts", "init.ts", "types.d.ts", "sub/item.json", "file.txt"] {
            try "".write(to: root.appendingPathComponent(file), atomically: false, encoding: .utf8)
        }
        #if !os(Windows)
        try fm.createSymbolicLink(at: sub.appendingPathComponent("loop"), withDestinationURL: root)
        #endif
        let bundle = try Sources.fromDir(root)
        #expect(bundle.paths == ["init.ts", "sub/index.ts", "sub/item.json"])
    }
    #endif
}
#endif
