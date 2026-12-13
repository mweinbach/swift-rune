import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Shared buffers can be updated while prior draws still read their original
/// contents. A read pins one allocation. A GPU write pins the store itself,
/// since copying a stale CPU snapshot would discard the pending GPU result.
public final class MetalBufferStore: @unchecked Sendable {
    public static let spareLimit = 2
    public static let historyLimit = 256
    public static let spareIdleCooldown: Double = 2

    fileprivate final class Allocation {
        let bytes: UnsafeMutableRawPointer
        let uses = MetalResourceUseCounter()
        #if canImport(Metal)
        let buffer: MTLBuffer?
        #endif

        init?(length: Int) {
            guard let pointer = calloc(max(length, 1), 1) else { return nil }
            bytes = pointer
            #if canImport(Metal)
            buffer = nil
            #endif
        }

        #if canImport(Metal)
        init?(device: MTLDevice, length: Int, label: String?) {
            guard length <= device.maxBufferLength,
                  let buffer = device.makeBuffer(length: max(4, length), options: .storageModeShared)
            else { return nil }
            buffer.label = label
            self.buffer = buffer
            bytes = buffer.contents()
        }
        #endif

        deinit {
            #if canImport(Metal)
            if buffer != nil { return }
            #endif
            free(bytes)
        }
    }

    public final class Snapshot: @unchecked Sendable {
        private let allocation: Allocation
        public let generation: UInt64
        public let range: Range<Int>

        fileprivate init(_ allocation: Allocation, generation: UInt64, range: Range<Int>) {
            allocation.uses.increment()
            self.allocation = allocation
            self.generation = generation
            self.range = range
        }

        deinit { allocation.uses.decrement() }

        public func withUnsafeBytes<T>(_ read: (UnsafeRawBufferPointer) throws -> T) rethrows -> T {
            try withExtendedLifetime(self) {
                try read(.init(start: allocation.bytes.advanced(by: range.lowerBound), count: range.count))
            }
        }

        public var bytes: [UInt8] { withUnsafeBytes { Array($0) } }
        public var uses: MetalResourceUseCounter { allocation.uses }

        #if canImport(Metal)
        public var metalBuffer: MTLBuffer? { allocation.buffer }
        #endif
    }

    private struct Spare {
        let allocation: Allocation
        let version: UInt64
    }

    /// Fixed-depth circular history. A swap only replays changed islands the
    /// destination allocation missed, subtracting the new write from each.
    struct WriteHistory {
        private struct Span {
            let version: UInt64
            let range: Range<Int>
        }

        private var log: [Span] = []
        private var start = 0

        mutating func reset() {
            log.removeAll(keepingCapacity: true)
            start = 0
        }

        mutating func record(version: UInt64, range: Range<Int>) {
            let span = Span(version: version, range: range)
            if log.count < MetalBufferStore.historyLimit {
                log.append(span)
            } else {
                log[start] = span
                start = (start + 1) % MetalBufferStore.historyLimit
            }
        }

        func forEachCopy(writes: UInt64, held: UInt64, size: Int, replacing incoming: Range<Int>,
                         _ copy: (Range<Int>) -> Void) {
            guard size > 0 else { return }
            func emit(_ span: Range<Int>) {
                if incoming.isEmpty || !span.overlaps(incoming) {
                    copy(span)
                } else {
                    if span.lowerBound < incoming.lowerBound { copy(span.lowerBound..<incoming.lowerBound) }
                    if span.upperBound > incoming.upperBound { copy(incoming.upperBound..<span.upperBound) }
                }
            }
            // A new allocation, or one not covered by the history, needs the
            // previous contents everywhere outside the new write.
            if held == .max { emit(0..<size); return }
            guard held < writes else { return }
            guard !log.isEmpty, log[start].version <= held + 1 else {
                emit(0..<size)
                return
            }
            withUnsafeTemporaryAllocation(of: Range<Int>.self, capacity: log.count) { storage in
                guard let base = storage.baseAddress else { return }
                var count = 0
                defer { base.deinitialize(count: count) }
                for i in (0..<log.count).reversed() {
                    let span = log[(start + i) % log.count]
                    if span.version <= held { break }
                    guard !span.range.isEmpty else { continue }
                    base.advanced(by: count).initialize(to: span.range)
                    count += 1
                }
                guard count != 0 else { return }
                var spans = UnsafeMutableBufferPointer(start: base, count: count)
                spans.sort { $0.lowerBound < $1.lowerBound }
                var combined = spans[0]
                for i in 1..<count {
                    let span = spans[i]
                    if span.lowerBound <= combined.upperBound {
                        combined = combined.lowerBound..<max(combined.upperBound, span.upperBound)
                    } else {
                        emit(combined)
                        combined = span
                    }
                }
                emit(combined)
            }
        }
    }

    public let size: Int
    public let usage: GpuBufferUsage
    private let lock = NSLock()
    private let allocate: () -> Allocation?
    private var current: Allocation
    private var spares: [Spare] = []
    private var writes: UInt64 = 0
    private var history = WriteHistory()
    private var lastSwap: Double?
    private var swaps: UInt64 = 0
    private var copied: UInt64 = 0
    private var pinned = false

    private init(size: Int, usage: GpuBufferUsage, allocate: @escaping () -> Allocation?) throws {
        guard size >= 0 else { throw MetalWriteCheck.WriteError.outOfBounds }
        guard let storage = allocate() else {
            throw GpuCapturedError.outOfMemory("Could not allocate a \(size)-byte shared buffer")
        }
        self.size = size
        self.usage = usage
        self.allocate = allocate
        current = storage
    }

    /// Portable storage has the same update, mapping and retirement semantics
    /// as Metal storage. It can also serve a CPU producer before device setup.
    public convenience init(size: Int, usage: GpuBufferUsage) throws {
        try self.init(size: size, usage: usage) { Allocation(length: size) }
    }

    #if canImport(Metal)
    public convenience init(device: MTLDevice, size: Int, usage: GpuBufferUsage, label: String? = nil) throws {
        try self.init(size: size, usage: usage) { Allocation(device: device, length: size, label: label) }
    }

    var metalBuffer: MTLBuffer? { lock.withLock { current.buffer } }
    #endif

    public var isPinned: Bool { lock.withLock { pinned } }
    public var generation: UInt64 { lock.withLock { swaps } }
    public var spareCount: Int { lock.withLock { spares.count } }
    public var bytesCopied: UInt64 { lock.withLock { copied } }

    /// Once an encoder can write to the resource, future writes that would
    /// race with it must be staged and ordered on the command queue.
    public func pinForGPUWrite() { lock.withLock { pinned = true } }

    public func snapshot() -> Snapshot {
        lock.withLock { Snapshot(current, generation: swaps, range: 0..<size) }
    }

    public func mappedRange(offset: UInt64 = 0, length: UInt64? = nil) throws -> Snapshot {
        guard offset <= UInt64(size) else { throw MetalWriteCheck.WriteError.outOfBounds }
        let available = UInt64(size) - offset
        let count = length ?? available
        guard count <= available else { throw MetalWriteCheck.WriteError.outOfBounds }
        let range = Int(offset)..<(Int(offset) + Int(count))
        return lock.withLock { Snapshot(current, generation: swaps, range: range) }
    }

    /// A false result asks the caller to stage the upload. Failed writes
    /// leave the current allocation and its history unchanged.
    @discardableResult
    public func writeAhead(offset: UInt64, bytes: [UInt8], retiring queue: MetalCommandRetirementQueue,
                           maySwap: Bool = true, now: Double? = nil) throws -> Bool {
        try bytes.withUnsafeBytes {
            try writeAhead(offset: offset, bytes: $0, retiring: queue, maySwap: maySwap, now: now)
        }
    }

    @discardableResult
    public func writeAhead(offset: UInt64, bytes: UnsafeRawBufferPointer, retiring queue: MetalCommandRetirementQueue,
                           maySwap: Bool = true, now: Double? = nil) throws -> Bool {
        try MetalWriteCheck.checkWriteBuffer(buffer: .init(size: UInt64(size), usage: usage),
                                             offset: offset, len: UInt64(bytes.count)).get()
        guard !bytes.isEmpty, let base = bytes.baseAddress else { return true }
        let range = Int(offset)..<(Int(offset) + bytes.count)
        if lock.withLock({ writeIfIdle(range, source: base) }) { return true }
        // Reaping performs no application callbacks and never runs under the
        // store lock. A completion may make the original buffer reusable.
        _ = queue.reap()
        let swapped = lock.withLock { () -> Bool? in
            if writeIfIdle(range, source: base) { return false }
            guard !pinned, maySwap else { return nil }
            let next: Allocation
            let held: UInt64
            if let index = spares.firstIndex(where: { $0.allocation.uses.activeCount == 0 }) {
                let spare = spares.remove(at: index)
                next = spare.allocation
                held = spare.version
            } else {
                guard let fresh = allocate() else { return nil }
                next = fresh
                held = .max
            }
            // Only restore the hull of writes missed by this spare, excluding
            // any bytes about to be replaced. Unchanged edges remain intact.
            history.forEachCopy(writes: writes, held: held, size: size, replacing: range) { missed in
                let start = missed.lowerBound
                next.bytes.advanced(by: start).copyMemory(
                    from: current.bytes.advanced(by: start), byteCount: missed.count)
                copied &+= UInt64(missed.count)
            }
            spares.append(.init(allocation: current, version: writes))
            if spares.count > Self.spareLimit { spares.removeFirst() }
            current = next
            lastSwap = now ?? RuneExecutionContext.hostUptime
            swaps &+= 1
            write(range, source: base)
            return true
        }
        guard let swapped else { return false }
        if swapped { queue.registerSpareStore(self) }
        return true
    }

    private func writeIfIdle(_ range: Range<Int>, source: UnsafeRawPointer) -> Bool {
        guard current.uses.activeCount == 0 else { return false }
        write(range, source: source)
        return true
    }

    private func write(_ range: Range<Int>, source: UnsafeRawPointer) {
        current.bytes.advanced(by: range.lowerBound).copyMemory(from: source, byteCount: range.count)
        if writes == .max {
            writes = 0
            history.reset()
            spares.removeAll(keepingCapacity: true)
        }
        writes += 1
        history.record(version: writes, range: range)
    }

    /// Returns the number of spare allocations retained after the sweep.
    @discardableResult
    public func trimIdleSpares(now: Double? = nil, force: Bool = false) -> Int {
        lock.withLock {
            let elapsed = (now ?? RuneExecutionContext.hostUptime) - (lastSwap ?? -.infinity)
            if force || elapsed >= Self.spareIdleCooldown {
                spares.removeAll { $0.allocation.uses.activeCount == 0 }
            }
            if spares.isEmpty { lastSwap = nil }
            return spares.count
        }
    }
}

/// Weak links keep the queue from extending the lifetime of a dropped store.
final class MetalSpareStoreList: @unchecked Sendable {
    private final class WeakStore {
        weak var value: MetalBufferStore?
        init(_ value: MetalBufferStore) { self.value = value }
    }

    private let lock = NSLock()
    private var stores: [ObjectIdentifier: WeakStore] = [:]

    func register(_ store: MetalBufferStore) {
        lock.withLock {
            let key = ObjectIdentifier(store)
            if stores[key]?.value == nil { stores[key] = WeakStore(store) }
        }
    }

    func trim(now: Double?, force: Bool) -> Int {
        lock.withLock {
            var count = 0
            stores = stores.filter { _, reference in
                guard let store = reference.value else { return false }
                let retained = store.trimIdleSpares(now: now, force: force)
                count += retained
                return retained > 0
            }
            return count
        }
    }
}
