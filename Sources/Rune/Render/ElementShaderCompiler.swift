#if canImport(Dispatch) && !os(WASI)
import Foundation

/// A device publishes terminal shader results to interested windows.
/// Watchers never hold a closed window and never run under the cache lock.
final class ElementShaderDeviceCache<Pipeline: Sendable>: @unchecked Sendable {
    typealias Key = ElementShaderPipelineKey
    private let lock = NSLock()
    private var entries = BoundedPipelineEntries<Key, Pipeline>(
        capacity: maxShaderPipelines, refreshOnAccess: true)

    private struct Observer { weak var wake: Waker? }
    private var failed: [Key] = []
    private var observers: [Key: [Observer]] = [:]

    private let memory = GpuCpuMemory()
    private let retainsBase: Bool

    init(retainsBase: Bool = false) {
        self.retainsBase = retainsBase
        if retainsBase { syncMemory() }
    }

    var wgpuCpuLeasedBytes: Int { memory.bytes }

    private func syncMemory() {
        var storage = entries.retainedBytes + failed.capacity * MemoryLayout<Key>.stride
        storage += RenderHeapStorage.mapBytes(observers)
        for list in observers.values { storage += list.capacity * MemoryLayout<Observer>.stride }
        memory.sync(backing: storage, pipelines: entries.count,
                    layouts: retainsBase ? 2 : 0, samplers: retainsBase ? 1 : 0)
    }

    var count: Int { lock.withLock { entries.count } }
    var failedCount: Int { lock.withLock { failed.count } }

    func get(_ key: Key) -> Pipeline? {
        lock.withLock { entries.get(key) }
    }

    /// Maintain the same least-recently-used ordering for failed builds and
    /// reusable programs. Caller holds the device-cache lock.
    private func hitFailure(_ key: Key) -> Bool {
        guard let index = failed.firstIndex(of: key) else { return false }
        if index + 1 != failed.count { failed.append(failed.remove(at: index)) }
        return true
    }

    func status(_ key: Key) -> ShaderStatus {
        lock.withLock {
            if entries.get(key) != nil { return .ready }
            return hitFailure(key) ? .failed : .pending
        }
    }

    func put(_ key: Key, _ pipeline: Pipeline) {
        let (victim, listeners) = lock.withLock {
            defer { syncMemory() }
            failed.removeAll { $0 == key }
            return (entries.insert(key, pipeline), observers.removeValue(forKey: key) ?? [])
        }
        for listener in listeners { listener.wake?.wake() }
        withExtendedLifetime(victim) {}
    }

    func putFailed(_ key: Key) {
        let listeners: [Observer] = lock.withLock {
            guard entries.get(key) == nil else { return [] }
            defer { syncMemory() }
            failed.removeAll { $0 == key }
            if failed.count == maxShaderPipelines { failed.removeFirst() }
            failed.append(key)
            return observers.removeValue(forKey: key) ?? []
        }
        for listener in listeners { listener.wake?.wake() }
    }

    func syncWatchers(format: UInt64, hashes: [UInt64], wake: Waker) {
        lock.withLock {
            if observers.isEmpty && hashes.isEmpty { return }
            defer { syncMemory() }
            for key in observers.keys {
                observers[key]?.removeAll { $0.wake == nil || $0.wake === wake }
                if observers[key]?.isEmpty == true { observers.removeValue(forKey: key) }
            }
            for hash in hashes {
                let key = Key(contentHash: hash, format: format)
                if entries.get(key) != nil || hitFailure(key)
                     || observers[key]?.contains(where: { $0.wake === wake }) == true { continue }
                observers[key, default: []].append(Observer(wake: wake))
            }
        }
    }

    func detach(_ wake: Waker) { syncWatchers(format: 0, hashes: [], wake: wake) }

}

/// A custom shader first appears unshaded on a live surface. The worker
/// wakes that window once the result is available. Synchronous captures
/// and offscreen draws claim or wait for that same job.
final class ElementShaderCompiler<Pipeline: Sendable> {
    typealias Key = ElementShaderPipelineKey
    typealias DeviceCache = ElementShaderDeviceCache<Pipeline>
    typealias Worker = ElementShaderWorker<Pipeline>
    typealias Compile = @Sendable (ShaderSpec, UInt64, ElementShaderCompileToken) throws -> Pipeline

    enum State {
        case working(Pipeline)
        case checking
        case broken

        var pipeline: Pipeline? {
            if case .working(let pipeline) = self { return pipeline }
            return nil
        }

        var checking: Bool {
            if case .checking = self { return true }
            return false
        }
    }

    struct Entry {
        let hash: UInt64
        var state: State
    }

    private let worker = Worker()
    private let compile: Compile
    private let report: (String) -> Void
    private let shared: DeviceCache?
    private weak var watching: Waker?
    private(set) var entries: [Entry] = []
    private var format: UInt64?
    private var refreshPending = false

    init(shared: DeviceCache? = nil, report: @escaping (String) -> Void, compile: @escaping Compile) {
        self.shared = shared
        self.report = report
        self.compile = compile
    }

    deinit {
        if let watching { shared?.detach(watching) }
        worker.shutdownAndJoin()
    }

    func shaderStatusByHash(_ hash: UInt64, format: UInt64) -> ShaderStatus {
        if self.format == format, let local = entries.first(where: { $0.hash == hash }) {
            switch local.state {
            case .working: return .ready
            case .broken: return .failed
            case .checking: break
            }
        }
        return shared?.status(Key(contentHash: hash, format: format)) ?? .pending
    }

    func watch(_ hashes: [UInt64], format: UInt64, wake: Waker?) {
        if let watching, watching !== wake { shared?.detach(watching) }
        watching = wake
        if let shared, let wake {
            shared.syncWatchers(format: format, hashes: hashes, wake: wake)
        } else {
            worker.setWatchedHashes(hashes, wake: wake)
        }
    }

    func syncStatuses(
        format: UInt64, watched: [UInt64], wake: Waker?, report: (UInt64, ShaderStatus) -> Void
    ) {
        select(format)
        watch(watched, format: format, wake: wake)
        poll()
        for entry in entries where !entry.state.checking {
            report(entry.hash, entry.state.pipeline == nil ? .failed : .ready)
        }
        for hash in watched { report(hash, shaderStatusByHash(hash, format: format)) }
    }

    var count: Int { entries.count }
    var checking: Bool { entries.contains { $0.state.checking } }
    var prewarmShaders: [ShaderSpec] { worker.prewarmSpecs }

    func isBroken(_ hash: UInt64) -> Bool {
        entries.contains {
            if $0.hash == hash, case .broken = $0.state { return true }
            return false
        }
    }

    func setPrewarmShaders(_ specs: some Sequence<ShaderSpec>) { worker.setPrewarmSpecs(specs) }

    func invalidate() {
        watch([], format: 0, wake: nil)
        worker.cancelPending()
        entries.removeAll(keepingCapacity: true)
        format = nil
        refreshPending = false
    }

    func shutdown() {
        watch([], format: 0, wake: nil)
        worker.shutdownAndJoin()
        entries.removeAll()
    }

    private func select(_ format: UInt64) {
        if self.format != format {
            if self.format != nil { invalidate() }
            self.format = format
        }
    }

    private func put(_ hash: UInt64, _ state: State) {
        if let index = entries.firstIndex(where: { $0.hash == hash }) {
            entries.remove(at: index)
        } else if entries.count >= maxShaderPipelines {
            // Keep in-flight work discoverable when a local cache is full.
            entries.remove(at: entries.firstIndex { !$0.state.checking } ?? 0)
        }
        entries.append(Entry(hash: hash, state: state))
    }

    private func adopt(_ key: Key, _ answer: Worker.Answer) -> Pipeline? {
        switch answer {
        case .success(let pipeline):
            put(key.contentHash, .working(pipeline))
            return pipeline
        case .failure(let error):
            put(key.contentHash, .broken)
            report(String(describing: error))
            return nil
        }
    }

    @discardableResult
    func poll() -> Bool {
        var changed = false
        for job in worker.drainCompleted() where job.key.format == format {
            if entries.contains(where: { $0.hash == job.key.contentHash && !$0.state.checking }) { continue }
            if entries.contains(where: { $0.hash == job.key.contentHash && $0.state.checking }) {
                refreshPending = true
            }
            _ = adopt(job.key, job.outcome)
            changed = true
        }
        return changed
    }

    /// Consumed by the native wake gate. A previous speculative check or
    /// another shader in the same draw may already have drained the job.
    func takeRefresh() -> Bool {
        poll()
        defer { refreshPending = false }
        return refreshPending
    }

    private func build(_ spec: ShaderSpec, _ key: Key) -> Worker.Build {
        { [compile, weak shared] token in
            do {
                let pipeline = try compile(spec, key.format, token)
                if !token.isCancelled { shared?.put(key, pipeline) }
                return pipeline
            } catch {
                if !token.isCancelled { shared?.putFailed(key) }
                throw error
            }
        }
    }

    func prewarmShader(_ spec: ShaderSpec, format: UInt64) {
        select(format)
        poll()
        let key = Key(contentHash: spec.contentHash, format: format)
        guard !entries.contains(where: { $0.hash == key.contentHash }), (shared?.status(key) ?? .pending) == .pending else { return }
        worker.enqueue(key, priority: .prewarm, build: build(spec, key))
    }

    func warmElementShaders(format: UInt64) {
        select(format)
        for spec in worker.takePrewarmBatch(for: format) {
            prewarmShader(spec, format: format)
        }
    }

    func warmAfterPresentation(format: UInt64) -> (@Sendable (Bool) -> Void)? {
        guard !worker.prewarmSpecs.isEmpty else { return nil }
        select(format)
        let specs = worker.takePrewarmBatch(for: format)
        if specs.isEmpty { return nil }
        poll()
        var jobs: [(Key, Worker.Build)] = []
        for spec in specs {
            let key = Key(contentHash: spec.contentHash, format: format)
            if entries.contains(where: { $0.hash == key.contentHash }) || (shared?.status(key) ?? .pending) != .pending { continue }
            jobs.append((key, build(spec, key)))
        }
        return worker.afterPresentation(jobs)
    }

    func waitElementShaders() {
        worker.waitAll()
        poll()
    }

    func pipeline(for spec: ShaderSpec, format: UInt64, wake: Waker? = nil, sync: Bool = false) -> Pipeline? {
        select(format)
        poll()
        let key = Key(contentHash: spec.contentHash, format: format)
        if let index = entries.firstIndex(where: { $0.hash == key.contentHash }) {
            let entry = entries.remove(at: index)
            entries.append(entry)
            if !entry.state.checking { return entry.state.pipeline }
        }
        if let hit = shared?.get(key) {
            put(key.contentHash, .working(hit))
            return hit
        }
        if shared?.status(key) == .failed {
            put(key.contentHash, .broken)
            return nil
        }
        let compile = build(spec, key)
        if let wake, !sync {
            switch worker.enqueue(key, priority: .demand, wake: wake, build: compile) {
            case .ready:
                poll()
                return entries.first { $0.hash == key.contentHash }?.state.pipeline
            case .pending:
                put(key.contentHash, .checking)
                return nil
            case .spawnFailed:
                break
            }
        } else if worker.waitFor(key) == .settled {
            poll()
            if let state = entries.first(where: { $0.hash == key.contentHash })?.state, !state.checking {
                return state.pipeline
            }
            if let hit = shared?.get(key) {
                put(key.contentHash, .working(hit))
                return hit
            }
        }
        return adopt(key, Result { try compile(ElementShaderCompileToken()) })
    }
}
#endif
