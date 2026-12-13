// rune-psychoscript/src/functions.rs
import Rune

extension Script {
    public func spawnFn(_ f: JsFn, _ args: [ScriptData] = []) throws {
        var tx: Tx?
        try spawnFn(f, args, tx: &tx)
    }
    public func spawnFn(_ f: JsFn, _ args: [ScriptData] = [], tx: inout Tx?) throws {
        try spawnFnWith(f, tx: &tx) { ctx in args.map { $0.toVal(ctx) } }
    }
    public func spawnFnWith(_ f: JsFn, _ buildArgs: (HostCtx) throws -> [Val]) throws {
        var tx: Tx?
        try spawnFnWith(f, tx: &tx, buildArgs)
    }
    public func spawnFnWith(_ f: JsFn, tx: inout Tx?, _ buildArgs: (HostCtx) throws -> [Val]) throws {
        try enter(&tx) { machine in
            guard f.vmId == machine.id else { throw Self.wrongVM }
            try machine.invokeTask(f.val(machine.ctx), args: buildArgs(machine.ctx))
        }
    }
    public func evalFn(_ f: JsFn, _ args: [ScriptData] = []) throws -> ScriptData {
        try evalFnWith(f, buildArgs: { ctx in args.map { $0.toVal(ctx) } },
                      readOut: ScriptData.fromVal)
    }
    /// A synchronous evaluation is a read. Work it schedules runs on the next
    /// poll and does not invalidate the current render synchronously.
    public func evalFnWith<T>(_ f: JsFn, buildArgs: (HostCtx) throws -> [Val],
                              readOut: (HostCtx, Val) throws -> T) throws -> T {
        guard let vm else { throw notRunning }
        guard f.vmId == vm.id else { throw Self.wrongVM }
        guard !vm.entered else { throw Self.reentry }
        defer { noteSchedule(vm) }
        do {
            return try timed(vm) {
                let ctx = vm.ctx
                return try ctx.engine.scoped {
                    let result = try ctx.callFnVal(f.val(ctx), args: buildArgs(ctx))
                    return try readOut(ctx, result)
                }
            }
        } catch {
            let issue = ScriptError.from(error)
            record(.error, issue.message)
            throw issue
        }
    }

    func aroundWrite<State>(_ state: inout State, _ tx: inout Tx, _ body: (inout Tx?) -> Void) {
        var optional: Tx? = tx
        defer { if let optional { tx = optional } }
        aroundWriteOptional(&state, &optional, body)
    }

    func aroundWriteOptional<State>(_ state: inout State, _ optional: inout Tx?, _ body: (inout Tx?) -> Void) {
        guard let hook = options.around else { return body(&optional) }
        var erased: Any = state
        var invoked = false
        hook(&erased, &optional) { transaction in
            guard !invoked else { return }
            invoked = true
            body(&transaction)
        }
        if let updated = erased as? State { state = updated }
    }

    func aroundRead<State, T>(_ state: State, _ body: () -> T) -> T? {
        guard let hook = options.aroundRead else { return body() }
        var result: T?
        hook(state) {
            if result == nil { result = .some(body()) }
        }
        return result
    }
}
