import Foundation

/// An aggregated allocation call site tracked by `AllocTracker`.
///
/// Mirrors upstream `procwatch::alloc::sites::AllocSite`.
public struct AllocSite: Sendable, Equatable, Hashable, Codable {
    public let hash: UInt64
    public let frames: [UInt64]
    public var liveBytes: Int64
    public var liveBlocks: Int64
    public var sampledBytes: UInt64

    public init(
        hash: UInt64,
        frames: [UInt64],
        liveBytes: Int64 = 0,
        liveBlocks: Int64 = 0,
        sampledBytes: UInt64 = 0
    ) {
        self.hash = hash
        self.frames = frames
        self.liveBytes = liveBytes
        self.liveBlocks = liveBlocks
        self.sampledBytes = sampledBytes
    }
}

/// A custom memory section contributed beside allocation sites (`procwatch::alloc::sites::contribute`).
public struct AllocSiteSection: Sendable, Equatable, Codable {
    public let name: String
    public let report: String

    public init(name: String, report: String) {
        self.name = name
        self.report = report
    }
}

/// Point-in-time snapshot of live allocation sites sorted by descending live bytes.
public struct AllocSiteSnapshot: Sendable, Equatable, Codable {
    public let intervalBytes: Int
    public let droppedCount: UInt64
    public let totalLiveBytes: Int64
    public let totalLiveBlocks: Int64
    public let topSites: [AllocSite]
    public let sections: [AllocSiteSection]

    public init(
        intervalBytes: Int,
        droppedCount: UInt64,
        totalLiveBytes: Int64,
        totalLiveBlocks: Int64,
        topSites: [AllocSite],
        sections: [AllocSiteSection] = []
    ) {
        self.intervalBytes = intervalBytes
        self.droppedCount = droppedCount
        self.totalLiveBytes = totalLiveBytes
        self.totalLiveBlocks = totalLiveBlocks
        self.topSites = topSites
        self.sections = sections
    }

    /// Formats a human-readable top-sites summary.
    public func formattedReport() -> String {
        var lines: [String] = [
            String(
                format: "AllocSiteSnapshot(interval: %d B, live: %lld B across %lld blocks, dropped: %llu)",
                intervalBytes,
                totalLiveBytes,
                totalLiveBlocks,
                droppedCount
            )
        ]
        for (index, site) in topSites.enumerated() {
            let framesText = site.frames.map { String(format: "0x%llx", $0) }.joined(separator: " <- ")
            lines.append(
                String(
                    format: "#%d hash=0x%016llx live=%lld B (%lld blocks) sampled=%llu B [%@]",
                    index + 1,
                    site.hash,
                    site.liveBytes,
                    site.liveBlocks,
                    site.sampledBytes,
                    framesText
                )
            )
        }
        for section in sections where !section.report.isEmpty {
            lines.append("section \(section.name)")
            lines.append(section.report)
        }
        return lines.joined(separator: "\n")
    }
}

/// Thread-safe allocation site tracker using byte-interval sampling and live pointer accounting.
///
/// Mirrors upstream `procwatch::alloc::sites` (`AllocTracker`, `SiteTable`, `PtrMap`).
public final class AllocTracker: @unchecked Sendable {
    public static let shared = AllocTracker()
    public static let defaultInterval: Int = 32 << 10
    public static let defaultMaxSites: Int = 1 << 13
    public static let defaultMaxFrames: Int = 28

    /// Registers a named memory section reporter included in every snapshot dump (`procwatch::alloc::sites::contribute`).
    public static func contribute(_ name: String, report: @escaping @Sendable () throws -> String) {
        shared.contribute(name, report: report)
    }

    private struct LiveRecord {
        let siteHash: UInt64
        let size: Int64
    }

    private let lock = NSLock()
    private let sectionsLock = NSLock()
    private let intervalBytes: Int
    private let maxSites: Int
    private let maxFrames: Int

    private var sites: [UInt64: AllocSite] = [:]
    private var livePointers: [UInt64: LiveRecord] = [:]
    private var contributedSections: [(name: String, report: @Sendable () throws -> String)] = []
    private var countdownBytes: Int
    private var droppedCount: UInt64 = 0
    private var totalLiveBytes: Int64 = 0
    private var totalLiveBlocks: Int64 = 0

    public init(
        intervalBytes: Int = AllocTracker.defaultInterval,
        maxSites: Int = AllocTracker.defaultMaxSites,
        maxFrames: Int = AllocTracker.defaultMaxFrames
    ) {
        let clampedInterval = max(1, intervalBytes)
        self.intervalBytes = clampedInterval
        self.maxSites = max(1, maxSites)
        self.maxFrames = max(1, maxFrames)
        self.countdownBytes = clampedInterval
    }

    /// Computes FNV-1a 64-bit hash for a call-stack frame list.
    public static func hashFrames(_ frames: [UInt64]) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for addr in frames {
            h ^= addr
            h &*= 0x100000001b3
        }
        return h == 0 ? 1 : h
    }

    /// Records an allocation for `pointer` of `size` bytes.
    ///
    /// When `frames` is `nil`, samples share an unattributed site on WASI. Native hosts capture the call stack.
    /// Sampling is triggered whenever accumulated allocated bytes cross `intervalBytes` (or immediately for
    /// allocations >= `intervalBytes`).
    @discardableResult
    public func recordAllocation(pointer: UInt64, size: Int, frames: [UInt64]? = nil) -> Bool {
        guard pointer != 0, size > 0 else { return false }
        guard let _inside = AllocSiteInsideGuard.enter() else { return false }

        lock.lock()
        countdownBytes -= size
        if countdownBytes > 0 {
            lock.unlock()
            return false
        }
        while countdownBytes <= 0 {
            countdownBytes += intervalBytes
        }
        lock.unlock()

        let capturedFrames: [UInt64]
        if let frames {
            capturedFrames = Array(frames.prefix(maxFrames))
        } else {
            #if os(WASI)
            capturedFrames = []
            #else
            capturedFrames = Array(
                Thread.callStackReturnAddresses.dropFirst(1).prefix(maxFrames).map { $0.uint64Value }
            )
            #endif
        }

        let hash = Self.hashFrames(capturedFrames)

        lock.lock()
        defer { lock.unlock() }

        // If the same pointer is re-recorded before free, retire the previous live record first.
        if let previous = livePointers.removeValue(forKey: pointer) {
            totalLiveBytes -= previous.size
            totalLiveBlocks -= 1
            if var prevSite = sites[previous.siteHash] {
                prevSite.liveBytes -= previous.size
                prevSite.liveBlocks -= 1
                sites[previous.siteHash] = prevSite
            }
        }

        if sites[hash] == nil, sites.count >= maxSites {
            droppedCount += 1
            return false
        }

        var site = sites[hash] ?? AllocSite(hash: hash, frames: capturedFrames)
        let size64 = Int64(size)
        site.liveBytes += size64
        site.liveBlocks += 1
        site.sampledBytes += UInt64(size)
        sites[hash] = site

        livePointers[pointer] = LiveRecord(siteHash: hash, size: size64)
        totalLiveBytes += size64
        totalLiveBlocks += 1
        _ = consume _inside
        return true
    }

    /// Records a deallocation for `pointer`, decrementing live bytes and block count if tracked.
    @discardableResult
    public func recordFree(pointer: UInt64) -> Bool {
        guard pointer != 0, !AllocSiteSampler.isThreadInside else { return false }

        lock.lock()
        defer { lock.unlock() }

        guard let record = livePointers.removeValue(forKey: pointer) else {
            return false
        }
        totalLiveBytes -= record.size
        totalLiveBlocks -= 1

        if var site = sites[record.siteHash] {
            site.liveBytes -= record.size
            site.liveBlocks -= 1
            sites[record.siteHash] = site
        }
        return true
    }

    /// Registers a named memory section reporter included in snapshot dumps (`procwatch::alloc::sites::contribute`).
    public func contribute(_ name: String, report: @escaping @Sendable () throws -> String) {
        sectionsLock.lock()
        contributedSections.append((name: name, report: report))
        sectionsLock.unlock()
    }

    /// Names of contributed sections currently queued, in registration order.
    internal var contributedSectionNames: [String] {
        sectionsLock.lock()
        defer { sectionsLock.unlock() }
        return contributedSections.map(\.name)
    }

    /// Runs every contributed section once outside the section lock (`procwatch::alloc::sites::run_sections`).
    ///
    /// Taken out of the table before running and restored in `defer` ahead of anything contributed
    /// while the dump ran: a section that throws leaves subsequent sections and the table intact,
    /// and a section that calls `contribute` queues its addition for the next dump without
    /// deadlocking or extending the current pass.
    internal func runContributedSections() -> [AllocSiteSection] {
        sectionsLock.lock()
        var taken = contributedSections
        contributedSections.removeAll(keepingCapacity: true)
        sectionsLock.unlock()

        defer {
            sectionsLock.lock()
            let added = contributedSections
            taken.append(contentsOf: added)
            contributedSections = taken
            sectionsLock.unlock()
        }

        var resolved: [AllocSiteSection] = []
        resolved.reserveCapacity(taken.count)
        for entry in taken {
            let text: String
            do {
                text = try entry.report()
            } catch {
                text = "(panicked)\n"
            }
            resolved.append(AllocSiteSection(name: entry.name, report: text))
        }
        return resolved
    }

    /// Appends every contributed section into `out` under `section <name>` (`sites.rs::run_sections`).
    internal func formatContributedSections(into out: inout String) {
        for section in runContributedSections() {
            out += "section \(section.name)\n"
            out += section.report
        }
    }

    /// Returns a snapshot of the top `limit` allocation sites sorted by descending live bytes (then sampled bytes).
    public func snapshot(top limit: Int = 32) -> AllocSiteSnapshot {
        lock.lock()
        let activeSites = sites.values
            .filter { $0.liveBytes > 0 || $0.liveBlocks > 0 || $0.sampledBytes > 0 }
            .sorted { lhs, rhs in
                if lhs.liveBytes != rhs.liveBytes {
                    return lhs.liveBytes > rhs.liveBytes
                }
                if lhs.sampledBytes != rhs.sampledBytes {
                    return lhs.sampledBytes > rhs.sampledBytes
                }
                return lhs.hash < rhs.hash
            }
        let limited = Array(activeSites.prefix(max(0, limit)))
        let bytes = totalLiveBytes
        let blocks = totalLiveBlocks
        let dropped = droppedCount
        lock.unlock()

        let resolvedSections = runContributedSections()
        return AllocSiteSnapshot(
            intervalBytes: intervalBytes,
            droppedCount: dropped,
            totalLiveBytes: bytes,
            totalLiveBlocks: blocks,
            topSites: limited,
            sections: resolvedSections
        )
    }

    /// Clears all tracked sites, live pointers, contributed sections, and counters.
    public func reset() {
        lock.lock()
        sites.removeAll()
        livePointers.removeAll()
        countdownBytes = intervalBytes
        droppedCount = 0
        totalLiveBytes = 0
        totalLiveBlocks = 0
        lock.unlock()

        sectionsLock.lock()
        contributedSections.removeAll()
        sectionsLock.unlock()
    }
}

// MARK: - Upstream procwatch::alloc::sites Sampler & Re-entrancy Guard

/// System callbacks invoked by `AllocSiteSampler` (`crates/procwatch/src/alloc/sites.rs::Host`).
///
/// `zeroed` and `release` run under the sampler's lock and must not allocate; `capture` and
/// `startDumper` run outside the lock with the thread marked `AllocSiteInsideGuard`, so any
/// nested allocations pass through unsampled.
public protocol AllocSiteHost {
    func capture(into frames: inout [UInt]) throws -> Int
    /// Returns a fresh zeroed read-write region of `size` bytes, or `nil`.
    func zeroed(size: Int) -> UnsafeMutableRawPointer?
    /// Releases a region previously allocated by `zeroed(size:)`.
    func release(region: UnsafeMutableRawPointer, size: Int)
    func startDumper()
}

/// Marks the current thread as inside the allocation-site sampler until destroyed (including on
/// thrown errors), preventing nested sampling or lock re-entry (`procwatch::alloc::sites::Inside`).
public struct AllocSiteInsideGuard: ~Copyable {
    private init() {}

    /// Enters the sampler on the current thread. Returns `nil` when this thread is already marked
    /// inside (leaving the outer mark intact).
    public static func enter() -> AllocSiteInsideGuard? {
        if AllocSiteSampler.swapThreadInside(true) {
            return nil
        }
        return AllocSiteInsideGuard()
    }

    deinit {
        AllocSiteSampler.setThreadInside(false)
    }
}

/// Open-addressed allocation-site sampler matching `crates/procwatch/src/alloc/sites.rs::Sampler`.
///
/// Marks the calling thread inside before stack capture, releases the site-table region if live
/// table allocation fails, and starts the dumper only after releasing the table lock.
public final class AllocSiteSampler: @unchecked Sendable {
    /// One sample per this many bytes asked for (`INTERVAL = 32 << 10`).
    public static let interval: Int = 32 << 10
    public static let framesCount: Int = 28
    public static let sitesCapacity: Int = 1 << 13
    public static let liveCapacity: Int = 1 << 16
    public static let filterBits: Int = 1 << 22
    /// Fibonacci hashing multiplier at this pointer width (`GOLDEN`).
    public static let golden: UInt = UInt(truncatingIfNeeded: UInt64(0x9E37_79B9_7F4A_7C15) >> (64 - UInt.bitWidth))

    public struct SiteEntry: Sendable {
        public var hash: UInt64 = 0
        public var liveBytes: Int64 = 0
        public var liveBlocks: Int64 = 0
        public var sampledBytes: UInt64 = 0
        public var frames: (
            UInt, UInt, UInt, UInt, UInt, UInt, UInt,
            UInt, UInt, UInt, UInt, UInt, UInt, UInt,
            UInt, UInt, UInt, UInt, UInt, UInt, UInt,
            UInt, UInt, UInt, UInt, UInt, UInt, UInt
        ) = (
            0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0
        )
        public var depth: UInt8 = 0

        public mutating func setFrames(_ list: [UInt]) {
            let count = min(list.count, AllocSiteSampler.framesCount)
            depth = UInt8(count)
            withUnsafeMutablePointer(to: &frames) { ptr in
                ptr.withMemoryRebound(to: UInt.self, capacity: AllocSiteSampler.framesCount) { buf in
                    for i in 0..<count {
                        buf[i] = list[i]
                    }
                }
            }
        }
    }

    public struct LiveEntry: Sendable, Equatable {
        public var ptr: UInt = 0
        public var site: UInt32 = 0
        public var weight: Int = 0
    }

    private struct Tables {
        var sites: UnsafeMutablePointer<SiteEntry>?
        var live: UnsafeMutablePointer<LiveEntry>?
        var usedSites: Int = 0
    }

    #if os(WASI)
    private final class ThreadLocalBox: @unchecked Sendable {
        var inside = false
        var until = AllocSiteSampler.interval
    }
    private static let wasiTLS = ThreadLocalBox()
    #else
    private static let insideKey = "dev.rune.procwatch.allocSites.inside"
    private static let untilKey = "dev.rune.procwatch.allocSites.until"
    #endif

    private let tableLock = NSLock()
    private let stateLock = NSLock()
    private var _isLocked = false
    private var _isReady = false
    private var _dropped: UInt64 = 0
    private var tables = Tables()
    private var filter: [UInt64]

    public init() {
        self.filter = [UInt64](repeating: 0, count: Self.filterBits / 64)
    }

    public var isLocked: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isLocked
    }

    public var isReady: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isReady
    }

    public var droppedCount: UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _dropped
    }

    public static var isThreadInside: Bool {
        #if os(WASI)
        return wasiTLS.inside
        #else
        return (Thread.current.threadDictionary[insideKey] as? Bool) ?? false
        #endif
    }

    static func setThreadInside(_ value: Bool) {
        #if os(WASI)
        wasiTLS.inside = value
        #else
        Thread.current.threadDictionary[insideKey] = value
        #endif
    }

    static func swapThreadInside(_ newValue: Bool) -> Bool {
        #if os(WASI)
        let prev = wasiTLS.inside
        wasiTLS.inside = newValue
        return prev
        #else
        let dict = Thread.current.threadDictionary
        let prev = (dict[insideKey] as? Bool) ?? false
        dict[insideKey] = newValue
        return prev
        #endif
    }

    /// Returns the weight to sample a request of `size` bytes with when this thread is due a sample.
    public static func due(_ size: Int) -> Int? {
        guard size >= 0 else { return nil }
        if size >= interval {
            return size
        }
        #if os(WASI)
        let left = wasiTLS.until - size
        if left > 0 {
            wasiTLS.until = left
            return nil
        }
        wasiTLS.until = left + interval
        return interval
        #else
        let dict = Thread.current.threadDictionary
        let current = (dict[untilKey] as? Int) ?? interval
        let left = current - size
        if left > 0 {
            dict[untilKey] = left
            return nil
        }
        dict[untilKey] = left + interval
        return interval
        #endif
    }

    public static func filterBit(_ ptr: UInt) -> (word: Int, bit: UInt64) {
        let shift = UInt.bitWidth - filterBits.trailingZeroBitCount
        let h = ((ptr >> 4) &* golden) >> shift
        return (Int(h / 64), UInt64(1) << UInt64(h % 64))
    }

    public static func liveSlot(_ ptr: UInt) -> Int {
        Int(((ptr >> 4) &* golden) & UInt(liveCapacity - 1))
    }

    public static func siteHash(_ frames: [UInt]) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for f in frames {
            h = (h ^ UInt64(f)) &* 0x100_0000_01b3
        }
        return h | 1
    }

    /// Runs `body` on this thread without sampling what it allocates or frees (`unsampled`).
    public static func unsampled<T>(_ body: () throws -> T) rethrows -> T {
        let _inside = AllocSiteInsideGuard.enter()
        let result = try body()
        _ = consume _inside
        return result
    }

    private func lock() {
        tableLock.lock()
        stateLock.lock()
        _isLocked = true
        stateLock.unlock()
    }

    private func unlock() {
        stateLock.lock()
        _isLocked = false
        stateLock.unlock()
        tableLock.unlock()
    }

    /// A failed capture or visitor must never leave the sampler locked.
    func withSamplerLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }

    /// Reserve outside the critical section, then retry if another thread
    /// populated enough sites to exhaust the scratch capacity.
    func collectLiveSites() -> [SiteEntry] {
        guard isReady else { return [] }
        var capacity = min(withSamplerLock { tables.usedSites } + 64, Self.sitesCapacity)
        var output: [SiteEntry] = []
        while true {
            output.removeAll(keepingCapacity: true)
            output.reserveCapacity(capacity)
            let needed = withSamplerLock {
                guard let sites = tables.sites else { return 0 }
                var count = 0
                for index in 0..<Self.sitesCapacity {
                    let site = sites[index]
                    guard site.hash != 0, site.liveBytes != 0 else { continue }
                    count += 1
                    if output.count < capacity { output.append(site) }
                }
                return count
            }
            if needed <= output.count || capacity == Self.sitesCapacity { return output }
            capacity = min(needed + 64, Self.sitesCapacity)
        }
    }

    private func filterBitIsSet(word: Int, bit: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (filter[word] & bit) != 0
    }

    private func setFilterBit(word: Int, bit: UInt64) {
        stateLock.lock()
        filter[word] |= bit
        stateLock.unlock()
    }

    private func incrementDropped() {
        stateLock.lock()
        _dropped &+= 1
        stateLock.unlock()
    }

    /// Records a newly allocated block of `size` bytes at `pointer`.
    public func allocated<H: AllocSiteHost>(host: H, pointer ptr: UInt, size: Int) throws {
        guard ptr > 1 else { return }
        guard let weight = Self.due(size) else { return }
        guard let _inside = AllocSiteInsideGuard.enter() else { return }
        var frames = [UInt](repeating: 0, count: Self.framesCount)
        let depth = max(0, min(try host.capture(into: &frames), Self.framesCount))
        let captured = Array(frames.prefix(depth))
        let made = withSamplerLock {
            recordUnlocked(host: host, ptr: ptr, weight: weight, frames: captured)
        }
        // After unlocking: a thread's start allocates, and the lock is not reentrant.
        if made {
            host.startDumper()
        }
        _ = consume _inside
    }

    /// Records that the block at `pointer` was freed.
    public func freed(pointer ptr: UInt) {
        guard ptr > 1 else { return }
        let (word, bit) = Self.filterBit(ptr)
        if Self.isThreadInside || !filterBitIsSet(word: word, bit: bit) {
            return
        }
        withSamplerLock { forgetUnlocked(ptr: ptr) }
    }

    /// Returns all currently live sampled blocks as `(pointer, weight, siteLiveBytes)`.
    public func liveSamples() -> [(pointer: UInt, weight: Int, siteLiveBytes: Int64)] {
        lock()
        defer { unlock() }
        guard let sitesPtr = tables.sites, let livePtr = tables.live else {
            return []
        }
        var out: [(pointer: UInt, weight: Int, siteLiveBytes: Int64)] = []
        for j in 0..<Self.liveCapacity {
            let entry = livePtr[j]
            if entry.ptr > 1 {
                let liveBytes = sitesPtr[Int(entry.site)].liveBytes
                out.append((pointer: entry.ptr, weight: entry.weight, siteLiveBytes: liveBytes))
            }
        }
        return out
    }

    private func recordUnlocked<H: AllocSiteHost>(
        host: H,
        ptr: UInt,
        weight: Int,
        frames: [UInt]
    ) -> Bool {
        let made = (tables.sites == nil)
        if made {
            let sitesSize = Self.sitesCapacity * MemoryLayout<SiteEntry>.stride
            guard let sitesRaw = host.zeroed(size: sitesSize) else {
                return false
            }
            let liveSize = Self.liveCapacity * MemoryLayout<LiveEntry>.stride
            guard let liveRaw = host.zeroed(size: liveSize) else {
                host.release(region: sitesRaw, size: sitesSize)
                return false
            }
            tables.sites = sitesRaw.bindMemory(to: SiteEntry.self, capacity: Self.sitesCapacity)
            tables.live = liveRaw.bindMemory(to: LiveEntry.self, capacity: Self.liveCapacity)
            stateLock.lock()
            _isReady = true
            stateLock.unlock()
        }
        insertUnlocked(ptr: ptr, weight: weight, frames: frames)
        return made
    }

    private func insertUnlocked(ptr: UInt, weight: Int, frames: [UInt]) {
        guard let sitesPtr = tables.sites, let livePtr = tables.live else { return }
        let hash = Self.siteHash(frames)
        var i = Int(truncatingIfNeeded: hash) & (Self.sitesCapacity - 1)
        let siteIndex: Int
        while true {
            if sitesPtr[i].hash == hash {
                siteIndex = i
                break
            }
            if sitesPtr[i].hash == 0 {
                if tables.usedSites * 4 > Self.sitesCapacity * 3 {
                    incrementDropped()
                    return
                }
                tables.usedSites += 1
                sitesPtr[i].hash = hash
                sitesPtr[i].setFrames(frames)
                siteIndex = i
                break
            }
            i = (i + 1) & (Self.sitesCapacity - 1)
        }

        var j = Self.liveSlot(ptr)
        for _ in 0..<Self.liveCapacity {
            if livePtr[j].ptr <= 1 {
                livePtr[j] = LiveEntry(ptr: ptr, site: UInt32(siteIndex), weight: weight)
                sitesPtr[siteIndex].liveBytes += Int64(weight)
                sitesPtr[siteIndex].liveBlocks += 1
                sitesPtr[siteIndex].sampledBytes &+= UInt64(weight)
                let (word, bit) = Self.filterBit(ptr)
                setFilterBit(word: word, bit: bit)
                return
            }
            j = (j + 1) & (Self.liveCapacity - 1)
        }
        incrementDropped()
    }

    private func forgetUnlocked(ptr: UInt) {
        guard let sitesPtr = tables.sites, let livePtr = tables.live else { return }
        var j = Self.liveSlot(ptr)
        for _ in 0..<Self.liveCapacity {
            let entry = livePtr[j]
            if entry.ptr == 0 {
                return
            }
            if entry.ptr == ptr {
                let idx = Int(entry.site)
                sitesPtr[idx].liveBytes -= Int64(entry.weight)
                sitesPtr[idx].liveBlocks -= 1
                livePtr[j].ptr = 1
                return
            }
            j = (j + 1) & (Self.liveCapacity - 1)
        }
    }
}
