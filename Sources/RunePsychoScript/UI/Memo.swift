// rune-psychoscript/src/ui/view.rs
import Rune

extension UIFrame {
    private func cached(_ id: String, _ version: UInt64,
                        _ what: String, _ build: () throws -> Val) throws -> Val {
        var failure: ScriptError?
        let result: El<State> = Rune.memoWithHash(id, scriptMix(version, env.salt)) {
            do { return try (root(build(), what) ?? el()).key(id) }
            catch { failure = .from(error); return el() }
        }
        if let failure {
            memoFailed = true
            throw failure
        }
        return try put(result)
    }

    func memo(_ args: DirectArgs) throws -> Val {
        guard let key = ctx.stringOrNumber(args[0]) else {
            throw JsError.runtime("view.Memo key must be a string or number, got \(ctx.valueName(args[0]))")
        }
        let version = try VersionHasher.hash(ctx, args[1])
        guard ctx.isFn(args[2]) else { throw JsError.runtime("view.Memo needs a build function") }
        return try cached(tagged(env.prefix + key, env.tag), version, "view.Memo build") {
            try ctx.callFnVal(args[2])
        }
    }
    func each(_ args: DirectArgs) throws -> Val {
        let items = args[0], keyBy = args[1], versionBy = args[2], build = args[3]
        func valid(_ v: Val) -> Bool { v.isStr || ctx.isFn(v) }
        guard let count = ctx.arrayLen(items), valid(keyBy), valid(versionBy), ctx.isFn(build) else {
            throw JsError.runtime("ui.each needs items (array), a key and a version (field names or functions) and a build function")
        }
        let prefix = "\(env.prefix)\(env.surface):each:\(eachSeq):"
        eachSeq &+= 1
        guard count <= 100_000 else { throw JsError.runtime("ui.each: too many items (\(count); max 100000)") }
        let keyField = ctx.asStr(keyBy), versionField = ctx.asStr(versionBy)
        let out = ctx.newArray(count)
        var budget = VersionHasher.listLimit
        for i in 0..<count {
            let item = try ctx.tryArrayGet(items, i)
            let index = Val.num(Double(i))
            func pick(_ field: String?, _ fn: Val) throws -> Val {
                if let field {
                    guard ctx.isObject(item) else {
                        throw JsError.runtime("ui.each: item \(i) is a \(ctx.typeName(item)), not an object with fields")
                    }
                    return ctx.objGetStr(item, field) ?? .undefined
                }
                return try ctx.callFnVal(fn, args: [item, index])
            }
            let key = try pick(keyField, keyBy)
            guard let suffix = ctx.stringOrNumber(key) else {
                throw JsError.runtime("ui.each: item \(i)'s key must be a string or a number, got \(ctx.valueName(key))")
            }
            let value = try pick(versionField, versionBy)
            let version: UInt64
            do { version = try VersionHasher.hash(ctx, value, budget: &budget) }
            catch { throw JsError.runtime("ui.each: item \(i): \(error)") }
            let node = try cached(tagged(prefix + suffix, env.tag), version, "ui.each build") {
                try ctx.callFnVal(build, args: [item, index])
            }
            ctx.arraySet(out, i, node)
        }
        return out
    }
}
