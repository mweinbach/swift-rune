import Foundation

/// A built-in library is loaded outside the cache lock. A release changes
/// generations even when the first (slow) load has yet to publish anything.
struct GpuBuiltinLibraryState<Library> {
    enum Phase {
        case cold
        case loaded(Library)
        case failed
    }

    private(set) var generation: UInt64 = 0
    private(set) var phase: Phase = .cold

    var library: Library? {
        if case let .loaded(value) = phase { value } else { nil }
    }

    /// The caller holds the displaced library alive until after unlocking.
    mutating func finish(generation started: UInt64, loaded: Library?)
        -> (library: Library?, retired: Library?) {
        guard started == generation, case .cold = phase else {
            return (library, loaded)
        }
        phase = loaded.map(Phase.loaded) ?? .failed
        return (loaded, nil)
    }

    mutating func release(disable: Bool = false) -> Library? {
        generation &+= 1
        let previous = library
        if disable { phase = .failed }
        else if case .loaded = phase { phase = .cold }
        return previous
    }
}

/// Synchronizes one optional built-in binary. Function lookup, driver calls
/// and ARC destruction of losing candidates never run under the state lock.
final class GpuBuiltinLibrary<Library>: @unchecked Sendable {
    private let lock = NSLock()
    private var state = GpuBuiltinLibraryState<Library>()

    func resolve(_ build: () -> Library?) -> Library? {
        let start = lock.withLock { state }
        switch start.phase {
        case let .loaded(value): return value
        case .failed: return nil
        case .cold: break
        }
        let candidate = build()
        let outcome = lock.withLock { state.finish(generation: start.generation, loaded: candidate) }
        withExtendedLifetime(outcome.retired) {}
        return outcome.library
    }

    /// Identity checks run under the lock so a late rejection cannot
    /// disable a replacement installed after a release and re-acquire.
    func reject(ifLoaded matches: (Library) -> Bool) {
        let previous = lock.withLock { () -> Library? in
            guard let library = state.library, matches(library) else { return nil }
            return state.release(disable: true)
        }
        withExtendedLifetime(previous) {}
    }

    @discardableResult
    func release(disable: Bool = false) -> Bool {
        let previous = lock.withLock { state.release(disable: disable) }
        return previous != nil
    }
}

/// The Metal driver can accept a metallib, then refuse a specialized
/// function or pipeline made from it. Keep both diagnostics if compiling
/// and linking the source also fails.
struct GpuBuiltinRetryFailure: Error, CustomStringConvertible {
    let builtin: String
    let compiled: String

    var description: String { "\(compiled) (after builtin metallib failed: \(builtin))" }
}

/// A module can outlive every pipeline in a renderer, and several workers
/// may request it at once. Neither driver work nor object destruction runs
/// inside the cache lock. Only the exact record rejected by a pipeline may
/// quarantine a binary, so a delayed failure cannot poison a hot reload.
final class GpuShaderModuleCache<Key: Hashable, Library>: @unchecked Sendable {
    typealias Resolution = (library: Library, usedPrecompiled: Bool)

    private final class Record {
        let result: Resolution
        init(_ result: Resolution) { self.result = result }
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var entries: [Key: Record] = [:]
    private var refused: Set<Key> = []
    private let memory = GpuCpuMemory()
    private let entryBytes: Int
    var wgpuCpuLeasedBytes: Int { memory.bytes }

    init(entryBytes: Int = WGPU_CPU_SHADER_MODULE_BYTES) { self.entryBytes = entryBytes }

    private func syncMemory() {
        let storage = RenderHeapStorage.mapBytes(entries) + refused.capacity * MemoryLayout<Key>.stride
        memory.sync(backing: storage + entries.count * entryBytes)
    }

    private func record(for key: Key, load: (Bool) throws -> Resolution) throws -> Record {
        let start = lock.withLock { (entries[key], generation, !refused.contains(key)) }
        if let hit = start.0 { return hit }
        let candidate = try Record(load(start.2))
        let winner = lock.withLock {
            if let hit = entries[key] { return hit }
            if generation == start.1 {
                entries[key] = candidate
                syncMemory()
            }
            return candidate
        }
        withExtendedLifetime(candidate) {}
        return winner
    }

    func resolve(for key: Key, load: (Bool) throws -> Resolution) throws -> Resolution {
        try record(for: key, load: load).result
    }

    func makeState<Value>(
        for key: Key, load: (Bool) throws -> Resolution,
        onReject: (Library) -> Void = { _ in },
        build: (Library, Bool) throws -> Value
    ) throws -> Value {
        let first = try record(for: key, load: load)
        do {
            return try build(first.result.library, first.result.usedPrecompiled)
        } catch let binaryError where first.result.usedPrecompiled {
            let ticket: UInt64? = lock.withLock {
                guard entries[key] === first else { return nil }
                generation &+= 1
                entries[key] = nil
                refused.insert(key)
                syncMemory()
                return generation
            }
            do {
                if ticket != nil { onReject(first.result.library) }
                let fallback = try Record(load(false))
                if let ticket {
                    lock.withLock {
                        if generation == ticket, entries[key] == nil {
                            entries[key] = fallback
                            syncMemory()
                        }
                    }
                }
                return try build(fallback.result.library, fallback.result.usedPrecompiled)
            } catch {
                throw GpuBuiltinRetryFailure(builtin: String(describing: binaryError),
                                             compiled: String(describing: error))
            }
        }
    }

    func drop(where matches: (Key) -> Bool, forgetRefusals: Bool = false) {
        let retired = lock.withLock {
            generation &+= 1
            let old = entries
            entries = old.filter { !matches($0.key) }
            if forgetRefusals { refused = refused.filter { !matches($0) } }
            syncMemory()
            return old
        }
        withExtendedLifetime(retired) {}
    }
}
