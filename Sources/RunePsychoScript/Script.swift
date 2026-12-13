// rune-psychoscript/src/script.rs and lifecycle.rs
import Foundation
import Rune

/// One UI-thread script instance. Use a Compiled bundle to share code between
/// scripts, and Completer for cross-thread work. Instances never share globals.
public final class Script {
    public let name: String
    public let memoPrefix: String
    let options: ScriptOptions
    let shared: CompletionQueue
    var palette: Palette
    var shadows: Shadows?
    var router: EventRouter?
    var eventTags = [UInt64]()
    var vm: ScriptVM?
    var spare: ScriptVM?
    var compiled: Compiled?
    public internal(set) var sources: Sources
    public internal(set) var error: ScriptError?
    public internal(set) var log: [LogLine] = []
    public internal(set) var metrics = Metrics()
    public internal(set) var version: UInt64 = 1
    var salt: UInt64 = 1
    var dark = true
    var systemReducedMotion = false
    private var forceReducedMotion = false
    var swapping = false
    var clock: Double = 0
    var deadline = Double.infinity
    var warned = Set<String>()
    var scroll = ScriptScroll()
    #if !RunePsychoScriptRuntimeOnly && !os(WASI) && canImport(Dispatch)
    var watcher: ScriptWatch?
    #endif
    public var vmId: UInt64? { vm?.id }
    public var isEntered: Bool { vm?.entered == true }
    public var nextDeadline: Double? { deadline.isFinite ? deadline : nil }
    public var reducedMotion: Bool { forceReducedMotion || systemReducedMotion }
    public var completionUsage: CompletionUsage { shared.usage }
    var currentEventTag: UInt64? { eventTags.last }
    var notRunning: ScriptError { error ?? .missing("not running") }
    static let reentry = ScriptError.runtime("cannot re-enter active plugin VM synchronously")
    static let wrongVM = ScriptError.missing("function belongs to a previous VM")
    static let uiDisabled = ScriptError.missing("UI is disabled for this script (ScriptOptions.withUI(false))")

    public convenience init(_ name: String, _ sources: Sources, options: ScriptOptions = .init()) {
        self.init(name: name, sources: sources, options: options)
    }
    public init(name: String, sources: Sources, compiled: Compiled? = nil, options: ScriptOptions = .init()) {
        self.name = name
        memoPrefix = "js:\(name):"
        self.options = options
        self.sources = sources
        self.palette = options.palette
        self.shadows = options.shadows
        self.router = options.eventRouter
        shared = CompletionQueue(options.completionLimits)
        do {
            if let compiled {
                if compiled.entry != sources.entryPath { self.sources = sources.entry(compiled.entry) }
                _ = try swap(compiled)
            } else {
                let bundle = try sources.compile()
                defer { bundle.releaseCompiled() }
                _ = try swap(bundle)
            }
        } catch { fail(.from(error)) }
    }
    public static func withOptions(_ name: String, _ sources: Sources, _ options: ScriptOptions) -> Script {
        Script(name: name, sources: sources, options: options)
    }
    public static func withCompiled(_ name: String, _ sources: Sources, _ compiled: Compiled,
                                    _ options: ScriptOptions = .init()) -> Script {
        Script(name: name, sources: sources, compiled: compiled, options: options)
    }

    deinit {
        shared.close()
        if let vm { _ = vm.dispose("disposed") }
        if let spare { _ = spare.dispose("disposed") }
    }
    public func setWaker(_ waker: Waker) { shared.setWaker(waker) }
    public func closeCompletions() { shared.close() }
    public func setReducedMotion(_ enabled: Bool) {
        guard forceReducedMotion != enabled else { return }
        forceReducedMotion = enabled
        bumpSalt()
    }
    public func setPalette(_ palette: @escaping Palette) { self.palette = palette; bumpSalt() }
    public func setShadows(_ shadows: Shadows?) { self.shadows = shadows; bumpSalt() }
    public func setEventRouter(_ router: EventRouter?) { self.router = router }
    public func withEventTag<T>(_ tag: UInt64, _ body: () throws -> T) rethrows -> T {
        eventTags.append(tag)
        defer { eventTags.removeLast() }
        return try body()
    }
    public func sourceText(_ file: String) -> String? {
        compiled?.sourceText(file) ?? sources.get(normalizePath(file))
    }
    public func hasSource(_ file: String) -> Bool { sourceText(file) != nil }
    public var module: JsObj? {
        guard let vm, !vm.entered else { return nil }
        return JsObj.pin(vm.ctx, vm.module)
    }
    func bumpSalt() {
        salt &+= 1
        vm?.ctx.getUserData(UIBindings.self)?.invalidate()
    }
    func fail(_ error: ScriptError) {
        record(.error, error.message)
        self.error = error
        version &+= 1
    }
    func record(_ level: LogLevel, _ message: String) {
        options.onLog?(level, message)
        if log.count == 256 { log.removeFirst() }
        log.append(LogLine(level, message))
    }
    func warnOnce(_ message: String) {
        if warned.insert(message).inserted { record(.warn, message) }
    }

    func timed<T>(_ machine: ScriptVM, _ body: () throws -> T) rethrows -> T {
        let start = ContinuousClock.now
        let entered = machine.entered
        machine.entered = true
        defer {
            machine.entered = entered
            metrics.vmCalls &+= 1
            metrics.vmTime += start.duration(to: .now)
        }
        return try body()
    }

    public func withSession<T>(_ body: (Session) throws -> T) rethrows -> T? {
        guard let vm, !vm.entered else { return nil }
        defer { noteSchedule(vm) }
        return try timed(vm) { try body(vm.session) }
    }
    public func withCtx<T>(_ body: (HostCtx) throws -> T) rethrows -> T? {
        try withSession { try body($0.context) }
    }

    func enter<T>(_ tx: inout Tx?, _ body: (ScriptVM) throws -> T) throws -> T {
        guard let vm else { throw notRunning }
        guard !vm.entered else { throw Self.reentry }
        defer { settle(vm, tx: &tx, bump: true) }
        do {
            return try timed(vm) {
                defer { vm.scheduler.drainDefers(vm.ctx) }
                return try vm.ctx.engine.scoped { try body(vm) }
            }
        } catch {
            let issue = ScriptError.from(error)
            record(.error, issue.message)
            throw issue
        }
    }
    private func enter<T>(_ body: (ScriptVM) throws -> T) throws -> T {
        var tx: Tx?
        return try enter(&tx, body)
    }
    func noteSchedule(_ machine: ScriptVM) {
        guard vm === machine, !machine.entered else { return }
        let tasks = machine.scheduler
        deadline = tasks.hasLiveDefers ? clock : tasks.nextDeadline ?? .infinity
        if tasks.takeChanged() || tasks.hasDefers { shared.mark(); shared.wake() }
    }
    func settle(_ machine: ScriptVM, tx: inout Tx?, bump: Bool) {
        guard vm === machine, !machine.entered else { return }
        if bump { version &+= 1 }
        let tasks = machine.scheduler
        tasks.finishJobs(machine.ctx)
        machine.ctx.cleanReleasedFunctions()
        let next = tasks.nextDeadline
        let changed = tasks.takeChanged()
        deadline = tasks.hasLiveDefers ? clock : next ?? .infinity
        for issue in tasks.takeErrors() { record(.error, issue.message) }
        if tasks.hasDefers {
            shared.mark()
            if tx != nil { tx?.wakeAfter(0) }
            else { shared.wake() }
        } else if let delay = tasks.waitFor(next), delay.isFinite {
            if tx != nil { tx?.wakeAfter(delay) }
            else if changed { shared.wake() }
        }
    }

    @discardableResult public func poll(now: Double, tx: inout Tx) -> Bool {
        var output: Tx? = tx
        defer { if let output { tx = output } }
        return poll(now, &output)
    }
    @discardableResult public func poll(_ now: Double) -> Bool {
        var output: Tx?
        return poll(now, &output)
    }
    private func poll(_ now: Double, _ tx: inout Tx?) -> Bool {
        guard !isEntered else { return false }
        if now.isFinite { clock = now }
        #if !RunePsychoScriptRuntimeOnly && !os(WASI) && canImport(Dispatch)
        let reloaded = applyWatchedChanges()
        #else
        let reloaded = false
        #endif
        let arrived = shared.takeDirty()
        guard let vm else { return false }
        vm.scheduler.setClock(clock)
        let due = arrived || clock >= deadline
        let scrolled = deliverScroll(&tx)
        guard due, self.vm === vm else { return reloaded || scrolled }
        let resumed = timed(vm) { vm.scheduler.poll(vm.ctx, now: clock) }
        settle(vm, tx: &tx, bump: resumed > 0)
        return reloaded || scrolled || resumed > 0
    }

    @discardableResult public func fire(_ name: String, _ args: [ScriptData] = []) -> Bool {
        (try? enter { try $0.fire(name, args) }) ?? false
    }
    public func call(_ name: String, _ args: [ScriptData] = []) throws {
        try enter { machine in
            try machine.invokeTask(machine.requireFunction(name), args: args.map { $0.toVal(machine.ctx) })
        }
    }
    public func query(_ name: String, _ args: [ScriptData] = []) throws -> ScriptData {
        try enter { machine in
            let ctx = machine.ctx
            let result = try ctx.callFnVal(machine.requireFunction(name), args: args.map { $0.toVal(ctx) })
            return ScriptData.fromVal(ctx, result)
        }
    }
}
