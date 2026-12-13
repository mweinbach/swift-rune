#if canImport(CRuneGL) && (os(Linux) || os(Android) || os(Windows))
import Foundation

/// A Vulkan cache is a single opaque device blob. GLES exposes individual
/// linked programs, so the native equivalent stores them in a bounded
/// archive inside the same checked envelope.
final class GLProgramArchive {
    struct Binary: Equatable, Sendable {
        let format: UInt32
        let bytes: [UInt8]
    }

    private static let magic = Array("RUNEGLP1".utf8)
    private static let header = 12
    private static let entryHeader = 40
    private static let maxPrograms = 256
    private var entries: [[UInt8]: Binary] = [:]
    private var order: [[UInt8]] = []
    private(set) var byteCount = header
    private var payloadBytes = 0
    var retainedBytes: Int {
        // The key and its order entry share one backing buffer.
        payloadBytes + RenderHeapStorage.mapBytes(entries) + order.capacity * MemoryLayout<[UInt8]>.stride
    }
    var count: Int { entries.count }

    subscript(_ key: [UInt8]) -> Binary? { entries[key] }

    @discardableResult
    func remove(_ key: [UInt8]) -> Bool {
        guard let index = entries.index(forKey: key) else { return false }
        let (storedKey, prior) = entries.remove(at: index)
        payloadBytes -= storedKey.capacity + prior.bytes.capacity
        byteCount -= Self.entryHeader + prior.bytes.count
        order.removeAll { $0 == key }
        return true
    }

    @discardableResult
    func insert(_ binary: Binary, key: [UInt8]) -> Bool {
        guard key.count == 32, !binary.bytes.isEmpty,
              binary.bytes.count <= PipelineCache.maxBytes - Self.header - Self.entryHeader,
              entries[key] != binary else { return false }
        remove(key)
        let size = Self.entryHeader + binary.bytes.count
        while byteCount + size > PipelineCache.maxBytes || count >= Self.maxPrograms {
            guard let oldest = order.first else { return false }
            remove(oldest)
        }
        order.append(key)
        entries[key] = binary
        payloadBytes += key.capacity + binary.bytes.capacity
        byteCount += size
        return true
    }

    func encode() -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(byteCount)
        bytes.append(contentsOf: Self.magic)
        PipelineCache.append(UInt32(count), to: &bytes)
        for key in order {
            guard let binary = entries[key] else { continue }
            bytes.append(contentsOf: key)
            PipelineCache.append(binary.format, to: &bytes)
            PipelineCache.append(UInt32(binary.bytes.count), to: &bytes)
            bytes.append(contentsOf: binary.bytes)
        }
        return bytes
    }

    static func decode(_ bytes: [UInt8]) -> GLProgramArchive? {
        guard bytes.count >= header, bytes.count <= PipelineCache.maxBytes, bytes.starts(with: magic) else { return nil }
        func word(_ offset: Int) -> UInt32 {
            bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        let count = word(8)
        guard count <= maxPrograms else { return nil }
        let archive = GLProgramArchive()
        var cursor = header
        for _ in 0..<count {
            guard bytes.count - cursor >= entryHeader else { return nil }
            let key = Array(bytes[cursor..<(cursor + 32)])
            let format = word(cursor + 32)
            let length = word(cursor + 36)
            cursor += entryHeader
            guard length > 0, length <= bytes.count - cursor, archive[key] == nil else { return nil }
            let end = cursor + Int(length)
            let binary = Binary(format: format, bytes: Array(bytes[cursor..<end]))
            guard archive.insert(binary, key: key) else { return nil }
            cursor = end
        }
        return cursor == bytes.count ? archive : nil
    }
}

/// Per-device archive with separate storage and compilation lifetimes.
/// A release ticket remains valid only while no client has borrowed the
/// archive since the request. Disk I/O never runs under the archive lock.
final class GLDeviceProgramCache: @unchecked Sendable {
    typealias Binary = GLProgramArchive.Binary
    private let lock = NSLock()
    private let directory: URL
    private let key: [UInt8]
    private let policy: PipelineCache.PrunePolicy
    private var handle: PipelineCache.HandleState<GLProgramArchive>
    let coordinator: PipelineCache.SaveCoordinator
    private let memory = GpuCpuMemory()
    var wgpuCpuLeasedBytes: Int { memory.bytes }

    private func syncMemory() {
        if case let .open(archive) = handle {
            memory.sync(backing: archive.retainedBytes, archiveOpen: true, coordinator: true)
        } else {
            memory.sync(coordinator: true)
        }
    }

    init(directory: URL, key: [UInt8], policy: PipelineCache.PrunePolicy) {
        self.directory = directory
        self.key = key
        self.policy = policy
        let payload = PipelineCache.read(directory.appendingPathComponent(PipelineCache.filename(key)), expectedKey: key)
        let archive = payload.flatMap { GLProgramArchive.decode($0.bytes) }
        handle = .open(archive ?? GLProgramArchive())
        coordinator = PipelineCache.SaveCoordinator(initialHash: archive == nil ? nil : payload?.hash)
        syncMemory()
    }

    func matchesDevice(_ other: [UInt8]) -> Bool { key == other }

    var isOpen: Bool {
        lock.withLock {
            if case .open = handle { return true }
            return false
        }
    }

    /// A successful lookup and a miss both own a borrow until finish.
    func begin(_ program: [UInt8]) -> Binary? {
        while true {
            lock.lock()
            if case .use(let archive, _) = handle.step(.acquire) {
                coordinator.beginBorrow()
                let result = archive[program]
                lock.unlock()
                return result
            }
            let generation = coordinator.reopenGeneration
            lock.unlock()

            let file = directory.appendingPathComponent(PipelineCache.filename(key))
            let payload = PipelineCache.read(file, expectedKey: key)
            let loaded = payload.flatMap { GLProgramArchive.decode($0.bytes) }
            let fresh = loaded ?? GLProgramArchive()
            lock.lock()
            let stale = generation != coordinator.reopenGeneration
            let effect = handle.step(.installReopened(fresh, stale: stale))
            if case .use(let archive, let discard) = effect {
                if discard == nil {
                    syncMemory()
                    coordinator.noteReopened(loadedHash: loaded == nil ? nil : payload?.hash,
                                             expectedGeneration: generation, external: false)
                } else {
                    coordinator.beginBorrow()
                }
                let result = archive[program]
                lock.unlock()
                return result
            }
            lock.unlock()
        }
    }

    func finish(_ program: [UInt8], binary: Binary?, invalid: Bool) {
        let dirty = lock.withLock {
            defer { coordinator.endBorrow() }
            guard case .open(let archive) = handle else { return false }
            var changed = invalid && archive.remove(program)
            if let binary, archive.insert(binary, key: program) { changed = true }
            if changed {
                coordinator.markDirty()
                syncMemory()
            }
            return changed
        }
        if dirty { flush() }
    }

    func requestRelease() {
        lock.lock()
        switch coordinator.requestRelease() {
        case .releaseNow:
            let effect = handle.step(.release(canReleaseNow: true))
            syncMemory()
            lock.unlock()
            withExtendedLifetime(effect) {}
        case .flushThenRelease(let ticket):
            lock.unlock()
            flush(ticket: ticket)
        case .pinned, .deferredToSave, .shuttingDown:
            lock.unlock()
        }
    }

    private func release(ticket: UInt64) {
        lock.lock()
        let effect = coordinator.canRelease(ticket) ? handle.step(.saveDrained) : .noop
        syncMemory()
        lock.unlock()
        withExtendedLifetime(effect) {}
    }

    // A previous save may have been in flight when a compositor finished its
    // program. The coordinator skips this request if that save covered it.
    func notePipelineCompiled() { flush() }

    private func flush(ticket: UInt64? = nil) {
        switch coordinator.tryBeginSpawn(ticket: ticket) {
        case .alreadyClean(let ticket): release(ticket: ticket)
        case .skip: return
        case .start(let generation, let previous):
            let worker = PipelineCache.Worker { [self] in
                previous?.join()
                writeUntilClean(generation)
            }
            switch coordinator.finishSpawn(worker) {
            case .done: break
            case .release(let ticket): release(ticket: ticket)
            case .respawn(let ticket): flush(ticket: ticket)
            }
        }
    }

    private func writeUntilClean(_ initial: UInt64) {
        var generation = initial
        while true {
            let snapshot: [UInt8]? = lock.withLock {
                guard case .open(let archive) = handle else { return nil }
                return archive.encode()
            }
            guard let snapshot else { coordinator.abortFlush(); return }
            let outcome = PipelineCache.sync(
                directory: directory, key: key, bytes: snapshot, policy: policy, coordinator: coordinator)
            switch coordinator.finishStep(generation: generation, outcome: outcome) {
            case .again(let next): generation = next
            case .done(let ticket):
                if let ticket { release(ticket: ticket) }
                return
            }
        }
    }
}
#endif
