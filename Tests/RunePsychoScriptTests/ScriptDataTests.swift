#if !RunePsychoScriptRuntimeOnly
import Foundation
import Testing
@testable import RunePsychoScript

@Suite("PsychoScript values")
struct ScriptDataTests {
    @Test func recordAndTypedArrays() throws {
        let cx = try Session().context
        let value = Record.build(cx, 5) { record in
            record.str("id", "🌈").optStr("absent", nil).bool("enabled", true).int("n", 4)
                .bytes("blob", [0, 1, 255]).record("meta") { $0.num("ratio", 0.5) }
                .array("items", 2) { ctx, a in
                    ctx.arrayPush(a, .null)
                    ctx.arrayPush(a, .num(7))
                }.data("payload", ["__proto__": ["nested": true]])
        }
        let expected: ScriptData = [
            "id": "🌈", "enabled": true, "n": 4, "blob": .bytes([0, 1, 255]),
            "meta": ["ratio": 0.5], "items": [.nil, 7], "payload": ["__proto__": ["nested": true]]
        ]
        #expect(ScriptData.fromVal(cx, value) == expected)
        #expect(ScriptData.fromVal(cx, expected.toVal(cx)) == expected)
        #expect(expected.binaryPayload == 3)
        #expect(ScriptData.list([.bytes([])]).binaryPayload == 0)
        #expect(ScriptData.fromVal(cx, .token(1)) == .nil)
        cx.setGlobal("testData", value)
        let result = try cx.evalModule("return Object.getPrototypeOf(testData.payload) === Object.prototype")
        #expect(result.asBool == true)
        let data = try ScriptData.fromJSON(expected.toJSON())
        #expect(data["blob"] == [0, 1, 255])
        #expect(data["n"].asI64 == 4)
        #expect(data["n"].asF64 == 4)
        #expect(data["missing"] == .nil)
        struct Row: Decodable { let id: String; let enabled: Bool }
        #expect(try data.decode(Row.self).id == "🌈")
    }

    @Test func cyclicObjectsSparseArraysAndFunctions() throws {
        let ctx = try Session().context
        let source = """
        const a = { x: 3, f() {}, y: undefined, list: [null,,3, undefined, () => 0] };
        a.self = a;
        return a;
        """
        let value = try ctx.evalModule(source)
        #expect(ScriptData.fromVal(ctx, value) == [
            "x": 3, "self": .nil, "list": [.nil, .nil, 3, .nil, .nil]
        ])
        let scalar = ctx.pinVal(.num(77))
        #expect(ctx.getVal(scalar).asI64 == 77)
        ctx.unpinVal(scalar)
        #expect(ctx.getVal(scalar).isUndefined)
    }

    @Test func repeatedGraphsAndBuffersHaveJointBudgets() throws {
        let ctx = try Session().context
        for expression in ["[t,t]", "{a:t, b:t}"] {
            let value = try ctx.evalModule("let t=1; for(let i=0;i<60;i++)t=\(expression); return t;")
            var remaining = 8192
            let result = ScriptData.fromValBudget(ctx, value, &remaining)
            #expect(remaining == 0)
            #expect(result.binaryPayload == nil)
        }
        var budget = ScriptData.Budget(bytes: 9)
        let bytes = try ctx.evalModule("const b=new Uint8Array([1,2,3]); return [b,b,b,b,b]")
        let copy = ScriptData.read(ctx, bytes, &budget)
        #expect(copy.binaryPayload == 9)
        #expect(budget.remaining == 0)
    }
}
#endif
