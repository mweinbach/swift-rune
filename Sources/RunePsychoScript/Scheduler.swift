// rune-psychoscript/src/task.rs
import CQuickJS

public enum LogLevel: String, Sendable, Equatable { case info, warn, error }
public struct LogLine: Sendable, Equatable {
    public let level: LogLevel
    public let message: String
    public init(_ level: LogLevel, _ message: String) { self.level = level; self.message = message }
}

final class ScriptScheduler {
    private struct Due: Comparable {
        let at: Double
        let id: UInt64
        static func < (a: Self, b: Self) -> Bool { a.at == b.at ? a.id < b.id : a.at < b.at }
    }
    private struct Parked {
        let callback: Val
        let since: Double
        let wait: Bool
    }

    let queue: CompletionQueue
    private var clock: Double
    private var readAt = rjs_now()
    private var next: UInt64 = 0
    private var changed = false
    private var timers = [Due]()
    private var parked = [UInt64: Parked]()
    private var deferred = [UInt64]()
    private var pending = [UInt64: Val]()
    private var read = 0
    private(set) var jobs = [UInt64: Val]()
    var errors: [ScriptError] = []
    var preludeAsync: Val = .undefined
    var deferBatchLimit = 100_000

    init(_ queue: CompletionQueue, clock: Double = 0) {
        self.queue = queue
        self.clock = clock
    }
    var now: Double { clock + max(0, rjs_now() - readAt) }
    func setClock(_ time: Double) {
        clock = time.isFinite ? time : clock
        readAt = rjs_now()
    }
    var hasDefers: Bool { read < deferred.count }
    var hasLiveDefers: Bool { !pending.isEmpty }
    var timerCount: Int { timers.count }
    var parkedCount: Int { parked.count }
    var nextDeadline: Double? {
        while let first = timers.first {
            if parked[first.id] != nil { return first.at }
            popTimer()
        }
        return nil
    }
    func takeChanged() -> Bool { defer { changed = false }; return changed }
    func waitFor(_ deadline: Double?) -> Double? { deadline.map { max(0, $0 - now) } }

    private func schedule(_ fn: Val, after seconds: Double? = nil, isWait: Bool = false) -> Val {
        next &+= 1
        let id = next
        changed = true
        if let seconds {
            let start = now
            let at = start + (seconds > 0 ? seconds : 0)
            parked[id] = Parked(callback: fn, since: start, wait: isWait)
            var index = timers.count
            timers.append(Due(at: at, id: id))
            while index != 0 {
                let parent = (index - 1) / 2
                if timers[parent] <= timers[index] { break }
                timers.swapAt(parent, index)
                index = parent
            }
        } else {
            deferred.append(id)
            pending[id] = fn
        }
        return .num(Double(id))
    }
    private func popTimer() {
        let last = timers.removeLast()
        if timers.isEmpty { return }
        timers[0] = last
        var i = 0
        while true {
            var next = i * 2 + 1
            if next >= timers.count { break }
            if next + 1 < timers.count, timers[next + 1] < timers[next] { next += 1 }
            if timers[i] <= timers[next] { break }
            timers.swapAt(i, next)
            i = next
        }
    }
    private func cancel(_ id: UInt64) {
        if parked.removeValue(forKey: id) != nil {
            if timers.count > parked.count * 2 + 64 { compactTimers() }
        } else {
            pending[id] = nil
            if !draining && deferred.count > pending.count * 2 + 64 { compactDefers() }
        }
    }
    private func compactTimers() {
        timers = timers.filter { parked[$0.id] != nil }.sorted()
    }
    private func compactDefers() {
        deferred = deferred.dropFirst(read).filter { pending[$0] != nil }
        read = 0
    }
    func trim() {
        compactTimers()
        if !draining { compactDefers() }
        if parked.isEmpty { parked = [:] }
        if pending.isEmpty { pending = [:] }
        if jobs.isEmpty { jobs = [:] }
        if errors.isEmpty { errors = [] }
    }
    var retainedBytes: Int {
        var n = timers.capacity * MemoryLayout<Due>.stride + deferred.capacity * MemoryLayout<UInt64>.stride
        n += parked.capacity * MemoryLayout<(UInt64, Parked)>.stride
        n += (jobs.capacity + pending.capacity) * MemoryLayout<(UInt64, Val)>.stride
        for error in errors { n += error.message.utf8.count }
        return n
    }

    func register(_ job: UInt64, _ callback: Val) { jobs[job] = callback }
    func cancelJob(_ job: UInt64) { jobs[job] = nil }
    func hostBridge(_ ctx: HostCtx, log: @escaping (LogLevel, String) -> Void) -> Val {
        ctx.newLocalFn("__rune_host") { [self] cx, args in
            switch args[0].asI32 {
            case 0:
                guard cx.isFn(args[1]) else { throw JsError.typeError("task.defer needs a function") }
                return schedule(args[1])
            case 1, 2:
                let wait = args[0].asI32 == 2
                guard cx.isFn(args[2]) else {
                    throw JsError.typeError(wait ? "task.wait needs a resolver" : "task.delay needs a function")
                }
                return schedule(args[2], after: args[1].asF64 ?? 0, isWait: wait)
            case 3:
                if let id = args[1].asF64.flatMap({ UInt64(exactly: $0) }) { cancel(id) }
            case 4: record(.runtime(cx.formatVal(args[1])))
            case 5:
                let level: LogLevel = switch args[1].asI32 { case 1: .warn; case 2: .error; default: .info }
                let values = args[2]
                var parts: [String] = []
                var bytes = 0
                for i in 0..<min(cx.arrayLen(values) ?? 0, 10_000) {
                    let item = String(cx.formatVal(cx.arrayGet(values, i) ?? .undefined).prefix(65_536))
                    bytes += item.utf8.count
                    if bytes > 1 << 20 { parts.append("…"); break }
                    parts.append(item)
                }
                log(level, parts.joined(separator: " "))
            default: throw JsError.runtime("unknown scheduler operation")
            }
            return .undefined
        }
    }
    func record(_ error: ScriptError) {
        if errors.count < 1024 { errors.append(error) }
    }
    func takeErrors() -> [ScriptError] {
        defer { errors = [] }
        return errors
    }
    func finishJobs(_ ctx: HostCtx) {
        do { try ctx.engine.runJobs() }
        catch { record(.from(error)) }
        if !ctx.isFatal {
            for message in ctx.takeUnhandledRejections() { record(.runtime("Unhandled promise rejection: \(message)")) }
        }
    }
    private func run(_ ctx: HostCtx, _ fn: Val, _ args: [Val] = []) {
        guard !ctx.isFatal else { return }
        do { _ = try ctx.callFnVal(fn, args: args) }
        catch { record(.from(error)) }
        finishJobs(ctx)
    }

    @discardableResult
    func poll(_ ctx: HostCtx, now: Double) -> Int {
        setClock(now)
        let completed = queue.take(ctx.vmId)
        var due: [Parked] = []
        while let timer = timers.first, timer.at <= clock {
            popTimer()
            if let entry = parked.removeValue(forKey: timer.id) { due.append(entry) }
        }
        var count = due.count
        for result in completed {
            guard let settle = jobs.removeValue(forKey: result.id), !ctx.isFatal else { continue }
            count += 1
            switch result.result {
            case .success(let data): run(ctx, settle, [.bool(true), data.toVal(ctx)])
            case .failure(let error): run(ctx, settle, [.bool(false), ctx.error(error.message)])
            }
        }
        for entry in due where !ctx.isFatal {
            run(ctx, entry.callback, entry.wait ? [.num(max(0, clock - entry.since))] : [])
        }
        return count + drainDefers(ctx)
    }

    private var draining = false
    func clearDefers() {
        pending = [:]
        deferred = []
        read = 0
    }
    @discardableResult
    func drainDefers(_ ctx: HostCtx) -> Int {
        guard !draining else { return 0 }
        draining = true
        defer { draining = false }
        finishJobs(ctx)
        var count = 0
        while read < deferred.count, !ctx.isFatal, count < deferBatchLimit {
            let id = deferred[read]
            read += 1
            guard let fn = pending.removeValue(forKey: id) else { continue }
            run(ctx, fn)
            count += 1
        }
        if ctx.isFatal || pending.isEmpty { clearDefers() }
        else {
            compactDefers()
            changed = true
            let limit = deferBatchLimit == 100_000 ? "100,000" : String(deferBatchLimit)
            record(.runtime("task.defer: more than \(limit) deferred tasks in one batch; remaining tasks deferred to next poll"))
        }
        return count
    }
}

extension HostCtx {
    public typealias AsyncFunction = (HostCtx, DirectArgs, Completer) throws -> Void

    /// The callback starts work on the VM thread. Only the completer and
    /// owned ScriptData should be passed to a background worker.
    public func asyncFn(_ name: String, _ start: @escaping AsyncFunction) -> Val {
        guard let scheduler = getUserData(ScriptScheduler.self), isFn(scheduler.preludeAsync) else {
            return newLocalFn(name) { _, _ in throw JsError.runtime("asyncFn requires a Script VM session") }
        }
        let submit = newLocalFn(name) { cx, args in
            guard cx.isFn(args[0]) else { throw JsError.typeError("async submit missing settle") }
            let done = scheduler.queue.job(for: cx.vmId)
            scheduler.register(done.id, args[0])
            do {
                try start(cx, DirectArgs(this: args.this, values: Array(args.values.dropFirst())), done)
            } catch {
                scheduler.cancelJob(done.id)
                throw error
            }
            return .undefined
        }
        return (try? callFnVal(scheduler.preludeAsync, args: [submit])) ?? .undefined
    }
}
