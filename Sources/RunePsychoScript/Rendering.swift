// rune-psychoscript/src/script.rs and functions.rs
import Rune

extension Script {
    public func view<State>(_ cx: Cx<State>) -> El<State> { surface(cx, name: "render") }

    public func surface<State>(_ cx: Cx<State>, name: String) -> El<State> {
        let dark = cx.systemDark
        self.dark = dark
        systemReducedMotion = cx.reducedMotion
        let id = tagged(memoPrefix + name, currentEventTag)
        let environment = scriptSalt(salt, dark, reducedMotion, currentEventTag)
        return Rune.memoWithHash(id, scriptMix(version, environment)) {
            renderUncached(name, dark: dark).key(id)
        }
    }

    public func renderUncached<State>(_ name: String = "render", dark: Bool) -> El<State> {
        self.dark = dark
        do {
            let machine = try ready()
            return try runRender(machine, surface: name, dark: dark, reduced: reducedMotion,
                                 tag: currentEventTag) { ctx, view in
                guard let f = machine.exported(name) else {
                    throw ScriptError.missing("\(self.sources.entryPath) exports no \(name) function")
                }
                return try ctx.callFnVal(f, args: [view])
            } ?? el()
        } catch { return errorCard(.from(error), dark: dark) }
    }

    public func tryRenderFn<State>(dark: Bool, _ function: JsFn, _ args: [ScriptData] = []) throws -> El<State>? {
        try tryRenderFnWith(dark: dark, function) { ctx in args.map { $0.toVal(ctx) } }
    }

    public func tryRenderFnWith<State>(dark: Bool, _ function: JsFn,
                                       _ buildArgs: (HostCtx) throws -> [Val]) throws -> El<State>? {
        self.dark = dark
        return try runRender(ready(function), surface: "fn", dark: dark, reduced: reducedMotion,
                             tag: currentEventTag) { ctx, view in
            try ctx.callFnVal(function.val(ctx), args: [view] + buildArgs(ctx))
        }
    }

    public func renderFn<State>(_ id: String, version: UInt64, dark: Bool, _ function: JsFn,
                                _ args: [ScriptData] = []) throws -> El<State>? {
        try renderFnWith(id, version: version, dark: dark, function) { ctx in args.map { $0.toVal(ctx) } }
    }

    /// Use the caller's version for a surface, including when the script
    /// returns null. Different tags can render the same surface concurrently
    /// in a single Rune frame without sharing event handlers.
    public func renderFnWith<State>(_ id: String, version: UInt64, dark: Bool, _ function: JsFn,
                                    _ buildArgs: (HostCtx) throws -> [Val]) throws -> El<State>? {
        self.dark = dark
        let machine = try ready(function)
        guard let bindings = machine.ctx.getUserData(UIBindings.self) else { throw Self.uiDisabled }
        let tag = currentEventTag
        let before = salt
        let generation = bindings.absent.generation(id)
        let combined = scriptMix(version, scriptSalt(before, dark, reducedMotion, tag), generation)
        let memoId = tagged(memoPrefix + id, tag)
        var outcome: Result<Bool, ScriptError>?
        let element: El<State> = Rune.memoWithHash(memoId, combined) {
            do {
                let node: El<State>? = try runRender(machine, surface: id, dark: dark,
                                                     reduced: reducedMotion, tag: tag) { ctx, view in
                    try ctx.callFnVal(function.val(ctx), args: [view] + buildArgs(ctx))
                }
                outcome = .success(node != nil)
                return node?.key(memoId) ?? el()
            } catch {
                outcome = .failure(.from(error))
                return el()
            }
        }
        switch outcome {
        case nil: return bindings.absent.contains(id, combined) ? nil : element
        case .success(true):
            if before == salt { bindings.absent.recordPresent(id, combined) }
            return element
        case .success(false):
            if before == salt && bindings.absent.recordAbsent(id, combined) { bumpSalt() }
            return nil
        case .failure(let error):
            if before == salt { bumpSalt() }
            throw error
        }
    }

    private func ready(_ function: JsFn? = nil) throws -> ScriptVM {
        if let error { throw error }
        guard let vm else { throw notRunning }
        if let function, function.vmId != vm.id { throw Self.wrongVM }
        guard vm.view != nil else { throw Self.uiDisabled }
        guard !vm.entered else { throw Self.reentry }
        return vm
    }

    func runRender<State>(_ machine: ScriptVM, surface: String, dark: Bool, reduced: Bool,
                          tag: UInt64?, row: Bool = false,
                          call: (HostCtx, Val) throws -> Val) throws -> El<State>? {
        guard !machine.entered else { throw Self.reentry }
        let ctx = machine.ctx
        guard let view = machine.view, let bindings = ctx.getUserData(UIBindings.self) else {
            throw Self.uiDisabled
        }
        let env = ScriptEnvironment(self, surface: surface, dark: dark, reduced: reduced, tag: tag)
        let frame = UIFrame<State>(script: self, vm: machine, bindings: bindings, environment: env)
        defer {
            if row { metrics.rows &+= 1 } else { metrics.renders &+= 1 }
            noteSchedule(machine)
            if frame.memoFailed { bumpSalt() }
        }
        do {
            return try bindings.withFrame(frame) {
                try timed(machine) {
                    try ctx.engine.scoped {
                        if machine.lastDark != dark {
                            ctx.objSetStr(view, "dark", .bool(dark))
                            machine.lastDark = dark
                        }
                        if machine.lastReducedMotion != reduced {
                            ctx.objSetStr(view, "reducedMotion", .bool(reduced))
                            machine.lastReducedMotion = reduced
                        }
                        return try frame.root(call(ctx, view))
                    }
                }
            }
        } catch {
            let issue = ScriptError.from(error)
            record(.error, issue.message)
            if !row { bumpSalt() }
            throw issue
        }
    }
}
