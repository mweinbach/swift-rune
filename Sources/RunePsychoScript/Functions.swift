// rune-psychoscript/src/bridge/ctx.rs
import CQuickJS

/// Transient root for an exception returning through a nested host call.
struct LocalException: Error {
    let value: ValHandle
}

/// The native function does not keep the session alive. Its finalizer queues
/// removal so that Swift captures are released outside QuickJS garbage collection.
private final class NativeFunction {
    weak let host: HostCtx?
    let id: UInt64

    init(_ host: HostCtx, id: UInt64) { self.host = host; self.id = id }

    static func finish(_ opaque: UnsafeMutableRawPointer?) {
        guard let opaque else { return }
        let token = Unmanaged<NativeFunction>.fromOpaque(opaque).takeRetainedValue()
        token.host?.releasedFunctions.append(token.id)
    }

    static func call(_ context: OpaquePointer?, _ receiver: JSValue, _ argc: Int32,
                     _ args: UnsafeMutablePointer<JSValue>?, _ magic: Int32,
                     _ opaque: UnsafeMutableRawPointer?) -> JSValue {
        guard let opaque else { return rjs_invalid_call(context) }
        let token = Unmanaged<NativeFunction>.fromOpaque(opaque).takeUnretainedValue()
        guard let host = token.host, host.js == context, let callback = host.functions[token.id],
              argc >= 0, argc <= 65_536, argc == 0 || args != nil else {
            return rjs_invalid_call(context)
        }
        let engine = host.engine
        do {
            let returned = try engine.scoped {
                let previous = rjs_set_host(engine.state, true)
                defer { rjs_set_host(engine.state, previous) }
                let values = UnsafeBufferPointer(start: args, count: Int(argc)).map(engine.borrow)
                return try callback(host, DirectArgs(this: engine.borrow(receiver), values: values))
            }
            return returned.copyJS(engine)
        } catch let exception as LocalException {
            let value = host.getVal(exception.value).copyJS(engine)
            host.unpinVal(exception.value)
            return JS_IsException(value) ? value : JS_Throw(context, value)
        } catch {
            let thrown = engine.jsError(error)
            if JS_IsException(thrown) { return thrown }
            return JS_Throw(context, thrown)
        }
    }
}

extension HostCtx {
    func cleanReleasedFunctions() {
        let released = releasedFunctions
        releasedFunctions.removeAll(keepingCapacity: true)
        for id in released { functions[id] = nil }
    }

    public func newLocalFn(_ name: String, _ function: @escaping LocalFunction) -> Val {
        cleanReleasedFunctions()
        guard functions.count < 65_536 else { return .undefined }
        let id = nextFunction
        nextFunction &+= 1
        let opaque = Unmanaged.passRetained(NativeFunction(self, id: id)).toOpaque()
        // Associate the closure before defining the name. On allocation
        // failure before attachment QuickJS has no finalizer to call.
        let value = JS_NewCClosure(js, { NativeFunction.call($0, $1, $2, $3, $4, $5) },
                                   nil, { NativeFunction.finish($0) }, 0, 0, opaque)
        if JS_IsException(value) {
            Unmanaged<NativeFunction>.fromOpaque(opaque).release()
            engine.clearException()
            return .undefined
        }
        functions[id] = function
        let result = engine.own(value)
        if !name.isEmpty {
            let label = newStr(name).copyJS(engine)
            if JS_DefinePropertyValueStr(js, value, "name", label, Int32(JS_PROP_CONFIGURABLE)) < 0 {
                engine.clearException()
            }
        }
        return result
    }

    public func newOnceLocalFn(_ name: String, _ function: @escaping LocalFunction) -> Val {
        var one: LocalFunction? = function
        return newLocalFn(name) { ctx, args in
            guard let fn = one else { return .undefined }
            one = nil
            return try fn(ctx, args)
        }
    }
    public func callFnVal(_ function: Val, this: Val = .undefined, args: [Val] = []) throws -> Val {
        try engine.call(function, this: this, args: args)
    }
    #if !RunePsychoScriptRuntimeOnly
    public func evalModule(_ source: String, name: String = "<module>") throws -> Val {
        try engine.eval("(function(){\(source)\n})()", name)
    }
    #endif
}
