// rune-psychoscript/src/require.rs
import CQuickJS

/// A loader has one per-session export cache and a separate, shareable
/// compiled bundle. A bad import cannot poison other sessions or a reload.
final class ModuleLoader {
    let compiled: Compiled
    var builtins: [String: Val]
    private var cache: [String: Result<Val, ScriptError>] = [:]
    private var loading: [String] = []

    init(_ compiled: Compiled, builtins: [String: Val] = [:]) {
        self.compiled = compiled
        self.builtins = builtins
    }

    func makeRequire(_ ctx: HostCtx, from file: String) -> Val {
        ctx.newLocalFn("require") { [self] cx, args in
            guard let spec = cx.asStr(args[0]) else {
                throw ScriptError.typeError("require needs a string module specifier")
            }
            return try resolveAndLoad(cx, from: file, spec: spec)
        }
    }
    func loadEntry(_ ctx: HostCtx) throws -> Val {
        defer { trim() }
        return try ctx.engine.scoped { try loadFile(ctx, compiled.entry) }
    }
    func trim() {
        if loading.isEmpty { loading.removeAll(keepingCapacity: false) }
        if cache.capacity > max(8, cache.count * 2) {
            cache = Dictionary(uniqueKeysWithValues: cache.map { ($0.key, $0.value) })
        }
    }
    var retainedBytes: Int {
        var total = cache.capacity * MemoryLayout<(String, Result<Val, ScriptError>)>.stride
        total += builtins.capacity * MemoryLayout<(String, Val)>.stride
        for (key, result) in cache {
            total += key.utf8.count
            if case .failure(let error) = result { total += error.message.utf8.count }
        }
        for key in builtins.keys { total += key.utf8.count }
        return total
    }

    private func resolveAndLoad(_ ctx: HostCtx, from file: String, spec: String) throws -> Val {
        if let builtin = builtins[spec] { return builtin }
        var components: [Substring]
        let path: Substring
        if spec.hasPrefix("@self/") {
            path = spec.dropFirst(6)
            components = []
        } else if spec.hasPrefix("./") || spec.hasPrefix("../") {
            path = spec[...]
            components = Array(file.split(separator: "/").dropLast())
        } else { throw ScriptError.runtime("module not found: \"\(spec)\"") }
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                guard components.popLast() != nil else { throw escape(spec) }
            } else { components.append(part) }
        }
        guard !components.isEmpty else { throw escape(spec) }
        guard let resolved = findFile(components.joined(separator: "/")) else {
            throw ScriptError.runtime("module not found: \"\(spec)\"")
        }
        return try loadFile(ctx, resolved, fromRequire: true)
    }
    private func escape(_ spec: String) -> ScriptError {
        .runtime("require path escapes script folder: \"\(spec)\"")
    }
    private func findFile(_ base: String) -> String? {
        func exists(_ name: String) -> Bool { compiled.modules[name] != nil || compiled.json[name] != nil }
        if exists(base) { return base }
        if base.hasSuffix(".js") {
            let stem = base.dropLast(3)
            return [".ts", ".tsx", ".jsx"].lazy.map { String(stem) + $0 }.first(where: exists)
        }
        if base.hasSuffix(".jsx") {
            let tsx = String(base.dropLast(4)) + ".tsx"
            return exists(tsx) ? tsx : nil
        }
        guard !isScriptPath(base), !base.hasSuffix(".json") else { return nil }
        let suffixes = [".js", ".ts", ".tsx", ".jsx", "/index.js", "/index.ts", "/index.tsx",
                        "/index.jsx", "/init.js", "/init.ts", "/init.tsx", "/init.jsx", ".json"]
        return suffixes.lazy.map { base + $0 }.first(where: exists)
    }
    private func loadFile(_ ctx: HostCtx, _ path: String, fromRequire: Bool = false) throws -> Val {
        if let cached = cache[path] { return try cached.get() }
        if loading.contains(path) {
            throw ScriptError.runtime("require cycle: " + (loading + [path]).joined(separator: " -> "))
        }
        guard loading.count < 80 else { throw ScriptError.runtime("Maximum require depth exceeded") }
        loading.append(path)
        defer { loading.removeLast() }
        var thrown: Val?
        do {
            let value: Val
            if let text = compiled.json[path] {
                do { value = try ctx.parseJson(text, name: path) }
                catch { throw ScriptError.runtime("\(path): \(error)") }
            } else {
                guard let slot = compiled.modules[path] else { throw missingModule(path) }
                let factory: Val
                do {
                    let bytecode = try slot.getOrCompile()
                    defer { slot.releaseCompiled() }
                    factory = try ctx.evalCompiled(bytecode)
                }
                let exports = ctx.newObject()
                let module = ctx.newObjectWith([("exports", exports)])
                let result = try ctx.engine.call(factory, args: [makeRequire(ctx, from: path), module, exports],
                                                 onThrow: fromRequire ? { thrown = $0 } : nil)
                value = result.isUndefined ? ctx.objGetStr(module, "exports") ?? exports : result
            }
            cache[path] = .success(value)
            return value
        } catch {
            if !ctx.isFatal {
                // Only the diagnostic survives in the failure cache. On the
                // first require, rethrow the original JS value, even undefined.
                var cached = ScriptError.from(error)
                if let thrown, let ref = ctx.ref(thrown), JS_IsError(ref.value),
                   let message = ctx.objGetStr(thrown, "message").flatMap(ctx.asStr) {
                    // Do not put a formatted stack in Error.message on retry.
                    cached = .runtime(String(message.prefix(65_536)))
                }
                cache[path] = .failure(cached)
                if let thrown { throw LocalException(value: ctx.pinVal(thrown)) }
            }
            throw error
        }
    }
}

extension HostCtx {
    public func evalEntry(_ compiled: Compiled, builtins: [String: Val] = [:]) throws -> Val {
        try ModuleLoader(compiled, builtins: builtins).loadEntry(self)
    }
}
