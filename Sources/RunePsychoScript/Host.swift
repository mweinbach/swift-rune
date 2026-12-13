// rune-psychoscript/src/vm.rs
import CQuickJS

private enum Prelude {
    static let shared = CompiledModule(builtInPrelude: ())
}

public func bootImageRetainedBytes() -> Int {
    Prelude.shared.retainedBytes
}
public func bootImageRetainedBytesDedup(_ seen: inout Set<ObjectIdentifier>) -> Int {
    seen.insert(ObjectIdentifier(Prelude.self)).inserted ? bootImageRetainedBytes() : 0
}

/// A script's explicit host capabilities, installed before its first module runs.
public final class Host {
    public let ctx: HostCtx
    public let scriptSignal: Val
    public let disposeSignal: Val
    private let makeSignal: Val
    fileprivate var signals: [String: Val] = [:]
    fileprivate var modules: [String: Val] = [:]
    fileprivate var touchedUI = false

    fileprivate init(_ ctx: HostCtx, _ prelude: Val) throws {
        self.ctx = ctx
        makeSignal = try ctx.required(prelude, "signal")
        scriptSignal = try ctx.required(prelude, "scriptSignal")
        disposeSignal = try ctx.required(prelude, "disposeSignal")
        modules["@rune/signal"] = ctx.newObjectWith([("new", scriptSignal)])
    }
    public func registerModule(_ name: String, _ value: Val) {
        if name == "@rune/ui" { touchedUI = true }
        modules[name] = value.belongs(to: ctx.engine) ? value : .undefined
    }
    public func getModule(_ name: String) -> Val? {
        if name == "@rune/ui" { touchedUI = true }
        return modules[name]
    }
    public func global(_ name: String, _ value: Val) { ctx.setGlobal(name, value) }

    public func signal(_ name: String) throws -> Val {
        let pair = try ctx.callFnVal(makeSignal)
        let signal = try ctx.required(pair, "signal")
        let fire = try ctx.required(pair, "fire")
        guard ctx.isFn(fire) else { throw JsError.runtime("prelude signal fire not callable") }
        signals[name] = fire
        return signal
    }
    public func asyncFunction(_ name: String,
                              _ start: @escaping (HostCtx, [Val], Completer) throws -> Void) throws -> Val {
        let value = ctx.asyncFn(name) { cx, args, done in try start(cx, args.values, done) }
        guard ctx.isFn(value) else { throw JsError.runtime("failed to wrap async host function") }
        return value
    }
}

extension HostCtx {
    func required(_ object: Val, _ key: String) throws -> Val {
        guard let result = objGetStr(object, key) else {
            throw engine.checkLimit() ?? .runtime("prelude.\(key) missing")
        }
        return result
    }
}

/// The executable prelude is shared, but all mutable globals, task queues,
/// abort signals and JS references below are per-session.
final class ScriptVM {
    typealias InstallUI = (HostCtx, Val, Val) throws -> (view: Val, nodeState: Val)
    let session: Session
    let scheduler: ScriptScheduler
    let view: Val?
    let runTask: Val
    private let abort: Val
    private let signals: [String: Val]
    private let modules: [String: Val]
    private var disposed = false
    var id: UInt64 { session.vmId }
    var ctx: HostCtx { session.context }
    private(set) var module: Val = .undefined
    private(set) var loader: ModuleLoader?
    var entered = false
    var lastDark: Bool?
    var lastReducedMotion: Bool?

    init(limits: ScriptLimits, queue: CompletionQueue, installUI: InstallUI? = nil,
         setup: ((Host) throws -> Void)? = nil,
         log: @escaping (LogLevel, String) -> Void) throws {
        let session = try Session(limits: limits)
        let scheduler = ScriptScheduler(queue)
        let ctx = session.context
        self.session = session
        self.scheduler = scheduler
        ctx.setUserData(scheduler)
        let prelude = try ctx.evalCompiled(Prelude.shared)
        session.usesPrelude = true
        let initialize = try ctx.required(prelude, "__rune_prelude_init")
        let api = try ctx.callFnVal(initialize, args: [scheduler.hostBridge(ctx, log: log)])
        runTask = try ctx.required(api, "runTask")
        abort = try ctx.required(api, "abortDispose")
        scheduler.preludeAsync = try ctx.required(api, "asyncFn")
        for name in ["task", "console", "setTimeout", "clearTimeout", "setInterval", "clearInterval",
                     "AbortController", "AbortSignal"] {
            ctx.setGlobal(name, try ctx.required(api, name))
        }
        let host = try Host(ctx, api)
        let originalUI: Val
        let nodeState: Val
        if let installUI {
            originalUI = ctx.newObject()
            let built = try installUI(ctx, originalUI, ctx.required(api, "installLazyHostNodes"))
            nodeState = built.nodeState
            view = built.view
            host.modules["@rune/ui"] = originalUI
        } else {
            originalUI = .null
            nodeState = .null
            view = nil
        }

        try setup?(host)
        if installUI != nil, let ui = host.modules["@rune/ui"] {
            let same = ctx.objId(originalUI) == ctx.objId(ui)
            let jsxPair = try ctx.callFnVal(ctx.required(api, "makeJsx"), args: [
                ui, same ? nodeState : .null, .bool(host.touchedUI)
            ])
            let jsx = try ctx.required(jsxPair, "h")
            let fragment = try ctx.required(jsxPair, "Fragment")
            ctx.objSetStr(ui, "h", jsx)
            ctx.objSetStr(ui, "Fragment", fragment)
            ctx.setGlobal("__rune_jsx", jsx)
            ctx.setGlobal("__rune_frag", fragment)
        }
        modules = host.modules
        signals = host.signals
        if let fatal = ctx.engine.checkLimit() { throw fatal }
    }

    func load(_ compiled: Compiled, clock: Double) throws {
        scheduler.setClock(clock)
        let loader = ModuleLoader(compiled, builtins: modules)
        self.loader = loader
        try ctx.engine.scoped {
            ctx.setGlobal("require", loader.makeRequire(ctx, from: compiled.entry))
            module = try entryExports(loader.loadEntry(ctx))
        }
    }
    private func entryExports(_ value: Val) throws -> Val {
        let target: Val
        var names: [(String, Val)] = []
        if ctx.isObject(value), ctx.objGetStr(value, "__esModule")?.asBool == true,
           let primary = ctx.objGetStr(value, "default") {
            target = primary
            ctx.objForEach(value) { name, field in
                if name != "__esModule" && name != "default" { names.append((name, field)) }
            }
        } else { target = value }

        if ctx.isObject(target), names.isEmpty { return target }
        let object = ctx.newObject()
        for (name, field) in names { ctx.objSetStr(object, name, field) }
        if ctx.isFn(target) { ctx.objSetStr(object, "render", target) }
        else if ctx.isObject(target) {
            ctx.objForEach(target) { name, field in ctx.objSetStr(object, name, field) }
        } else {
            throw ScriptError.missing("the entry module must return an object of functions or a render function, not a \(ctx.typeName(target))")
        }
        return object
    }
    func exported(_ name: String) -> Val? {
        guard let f = ctx.objGetStr(module, name), ctx.isFn(f) else { return nil }
        return f
    }
    func requireFunction(_ name: String) throws -> Val {
        guard let f = exported(name) else { throw ScriptError.missing("no function \(name)") }
        return f
    }
    func invokeTask(_ fn: Val, args: [Val]) throws {
        _ = try ctx.callFnVal(runTask, args: [fn] + args)
    }
    func fire(_ name: String, _ args: [ScriptData]) throws -> Bool {
        guard let fire = signals[name] else { return false }
        _ = try ctx.callFnVal(fire, args: args.map { $0.toVal(ctx) })
        return true
    }
    func dispose(_ reason: String) -> [ScriptError] {
        guard !disposed, !entered else { return [] }
        disposed = true
        _ = try? ctx.callFnVal(abort, args: [ctx.newStr(reason)])
        scheduler.finishJobs(ctx)
        scheduler.clearDefers()
        return scheduler.takeErrors()
    }
    var retainedBytes: Int {
        let slots = modules.capacity + signals.capacity
        return slots * MemoryLayout<(String, Val)>.stride + scheduler.retainedBytes +
            (loader?.retainedBytes ?? 0)
    }
}
