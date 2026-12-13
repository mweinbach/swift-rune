// rune-psychoscript/src/lifecycle.rs
import Foundation
import Rune

extension Script {
    private func makeBase() throws -> ScriptVM {
        let bindings = UIBindings(options.nodes)
        return try ScriptVM(limits: options.limits, queue: shared,
                            installUI: options.ui ? bindings.install : nil,
                            setup: options.setup) { [weak self] level, message in
            self?.record(level, message)
        }
    }
    public func prewarm() {
        guard spare == nil, !isEntered else { return }
        spare = try? makeBase()
    }
    private func dispose(_ machine: ScriptVM?, reason: String) {
        for issue in machine?.dispose(reason) ?? [] { record(.error, issue.message) }
    }

    /// Only publish a new generation after its entry, setup hooks, hot state
    /// and top-level deferred work have completed. On failure the previous VM
    /// and pending replies remain live.
    @discardableResult
    func swap(_ bundle: Compiled) throws -> Reload {
        guard !swapping, !isEntered else { throw Self.reentry }
        swapping = true
        defer { swapping = false }
        let started = ContinuousClock.now
        let old = vm
        var saved: ScriptData?
        if let old, let f = old.exported("saveHotState") {
            do {
                saved = try timed(old) {
                    try old.ctx.engine.scoped {
                        ScriptData.fromVal(old.ctx, try old.ctx.callFnVal(f))
                    }
                }
            } catch {
                record(.warn, "saveHotState: \(ScriptError.from(error).message)")
            }
        }
        let machine = try spare ?? makeBase()
        spare = nil
        shared.beginStaging(machine.id)
        do {
            try timed(machine) { try machine.load(bundle, clock: clock) }
            if let start = options.start {
                try timed(machine) { try start(machine.ctx, machine.module, machine.id) }
            }
            if let saved, let load = machine.exported("loadHotState") {
                _ = try timed(machine) {
                    try machine.ctx.callFnVal(load, args: [saved.toVal(machine.ctx)])
                }
            }
            _ = timed(machine) { machine.scheduler.drainDefers(machine.ctx) }
            if let fatal = machine.ctx.engine.checkLimit() { throw fatal }
        } catch {
            shared.rollback(machine.id)
            dispose(machine, reason: "disposed")
            if let old { noteSchedule(old) }
            throw error
        }
        vm = machine
        shared.commit(machine.id)
        compiled = bundle
        error = nil
        warned.removeAll()
        scroll = ScriptScroll()
        bumpSalt()
        var tx: Tx?
        settle(machine, tx: &tx, bump: true)
        machine.session.collectGarbage()
        dispose(old, reason: "reload")
        return Reload(swap: started.duration(to: .now))
    }

    @discardableResult
    public func reload(_ sources: Sources) throws -> Reload {
        let start = ContinuousClock.now
        let bundle: Compiled
        do {
            if let compiled { bundle = try sources.compileFrom(compiled) }
            else { bundle = try sources.compile() }
        } catch {
            record(.error, ScriptError.from(error).message)
            throw error
        }
        defer { bundle.releaseCompiled() }
        return try reloadCompiled(sources, bundle, compile: start.duration(to: .now))
    }
    @discardableResult
    public func reloadCompiled(_ sources: Sources, _ bundle: Compiled, compile: Duration = .zero) throws -> Reload {
        var report: Reload
        do { report = try swap(bundle) }
        catch {
            record(.error, ScriptError.from(error).message)
            throw error
        }
        self.sources = sources.entryPath == bundle.entry ? sources : sources.entry(bundle.entry)
        report.compile = compile
        metrics.reloads &+= 1
        metrics.lastReload = report
        let buildTime = compile.scriptSeconds * 1000, swapTime = report.swap.scriptSeconds * 1000
        record(.info, String(format: "reloaded in %.2f ms: compile %.2f ms, swap %.2f ms",
                             buildTime + swapTime, buildTime, swapTime))
        return report
    }

    /// Memory queries never inspect a VM in the middle of a host callback.
    public var memory: Int { isEntered ? 0 : vm?.session.memoryBytes ?? 0 }
    /// Live VM only. Prewarmed sessions are included in hostRetainedBytes.
    public var allocatedBytes: AllocatedBytes {
        var seen = Set<ObjectIdentifier>()
        return allocatedBytesDedup(&seen)
    }
    public func allocatedBytesDedup(_ seen: inout Set<ObjectIdentifier>) -> AllocatedBytes {
        guard let vm, !vm.entered else { return .init() }
        return vm.session.allocatedBytesDedup(&seen)
    }
    public var hostRetainedBytes: Int {
        var seen = Set<ObjectIdentifier>()
        return hostRetainedBytesDedup(&seen)
    }
    public func hostRetainedBytesDedup(_ seen: inout Set<ObjectIdentifier>) -> Int {
        guard seen.insert(ObjectIdentifier(self)).inserted else { return 0 }
        var bytes = sources.retainedBytes + name.utf8.count + memoPrefix.utf8.count
        bytes += compiled?.retainedBytesDedup(&seen) ?? 0
        bytes += eventTags.capacity * MemoryLayout<UInt64>.stride
        bytes += log.capacity * MemoryLayout<LogLine>.stride
        for line in log { bytes += line.message.utf8.count }
        for key in warned { bytes += key.utf8.count }
        for machine in [vm, spare].compactMap({ $0 }) {
            bytes += machine.retainedBytes
            bytes += machine.ctx.getUserData(UIBindings.self)?.retainedBytes ?? 0
        }
        if let spare { bytes += spare.session.allocatedBytesDedup(&seen).total }
        bytes += scroll.retainedBytes + shared.usage.bytes
        return bytes
    }
    func trim(full: Bool) {
        guard !isEntered else { return }
        let previous = spare
        spare = nil
        dispose(previous, reason: "disposed")
        compiled?.releaseCompiled()
        shared.trim()
        scroll.trim()
        if eventTags.isEmpty { eventTags = [] }
        log = log.map { $0 }
        if let vm {
            vm.scheduler.trim()
            vm.loader?.trim()
            vm.ctx.getUserData(UIBindings.self)?.trim()
            vm.session.collectGarbage()
            if full { vm.ctx.trimTables() }
        }
    }
    public func trimIdle() { trim(full: false) }
    public func collectGarbage() { trim(full: true) }
}

extension HostCtx {
    func trimTables() {
        if roots.capacity > max(8, roots.count * 2) { roots = roots.mapValues { $0 } }
        if functions.capacity > max(8, functions.count * 2) { functions = functions.mapValues { $0 } }
        releasedFunctions = []
        if rejections.isEmpty { rejections = [:] }
    }
}
