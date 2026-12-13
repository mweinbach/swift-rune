#if !RunePsychoScriptRuntimeOnly
import Testing
@testable import RunePsychoScript

@Suite("PsychoScript source transformation")
struct TransformTests {
    private func evaluate(_ source: String, as path: String = "init.ts") throws -> ScriptData {
        let lowered = try transform(path, source)
        #expect(lowered.filter { $0 == "\n" }.count == source.filter { $0 == "\n" }.count)
        let ctx = try Session().context
        let result = try ctx.evalModule("const exports = {}, module = {exports}; " + lowered +
            "\nreturn module.exports.probe();", name: path)
        return ScriptData.fromVal(ctx, result)
    }

    @Test func stripTypesAndRetainLines() throws {
        let source = """
        import type { Unused } from "./types";
        interface User {
          id: number;
          name: string;
        }
        type Role = "admin" | "guest";
        declare const ambientValue: number;
        abstract class Base<T> {
          abstract tag(): string;
          public readonly prefix: string = "u:";
          protected wrap<U>(v: U): U { return v; }
        }
        class Account extends Base<User> implements User {
          public id: number;
          public name!: string;
          override tag(): string { return this.prefix + this.name; }
          constructor(id: number, name?: string) {
            super();
            this.id = id;
            this.name = (name ?? "anon") as string;
          }
        }
        const config = { role: "admin" } satisfies { role: Role };
        const acc = new Account(7, "Ada");
        const forced = acc.name!;
        const identity = <T,>(x: T): T => x;
        const result = identity<string>(acc.tag()) + ":" + config.role + ":" + forced;
        export function probe(): string { return result; }
        """
        #expect(try evaluate(source) == "u:Ada:admin:Ada")
    }

    @Test func diagnosticsForRuntimeTypes() throws {
        for (src, needle) in [
            ("enum X { Red, Blue }", "enum"), ("namespace X { export const x=1 }", "namespace"),
            ("module Y { export const y=2 }", "namespace"), ("const x=<number>1;", "as T"),
            ("class Box { constructor(readonly x:number) {} }", "parameter properties")
        ] {
            do {
                _ = try transform("bad.ts", "\n" + src)
                Issue.record("accepted \(src)")
            } catch let error as ScriptError {
                #expect(error.kind == .syntax)
                #expect(error.message.hasPrefix("bad.ts:2:"))
                #expect(error.message.contains("erasable TypeScript") && error.message.contains(needle))
            }
        }
    }

    @Test func preserveStatementBoundariesAfterRemovingTypes() throws {
        let source = """
        let log = '';
        function hit(s: string) { log += s; }
        let a = 1
        type X = string
        (hit)('A')
        const b: unknown = 2
        const c = b as number
        (hit)('B')
        export function probe() { return log + a + c; }
        """
        #expect(try evaluate(source) == "AB12")
    }

    @Test func jsxAndTsxNestedExpressions() throws {
        let source = """
        const __rune_frag = "fragment";
        const __rune_jsx = (tag, props, ...children) => [tag, props, ...children];
        const Panel = "Panel";
        const extras = { padding: 2 };
        export function probe() {
          return<>
            <Panel {...(null,extras)} selected data-id="a&amp;b">
              <text>Hi &middot;
                there</text>
              <row>{[1,2].map((x:number) => <text>{x as number}</text>)}</row>
            </Panel>
          </>;
        }
        """
        let result = try evaluate(source, as: "init.tsx")
        #expect(result == ["fragment", .nil, ["Panel", ["padding": 2, "selected": true, "data-id": "a&b"],
            ["text", .nil, "Hi · there"], ["row", .nil, [["text", .nil, 1], ["text", .nil, 2]]]]])
    }

    @Test func preserveCommonJSAndKeywordsInStrings() throws {
        for source in [
            "module.exports = { x: true };", "const obj = {import: 2}; obj.export = 3;",
            "const text = 'export default 1';", "const re = /export default 1/g;",
            "/* export default function f() {} */ const a = 1;"
        ] { #expect(try transform("init.js", source) == source) }
        let code = try transform("init.js", "export const a = 2;")
        #expect(code.contains("use strict") && code.contains("__esModule"))
    }
}
#endif
