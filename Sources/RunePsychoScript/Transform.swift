// rune-psychoscript/src/transform/{mod,jsx,text}.rs
import CQuickJS
import Foundation

#if RunePsychoScriptRuntimeOnly
func transform(_ path: String, _ input: String) throws -> String {
    throw ScriptError.syntax("\(path): runtime JS compilation is disabled. Attach precompiled .psbc bytecode via Sources.withPSBC")
}
#else
/// The compiler never sees application globals or host callbacks. It parses
/// source in an independent context, then returns only the transformed text.
private final class SourceTransformer {
    let engine: Engine
    let function: Val
    private var writer: Val?

    init() throws {
        #if DEBUG
        // Unoptimized JS_CallInternal uses several KB per parser call.
        // The debug compiler runs on an 8 MiB stack, including on WASI.
        let engine = try Engine(memoryLimit: 128 << 20, timeLimit: 5, stackLimit: 4 << 20)
        #else
        let engine = try Engine(memoryLimit: 128 << 20, timeLimit: 5)
        #endif
        self.engine = engine
        _ = try engine.eval("var exports = {};", "<compiler>")
        _ = try engine.eval(String(cString: rjs_parser()), "<parser>")
        function = try engine.eval(String(cString: rjs_transform()), "<transform>")
    }
    private func string(_ value: String) throws -> Val {
        try value.withCString { try engine.check(JS_NewStringLen(engine.ctx, $0, value.utf8.count)) }
    }

    func transform(_ path: String, _ input: String) throws -> String {
        let result = try engine.call(function, args: [string(path), string(input)])
        defer { withExtendedLifetime(result) {} }
        guard let ref = result.reference, JS_IsString(ref.value),
              let text = engine.text(ref.value) else { throw ScriptError.memory }
        return text
    }

    func encode(_ path: String, _ source: String, strip: Bool) throws -> [UInt8] {
        let compiler: Val
        if let writer {
            compiler = writer
        } else {
            let make = try engine.eval(String(cString: rjs_psbc_compiler()), "<psbc>")
            compiler = try engine.call(make, args: [string(PSCompilerSchema.json())])
            writer = compiler
        }
        let result = try engine.call(compiler, args: [string(path), string(source), .bool(strip)])
        defer { withExtendedLifetime(result) {} }
        var length = 0
        guard let ref = result.reference, JS_IsArrayBuffer(ref.value),
              let data = JS_GetArrayBuffer(engine.ctx, &length, ref.value) else {
            throw ScriptError.memory
        }
        return Array(UnsafeBufferPointer(start: data, count: length))
    }
}

/// Compilation may run on background threads. Give each worker an exclusive
/// parser, keeping a bounded number warm between incremental builds.
private final class TransformerPool: @unchecked Sendable {
    static let shared = TransformerPool()
    private let lock = NSLock()
    private var idle: [SourceTransformer] = []

    func withCompiler<T: Sendable>(
        _ path: String, _ body: @escaping @Sendable (SourceTransformer) throws -> T
    ) throws -> T {
        #if DEBUG && !os(WASI)
        // The isolated parser can outgrow a cooperative thread's stack even
        // for a short TypeScript module. Only transfer the input and result.
        let reply = CompilerReply<T>()
        let worker = Thread { reply.finish(Result { try self.run(path, body) }) }
        worker.name = "Rune script compiler"
        worker.stackSize = 8 << 20
        worker.start()
        return try reply.wait()
        #else
        return try run(path, body)
        #endif
    }

    private func run<T>(_ path: String, _ body: (SourceTransformer) throws -> T) throws -> T {
        let compiler = try lock.withLock { idle.popLast() } ?? SourceTransformer()
        defer {
            if compiler.engine.checkLimit() == nil {
                JS_RunGC(compiler.engine.rt)
                if compiler.engine.bytes < 8 << 20 {
                    lock.withLock { if idle.count < 2 { idle.append(compiler) } }
                }
            }
        }
        do {
            return try body(compiler)
        } catch {
            let diagnostic = ScriptError.from(error)
            if diagnostic.kind == .memory || diagnostic.kind == .timeout { throw diagnostic }
            var message = diagnostic.summary
            if message.hasPrefix("SyntaxError: ") { message.removeFirst("SyntaxError: ".count) }
            if !message.hasPrefix(path + ":") { message = path + ": " + message }
            throw ScriptError.syntax(message)
        }
    }
}

#if DEBUG && !os(WASI)
private final class CompilerReply<Value: Sendable>: @unchecked Sendable {
    private let condition = NSCondition()
    private var result: Result<Value, Error>?

    func finish(_ value: Result<Value, Error>) {
        condition.lock()
        result = value
        condition.signal()
        condition.unlock()
    }

    func wait() throws -> Value {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let result { return try result.get() }
            condition.wait()
        }
    }
}
#endif

func compilePayload(_ path: String, _ source: String, strip: Bool) throws -> [UInt8] {
    try TransformerPool.shared.withCompiler(path) { try $0.encode(path, source, strip: strip) }
}

func transform(_ path: String, _ input: String) throws -> String {
    if path.hasSuffix(".js") {
        // Most CommonJS sources never need a parser. "exports" and member
        // accesses like "module.exports" also stay on the direct path.
        if !input.contains("import") && !input.contains("export") { return input }
        if let check = try? Engine(memoryLimit: 64 << 20, timeLimit: 2),
           (try? check.eval("(function(require,module,exports){" + input + "\n})", path, compileOnly: true)) != nil {
            return input
        }
    }
    return try TransformerPool.shared.withCompiler(path) { try $0.transform(path, input) }
}
#endif
