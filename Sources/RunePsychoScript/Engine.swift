import CQuickJS
import Foundation

/// A script session is confined to its calling thread. The allocator and the
/// deadline are independent for every session, including compiler contexts.
final class Engine {
    let state: OpaquePointer
    let ctx: OpaquePointer
    let rt: OpaquePointer
    let timeLimit: Double
    private var depth = 0
    private(set) var failed: ScriptError?

    init(memoryLimit: Int, timeLimit: Double, stackLimit: Int = 384 * 1024) throws {
        guard memoryLimit > 0, let state = rjs_create(memoryLimit, stackLimit) else {
            throw ScriptError.memory
        }
        self.state = state
        self.ctx = rjs_context(state)
        self.rt = rjs_runtime(state)
        self.timeLimit = timeLimit.isFinite ? max(0, timeLimit) : 0.25
    }

    deinit { rjs_destroy(state) }
    var bytes: Int { rjs_bytes(state) }

    /// Nested calls (for example, require from a module) share the outer
    /// watchdog. A script cannot keep resetting its own execution budget.
    func scoped<T>(_ body: () throws -> T) throws -> T {
        if let failed { throw failed }
        guard depth < 96 else { throw ScriptError.runtime("Maximum host call depth exceeded") }
        if depth == 0 { rjs_begin(state, timeLimit) }
        let enteredFromHost = rjs_set_host(state, false)
        depth += 1
        defer {
            if enteredFromHost { rjs_set_host(state, true) }
            depth -= 1
            if depth == 0 { rjs_end(state) }
        }
        do {
            let value = try body()
            if let fatal = checkLimit() { throw fatal }
            return value
        } catch {
            if let fatal = checkLimit() { throw fatal }
            throw error
        }
    }

    func checkLimit() -> ScriptError? {
        if rjs_out_of_memory(state) { failed = .memory }
        else if rjs_timed_out(state) { failed = .timeout }
        return failed
    }

    func check(_ result: JSValue) throws -> Val {
        if JS_IsException(result) { throw exception() }
        return own(result)
    }

    /// Take ownership of a non-exception value returned by the C API.
    func own(_ raw: JSValue) -> Val {
        if JS_IsUndefined(raw) { return .undefined }
        if JS_IsNull(raw) { return .null }
        if JS_IsNumber(raw) { return .num(rjs_as_double(raw)) }
        if JS_IsBool(raw) { return .bool(rjs_as_bool(raw)) }
        var bits: UInt64 = 0
        if JS_IsObject(raw), rjs_token_bits(state, raw, &bits) {
            JS_FreeValue(ctx, raw)
            return Val(.token(bits))
        }
        return Val(.ref(JSReference(raw, engine: self)))
    }

    func borrow(_ raw: JSValue) -> Val { own(JS_DupValue(ctx, raw)) }
    func clearException() {
        if JS_HasException(ctx) { JS_FreeValue(ctx, JS_GetException(ctx)) }
    }

    func text(_ value: JSValue) -> String? {
        var length = 0
        guard let bytes = JS_ToCStringLen(ctx, &length, value) else {
            clearException()
            return nil
        }
        defer { JS_FreeCString(ctx, bytes) }
        return Self.decodeString(UnsafeRawBufferPointer(start: bytes, count: length))
    }

    // QuickJS writes lone UTF-16 surrogates as WTF-8. Each represents a
    // single replacement character when crossing the Swift string boundary.
    static func decodeString(_ bytes: UnsafeRawBufferPointer) -> String {
        if let valid = String(validating: bytes, as: UTF8.self) { return valid }
        var repaired = Array(bytes)
        var i = 0
        while i + 2 < repaired.count {
            if repaired[i] == 0xed, repaired[i + 1] >= 0xa0, repaired[i + 1] <= 0xbf,
               repaired[i + 2] & 0xc0 == 0x80 {
                repaired[i] = 0xef
                repaired[i + 1] = 0xbf
                repaired[i + 2] = 0xbd
                i += 3
            } else {
                i += 1
            }
        }
        return String(decoding: repaired, as: UTF8.self)
    }

    func exception(kind: ErrorKind = .runtime) -> ScriptError {
        let thrown = JS_GetException(ctx)
        defer { JS_FreeValue(ctx, thrown) }
        if let fatal = checkLimit() { return fatal }
        return describe(thrown, kind: kind)
    }

    /// Format inside the same deadline. A thrown object may have a custom
    /// toString or stack getter that itself throws or loops.
    func describe(_ thrown: JSValue, kind: ErrorKind = .runtime) -> ScriptError {
        var message = text(thrown) ?? "JavaScript exception"
        if JS_IsError(thrown) {
            let stack = JS_GetPropertyStr(ctx, thrown, "stack")
            defer { JS_FreeValue(ctx, stack) }
            if JS_IsException(stack) { clearException() }
            else if JS_IsString(stack), let trace = text(stack), !trace.isEmpty {
                message = trace.hasPrefix(message) ? trace : message + "\n" + trace
            }
        }
        if let fatal = checkLimit() { return fatal }
        return ScriptError(kind, String(message.prefix(65_536)))
    }

    func jsError(_ error: any Error) -> JSValue {
        let message = ScriptError.from(error).message
        let isType = message.hasPrefix("TypeError: ")
        return rjs_new_error(ctx, isType ? String(message.dropFirst(11)) : message, isType)
    }

    func eval(_ source: String, _ name: String, compileOnly: Bool = false) throws -> Val {
        try scoped {
            let result = source.withCString { rjs_eval(ctx, $0, source.utf8.count, name, compileOnly) }
            if JS_IsException(result) { throw exception(kind: compileOnly ? .syntax : .runtime) }
            if compileOnly {
                JS_FreeValue(ctx, result)
                return .undefined
            }
            return own(result)
        }
    }

    func call(_ function: Val, this: Val = .undefined, args: [Val],
              onThrow: ((Val) -> Void)? = nil) throws -> Val {
        guard let ref = function.reference, ref.engine === self, JS_IsFunction(ctx, ref.value) else {
            throw ScriptError.typeError("expected a callable from this VM")
        }
        guard args.count <= 65_536 else { throw ScriptError.runtime("Too many arguments") }
        return try scoped {
            let receiver = this.copyJS(self)
            var values = args.map { $0.copyJS(self) }
            defer {
                JS_FreeValue(ctx, receiver)
                for value in values { JS_FreeValue(ctx, value) }
            }
            guard !JS_IsException(receiver), !values.contains(where: JS_IsException) else { throw exception() }
            return try values.withUnsafeMutableBufferPointer { argv in
                let result = JS_Call(ctx, ref.value, receiver, Int32(argv.count), argv.baseAddress)
                if JS_IsException(result), let onThrow {
                    let thrown = JS_GetException(ctx)
                    defer { JS_FreeValue(ctx, thrown) }
                    if let fatal = checkLimit() { throw fatal }
                    onThrow(borrow(thrown))
                    throw describe(thrown)
                }
                return try check(result)
            }
        }
    }

    @discardableResult
    func runJobs(maxJobs: Int = 65_536) throws -> Int {
        try scoped {
            var count = 0
            while JS_IsJobPending(rt) {
                guard count < maxJobs else { throw ScriptError.timeout }
                guard checkLimit() == nil else { throw failed ?? .timeout }
                var jobContext: OpaquePointer?
                let ret = JS_ExecutePendingJob(rt, &jobContext)
                if ret < 0 { throw exception() }
                if ret == 0 { break }
                count += 1
            }
            return count
        }
    }
}
